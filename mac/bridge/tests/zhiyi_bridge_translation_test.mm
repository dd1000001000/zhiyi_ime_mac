// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Offline translations through the service the input method uses (ZYBCore.mm), nothing injected:
// this program sits in a made-up application whose Contents/Helpers/llama-server is the fake of
// mac/core/tests/translation, and the model is in <user data folder>/translator/. Checked:
//   late      a translation that arrives after the page was turned and the highlight moved fills
//             that page and moves nothing (candidatesDidChange, then -refreshCandidates);
//   thread    the translator's thread never needs the main thread;
//   stop      -stop leaves no model server, also while the model loads or a page hangs;
//   move      a data folder move ends the server before the copy and the next one reads the model
//             in the new folder.
// A process that is killed is mac_core_translation_test's parent_ends. Needs the dictionary bundle
// of mac/core (ZHIYI_TEST_DATA_DIR; exit 77 without it). Everything is written under a new folder
// in /private/tmp (a data folder may not be moved to /private/var, where TMPDIR usually is), which
// HOME and ZHIYI_HOME point at; the program removes it at the end.
//
//   zhiyi_bridge_translation_test            every test
//   zhiyi_bridge_translation_test NAME...    only these: late thread stop move
#import <Foundation/Foundation.h>

#import "ZYBInternal.h"
#import "ZhiyiBridge.h"

#include <cstring>
#include <mutex>
#include <set>
#include <string>
#include <vector>

#include <cxxime/control_protocol.h>
#include <zhiyi/vk_codes.h>

#include "control_socket_posix.h"
#include "translation_test_support.h"
#include "watchdog.h"

namespace {

using namespace translation_test;
using cxxime::ControlMessageType;
namespace dm = zyb::datamove;

std::string g_root;  // ZHIYI_HOME; ends in '/'
std::string g_data;
int g_counter = 0;

std::string str(NSString* text) { return text ? std::string(text.UTF8String) : std::string(); }
NSString* ns(const std::string& text) { return [NSString stringWithUTF8String:text.c_str()]; }

bool pump_until(const std::function<bool()>& condition, double seconds) {
    const auto end = Clock::now() + std::chrono::duration<double>(seconds);
    while (!condition()) {
        if (Clock::now() > end) return false;
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, true);
    }
    return true;
}

constexpr ZYBClientCapabilities kCapabilities = ZYBClientCapabilitySegmentedSelection |
                                                ZYBClientCapabilitySegmentedPreeditPresentation |
                                                ZYBClientCapabilityCandidateRefresh;

// One user: a data folder of its own with the learning mode and the translator on, the model
// installed in it, no language pack (every candidate goes to the model), and a service.
struct User {
    std::string name;  // the channel whose default folder it is
    std::string dir;
    std::string socket_dir;
    std::string socket;
    Installation installation;
    ZYBService* service = nil;
    ZYBSession* session = nil;
    ZYBKeyResult* last = nil;
    NSMutableString* committed = [NSMutableString string];
    int told = 0;
    bool told_off_main = false;

    User()
        : name("ZhiyiTranslation" + std::to_string(++g_counter)),
          dir(dm::default_dir(name)),
          installation(make_folder(dir)) {
        write(dir + "default.json",
              "{\"laya\":{\"rank\":false,\"compose\":false,\"next_words\":false},\"style\":{\"layout\":\"vertical\"},"
              "\"learning\":{\"chinese_target\":\"en\",\"english_target\":\"\","
              "\"translator\":true,\"translator_device\":\"metal\"}}");
        socket_dir = test_support::make_temp_dir("zbt");
        socket = cxxime::control_socket_path("dev", socket_dir);
    }
    ~User() {
        stop();
        test_support::remove_tree(socket_dir);
    }
    static std::string make_folder(const std::string& folder) {
        fs::create_directories(folder);
        return folder;
    }
    void start() {
        ZYBServiceConfiguration* config = [[ZYBServiceConfiguration alloc] init];
        config.dataDirectory = ns(g_data);
        config.userDataDirectory = [ZYBService defaultUserDataDirectoryNamed:ns(name)];
        config.queryDeadlineMilliseconds = 0;
        config.backgroundRefresh = YES;
        config.controlChannel = @"dev";
        config.controlSocketDirectoryForTesting = ns(socket_dir);
        service = [[ZYBService alloc] init];
        NSError* error = nil;
        const bool started = [service startWithConfiguration:config error:&error];
        if (!started) std::printf("start failed: %s\n", error.localizedDescription.UTF8String);
        CHECK(started);
        open();
    }
    void open() {
        session = [service createSessionWithCapabilities:kCapabilities];
        CHECK(session != nil);
        User* user = this;
        session.candidatesDidChange = ^{
          if (![NSThread isMainThread]) user->told_off_main = true;
          ++user->told;
        };
        last = [session focusIn];
    }
    void stop() {
        session = nil;
        if (service) [service stop];
        service = nil;
    }
    ZYBKeyResult* key(uint32_t vk) {
        const BOOL visible = last.composing && last.page.items.count > 0;
        ZYBKeyResult* down = nil;
        for (const BOOL up : {NO, YES}) {
            ZYBKeyResult* result = [session processKeyCode:vk
                                                 modifiers:static_cast<ZYBKeyModifiers>(0)
                                                   isKeyUp:up
                                    candidateWindowVisible:visible
                                     visibleCandidateCount:static_cast<uint32_t>(last.page.items.count)
                                              wasComposing:last.composing];
            [committed appendString:result.commitText];
            if (!up) down = result;
        }
        last = down;
        return down;
    }
    void type(const char* letters) {
        for (const char* p = letters; *p; ++p) key(static_cast<uint32_t>(toupper(*p)));
    }
};

std::vector<std::string> texts(ZYBKeyResult* result) {
    std::vector<std::string> out;
    for (ZYBCandidate* item in result.page.items) out.push_back(str(item.text));
    return out;
}

int glossed(ZYBKeyResult* result, const std::string& tag = "tr") {
    int count = 0;
    for (ZYBCandidate* item in result.page.items) {
        if (str(item.gloss) == "n.\x1F" + tag + ":" + str(item.text)) ++count;
    }
    return count;
}

// Every candidate but the letters as typed, which are one too since 1.9.6 (issue #145) and are not translated.
bool page_filled(ZYBKeyResult* result) {
    int words = 0;
    for (ZYBCandidate* item in result.page.items) words += str(item.text) != "shi";
    return words > 0 && glossed(result) == words;
}

bool asked_for(const Installation& installation, const std::string& word) {
    for (const json& request : installation.requests()) {
        if (request.dump().find(word) != std::string::npos) return true;
    }
    return false;
}

void test_late() {
    User user;
    user.installation.behave("slow_on=*\nslow_ms=300\n");  // late: after the keys below
    user.start();
    user.type("shi");
    CHECK(user.last.composing);
    user.key(VK_NEXT);
    user.key(VK_DOWN);
    user.key(VK_DOWN);
    ZYBKeyResult* before = user.last;
    CHECK(before.composing);
    CHECK(before.page.pageCurrent == 2);
    CHECK(before.page.highlighted == 2);
    CHECK(glossed(before) == 0);  // nothing has arrived yet
    CHECK(user.told == 0);

    // The shell's part: told, it fetches the page. Several pages may arrive first.
    ZYBKeyResult* after = nil;
    int seen = 0;
    CHECK(pump_until(
        [&] {
            if (user.told == seen) return false;
            seen = user.told;
            after = [user.session refreshCandidates];
            return page_filled(after);
        },
        20));
    CHECK(!user.told_off_main);
    CHECK(after.status == ZYBStatusOK);
    CHECK(after.composing);
    CHECK(texts(after) == texts(before));
    CHECK(after.page.highlighted == before.page.highlighted);
    CHECK(after.page.pageOffset == before.page.pageOffset);
    CHECK(after.page.pageCurrent == before.page.pageCurrent);
    CHECK(after.page.pageTotal == before.page.pageTotal);
    CHECK([after.displayPreedit.text isEqualToString:before.displayPreedit.text]);
    CHECK(after.candidateRevision == before.candidateRevision);
    CHECK(after.commitText.length == 0);
    // Fetching the filled page asks nothing more of the model and brings no further notice (no
    // loop of page, request, notice, page).
    pump_until([] { return false; }, 1.0);  // anything still on the way arrives
    const std::size_t requests = user.installation.requests().size();
    const int told = user.told;
    for (int i = 0; i < 3; ++i) CHECK(page_filled([user.session refreshCandidates]));
    pump_until([] { return false; }, 1.0);
    CHECK(user.installation.requests().size() == requests);
    CHECK(user.told == told);
    // A click on the page shown before the translations arrived is not stale.
    ZYBKeyResult* click = [user.session selectCandidateAtIndex:2 revision:before.candidateRevision];
    CHECK(click.status == ZYBStatusOK);
    CHECK(click.commitText.length > 0 || click.composing);
    user.stop();
    CHECK(no_children());
}

// The callback only queues: with the main thread busy (here: not running its queue, then inside
// -stop, which joins the translator's thread) nothing waits for it.
void test_thread() {
    User user;
    user.start();
    user.type("pingguo");
    const std::string first = texts(user.last).empty() ? std::string() : texts(user.last)[0];
    CHECK(!first.empty());
    CHECK(wait_until([&] { return asked_for(user.installation, first); }, 20000));
    std::this_thread::sleep_for(std::chrono::milliseconds(500));  // answered, the callback ran
    CHECK(user.told == 0);  // queued for the main thread, not run
    const int pid = user.installation.last_pid();
    const auto since = Clock::now();
    user.stop();
    CHECK(elapsed_ms(since) < 5000);
    CHECK(process_gone(pid));
    pump_until([] { return false; }, 0.2);
    CHECK(user.told == 0);  // the session ended with the service
    CHECK(no_children());
}

void test_stop() {
    for (const char* how : {"", "never_ready=1\n", "hang_on=苹果\n", "hang=all\n"}) {
        User user;
        user.installation.behave(how);
        user.start();
        user.type("pingguo");
        CHECK(wait_until([&] { return user.installation.starts() == 1; }, 5000));
        if (!*how) {
            CHECK(pump_until([&] { return user.told > 0; }, 20));
        } else {
            std::this_thread::sleep_for(std::chrono::milliseconds(200));
        }
        const int pid = user.installation.last_pid();
        CHECK(!process_gone(pid));
        const auto since = Clock::now();
        user.stop();
        const long long took = elapsed_ms(since);
        if (took >= 3000) std::printf("  stop took %lld ms (%s)\n", took, how);
        CHECK(took < 3000);
        CHECK(process_gone(pid));
        CHECK(no_children());
        // A service started again in the same process translates again.
        user.installation.behave("tag=again\n");
        user.start();
        user.type("xiangjiao");
        CHECK(pump_until([&] { return user.told > 0 && glossed([user.session refreshCandidates], "again") > 0; }, 20));
        const int second = user.installation.last_pid();
        CHECK(second != pid);
        user.stop();
        CHECK(process_gone(second));
        CHECK(no_children());
    }
}

// One kDataFolderRequest; nil when there is no answer.
NSDictionary* data_folder(const std::string& path, NSDictionary* request) {
    using namespace cxxime::control_socket;
    NSData* body = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
    const std::string payload(static_cast<const char*>(body.bytes), body.length);
    cxxime::ControlSocketOptions options;
    Fd fd;
    if (connect_socket(path, options, Deadline::after_ms(1000), -1, &fd) != 0) return nil;
    std::vector<std::uint8_t> packet;
    cxxime::build_control_packet(ControlMessageType::kDataFolderRequest, {}, payload.data(), payload.size(),
                                 &packet);
    const Deadline deadline = Deadline::after_ms(10000);
    if (write_frame(fd.get(), -1, deadline, packet) != 0) return nil;
    std::vector<std::uint8_t> in;
    if (read_frame(fd.get(), -1, deadline, &in) != 0) return nil;
    cxxime::ControlMessage message;
    if (!cxxime::parse_control_packet(in.data(), in.size(), &message) ||
        message.type != ControlMessageType::kDataFolderResult) {
        return nil;
    }
    id parsed = [NSJSONSerialization
        JSONObjectWithData:[NSData dataWithBytes:message.payload.data() length:message.payload.size()]
                   options:0
                     error:nil];
    return [parsed isKindOfClass:[NSDictionary class]] ? parsed : nil;
}

void test_move() {
    // "": the move while the server is idle; "hang_on=苹果": while it works on a page.
    for (const char* how : {"", "hang_on=苹果\n"}) {
        User user;
        user.installation.behave(how);
        user.start();
        if (!*how) {
            // Both pages of "ni" translated, so that typing it again would need nothing new.
            for (const uint32_t letter : {'N', 'I'}) {
                user.key(letter);
                CHECK(pump_until([&] { return glossed([user.session refreshCandidates]) > 0; }, 20));
            }
        } else {
            user.type("pingguo");
            CHECK(wait_until([&] { return asked_for(user.installation, "苹果"); }, 20000));
        }
        const int pid = user.installation.last_pid();
        CHECK(!process_gone(pid));

        struct Steps {
            std::mutex mutex;
            std::set<std::string> seen;
            bool gone_when_stopped = false;
        } steps;
        dm::TestHooks hooks;
        hooks.allow_private_tmp = true;
        hooks.step = [&steps, pid](const char* step) {
            std::lock_guard<std::mutex> lock(steps.mutex);
            steps.seen.insert(step);
            // The main thread, the old core just stopped, nothing copied yet.
            if (std::strcmp(step, "stopped") == 0) steps.gone_when_stopped = process_gone(pid);
        };
        dm::set_test_hooks(hooks);

        const std::string chosen = g_root + "moved " + std::to_string(++g_counter) + "/";
        fs::create_directories(chosen);
        NSDictionary* answer = data_folder(user.socket, @{
            @"operation" : @"move",
            @"target" : ns(chosen),
            @"mode" : @"copy"
        });
        CHECK([answer[@"accepted"] boolValue]);
        CHECK(pump_until(
            [&] {
                std::lock_guard<std::mutex> lock(steps.mutex);
                return steps.seen.count("deleted") != 0 && !dm::move_active();
            },
            60));
        CHECK(steps.gone_when_stopped);
        const std::string moved = [user.service coreForTesting]->user_dir();
        CHECK(moved.rfind(chosen, 0) == 0);
        CHECK(!fs::exists(user.dir + "translator"));
        CHECK(process_gone(pid));
        CHECK(no_children());

        // The next page starts a server on the model that was moved.
        Installation there = user.installation;
        there.dir = moved + "translator/";
        there.version_dir = there.dir + "v8/";
        there.model = there.version_dir + fs::path(user.installation.model).filename().string();
        CHECK(fs::exists(there.model));
        there.behave("tag=moved\n");
        there.forget_log();
        user.told = 0;
        user.open();
        if (!*how) {
            // The letters typed before the move: nothing translated then is remembered.
            user.type("ni");
            CHECK(user.last.composing);
            CHECK(glossed(user.last) == 0);
        } else {
            user.type("xiangjiao");
        }
        CHECK(pump_until([&] { return user.told > 0 && glossed([user.session refreshCandidates], "moved") > 0; }, 20));
        CHECK(there.starts() == 1);
        const int second = there.last_pid();
        CHECK(second != pid);
        user.stop();
        CHECK(process_gone(second));
        CHECK(no_children());
        dm::set_test_hooks(dm::TestHooks());
        dm::write_pointer(user.name, "");
    }
}

}  // namespace

int main(int argc, char** argv) {
    @autoreleasepool {
        const char* data = std::getenv("ZHIYI_TEST_DATA_DIR");
        if (!data || !*data) {
            std::printf("ZHIYI_TEST_DATA_DIR is not set (see platform/README.md); skipped\n");
            return 77;
        }
        g_data = data;
        test_support::start_watchdog(240, "zhiyi_bridge_translation_test");
        char root[] = "/private/tmp/zhiyi-bridge-mt-XXXXXX";
        if (!mkdtemp(root)) {
            std::perror("mkdtemp");
            return 1;
        }
        g_root = std::string(root) + "/";
        setenv("HOME", root, 1);
        setenv("ZHIYI_HOME", root, 1);
        setenv("TMPDIR", g_root.c_str(), 1);  // the control sockets: short paths
        for (const char* name : {"ZHIYI_USER_DATA_DIR", "ZHIYI_LOCAL_DATA_DIR", "ZHIYI_LOG_DIR",
                                 "ZHIYI_RESOURCE_DIR", "ZHIYI_TEMP_DIR"}) {
            unsetenv(name);
        }

        const struct {
            const char* name;
            void (*run)();
        } cases[] = {{"late", test_late}, {"thread", test_thread}, {"stop", test_stop}, {"move", test_move}};
        for (const auto& c : cases) {
            bool wanted = argc == 1;
            for (int i = 1; i < argc; ++i) wanted = wanted || std::strcmp(argv[i], c.name) == 0;
            if (!wanted) continue;
            const int failed = test_support::failures();
            const auto since = Clock::now();
            @autoreleasepool {
                c.run();
            }
            std::printf("%s %s (%lld ms)\n", test_support::failures() == failed ? "ok    " : "FAILED", c.name,
                        elapsed_ms(since));
            std::fflush(stdout);
        }
        test_support::remove_tree(root);
        if (test_support::failures() > 0) {
            std::printf("%d checks failed\n", test_support::failures().load());
            return 1;
        }
    }
    return 0;
}
