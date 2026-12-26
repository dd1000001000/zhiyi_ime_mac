// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Moving the user data folder (mac/bridge/ZYBDataMove.{h,mm}, ZYBService.mm) over the real engine
// and the real control socket: the pointer of a channel and its fallback, every refusal of a
// target, a move in each mode (copy, use the data that is there, replace it), back to the default,
// failures (in the middle of the copy, the switch, a new folder that does not start) that must
// leave the old data in use, the user's own files in either folder (they stay), -stop during a move, a subscriber that sees the input method come
// back, and typing from the new folder. Needs the dictionary bundle of mac/core
// (ZHIYI_TEST_DATA_DIR; exit 77 without it).
//
// Everything is written under a new folder in /private/tmp (in TMPDIR when that is already under
// it): HOME and ZHIYI_HOME point there, so the pointer is a file under it
// (platform::write_preference with ZHIYI_HOME) and the "default" folders are under it; the sockets
// are in a new folder of mode 0700. The user's ~/Library and the real socket folder are never used.
// The program removes its folder at the end.
//
//   zhiyi_bridge_data_move_test            every test
//   zhiyi_bridge_data_move_test NAME...    only these (--list prints the names)
#import <Foundation/Foundation.h>

#import "ZYBInternal.h"
#import "ZhiyiBridge.h"

#include <fcntl.h>
#include <pthread.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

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
#include <cxxime/data_files.h>
#include <cxxime/experience_log.h>
#include <zhiyi/vk_codes.h>

#include "control_socket_posix.h"

#if defined(__has_feature)
#if __has_feature(thread_sanitizer)
// The same report as in zhiyi_bridge_control_test.mm (errno of finished threads; see there).
extern "C" const char* __tsan_default_suppressions() {
    return "race_top:nlohmann::*::detail::lexer<*>::scan_number\n";
}
#endif
#endif

namespace {

using Clock = std::chrono::steady_clock;
using cxxime::ControlMessageType;
namespace dm = zyb::datamove;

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
int g_counter = 0;

double ms_since(Clock::time_point begin) {
    return std::chrono::duration<double, std::milli>(Clock::now() - begin).count();
}

std::string str(NSString* text) { return text ? std::string(text.UTF8String) : std::string(); }
NSString* ns(const std::string& text) { return [NSString stringWithUTF8String:text.c_str()]; }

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

std::string fresh_dir(const char* name) {
    NSString* path = [g_root stringByAppendingFormat:@"/%s-%d", name, ++g_counter];
    [[NSFileManager defaultManager] createDirectoryAtPath:path
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    return str(path) + "/";
}

void write_text(const std::string& path, const std::string& text) {
    [[NSFileManager defaultManager] createDirectoryAtPath:[ns(path) stringByDeletingLastPathComponent]
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    [ns(text) writeToFile:ns(path) atomically:NO encoding:NSUTF8StringEncoding error:nil];
}

std::string read_text(const std::string& path) {
    return str([NSString stringWithContentsOfFile:ns(path) encoding:NSUTF8StringEncoding error:nil]);
}

bool exists(const std::string& path) {
    struct stat info;
    std::string p = path;
    while (p.size() > 1 && p.back() == '/') p.pop_back();
    return lstat(p.c_str(), &info) == 0;
}

std::size_t entries_in(const std::string& dir) {
    return [[NSFileManager defaultManager] contentsOfDirectoryAtPath:ns(dir) error:nil].count;
}

void remove_all(const std::string& path) {
    // Folders a test made read-only must be writable again before they can be removed.
    NSDirectoryEnumerator* walk = [[NSFileManager defaultManager] enumeratorAtPath:ns(path)];
    chmod(path.c_str(), 0700);
    for (NSString* relative in walk) {
        const std::string full = path + "/" + str(relative);
        struct stat info;
        if (lstat(full.c_str(), &info) == 0 && S_ISDIR(info.st_mode)) chmod(full.c_str(), 0700);
    }
    [[NSFileManager defaultManager] removeItemAtPath:ns(path) error:nil];
}

// A data folder: links to the bundle's files (the bundle is never written).
std::string make_data_dir() {
    const std::string dir = fresh_dir("data");
    NSFileManager* manager = [NSFileManager defaultManager];
    for (NSString* name in [manager contentsOfDirectoryAtPath:g_bundle error:nil]) {
        if ([name hasPrefix:@"."]) continue;
        NSString* from = [g_bundle stringByAppendingPathComponent:name];
        NSString* to = ns(dir + str(name));
        if ([name isEqualToString:@"dictionary_manifest.json"] || [name isEqualToString:@"default.json"]) {
            [manager copyItemAtPath:from toPath:to error:nil];
        } else {
            [manager createSymbolicLinkAtPath:to withDestinationPath:from error:nil];
        }
    }
    return dir;
}

// Every entry under `dir`: relative path -> kind, size and the content (a file), the target (a
// link). Two folders with the same map hold the same data.
std::map<std::string, std::string> tree(const std::string& dir) {
    std::map<std::string, std::string> state;
    NSDirectoryEnumerator* walk = [[NSFileManager defaultManager] enumeratorAtPath:ns(dir)];
    for (NSString* relative in walk) {
        const std::string path = dir + str(relative);
        struct stat info;
        if (lstat(path.c_str(), &info) != 0) continue;
        if (str(relative).find(".DS_Store") != std::string::npos) continue;
        if (S_ISDIR(info.st_mode)) {
            state[str(relative)] = "dir";
        } else if (S_ISLNK(info.st_mode)) {
            char target[1024] = {};
            const ssize_t n = readlink(path.c_str(), target, sizeof(target) - 1);
            state[str(relative)] = "link " + std::string(target, n > 0 ? static_cast<size_t>(n) : 0);
        } else {
            NSData* data = [NSData dataWithContentsOfFile:ns(path)];
            state[str(relative)] = "file " + std::to_string(static_cast<long long>(info.st_size)) +
                                   " " + std::to_string(static_cast<unsigned long>(data.hash)) +
                                   " " + std::to_string(static_cast<unsigned>(info.st_mode & 0777));
        }
    }
    return state;
}

void print_tree_difference(const std::map<std::string, std::string>& a,
                           const std::map<std::string, std::string>& b) {
    for (const auto& entry : a) {
        auto found = b.find(entry.first);
        if (found == b.end()) {
            std::printf("    only before: %s (%s)\n", entry.first.c_str(), entry.second.c_str());
        } else if (found->second != entry.second) {
            std::printf("    differs: %s (%s / %s)\n", entry.first.c_str(), entry.second.c_str(),
                        found->second.c_str());
        }
    }
    for (const auto& entry : b) {
        if (a.find(entry.first) == a.end()) {
            std::printf("    only after: %s (%s)\n", entry.first.c_str(), entry.second.c_str());
        }
    }
}

bool same_tree(const std::map<std::string, std::string>& a, const std::map<std::string, std::string>& b) {
    if (a == b) return true;
    print_tree_difference(a, b);
    return false;
}

void pump_for(double seconds) {
    const auto end = Clock::now() + std::chrono::duration<double>(seconds);
    while (Clock::now() < end) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, true);
}

bool pump_until(const std::function<bool()>& condition, double seconds) {
    const auto end = Clock::now() + std::chrono::duration<double>(seconds);
    while (!condition()) {
        if (Clock::now() > end) return false;
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, true);
    }
    return true;
}

// ---- Typing ----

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
    void apply(ZYBKeyResult* result) {
        [committed appendString:result.commitText];
        last = result;
    }
};

constexpr ZYBClientCapabilities kMacCapabilities =
    ZYBClientCapabilitySegmentedSelection | ZYBClientCapabilitySegmentedPreeditPresentation;

// Picks that the candidate preferences learn (saved to learning_pinyin.tsv by the exit sequence).
// The text committed; empty when no session could be made.
std::string type_picks(ZYBService* service) {
    ZYBSession* session = [service createSessionWithCapabilities:kMacCapabilities];
    if (!session) return std::string();
    Typist typist(session);
    typist.apply([session focusIn]);
    typist.text("shi");
    typist.key('3');
    typist.text("zhongguo");
    typist.key('2');
    [session end];
    return str(typist.committed);
}

// ---- The control channel ----

std::string make_socket_dir() {
    const char* parent = std::getenv("TMPDIR");
    std::string base = parent && *parent ? parent : "/private/tmp";
    while (base.size() > 1 && base.back() == '/') base.pop_back();
    if (base.size() > 66) base = "/private/tmp";
    std::string pattern = base + "/zbm-XXXXXX";
    std::vector<char> buffer(pattern.begin(), pattern.end());
    buffer.push_back('\0');
    if (!mkdtemp(buffer.data())) {
        std::perror("mkdtemp");
        _exit(1);
    }
    return buffer.data();
}

// One kDataFolderRequest over a connection of its own; nil when it could not be made or the
// answer is not a JSON object (`*error`: the transport's errno).
NSDictionary* data_folder(const std::string& path, NSDictionary* request, int* error = nullptr,
                          int connect_ms = 1000) {
    using namespace cxxime::control_socket;
    int scratch = 0;
    if (!error) error = &scratch;
    NSData* json = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
    const std::string payload(static_cast<const char*>(json.bytes), json.length);
    cxxime::ControlSocketOptions options;
    Fd fd;
    *error = connect_socket(path, options, Deadline::after_ms(connect_ms), -1, &fd);
    if (*error != 0) return nil;
    std::vector<std::uint8_t> packet;
    cxxime::build_control_packet(ControlMessageType::kDataFolderRequest, {}, payload.data(),
                                 payload.size(), &packet);
    const Deadline deadline = Deadline::after_ms(10000);
    *error = write_frame(fd.get(), -1, deadline, packet);
    if (*error != 0) return nil;
    std::vector<std::uint8_t> in;
    *error = read_frame(fd.get(), -1, deadline, &in);
    if (*error != 0) return nil;
    cxxime::ControlMessage message;
    if (!cxxime::parse_control_packet(in.data(), in.size(), &message) ||
        message.type != ControlMessageType::kDataFolderResult) {
        *error = EILSEQ;
        return nil;
    }
    id parsed = [NSJSONSerialization
        JSONObjectWithData:[NSData dataWithBytes:message.payload.data() length:message.payload.size()]
                   options:0
                     error:nil];
    if (![parsed isKindOfClass:[NSDictionary class]]) *error = EILSEQ;
    return [parsed isKindOfClass:[NSDictionary class]] ? parsed : nil;
}

NSDictionary* query(const std::string& path) { return data_folder(path, @{@"operation" : @"query"}); }

NSDictionary* check_folder(const std::string& path, const std::string& chosen) {
    return data_folder(path, @{@"operation" : @"check", @"target" : ns(chosen)});
}

NSDictionary* move_to(const std::string& path, const std::string& chosen, NSString* mode) {
    return data_folder(path, @{@"operation" : @"move", @"target" : ns(chosen), @"mode" : mode});
}

std::string text_of(NSDictionary* answer, NSString* key) {
    id value = answer[key];
    return [value isKindOfClass:[NSString class]] ? str(value) : std::string();
}
bool flag(NSDictionary* answer, NSString* key) {
    id value = answer[key];
    return [value isKindOfClass:[NSNumber class]] && [value boolValue];
}
unsigned long long number(NSDictionary* answer, NSString* key) {
    id value = answer[key];
    return [value isKindOfClass:[NSNumber class]] ? [value unsignedLongLongValue] : 0;
}

// Pumps the main queue (where the move runs) and asks for the status until move `id` is over (the
// input method answers again, and its last move is done or failed). The last answer; nil at the
// deadline.
NSDictionary* wait_move(const std::string& path, unsigned long long id, double seconds = 60) {
    const auto end = Clock::now() + std::chrono::duration<double>(seconds);
    while (Clock::now() < end) {
        pump_for(0.02);
        int error = 0;
        NSDictionary* answer = data_folder(path, @{@"operation" : @"query"}, &error, 50);
        if (!answer) continue;
        NSDictionary* last = answer[@"last_move"];
        if (![last isKindOfClass:[NSDictionary class]] || number(last, @"id") != id) continue;
        const std::string state = text_of(last, @"state");
        if (state == "done" || state == "failed") return answer;
    }
    std::printf("  move %llu did not end within %.0f s\n", id, seconds);
    return nil;
}

// ---- A ControlClient that keeps the epochs it saw ----

struct Snapshots {
    std::mutex mutex;
    std::condition_variable event;
    std::vector<cxxime::ConfigGeneration> seen;

    cxxime::ControlClient::SnapshotHandler handler() {
        return [this](cxxime::ConfigGeneration generation, const std::string&) {
            std::lock_guard<std::mutex> lock(mutex);
            seen.push_back(generation);
            event.notify_all();
        };
    }
    bool wait(const std::function<bool(const cxxime::ConfigGeneration&)>& matches, double seconds) {
        std::unique_lock<std::mutex> lock(mutex);
        return event.wait_for(lock, std::chrono::duration<double>(seconds),
                              [&] { return !seen.empty() && matches(seen.back()); });
    }
    cxxime::ConfigGeneration last() {
        std::lock_guard<std::mutex> lock(mutex);
        return seen.empty() ? cxxime::ConfigGeneration{} : seen.back();
    }
};

// ---- The fixture ----

// Test hooks of a normal test: the folders under TMPDIR (/private/tmp) may be chosen.
dm::TestHooks base_hooks() {
    dm::TestHooks hooks;
    hooks.allow_private_tmp = true;
    return hooks;
}

// A channel of its own for one test: name, default folder with the package overlay (laya off) and
// no pointer; a service on it with a control socket.
struct Channel {
    std::string name;
    std::string fallback;  // the default folder
    std::string socket_dir;
    std::string socket;
    std::string data;
    ZYBService* service = nil;

    explicit Channel(const char* prefix) {
        name = std::string(prefix) + std::to_string(++g_counter);
        dm::write_pointer(name, "");
        fallback = dm::default_dir(name);
        write_text(fallback + "default.json", "{\"laya\":{\"rank\":false,\"compose\":false,\"next_words\":false}}");
        socket_dir = make_socket_dir();
        socket = cxxime::control_socket_path("dev", socket_dir);
        data = make_data_dir();
    }
    ~Channel() {
        if (service) must_finish("service stop", 30, [&] { [service stop]; });
        dm::write_pointer(name, "");
        [[NSFileManager defaultManager] removeItemAtPath:ns(socket_dir) error:nil];
    }
    ZYBServiceConfiguration* configuration(NSString* user) {
        ZYBServiceConfiguration* config = [[ZYBServiceConfiguration alloc] init];
        config.dataDirectory = ns(data);
        config.userDataDirectory = user;
        config.queryDeadlineMilliseconds = 0;
        config.runsBackgroundWorkers = YES;
        config.controlChannel = @"dev";
        config.controlSocketDirectoryForTesting = ns(socket_dir);
        return config;
    }
    // Started as the input method starts: on +defaultUserDataDirectoryNamed:.
    bool start() {
        service = [[ZYBService alloc] init];
        NSError* error = nil;
        const bool started =
            [service startWithConfiguration:configuration([ZYBService defaultUserDataDirectoryNamed:ns(name)])
                                      error:&error];
        if (!started) std::printf("  start failed: %s\n", error.localizedDescription.UTF8String);
        return started;
    }
    std::string current() { return [service coreForTesting]->user_dir(); }
};

// The steps of a move as the service reports them (TestHooks::step), and the trees seen at two
// of them: the old folder right after the old core stopped, the new one right after the copy.
struct MoveWatch {
    std::mutex mutex;
    std::vector<std::string> steps;
    std::map<std::string, std::string> old_tree;
    std::map<std::string, std::string> copied_tree;
    std::string from;
    std::string to;

    void install(dm::TestHooks hooks) {
        hooks.step = [this](const char* step) {
            std::lock_guard<std::mutex> lock(mutex);
            if (std::strcmp(step, "copy_file") == 0) {
                if (steps.empty() || steps.back() != "copy_file") steps.push_back(step);
                return;
            }
            steps.push_back(step);
            if (std::strcmp(step, "stopped") == 0 && !from.empty()) old_tree = tree(from);
            if (std::strcmp(step, "copied") == 0 && !to.empty()) copied_tree = tree(to);
        };
        dm::set_test_hooks(hooks);
    }
    std::string joined() {
        std::lock_guard<std::mutex> lock(mutex);
        std::string text;
        for (const std::string& step : steps) text += (text.empty() ? "" : " ") + step;
        return text;
    }
};

// ---------------------------------------------------------------------------------------------
// The tests
// ---------------------------------------------------------------------------------------------

// The pointer: per channel, in a file under ZHIYI_HOME (never the user's preferences), and a
// pointed folder that is missing, not a folder or not writable falls back to the default.
void test_pointer_per_channel_and_fallback() {
    dm::set_test_hooks(base_hooks());
    const std::string a = "ZhiyiPtrA" + std::to_string(++g_counter);
    const std::string b = "ZhiyiPtrB" + std::to_string(g_counter);
    const std::string home = str(g_root) + "/";
    CHECK(dm::default_dir(a) == home + "Library/Application Support/" + a + "/");
    CHECK(str([ZYBService defaultUserDataDirectoryNamed:ns(a)]) == dm::default_dir(a));
    CHECK(str([ZYBService defaultUserDataDirectoryNamed:@""]).empty());

    const std::string chosen = fresh_dir("chosen") + a + "/";
    [[NSFileManager defaultManager] createDirectoryAtPath:ns(chosen) withIntermediateDirectories:YES
                                               attributes:nil error:nil];
    CHECK(dm::write_pointer(a, chosen));
    // The pointer is a file of the test's home (platform::write_preference under ZHIYI_HOME).
    const std::string file = home + "Library/Preferences/" + dm::pointer_domain() + "." + dm::pointer_key(a);
    CHECK(exists(file));
    CHECK(dm::pointer_key(a) == "UserDataFolder." + a);
    CHECK(str([ZYBService defaultUserDataDirectoryNamed:ns(a)]) == chosen);
    CHECK(dm::read_pointer(b).empty());
    CHECK(str([ZYBService defaultUserDataDirectoryNamed:ns(b)]) == dm::default_dir(b));  // per channel
    dm::Resolved resolved = dm::resolve(a);
    CHECK(resolved.dir == chosen && resolved.pointed == chosen && !resolved.fell_back);

    // Not writable: the default.
    chmod(chosen.c_str(), 0500);
    resolved = dm::resolve(a);
    CHECK(resolved.dir == dm::default_dir(a) && resolved.fell_back && resolved.pointed == chosen);
    chmod(chosen.c_str(), 0700);
    // Missing (a disk that is not there): the default, and a service starts and types on it.
    remove_all(chosen);
    resolved = dm::resolve(a);
    CHECK(resolved.dir == dm::default_dir(a) && resolved.fell_back);
    CHECK(str([ZYBService defaultUserDataDirectoryNamed:ns(a)]) == dm::default_dir(a));
    // A file where the folder was.
    write_text(chosen.substr(0, chosen.size() - 1), "not a folder");
    resolved = dm::resolve(a);
    CHECK(resolved.dir == dm::default_dir(a) && resolved.fell_back);
    unlink(chosen.substr(0, chosen.size() - 1).c_str());
    {
        Channel channel("ZhiyiFallback");
        CHECK(dm::write_pointer(channel.name, fresh_dir("gone") + "nothing/"));
        CHECK(channel.start());
        CHECK(channel.current() == channel.fallback);
        CHECK(!type_picks(channel.service).empty());
        NSDictionary* answer = query(channel.socket);
        CHECK(flag(answer, @"pointer_unavailable") && flag(answer, @"is_default"));
        // Choosing the default again (the folder in use): only the pointer changes (it is
        // dropped), nothing stops, no move is started.
        std::shared_ptr<zyb::Core> core_before = [channel.service coreForTesting];
        NSDictionary* moved = data_folder(channel.socket, @{@"operation" : @"move", @"default" : @YES,
                                                            @"mode" : @"copy"});
        CHECK(moved && flag(moved, @"accepted") && flag(moved, @"switched_only") &&
              number(moved, @"move_id") == 0);
        CHECK(dm::read_pointer(channel.name).empty());
        CHECK([channel.service coreForTesting] == core_before && channel.service.isRunning);
        answer = query(channel.socket);
        CHECK(answer && !flag(answer, @"pointer_unavailable") && flag(answer, @"is_default"));
    }
    // Removing the pointer: the default again.
    CHECK(dm::write_pointer(a, ""));
    CHECK(!exists(file));
    CHECK(dm::read_pointer(a).empty());
    dm::set_test_hooks(base_hooks());
}

// query: the folder in use, the default, movable; a service on a folder that is not its
// channel's cannot move it.
void test_query_and_not_movable() {
    dm::set_test_hooks(base_hooks());
    {
        Channel channel("ZhiyiQuery");
        CHECK(channel.start());
        NSDictionary* answer = query(channel.socket);
        CHECK(answer != nil);
        CHECK(flag(answer, @"succeeded"));
        CHECK(text_of(answer, @"path") == channel.fallback);
        CHECK(text_of(answer, @"default_path") == channel.fallback);
        CHECK(flag(answer, @"is_default") && flag(answer, @"movable"));
        CHECK(!flag(answer, @"pointer_unavailable"));
        CHECK(text_of(answer, @"pointed_path").empty());
        CHECK(number(answer, @"size_bytes") == dm::data_size(channel.fallback) &&
              number(answer, @"size_bytes") > 0);
        CHECK([answer[@"last_move"] isKindOfClass:[NSDictionary class]]);
        // Not understood.
        NSDictionary* bad = data_folder(channel.socket, @{@"operation" : @"dance"});
        CHECK(bad && !flag(bad, @"succeeded") && text_of(bad, @"error") == "bad_request");
        bad = data_folder(channel.socket, @{@"operation" : @"move", @"target" : @"/private/tmp"});
        CHECK(bad && !flag(bad, @"succeeded") && text_of(bad, @"error") == "bad_request");  // no mode
        bad = data_folder(channel.socket, @{@"operation" : @"check"});
        CHECK(bad && !flag(bad, @"succeeded") && text_of(bad, @"error") == "bad_request");  // no target
        bad = check_folder(channel.socket, "relative/path");
        CHECK(bad && !flag(bad, @"ok") && text_of(bad, @"error") == "bad_request");
    }
    {
        // A scratch folder (the self-tests): not the channel's data.
        Channel channel("ZhiyiScratch");
        channel.service = [[ZYBService alloc] init];
        const std::string scratch = fresh_dir("scratch-user");
        write_text(scratch + "default.json", "{\"laya\":{\"rank\":false,\"compose\":false,\"next_words\":false}}");
        CHECK([channel.service startWithConfiguration:channel.configuration(ns(scratch)) error:nil]);
        NSDictionary* answer = query(channel.socket);
        CHECK(answer && !flag(answer, @"movable") && text_of(answer, @"path") == scratch);
        const std::string chosen = fresh_dir("chosen");
        answer = check_folder(channel.socket, chosen);
        CHECK(answer && !flag(answer, @"ok") && text_of(answer, @"error") == "not_movable");
        answer = move_to(channel.socket, chosen, @"copy");
        CHECK(answer && !flag(answer, @"accepted") && text_of(answer, @"error") == "not_movable");
        CHECK(!exists(chosen + channel.name));
    }
}

// Every refusal of a target, and that a check leaves nothing behind.
void test_every_refusal() {
    dm::set_test_hooks(base_hooks());
    Channel channel("ZhiyiRefuse");
    CHECK(channel.start());
    const std::string home = str(g_root) + "/";
    auto refused = [&](const std::string& chosen, const char* error) {
        NSDictionary* answer = check_folder(channel.socket, chosen);
        const bool ok = answer && flag(answer, @"succeeded") && !flag(answer, @"ok") &&
                        text_of(answer, @"error") == error;
        if (!ok) {
            std::printf("  %s: expected %s, got ok=%d error=%s\n", chosen.c_str(), error,
                        flag(answer, @"ok") ? 1 : 0, text_of(answer, @"error").c_str());
        }
        CHECK(ok);
        // The move is refused the same way, before anything stops.
        NSDictionary* moved = move_to(channel.socket, chosen, @"copy");
        CHECK(moved && !flag(moved, @"accepted") && text_of(moved, @"error") == error);
        CHECK(channel.service.isRunning);
    };

    refused(home + "no-such-folder", "not_a_folder");
    const std::string file = fresh_dir("file") + "plain.txt";
    write_text(file, "x");
    refused(file, "not_a_folder");
    // Inside the data in use; the data in use inside the target.
    [[NSFileManager defaultManager] createDirectoryAtPath:ns(channel.fallback + "sub")
                              withIntermediateDirectories:YES attributes:nil error:nil];
    refused(channel.fallback + "sub", "inside_current");
    // The app's data (Contents/Resources/data inside <x>.app): the whole bundle.
    refused(channel.data, "inside_app");
    {
        const std::string app = fresh_dir("Fake") + "Zhiyi.app/";
        const std::string resources = app + "Contents/Resources/data/";
        [[NSFileManager defaultManager] createDirectoryAtPath:ns(resources) withIntermediateDirectories:YES
                                                   attributes:nil error:nil];
        dm::Context context;
        context.name = channel.name;
        context.current = channel.fallback;
        context.data_dir = resources;
        CHECK(dm::check(context, app + "Contents", false, dm::Mode::kNone).error == "inside_app");
        context.data_dir.clear();
        context.bundle = app;
        CHECK(dm::check(context, app + "Contents", false, dm::Mode::kNone).error == "inside_app");
        context.bundle.clear();
        CHECK(dm::check(context, app + "Contents", false, dm::Mode::kNone).ok);
    }
    // The system (also through the /var and /etc links).
    for (const char* system : {"/", "/System", "/Library", "/usr", "/bin", "/sbin", "/private/etc",
                               "/etc", "/private/var", "/var", "/Applications", "/dev"}) {
        refused(system, "system_folder");
    }
    // Places of the home folder (also spelled in another case).
    auto make = [&](const std::string& relative) {
        const std::string path = home + relative;
        [[NSFileManager defaultManager] createDirectoryAtPath:ns(path) withIntermediateDirectories:YES
                                                   attributes:nil error:nil];
        return path;
    };
    refused(make("Library/Caches/somewhere"), "caches_folder");
    for (const char* place : {"Desktop", "Documents/notes", "Downloads", "Library/Mobile Documents/com~apple~CloudDocs",
                              "Library/CloudStorage/Dropbox", "Library/Containers/x", "Library/Group Containers/y",
                              ".Trash"}) {
        refused(make(place), "protected_folder");
    }
    refused(home + "DESKTOP", "protected_folder");
    // Inside other Zhiyi data: the other channel's moved folder (data above the target), the other
    // channel's default and other apps' folders in Application Support. Application Support itself
    // gives the channel's own default (here the folder in use).
    {
        const std::string elsewhere = fresh_dir("release-moved");
        write_text(elsewhere + "ZhiyiIME/learning_pinyin.tsv", "theirs\n");
        refused(elsewhere + "ZhiyiIME", "inside_other_data");
        write_text(elsewhere + "ZhiyiIME/deeper/x.txt", "x");
        refused(elsewhere + "ZhiyiIME/deeper", "inside_other_data");
        refused(make("Library/Application Support/ZhiyiIME"), "inside_other_data");
        refused(make("Library/Application Support/SomeApp"), "inside_other_data");
        NSDictionary* own = check_folder(channel.socket, home + "Library/Application Support");
        CHECK(own && flag(own, @"ok") && flag(own, @"same"));
        // Above a folder that is only a copy that did not finish: not data, not refused for it.
        const std::string partial = fresh_dir("partial-above");
        write_text(partial + "ZhiyiIME/default.json", "{}");
        write_text(partial + "ZhiyiIME/.zhiyi-incomplete", "");
        NSDictionary* fine = check_folder(channel.socket, partial + "ZhiyiIME");
        CHECK(fine && flag(fine, @"ok"));
    }
    // /private/tmp: refused unless the tests allow it.
    {
        dm::TestHooks hooks = base_hooks();
        hooks.allow_private_tmp = false;
        dm::set_test_hooks(hooks);
        refused(fresh_dir("in-tmp"), "temporary_folder");
        refused("/tmp", "temporary_folder");
        dm::set_test_hooks(base_hooks());
    }
    // Volumes (the kind is the system's in the product; here it is given).
    {
        const std::string usb = fresh_dir("usb");
        const std::string server = fresh_dir("server");
        dm::TestHooks hooks = base_hooks();
        hooks.volume_kind = [usb, server](const std::string& folder) {
            const std::string resolved_usb = dm::real_dir(usb);
            const std::string resolved_server = dm::real_dir(server);
            if (folder == resolved_usb) return std::string("removable");
            if (folder == resolved_server) return std::string("network");
            return std::string("local");
        };
        dm::set_test_hooks(hooks);
        refused(usb, "removable_volume");
        refused(server, "network_volume");
        dm::set_test_hooks(base_hooks());
    }
    // What is at <chosen>/<name>.
    {
        const std::string chosen = fresh_dir("file-there");
        write_text(chosen + channel.name, "a file");
        refused(chosen, "target_not_folder");
        const std::string linked = fresh_dir("link-there");
        symlink(fresh_dir("elsewhere").c_str(), (linked + channel.name).c_str());
        refused(linked, "target_not_folder");
        const std::string other = fresh_dir("other-there");
        write_text(other + channel.name + "/notes.txt", "someone's notes");
        NSDictionary* fine = check_folder(channel.socket, other);  // they stay there: no obstacle
        CHECK(fine && flag(fine, @"ok") && !flag(fine, @"existing"));
        // But not under a name the data needs.
        write_text(other + channel.name + "/logs", "a file");
        refused(other, "target_not_empty");
    }
    // Not writable: the chosen folder, or <chosen>/<name> that exists.
    {
        const std::string locked = fresh_dir("locked");
        chmod(locked.c_str(), 0555);
        refused(locked, "not_writable");
        CHECK(!exists(locked + channel.name));
        chmod(locked.c_str(), 0700);
        const std::string inner = fresh_dir("inner-locked");
        mkdir((inner + channel.name).c_str(), 0555);
        refused(inner, "not_writable");
        chmod((inner + channel.name).c_str(), 0700);
    }
    // Space: the data + 64 MB, at the byte.
    {
        const std::uint64_t size = dm::data_size(channel.fallback);
        const std::string roomy = fresh_dir("space");
        dm::TestHooks hooks = base_hooks();
        hooks.free_bytes = static_cast<std::int64_t>(size + dm::kSpareBytes - 1);
        dm::set_test_hooks(hooks);
        refused(roomy, "no_space");
        hooks.free_bytes = static_cast<std::int64_t>(size + dm::kSpareBytes);
        dm::set_test_hooks(hooks);
        NSDictionary* answer = check_folder(channel.socket, roomy);
        CHECK(answer && flag(answer, @"ok") && number(answer, @"needed_bytes") == size + dm::kSpareBytes &&
              number(answer, @"free_bytes") == size + dm::kSpareBytes && number(answer, @"size_bytes") == size);
        // Data there already: use_existing needs no space.
        write_text(roomy + channel.name + "/default.json", "{}");
        hooks.free_bytes = 0;
        dm::set_test_hooks(hooks);
        answer = check_folder(channel.socket, roomy);
        CHECK(answer && flag(answer, @"ok") && flag(answer, @"existing"));
        NSDictionary* moved = move_to(channel.socket, roomy, @"replace");
        CHECK(moved && !flag(moved, @"accepted") && text_of(moved, @"error") == "no_space");
        dm::set_test_hooks(base_hooks());
    }
    // Data there: a mode is needed; use_existing needs data.
    {
        const std::string there = fresh_dir("there");
        write_text(there + channel.name + "/learning_pinyin.tsv", "old\n");
        NSDictionary* answer = check_folder(channel.socket, there);
        CHECK(answer && flag(answer, @"ok") && flag(answer, @"existing") && !flag(answer, @"same"));
        CHECK(text_of(answer, @"target") == dm::real_dir(there) + channel.name + "/");
        NSDictionary* moved = move_to(channel.socket, there, @"copy");
        CHECK(moved && !flag(moved, @"accepted") && text_of(moved, @"error") == "needs_mode");
        const std::string empty = fresh_dir("empty");
        moved = move_to(channel.socket, empty, @"use_existing");
        CHECK(moved && !flag(moved, @"accepted") && text_of(moved, @"error") == "no_existing_data");
        CHECK(!exists(empty + channel.name));
    }
    // A move under way: busy.
    {
        dm::Plan plan;
        plan.mode = dm::Mode::kCopy;
        const std::uint64_t id = dm::begin_status(plan);
        CHECK(id != 0);
        CHECK(dm::begin_status(plan) == 0);
        NSDictionary* answer = check_folder(channel.socket, fresh_dir("busy"));
        CHECK(answer && !flag(answer, @"ok") && text_of(answer, @"error") == "busy");
        dm::update_status([](dm::Status& status) { status.state = "failed"; });
        CHECK(!dm::move_active());
    }
    // The folder of the data itself: same (only the pointer would change).
    NSDictionary* same = data_folder(channel.socket, @{@"operation" : @"check", @"default" : @YES});
    CHECK(same && flag(same, @"ok") && flag(same, @"same") && flag(same, @"default"));
    // A good folder, with the system's own volume check (no hook): accepted, and nothing is left.
    const std::string good = fresh_dir("good");
    const auto before = tree(good);
    NSDictionary* answer = check_folder(channel.socket, good);
    CHECK(answer && flag(answer, @"ok") && !flag(answer, @"existing") && !flag(answer, @"same"));
    CHECK(same_tree(before, tree(good)));
    CHECK(!exists(good + channel.name));
    const std::string partly = fresh_dir("partly");
    mkdir((partly + channel.name).c_str(), 0700);
    const auto partly_before = tree(partly);
    CHECK(flag(check_folder(channel.socket, partly), @"ok"));
    CHECK(same_tree(partly_before, tree(partly)));  // the probe is gone, the folder stays
    // The data is still in use and typing works.
    CHECK(channel.current() == channel.fallback);
    CHECK(!type_picks(channel.service).empty());
    // The data inside the target: a channel whose data is <x>/<name>/<name>/ (one service per
    // process: the first one stops).
    must_finish("stop", 30, [&] { [channel.service stop]; });
    channel.service = nil;
    {
        Channel nested("ZhiyiNest");
        const std::string outer = fresh_dir("outer");
        const std::string data = outer + nested.name + "/" + nested.name + "/";
        write_text(data + "default.json", "{\"laya\":{\"rank\":false,\"compose\":false,\"next_words\":false}}");
        CHECK(dm::write_pointer(nested.name, data));
        if (!nested.start()) return;
        CHECK(nested.current() == data);
        // <outer>/<name>/ holds the data in use.
        NSDictionary* refused_answer = check_folder(nested.socket, outer);
        CHECK(refused_answer && text_of(refused_answer, @"error") == "contains_current");
        // Application Support chosen as a folder: the channel's own default there, which is not
        // the folder in use now; it is not refused as another app's folder.
        NSDictionary* back = check_folder(nested.socket, home + "Library/Application Support");
        CHECK(back && flag(back, @"ok") && !flag(back, @"same") && flag(back, @"existing"));
        CHECK(text_of(back, @"target") == nested.fallback);
    }
}

// A move to a new folder (copy): the answer comes first; the old core stops, the data is copied
// exactly (nested folders, a link, a file larger than the copy buffer, the modes), the pointer
// switches, a core starts on the new folder, the old folder is deleted. A subscriber sees the input
// method again with a new epoch; an old session is invalid; typing works and saves to the new
// folder. Then a move back to the default.
void test_move_copy_and_back() {
    MoveWatch watch;
    Channel channel("ZhiyiMove");
    CHECK(channel.start());
    // Data of all kinds.
    CHECK(!type_picks(channel.service).empty());
    write_text(channel.fallback + "phrases/phrases.ini", "[phrases]\n");
    write_text(channel.fallback + "plugins/deep/er/still.txt", "deep");
    {
        std::vector<char> big(3 * 1024 * 1024 + 17);
        for (std::size_t i = 0; i < big.size(); ++i) big[i] = static_cast<char>((i * 131) % 251);
        [[NSData dataWithBytes:big.data() length:big.size()]
            writeToFile:ns(channel.fallback + "plugins/deep/big.bin") atomically:NO];
        chmod((channel.fallback + "plugins/deep/big.bin").c_str(), 0640);
    }
    symlink("phrases.ini", (channel.fallback + "phrases/link").c_str());
    ZYBSession* old_session = [channel.service createSessionWithCapabilities:kMacCapabilities];
    CHECK(old_session != nil);

    Snapshots snapshots;
    cxxime::ControlClient client;
    CHECK(client.start(snapshots.handler(), channel.socket));
    CHECK(snapshots.wait([](const cxxime::ConfigGeneration&) { return true; }, 5));
    const std::uint64_t first_epoch = snapshots.last().server_epoch;

    const std::string chosen = fresh_dir("new-home");
    const std::string target = dm::real_dir(chosen) + channel.name + "/";
    watch.from = channel.fallback;
    watch.to = target;
    watch.install(base_hooks());
    NSDictionary* answer = move_to(channel.socket, chosen, @"copy");
    CHECK(answer && flag(answer, @"succeeded") && flag(answer, @"accepted"));
    CHECK(text_of(answer, @"target") == target);
    const unsigned long long id = number(answer, @"move_id");
    CHECK(id != 0);
    NSDictionary* done = wait_move(channel.socket, id);
    CHECK(done != nil);
    NSDictionary* last = done[@"last_move"];
    CHECK(text_of(last, @"state") == "done" && text_of(last, @"error").empty());
    CHECK(text_of(last, @"mode") == "copy" && text_of(last, @"to") == target &&
          text_of(last, @"from") == channel.fallback);
    CHECK(number(last, @"left") == 0);
    CHECK(number(last, @"copied_bytes") > 3 * 1024 * 1024);
    CHECK(watch.joined() == "stopped copy_file copied started deleted");
    if (watch.joined() != "stopped copy_file copied started deleted") std::printf("  steps: %s\n", watch.joined().c_str());
    // Copied exactly what the old core left.
    CHECK(!watch.old_tree.empty());
    CHECK(watch.old_tree.count("plugins/deep/big.bin") == 1 && watch.old_tree.count("phrases/link") == 1 &&
          watch.old_tree.count("learning_pinyin.tsv") == 1);
    CHECK(same_tree(watch.old_tree, watch.copied_tree));
    // The switch, the new core, the old folder gone.
    CHECK(text_of(done, @"path") == target && !flag(done, @"is_default"));
    CHECK(dm::read_pointer(channel.name) == target);
    CHECK(str([ZYBService defaultUserDataDirectoryNamed:ns(channel.name)]) == target);
    CHECK(channel.service.isRunning && channel.current() == target);
    CHECK(!exists(channel.fallback));
    CHECK(exists(chosen));  // the user's folder stays
    // The subscriber connected again by itself, to the new server.
    CHECK(snapshots.wait([&](const cxxime::ConfigGeneration& g) { return g.server_epoch != first_epoch; }, 15));
    // A session of the old core is invalid; a new one types, and learns into the new folder.
    ZYBKeyResult* stale = [old_session processKeyCode:'A'
                                            modifiers:static_cast<ZYBKeyModifiers>(0)
                                              isKeyUp:NO
                               candidateWindowVisible:NO
                                visibleCandidateCount:0
                                         wasComposing:NO];
    CHECK(stale.status == ZYBStatusInvalidSession);
    const std::string learning_before = read_text(target + "learning_pinyin.tsv");
    ZYBSession* session = [channel.service createSessionWithCapabilities:kMacCapabilities];
    Typist typist(session);
    typist.apply([session focusIn]);
    typist.text("nihao");
    CHECK(typist.last.status == ZYBStatusOK && typist.last.page.items.count > 0);
    typist.key(VK_ESCAPE);
    [session end];
    CHECK(!type_picks(channel.service).empty());
    must_finish("client.stop", 5, [&] { client.stop(); });

    // Back to the default.
    watch.from = target;
    watch.to = channel.fallback;
    {
        std::lock_guard<std::mutex> lock(watch.mutex);
        watch.steps.clear();
    }
    answer = data_folder(channel.socket, @{@"operation" : @"move", @"default" : @YES, @"mode" : @"copy"});
    CHECK(answer && flag(answer, @"accepted"));
    done = wait_move(channel.socket, number(answer, @"move_id"));
    CHECK(done && text_of(done[@"last_move"], @"state") == "done");
    CHECK(text_of(done, @"path") == channel.fallback && flag(done, @"is_default"));
    CHECK(dm::read_pointer(channel.name).empty());
    CHECK(!exists(target) && exists(chosen));
    CHECK(same_tree(watch.old_tree, watch.copied_tree));
    // The learning of the second core came along.
    CHECK(read_text(channel.fallback + "learning_pinyin.tsv") != learning_before);
    CHECK(channel.service.isRunning && channel.current() == channel.fallback);
    must_finish("stop", 30, [&] { [channel.service stop]; });
    channel.service = nil;
    dm::set_test_hooks(base_hooks());
}

// use_existing: the data at the target is used as it is (not copied over), the old data deleted.
void test_move_use_existing() {
    dm::set_test_hooks(base_hooks());
    Channel channel("ZhiyiUse");
    CHECK(channel.start());
    CHECK(!type_picks(channel.service).empty());
    const std::string chosen = fresh_dir("reinstall");
    const std::string target = dm::real_dir(chosen) + channel.name + "/";
    write_text(target + "default.json", "{\"laya\":{\"rank\":false,\"compose\":false,\"next_words\":false},\"engine\":{\"page_size\":4}}");
    write_text(target + "learning_pinyin.tsv", "");
    const auto there = tree(target);
    // The shell is told the settings of the folder it now uses (as ServiceHost.onSettingsChange
    // is: the candidate window's style, the theme, the adapter's keys), on the main queue.
    NSMutableArray<NSString*>* notified = [NSMutableArray array];
    channel.service.configDidChange = ^(NSString* json) {
      CHECK([NSThread isMainThread]);
      [notified addObject:json ?: @""];
    };
    auto page_size = [](NSString* json) {
        id runtime = [NSJSONSerialization JSONObjectWithData:[json ?: @"" dataUsingEncoding:NSUTF8StringEncoding]
                                                     options:0
                                                       error:nil];
        return [runtime isKindOfClass:[NSDictionary class]] ? [runtime[@"engine"][@"page_size"] intValue] : -1;
    };
    const int page_size_before = page_size(channel.service.runtimeConfigJSON);
    CHECK(page_size_before != 4);
    NSDictionary* answer = move_to(channel.socket, chosen, @"use_existing");
    CHECK(answer && flag(answer, @"accepted"));
    NSDictionary* done = wait_move(channel.socket, number(answer, @"move_id"));
    CHECK(done && text_of(done[@"last_move"], @"state") == "done");
    CHECK(channel.current() == target && dm::read_pointer(channel.name) == target);
    CHECK(!exists(channel.fallback));
    // The settings of the data that was there are in effect, and the shell was told.
    CHECK(page_size(channel.service.runtimeConfigJSON) == 4);
    CHECK(pump_until([&] { return notified.count > 0; }, 5));
    if (notified.count == 0) std::printf("  configDidChange was not called after the move\n");
    CHECK(notified.count == 1);
    CHECK(page_size(notified.lastObject) == 4);
    channel.service.configDidChange = nil;
    // Nothing was copied over it (the core writes its own files after the start; the ones that
    // were there are unchanged unless the core rewrote them: default.json is not rewritten).
    CHECK(read_text(target + "default.json") ==
          "{\"laya\":{\"rank\":false,\"compose\":false,\"next_words\":false},\"engine\":{\"page_size\":4}}");
    CHECK(there.count("default.json") == 1);
}

// replace: the current data replaces what is there; the replaced data is gone afterwards.
void test_move_replace() {
    dm::set_test_hooks(base_hooks());
    Channel channel("ZhiyiReplace");
    CHECK(channel.start());
    CHECK(!type_picks(channel.service).empty());
    const std::string chosen = fresh_dir("replace");
    const std::string target = dm::real_dir(chosen) + channel.name + "/";
    write_text(target + "default.json", "{\"engine\":{\"page_size\":4}}");
    write_text(target + "skins/only-there/skin.json", "old");
    write_text(target + "notes.txt", "the user's");
    MoveWatch watch;
    watch.from = channel.fallback;
    watch.to = target;
    watch.install(base_hooks());
    NSDictionary* answer = move_to(channel.socket, chosen, @"replace");
    CHECK(answer && flag(answer, @"accepted"));
    NSDictionary* done = wait_move(channel.socket, number(answer, @"move_id"));
    CHECK(done && text_of(done[@"last_move"], @"state") == "done");
    // Only the current data, nothing of the old, and the user's own file.
    CHECK(watch.copied_tree.erase("notes.txt") == 1);
    CHECK(same_tree(watch.old_tree, watch.copied_tree));
    CHECK(!exists(target + "skins") && read_text(target + "notes.txt") == "the user's");
    CHECK(read_text(target + "default.json") == "{\"laya\":{\"rank\":false,\"compose\":false,\"next_words\":false}}");
    CHECK(channel.current() == target && !exists(channel.fallback));
    // No aside folder left next to it.
    NSArray* names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:ns(chosen) error:nil];
    CHECK(names.count == 1);
    dm::set_test_hooks(base_hooks());
}

// Failures before the switch leave the old data in use and the target as it was: the copy fails in
// the middle (copy and replace), the pointer cannot be written, the new folder does not start.
void test_failures_restore() {
    Channel channel("ZhiyiFail");
    dm::set_test_hooks(base_hooks());
    CHECK(channel.start());
    CHECK(!type_picks(channel.service).empty());
    write_text(channel.fallback + "skins/a/one.txt", "1");
    write_text(channel.fallback + "skins/a/two.txt", "2");
    write_text(channel.fallback + "wordlists/three.txt", "3");

    // Where the undo of a copy ran: never on the main thread (deleting a big copy takes a while;
    // the input method's main thread draws the candidate window).
    std::atomic<int> undone{0};
    std::atomic<int> undone_on_main{0};
    auto recording = [&](dm::TestHooks hooks) {
        const auto inner = hooks.step;
        hooks.step = [&, inner](const char* step) {
            if (std::strcmp(step, "undone") == 0) {
                undone.fetch_add(1);
                if (pthread_main_np() != 0) undone_on_main.fetch_add(1);
            }
            if (inner) inner(step);
        };
        return hooks;
    };
    auto expect_failed = [&](NSDictionary* answer, const char* error) {
        CHECK(answer && flag(answer, @"accepted"));
        NSDictionary* done = wait_move(channel.socket, number(answer, @"move_id"));
        CHECK(done && text_of(done[@"last_move"], @"state") == "failed");
        if (done && text_of(done[@"last_move"], @"error") != error) {
            std::printf("  error %s, expected %s\n", text_of(done[@"last_move"], @"error").c_str(), error);
        }
        CHECK(done && text_of(done[@"last_move"], @"error") == error);
        CHECK(channel.service.isRunning && channel.current() == channel.fallback);
        CHECK(dm::read_pointer(channel.name).empty());
        CHECK(exists(channel.fallback + "skins/a/two.txt") && read_text(channel.fallback + "wordlists/three.txt") == "3");
        CHECK(!type_picks(channel.service).empty());
        return done;
    };

    // (1) The copy fails after two files, into a new folder: the folder is gone again.
    {
        const std::string chosen = fresh_dir("fail-copy");
        dm::TestHooks hooks = base_hooks();
        hooks.fail_after_files = 2;
        dm::set_test_hooks(recording(hooks));
        undone.store(0);
        expect_failed(move_to(channel.socket, chosen, @"copy"), "copy_failed");
        CHECK(!exists(chosen + channel.name));
        CHECK(exists(chosen));
        CHECK(undone.load() == 1 && undone_on_main.load() == 0);
    }
    // (2) The same into an empty folder that was there: it stays, empty.
    {
        const std::string chosen = fresh_dir("fail-empty");
        mkdir((chosen + channel.name).c_str(), 0700);
        const auto before = tree(chosen);
        dm::TestHooks hooks = base_hooks();
        hooks.fail_after_files = 3;
        dm::set_test_hooks(hooks);
        expect_failed(move_to(channel.socket, chosen, @"copy"), "copy_failed");
        CHECK(same_tree(before, tree(chosen)));
    }
    // (3) replace fails: the data that was there is back, exactly.
    {
        const std::string chosen = fresh_dir("fail-replace");
        write_text(chosen + channel.name + "/default.json", "{\"engine\":{\"page_size\":4}}");
        write_text(chosen + channel.name + "/learning_pinyin.tsv", "theirs\n");
        write_text(chosen + channel.name + "/skins/x/y.txt", "y");
        const auto before = tree(chosen);
        dm::TestHooks hooks = base_hooks();
        hooks.fail_after_files = 2;
        dm::set_test_hooks(hooks);
        expect_failed(move_to(channel.socket, chosen, @"replace"), "copy_failed");
        CHECK(same_tree(before, tree(chosen)));
    }
    // (4) The pointer cannot be written: the copy is removed again.
    {
        const std::string chosen = fresh_dir("fail-switch");
        dm::TestHooks hooks = base_hooks();
        hooks.fail_pointer_write = true;
        dm::set_test_hooks(recording(hooks));
        undone.store(0);
        expect_failed(move_to(channel.socket, chosen, @"copy"), "switch_failed");
        CHECK(!exists(chosen + channel.name));
        CHECK(undone.load() == 1 && undone_on_main.load() == 0);
    }
    // (5) The data there does not start (its settings are not JSON): the pointer goes back, the
    // data there is left as it was, the old data is used.
    {
        dm::set_test_hooks(base_hooks());
        const std::string chosen = fresh_dir("fail-start");
        write_text(chosen + channel.name + "/default.json", "{ not json");
        const auto before = tree(chosen);
        expect_failed(move_to(channel.socket, chosen, @"use_existing"), "start_failed");
        // The failed start wrote why into that folder's problem log (logs/problems.log, as any
        // start that fails on its settings does); everything else is as it was.
        auto without_logs = [&](std::map<std::string, std::string> state) {
            for (auto it = state.begin(); it != state.end();) {
                it = it->first.find(channel.name + "/logs") == 0 ? state.erase(it) : std::next(it);
            }
            return state;
        };
        CHECK(same_tree(before, without_logs(tree(chosen))));
        CHECK(exists(chosen + channel.name + "/logs/problems.log"));
        // And with a copy (replace): what was there is back, the copy is gone.
        const std::string replaced = fresh_dir("fail-start-replace");
        write_text(replaced + channel.name + "/default.json", "{\"engine\":{\"page_size\":4}}");
        const auto replaced_before = tree(replaced);
        // The copy of the current data must not start: its default.json is made unreadable by
        // the copy hook (after the last file).
        dm::TestHooks hooks = base_hooks();
        const std::string copied_settings = dm::real_dir(replaced) + channel.name + "/default.json";
        hooks.step = [copied_settings](const char* step) {
            if (std::strcmp(step, "copied") == 0) {
                write_text(copied_settings, "{ broken");
            }
        };
        dm::set_test_hooks(recording(hooks));
        undone.store(0);
        undone_on_main.store(0);
        expect_failed(move_to(channel.socket, replaced, @"replace"), "start_failed");
        CHECK(same_tree(replaced_before, tree(replaced)));
        // Once: a second undo would take the data put back for the copy.
        CHECK(undone.load() == 1 && undone_on_main.load() == 0);
    }
    dm::set_test_hooks(base_hooks());
    // A pointer that existed before a failed move is kept as it was.
    {
        // Move once (works), then fail a second move: the pointer still names the first target.
        const std::string first = fresh_dir("first");
        NSDictionary* answer = move_to(channel.socket, first, @"copy");
        NSDictionary* done = wait_move(channel.socket, number(answer, @"move_id"));
        CHECK(done && text_of(done[@"last_move"], @"state") == "done");
        const std::string first_target = dm::real_dir(first) + channel.name + "/";
        CHECK(dm::read_pointer(channel.name) == first_target);
        const std::string second = fresh_dir("second");
        write_text(second + channel.name + "/default.json", "{ not json");
        answer = move_to(channel.socket, second, @"use_existing");
        done = wait_move(channel.socket, number(answer, @"move_id"));
        CHECK(done && text_of(done[@"last_move"], @"error") == "start_failed");
        CHECK(dm::read_pointer(channel.name) == first_target);
        CHECK(channel.current() == first_target);
    }
}

// Old files that cannot be deleted are counted (a folder of the old data made read-only).
void test_leftovers_counted() {
    dm::set_test_hooks(base_hooks());
    Channel channel("ZhiyiLeft");
    CHECK(channel.start());
    write_text(channel.fallback + "plugins/stuck/a.txt", "a");
    write_text(channel.fallback + "plugins/stuck/b.txt", "b");
    chmod((channel.fallback + "plugins/stuck").c_str(), 0555);
    const std::string chosen = fresh_dir("left");
    NSDictionary* answer = move_to(channel.socket, chosen, @"copy");
    NSDictionary* done = wait_move(channel.socket, number(answer, @"move_id"));
    CHECK(done && text_of(done[@"last_move"], @"state") == "done");
    CHECK(number(done[@"last_move"], @"left") == 2);
    CHECK(exists(channel.fallback + "plugins/stuck/a.txt"));
    CHECK(!exists(channel.fallback + "default.json"));
    CHECK(read_text(dm::real_dir(chosen) + channel.name + "/plugins/stuck/b.txt") == "b");
    chmod((channel.fallback + "plugins/stuck").c_str(), 0700);
}

// -stop while the copy runs: the copy is cancelled and removed, the pointer is not touched, no
// core is started again, and the old data is complete.
// -stop while the move queue is at `at` ("copy_file": the first file; "copied": the copy is
// complete and not switched yet). Either way nothing stays: no copy, no pointer, the old data as it
// was, the status "failed"/"stopped", and no core is started again. During the copy the copy also
// ends at once (cancelled before the next file).
void stop_at(const char* at) {
    Channel channel(std::strcmp(at, "copied") == 0 ? "ZhiyiStopCopied" : "ZhiyiStop");
    dm::set_test_hooks(base_hooks());
    CHECK(channel.start());
    for (int i = 0; i < 6; ++i) write_text(channel.fallback + "wordlists/f" + std::to_string(i) + ".txt", "data");
    const std::string chosen = fresh_dir("stop");
    std::mutex mutex;
    std::condition_variable event;
    bool in_copy = false;
    bool released = false;
    int files = 0;
    dm::TestHooks hooks = base_hooks();
    hooks.step = [&](const char* step) {
        std::unique_lock<std::mutex> lock(mutex);
        if (std::strcmp(step, "copy_file") == 0) ++files;
        if (std::strcmp(step, at) != 0) return;
        if (in_copy) return;  // the first time only
        in_copy = true;
        event.notify_all();
        event.wait_for(lock, std::chrono::seconds(20), [&] { return released; });
    };
    dm::set_test_hooks(hooks);
    NSDictionary* answer = move_to(channel.socket, chosen, @"copy");
    CHECK(answer && flag(answer, @"accepted"));
    const unsigned long long id = number(answer, @"move_id");
    CHECK(pump_until([&] {
        std::lock_guard<std::mutex> lock(mutex);
        return in_copy;
    }, 10));
    const auto old_tree = tree(channel.fallback);
    std::thread releaser([&] {
        std::this_thread::sleep_for(std::chrono::milliseconds(800));
        std::lock_guard<std::mutex> lock(mutex);
        released = true;
        event.notify_all();
    });
    must_finish("stop during a copy", 30, [&] { [channel.service stop]; });
    {
        // -stop returned only after the move queue was done: the copy is gone already, before
        // the main queue runs anything (the queue was held until the releaser let it go).
        std::lock_guard<std::mutex> lock(mutex);
        CHECK(released);
    }
    CHECK(!exists(chosen + channel.name));
    releaser.join();
    pump_for(0.5);  // anything the move queued for the main queue runs now: it must not restart
    CHECK(!channel.service.isRunning);
    CHECK(!exists(chosen + channel.name));
    CHECK(dm::read_pointer(channel.name).empty());
    CHECK(same_tree(old_tree, tree(channel.fallback)));
    const dm::Status status = dm::status();
    CHECK(status.id == id && status.state == "failed" && status.error == "stopped");
    CHECK(!dm::move_active());
    {
        std::lock_guard<std::mutex> lock(mutex);
        if (std::strcmp(at, "copy_file") == 0) {
            CHECK(files == 1);  // cancelled before the second file
        } else {
            CHECK(files >= 6);  // the six and what the engine keeps there
        }
    }
    channel.service = nil;
    dm::set_test_hooks(base_hooks());
}

void test_stop_during_copy() { stop_at("copy_file"); }
void test_stop_after_copy() { stop_at("copied"); }

// The answer to a move is written before the core that sent it stops: a client that reads it only
// after the stop began still gets it (the stop waits for the handler and its write).
void test_answer_comes_before_the_stop() {
    dm::set_test_hooks(base_hooks());
    Channel channel("ZhiyiAnswer");
    CHECK(channel.start());
    const std::string chosen = fresh_dir("answer");
    std::atomic<bool> stopped_seen{false};
    dm::TestHooks hooks = base_hooks();
    hooks.step = [&](const char* step) {
        if (std::strcmp(step, "stopped") == 0) stopped_seen.store(true);
    };
    dm::set_test_hooks(hooks);
    // From another thread, so that the main queue is free to run the move as soon as it is
    // scheduled.
    NSDictionary* answer = nil;
    std::atomic<bool> answered{false};
    std::thread asker([&] {
        answer = move_to(channel.socket, chosen, @"copy");
        answered.store(true);
    });
    CHECK(pump_until([&] { return answered.load(); }, 20));
    asker.join();
    CHECK(answer && flag(answer, @"accepted"));
    NSDictionary* done = wait_move(channel.socket, number(answer, @"move_id"));
    CHECK(done && text_of(done[@"last_move"], @"state") == "done");
    CHECK(stopped_seen.load());
    dm::set_test_hooks(base_hooks());
}

// -stop after the switch, while the old folder is deleted: the new folder is the data now (the
// pointer names it, the next start uses it). Nothing of it is undone; the deletion ends; no core
// is started again.
void test_stop_while_deleting() {
    Channel channel("ZhiyiStopDel");
    dm::set_test_hooks(base_hooks());
    CHECK(channel.start());
    CHECK(!type_picks(channel.service).empty());
    const std::string chosen = fresh_dir("stop-del");
    const std::string target = dm::real_dir(chosen) + channel.name + "/";
    std::mutex mutex;
    std::condition_variable event;
    bool held = false;
    bool released = false;
    dm::TestHooks hooks = base_hooks();
    hooks.step = [&](const char* step) {
        if (std::strcmp(step, "deleted") != 0) return;
        std::unique_lock<std::mutex> lock(mutex);
        held = true;
        event.notify_all();
        event.wait_for(lock, std::chrono::seconds(20), [&] { return released; });
    };
    dm::set_test_hooks(hooks);
    NSDictionary* answer = move_to(channel.socket, chosen, @"copy");
    CHECK(answer && flag(answer, @"accepted"));
    const unsigned long long id = number(answer, @"move_id");
    CHECK(pump_until([&] {
        std::lock_guard<std::mutex> lock(mutex);
        return held;
    }, 20));
    const auto new_tree = tree(target);
    CHECK(new_tree.count("default.json") == 1 && new_tree.count("learning_pinyin.tsv") == 1);
    std::thread releaser([&] {
        std::this_thread::sleep_for(std::chrono::milliseconds(300));
        std::lock_guard<std::mutex> lock(mutex);
        released = true;
        event.notify_all();
    });
    must_finish("stop while deleting", 30, [&] { [channel.service stop]; });
    releaser.join();
    pump_for(0.5);
    CHECK(!channel.service.isRunning);
    // (The stop of the new core saves into it again: the files are compared by name.)
    for (const auto& entry : new_tree) {
        if (!exists(target + entry.first)) std::printf("  gone: %s\n", entry.first.c_str());
        CHECK(exists(target + entry.first));
    }
    CHECK(dm::read_pointer(channel.name) == target);
    CHECK(str([ZYBService defaultUserDataDirectoryNamed:ns(channel.name)]) == target);
    CHECK(!exists(channel.fallback));
    const dm::Status status = dm::status();
    CHECK(status.id == id && status.state == "done");
    channel.service = nil;
    dm::set_test_hooks(base_hooks());
}

// -stop while a failed move is undone (replace, and the new folder does not start): the stop waits
// for the undo and does not undo again. A second undo would take the data put back at the target
// for the copy and delete it.
void test_stop_while_undoing() {
    Channel channel("ZhiyiStopUndo");
    dm::set_test_hooks(base_hooks());
    CHECK(channel.start());
    CHECK(!type_picks(channel.service).empty());
    const std::string chosen = fresh_dir("stop-undo");
    write_text(chosen + channel.name + "/default.json", "{\"engine\":{\"page_size\":4}}");
    write_text(chosen + channel.name + "/learning_pinyin.tsv", "theirs\n");
    write_text(chosen + channel.name + "/skins/x/y.txt", "y");
    const auto before = tree(chosen);
    const std::string copied_settings = dm::real_dir(chosen) + channel.name + "/default.json";
    std::mutex mutex;
    std::condition_variable event;
    bool held = false;
    bool released = false;
    int undone = 0;
    dm::TestHooks hooks = base_hooks();
    hooks.step = [&](const char* step) {
        if (std::strcmp(step, "copied") == 0) write_text(copied_settings, "{ broken");  // no start
        if (std::strcmp(step, "undone") != 0) return;
        std::unique_lock<std::mutex> lock(mutex);
        ++undone;
        if (held) return;
        held = true;
        event.notify_all();
        event.wait_for(lock, std::chrono::seconds(20), [&] { return released; });
    };
    dm::set_test_hooks(hooks);
    NSDictionary* answer = move_to(channel.socket, chosen, @"replace");
    CHECK(answer && flag(answer, @"accepted"));
    const unsigned long long id = number(answer, @"move_id");
    CHECK(pump_until([&] {
        std::lock_guard<std::mutex> lock(mutex);
        return held;
    }, 20));
    std::thread releaser([&] {
        std::this_thread::sleep_for(std::chrono::milliseconds(300));
        std::lock_guard<std::mutex> lock(mutex);
        released = true;
        event.notify_all();
    });
    must_finish("stop while undoing", 30, [&] { [channel.service stop]; });
    releaser.join();
    pump_for(0.5);
    CHECK(!channel.service.isRunning);
    {
        std::lock_guard<std::mutex> lock(mutex);
        CHECK(undone == 1);
    }
    CHECK(same_tree(before, tree(chosen)));  // the data that was there, back and complete
    CHECK(exists(channel.fallback + "default.json") && exists(channel.fallback + "learning_pinyin.tsv"));
    CHECK(dm::read_pointer(channel.name).empty());
    const dm::Status status = dm::status();
    CHECK(status.id == id && status.state == "failed");
    channel.service = nil;
    dm::set_test_hooks(base_hooks());
}

// A copy that did not finish (the process ended in the middle: here the copy is cancelled and
// not undone) is not taken for Zhiyi data: it cannot be used as data that is there (use_existing
// would adopt half of it and delete the complete old data). A finished copy leaves no marker.
void test_partial_copy_is_not_data() {
    dm::set_test_hooks(base_hooks());
    const std::string name = "ZhiyiPartial" + std::to_string(++g_counter);
    const std::string source = fresh_dir("partial-source");
    // Only files that mark Zhiyi data: whichever the copy takes first, the folder would look
    // like data without the marker.
    for (const char* file : {"default.json", "learning_pinyin.tsv", "user_pinyin.tsv", "learning_english.json",
                             "input_state.json"}) {
        write_text(source + file, "x");
    }
    dm::Context context;
    context.name = name;
    context.current = source;
    const std::string chosen = fresh_dir("partial-to");
    dm::Plan plan;
    plan.mode = dm::Mode::kCopy;
    plan.from = dm::real_dir(source);
    plan.to = dm::real_dir(chosen) + name + "/";
    plan.name = name;
    std::atomic<bool> cancel{false};
    int files = 0;
    bool looked = false;
    bool looked_like_data = true;
    std::string error_mid_copy;
    dm::TestHooks hooks = base_hooks();
    hooks.step = [&](const char* step) {
        if (std::strcmp(step, "copy_file") != 0 || ++files != 3) return;
        // Two files are in the target now.
        looked = true;
        looked_like_data = dm::has_zhiyi_data(plan.to);
        error_mid_copy = dm::check(context, chosen, false, dm::Mode::kNone).error;
        cancel.store(true);
    };
    dm::set_test_hooks(hooks);
    dm::Undo undo;
    std::string error;
    CHECK(!dm::copy_data(plan, &undo, &error, &cancel, nullptr));
    CHECK(error == "cancelled");
    CHECK(looked && !looked_like_data);
    CHECK(error_mid_copy == "target_not_empty");
    // Left as a process that ended would leave it.
    CHECK(exists(plan.to + "default.json") || exists(plan.to + "learning_pinyin.tsv") ||
          exists(plan.to + "user_pinyin.tsv") || exists(plan.to + "learning_english.json") ||
          exists(plan.to + "input_state.json"));
    CHECK(!dm::has_zhiyi_data(plan.to));
    for (dm::Mode mode : {dm::Mode::kNone, dm::Mode::kUseExisting, dm::Mode::kReplace, dm::Mode::kCopy}) {
        const dm::Check result = dm::check(context, chosen, false, mode);
        CHECK(!result.ok && result.error == "target_not_empty" && !result.existing);
    }
    dm::undo_copy(plan, undo);
    CHECK(!exists(plan.to));
    // Complete: the same files, no marker.
    dm::set_test_hooks(base_hooks());
    cancel.store(false);
    const char mark[] = "0083;00000000;Safari;";  // a downloaded file stays marked
    CHECK(setxattr((source + "default.json").c_str(), "com.apple.quarantine", mark, sizeof(mark) - 1, 0, 0) == 0);
    CHECK(dm::copy_data(plan, &undo, &error, &cancel, nullptr));
    CHECK(same_tree(tree(source), tree(plan.to)));
    CHECK(getxattr((plan.to + "default.json").c_str(), "com.apple.quarantine", nullptr, 0, 0, 0) > 0);
    CHECK(dm::has_zhiyi_data(plan.to));
    CHECK(dm::check(context, chosen, false, dm::Mode::kNone).existing);
    remove_all(plan.to);
}

// 1.9.0's user files make a folder Zhiyi data on their own (Traditional, 粵拼, the profile's
// numbers): a folder where a user typed only Traditional is not taken for an empty one.
void test_new_user_files_are_data() {
    for (const char* name : {"user_pinyin_hant.tsv", "learning_pinyin_hant.tsv", "user_jyutping.tsv",
                             "learning_jyutping.tsv", "user_wubi_hant.tsv", "learning_wubi_hant.tsv",
                             "profile_stats.json"}) {
        const std::string dir = fresh_dir("hant");
        CHECK(!dm::has_zhiyi_data(dir));
        write_text(dir + name, "x");
        CHECK(dm::has_zhiyi_data(dir));
        write_text(dir + ".zhiyi-incomplete", "");
        CHECK(!dm::has_zhiyi_data(dir));
        remove_all(dir);
    }
}

// The experience log (privacy.experience_program) is one object of the process: after a move it
// writes into the new folder's logs/ (the old one is deleted), and starts a new run there as a
// new process would; a second service on another folder in the same process logs into that one.
void test_experience_log_follows() {
    dm::set_test_hooks(base_hooks());
    auto starts = [](const std::string& path) {
        const std::string text = read_text(path);
        int count = 0;
        for (std::size_t at = text.find("\"event\":\"start\""); at != std::string::npos;
             at = text.find("\"event\":\"start\"", at + 1)) {
            ++count;
        }
        return count;
    };
    const char* settings = "{\"laya\":{\"rank\":false,\"compose\":false,\"next_words\":false},\"privacy\":{\"experience_program\":true}}";
    std::string target;
    {
        Channel channel("ZhiyiExp");
        write_text(channel.fallback + "default.json", settings);
        CHECK(channel.start());
        const std::string old_log = channel.fallback + "logs/experience.jsonl";
        CHECK(starts(old_log) == 1);
        CHECK(!type_picks(channel.service).empty());
        const std::string chosen = fresh_dir("exp");
        target = dm::real_dir(chosen) + channel.name + "/";
        NSDictionary* answer = move_to(channel.socket, chosen, @"copy");
        CHECK(answer && flag(answer, @"accepted"));
        NSDictionary* done = wait_move(channel.socket, number(answer, @"move_id"));
        CHECK(done && text_of(done[@"last_move"], @"state") == "done");
        CHECK(channel.current() == target && !exists(channel.fallback));
        const std::string new_log = target + "logs/experience.jsonl";
        // The copied log, and the new run's start in it.
        CHECK(starts(new_log) == 2);
        if (starts(new_log) != 2) std::printf("  %d start records in the new log\n", starts(new_log));
        CHECK(!type_picks(channel.service).empty());
        // A health record (an error) is written at the stop: into the new folder.
        cxxime::ExperienceLog::instance().record_error();
        const std::string before = read_text(new_log);
        must_finish("stop", 30, [&] { [channel.service stop]; });
        channel.service = nil;
        const std::string after = read_text(new_log);
        CHECK(after.size() > before.size() && after.find("\"event\":\"health\"", before.size()) != std::string::npos);
        CHECK(!exists(channel.fallback));  // nothing wrote into the deleted folder
    }
    {
        Channel second("ZhiyiExpTwo");
        write_text(second.fallback + "default.json", settings);
        const std::string first_log = read_text(target + "logs/experience.jsonl");
        CHECK(second.start());
        CHECK(starts(second.fallback + "logs/experience.jsonl") == 1);
        cxxime::ExperienceLog::instance().record_error();
        must_finish("stop", 30, [&] { [second.service stop]; });
        second.service = nil;
        CHECK(read_text(second.fallback + "logs/experience.jsonl").find("\"event\":\"health\"") != std::string::npos);
        CHECK(read_text(target + "logs/experience.jsonl") == first_log);  // the first folder is left alone
    }
    remove_all(target);
}

// A move after which the engine starts neither on the new folder nor again on the old one (the
// old settings broke during the move): the service says so (engineLost), has no engine, and has
// given up the process slot, so it can be started again once the folder can be used.
void test_engine_lost_after_failed_restart() {
    dm::set_test_hooks(base_hooks());
    Channel channel("ZhiyiLost");
    CHECK(channel.start());
    CHECK(!channel.service.engineLost);
    const std::string chosen = fresh_dir("lost");
    write_text(chosen + channel.name + "/default.json", "{ not json");
    const std::string old_settings = channel.fallback + "default.json";
    const std::string good = "{\"laya\":{\"rank\":false,\"compose\":false,\"next_words\":false}}";
    dm::TestHooks hooks = base_hooks();
    hooks.step = [old_settings](const char* step) {
        if (std::strcmp(step, "stopped") == 0) write_text(old_settings, "{ broken");
    };
    dm::set_test_hooks(hooks);
    NSDictionary* answer = move_to(channel.socket, chosen, @"use_existing");
    CHECK(answer && flag(answer, @"accepted"));
    CHECK(pump_until([&] { return channel.service.engineLost == YES; }, 30));
    const dm::Status status = dm::status();
    CHECK(status.state == "failed" && status.error == "start_failed");
    CHECK(!channel.service.isRunning);
    CHECK([channel.service createSessionWithCapabilities:kMacCapabilities] == nil);
    CHECK(dm::read_pointer(channel.name).empty());
    dm::set_test_hooks(base_hooks());

    // Another service of the process can start: the slot is free.
    {
        Channel other("ZhiyiLostOther");
        CHECK(other.start());
    }
    // And this one, once its settings can be read again.
    ZYBServiceConfiguration* config = channel.configuration(ns(channel.fallback));
    NSError* error = nil;
    CHECK(![channel.service startWithConfiguration:config error:&error]);
    CHECK(error.code == ZYBErrorConfigInvalid);
    CHECK(channel.service.engineLost);  // until a start works
    write_text(old_settings, good);
    error = nil;
    CHECK([channel.service startWithConfiguration:config error:&error]);
    CHECK(!channel.service.engineLost && channel.service.isRunning);
    CHECK(!type_picks(channel.service).empty());
}

// Settings that the writer of a core applied are delivered on the main queue; when that core has
// stopped, or another one has taken its place, by then, they are not (the shell would show the
// settings of a folder that is no longer in use).
void test_stale_config_not_delivered() {
    dm::set_test_hooks(base_hooks());
    for (const bool replaced : {false, true}) {
        Channel channel(replaced ? "ZhiyiStaleNew" : "ZhiyiStaleStop");
        ZYBServiceConfiguration* config = channel.configuration(ns(channel.fallback));
        // The apply is held on the writer thread until the exit sequence reaches the writer, which
        // drains it: it is applied (and its notice queued) while -stop runs on the main thread.
        auto mutex = std::make_shared<std::mutex>();
        auto event = std::make_shared<std::condition_variable>();
        auto held = std::make_shared<bool>(false);
        auto release = std::make_shared<bool>(false);
        config.failApplyForTesting = ^BOOL {
          std::unique_lock<std::mutex> lock(*mutex);
          *held = true;
          event->notify_all();
          event->wait_for(lock, std::chrono::seconds(20), [&] { return *release; });
          return NO;
        };
        config.exitStepHookForTesting = ^(const char* step) {
          if (std::strcmp(step, "writer") != 0) return;
          std::lock_guard<std::mutex> lock(*mutex);
          *release = true;
          event->notify_all();
        };
        channel.service = [[ZYBService alloc] init];
        NSError* error = nil;
        CHECK([channel.service startWithConfiguration:config error:&error]);
        NSMutableArray<NSString*>* notified = [NSMutableArray array];
        channel.service.configDidChange = ^(NSString* json) {
          [notified addObject:json ?: @""];
        };
        CHECK([channel.service enqueueConfigPatch:@"{\"engine\":{\"page_size\":4}}"]);
        {
            std::unique_lock<std::mutex> lock(*mutex);
            CHECK(event->wait_for(lock, std::chrono::seconds(20), [&] { return *held; }));
        }
        // Kept, so that the next core cannot get the same address.
        const std::shared_ptr<zyb::Core> old = [channel.service coreForTesting];
        must_finish("stop", 30, [&] { [channel.service stop]; });
        // It was applied, so its notice is queued.
        id applied = [NSJSONSerialization JSONObjectWithData:[ns(old->runtime_json()) dataUsingEncoding:NSUTF8StringEncoding]
                                                     options:0
                                                       error:nil];
        CHECK([applied[@"engine"][@"page_size"] intValue] == 4);
        if (replaced) {
            error = nil;
            CHECK([channel.service startWithConfiguration:channel.configuration(ns(fresh_dir("stale")))
                                                    error:&error]);
            CHECK([channel.service coreForTesting] != old);
        }
        pump_for(0.5);
        CHECK(notified.count == 0);
        if (notified.count != 0) {
            std::printf("  the notice of a %s core was delivered\n", replaced ? "replaced" : "stopped");
        }
        // A change of the core that runs now still arrives.
        if (replaced) {
            CHECK([channel.service enqueueConfigPatch:@"{\"engine\":{\"page_size\":6}}"]);
            CHECK(pump_until([&] { return notified.count == 1; }, 20));
        }
        channel.service.configDidChange = nil;
    }
}

// ---- What is Zhiyi's, and what is the user's (cxxime/data_files.h) ----

void test_data_file_names() {
    using cxxime::is_data_entry;
    for (const char* name : {"default.json", "DEFAULT.JSON", "user_pinyin.tsv.tmp", "user_pinyin.tsv.tmp77",
                             "user_pinyin.tsv.tmp.1234.5", "skin_loading", ".zhiyi-incomplete", ".zhiyi-write-test",
                             ".zhiyi-write-test-123", "laya-gpu.json"}) {
        CHECK(is_data_entry(name, false));
        CHECK(!is_data_entry(name, true));
    }
    for (const char* name : {"skins", "Skins", "local-voice", "voice", "voice-qwen3-asr", "plugin-data"}) {
        CHECK(is_data_entry(name, true) == (std::strcmp(name, "local-voice") != 0));
        CHECK(!is_data_entry(name, false));
    }
    for (const char* name : {"", "default.jso", "default.json.bak", "user_pinyin.tsv.tmp.old", "default.json.tm",
                             "notes.txt", "local", ".zhiyi-write-test-", ".zhiyi-write-test-1x", ".DS_Store",
                             "s\xC5\xBFins", "\xE2\x84\xAAins"}) {  // no folding of letters that are not ASCII
        CHECK(!is_data_entry(name, false) && !is_data_entry(name, true));
    }
}

// A plan between two folders made for one test (no service).
struct Folders {
    std::string from = fresh_dir("own-from");
    std::string chosen = fresh_dir("own-to");
    std::string elsewhere = fresh_dir("own-elsewhere");
    dm::Plan plan;
    dm::Context context;
    dm::Undo undo;
    std::string error;

    explicit Folders(dm::Mode mode) {
        context.name = "ZhiyiOwn";
        context.current = from;
        plan.mode = mode;
        plan.name = context.name;
        plan.from = from;
        plan.to = chosen + context.name + "/";
        write_text(from + "default.json", "mine");
        write_text(from + "skins/blue/skin.json", "blue");
        write_text(from + "local/voice/v1/model.bin", "model");
        write_text(from + "local/plugin_consent.json", "{}");
        write_text(elsewhere + "keep/me.txt", "keep");
    }
    bool copy() { return dm::copy_data(plan, &undo, &error, nullptr, nullptr); }
    void fail_after(int files) {
        dm::TestHooks hooks = base_hooks();
        hooks.fail_after_files = files;
        dm::set_test_hooks(hooks);
    }
};

// Adds files of the user's to a data folder: beside Zhiyi's, in local/, a link, names of the list
// of the other kind.
void add_user_files(const std::string& dir, const std::string& elsewhere) {
    write_text(dir + "notes.txt", "notes");
    write_text(dir + "default.json.bak", "a copy by hand");
    write_text(dir + "photos/1.jpg", "photo");
    write_text(dir + "local/mine.db", "db");
    write_text(dir + "local/plugins-old/x", "x");
    write_text(dir + "backup-state.json/deep.txt", "a folder");
    symlink(elsewhere.c_str(), (dir + "my-link").c_str());
}
const char* const kUserFiles[] = {"notes.txt", "default.json.bak", "photos/1.jpg", "local/mine.db",
                                  "local/plugins-old/x", "backup-state.json/deep.txt", "my-link"};
constexpr std::size_t kUserEntries = 11;  // of tree(): with the folders photos, local, ...

// Through the service: the user's files stay in the old and in the new folder, are not measured,
// and the status names the folders; then back to the default, where the files of the first move are.
void test_users_files_stay() {
    dm::set_test_hooks(base_hooks());
    Channel channel("ZhiyiOwn");
    CHECK(channel.start());
    write_text(channel.fallback + "skins/blue/skin.json", "{}");
    const std::string elsewhere = fresh_dir("elsewhere");
    write_text(elsewhere + "keep/me.txt", "keep");
    const std::uint64_t size = dm::data_size(channel.fallback);
    add_user_files(channel.fallback, elsewhere);
    CHECK(dm::data_size(channel.fallback) == size);
    const std::string chosen = fresh_dir("own");
    const std::string target = dm::real_dir(chosen) + channel.name + "/";
    write_text(target + "theirs.txt", "theirs");
    write_text(target + "local/theirs/a", "a");
    NSDictionary* answer = check_folder(channel.socket, chosen);
    CHECK(answer && flag(answer, @"ok") && !flag(answer, @"existing"));
    answer = move_to(channel.socket, chosen, @"copy");
    CHECK(answer && flag(answer, @"accepted"));
    NSDictionary* done = wait_move(channel.socket, number(answer, @"move_id"));
    NSDictionary* last = done[@"last_move"];
    CHECK(done && text_of(last, @"state") == "done" && number(last, @"left") == 0);
    NSArray* other = @[ ns(channel.fallback), ns(channel.fallback + "local/") ];
    CHECK([last[@"other"] isEqual:other]);
    for (const char* name : kUserFiles) {
        CHECK(exists(channel.fallback + name));
        CHECK(!exists(target + name));
    }
    CHECK(tree(channel.fallback).size() == kUserEntries);  // and nothing of Zhiyi's
    CHECK(read_text(elsewhere + "keep/me.txt") == "keep");
    CHECK(read_text(target + "theirs.txt") == "theirs" && read_text(target + "local/theirs/a") == "a");
    CHECK(exists(target + "skins/blue/skin.json") && !type_picks(channel.service).empty());
    // Back: the user's files there are no obstacle.
    answer = data_folder(channel.socket, @{@"operation" : @"move", @"default" : @YES, @"mode" : @"copy"});
    CHECK(answer && flag(answer, @"accepted"));
    done = wait_move(channel.socket, number(answer, @"move_id"));
    CHECK(done && text_of(done[@"last_move"], @"state") == "done");
    NSArray* there = @[ ns(target), ns(target + "local/") ];
    CHECK([done[@"last_move"][@"other"] isEqual:there]);
    CHECK(tree(target).size() == 4);  // theirs.txt, local, local/theirs, local/theirs/a
    for (const char* name : kUserFiles) CHECK(exists(channel.fallback + name));
    CHECK(exists(channel.fallback + "skins/blue/skin.json"));
    // Nothing of the user's: [].
    answer = move_to(channel.socket, fresh_dir("own-none"), @"copy");
    done = wait_move(channel.socket, number(answer, @"move_id"));
    CHECK([done[@"last_move"][@"other"] isKindOfClass:[NSArray class]]);
}

// 高级模型 and the notes of 记忆, with those a damaged notes.json was put aside as: moved, and nothing of
// them is left or taken for the user's.
void test_model_and_notes_move() {
    dm::set_test_hooks(base_hooks());
    Folders f(dm::Mode::kCopy);
    const char* const kNames[] = {"uni/uni.json", "uni/v1/base.gguf", "uni/download/ab/base.gguf",
                                  "notes.json", "notes.broken.json", "notes.broken.2.json"};
    for (const char* name : kNames) write_text(f.from + name, name);
    CHECK(f.copy());
    for (const char* name : kNames) CHECK(read_text(f.plan.to + name) == name);
    const dm::Removed removed = dm::remove_data(f.from);
    CHECK(removed.left == 0 && removed.other.empty() && !exists(f.from));
}

// Which folders are named, and what does not keep a folder: Finder's files.
void test_remove_data() {
    dm::set_test_hooks(base_hooks());
    {
        Folders f(dm::Mode::kCopy);
        write_text(f.from + ".DS_Store", "finder");
        write_text(f.from + "._default.json", "finder");
        write_text(f.from + "local/.DS_Store", "finder");
        write_text(f.from + "user_pinyin.tsv.tmp.12.3", "interrupted");
        const dm::Removed removed = dm::remove_data(f.from);
        CHECK(removed.left == 0 && removed.other.empty());
        CHECK(!exists(f.from));
    }
    {
        Folders f(dm::Mode::kCopy);  // only local/ holds something: the folder above stays for it
        write_text(f.from + ".DS_Store", "finder");
        write_text(f.from + "local/mine.db", "db");
        const dm::Removed removed = dm::remove_data(f.from);
        CHECK(removed.other == std::vector<std::string>{f.from + "local/"});
        CHECK(exists(f.from + "local/mine.db") && !exists(f.from + "local/voice") && !exists(f.from + "default.json"));
    }
    {
        Folders f(dm::Mode::kCopy);  // only the folder itself: local/ goes
        write_text(f.from + "notes.txt", "notes");
        const dm::Removed removed = dm::remove_data(f.from);
        CHECK(removed.other == std::vector<std::string>{f.from});
        CHECK(!exists(f.from + "local") && read_text(f.from + "notes.txt") == "notes");
    }
    CHECK(dm::remove_data(fresh_dir("own-gone") + "nothing/").other.empty());
}

// Links are copied and deleted as links; what they point at is neither copied nor deleted.
void test_links_are_not_followed() {
    dm::set_test_hooks(base_hooks());
    Folders f(dm::Mode::kCopy);
    remove_all(f.from + "local");
    symlink(f.elsewhere.c_str(), (f.from + "local").c_str());
    symlink(f.elsewhere.c_str(), (f.from + "plugins").c_str());
    symlink(f.elsewhere.c_str(), (f.from + "skins/linked").c_str());
    symlink(f.elsewhere.c_str(), (f.from + "my-link").c_str());
    CHECK(dm::data_size(f.from) == 8);  // "mine", "blue"
    CHECK(f.copy());
    char target[PATH_MAX] = {};
    for (const char* name : {"local", "plugins", "skins/linked"}) {
        CHECK(readlink((f.plan.to + name).c_str(), target, sizeof(target) - 1) == static_cast<ssize_t>(f.elsewhere.size()));
    }
    CHECK(!exists(f.plan.to + "my-link"));
    CHECK(dm::remove_data(f.from).other == std::vector<std::string>{f.from});
    CHECK(exists(f.from + "my-link") && !exists(f.from + "local") && !exists(f.from + "plugins"));
    CHECK(read_text(f.elsewhere + "keep/me.txt") == "keep");
}

// A failed copy, and a start that failed after a whole copy: the target is as it was, the user's
// files, the replaced data and the leftovers of Zhiyi's included.
void test_undo_leaves_the_target_as_it_was() {
    for (const dm::Mode mode : {dm::Mode::kCopy, dm::Mode::kReplace}) {
        for (const int files : {0, 1, 2, 3, -1}) {
            dm::set_test_hooks(base_hooks());
            Folders f(mode);
            add_user_files(f.plan.to, f.elsewhere);
            // kCopy: what an earlier move could not delete, under names that are copied too.
            write_text(f.plan.to + "updates/old.pkg", "old update");
            write_text(f.plan.to + "local/plugin_consent.json", "old");
            if (mode == dm::Mode::kReplace) {
                write_text(f.plan.to + "skins/blue/skin.json", "old blue");
                write_text(f.plan.to + "skins/red/skin.json", "red");
                write_text(f.plan.to + "default.json", "theirs");
                write_text(f.plan.to + "local/voice/voice.json", "theirs");
            }
            const auto before = tree(f.chosen);
            f.fail_after(files);
            CHECK(f.copy() == (files < 0));
            if (files < 0) {
                CHECK(!exists(f.plan.to + ".zhiyi-incomplete") && dm::has_zhiyi_data(f.plan.to));
                CHECK(read_text(f.plan.to + "skins/blue/skin.json") == "blue");
                CHECK(!exists(f.plan.to + "skins/red"));
                CHECK(exists(f.plan.to + "updates/old.pkg") == (mode == dm::Mode::kCopy));
                for (const char* name : kUserFiles) CHECK(exists(f.plan.to + name));
                write_text(f.plan.to + "input_state.json", "written by the engine that did not stay");
                write_text(f.plan.to + "logs/problems.log", "why");
                write_text(f.plan.to + "local/skin_loading", "x");
            } else {
                CHECK(f.error == "copy_failed");
            }
            dm::undo_copy(f.plan, f.undo);
            CHECK(same_tree(before, tree(f.chosen)));
        }
    }
    dm::set_test_hooks(base_hooks());
    // A folder the copy made, where the user puts a file meanwhile: the file stays.
    Folders f(dm::Mode::kCopy);
    CHECK(f.copy());
    write_text(f.plan.to + "notes.txt", "notes");
    dm::undo_copy(f.plan, f.undo);
    CHECK(tree(f.plan.to).size() == 1 && read_text(f.plan.to + "notes.txt") == "notes");
    // After the switch the replaced data goes, with the folder it was put in.
    Folders g(dm::Mode::kReplace);
    write_text(g.plan.to + "default.json", "theirs");
    write_text(g.plan.to + "notes.txt", "notes");
    CHECK(g.copy());
    CHECK(tree(g.chosen).count(".ZhiyiOwn.zhiyi-replaced") == 1);
    CHECK(dm::drop_aside(g.undo) == 0);
    CHECK(entries_in(g.chosen) == 1 && exists(g.plan.to + "notes.txt"));
}

// Something of the user's under a name the data needs: refused before anything is changed.
void test_a_users_file_in_the_way() {
    dm::set_test_hooks(base_hooks());
    for (const char* name : {"skins", "local", "local/voice", "default.json/x"}) {
        for (const dm::Mode mode : {dm::Mode::kCopy, dm::Mode::kReplace}) {
            Folders f(mode);
            write_text(f.plan.to + name, "the user's");
            if (mode == dm::Mode::kReplace) write_text(f.plan.to + "learning_pinyin.tsv", "theirs");
            const auto before = tree(f.chosen);
            CHECK(dm::check(f.context, f.chosen, false, mode).error == "target_not_empty");
            CHECK(!f.copy() && f.error == "target_not_empty");
            dm::undo_copy(f.plan, f.undo);
            CHECK(same_tree(before, tree(f.chosen)));
        }
    }
}

// A link "local" in the data where the target has a real folder local/: the folder makes way as a
// whole, so nothing of the user's may be in it.
void test_a_link_local_and_a_folder_local() {
    dm::set_test_hooks(base_hooks());
    for (const dm::Mode mode : {dm::Mode::kCopy, dm::Mode::kReplace}) {
        for (const bool users : {true, false}) {
            Folders f(mode);
            remove_all(f.from + "local");
            symlink(f.elsewhere.c_str(), (f.from + "local").c_str());
            write_text(f.plan.to + "local/plugin_consent.json", "theirs");
            if (users) write_text(f.plan.to + "local/mine.db", "db");
            if (mode == dm::Mode::kReplace) write_text(f.plan.to + "default.json", "theirs");
            const auto before = tree(f.chosen);
            const dm::Check check = dm::check(f.context, f.chosen, false, mode);
            if (users) {
                CHECK(check.error == "target_not_empty");
                CHECK(!f.copy() && f.error == "target_not_empty");
            } else {
                CHECK(check.ok && f.copy());
                struct stat info;
                CHECK(lstat((f.plan.to + "local").c_str(), &info) == 0 && S_ISLNK(info.st_mode));
            }
            dm::undo_copy(f.plan, f.undo);
            CHECK(same_tree(before, tree(f.chosen)));
            CHECK(read_text(f.elsewhere + "keep/me.txt") == "keep");
        }
    }
}

// Words, phrases or skins without the settings beside them: asked about, never replaced unasked.
void test_some_data_is_existing_data() {
    dm::set_test_hooks(base_hooks());
    for (const char* name : {"user_wubi.tsv", "words_wubi.tsv", "disabled_pinyin.tsv", "candidate_order_wubi.tsv",
                             "learning_typo.txt", "phrases/phrases.ini", "wordlists/a.txt", "skins/red/skin.json",
                             "auxcode/mine.txt", "glossary/p.tsv", "local/plugin-data/p/notes.db",
                             "local/voice/voice.json", "local/translator/m.gguf", "uni/uni.json", "notes.json"}) {
        Folders f(dm::Mode::kCopy);
        write_text(f.plan.to + name, "theirs");
        const dm::Check asked = dm::check(f.context, f.chosen, false, dm::Mode::kNone);
        CHECK(asked.ok && asked.existing);
        CHECK(dm::check(f.context, f.chosen, false, dm::Mode::kCopy).error == "needs_mode");
        CHECK(!f.copy() && f.error == "target_not_empty");
        CHECK(dm::check(f.context, f.chosen, false, dm::Mode::kUseExisting).ok);
        CHECK(read_text(f.plan.to + name) == "theirs");
    }
    for (const char* name : {"logs/old.log", "local/plugin_consent.json", "notes.txt", "input_state.json",
                             "updates/a.pkg", "local/laya-cache/x", "skins/._x", "skins/a/.DS_Store"}) {
        Folders f(dm::Mode::kCopy);
        write_text(f.plan.to + name, "x");
        mkdir((f.plan.to + "skins").c_str(), 0700);  // empty: nothing to lose
        const dm::Check asked = dm::check(f.context, f.chosen, false, dm::Mode::kNone);
        CHECK(asked.ok && !asked.existing);
    }
}

// A folder below the first level that cannot be read: the move fails, and nothing is deleted.
void test_a_folder_that_cannot_be_read() {
    dm::set_test_hooks(base_hooks());
    Folders f(dm::Mode::kCopy);
    const std::string blue = f.from + "skins/blue";
    chmod(blue.c_str(), 0300);
    CHECK(!f.copy() && f.error == "copy_failed");
    dm::undo_copy(f.plan, f.undo);
    CHECK(!exists(f.plan.to + "default.json") && exists(f.from + "default.json"));
    CHECK(dm::remove_tree(f.from + "skins") == 1);  // counted as left
    chmod(blue.c_str(), 0700);
    CHECK(read_text(blue + "/skin.json") == "blue");
    // One that can be listed, but not what is in it.
    chmod((f.from + "local").c_str(), 0600);
    Folders g(dm::Mode::kCopy);
    g.plan.from = f.from;
    CHECK(!g.copy() && g.error == "copy_failed");
    dm::undo_copy(g.plan, g.undo);
    chmod((f.from + "local").c_str(), 0700);
}

// A link that joins the two folders: whichever is deleted would take the other's data along.
void test_a_link_between_the_two_folders() {
    dm::set_test_hooks(base_hooks());
    for (const char* name : {"local", "local/voice", "skins", "plugins/deep"}) {
        for (const dm::Mode mode : {dm::Mode::kCopy, dm::Mode::kReplace, dm::Mode::kUseExisting}) {
            Folders f(mode);
            const bool use = mode == dm::Mode::kUseExisting;
            const std::string linked = use ? f.plan.to : f.from;  // the folder with the link
            const std::string other = use ? f.from : f.plan.to;
            const std::string leaf = std::string(name) == "local" ? "/plugin_consent.json" : "/x.log";
            remove_all(linked + name);
            write_text(other + name + leaf, "the data");
            write_text(linked + "default.json", "mine");
            if (std::strchr(name, '/')) mkdir((linked + std::string(name).substr(0, std::strchr(name, '/') - name)).c_str(), 0700);
            CHECK(symlink((other + name).c_str(), (linked + name).c_str()) == 0);
            const auto before = tree(f.chosen);
            const dm::Check check = dm::check(f.context, f.chosen, false, mode);
            CHECK(!check.ok && (check.error == "linked_data" || check.error == "needs_mode"));
            if (!use) {
                if (!f.copy()) CHECK(f.error == "linked_data" || f.error == "target_not_empty");
                else CHECK(false);
                dm::undo_copy(f.plan, f.undo);
                CHECK(same_tree(before, tree(f.chosen)));
            }
            CHECK(read_text(other + name + leaf) == "the data");
        }
    }
}

// The copy of a link leads to what the link led to.
void test_links_lead_to_the_same_thing() {
    dm::set_test_hooks(base_hooks());
    Folders f(dm::Mode::kCopy);
    const std::string from = dm::real_dir(f.from);
    write_text(f.from + "notes/a.txt", "the user's");  // not moved
    write_text(f.from + "skins/two/skin.json", "two");
    const std::string back = "../" + from.substr(0, from.size() - 1).substr(from.rfind('/', from.size() - 2) + 1);
    const std::map<std::string, std::string> links = {
        {"skins/inside", "two"},                                  // as it is
        {"skins/absolute", from + "skins/two"},                   // the copy
        {"skins/around", "../" + back + "/skins/two"},            // leaves the folder and returns
        {"phrases", "notes"},                                     // to the user's, which stays
        {"plugins", f.elsewhere + "keep"},
        {"glossary", "nowhere"},                                  // leads nowhere: as it is
    };
    for (const auto& [name, link] : links) CHECK(symlink(link.c_str(), (f.from + name).c_str()) == 0);
    CHECK(f.copy());
    const std::string to = dm::real_dir(f.plan.to);
    const auto end = [&](const char* name) { return dm::real_dir(f.plan.to + name); };
    CHECK(end("skins/inside") == to + "skins/two/");
    CHECK(end("skins/absolute") == to + "skins/two/");
    CHECK(end("skins/around") == to + "skins/two/");
    CHECK(end("phrases") == from + "notes/");
    CHECK(end("plugins") == dm::real_dir(f.elsewhere + "keep"));
    char text[PATH_MAX] = {};
    CHECK(readlink((f.plan.to + "glossary").c_str(), text, sizeof(text) - 1) == 7 && std::string(text) == "nowhere");
    CHECK(readlink((f.plan.to + "skins/inside").c_str(), text, sizeof(text) - 1) == 3);
    CHECK(dm::remove_data(f.from, &f.undo.copied).left == 0);
    CHECK(read_text(f.plan.to + "phrases/a.txt") == "the user's");
    CHECK(read_text(f.plan.to + "skins/absolute/skin.json") == "two");
}

// What was written in the old folder while it was copied is in no other place: it stays.
void test_a_file_written_during_the_copy_stays() {
    dm::set_test_hooks(base_hooks());
    Folders f(dm::Mode::kCopy);
    write_text(f.from + "skins/.DS_Store", "finder");
    CHECK(f.copy());
    CHECK(f.undo.copied.size() == 4);
    write_text(f.from + "skins/new/skin.json", "new");
    write_text(f.from + "default.json", "changed");
    write_text(f.from + "logs/problems.log", "late");
    const dm::Removed removed = dm::remove_data(f.from, &f.undo.copied);
    CHECK(removed.left == 2);
    CHECK(read_text(f.from + "skins/new/skin.json") == "new" && read_text(f.from + "default.json") == "changed");
    CHECK(!exists(f.from + "skins/blue") && !exists(f.from + "local") && !exists(f.from + "logs"));
    // Without the list (use_existing) everything goes.
    CHECK(dm::remove_data(f.from).left == 0 && !exists(f.from));
}

struct Test {
    const char* name;
    void (*run)();
};
const Test kTests[] = {
    {"pointer_per_channel_and_fallback", test_pointer_per_channel_and_fallback},
    {"query_and_not_movable", test_query_and_not_movable},
    {"every_refusal", test_every_refusal},
    {"move_copy_and_back", test_move_copy_and_back},
    {"move_use_existing", test_move_use_existing},
    {"move_replace", test_move_replace},
    {"failures_restore", test_failures_restore},
    {"leftovers_counted", test_leftovers_counted},
    {"stop_during_copy", test_stop_during_copy},
    {"stop_after_copy", test_stop_after_copy},
    {"answer_comes_before_the_stop", test_answer_comes_before_the_stop},
    {"stop_while_deleting", test_stop_while_deleting},
    {"stop_while_undoing", test_stop_while_undoing},
    {"partial_copy_is_not_data", test_partial_copy_is_not_data},
    {"new_user_files_are_data", test_new_user_files_are_data},
    {"data_file_names", test_data_file_names},
    {"users_files_stay", test_users_files_stay},
    {"model_and_notes_move", test_model_and_notes_move},
    {"remove_data", test_remove_data},
    {"links_are_not_followed", test_links_are_not_followed},
    {"undo_leaves_the_target_as_it_was", test_undo_leaves_the_target_as_it_was},
    {"a_users_file_in_the_way", test_a_users_file_in_the_way},
    {"a_link_local_and_a_folder_local", test_a_link_local_and_a_folder_local},
    {"some_data_is_existing_data", test_some_data_is_existing_data},
    {"a_folder_that_cannot_be_read", test_a_folder_that_cannot_be_read},
    {"a_link_between_the_two_folders", test_a_link_between_the_two_folders},
    {"links_lead_to_the_same_thing", test_links_lead_to_the_same_thing},
    {"a_file_written_during_the_copy_stays", test_a_file_written_during_the_copy_stays},
    {"experience_log_follows", test_experience_log_follows},
    {"engine_lost_after_failed_restart", test_engine_lost_after_failed_restart},
    {"stale_config_not_delivered", test_stale_config_not_delivered},
};

}  // namespace

int main(int argc, char** argv) {
    @autoreleasepool {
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
        std::thread([] {
            std::this_thread::sleep_for(std::chrono::seconds(600));
            std::printf("HANG: the whole test took more than 600 s\n");
            std::fflush(stdout);
            _exit(3);
        }).detach();

        // The folders this test chooses must be under /private/tmp: the product refuses
        // /private/var/..., where TMPDIR is by default, as a system folder. A TMPDIR that is
        // already under /private/tmp is kept.
        const char* parent = std::getenv("TMPDIR");
        char parent_real[PATH_MAX] = {};
        std::string base = "/private/tmp";
        if (parent && *parent && realpath(parent, parent_real) &&
            std::strncmp(parent_real, "/private/tmp/", 13) == 0) {
            base = parent_real;
        }
        std::string pattern = base + "/zhiyi-bridge-move-XXXXXX";
        std::vector<char> buffer(pattern.begin(), pattern.end());
        buffer.push_back('\0');
        if (!mkdtemp(buffer.data())) {
            std::perror("mkdtemp");
            return 1;
        }
        // realpath: the paths the service reports are resolved ones.
        char resolved[PATH_MAX] = {};
        g_root = [NSString stringWithUTF8String:realpath(buffer.data(), resolved) ? resolved : buffer.data()];
        setenv("ZHIYI_HOME", g_root.UTF8String, 1);
        setenv("HOME", g_root.UTF8String, 1);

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
        remove_all(str(g_root));
    }
    if (g_failures.load() != 0) {
        std::printf("%d check(s) failed\n", g_failures.load());
        return 1;
    }
    std::printf("zhiyi_bridge_data_move_test: ok\n");
    return 0;
}
