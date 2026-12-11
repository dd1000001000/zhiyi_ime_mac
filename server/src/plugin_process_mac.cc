// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// plugin_process.h on macOS: the program runs under zhiyi-plugin-guard, which is told over the
// lifeline what to start and ends it when the lifeline closes (mac/plugin_guard/plugin_guard.c).
// Each of the three pipes has a thread of its own, which waits for its pipe and for the stop pipe
// alike, so that nothing a descendant of the program still holds open can keep a join waiting.

#include "plugin_process.h"

#include <fcntl.h>
#include <libproc.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <sys/proc_info.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#include <algorithm>
#include <cerrno>
#include <chrono>
#include <cstdio>
#include <cstring>

namespace cxxime::plugin {

namespace {

constexpr auto kGuardAnswer = std::chrono::seconds(5);
constexpr auto kGuardExit = std::chrono::seconds(2);
constexpr std::chrono::milliseconds kGuardNote{300};  // for "noted" before a graceful stop

void close_fd(int& fd) {
    if (fd >= 0) close(fd);
    fd = -1;
}

bool make_pipe(int* read_end, int* write_end) {
    int ends[2];
    if (pipe(ends) != 0) return false;
    fcntl(ends[0], F_SETFD, FD_CLOEXEC);
    fcntl(ends[1], F_SETFD, FD_CLOEXEC);
    *read_end = ends[0];
    *write_end = ends[1];
    return true;
}

// Above the descriptors the guard is given, so that no dup2 there overwrites another's source.
bool raise_fd(int& fd) {
    const int moved = fcntl(fd, F_DUPFD_CLOEXEC, 10);
    if (moved < 0) return false;
    close(fd);
    fd = moved;
    return true;
}

// Our write end: never a SIGPIPE for the input method, never a write that does not return.
bool prepare_write_end(int fd) {
    return fcntl(fd, F_SETNOSIGPIPE, 1) == 0 && fcntl(fd, F_SETFL, O_NONBLOCK) == 0;
}

int milliseconds_until(std::chrono::steady_clock::time_point deadline) {
    const auto left = std::chrono::ceil<std::chrono::milliseconds>(deadline - std::chrono::steady_clock::now()).count();
    return static_cast<int>((std::max)(left, decltype(left){0}));
}

void append_u32(std::string& out, std::size_t value) {
    const std::uint32_t number = static_cast<std::uint32_t>(value);
    out.append(reinterpret_cast<const char*>(&number), sizeof(number));
}

void append_string(std::string& out, const std::string& text) {
    append_u32(out, text.size());
    out += text;
}

// The request of plugin_guard.c.
std::string request_for(const ProcessSpec& spec) {
    std::vector<std::pair<std::string, std::string>> environment;
    for (const auto& variable : spec.env) {
        const auto present = std::find_if(environment.begin(), environment.end(),
                                          [&](const auto& entry) { return entry.first == variable.first; });
        if (present == environment.end()) {
            environment.push_back(variable);
        } else {
            present->second = variable.second;
        }
    }
    std::string body;
    append_string(body, spec.program);
    append_string(body, spec.folder);
    append_u32(body, spec.argv.size());
    for (const std::string& argument : spec.argv) append_string(body, argument);
    append_u32(body, environment.size());
    for (const auto& [name, value] : environment) append_string(body, name + "=" + value);
    std::string request = "ZPG1";
    append_u32(request, body.size());
    return request + body;
}

std::string system_error(int code) { return std::strerror(code); }

// The guard's "error <stage> <errno>".
std::string guard_failure(const std::string& answer) {
    char stage[16] = {};
    int code = 0;
    if (std::sscanf(answer.c_str(), "error %15s %d", stage, &code) != 2) {
        return "the plugin guard did not answer";
    }
    const std::string name = stage;
    if (name == "disclaim" || name == "separation") {
        return "macOS did not separate the plugin from the input method; it was not started";
    }
    if (name == "spawn") return "cannot start the program (" + system_error(code) + ")";
    return "the plugin guard refused the request";
}

bool start_time(pid_t pid, unsigned long long* seconds, unsigned long long* microseconds) {
    struct proc_bsdinfo info;
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != static_cast<int>(sizeof(info))) {
        return false;
    }
    *seconds = info.pbi_start_tvsec;
    *microseconds = info.pbi_start_tvusec;
    return true;
}

// Waits for the guard, whose lifeline is closed, and ends it when it takes too long. Not waited for
// by anyone else, so its number is still its own.
void end_guard(pid_t guard) {
    const auto deadline = std::chrono::steady_clock::now() + kGuardExit;
    int status = 0;
    for (;;) {
        const pid_t waited = waitpid(guard, &status, WNOHANG);
        if (waited == guard || (waited < 0 && errno != EINTR)) return;
        if (std::chrono::steady_clock::now() >= deadline) break;
        usleep(2000);
    }
    kill(guard, SIGKILL);
    while (waitpid(guard, &status, 0) < 0 && errno == EINTR) {
    }
}

}  // namespace

std::unique_ptr<Process> Process::start(const ProcessSpec& spec, LineHandler on_line,
                                        FaultHandler on_fault, std::string* error) {
    std::unique_ptr<Process> self(new Process());
    self->on_line_ = std::move(on_line);
    self->on_fault_ = std::move(on_fault);
    self->on_written_ = spec.on_written;
    self->on_exit_ = spec.on_exit;
    self->log_folder_ = spec.log_folder;  // the destructor's from here on
    self->max_line_ = spec.max_line;
    self->log_cap_ = spec.log_cap;

    int child_input = -1, child_output = -1, child_errors = -1, child_lifeline = -1, child_answer = -1;
    int answer = -1;
    const auto close_child_ends = [&] {
        for (int* fd : {&child_input, &child_output, &child_errors, &child_lifeline, &child_answer}) {
            close_fd(*fd);
        }
    };
    const auto failed = [&](const std::string& why) {
        if (error) *error = why;
        close_child_ends();
        close_fd(answer);
        if (self->guard_ > 0) {
            // It ends what it may have started when the lifeline closes; time for that first.
            close_fd(self->lifeline_);
            end_guard(self->guard_);
            self->guard_ = -1;
        }
        return std::unique_ptr<Process>();
    };

    if (!make_pipe(&child_input, &self->input_) || !make_pipe(&self->output_, &child_output) ||
        !make_pipe(&self->errors_, &child_errors) || !make_pipe(&child_lifeline, &self->lifeline_) ||
        !make_pipe(&answer, &child_answer) || !make_pipe(&self->stop_read_, &self->stop_write_) ||
        !raise_fd(child_input) || !raise_fd(child_output) || !raise_fd(child_errors) ||
        !raise_fd(child_lifeline) || !raise_fd(child_answer) || !prepare_write_end(self->input_) ||
        !prepare_write_end(self->lifeline_) || fcntl(self->stop_write_, F_SETNOSIGPIPE, 1) != 0) {
        return failed("cannot make the plugin's pipes (" + system_error(errno) + ")");
    }

    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attributes;
    posix_spawn_file_actions_init(&actions);
    posix_spawnattr_init(&attributes);
    posix_spawn_file_actions_adddup2(&actions, child_input, 0);
    posix_spawn_file_actions_adddup2(&actions, child_output, 1);
    posix_spawn_file_actions_adddup2(&actions, child_errors, 2);
    posix_spawn_file_actions_adddup2(&actions, child_lifeline, 3);
    posix_spawn_file_actions_adddup2(&actions, child_answer, 4);
    posix_spawn_file_actions_addchdir_np(&actions, "/");
    sigset_t every, none;
    sigfillset(&every);
    sigemptyset(&none);
    posix_spawnattr_setsigdefault(&attributes, &every);
    posix_spawnattr_setsigmask(&attributes, &none);
    posix_spawnattr_setflags(&attributes, POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF |
                                              POSIX_SPAWN_SETSIGMASK);
    // No argument and no environment: the guard keeps this process's privacy responsibility, and
    // nothing of a package may shape it (a DYLD_ variable would load its code into our own).
    char name[] = "zhiyi-plugin-guard";
    char* arguments[] = {name, nullptr};
    char* environment[] = {nullptr};
    const int spawned =
        posix_spawn(&self->guard_, spec.guard.c_str(), &actions, &attributes, arguments, environment);
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attributes);
    if (spawned != 0) {
        self->guard_ = -1;
        return failed("the plugin guard cannot be started (" + system_error(spawned) + ")");
    }
    close_child_ends();

    const auto deadline = std::chrono::steady_clock::now() + kGuardAnswer;
    const std::string request = request_for(spec);
    std::size_t sent = 0;
    while (sent < request.size()) {
        const ssize_t put = ::write(self->lifeline_, request.data() + sent, request.size() - sent);
        if (put > 0) {
            sent += static_cast<std::size_t>(put);
            continue;
        }
        if (put < 0 && errno == EINTR) continue;
        pollfd wait = {self->lifeline_, POLLOUT, 0};
        if ((put < 0 && errno != EAGAIN) || poll(&wait, 1, milliseconds_until(deadline)) <= 0) {
            break;  // the answer says why
        }
    }
    std::string line;
    while (line.find('\n') == std::string::npos && line.size() < 256) {
        pollfd wait = {answer, POLLIN, 0};
        const int ready = poll(&wait, 1, milliseconds_until(deadline));
        if (ready < 0 && errno == EINTR) continue;
        if (ready <= 0) break;
        char buffer[128];
        const ssize_t got = read(answer, buffer, sizeof(buffer));
        if (got < 0 && errno == EINTR) continue;
        if (got <= 0) break;
        line.append(buffer, static_cast<std::size_t>(got));
    }
    int pid = 0;
    if (sent != request.size() || line.find('\n') == std::string::npos ||
        std::sscanf(line.c_str(), "ok %d %llu %llu", &pid, &self->started_seconds_,
                    &self->started_microseconds_) != 3 ||
        pid <= 1) {
        return failed(guard_failure(line));
    }
    self->pid_ = pid;
    self->answer_ = answer;
    answer = -1;

    Process* raw = self.get();
    self->waiter_ = std::thread([raw] { raw->wait_loop(); });
    self->writer_ = std::thread([raw] { raw->write_loop(); });
    self->reader_ = std::thread([raw] {
        raw->read_loop();
        std::lock_guard<std::mutex> lock(raw->mutex_);
        raw->output_done_ = true;
        raw->done_.notify_all();
    });
    self->error_reader_ = std::thread([raw] {
        raw->error_loop();
        std::lock_guard<std::mutex> lock(raw->mutex_);
        raw->errors_done_ = true;
        raw->done_.notify_all();
    });
    return self;
}

Process::~Process() {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        stopping_ = true;
        queue_.clear();
        close_fd(lifeline_);  // the guard ends the program and what it started
    }
    wake_.notify_all();
    signal_stop();
    if (waiter_.joinable()) {
        {
            std::unique_lock<std::mutex> lock(mutex_);
            // A guard that does not answer (stopped, or stuck): ended, and the program below.
            if (!done_.wait_for(lock, kGuardExit, [this] { return reaped_; })) kill(guard_, SIGKILL);
        }
        waiter_.join();
        kill_program();
    }
    for (std::thread* thread : {&writer_, &reader_, &error_reader_}) {
        if (thread->joinable()) thread->join();
    }
    for (int* fd : {&answer_, &input_, &output_, &errors_, &stop_read_, &stop_write_, &log_folder_}) close_fd(*fd);
}

void Process::signal_stop() {
    if (stop_write_ < 0) return;
    const char byte = 1;
    while (::write(stop_write_, &byte, 1) < 0 && errno == EINTR) {
    }
}

bool Process::wait_ready(int fd, short events) const {
    for (;;) {
        pollfd waits[2] = {{fd, events, 0}, {stop_read_, POLLIN, 0}};
        const int ready = poll(waits, 2, -1);
        if (ready < 0 && errno == EINTR) continue;
        if (ready < 0 || waits[1].revents != 0) return false;
        if (waits[0].revents != 0) return true;
    }
}

void Process::kill_program() {
    unsigned long long seconds = 0, microseconds = 0;
    if (pid_ > 1 && start_time(pid_, &seconds, &microseconds) && seconds == started_seconds_ &&
        microseconds == started_microseconds_) {
        kill(-pid_, SIGKILL);
        kill(pid_, SIGKILL);
    }
}

void Process::wait_loop() {
    siginfo_t info;
    // First without taking it, so that the destructor never signals a number used again.
    while (waitid(P_PID, static_cast<id_t>(guard_), &info, WEXITED | WNOWAIT) != 0 && errno == EINTR) {
    }
    int status = 0;
    bool unclean = false;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        pid_t waited;
        while ((waited = waitpid(guard_, &status, 0)) < 0 && errno == EINTR) {
        }
        reaped_ = true;
        if (waited == guard_ && WIFEXITED(status)) {
            exit_code_ = static_cast<unsigned long>(WEXITSTATUS(status));
        } else {
            // The guard itself was ended: its program is still there.
            unclean = true;
            exit_code_ = waited == guard_ && WIFSIGNALED(status)
                             ? static_cast<unsigned long>(128 + WTERMSIG(status))
                             : 1;
        }
    }
    if (unclean) kill_program();
    exited_ = true;
    done_.notify_all();
    if (on_exit_) on_exit_();
}

void Process::push(Line line, bool front) {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (closing_ || stopping_) return;
        if (front) {
            queue_.push_front(std::move(line));
        } else {
            queue_.push_back(std::move(line));
        }
    }
    wake_.notify_all();
}

void Process::write(std::string line) { write(std::move(line), 0); }

void Process::write(std::string line, std::uint64_t tag) {
    line += '\n';
    push({std::move(line), std::string(), tag}, false);
}

void Process::write(std::string head, std::string body, std::uint64_t tag) {
    push({std::move(head), std::move(body), tag}, false);
}

void Process::write_front(std::string line) {
    line += '\n';
    push({std::move(line), std::string(), 0}, true);
}

bool Process::drop_unwritten(std::uint64_t tag) {
    if (tag == 0) return false;
    std::lock_guard<std::mutex> lock(mutex_);
    for (auto it = queue_.begin(); it != queue_.end(); ++it) {
        if (it->tag == tag) {
            queue_.erase(it);
            return true;
        }
    }
    return false;
}

std::size_t Process::drop_all_unwritten(std::uint64_t tag) {
    if (tag == 0) return 0;
    std::lock_guard<std::mutex> lock(mutex_);
    const std::size_t before = queue_.size();
    queue_.erase(std::remove_if(queue_.begin(), queue_.end(), [tag](const Line& line) { return line.tag == tag; }),
                 queue_.end());
    return before - queue_.size();
}

std::size_t Process::queued() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return queue_.size();
}

std::size_t Process::queued(std::uint64_t tag) const {
    std::lock_guard<std::mutex> lock(mutex_);
    return static_cast<std::size_t>(
        std::count_if(queue_.begin(), queue_.end(), [tag](const Line& line) { return line.tag == tag; }));
}

void Process::close_input() {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        closing_ = true;
    }
    wake_.notify_all();
}

void Process::note_descendants() {
    std::lock_guard<std::mutex> lock(mutex_);
    if (lifeline_ < 0 || answer_ < 0) return;
    const char byte = 's';
    while (::write(lifeline_, &byte, 1) < 0 && errno == EINTR) {
    }
    // "noted"; the end of the pipe when the guard is gone.
    pollfd wait = {answer_, POLLIN, 0};
    if (poll(&wait, 1, static_cast<int>(kGuardNote.count())) > 0) {
        char buffer[64];
        while (read(answer_, buffer, sizeof(buffer)) < 0 && errno == EINTR) {
        }
    }
}

bool Process::exited() const { return exited_.load(); }

// A lowered priority cannot be raised again without privileges, so nothing is lowered.
void Process::set_priority(bool) {}

unsigned long Process::exit_code() const { return exit_code_.load(); }

void Process::drain() {
    kill_program();  // the guard has ended the group; this is for a guard that could not
    {
        std::unique_lock<std::mutex> lock(mutex_);
        done_.wait_for(lock, std::chrono::seconds(2), [this] { return output_done_; });
        done_.wait_for(lock, std::chrono::milliseconds(500), [this] { return errors_done_; });
    }
    signal_stop();
    if (reader_.joinable()) reader_.join();
    if (error_reader_.joinable()) error_reader_.join();
}

void Process::write_loop() {
    const auto write_all = [this](const char* data, std::size_t size) {
        std::size_t sent = 0;
        while (sent < size) {
            if (stopping_ || !wait_ready(input_, POLLOUT)) return false;
            const ssize_t written = ::write(input_, data + sent, (std::min)(size - sent, std::size_t(1) << 20));
            if (written < 0) {
                if (errno == EINTR || errno == EAGAIN) continue;
                return false;  // the program is gone (its exit is noticed elsewhere)
            }
            sent += static_cast<std::size_t>(written);
        }
        return true;
    };
    for (;;) {
        Line line;
        {
            std::unique_lock<std::mutex> lock(mutex_);
            wake_.wait(lock, [this] { return stopping_ || closing_ || !queue_.empty(); });
            if (stopping_) return;
            if (queue_.empty()) break;  // closing, all written
            line = std::move(queue_.front());
            queue_.pop_front();
        }
        if (!write_all(line.head.data(), line.head.size())) return;
        if (!line.body.empty() &&
            (!write_all(line.body.data(), line.body.size()) || !write_all("\n", 1))) {
            return;
        }
        if (on_written_) on_written_();
    }
    close_fd(input_);  // end of input
}

void Process::read_loop() {
    std::string pending;
    std::size_t scanned = 0;  // bytes of `pending` known to hold no line break
    bool first = true;
    char buffer[16 * 1024];
    while (!stopping_ && wait_ready(output_, POLLIN)) {
        const ssize_t got = read(output_, buffer, sizeof(buffer));
        if (got < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (got <= 0) return;
        pending.append(buffer, static_cast<std::size_t>(got));
        std::size_t start = 0;
        for (;;) {
            const std::size_t end = pending.find('\n', (std::max)(start, scanned));
            if (end == std::string::npos) break;
            std::size_t length = end - start;
            if (length > 0 && pending[end - 1] == '\r') --length;
            if (length > max_line_) {
                on_fault_();
                return;
            }
            std::size_t from = start;
            if (first && length >= 3 && pending.compare(from, 3, "\xEF\xBB\xBF") == 0) {
                from += 3;
                length -= 3;
            }
            first = false;
            if (length > 0) on_line_(pending.substr(from, length));
            start = end + 1;
        }
        pending.erase(0, start);
        scanned = pending.size();
        if (pending.size() > max_line_ + 1) {  // + 1: a '\r' before the '\n' still to come
            on_fault_();
            return;
        }
    }
}

void Process::append_log(int log, const char* data, std::size_t size) {
    struct stat status;
    if (fstat(log, &status) != 0) return;
    off_t end = status.st_size;
    if (static_cast<std::size_t>(end) + size > log_cap_) {
        // Start over: the latest output is the useful one.
        if (ftruncate(log, 0) != 0) return;
        end = 0;
        if (size > log_cap_) {
            data += size - log_cap_;
            size = log_cap_;
        }
    }
    while (size > 0) {
        const ssize_t written = pwrite(log, data, size, end);
        if (written < 0 && errno == EINTR) continue;
        if (written <= 0) return;
        data += written;
        size -= static_cast<std::size_t>(written);
        end += written;
    }
}

void Process::error_loop() {
    // Read to the end whatever happens: a full stderr pipe would stop the program.
    int log = -1;
    bool tried = false;
    char buffer[4096];
    while (!stopping_ && wait_ready(errors_, POLLIN)) {
        const ssize_t got = read(errors_, buffer, sizeof(buffer));
        if (got < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (got <= 0) break;
        if (!tried && log_folder_ >= 0) {
            tried = true;
            // The folder is the plugin's to write in: a link or a second name it made there would
            // have this process, which has grants the plugin lacks, write somewhere else.
            log = openat(log_folder_, "plugin.log", O_WRONLY | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0600);
            struct stat status;
            if (log >= 0 && (fstat(log, &status) != 0 || !S_ISREG(status.st_mode) || status.st_uid != getuid() ||
                             status.st_nlink != 1)) {
                close_fd(log);
            }
        }
        if (log >= 0) append_log(log, buffer, static_cast<std::size_t>(got));
    }
    close_fd(log);
}

}  // namespace cxxime::plugin
