// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The control server of the input method process (mac/bridge/ZYBControl.mm) over the real engine
// and real sockets: what the settings program will do to a running input method. Needs the
// dictionary bundle of mac/core (ZHIYI_TEST_DATA_DIR; exit 77 without it).
//
// Everything this program writes goes to a new folder under TMPDIR (ZHIYI_HOME and HOME are set to
// it before anything runs); the sockets are made in a new folder of mode 0700 under TMPDIR when its
// path is short enough for sun_path, else under /private/tmp. The user's real temporary folder
// (the default socket folder) is never used.
//
//   zhiyi_bridge_control_test                 every test
//   zhiyi_bridge_control_test NAME...         only these tests (--list prints the names)
//   zhiyi_bridge_control_test --bench [SEC]   typing latency with and without patches streaming
//                                             in through the socket (numbers only, no verdict)
//
// A wait that must end is bounded: the test prints HANG and exits with status 3 (a watchdog of the
// whole program as well), it does not wait for ctest.
#import <Foundation/Foundation.h>

#import "ZYBInternal.h"
#import "ZhiyiBridge.h"

#include <fcntl.h>
#include <spawn.h>
#include <sys/param.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <map>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include <cxxime/control_client.h>
#include <cxxime/control_protocol.h>
#include <cxxime/mcp_control.h>
#include <cxxime/lexicon_control.h>
#include <cxxime/user_backup.h>
#include <cxxime/user_backup_control.h>
#include <cxxime/word_list_control.h>
#include <json.hpp>
#include <zhiyi/vk_codes.h>

#include "control_socket_posix.h"

extern char** environ;

#if defined(__has_feature)
#if __has_feature(thread_sanitizer)
// ThreadSanitizer on macOS: errno lives in the thread's pthread structure, whose memory is reused
// for a new thread after one ends without its shadow being reset. It can then report a "race"
// between the errno read of recv_some (control_socket_posix.cc, a test client thread) and the
// `errno = 0` of nlohmann's lexer::scan_number in a server client thread that had already
// finished (both accesses: 4 bytes, errno; the two threads never ran at the same time). errno is
// per thread: no race. Only reports where scan_number itself made the access (the top frame of
// one of the two stacks: race_top) are suppressed; its own accesses are errno and the lexer, which
// is local to one parse. A report with scan_number deeper in a stack is not suppressed.
extern "C" const char* __tsan_default_suppressions() {
    return "race_top:nlohmann::*::detail::lexer<*>::scan_number\n";
}
#define ZYB_TEST_SANITIZER 1
#endif
#if __has_feature(address_sanitizer)
#define ZYB_TEST_SANITIZER 1
#endif
#endif

#if defined(ZYB_TEST_SANITIZER)
#include <sanitizer/common_interface_defs.h>
#endif

namespace {

using Clock = std::chrono::steady_clock;
using cxxime::ControlMessageType;

std::atomic<int> g_failures{0};

#define CHECK(condition)                                                                   \
    do {                                                                                   \
        if (!(condition)) {                                                                \
            std::printf("%s:%d: CHECK failed: %s\n", __FILE__, __LINE__, #condition);      \
            std::fflush(stdout);                                                           \
            g_failures.fetch_add(1);                                                       \
        }                                                                                  \
    } while (0)

NSString* g_root;    // ZHIYI_HOME of this run
NSString* g_bundle;  // the dictionary bundle (read only)
std::string g_self;  // this program, for the child process of the second-core test
int g_counter = 0;

double ms_since(Clock::time_point begin) {
    return std::chrono::duration<double, std::milli>(Clock::now() - begin).count();
}

// Runs `body`; when it has not returned after `seconds`, prints HANG and ends the process.
void must_finish(const char* what, double seconds, const std::function<void()>& body) {
    std::mutex mutex;
    std::condition_variable done_event;
    bool done = false;
    std::thread watchdog([&] {
        std::unique_lock<std::mutex> lock(mutex);
        if (!done_event.wait_for(lock, std::chrono::duration<double>(seconds), [&] { return done; })) {
            std::printf("HANG: %s did not finish within %.0f s\n", what, seconds);
            std::fflush(stdout);
            _exit(3);
        }
    });
    body();
    {
        std::lock_guard<std::mutex> lock(mutex);
        done = true;
    }
    done_event.notify_all();
    watchdog.join();
}

NSString* fresh_dir(NSString* name) {
    NSString* path = [g_root stringByAppendingFormat:@"/%@-%d", name, ++g_counter];
    [[NSFileManager defaultManager] createDirectoryAtPath:path
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    return [path stringByAppendingString:@"/"];
}

void write_text(NSString* path, NSString* text) {
    [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    [text writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil];
}

NSString* read_text(NSString* path) {
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
}

// A data folder: links to the bundle's files (the bundle is never written).
NSString* make_data_dir() {
    NSString* dir = fresh_dir(@"data");
    NSFileManager* manager = [NSFileManager defaultManager];
    for (NSString* name in [manager contentsOfDirectoryAtPath:g_bundle error:nil]) {
        if ([name hasPrefix:@"."]) continue;
        NSString* from = [g_bundle stringByAppendingPathComponent:name];
        NSString* to = [dir stringByAppendingString:name];
        if ([name isEqualToString:@"dictionary_manifest.json"] || [name isEqualToString:@"default.json"]) {
            [manager copyItemAtPath:from toPath:to error:nil];
        } else {
            [manager createSymbolicLinkAtPath:to withDestinationPath:from error:nil];
        }
    }
    return dir;
}

NSString* make_user_dir() {
    NSString* user = fresh_dir(@"user");
    // The package overlay of the Mac app turns the context model off: the same here.
    write_text([user stringByAppendingString:@"default.json"], @"{\"laya\":{\"rank\":false,\"compose\":false,\"next_words\":false}}");
    return user;
}

// A folder for sockets: new, mode 0700 (mkdtemp), short enough for sun_path.
std::string make_socket_dir() {
    const char* parent = std::getenv("TMPDIR");
    std::string base = parent && *parent ? parent : "/private/tmp";
    while (base.size() > 1 && base.back() == '/') base.pop_back();
    if (base.size() > 66) base = "/private/tmp";
    std::string pattern = base + "/zbc-XXXXXX";
    std::vector<char> buffer(pattern.begin(), pattern.end());
    buffer.push_back('\0');
    if (!mkdtemp(buffer.data())) {
        std::perror("mkdtemp");
        _exit(1);
    }
    return buffer.data();
}

void remove_socket_dir(const std::string& dir) {
    [[NSFileManager defaultManager] removeItemAtPath:[NSString stringWithUTF8String:dir.c_str()]
                                               error:nil];
}

id parse_json(NSString* json) {
    if (!json) return nil;
    return [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding]
                                           options:0
                                             error:nil];
}

// A number of a JSON text, nil when it is not there: json_number(text, @"engine", @"page_size").
NSNumber* json_number(NSString* json, NSString* section, NSString* key) {
    id parsed = parse_json(json);
    id value = [parsed isKindOfClass:[NSDictionary class]] ? parsed[section][key] : nil;
    return [value isKindOfClass:[NSNumber class]] ? value : nil;
}
NSNumber* json_number(const std::string& json, NSString* section, NSString* key) {
    return json_number([NSString stringWithUTF8String:json.c_str()], section, key);
}

int page_size_on_disk(NSString* user) {
    NSNumber* value = json_number(read_text([user stringByAppendingString:@"default.json"]),
                                  @"engine", @"page_size");
    return value ? value.intValue : -1;
}

// Every file and folder under `dir`: relative path -> size, change time and inode (a file written
// again, also by a rename over it, differs).
std::map<std::string, std::string> dir_state(NSString* dir) {
    std::map<std::string, std::string> state;
    NSDirectoryEnumerator* walk = [[NSFileManager defaultManager] enumeratorAtPath:dir];
    for (NSString* relative in walk) {
        struct stat info;
        if (lstat([dir stringByAppendingPathComponent:relative].fileSystemRepresentation, &info) != 0) {
            continue;
        }
        state[relative.UTF8String] =
            std::to_string(static_cast<long long>(info.st_size)) + " " +
            std::to_string(static_cast<long long>(info.st_mtimespec.tv_sec)) + "." +
            std::to_string(info.st_mtimespec.tv_nsec) + " " +
            std::to_string(static_cast<long long>(info.st_ctimespec.tv_sec)) + "." +
            std::to_string(info.st_ctimespec.tv_nsec) + " " +
            std::to_string(static_cast<unsigned long long>(info.st_ino));
    }
    return state;
}

// Runs the main run loop (where the bridge's notifications are queued) until `condition` holds.
bool pump_until(const std::function<bool()>& condition, double seconds) {
    const auto end = Clock::now() + std::chrono::duration<double>(seconds);
    while (!condition()) {
        if (Clock::now() > end) return false;
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, true);
    }
    return true;
}

void pump_for(double seconds) {
    const auto end = Clock::now() + std::chrono::duration<double>(seconds);
    while (Clock::now() < end) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, true);
}

// The shell's side of one client: what it remembers between keys.
struct Typist {
    ZYBSession* session = nil;
    ZYBKeyResult* last = nil;
    NSMutableString* committed = [NSMutableString string];

    explicit Typist(ZYBSession* s) : session(s) {}

    ZYBKeyResult* send(uint32_t vk, BOOL up) {
        const BOOL visible = (last.composing || last.predicting) && last.page.items.count > 0;
        ZYBKeyResult* result = [session processKeyCode:vk
                                             modifiers:static_cast<ZYBKeyModifiers>(0)
                                               isKeyUp:up
                                candidateWindowVisible:visible
                                 visibleCandidateCount:static_cast<uint32_t>(last.page.items.count)
                                          wasComposing:last.composing];
        [committed appendString:result.commitText];
        if (!up || result.commitText.length > 0 || result.composing != last.composing ||
            ![result.displayPreedit.text isEqualToString:last.displayPreedit.text]) {
            last = result;
        }
        return result;
    }
    ZYBKeyResult* key(uint32_t vk) {
        ZYBKeyResult* down = send(vk, NO);
        send(vk, YES);
        return down;
    }
    void text(const char* letters) {
        for (const char* p = letters; *p; ++p) {
            key(*p == ' ' ? VK_SPACE : static_cast<uint32_t>(toupper(*p)));
        }
    }
    NSString* first() const { return last.page.items.count ? last.page.items[0].text : @""; }
    void apply(ZYBKeyResult* result) {
        [committed appendString:result.commitText];
        last = result;
    }
};

constexpr ZYBClientCapabilities kMacCapabilities =
    ZYBClientCapabilitySegmentedSelection | ZYBClientCapabilitySegmentedPreeditPresentation;

// Types "nihao", checks the page, commits the first candidate with the space bar. The page size
// seen (0 when nothing came).
NSUInteger type_nihao(ZYBService* service, NSString** committed = nullptr) {
    ZYBSession* session = [service createSessionWithCapabilities:kMacCapabilities];
    if (!session) return 0;
    Typist typist(session);
    typist.apply([session focusIn]);
    typist.text("nihao");
    const NSUInteger count = typist.last.status == ZYBStatusOK ? typist.last.page.items.count : 0;
    NSString* first = typist.first();
    typist.key(VK_SPACE);
    if (committed) *committed = [typist.committed copy];
    if (first.length == 0 || ![typist.committed isEqualToString:first]) {
        [session end];
        return 0;
    }
    [session end];
    return count;
}

// ---- Holding a control handler (StartParams::control_handler_hook) ----

struct Hold {
    std::mutex mutex;
    std::condition_variable event;
    bool armed = false;     // the next handler call waits
    bool entered = false;   // a handler is waiting
    bool released = false;  // it may go on
    int calls = 0;
    std::vector<int> types;
};
Hold g_hold;

void hold_arm() {
    std::lock_guard<std::mutex> lock(g_hold.mutex);
    g_hold.armed = true;
    g_hold.entered = false;
    g_hold.released = false;
}
bool hold_wait_entered(double seconds) {
    std::unique_lock<std::mutex> lock(g_hold.mutex);
    return g_hold.event.wait_for(lock, std::chrono::duration<double>(seconds),
                                 [] { return g_hold.entered; });
}
void hold_release() {
    {
        std::lock_guard<std::mutex> lock(g_hold.mutex);
        g_hold.released = true;
    }
    g_hold.event.notify_all();
}

void (^hold_hook())(NSInteger) {
    return ^(NSInteger type) {
      std::unique_lock<std::mutex> lock(g_hold.mutex);
      ++g_hold.calls;
      g_hold.types.push_back(static_cast<int>(type));
      if (!g_hold.armed) return;
      g_hold.armed = false;
      g_hold.entered = true;
      g_hold.event.notify_all();
      // Bounded: a test that never releases must not hang the handler (and so stop()) for ever.
      g_hold.event.wait_for(lock, std::chrono::seconds(20), [] { return g_hold.released; });
    };
}

// ---- The steps of the exit sequence (StartParams::exit_step_hook) ----

struct ExitSteps {
    std::mutex mutex;
    std::vector<std::string> steps;
    void clear() {
        std::lock_guard<std::mutex> lock(mutex);
        steps.clear();
    }
    std::string joined() {
        std::lock_guard<std::mutex> lock(mutex);
        std::string text;
        for (const std::string& step : steps) text += (text.empty() ? "" : " ") + step;
        return text;
    }
};
ExitSteps g_exit_steps;

// The order of ServerApp::finalize / prepare_user_data_shutdown (ZhiyiBridge.h, -stop).
const char* const kExitOrder =
    "control plugins correction memory translator uni continuation maintenance monitor phrases aux_codes "
    "english_learning experience_log candidate_preferences saver input_state profile_stats patch_handler writer";

// ---- The service ----

ZYBServiceConfiguration* configuration(NSString* data, NSString* user, const std::string& socket_dir,
                                       NSString* channel = @"dev") {
    ZYBServiceConfiguration* config = [[ZYBServiceConfiguration alloc] init];
    config.dataDirectory = data;
    config.userDataDirectory = user;
    config.queryDeadlineMilliseconds = 0;  // the candidates do not depend on the speed
    config.runsBackgroundWorkers = YES;
    config.controlChannel = channel;
    config.controlSocketDirectoryForTesting =
        socket_dir.empty() ? nil : [NSString stringWithUTF8String:socket_dir.c_str()];
    config.controlHandlerHookForTesting = hold_hook();
    config.exitStepHookForTesting = ^(const char* step) {
      std::lock_guard<std::mutex> lock(g_exit_steps.mutex);
      g_exit_steps.steps.push_back(step);
    };
    return config;
}

std::string socket_path(const std::string& dir, const std::string& channel = "dev") {
    return cxxime::control_socket_path(channel, dir);
}

bool path_exists(const std::string& path) {
    struct stat info;
    return lstat(path.c_str(), &info) == 0;
}

// ---- Talking to the server ----

struct Reply {
    int error = 0;  // errno of the transport; 0: `message` is the answer
    cxxime::ControlMessage message;
};

// One frame out, one frame in, over a connection of its own (what a settings window does for a
// mutation; ControlClient has no call that returns the mutation result).
Reply raw_call(const std::string& path, ControlMessageType type, const std::string& payload,
               int timeout_ms = 10000) {
    using namespace cxxime::control_socket;
    Reply reply;
    cxxime::ControlSocketOptions options;
    Fd fd;
    reply.error = connect_socket(path, options, Deadline::after_ms(1000), -1, &fd);
    if (reply.error != 0) return reply;
    std::vector<std::uint8_t> packet;
    if (!cxxime::build_control_packet(type, {}, payload.data(), payload.size(), &packet)) {
        reply.error = EOVERFLOW;
        return reply;
    }
    const Deadline deadline = Deadline::after_ms(timeout_ms);
    reply.error = write_frame(fd.get(), -1, deadline, packet);
    if (reply.error != 0) return reply;
    std::vector<std::uint8_t> in;
    reply.error = read_frame(fd.get(), -1, deadline, &in);
    if (reply.error != 0) return reply;
    if (!cxxime::parse_control_packet(in.data(), in.size(), &reply.message)) reply.error = EILSEQ;
    return reply;
}

struct Mutation {
    int error = 0;  // transport
    bool succeeded = false;
    std::uint32_t code = 0;
    cxxime::ConfigGeneration generation;
};

Mutation mutate(const std::string& path, ControlMessageType type, const std::string& json) {
    Mutation out;
    const Reply reply = raw_call(path, type, json);
    out.error = reply.error;
    if (reply.error != 0) return out;
    cxxime::ControlMutationResult result;
    if (reply.message.type != ControlMessageType::kMutationResult ||
        !cxxime::decode_control_mutation_result(reply.message.payload, &result)) {
        out.error = EILSEQ;
        return out;
    }
    out.succeeded = result.succeeded != 0;
    out.code = result.error_code;
    out.generation = reply.message.generation;
    return out;
}

Mutation patch(const std::string& path, const std::string& json) {
    return mutate(path, ControlMessageType::kPatchUserConfig, json);
}

cxxime::ConfigGeneration ping(const std::string& path, int* error = nullptr) {
    const Reply reply = raw_call(path, ControlMessageType::kPing, "");
    if (error) *error = reply.error;
    if (reply.error != 0 || reply.message.type != ControlMessageType::kPong) return {};
    return reply.message.generation;
}

// A subscriber over a connection of its own: what it was sent, in order.
class RawSubscriber {
public:
    bool start(const std::string& path) {
        using namespace cxxime::control_socket;
        cxxime::ControlSocketOptions options;
        if (connect_socket(path, options, Deadline::after_ms(1000), -1, &fd_) != 0) return false;
        cxxime::ControlSubscribe subscribe;
        subscribe.process_id = static_cast<std::uint32_t>(getpid());
        subscribe.pointer_size = sizeof(void*);
        std::vector<std::uint8_t> packet;
        cxxime::build_control_packet(ControlMessageType::kSubscribe, {}, &subscribe,
                                     sizeof(subscribe), &packet);
        if (write_frame(fd_.get(), -1, Deadline::after_ms(1000), packet) != 0) return false;
        reader_ = std::thread([this] { read_loop(); });
        return true;
    }
    ~RawSubscriber() { stop(); }
    void stop() {
        stop_.signal();
        if (reader_.joinable()) reader_.join();
        fd_.reset();
    }
    // Waits for the n-th snapshot (1-based); false at the deadline or when the connection ended.
    bool wait_for(std::size_t n, double seconds) {
        std::unique_lock<std::mutex> lock(mutex_);
        return event_.wait_for(lock, std::chrono::duration<double>(seconds),
                               [&] { return snapshots_.size() >= n || ended_; }) &&
               snapshots_.size() >= n;
    }
    bool wait_ended(double seconds) {
        std::unique_lock<std::mutex> lock(mutex_);
        return event_.wait_for(lock, std::chrono::duration<double>(seconds), [&] { return ended_; });
    }
    std::vector<cxxime::ControlMessage> snapshots() {
        std::lock_guard<std::mutex> lock(mutex_);
        return snapshots_;
    }
    int end_error() {
        std::lock_guard<std::mutex> lock(mutex_);
        return end_error_;
    }

private:
    void read_loop() {
        using namespace cxxime::control_socket;
        for (;;) {
            std::vector<std::uint8_t> in;
            const int rc = read_frame(fd_.get(), stop_.read_fd(), Deadline::after_ms(-1), &in);
            cxxime::ControlMessage message;
            std::lock_guard<std::mutex> lock(mutex_);
            if (rc != 0 || !cxxime::parse_control_packet(in.data(), in.size(), &message)) {
                ended_ = true;
                end_error_ = rc != 0 ? rc : EILSEQ;
                event_.notify_all();
                return;
            }
            snapshots_.push_back(message);
            event_.notify_all();
        }
    }

    cxxime::control_socket::Fd fd_;
    cxxime::control_socket::Wakeup stop_;
    std::thread reader_;
    std::mutex mutex_;
    std::condition_variable event_;
    std::vector<cxxime::ControlMessage> snapshots_;
    bool ended_ = false;
    int end_error_ = 0;
};

// The request calls of the settings program (send_control_request), decoded.
bool lexicon(const std::string& path, const cxxime::LexiconControlRequest& request,
             cxxime::LexiconControlResult* result, unsigned long* error = nullptr) {
    std::string payload;
    if (!cxxime::encode_lexicon_request(request, &payload)) return false;
    cxxime::ControlMessage response;
    unsigned long code = 0;
    const bool ok = cxxime::send_control_request(ControlMessageType::kLexiconRequest, payload,
                                                 ControlMessageType::kLexiconResult, &response,
                                                 &code, 2000, path, 10000);
    if (error) *error = code;
    return ok && cxxime::decode_lexicon_result(response.payload, result);
}

bool word_lists(const std::string& path, const cxxime::WordListControlRequest& request,
                cxxime::WordListControlResult* result) {
    std::string payload;
    if (!cxxime::encode_word_list_request(request, &payload)) return false;
    cxxime::ControlMessage response;
    unsigned long code = 0;
    return cxxime::send_control_request(ControlMessageType::kWordListRequest, payload,
                                        ControlMessageType::kWordListResult, &response, &code, 2000,
                                        path, 10000) &&
           cxxime::decode_word_list_result(response.payload, result);
}

bool backup(const std::string& path, cxxime::UserBackupOperation operation,
            const std::string& file, std::uint32_t components,
            cxxime::UserBackupControlResult* result) {
    cxxime::UserBackupControlRequest request;
    request.operation = operation;
    request.path = file;
    request.components = components;
    std::string payload;
    if (!cxxime::encode_user_backup_request(request, &payload)) return false;
    cxxime::ControlMessage response;
    unsigned long code = 0;
    return cxxime::send_control_request(ControlMessageType::kUserBackupRequest, payload,
                                        ControlMessageType::kUserBackupResult, &response, &code,
                                        2000, path, 30000) &&
           cxxime::decode_user_backup_result(response.payload, result);
}

// A ControlClient (the settings program's subscriber) that keeps what it was sent.
struct Snapshots {
    std::mutex mutex;
    std::condition_variable event;
    std::vector<std::pair<cxxime::ConfigGeneration, std::string>> seen;

    cxxime::ControlClient::SnapshotHandler handler() {
        return [this](cxxime::ConfigGeneration generation, const std::string& json) {
            std::lock_guard<std::mutex> lock(mutex);
            seen.emplace_back(generation, json);
            event.notify_all();
        };
    }
    bool wait(const std::function<bool(const std::string& json)>& matches, double seconds) {
        std::unique_lock<std::mutex> lock(mutex);
        return event.wait_for(lock, std::chrono::duration<double>(seconds), [&] {
            return !seen.empty() && matches(seen.back().second);
        });
    }
    std::size_t count() {
        std::lock_guard<std::mutex> lock(mutex);
        return seen.size();
    }
    std::pair<cxxime::ConfigGeneration, std::string> last() {
        std::lock_guard<std::mutex> lock(mutex);
        return seen.empty() ? std::pair<cxxime::ConfigGeneration, std::string>{} : seen.back();
    }
};

// The open descriptors of this process: number -> what it is (kind, path; for a Unix socket its
// own and its peer's name), so that a descriptor left behind can be named, not only counted.
std::map<int, std::string> open_descriptors() {
    std::map<int, std::string> open;
    const int limit = static_cast<int>(std::min<long>(getdtablesize(), 4096));
    for (int fd = 0; fd < limit; ++fd) {
        struct stat info;
        if (fcntl(fd, F_GETFD) == -1 || fstat(fd, &info) != 0) continue;
        std::string what;
        switch (info.st_mode & S_IFMT) {
            case S_IFSOCK: what = "socket"; break;
            case S_IFIFO: what = "pipe"; break;
            case S_IFREG: what = "file"; break;
            case S_IFDIR: what = "folder"; break;
            case S_IFCHR: what = "device"; break;
            default: what = "other"; break;
        }
        char path[MAXPATHLEN] = "";
        if (fcntl(fd, F_GETPATH, path) == 0 && path[0]) what += std::string(" ") + path;
        if ((info.st_mode & S_IFMT) == S_IFSOCK) {
            sockaddr_un local = {}, peer = {};
            socklen_t local_size = sizeof(local), peer_size = sizeof(peer);
            if (getsockname(fd, reinterpret_cast<sockaddr*>(&local), &local_size) == 0 &&
                local.sun_family == AF_UNIX) {
                what += std::string(" unix name '") + local.sun_path + "'";
                if (getpeername(fd, reinterpret_cast<sockaddr*>(&peer), &peer_size) == 0) {
                    what += std::string(" peer '") + peer.sun_path + "'";
                } else {
                    what += " no peer";
                }
            }
        }
        what += " inode " + std::to_string(static_cast<unsigned long long>(info.st_ino));
        open[fd] = what;
    }
    return open;
}

// A sanitizer opens descriptors of its own the first time it symbolizes a stack (pipes to atos),
// for a report but also for a report it then suppresses (the suppression is matched against the
// symbolized frames). Symbolizing once at the start makes that happen before anything is counted.
void start_sanitizer_symbolizer() {
#if defined(ZYB_TEST_SANITIZER)
    char frame[256];
    __sanitizer_symbolize_pc(__builtin_return_address(0), "%p %F", frame, sizeof(frame));
#endif
}

ZYBService* start_service(ZYBServiceConfiguration* config) {
    ZYBService* service = [[ZYBService alloc] init];
    NSError* error = nil;
    const bool started = [service startWithConfiguration:config error:&error];
    CHECK(started);
    if (!started) {
        std::printf("  start failed: %s\n", error.localizedDescription.UTF8String);
        return nil;
    }
    return service;
}

// ---------------------------------------------------------------------------------------------
// The tests
// ---------------------------------------------------------------------------------------------

// (1) A subscriber gets the initial snapshot: the service's runtime JSON, revision 1.
void test_subscribe_gets_the_initial_snapshot() {
    const std::string dir = make_socket_dir();
    const std::string path = socket_path(dir);
    ZYBService* service = start_service(configuration(make_data_dir(), make_user_dir(), dir));
    if (!service) return;
    auto core = [service coreForTesting];
    CHECK(core->control_running());
    CHECK(core->control_start_error() == 0);
    CHECK(core->control_socket_path() == path);
    struct stat info;
    CHECK(lstat(path.c_str(), &info) == 0 && S_ISSOCK(info.st_mode) && (info.st_mode & 0777) == 0600);

    Snapshots snapshots;
    cxxime::ControlClient client;
    CHECK(client.start(snapshots.handler(), path));
    CHECK(snapshots.wait([](const std::string&) { return true; }, 5));
    const auto first = snapshots.last();
    CHECK(first.first.revision == 1 && first.first.server_epoch != 0);
    CHECK(!first.second.empty());
    CHECK([[NSString stringWithUTF8String:first.second.c_str()] isEqualToString:service.runtimeConfigJSON]);
    CHECK(json_number(first.second, @"engine", @"page_size").intValue == 7);

    // Typing works while a subscriber is connected.
    CHECK(type_nihao(service) == 7);
    must_finish("client.stop", 5, [&] { client.stop(); });
    must_finish("service stop", 10, [&] { [service stop]; });
    CHECK(!core->control_running());
    CHECK(!path_exists(path));  // the socket file goes with the server
    remove_socket_dir(dir);
}

// (2) A merge patch through the socket is applied: the result, the file on disk, the snapshot to
// the subscribers, configDidChange, runtimeConfigJSON, and the SessionManager (the page size of a
// new composition). And a patch that does not come through the socket (enqueueConfigPatch, the
// path of the menu and the style keys) reaches the subscribers too.
void test_merge_patch_is_applied() {
    const std::string dir = make_socket_dir();
    const std::string path = socket_path(dir);
    NSString* user = make_user_dir();
    ZYBService* service = start_service(configuration(make_data_dir(), user, dir));
    if (!service) return;
    NSMutableArray<NSString*>* changes = [NSMutableArray array];
    service.configDidChange = ^(NSString* json) {
      [changes addObject:json];
    };
    CHECK(type_nihao(service) == 7);

    Snapshots snapshots;
    cxxime::ControlClient client;
    CHECK(client.start(snapshots.handler(), path));
    CHECK(snapshots.wait([](const std::string&) { return true; }, 5));

    const Mutation result = patch(path, "{\"engine\":{\"page_size\":4}}");
    CHECK(result.error == 0 && result.succeeded && result.code == 0);
    CHECK(result.generation.revision == 2);
    CHECK(page_size_on_disk(user) == 4);
    // The laya overlay the file had is kept (a merge, not a replace).
    CHECK([json_number(read_text([user stringByAppendingString:@"default.json"]), @"laya", @"next_words")
        isEqual:@NO]);
    CHECK(snapshots.wait(
        [](const std::string& json) { return json_number(json, @"engine", @"page_size").intValue == 4; },
        5));
    CHECK(snapshots.last().first.revision == 2);
    CHECK(json_number(service.runtimeConfigJSON, @"engine", @"page_size").intValue == 4);
    CHECK(pump_until([&] { return changes.count >= 1; }, 5));
    CHECK(json_number(changes.lastObject, @"engine", @"page_size").intValue == 4);
    CHECK(type_nihao(service) == 4);  // the SessionManager has the new settings

    // The settings program's own path: ControlClient::patch_user_config.
    client.patch_user_config("{\"engine\":{\"page_size\":5}}");
    CHECK(snapshots.wait(
        [](const std::string& json) { return json_number(json, @"engine", @"page_size").intValue == 5; },
        5));
    CHECK(page_size_on_disk(user) == 5);
    CHECK(type_nihao(service) == 5);

    // Not through the socket: the writer's apply handler publishes it.
    const std::size_t before = snapshots.count();
    CHECK([service enqueueConfigPatch:@"{\"engine\":{\"page_size\":6}}"]);
    CHECK(snapshots.wait(
        [](const std::string& json) { return json_number(json, @"engine", @"page_size").intValue == 6; },
        5));
    CHECK(snapshots.count() == before + 1);
    int error = 0;
    CHECK(ping(path, &error).revision == 4 && error == 0);

    // A replace through the one-request call of the settings program: the file becomes exactly
    // the text sent (a key it does not have is gone, not kept as a merge would keep it).
    cxxime::ConfigGeneration generation;
    unsigned long code = 0;
    CHECK(cxxime::replace_user_config("{\"laya\":{\"rank\":false,\"compose\":false,\"next_words\":false},\"style\":{\"font_point\":17}}",
                                      &generation, &code, 2000, path, 10000));
    CHECK(generation.revision == 5 && code == 0);
    CHECK(page_size_on_disk(user) == -1);
    CHECK(json_number(read_text([user stringByAppendingString:@"default.json"]), @"style", @"font_point")
              .intValue == 17);
    CHECK(snapshots.wait(
        [](const std::string& json) { return json_number(json, @"engine", @"page_size").intValue == 7; },
        5));
    CHECK(type_nihao(service) == 7);

    must_finish("client.stop", 5, [&] { client.stop(); });
    must_finish("service stop", 10, [&] { [service stop]; });
    remove_socket_dir(dir);
}

// (3) A patch the writer refuses is answered with the errno of the refusal, and nothing changes:
// not the file, not the snapshot (no new revision, nothing sent to a subscriber), not the engine.
void test_bad_patch_is_refused() {
    const std::string dir = make_socket_dir();
    const std::string path = socket_path(dir);
    NSString* user = make_user_dir();
    ZYBService* service = start_service(configuration(make_data_dir(), user, dir));
    if (!service) return;
    __block int changes = 0;
    service.configDidChange = ^(NSString*) {
      ++changes;
    };
    RawSubscriber subscriber;
    CHECK(subscriber.start(path));
    CHECK(subscriber.wait_for(1, 5));
    NSString* file_before = read_text([user stringByAppendingString:@"default.json"]);
    NSString* json_before = service.runtimeConfigJSON;

    struct Case {
        const char* what;
        ControlMessageType type;
        const char* payload;
        std::uint32_t code;
    };
    const Case cases[] = {
        {"patch that is not JSON", ControlMessageType::kPatchUserConfig, "{\"engine\":", EILSEQ},
        {"patch that is not an object", ControlMessageType::kPatchUserConfig, "[1,2]", EILSEQ},
        {"replace that is not JSON", ControlMessageType::kReplaceUserConfig, "{", EILSEQ},
        {"replace that is not an object", ControlMessageType::kReplaceUserConfig, "\"text\"", EILSEQ},
    };
    for (const Case& c : cases) {
        const Mutation result = mutate(path, c.type, c.payload);
        if (result.error != 0 || result.succeeded || result.code != c.code) {
            std::printf("  %s: transport %d succeeded %d code %u (expected %u)\n", c.what,
                        result.error, result.succeeded ? 1 : 0, result.code, c.code);
        }
        CHECK(result.error == 0 && !result.succeeded && result.code == c.code);
        CHECK(result.generation.revision == 1);
    }
    // A good patch that cannot be written (the user data folder is read only): the errno of the
    // write comes back, not a fixed code.
    chmod(user.fileSystemRepresentation, 0500);
    const Mutation unwritable = patch(path, "{\"engine\":{\"page_size\":8}}");
    chmod(user.fileSystemRepresentation, 0700);
    if (unwritable.succeeded || unwritable.code != EACCES) {
        std::printf("  unwritable folder: transport %d succeeded %d code %u\n", unwritable.error,
                    unwritable.succeeded ? 1 : 0, unwritable.code);
    }
    CHECK(unwritable.error == 0 && !unwritable.succeeded && unwritable.code == EACCES);
    CHECK(unwritable.generation.revision == 1);

    int error = 0;
    CHECK(ping(path, &error).revision == 1 && error == 0);
    CHECK([read_text([user stringByAppendingString:@"default.json"]) isEqualToString:file_before]);
    CHECK([service.runtimeConfigJSON isEqualToString:json_before]);
    pump_for(0.3);
    CHECK(changes == 0);
    CHECK(subscriber.snapshots().size() == 1);
    CHECK(type_nihao(service) == 7);

    // The server is still healthy: a good patch afterwards goes through.
    const Mutation good = patch(path, "{\"engine\":{\"page_size\":8}}");
    CHECK(good.error == 0 && good.succeeded && good.generation.revision == 2);
    CHECK(subscriber.wait_for(2, 5));
    must_finish("service stop", 10, [&] { [service stop]; });
    CHECK(subscriber.wait_ended(5));
    subscriber.stop();
    remove_socket_dir(dir);
}

// (4) Lexicon and word list requests are answered by the handlers of the core's SessionManager:
// a word added through the socket is found by a query through the socket and is typed.
// (5) A backup export through the socket writes an archive that an inspect reads back.
void test_requests() {
    const std::string dir = make_socket_dir();
    const std::string path = socket_path(dir);
    NSString* user = make_user_dir();
    ZYBService* service = start_service(configuration(make_data_dir(), user, dir));
    if (!service) return;

    cxxime::LexiconControlRequest query;
    query.operation = cxxime::LexiconOperation::kQuery;
    query.kind = cxxime::UserDictKind::PINYIN;
    query.limit = 16;
    cxxime::LexiconControlResult result;
    CHECK(lexicon(path, query, &result));
    CHECK(result.operation == cxxime::LexiconOperation::kQuery && result.succeeded);
    CHECK(result.query.entries.empty());

    cxxime::LexiconControlRequest add;
    add.operation = cxxime::LexiconOperation::kAdd;
    add.kind = cxxime::UserDictKind::PINYIN;
    add.text = "智弈测词";
    add.code = "zhiyiceci";
    result = {};
    CHECK(lexicon(path, add, &result));
    CHECK(result.operation == cxxime::LexiconOperation::kAdd && result.succeeded);
    result = {};
    CHECK(lexicon(path, query, &result));
    CHECK(result.succeeded && result.query.entries.size() == 1 &&
          result.query.entries[0].text == "智弈测词");
    // The engine of a session types it: the lexicon is the SessionManager's.
    ZYBSession* session = [service createSessionWithCapabilities:kMacCapabilities];
    Typist typist(session);
    typist.apply([session focusIn]);
    typist.text("zhiyiceci");
    bool found = false;
    for (ZYBCandidate* candidate in typist.last.page.items) {
        if ([candidate.text isEqualToString:@"智弈测词"]) found = true;
    }
    CHECK(found);
    typist.key(VK_ESCAPE);
    [session end];

    cxxime::WordListControlRequest list;
    list.operation = cxxime::WordListOperation::kList;
    cxxime::WordListControlResult lists;
    CHECK(word_lists(path, list, &lists));
    CHECK(lists.operation == cxxime::WordListOperation::kList && lists.succeeded && lists.lists.empty());
    cxxime::WordListControlRequest words;
    words.operation = cxxime::WordListOperation::kQueryWords;
    words.limit = 10;
    cxxime::WordListControlResult page;
    CHECK(word_lists(path, words, &page));
    CHECK(page.operation == cxxime::WordListOperation::kQueryWords && page.succeeded && page.total == 0);

    // (5) Export, then inspect the archive.
    const std::string archive = std::string(g_root.UTF8String) + "/export-" +
                                std::to_string(++g_counter) + ".zybackup";
    cxxime::UserBackupControlResult exported;
    CHECK(backup(path, cxxime::UserBackupOperation::kExport, archive,
                 cxxime::kPortableUserBackupComponents, &exported));
    CHECK(exported.operation == cxxime::UserBackupOperation::kExport && exported.succeeded);
    if (!exported.succeeded) std::printf("  export error %u\n", exported.error_code);
    struct stat info;
    CHECK(stat(archive.c_str(), &info) == 0 && S_ISREG(info.st_mode) && info.st_size > 0);
    cxxime::UserBackupControlResult inspected;
    CHECK(backup(path, cxxime::UserBackupOperation::kInspect, archive, 0, &inspected));
    CHECK(inspected.operation == cxxime::UserBackupOperation::kInspect && inspected.succeeded);
    CHECK(inspected.summary.entry_count == exported.summary.entry_count &&
          inspected.summary.entry_count > 0);
    CHECK(inspected.summary.components == exported.summary.components);

    must_finish("service stop", 10, [&] { [service stop]; });
    unlink(archive.c_str());
    remove_socket_dir(dir);
}

// (16) Windows 1.9.6: what the settings program asks of the word lists with alternatives, the phrase templates and
// the applications' own input states.
void test_lists_and_applications() {
    const std::string dir = make_socket_dir();
    const std::string path = socket_path(dir);
    NSString* user = make_user_dir();
    ZYBService* service = start_service(configuration(make_data_dir(), user, dir));
    if (!service) return;
    using nlohmann::json;
    const auto ask = [&](const json& request) {
        const Reply reply = raw_call(path, ControlMessageType::kListToolsRequest, request.dump());
        CHECK(reply.error == 0 && reply.message.type == ControlMessageType::kListToolsResult);
        return json::parse(reply.message.payload, nullptr, false);
    };
    const std::string file = std::string(g_root.UTF8String) + "/list-" + std::to_string(++g_counter) + ".txt";
    write_text(@(file.c_str()), @"开心\t开心呀呀\n");
    json answer = ask({{"operation", "open"}, {"path", file}, {"name", "mine.txt"}});
    CHECK(answer.value("ok", false) && answer.value("mixed", false) && answer.value("total", -1) == 0);
    answer = ask({{"operation", "preview"}, {"token", answer.value("token", "")}});
    CHECK(answer.value("ok", false));
    answer = ask({{"operation", "import"}, {"token", answer.value("token", "")}});
    CHECK(answer.value("ok", false) && answer["result"]["list"]["name"] == "mine");
    unlink(file.c_str());
    answer = ask({{"operation", "template"}, {"text", ""}, {"outputs", {"你好"}}});
    CHECK(answer.value("ok", false) && answer["texts"] == json::array({"你好"}));

    // Off: one state for every application. On: each its own, also in a session that was there before.
    ZYBSession* editor = [service createSessionWithCapabilities:kMacCapabilities applicationIdentifier:@"org.example.Editor"];
    ZYBSession* chat = [service createSessionWithCapabilities:kMacCapabilities];
    [chat setApplicationIdentifier:@"org.example.Chat"];
    CHECK([editor setLanguage:ZYBLanguageEnglish].status == ZYBStatusOK);
    CHECK(!chat.status.imeStatus.chineseMode);
    CHECK([editor setLanguage:ZYBLanguageSimplified].status == ZYBStatusOK);
    const Mutation on = mutate(path, ControlMessageType::kPatchUserConfig, R"({"languages": {"memory_scope": "app"}})");
    CHECK(on.error == 0 && on.succeeded);
    CHECK([editor setLanguage:ZYBLanguageEnglish].status == ZYBStatusOK);
    CHECK(!editor.status.imeStatus.chineseMode && chat.status.imeStatus.chineseMode);
    // A password box: nothing of it stays.
    CHECK([chat setPrivateInput:YES]);
    CHECK([chat setLanguage:ZYBLanguageEnglish].status == ZYBStatusOK);
    CHECK(!chat.status.imeStatus.chineseMode);
    CHECK([chat setPrivateInput:NO] && chat.status.imeStatus.chineseMode);
    [service saveTick];
    NSString* states = [NSString stringWithContentsOfFile:[user stringByAppendingString:@"local/app_languages.json"]
                                                 encoding:NSUTF8StringEncoding error:nil];
    CHECK(states.length > 0 && ![states containsString:@"xample"]);
    CHECK(json::parse(states.UTF8String ?: "{}")["apps"].size() == 1);

    const Mutation cleared = mutate(path, ControlMessageType::kClearAppLanguages, "");
    CHECK(cleared.error == 0 && cleared.succeeded && cleared.code == 0);
    CHECK(editor.status.imeStatus.chineseMode);
    CHECK(raw_call(path, ControlMessageType::kClearAppLanguages, "x").error != 0);  // it takes nothing

    [editor end];
    [chat end];
    must_finish("service stop", 10, [&] { [service stop]; });
    remove_socket_dir(dir);
}

// (6a) Stop while a mutation is in flight: the exit sequence waits for it (the handler is held in
// the hook until stop has begun), the settings writer is still running when it goes on, so the
// mutation succeeds and is on disk; stop returns as soon as the handler did. A subscriber is
// connected meanwhile and sees the end of the connection. The server is stopped first: while the
// handler is held, nothing else of the exit sequence has run, by its steps (only "control" has
// begun: not the continuation workers, the maintenance, the dictionary monitor, the phrase
// watcher, nor any save) and by the files (the English learning and the candidate preferences,
// both learned just before the stop, are not written while it is held; they are after). The
// whole order of the exit sequence is pinned as well.
void test_stop_with_a_mutation_in_flight() {
    const std::string dir = make_socket_dir();
    const std::string path = socket_path(dir);
    NSString* user = make_user_dir();
    ZYBService* service = start_service(configuration(make_data_dir(), user, dir));
    if (!service) return;
    auto core = [service coreForTesting];
    Snapshots snapshots;
    cxxime::ControlClient client;
    CHECK(client.start(snapshots.handler(), path));
    CHECK(snapshots.wait([](const std::string&) { return true; }, 5));

    hold_arm();
    Mutation result;
    std::thread requester([&] { result = patch(path, "{\"engine\":{\"page_size\":5}}"); });
    CHECK(hold_wait_entered(5));
    // Picks that the exit sequence saves (the forced candidate preference save writes
    // learning_pinyin.tsv). The save worker writes them on its own only 1.5 s after the last
    // pick (SharedResources::save_candidate_preferences): not while the handler is held. (Other
    // files, input_state.json, the save worker writes at its next tick: they are not looked at.)
    Clock::time_point picked;  // the first pick: the save worker's own save is due 1.5 s after the last
    Clock::time_point worded;  // the English word: its own save is due 3 s later
    {
        ZYBSession* session = [service createSessionWithCapabilities:kMacCapabilities];
        Typist typist(session);
        typist.apply([session focusIn]);
        typist.text("shi");
        typist.key('3');
        // From the first pick: the save is due 1.5 s after the last recorded pick, and which of
        // the later keys record one is not this test's business (the earliest is the safe side).
        picked = Clock::now();
        typist.text("zhongguo");
        typist.key('2');
        CHECK(typist.committed.length >= 2);
        // An English word that is not in the dictionary, committed as typed: the English learning
        // keeps it (record_kept) and saves it 3 s later on its own (EnglishLearning kSaveDelay)
        // or at its close in the exit sequence.
        CHECK([session toggleChinese].imeStatus.chineseMode == NO);
        CHECK([session setEnglishWords:YES].imeStatus.englishWords);
        const NSUInteger before_english = typist.committed.length;
        typist.text("zqxvlorp");
        typist.key(VK_SPACE);
        worded = Clock::now();
        CHECK([[typist.committed substringFromIndex:before_english] hasPrefix:@"zqxvlorp"]);
        [session end];
    }
    auto state_of = [&](const char* name) {
        const auto state = dir_state(user);
        const auto found = state.find(name);
        return found == state.end() ? std::string("none") : found->second;
    };
    auto learning = [&] { return state_of("learning_pinyin.tsv"); };
    auto english = [&] { return state_of("learning_english.json"); };
    const std::string learning_before = learning();
    const std::string english_before = english();
    std::string english_during;
    std::string steps_during;
    g_exit_steps.clear();
    std::string learning_during;
    double during_ms = 0;  // from the first pick to learning_during
    double during_word_ms = 0;  // from the English word to english_during
    const int kHoldMs = 400;
    std::thread releaser([&] {
        std::this_thread::sleep_for(std::chrono::milliseconds(kHoldMs));
        learning_during = learning();  // stop has run for kHoldMs, the handler is still held
        english_during = english();
        steps_during = g_exit_steps.joined();
        during_ms = ms_since(picked);
        during_word_ms = ms_since(worded);
        hold_release();
    });
    const auto begin = Clock::now();
    must_finish("stop with a mutation in flight", 15, [&] { [service stop]; });
    const double stop_ms = ms_since(begin);
    releaser.join();
    requester.join();
    std::printf("stop with a mutation in flight: %.0f ms (handler held %d ms after stop began)\n",
                stop_ms, kHoldMs);
    CHECK(stop_ms >= kHoldMs - 50);  // it waited for the handler ...
    CHECK(stop_ms < kHoldMs + 1000);  // ... and not much more (433-475 ms seen, TSan too)
    // Nothing of the exit sequence ran while the handler was held: by the steps (exact, whatever
    // the speed of the machine) ...
    CHECK(steps_during == "control");
    if (steps_during != "control") std::printf("  steps while the handler was held: %s\n", steps_during.c_str());
    CHECK(g_exit_steps.joined() == kExitOrder);
    if (g_exit_steps.joined() != kExitOrder) std::printf("  exit steps: %s\n", g_exit_steps.joined().c_str());
    // ... and by the files. (Each file is judged only while its own timed save cannot have come
    // due: the save worker saves the picks 1.5 s after the last pick, the English learning saves
    // the word 3 s after it. A slow machine, TSan, prints "not judged" instead.)
    if (during_ms < 1300) {
        CHECK(learning_during == learning_before);
        if (learning_during != learning_before) {
            std::printf("  written while the handler was held: learning_pinyin.tsv %s -> %s\n",
                        learning_before.c_str(), learning_during.c_str());
        }
    } else {
        std::printf("  learning_pinyin.tsv not judged: %.0f ms from the first pick\n", during_ms);
    }
    if (during_word_ms < 2700) {
        CHECK(english_during == english_before);
        if (english_during != english_before) {
            std::printf("  written while the handler was held: learning_english.json %s -> %s\n",
                        english_before.c_str(), english_during.c_str());
        }
    } else {
        std::printf("  learning_english.json not judged: %.0f ms from the word\n", during_word_ms);
    }
    // ... and they were written after: the checks above can fail.
    // (A slow machine may have saved them on its own before the stop: then the exit sequence has
    // nothing new to write, and only "they are on disk" is checked.)
    const std::string learning_after = learning();
    CHECK(learning_after != "none");
    if (learning_before == "none") {
        CHECK(learning_after != learning_before);
    } else {
        std::printf("  learning_pinyin.tsv was saved before the stop: the exit save is not judged\n");
    }
    const std::string english_after = english();
    CHECK(english_after != "none");
    if (english_before == "none") {
        CHECK(english_after != english_before);
    } else {
        std::printf("  learning_english.json was saved before the stop: the exit save is not judged\n");
    }
    CHECK([read_text([user stringByAppendingString:@"learning_english.json"]) containsString:@"zqxvlorp"]);
    CHECK(result.error == 0 && result.succeeded);
    if (!result.succeeded) std::printf("  in-flight mutation: transport %d code %u\n", result.error, result.code);
    CHECK(page_size_on_disk(user) == 5);
    CHECK(!core->control_running());
    CHECK(!path_exists(path));
    int error = 0;
    ping(path, &error);
    CHECK(error == ENOENT || error == ECONNREFUSED);
    must_finish("client.stop after the server went", 5, [&] { client.stop(); });
    remove_socket_dir(dir);
}

// (6b) Stop while a lexicon request is in flight, with a subscriber, a client that sent half a
// frame and an idle connection: every one is woken, stop returns promptly; the request is
// answered (the SessionManager is still there when the handler goes on).
void test_stop_with_a_request_in_flight() {
    const std::string dir = make_socket_dir();
    const std::string path = socket_path(dir);
    ZYBService* service = start_service(configuration(make_data_dir(), make_user_dir(), dir));
    if (!service) return;

    RawSubscriber subscriber;
    CHECK(subscriber.start(path));
    CHECK(subscriber.wait_for(1, 5));
    using namespace cxxime::control_socket;
    cxxime::ControlSocketOptions options;
    Fd half, idle;
    CHECK(connect_socket(path, options, Deadline::after_ms(1000), -1, &half) == 0);
    CHECK(connect_socket(path, options, Deadline::after_ms(1000), -1, &idle) == 0);
    std::vector<std::uint8_t> packet;
    cxxime::build_control_packet(ControlMessageType::kPing, {}, nullptr, 0, &packet);
    CHECK(::write(half.get(), packet.data(), 10) == 10);  // a header cut in the middle

    hold_arm();
    cxxime::LexiconControlResult result;
    bool answered = false;
    std::thread requester([&] {
        cxxime::LexiconControlRequest query;
        query.operation = cxxime::LexiconOperation::kQuery;
        answered = lexicon(path, query, &result);
    });
    CHECK(hold_wait_entered(5));
    std::thread releaser([&] {
        std::this_thread::sleep_for(std::chrono::milliseconds(200));
        hold_release();
    });
    const auto begin = Clock::now();
    must_finish("stop with a request in flight", 15, [&] { [service stop]; });
    const double stop_ms = ms_since(begin);
    releaser.join();
    requester.join();
    std::printf("stop with a request in flight and 3 other connections: %.0f ms\n", stop_ms);
    // The handler is released 200 ms after stop began: stop waited for it, and the other three
    // connections did not make it wait more (208-226 ms seen, TSan too).
    CHECK(stop_ms >= 150 && stop_ms < 1000);
    CHECK(answered && result.succeeded);
    CHECK(subscriber.wait_ended(5));
    CHECK(subscriber.snapshots().size() == 1);
    subscriber.stop();
    // The server closed the other two.
    char byte = 0;
    CHECK(::read(half.get(), &byte, 1) <= 0);
    CHECK(::read(idle.get(), &byte, 1) <= 0);
    remove_socket_dir(dir);
}

// (6d) When the settings writer's apply fails (StartParams::fail_apply_for_testing), nothing is
// published: no snapshot to a subscriber, no configDidChange, runtimeConfigJSON and the engine as
// they were. The next patch that applies is published (the check can see a publication).
void test_apply_failure_publishes_nothing() {
    const std::string dir = make_socket_dir();
    const std::string path = socket_path(dir);
    NSString* user = make_user_dir();
    ZYBServiceConfiguration* config = configuration(make_data_dir(), user, dir);
    auto failing = std::make_shared<std::atomic<bool>>(false);
    config.failApplyForTesting = ^BOOL {
      return failing->load() ? YES : NO;
    };
    ZYBService* service = start_service(config);
    if (!service) return;
    auto changes = std::make_shared<int>(0);
    service.configDidChange = ^(NSString*) {
      ++*changes;
    };
    RawSubscriber subscriber;
    CHECK(subscriber.start(path));
    CHECK(subscriber.wait_for(1, 5));
    NSString* json_before = service.runtimeConfigJSON;

    failing->store(true);
    CHECK([service enqueueConfigPatch:@"{\"engine\":{\"page_size\":4}}"]);
    // The writer has prepared, written and (not) applied it when the file has the new value.
    CHECK(pump_until([&] { return page_size_on_disk(user) == 4; }, 5));
    pump_for(0.5);
    CHECK(*changes == 0);
    CHECK(subscriber.snapshots().size() == 1);
    CHECK([service.runtimeConfigJSON isEqualToString:json_before]);
    CHECK(type_nihao(service) == 7);
    int error = 0;
    CHECK(ping(path, &error).revision == 1 && error == 0);

    failing->store(false);
    CHECK([service enqueueConfigPatch:@"{\"engine\":{\"page_size\":5}}"]);
    CHECK(subscriber.wait_for(2, 5));
    CHECK(pump_until([&] { return *changes == 1; }, 5));
    CHECK(json_number(service.runtimeConfigJSON, @"engine", @"page_size").intValue == 5);
    CHECK(type_nihao(service) == 5);
    must_finish("service stop", 10, [&] { [service stop]; });
    subscriber.stop();
    remove_socket_dir(dir);
}

// (6c) Stop with no handler running returns promptly, also with many clients hammering it; no
// descriptor is left behind over start/stop cycles (the dictionaries the engine keeps open are
// counted in the first cycle).
void test_stop_under_load_and_descriptors() {
    NSString* data = make_data_dir();
    std::vector<std::map<int, std::string>> counts;
    for (int cycle = 0; cycle < 3; ++cycle) {
        @autoreleasepool {
            const std::string dir = make_socket_dir();
            const std::string path = socket_path(dir);
            ZYBService* service = start_service(configuration(data, make_user_dir(), dir));
            if (!service) return;
            std::atomic<bool> running{true};
            std::atomic<int> answered{0};
            std::vector<std::thread> threads;
            for (int t = 0; t < 4; ++t) {
                threads.emplace_back([&, t] {
                    int i = 0;
                    while (running.load()) {
                        if (t % 2 == 0) {
                            cxxime::LexiconControlRequest query;
                            query.operation = cxxime::LexiconOperation::kQuery;
                            cxxime::LexiconControlResult result;
                            if (lexicon(path, query, &result) && result.succeeded) answered.fetch_add(1);
                        } else {
                            const Mutation m = patch(path, ++i % 2 ? "{\"style\":{\"font_point\":15}}"
                                                                   : "{\"style\":{\"font_point\":16}}");
                            if (m.error == 0 && m.succeeded) answered.fetch_add(1);
                        }
                    }
                });
            }
            Snapshots snapshots;
            cxxime::ControlClient client;
            CHECK(client.start(snapshots.handler(), path));
            CHECK(snapshots.wait([](const std::string&) { return true; }, 5));
            std::this_thread::sleep_for(std::chrono::milliseconds(400));
            const auto begin = Clock::now();
            must_finish("stop under load", 60, [&] { [service stop]; });
            const double stop_ms = ms_since(begin);
            running = false;
            for (auto& thread : threads) thread.join();
            must_finish("client.stop", 5, [&] { client.stop(); });
            // Stop waits for the handlers in flight (patches that wait for the writer, which
            // writes with fsync): milliseconds normally, much longer under ThreadSanitizer on a
            // loaded machine. Only "it ends" (must_finish) is checked here;
            // promptness is checked by the two tests above, where the handler in flight is held
            // for a known time.
            std::printf("stop under load (cycle %d): %.0f ms, %d answers before\n", cycle, stop_ms,
                        answered.load());
            CHECK(answered.load() > 4);
            CHECK(!path_exists(path));
            service = nil;
            remove_socket_dir(dir);
        }
        auto now = open_descriptors();
        // A descriptor closed by a thread that is still ending would be counted: wait a little
        // for the count to settle (a descriptor that is left behind stays).
        if (cycle > 0 && now.size() != counts[0].size()) {
            pump_until([&] { return (now = open_descriptors()).size() == counts[0].size(); }, 3);
        }
        counts.push_back(now);
    }
    std::printf("descriptors after each cycle: %zu %zu %zu\n", counts[0].size(), counts[1].size(),
                counts[2].size());
    for (int cycle = 1; cycle < 3; ++cycle) {
        CHECK(counts[cycle].size() == counts[0].size());
        for (const auto& item : counts[cycle]) {
            const auto before = counts[0].find(item.first);
            if (before == counts[0].end() || before->second != item.second) {
                std::printf("  cycle %d: descriptor %d not there after cycle 0: %s\n", cycle,
                            item.first, item.second.c_str());
            }
        }
        for (const auto& item : counts[0]) {
            if (counts[cycle].count(item.first) == 0) {
                std::printf("  cycle %d: descriptor %d of cycle 0 is gone: %s\n", cycle, item.first,
                            item.second.c_str());
            }
        }
    }
}

// (7) A second input method process on the same channel (the old one still running) neither takes
// over nor removes the socket of the first; it starts and types without a control server. The
// first goes on serving its subscriber.
void test_second_core_does_not_take_over() {
    const std::string dir = make_socket_dir();
    const std::string path = socket_path(dir);
    NSString* data = make_data_dir();
    ZYBService* service = start_service(configuration(data, make_user_dir(), dir));
    if (!service) return;
    RawSubscriber subscriber;
    CHECK(subscriber.start(path));
    CHECK(subscriber.wait_for(1, 5));
    struct stat before, after;
    CHECK(lstat(path.c_str(), &before) == 0);

    NSString* child_user = make_user_dir();
    std::vector<std::string> args = {g_self, "--second-core", data.UTF8String, child_user.UTF8String, dir};
    std::vector<char*> argv;
    for (auto& arg : args) argv.push_back(arg.data());
    argv.push_back(nullptr);
    pid_t pid = 0;
    CHECK(posix_spawn(&pid, g_self.c_str(), nullptr, nullptr, argv.data(), environ) == 0);
    int status = 0;
    must_finish("the second core's process", 60, [&] { waitpid(pid, &status, 0); });
    CHECK(WIFEXITED(status) && WEXITSTATUS(status) == 0);
    if (!WIFEXITED(status) || WEXITSTATUS(status) != 0) std::printf("  child status %d\n", status);

    // Same socket file, still answering, the subscriber still served.
    CHECK(lstat(path.c_str(), &after) == 0 && after.st_ino == before.st_ino && after.st_dev == before.st_dev);
    const Mutation result = patch(path, "{\"engine\":{\"page_size\":6}}");
    CHECK(result.error == 0 && result.succeeded);
    CHECK(subscriber.wait_for(2, 5));
    CHECK(type_nihao(service) == 6);
    must_finish("service stop", 10, [&] { [service stop]; });
    subscriber.stop();
    remove_socket_dir(dir);
}

// The child process of test 7.
int run_second_core(const char* data, const char* user, const char* dir) {
    ZYBService* service = [[ZYBService alloc] init];
    NSError* error = nil;
    if (![service startWithConfiguration:configuration([NSString stringWithUTF8String:data],
                                                       [NSString stringWithUTF8String:user], dir)
                                   error:&error]) {
        std::printf("second core: did not start\n");
        return 10;
    }
    auto core = [service coreForTesting];
    if (core->control_running()) return 11;
    if (core->control_start_error() != EADDRINUSE) {
        std::printf("second core: control error %d\n", core->control_start_error());
        return 12;
    }
    if (core->control_socket_path() != socket_path(dir)) {
        std::printf("second core: socket path '%s'\n", core->control_socket_path().c_str());
        return 14;  // the path it tried is kept also when the start failed
    }
    NSString* committed = nil;
    if (type_nihao(service, &committed) != 7 || committed.length == 0) return 13;
    [service stop];
    return 0;
}

// A control server that cannot start does not stop the engine: a folder that is not private, a
// channel that is not a name, a socket path that is taken by a file. No channel, or no background
// workers: no server, no socket. And the socket is taken again after a stop (a second start in the
// same process).
void test_control_failures_do_not_stop_typing() {
    NSString* data = make_data_dir();
    struct Case {
        const char* what;
        NSString* channel;
        mode_t mode;
        bool file_at_path;
        int error;
    };
    const Case cases[] = {
        {"folder open to others", @"dev", 0755, false, EACCES},
        {"channel that is not a name", @"Dev/../x", 0700, false, EINVAL},
        {"a file at the socket path", @"dev", 0700, true, EEXIST},
        {"no channel", @"", 0700, false, 0},
    };
    for (const Case& c : cases) {
        const std::string dir = make_socket_dir();
        chmod(dir.c_str(), c.mode);
        if (c.file_at_path) {
            const int fd = open(socket_path(dir).c_str(), O_CREAT | O_WRONLY, 0600);
            close(fd);
        }
        ZYBService* service = start_service(configuration(data, make_user_dir(), dir, c.channel));
        if (!service) continue;
        auto core = [service coreForTesting];
        if (core->control_running() || core->control_start_error() != c.error) {
            std::printf("  %s: running %d error %d\n", c.what, core->control_running() ? 1 : 0,
                        core->control_start_error());
        }
        CHECK(!core->control_running());
        CHECK(core->control_start_error() == c.error);
        // The path it tried, also when the start failed (none when the channel is not a name).
        CHECK(core->control_socket_path() == (c.error == EINVAL || c.error == 0 ? std::string()
                                                                                : socket_path(dir)));
        if (core->control_socket_path() != (c.error == EINVAL || c.error == 0 ? std::string()
                                                                             : socket_path(dir))) {
            std::printf("  %s: socket path '%s'\n", c.what, core->control_socket_path().c_str());
        }
        CHECK(service.isRunning);
        CHECK(type_nihao(service) == 7);
        CHECK([service enqueueConfigPatch:@"{\"engine\":{\"page_size\":5}}"]);
        CHECK(pump_until([&] { return json_number(service.runtimeConfigJSON, @"engine", @"page_size").intValue == 5; }, 5));
        must_finish("service stop", 10, [&] { [service stop]; });
        if (!c.file_at_path) CHECK(!path_exists(socket_path(dir)));
        chmod(dir.c_str(), 0700);
        remove_socket_dir(dir);
    }

    // Background workers off (the tests that drive the saves themselves): no server.
    {
        const std::string dir = make_socket_dir();
        ZYBServiceConfiguration* config = configuration(data, make_user_dir(), dir);
        config.runsBackgroundWorkers = NO;
        ZYBService* service = start_service(config);
        if (service) {
            CHECK(![service coreForTesting]->control_running());
            CHECK(!path_exists(socket_path(dir)));
            CHECK(type_nihao(service) == 7);
            [service stop];
        }
        remove_socket_dir(dir);
    }

    // Stop, start again in the same process: the socket is made again and answers.
    {
        const std::string dir = make_socket_dir();
        const std::string path = socket_path(dir);
        ZYBService* service = start_service(configuration(data, make_user_dir(), dir));
        if (service) {
            int error = 0;
            CHECK(ping(path, &error).revision == 1 && error == 0);
            [service stop];
            CHECK(!path_exists(path));
            NSError* start_error = nil;
            CHECK([service startWithConfiguration:configuration(data, make_user_dir(), dir)
                                            error:&start_error]);
            CHECK([service coreForTesting]->control_running());
            CHECK(ping(path, &error).revision == 1 && error == 0);
            CHECK(type_nihao(service) == 7);
            [service stop];
            CHECK(!path_exists(path));
        }
        remove_socket_dir(dir);
    }
}

// The socket path choice (zyb::control_socket_path_for, the only place Core::start takes it from):
// with no folder given, the user's temporary folder (confstr(_CS_DARWIN_USER_TEMP_DIR), read here
// on its own), never another one; with a folder, that folder. Only the path is computed: nothing is
// bound in the user's folder.
void test_socket_path_choice() {
    char buffer[PATH_MAX] = "";
    const size_t needed = confstr(_CS_DARWIN_USER_TEMP_DIR, buffer, sizeof(buffer));
    CHECK(needed > 1 && needed <= sizeof(buffer));
    std::string temp = buffer;
    if (!temp.empty() && temp.back() != '/') temp.push_back('/');
    CHECK(temp.size() > 1 && temp[0] == '/');
    CHECK(zyb::control_socket_path_for("dev", "") == temp + "zhiyi-dev.sock");
    CHECK(zyb::control_socket_path_for("release", "") == temp + "zhiyi-release.sock");
    if (zyb::control_socket_path_for("dev", "") != temp + "zhiyi-dev.sock") {
        std::printf("  default path '%s', expected in '%s'\n",
                    zyb::control_socket_path_for("dev", "").c_str(), temp.c_str());
    }
    const std::string dir = make_socket_dir();
    CHECK(zyb::control_socket_path_for("dev", dir) == dir + "/zhiyi-dev.sock");
    CHECK(zyb::control_socket_path_for("release", dir) == dir + "/zhiyi-release.sock");
    CHECK(zyb::control_socket_path_for("Dev/../x", "").empty());
    CHECK(zyb::control_socket_path_for("Dev/../x", dir).empty());
    CHECK(zyb::control_socket_path_for("", dir).empty());
    remove_socket_dir(dir);
}

// ---- Typing latency while patches stream in (--bench; numbers only) ----

struct Stats {
    double median = 0, p99 = 0, worst = 0;
    std::size_t keys = 0;
};

Stats key_latency(ZYBService* service, double seconds) {
    std::vector<double> samples;
    ZYBSession* session = [service createSessionWithCapabilities:kMacCapabilities];
    Typist typist(session);
    typist.apply([session focusIn]);
    const auto end = Clock::now() + std::chrono::duration<double>(seconds);
    while (Clock::now() < end) {
        @autoreleasepool {
            for (const char* p = "nihao"; *p; ++p) {
                const auto begin = Clock::now();
                typist.key(static_cast<uint32_t>(toupper(*p)));
                samples.push_back(ms_since(begin));
            }
            const auto begin = Clock::now();
            typist.key(VK_ESCAPE);
            samples.push_back(ms_since(begin));
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0, true);  // configDidChange
        }
    }
    [session end];
    std::sort(samples.begin(), samples.end());
    Stats stats;
    stats.keys = samples.size();
    if (!samples.empty()) {
        stats.median = samples[samples.size() / 2];
        stats.p99 = samples[std::min(samples.size() - 1, samples.size() * 99 / 100)];
        stats.worst = samples.back();
    }
    return stats;
}

int run_bench(double seconds) {
    const std::string dir = make_socket_dir();
    const std::string path = socket_path(dir);
    ZYBService* service = start_service(configuration(make_data_dir(), make_user_dir(), dir));
    if (!service) return 1;
    key_latency(service, 1.0);  // warm up
    const Stats quiet = key_latency(service, seconds);

    std::atomic<bool> running{true};
    std::atomic<int> applied{0};
    std::thread patcher([&] {
        int i = 0;
        while (running.load()) {
            // Alternating values: each one is a real change, written to disk and applied to the
            // SessionManager (as the settings window does while a slider moves).
            const Mutation m = patch(path, ++i % 2 ? "{\"engine\":{\"page_size\":6}}"
                                                   : "{\"engine\":{\"page_size\":7}}");
            if (m.error == 0 && m.succeeded) applied.fetch_add(1);
        }
    });
    const Stats busy = key_latency(service, seconds);
    running = false;
    patcher.join();
    std::printf("typing latency per key (process_key down+up), %.0f s each:\n", seconds);
    std::printf("  no patches:        %zu keys, median %.3f ms, p99 %.3f ms, worst %.2f ms\n",
                quiet.keys, quiet.median, quiet.p99, quiet.worst);
    std::printf("  patches streaming: %zu keys, median %.3f ms, p99 %.3f ms, worst %.2f ms "
                "(%d patches applied, %.0f/s)\n",
                busy.keys, busy.median, busy.p99, busy.worst, applied.load(), applied.load() / seconds);
    [service stop];
    remove_socket_dir(dir);
    return 0;
}

// The "the settings need the context model, but it is not built" log is for builds without the model
// only (ZYBCore.mm; the bridge is compiled with ZYB_LAYA_MODEL_BUILT from ZHIYI_LAYA), and only when one
// of the three switches (issue #95: laya.rank, laya.compose, laya.next_words) needs the built-in model.
// The start itself is asked what it logged. (No model is loaded: no session is made.)
void test_laya_log_only_without_the_model() {
    CHECK(zyb::laya_model_built() == (ZYB_TEST_EXPECT_LAYA != 0));
    CHECK(zyb::laya_model_needs_log(true) == (ZYB_TEST_EXPECT_LAYA == 0));
    CHECK(!zyb::laya_model_needs_log(false));
    const std::pair<NSString*, bool> cases[] = {
        {@"{\"laya\":{\"rank\":true,\"compose\":false,\"next_words\":false}}", true},
        {@"{\"laya\":{\"rank\":false,\"compose\":true,\"next_words\":false}}", true},
        {@"{\"laya\":{\"rank\":false,\"compose\":false,\"next_words\":true}}", true},
        {@"{\"laya\":{\"rank\":false,\"compose\":false,\"next_words\":false}}", false},
        // A config from before 1.9.1: enable is read as rank and compose; next_words keeps its own key.
        {@"{\"laya\":{\"enable\":true,\"next_words\":false}}", true},
        {@"{\"laya\":{\"enable\":false,\"next_words\":false}}", false},
    };
    for (const auto& [json, needed] : cases) {
        const std::string dir = make_socket_dir();
        NSString* user = make_user_dir();
        write_text([user stringByAppendingString:@"default.json"], json);
        ZYBService* service = start_service(configuration(make_data_dir(), user, dir));
        CHECK(service != nil);
        if (service) {
            CHECK([service coreForTesting]->logged_laya_not_built() == (needed && ZYB_TEST_EXPECT_LAYA == 0));
            [service stop];
        }
        remove_socket_dir(dir);
    }
}

// (13) server_app.cc 1.9.0: a language or method switch while the settings program is connected
// (a subscriber) saves input_state.json after the writes queued before it, then tells the settings
// program (a distributed notification; the hook here). Nothing without a subscriber.
void test_input_switch_tells_the_settings() {
    const std::string dir = make_socket_dir();
    const std::string path = socket_path(dir);
    NSString* user = make_user_dir();
    ZYBServiceConfiguration* config = configuration(make_data_dir(), user, dir);
    auto counter = std::make_shared<std::atomic<int>>(0);
    std::atomic<int>& told = *counter;
    config.inputStateSavedForTesting = ^{ counter->fetch_add(1); };
    ZYBService* service = start_service(config);
    if (!service) return;
    NSString* state_file = [user stringByAppendingString:@"input_state.json"];
    ZYBSession* session = [service createSessionWithCapabilities:0];

    // No subscriber: a switch tells nobody.
    CHECK([session switchInputMode:ZYBInputModeWubi].status == ZYBStatusOK);
    std::this_thread::sleep_for(std::chrono::milliseconds(300));
    CHECK(told.load() == 0);

    RawSubscriber subscriber;
    CHECK(subscriber.start(path));
    CHECK(subscriber.wait_for(1, 5));
    [[NSFileManager defaultManager] removeItemAtPath:state_file error:nil];
    CHECK([session setLanguage:ZYBLanguageEnglish].status == ZYBStatusOK);
    const auto deadline = Clock::now() + std::chrono::seconds(5);
    while (told.load() == 0 && Clock::now() < deadline) {
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
    }
    CHECK(told.load() == 1);
    // Saved before the notice: the settings program reads it then.
    NSString* saved = [NSString stringWithContentsOfFile:state_file encoding:NSUTF8StringEncoding error:nil];
    CHECK([saved containsString:@"\"language\""] && [saved containsString:@"\"en\""]);
    // A method switch too.
    CHECK([session switchInputMode:ZYBInputModePinyin].status == ZYBStatusOK);
    const auto again = Clock::now() + std::chrono::seconds(5);
    while (told.load() < 2 && Clock::now() < again) {
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
    }
    CHECK(told.load() == 2);

    [session end];
    subscriber.stop();
    must_finish("service stop", 10, [&] { [service stop]; });
    CHECK(told.load() == 2);  // nothing at the stop
    remove_socket_dir(dir);
}

// A data folder with what build_app.sh puts beside the dictionaries for AI apps: the catalog of settings and
// the pages' texts.
NSString* make_mcp_data_dir() {
    NSFileManager* manager = [NSFileManager defaultManager];
    NSString* data = make_data_dir();
    for (NSString* folder in @[ @ZHIYI_SOURCE_DIR "/data", @ZHIYI_SOURCE_DIR "/mac/settings/Resources" ]) {
        for (NSString* name in [manager contentsOfDirectoryAtPath:folder error:nil]) {
            if (![name hasPrefix:@"ui."] && ![name isEqualToString:@"settings_catalog.json"]) continue;
            NSString* link = [data stringByAppendingString:name];
            [manager removeItemAtPath:link error:nil];  // the test bundle may have it already
            CHECK([manager createSymbolicLinkAtPath:link
                                withDestinationPath:[folder stringByAppendingPathComponent:name]
                                              error:nil]);
        }
    }
    return data;
}

// (14) Windows 1.9.3: settings an AI app sees and changes (kMcpRequest). Off until the user switches it on;
// then a change goes the way of any other: saved, applied, told to the settings program. Its record is in
// the user data folder and in a backup.
void test_settings_changed_by_an_ai_app() {
    NSString* data = make_mcp_data_dir();
    const std::string dir = make_socket_dir();
    const std::string path = socket_path(dir);
    NSString* user = make_user_dir();
    ZYBService* service = start_service(configuration(data, user, dir));
    if (!service) return;
    const auto ask = [&](const char* request) -> NSDictionary* {
        std::string answer;
        CHECK(cxxime::send_mcp_request(request, &answer, 10000, path) == cxxime::McpAnswer::kAnswered);
        id parsed = parse_json([NSString stringWithUTF8String:answer.c_str()]);
        CHECK([parsed isKindOfClass:[NSDictionary class]]);
        return parsed;
    };
    const char* const change = R"({"operation":"call","client":"Test app","name":"change_appearance",)"
                               R"("arguments":{"changes":[{"name":"engine.page_size","value":"6"}]}})";
    CHECK([ask(change)[@"error"][@"code"] isEqual:@"mcp_off"]);
    CHECK(page_size_on_disk(user) == -1);

    Snapshots settings;
    cxxime::ControlClient client;
    CHECK(client.start(settings.handler(), path));
    CHECK(settings.wait([](const std::string&) { return true; }, 10));
    CHECK(patch(path, R"({"playground":{"mcp":{"enable":true,"methods":{"change_appearance":true}}}})").succeeded);
    CHECK([ask(R"({"operation":"tools","client":"Test app","connected":true})")[@"tools"] count] > 0);
    NSDictionary* changed = ask(change);
    if (![changed[@"result"][@"changed"] count]) NSLog(@"%@", changed);
    CHECK([changed[@"result"][@"changed"] count] == 1);
    CHECK(page_size_on_disk(user) == 6);
    CHECK(settings.wait([](const std::string& json) { return json_number(json, @"engine", @"page_size").intValue == 6; }, 10));
    CHECK(pump_until([&] { return type_nihao(service) == 6; }, 10));

    // The record: asked for by the Playground page, and in a backup.
    NSDictionary* history = ask(R"({"operation":"history","skip":0,"limit":5})");
    CHECK([[history description] containsString:@"Test app"]);
    CHECK([read_text([user stringByAppendingString:@"ai_changes.json"]) containsString:@"Test app"]);
    NSString* file = [fresh_dir(@"backup") stringByAppendingString:@"all.zip"];
    cxxime::UserBackupControlResult saved;
    CHECK(backup(path, cxxime::UserBackupOperation::kExport, file.UTF8String,
                 static_cast<std::uint32_t>(cxxime::UserBackupComponent::kSettings), &saved));
    CHECK(saved.succeeded && saved.problems.empty());
    NSData* zip = [NSData dataWithContentsOfFile:file];
    CHECK(zip != nil && memmem(zip.bytes, zip.length, "state/ai_changes.json", 21) != nullptr);

    client.stop();
    must_finish("service stop", 10, [&] { [service stop]; });
    std::string answer;
    CHECK(cxxime::send_mcp_request(change, &answer, 1000, path) == cxxime::McpAnswer::kNotRunning);
    remove_socket_dir(dir);
}

// zhiyi-mcp as an AI app runs it: one JSON message per line on its input and output.
struct McpProgram {
    NSTask* task = [[NSTask alloc] init];
    NSPipe* input = [NSPipe pipe];
    NSPipe* output = [NSPipe pipe];
    NSMutableData* rest = [NSMutableData data];
    int next_id = 1;
    int list_changed = 0;

    explicit McpProgram(const std::string& path) {
        task.executableURL = [NSURL fileURLWithPath:@ZHIYI_MCP_PROGRAM];
        task.arguments = @[ @"--socket", [NSString stringWithUTF8String:path.c_str()] ];
        task.standardInput = input;
        task.standardOutput = output;
        CHECK([task launchAndReturnError:nil]);
    }
    void write(NSDictionary* message) {
        NSMutableData* line = [[NSJSONSerialization dataWithJSONObject:message options:0 error:nil] mutableCopy];
        [line appendBytes:"\n" length:1];
        CHECK([input.fileHandleForWriting writeData:line error:nil]);
    }
    // The next message, nil when the program ended.
    NSDictionary* read() {
        for (;;) {
            const void* end = rest.length ? memchr(rest.bytes, '\n', rest.length) : nullptr;
            if (end) {
                const NSUInteger size = static_cast<NSUInteger>(static_cast<const char*>(end) -
                                                                static_cast<const char*>(rest.bytes));
                id message = [NSJSONSerialization JSONObjectWithData:[rest subdataWithRange:NSMakeRange(0, size)]
                                                             options:0
                                                               error:nil];
                [rest replaceBytesInRange:NSMakeRange(0, size + 1) withBytes:nullptr length:0];
                CHECK([message isKindOfClass:[NSDictionary class]]);
                return message;
            }
            NSData* more = output.fileHandleForReading.availableData;
            if (more.length == 0) return nil;
            [rest appendData:more];
        }
    }
    void read_list_changed() {
        CHECK([read()[@"method"] isEqual:@"notifications/tools/list_changed"]);
        ++list_changed;
    }
    // The result of a request; the notifications before it are counted.
    NSDictionary* ask(NSString* method, NSDictionary* params) {
        NSNumber* number = @(next_id++);
        write(@{@"jsonrpc" : @"2.0", @"id" : number, @"method" : method, @"params" : params});
        for (;;) {
            NSDictionary* message = read();
            if (!message) return nil;
            if ([message[@"id"] isEqual:number]) return message[@"result"];
            CHECK([message[@"method"] isEqual:@"notifications/tools/list_changed"]);
            ++list_changed;
        }
    }
    // What a tool answers (its text is JSON); `failed`: as an error.
    NSDictionary* call(NSString* name, NSDictionary* arguments, bool failed = false) {
        NSDictionary* result = ask(@"tools/call", @{@"name" : name, @"arguments" : arguments});
        CHECK([result[@"isError"] boolValue] == failed);
        return parse_json([result[@"content"] firstObject][@"text"]);
    }
    NSArray* tools() { return [ask(@"tools/list", @{})[@"tools"] valueForKey:@"name"]; }
    void end() {
        [input.fileHandleForWriting closeAndReturnError:nil];
        [task waitUntilExit];
        CHECK(task.terminationReason == NSTaskTerminationReasonExit && task.terminationStatus == 0);
    }
};

// (15) The program an AI app starts and the real engine, over the real socket: from switched off to a change
// that is typed with, and the input method gone.
void test_zhiyi_mcp_with_the_real_engine() {
    const std::string dir = make_socket_dir();
    const std::string path = socket_path(dir);
    NSString* user = make_user_dir();
    ZYBService* service = start_service(configuration(make_mcp_data_dir(), user, dir));
    if (!service) return;
    NSDictionary* page_size = @{@"changes" : @[ @{@"name" : @"engine.page_size", @"value" : @"6"} ]};
    must_finish("zhiyi-mcp", 120, [&] {
        McpProgram program(path);
        NSDictionary* started = program.ask(@"initialize", @{
            @"protocolVersion" : @"2025-11-25",
            @"clientInfo" : @{@"name" : @"Test app"}
        });
        CHECK([started[@"serverInfo"][@"name"] isEqual:@"zhiyi"]);

        // Off: no methods; refused, and nothing is saved.
        CHECK(program.tools().count == 0);
        CHECK([program.call(@"change_appearance", page_size, true)[@"code"] isEqual:@"mcp_off"]);
        CHECK(page_size_on_disk(user) == -1);

        // Switched on in the settings program: the app is told that the methods changed.
        const int told = program.list_changed;
        CHECK(patch(path, R"({"playground":{"mcp":{"enable":true}}})").succeeded);
        if (program.list_changed == told) program.read_list_changed();
        NSArray* tools = program.tools();
        CHECK([tools containsObject:@"list_settings"] && [tools containsObject:@"change_appearance"]);
        CHECK(![tools containsObject:@"change_keys"]);  // off until the user turns it on
        CHECK([[program.call(@"list_settings", @{}) description] containsString:@"engine.page_size"]);

        CHECK([program.call(@"change_appearance", page_size)[@"changed"] count] == 1);
        CHECK(page_size_on_disk(user) == 6);
        CHECK(pump_until([&] { return type_nihao(service) == 6; }, 10));
        CHECK([[program.call(@"list_changes", @{}) description] containsString:@"engine.page_size"]);

        [service stop];
        CHECK([program.call(@"list_settings", @{}, true)[@"code"] isEqual:@"not_running"]);
        program.end();
    });
    remove_socket_dir(dir);
}

struct Test {
    const char* name;
    void (*run)();
};
const Test kTests[] = {
    {"subscribe_gets_the_initial_snapshot", test_subscribe_gets_the_initial_snapshot},
    {"merge_patch_is_applied", test_merge_patch_is_applied},
    {"bad_patch_is_refused", test_bad_patch_is_refused},
    {"requests", test_requests},
    {"lists_and_applications", test_lists_and_applications},
    {"stop_with_a_mutation_in_flight", test_stop_with_a_mutation_in_flight},
    {"stop_with_a_request_in_flight", test_stop_with_a_request_in_flight},
    {"apply_failure_publishes_nothing", test_apply_failure_publishes_nothing},
    {"stop_under_load_and_descriptors", test_stop_under_load_and_descriptors},
    {"second_core_does_not_take_over", test_second_core_does_not_take_over},
    {"control_failures_do_not_stop_typing", test_control_failures_do_not_stop_typing},
    {"socket_path_choice", test_socket_path_choice},
    {"laya_log_only_without_the_model", test_laya_log_only_without_the_model},
    {"input_switch_tells_the_settings", test_input_switch_tells_the_settings},
    {"settings_changed_by_an_ai_app", test_settings_changed_by_an_ai_app},
    {"zhiyi_mcp_with_the_real_engine", test_zhiyi_mcp_with_the_real_engine},
};

}  // namespace

int main(int argc, char** argv) {
    @autoreleasepool {
        g_self = argv[0];
        if (argc == 2 && std::strcmp(argv[1], "--list") == 0) {
            for (const Test& test : kTests) std::printf("%s\n", test.name);
            return 0;
        }
        const char* bundle = std::getenv("ZHIYI_TEST_DATA_DIR");
        if (!bundle || !*bundle ||
            ![[NSFileManager defaultManager] fileExistsAtPath:[NSString stringWithUTF8String:bundle]]) {
            std::printf("ZHIYI_TEST_DATA_DIR is not set: skipped\n");
            return 77;
        }
        g_bundle = [NSString stringWithUTF8String:bundle];
        if (argc == 5 && std::strcmp(argv[1], "--second-core") == 0) {
            // The child of second_core_does_not_take_over: HOME, ZHIYI_HOME and TMPDIR are the
            // parent's (inherited), its own user data folder is argv[3].
            g_root = [NSString stringWithUTF8String:argv[3]];
            return run_second_core(argv[2], argv[3], argv[4]);
        }

        start_sanitizer_symbolizer();
        // The whole program: bounded.
        std::thread([] {
            std::this_thread::sleep_for(std::chrono::seconds(600));
            std::printf("HANG: the whole test took more than 600 s\n");
            std::fflush(stdout);
            _exit(3);
        }).detach();

        const char* parent = std::getenv("TMPDIR");
        std::string pattern = std::string(parent && *parent ? parent : "/tmp") + "/zhiyi-bridge-control-XXXXXX";
        std::vector<char> buffer(pattern.begin(), pattern.end());
        buffer.push_back('\0');
        if (!mkdtemp(buffer.data())) {
            std::perror("mkdtemp");
            return 1;
        }
        g_root = [NSString stringWithUTF8String:buffer.data()];
        setenv("ZHIYI_HOME", buffer.data(), 1);
        setenv("HOME", buffer.data(), 1);

        int status = 0;
        if (argc >= 2 && std::strcmp(argv[1], "--bench") == 0) {
            status = run_bench(argc >= 3 ? std::atof(argv[2]) : 5.0);
        } else {
            for (const Test& test : kTests) {
                bool selected = argc < 2;
                for (int i = 1; i < argc; ++i) {
                    if (std::strcmp(argv[i], test.name) == 0) selected = true;
                }
                if (!selected) continue;
                const int failures_before = g_failures.load();
                const auto begin = Clock::now();
                @autoreleasepool {
                    test.run();
                }
                std::printf("%s %s (%.1f s)\n", g_failures.load() == failures_before ? "ok  " : "FAIL",
                            test.name, ms_since(begin) / 1000);
                std::fflush(stdout);
            }
        }
        [[NSFileManager defaultManager] removeItemAtPath:g_root error:nil];
        if (status != 0) return status;
    }
    if (g_failures.load() != 0) {
        std::printf("%d check(s) failed\n", g_failures.load());
        return 1;
    }
    std::printf("zhiyi_bridge_control_test: ok\n");
    return 0;
}
