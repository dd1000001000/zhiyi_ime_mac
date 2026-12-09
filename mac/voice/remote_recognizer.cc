// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// SpeechRecognizer (cxxime/voice_recognizer.h) and QwenRecognizer (cxxime/qwen_asr.h) for the
// macOS input method: the same classes, run in a child process, zhiyi-asr-worker (worker/), so that
// about 1 GB of model, its memory use and its crashes stay out of the process the user types in.
// One worker per object; destroying the object (VoiceService's idle unload) ends the process.
// README.md, "Recognizer proxy"; the frames are asr_protocol.h.
//
// Instead of the definitions in engine/src/voice_recognizer.cc (compiled with ZHIYI_VOICE_REMOTE
// next to this file) and engine/src/qwen_asr.cc (not compiled into the input method).

#include <cxxime/qwen_asr.h>
#include <cxxime/voice_recognizer.h>

#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>

#include <algorithm>
#include <cerrno>
#include <chrono>
#include <cstdlib>
#include <cstring>
#include <map>
#include <mutex>
#include <utility>
#include <vector>

#include <cxxime/logging.h>
#include <zhiyi/paths.h>
#include <zhiyi/unicode.h>

#include "asr_protocol.h"
#include "zy_voice_remote.h"

namespace cxxime {
namespace voice {

namespace {

namespace asr = zhiyi::asr;
using Clock = std::chrono::steady_clock;

constexpr int kExitGraceMs = 500;   // after its stdin closed, before SIGKILL
constexpr int kReapTimeoutMs = 5000;

const char kCannotStart[] = "cannot start the recognizer process";
const char kLostError[] = "the recognizer process failed";
const char kTimeoutError[] = "the recognizer took too long";
const char kCancelled[] = "cancelled";

// What one recording has used up (zy_voice_remote.h begin_recording).
struct Recording {
    bool lost = false;      // a worker was lost and no other has loaded since
    bool replaced = false;  // the one replacement was started

    bool may_start() {
        if (!lost) return true;
        if (replaced) return false;
        replaced = true;
        return true;
    }
};

struct Live {
    bool busy = false;       // a request is waiting for it
    bool cancelled = false;  // abort_requests() or shutdown() ended it
};

struct Shared {
    std::mutex mutex;
    remote::Options options;
    // The workers not yet reaped. A pid is signalled and reaped only under the mutex, while it is
    // here, so a signal never reaches another process that got the number.
    std::map<pid_t, Live> live;
    std::vector<pid_t> stragglers;  // killed but not yet exited
    bool shut_down = false;
    bool aborted = false;  // abort_requests() since the last begin_recording()
    bool recordings = false;  // begin_recording() has been called
    Recording recording;      // then: of the current recording, for every object
    int started = 0;
    pid_t last_pid = 0;
};

// Never destroyed: a recognizer may be destroyed while the process exits.
Shared& shared() {
    static Shared* state = new Shared;
    return *state;
}

remote::Options options() {
    std::lock_guard<std::mutex> lock(shared().mutex);
    return shared().options;
}

// True when the process is gone (reaped here, or by whoever ignores SIGCHLD). Mutex held.
bool reaped_locked(pid_t pid) {
    pid_t result;
    do {
        result = waitpid(pid, nullptr, WNOHANG);
    } while (result < 0 && errno == EINTR);
    return result == pid || (result < 0 && errno == ECHILD);
}

enum class Io { kDone, kTimeout, kBroken };

Io wait_for(int fd, short events, Clock::time_point deadline) {
    for (;;) {
        const auto left =
            std::chrono::duration_cast<std::chrono::milliseconds>(deadline - Clock::now()).count();
        if (left <= 0) return Io::kTimeout;
        pollfd entry = {fd, events, 0};
        const int ready = poll(&entry, 1, static_cast<int>((std::min<long long>)(left, 1000)));
        if (ready < 0 && errno != EINTR) return Io::kBroken;
        if (ready > 0) return Io::kDone;  // an error or hang-up shows in the next read or write
    }
}

Io write_all(int fd, const void* data, std::size_t size, Clock::time_point deadline) {
    const char* at = static_cast<const char*>(data);
    while (size > 0) {
        const ssize_t written = write(fd, at, size);
        if (written > 0) {
            at += written;
            size -= static_cast<std::size_t>(written);
        } else if (written < 0 && errno == EAGAIN) {
            const Io io = wait_for(fd, POLLOUT, deadline);
            if (io != Io::kDone) return io;
        } else if (written < 0 && errno != EINTR) {
            return Io::kBroken;
        }
    }
    return Io::kDone;
}

Io read_all(int fd, void* data, std::size_t size, Clock::time_point deadline) {
    char* at = static_cast<char*>(data);
    while (size > 0) {
        const ssize_t got = read(fd, at, size);
        if (got > 0) {
            at += got;
            size -= static_cast<std::size_t>(got);
        } else if (got == 0) {
            return Io::kBroken;
        } else if (errno == EAGAIN) {
            const Io io = wait_for(fd, POLLIN, deadline);
            if (io != Io::kDone) return io;
        } else if (errno != EINTR) {
            return Io::kBroken;
        }
    }
    return Io::kDone;
}

enum class Outcome {
    kReply,      // a reply came (it may say that the request failed)
    kLost,       // the process ended, or what it sent is not a reply to the request
    kTimeout,
    kCancelled,  // abort_requests() or shutdown()
};

struct Reply {
    bool ok = false;
    std::string text;
    std::string error;
};

// One worker process and its two pipes.
class Worker {
public:
    // Null with *error when it cannot be started.
    static std::unique_ptr<Worker> start(std::string* error);
    ~Worker();
    Worker(const Worker&) = delete;
    Worker& operator=(const Worker&) = delete;

    Outcome call(std::uint16_t type, const std::vector<char>& body, int timeout_ms, Reply* reply);
    // Ends it without waiting for it to finish what it does.
    void kill_now();
    // Whether abort_requests() or shutdown() ended it.
    bool cancelled() const;

private:
    Worker(pid_t pid, int to, int from) : pid_(pid), to_(to), from_(from) {}
    Outcome exchange(std::uint16_t type, const std::vector<char>& body, Clock::time_point deadline,
                     Reply* reply);

    const pid_t pid_;
    int to_;    // its stdin
    int from_;  // its stdout
    std::uint32_t id_ = 0;
};

void close_fd(int* fd) {
    if (*fd >= 0) close(*fd);
    *fd = -1;
}

// A pipe whose ends are above the standard descriptors and are not inherited.
bool make_pipe(int ends[2]) {
    if (pipe(ends) != 0) {
        ends[0] = ends[1] = -1;
        return false;
    }
    for (int i = 0; i < 2; ++i) {
        const int moved = fcntl(ends[i], F_DUPFD_CLOEXEC, 3);
        close(ends[i]);
        ends[i] = moved;
    }
    if (ends[0] >= 0 && ends[1] >= 0) return true;
    close_fd(&ends[0]);
    close_fd(&ends[1]);
    return false;
}

std::unique_ptr<Worker> Worker::start(std::string* error) {
    std::string path = options().worker_path;
    if (path.empty()) path = zhiyi::platform::executable_directory() + "../Helpers/zhiyi-asr-worker";

    int in[2], out[2];
    if (!make_pipe(in)) {
        if (error) *error = kCannotStart;
        return nullptr;
    }
    if (!make_pipe(out)) {
        close_fd(&in[0]);
        close_fd(&in[1]);
        if (error) *error = kCannotStart;
        return nullptr;
    }

    // As the translator's llama-server (engine/src/machine_translation_posix.cc): a small
    // environment of its own (nothing of DYLD_*), default signals, only the three descriptors.
    std::vector<std::string> environment = {"PATH=/usr/bin:/bin:/usr/sbin:/sbin"};
    for (const char* name : {"HOME", "TMPDIR", "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE"}) {
        const char* value = std::getenv(name);
        if (value && *value) environment.push_back(std::string(name) + "=" + value);
    }
    std::vector<char*> envp;
    for (std::string& entry : environment) envp.push_back(&entry[0]);
    envp.push_back(nullptr);
    char* const argv[] = {&path[0], nullptr};

    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attributes;
    posix_spawn_file_actions_init(&actions);
    posix_spawnattr_init(&attributes);
    posix_spawn_file_actions_adddup2(&actions, in[0], STDIN_FILENO);
    posix_spawn_file_actions_adddup2(&actions, out[1], STDOUT_FILENO);
    posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);
    sigset_t all, none;
    sigfillset(&all);
    sigemptyset(&none);
    posix_spawnattr_setsigdefault(&attributes, &all);
    posix_spawnattr_setsigmask(&attributes, &none);
    posix_spawnattr_setflags(&attributes, static_cast<short>(POSIX_SPAWN_CLOEXEC_DEFAULT |
                                                             POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK));
    pid_t pid = 0;
    int failed = 0;
    {
        // Under the lock, so that shutdown() and abort_requests() either come before (nothing is
        // started) or are seen by the process's first request.
        std::lock_guard<std::mutex> lock(shared().mutex);
        Shared& state = shared();
        state.stragglers.erase(std::remove_if(state.stragglers.begin(), state.stragglers.end(), reaped_locked),
                               state.stragglers.end());
        if (state.shut_down || state.aborted) {
            failed = ECANCELED;
        } else {
            failed = posix_spawn(&pid, path.c_str(), &actions, &attributes, argv, envp.data());
            if (failed == 0) {
                state.live[pid] = Live();
                state.last_pid = pid;
                ++state.started;
            }
        }
    }
    posix_spawnattr_destroy(&attributes);
    posix_spawn_file_actions_destroy(&actions);
    close_fd(&in[0]);
    close_fd(&out[1]);
    if (failed != 0) {
        close_fd(&in[1]);
        close_fd(&out[0]);
        if (error) *error = failed == ECANCELED ? std::string(kCancelled)
                                                : std::string(kCannotStart) + ": " + std::strerror(failed);
        return nullptr;
    }
    // A worker that died must not end this process with SIGPIPE: write() answers EPIPE.
    fcntl(in[1], F_SETNOSIGPIPE, 1);
    fcntl(in[1], F_SETFL, fcntl(in[1], F_GETFL) | O_NONBLOCK);
    fcntl(out[0], F_SETFL, fcntl(out[0], F_GETFL) | O_NONBLOCK);
    return std::unique_ptr<Worker>(new Worker(pid, in[1], out[0]));
}

Worker::~Worker() {
    close_fd(&to_);  // the worker exits when its stdin closes
    const Clock::time_point begin = Clock::now();
    bool killed = false;
    for (;;) {
        {
            std::lock_guard<std::mutex> lock(shared().mutex);
            Shared& state = shared();
            if (reaped_locked(pid_)) {
                state.live.erase(pid_);
                break;
            }
            const auto waited =
                std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now() - begin).count();
            if (!killed && waited >= kExitGraceMs) {
                kill(pid_, SIGKILL);
                killed = true;
            }
            if (waited >= kReapTimeoutMs) {
                state.live.erase(pid_);
                state.stragglers.push_back(pid_);
                break;
            }
        }
        usleep(1000);
    }
    close_fd(&from_);
}

void Worker::kill_now() {
    std::lock_guard<std::mutex> lock(shared().mutex);
    if (shared().live.count(pid_)) kill(pid_, SIGKILL);  // not reaped yet: still ours
}

bool Worker::cancelled() const {
    std::lock_guard<std::mutex> lock(shared().mutex);
    const auto found = shared().live.find(pid_);
    return found != shared().live.end() && found->second.cancelled;
}

Outcome Worker::exchange(std::uint16_t type, const std::vector<char>& body, Clock::time_point deadline,
                         Reply* reply) {
    const asr::Header request = asr::make_header(type, ++id_, body.size());
    Io io = write_all(to_, &request, sizeof(request), deadline);
    if (io == Io::kDone) io = write_all(to_, body.data(), body.size(), deadline);
    asr::Header header{};
    if (io == Io::kDone) io = read_all(from_, &header, sizeof(header), deadline);
    if (io != Io::kDone) return io == Io::kTimeout ? Outcome::kTimeout : Outcome::kLost;
    if (!asr::valid_header(header, asr::kMaxReplyBody) || header.type != (type | asr::kReply) ||
        header.id != id_) {
        return Outcome::kLost;
    }
    std::vector<char> data(header.body);
    io = read_all(from_, data.data(), data.size(), deadline);
    if (io != Io::kDone) return io == Io::kTimeout ? Outcome::kTimeout : Outcome::kLost;
    asr::Reader reader(data.data(), data.size());
    const std::uint8_t ok = reader.u8();
    reply->text = reader.string(asr::kMaxReplyBody);
    reply->error = reader.string(asr::kMaxReplyBody);
    if (!reader.done() || ok > 1) return Outcome::kLost;
    reply->ok = ok == 1;
    return Outcome::kReply;
}

Outcome Worker::call(std::uint16_t type, const std::vector<char>& body, int timeout_ms, Reply* reply) {
    const Clock::time_point deadline = Clock::now() + std::chrono::milliseconds(timeout_ms);
    {
        std::lock_guard<std::mutex> lock(shared().mutex);
        Live& live = shared().live[pid_];
        // With `busy`: an abort either is seen here or finds the request and kills the process.
        if (live.cancelled || shared().aborted) return Outcome::kCancelled;
        live.busy = true;
    }
    const Outcome outcome = exchange(type, body, deadline, reply);
    std::lock_guard<std::mutex> lock(shared().mutex);
    Live& live = shared().live[pid_];
    live.busy = false;
    return outcome != Outcome::kReply && live.cancelled ? Outcome::kCancelled : outcome;
}

// What the two proxy classes share: the model to load, its worker, and what to do when it is lost.
class Session {
public:
    bool load(std::uint32_t kind, int threads, int gpu_device, const std::vector<std::wstring>& files,
              std::string* error) {
        asr::Writer body;
        body.u32(kind);
        body.i32(threads);
        body.i32(gpu_device);
        body.u32(static_cast<std::uint32_t>(files.size()));
        for (const std::wstring& file : files) body.string(zhiyi::platform::wide_to_utf8(file));
        load_ = std::move(body.data);
        if (ensure_worker(error)) return true;
        load_.clear();
        return false;
    }

    bool loaded() const { return !load_.empty(); }

    // A recording starts here when the input method does not say where (begin_recording).
    void new_recording() { own_ = Recording(); }

    // The text while speaking: what to tell the worker before the next partial() or finish().
    void set_stream(std::vector<char> start) {
        stream_ = std::move(start);
        told_ = false;
    }

    // A request that answers with text. `streaming`: it needs set_stream()'s start first.
    bool request(std::uint16_t type, bool streaming, const std::vector<char>& body, std::size_t samples,
                 std::string* text, std::string* error) {
        const remote::Options limits = options();
        const long long allowed =
            limits.request_timeout_ms +
            static_cast<long long>(limits.per_audio_second_ms) * static_cast<long long>(samples / kSampleRate);
        const int timeout = static_cast<int>((std::min<long long>)(allowed, 1800000));
        // At most twice round: ensure_worker() refuses a second replacement.
        for (;;) {
            if (worker_ && worker_->cancelled()) worker_.reset();
            if (!ensure_worker(error)) return false;
            Reply reply;
            Outcome outcome = Outcome::kReply;
            reply.ok = true;
            if (streaming && !stream_.empty() && !told_) {
                outcome = worker_->call(asr::kStart, stream_, limits.request_timeout_ms, &reply);
                told_ = outcome == Outcome::kReply && reply.ok;
            }
            if (outcome == Outcome::kReply && reply.ok) outcome = worker_->call(type, body, timeout, &reply);
            switch (outcome) {
            case Outcome::kReply:
                if (!reply.ok) {
                    if (error) *error = reply.error;
                    return false;
                }
                *text = std::move(reply.text);
                return true;
            case Outcome::kCancelled:
                // Ended by it, or only refused: then the process and its model are kept.
                if (worker_->cancelled()) worker_.reset();
                if (error) *error = kCancelled;
                return false;
            case Outcome::kTimeout:
                // Not tried again now: it would double the wait.
                lose(kTimeoutError);
                if (error) *error = kTimeoutError;
                return false;
            case Outcome::kLost:
                lose(kLostError);
                // Once more with a new worker, if this recording has one left; ensure_worker()
                // says why when it fails, and a caller that gets its text gets no error.
                break;
            }
        }
    }

private:
    // The mutex held.
    Recording& recording_locked() { return shared().recordings ? shared().recording : own_; }

    void lose(const char* why) {
        CXXIME_LOG(L"voice: recognizer worker lost: %S", why);
        (void)why;
        if (!worker_) return;
        worker_->kill_now();
        worker_.reset();
        std::lock_guard<std::mutex> lock(shared().mutex);
        recording_locked().lost = true;
    }

    // A worker that has loaded the model.
    bool ensure_worker(std::string* error) {
        if (worker_) return true;
        {
            std::lock_guard<std::mutex> lock(shared().mutex);
            if (shared().shut_down || shared().aborted) {
                if (error) *error = kCancelled;
                return false;
            }
            if (!recording_locked().may_start()) {
                if (error) *error = kLostError;
                return false;
            }
        }
        worker_ = Worker::start(error);
        if (!worker_) return false;
        told_ = false;
        Reply reply;
        const Outcome outcome = worker_->call(asr::kLoad, load_, options().load_timeout_ms, &reply);
        if (outcome == Outcome::kReply && reply.ok) {
            std::lock_guard<std::mutex> lock(shared().mutex);
            recording_locked().lost = false;
            return true;
        }
        if (outcome == Outcome::kReply) {  // the files, not the process
            worker_.reset();
            if (error) *error = reply.error;
        } else if (outcome == Outcome::kCancelled) {
            worker_.reset();
            if (error) *error = kCancelled;
        } else {
            const char* why = outcome == Outcome::kTimeout ? kTimeoutError : kLostError;
            lose(why);
            if (error) *error = why;
        }
        return false;
    }

    std::vector<char> load_;    // the load request's body; empty: nothing loaded
    std::vector<char> stream_;  // the start request's body; empty: start() was not called
    bool told_ = false;         // the worker has had it
    Recording own_;
    std::unique_ptr<Worker> worker_;
};

bool fits(std::size_t count, std::string* error) {
    if (count <= (asr::kMaxRequestBody - 64) / sizeof(float)) return true;
    if (error) *error = "recording too long";
    return false;
}

}  // namespace

// ---- zy_voice_remote.h ----

namespace remote {

void begin_recording() {
    std::lock_guard<std::mutex> lock(shared().mutex);
    shared().recordings = true;
    shared().recording = Recording();
    shared().aborted = false;
}

void abort_requests() {
    std::lock_guard<std::mutex> lock(shared().mutex);
    shared().aborted = true;
    for (auto& [pid, live] : shared().live) {
        if (!live.busy) continue;
        live.cancelled = true;
        kill(pid, SIGKILL);
    }
}

bool has_worker() {
    std::lock_guard<std::mutex> lock(shared().mutex);
    return std::any_of(shared().live.begin(), shared().live.end(),
                       [](const auto& worker) { return !worker.second.cancelled; });
}

void shutdown() {
    std::lock_guard<std::mutex> lock(shared().mutex);
    shared().shut_down = true;
    for (auto& [pid, live] : shared().live) {
        live.cancelled = true;
        kill(pid, SIGKILL);
    }
}

void resume() {
    std::lock_guard<std::mutex> lock(shared().mutex);
    shared().shut_down = false;
}

void set_options(const Options& value) {
    std::lock_guard<std::mutex> lock(shared().mutex);
    shared().options = value;
}

void reset_for_test() {
    std::lock_guard<std::mutex> lock(shared().mutex);
    shared().options = Options();
    shared().shut_down = false;
    shared().aborted = false;
    shared().recordings = false;
    shared().recording = Recording();
}

int workers_started() {
    std::lock_guard<std::mutex> lock(shared().mutex);
    return shared().started;
}

int last_worker_pid() {
    std::lock_guard<std::mutex> lock(shared().mutex);
    return static_cast<int>(shared().last_pid);
}

}  // namespace remote

// ---- SpeechRecognizer ----

struct SpeechRecognizer::Impl {
    Session session;
};

SpeechRecognizer::SpeechRecognizer() = default;
SpeechRecognizer::~SpeechRecognizer() = default;

bool SpeechRecognizer::loaded() const { return impl_ && impl_->session.loaded(); }

bool SpeechRecognizer::load(const std::wstring& model, const std::wstring& tokens, int gpu_device,
                            int threads, std::string* error) {
    impl_.reset();
    auto impl = std::make_unique<Impl>();
    if (!impl->session.load(asr::kSenseVoice, threads, gpu_device, {model, tokens}, error)) return false;
    impl_ = std::move(impl);
    return true;
}

bool SpeechRecognizer::transcribe(const float* samples, std::size_t count, Language language, bool itn,
                                  std::string* text, std::string* error) {
    text->clear();
    if (!loaded()) {
        if (error) *error = "model not loaded";
        return false;
    }
    if (!fits(count, error)) return false;
    asr::Writer body;
    body.u32(static_cast<std::uint32_t>(language));
    body.u32(itn ? 1 : 0);
    body.samples(samples, count);
    impl_->session.new_recording();
    return impl_->session.request(asr::kTranscribe, false, body.data, count, text, error);
}

// ---- QwenRecognizer ----

struct QwenRecognizer::Impl {
    Session session;
};

QwenRecognizer::QwenRecognizer() = default;
QwenRecognizer::~QwenRecognizer() = default;

bool QwenRecognizer::loaded() const { return impl_ && impl_->session.loaded(); }

bool QwenRecognizer::load(const QwenFiles& files, int threads, std::string* error) {
    impl_.reset();
    auto impl = std::make_unique<Impl>();
    if (!impl->session.load(asr::kQwen, threads, -1,
                            {files.encoder, files.decoder, files.tokens, files.mel, files.config}, error)) {
        return false;
    }
    impl_ = std::move(impl);
    return true;
}

bool QwenRecognizer::transcribe(const float* samples, std::size_t count, Language language,
                                std::string* text, std::string* error) {
    text->clear();
    if (!loaded()) {
        if (error) *error = "model not loaded";
        return false;
    }
    if (!fits(count, error)) return false;
    asr::Writer body;
    body.u32(static_cast<std::uint32_t>(language));
    body.u32(1);
    body.samples(samples, count);
    impl_->session.new_recording();
    return impl_->session.request(asr::kTranscribe, false, body.data, count, text, error);
}

void QwenRecognizer::start(Language language) {
    if (!impl_) return;
    asr::Writer body;
    body.u32(static_cast<std::uint32_t>(language));
    impl_->session.new_recording();
    impl_->session.set_stream(std::move(body.data));  // sent with the next step
}

bool QwenRecognizer::partial(const float* samples, std::size_t count, std::string* text, std::string* error) {
    return step(samples, count, false, text, error);
}

bool QwenRecognizer::finish(const float* samples, std::size_t count, std::string* text, std::string* error) {
    return step(samples, count, true, text, error);
}

bool QwenRecognizer::step(const float* samples, std::size_t count, bool final, std::string* text,
                          std::string* error) {
    text->clear();
    if (!loaded()) {
        if (error) *error = "model not loaded";
        return false;
    }
    if (!fits(count, error)) return false;
    asr::Writer body;
    body.samples(samples, count);
    return impl_->session.request(final ? asr::kFinish : asr::kPartial, true, body.data, count, text, error);
}

}  // namespace voice
}  // namespace cxxime
