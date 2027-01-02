// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Voice input through ZhiyiBridge.h (ZHIYI_VOICE): the service and sessions over the real engine,
// with zyb::make_voice_factory given a made-up system (permission, secure input, microphone) and
// linked with the made-up speech detector, recognizers and voice bar of mac/voice/tests. Nothing
// here can open a microphone or a window: neither zhiyi-voice-system nor the Swift overlay is
// linked. Needs the dictionary bundle of mac/core; works in a folder of its own under TMPDIR.
//
// Not covered: the real devices, the real recognizers (mac/voice/tests), the Swift side.
#import "ZYBInternal.h"

#import <CoreFoundation/CoreFoundation.h>

#include <zhiyi/vk_codes.h>

#include <future>

#include <cxxime/data_path.h>
#include <cxxime/own_voice.h>
#include <cxxime/profile_stats.h>

#include "ZYBDataMove.h"
#include "fake_recognizers.h"
#include "service_world.h"
#include "voice_feature.h"
#include "watchdog.h"

namespace {

using voice_test::Environment;

NSString* ns(const std::string& text) { return [NSString stringWithUTF8String:text.c_str()]; }

std::string g_root;     // ZHIYI_HOME and the folders of the run
std::string g_data;     // the dictionary bundle
fake::Microphone g_mic;
std::shared_ptr<Environment> g_environment;  // of the newest run of the engine
int g_runs_made = 0;
std::vector<std::string> g_exit_steps;

constexpr ZYBClientCapabilities kMacCapabilities =
    ZYBClientCapabilitySegmentedSelection | ZYBClientCapabilitySegmentedPreeditPresentation;
constexpr ZYBClientCapabilities kVoiceCapabilities =
    ZYBClientCapabilityVoiceInput | ZYBClientCapabilityVoiceKey;

ZYBVoiceDevices* fake_devices() {
    return [[ZYBVoiceDevices alloc] initWithFactory:zyb::make_voice_factory(
                                                        [] {
                                                            ++g_runs_made;
                                                            g_environment = std::make_shared<Environment>();
                                                            return g_environment;
                                                        },
                                                        g_mic.factory())];
}

// One turn of the main thread: the run loop and the made-up main queue of the hooks.
void pump() {
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.002, true);
    if (g_environment) g_environment->pump();
}

bool wait_for(const std::function<bool()>& condition, double seconds = 20) {
    const auto end = std::chrono::steady_clock::now() + std::chrono::duration<double>(seconds);
    while (!condition()) {
        if (std::chrono::steady_clock::now() > end) return false;
        pump();
    }
    return true;
}

// Silence as a microphone gives it, in real time, for up to `seconds`: a pause is measured by the
// clock. False when the recording closed the "microphone" meanwhile.
bool keep_quiet(double seconds) {
    for (double at = 0; at < seconds; at += 0.05) {
        if (!g_mic.push(fake::sound(0.05, 0.0f))) return false;
        const auto next = std::chrono::steady_clock::now() + std::chrono::milliseconds(50);
        while (std::chrono::steady_clock::now() < next) pump();
    }
    return true;
}

std::string write_user_settings(const std::string& user_dir) {
    [[NSFileManager defaultManager] createDirectoryAtPath:ns(user_dir)
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    voice_test::write_file(user_dir + "default.json", "{\"laya\":{\"rank\":false,\"compose\":false,\"next_words\":false}}");
    return user_dir;
}

ZYBServiceConfiguration* configuration(const std::string& user_dir, ZYBVoiceDevices* devices) {
    ZYBServiceConfiguration* config = [[ZYBServiceConfiguration alloc] init];
    config.dataDirectory = ns(g_data);
    config.userDataDirectory = ns(user_dir);
    config.queryDeadlineMilliseconds = 0;
    config.voiceDevices = devices;
    config.exitStepHookForTesting = ^(const char* step) { g_exit_steps.push_back(step); };
    return config;
}

ZYBService* started(ZYBServiceConfiguration* config) {
    ZYBService* service = [[ZYBService alloc] init];
    NSError* error = nil;
    const BOOL ok = [service startWithConfiguration:config error:&error];
    if (!ok) std::printf("start failed: %s\n", error.localizedDescription.UTF8String);
    CHECK(ok);
    return service;
}

// A patch of the settings, applied.
void patch(ZYBService* service, NSString* json, const std::function<bool(const cxxime::Config&)>& applied) {
    CHECK([service enqueueConfigPatch:json]);
    CHECK(wait_for([&] {
        std::shared_ptr<const cxxime::Config> config = [service currentCore]->config();
        return config && applied(*config);
    }));
}

void turn_voice_on(ZYBService* service) {
    patch(service, @"{\"voice\":{\"enable\":true,\"auto_stop_ms\":0},\"shortcuts\":{\"voice_input\":\"F8\"}}",
          [](const cxxime::Config& config) {
              return config.voice_enable && config.voice_input_shortcut.virtual_key == VK_F8;
          });
}

// One input controller: its session and its voice key.
struct Box {
    ZYBSession* session;
    ZYBVoiceKeys* keys;
    double time = 100;
    std::vector<uint32_t> sent;

    Box(ZYBService* service, ZYBClientCapabilities capabilities = kMacCapabilities | kVoiceCapabilities)
        : session([service createSessionWithCapabilities:capabilities]),
          keys([[ZYBVoiceKeys alloc] initWithService:service]) {
        CHECK(session != nil);
        [session focusIn];
    }
    ZYBKeyResult* process(uint32_t vk) {
        return [session processKeyCode:vk
                             modifiers:static_cast<ZYBKeyModifiers>(0)
                               isKeyUp:NO
                candidateWindowVisible:NO
                 visibleCandidateCount:0
                          wasComposing:NO];
    }
    ZYBVoiceKeySender sender() {
        Box* box = this;
        return ^ZYBVoiceState(uint32_t code) {
          box->sent.push_back(code);
          return box->process(code).voiceState;
        };
    }
    // The combination, as the shell gives it to the reader.
    BOOL press_voice_key() {
        time += 1;
        return [keys keyDown:VK_F8
                   modifiers:static_cast<ZYBKeyModifiers>(0)
                    isRepeat:NO
                        time:time
                        send:sender()];
    }
    void control(bool down) {
        time += down ? 1 : 0.5;
        [keys modifierKey:VK_RCONTROL
                   isDown:down
                modifiers:down ? ZYBKeyModifierControl : static_cast<ZYBKeyModifiers>(0)
                  spoiled:NO
                     time:time
                     send:sender()];
    }
    void tick(double after, bool held) {
        time += after;
        [keys tickAtTime:time held:^BOOL(uint32_t) { return held; } send:sender()];
    }
    ZYBVoiceState state() {
        // Through the engine, without taking the text: a key up of no key.
        return [session processKeyCode:VK_LSHIFT
                             modifiers:static_cast<ZYBKeyModifiers>(0)
                               isKeyUp:YES
                candidateWindowVisible:NO
                 visibleCandidateCount:0
                          wasComposing:NO]
            .voiceState;
    }
    // Starts recording with the combination and waits for the "microphone".
    bool listen() {
        const int opened = g_mic.opened;
        if (!press_voice_key()) return false;
        return wait_for([&] { return g_mic.opened == opened + 1; });
    }
    // Takes the status until it is no longer listening or recognizing.
    ZYBVoiceStatus* finished() {
        ZYBVoiceStatus* status = nil;
        wait_for([&] {
            status = [session takeVoiceStatusWithTextInBox:NO];
            return status.state != ZYBVoiceStateListening && status.state != ZYBVoiceStateRecognizing;
        });
        return status;
    }
};

std::uint64_t capabilities_of(const Box& box) {
    return [box.session coreForTesting]->sessions().client_capabilities(box.session.sessionID);
}

std::string joined_exit_steps() {
    std::string text;
    for (const std::string& step : g_exit_steps) text += (text.empty() ? "" : " ") + step;
    return text;
}

// A service that was given no devices has no voice input, whatever the settings say.
void test_without_devices() {
    const std::string user = write_user_settings(g_root + "/without/");
    ZYBService* service = started(configuration(user, nil));
    voice_test::install_models(cxxime::local_data_dir());
    turn_voice_on(service);
    Box box(service);
    CHECK((capabilities_of(box) & (cxxime::kClientCapabilityVoiceInput | cxxime::kClientCapabilityVoiceKey |
                                   cxxime::kClientCapabilityLongVoiceText)) == 0);
    CHECK(!box.press_voice_key());
    CHECK(box.sent.empty());
    CHECK(box.process(cxxime::kVoiceKeyPress).voiceState == ZYBVoiceStateIdle);
    CHECK(!box.keys.needsTicks);
    CHECK([box.session takeVoiceStatusWithTextInBox:NO].state == ZYBVoiceStateIdle);
    [box.session cancelVoice];
    [box.session setVoiceAnchor:NSMakeRect(1, 2, 3, 4) clientWindowLevel:5];
    CHECK(g_mic.made == 0 && fake::overlay().started == 0 && g_runs_made == 0);
    g_exit_steps.clear();
    [service stop];
    CHECK(joined_exit_steps().find("voice") == std::string::npos);
    CHECK(joined_exit_steps().rfind("control plugins correction memory translator uni ", 0) == 0);
}

void test_voice() {
    fake::reset_overlay();
    fake::reset_recognizers();
    const std::string user = write_user_settings(g_root + "/voice/");
    ZYBService* service = started(configuration(user, fake_devices()));
    voice_test::install_models(cxxime::local_data_dir());
    CHECK(g_runs_made == 1 && fake::overlay().started == 1);
    const int made_before = g_mic.made;
    {
        Box box(service);
        CHECK((capabilities_of(box) & cxxime::kClientCapabilityVoiceInput) != 0);
        CHECK((capabilities_of(box) & cxxime::kClientCapabilityVoiceKey) != 0);
        // Off by default, as on Windows: the shortcut and the modifier mean nothing.
        CHECK(![service currentCore]->config()->voice_enable);
        CHECK(!box.press_voice_key());
        box.control(true);
        box.control(false);
        CHECK(box.sent.empty() && g_mic.made == made_before);

        // New settings reach the voice key and the service.
        turn_voice_on(service);
        [box.session setVoiceAnchor:NSMakeRect(321, 40, 2, 18) clientWindowLevel:7];
        CHECK(box.listen());
        CHECK(box.sent == std::vector<uint32_t>{cxxime::kVoiceKeyPress});
        CHECK(box.state() == ZYBVoiceStateListening);
        CHECK(fake::overlay().anchor_x == 321 && fake::overlay().anchor_level == 7);
        const ZYBKeyResult* letter = box.process('A');
        CHECK(letter.eaten && !letter.composing && letter.voiceState == ZYBVoiceStateListening);
        CHECK(g_mic.push(fake::sound(1.0)));
        CHECK(box.press_voice_key());
        CHECK(!g_mic.is_open());
        const std::string stats_before = cxxime::ProfileStats::instance().to_json().dump();
        ZYBVoiceStatus* done = box.finished();
        CHECK(done.state == ZYBVoiceStateDone && done.text.length > 0);
        // Issue #78 (server_app.cc VOICE_STATUS): the text handed over is counted for the Profile
        // page, as typed by voice.
        const std::string stats_after = cxxime::ProfileStats::instance().to_json().dump();
        CHECK(stats_after != stats_before && stats_after.find("\"voice\"") != std::string::npos);
        ZYBVoiceStatus* again = [box.session takeVoiceStatusWithTextInBox:NO];
        CHECK(again.state == ZYBVoiceStateIdle && again.text.length == 0);

        // Issue #124: more than one answer of the Windows pipe holds, whole and in one piece; the shell asked for
        // nothing. At most kMaxVoiceTextBytes, never half a character.
        CHECK((capabilities_of(box) & cxxime::kClientCapabilityLongVoiceText) != 0);
        const std::string usual = fake::recognizers().text;
        const auto dictate = [&](int characters) {
            std::string text;
            for (int i = 0; i < characters; ++i) text += "\xE4\xBD\xA0";  // \u4F60
            fake::set_recognizers([&](fake::Recognizers& state) { state.text = text; });
            CHECK(box.listen());
            CHECK(g_mic.push(fake::sound(1.0)));
            CHECK(box.press_voice_key());
            return box.finished();
        };
        ZYBVoiceStatus* whole = dictate(2000);
        CHECK(whole.state == ZYBVoiceStateDone && whole.text.length == 2000);
        ZYBVoiceStatus* cut = dictate(3000);
        CHECK(cut.state == ZYBVoiceStateDone && cut.text.length == cxxime::kMaxVoiceTextBytes / 3);
        CHECK([cut.text rangeOfString:@"\uFFFD"].location == NSNotFound);
        fake::set_recognizers([&](fake::Recognizers& state) { state.text = usual; });

        // Issue #98: a Shift or Control that picks a candidate is no voice key while there are some.
        patch(service, @"{\"shortcuts\":{\"select_second_third\":\"ctrl\"},"
                        "\"ascii_composer\":{\"switch_key\":{\"Control_R\":\"toggle_voice\"}}}",
              [](const cxxime::Config& config) { return config.select_second_third == "ctrl"; });
        CHECK(!box.keys.candidatesToPick);
        box.sent.clear();
        box.keys.candidatesToPick = YES;
        box.control(true);
        box.control(false);
        CHECK(box.sent.empty() && box.state() == ZYBVoiceStateIdle);
        box.keys.candidatesToPick = NO;
        box.control(true);
        box.control(false);
        CHECK(box.sent == std::vector<uint32_t>{cxxime::kVoiceKeyPress});
        CHECK(box.state() == ZYBVoiceStateListening);
        // Issue #117: nothing was heard yet, in the input box or out of it.
        for (const BOOL in_box : {YES, NO}) {
            ZYBVoiceStatus* so_far = [box.session takeVoiceStatusWithTextInBox:in_box];
            CHECK(so_far.state == ZYBVoiceStateListening && so_far.text.length == 0);
        }
        [box.session cancelVoice];
        patch(service, @"{\"shortcuts\":{\"select_second_third\":\"\"},"
                        "\"ascii_composer\":{\"switch_key\":{\"Control_R\":\"noop\"}}}",
              [](const cxxime::Config& config) { return config.select_second_third.empty(); });

        // Given up by the shell, by the focus, by the end of the session.
        CHECK(box.listen());
        [box.session cancelVoice];
        CHECK(!g_mic.is_open() && box.state() == ZYBVoiceStateIdle);
        CHECK(box.listen());
        [box.session focusOut];
        CHECK(!g_mic.is_open() && box.state() == ZYBVoiceStateIdle);
        [box.session focusIn];
        CHECK(box.listen());
        {
            Box other(service);  // focus in elsewhere
            CHECK(!g_mic.is_open() && box.state() == ZYBVoiceStateIdle);
            [box.session focusIn];
            CHECK(box.listen());
            [other.session focusIn];
        }
        CHECK(!g_mic.is_open());
        [box.session focusIn];
        CHECK(box.listen());
        [box.session end];
        CHECK(!g_mic.is_open());
        CHECK([box.session takeVoiceStatusWithTextInBox:NO].state == ZYBVoiceStateIdle);
    }
    {
        Box box(service);
        // Secure input and the permission: nothing is recorded.
        const int opened = g_mic.opened;
        g_environment->secure = true;
        CHECK(box.press_voice_key());
        CHECK(box.state() == ZYBVoiceStateIdle);
        g_environment->secure = false;
        g_environment->permission = Environment::Microphone::kNotDetermined;
        CHECK(box.press_voice_key());
        CHECK(box.state() == ZYBVoiceStateIdle && g_environment->requests == 1);
        g_environment->permission = Environment::Microphone::kDenied;
        CHECK(box.press_voice_key());
        CHECK(box.state() == ZYBVoiceStateIdle && g_environment->requests == 1);
        CHECK(g_mic.opened == opened);
        g_environment->permission = Environment::Microphone::kGranted;
        // Secure input turned on while recording: dropped by the next status.
        CHECK(box.listen());
        g_environment->secure = true;
        CHECK([box.session takeVoiceStatusWithTextInBox:NO].state == ZYBVoiceStateIdle);
        CHECK(!g_mic.is_open());
        g_environment->secure = false;

        // Hold to speak with a modifier.
        patch(service, @"{\"voice\":{\"key_mode\":\"hold\",\"auto_stop_ms\":500},"
                        "\"ascii_composer\":{\"switch_key\":{\"Control_R\":\"toggle_voice\"}}}",
              [](const cxxime::Config& config) { return config.voice_key_mode == "hold"; });
        box.sent.clear();
        box.control(true);
        CHECK(box.keys.needsTicks);
        box.tick(0.1, true);
        CHECK(box.sent.empty());
        int before = g_mic.opened;
        box.tick(0.5, true);
        CHECK(box.sent == std::vector<uint32_t>{cxxime::kVoiceKeyPress});
        CHECK(wait_for([&] { return g_mic.opened == before + 1; }));
        // Held: no pause ends it.
        CHECK(g_mic.push(fake::sound(1.0)));
        CHECK(keep_quiet(1.2));
        CHECK(box.state() == ZYBVoiceStateListening);
        box.control(false);
        CHECK(box.sent.size() == 2 && box.sent.back() == cxxime::kVoiceKeyRelease);
        CHECK(box.finished().state == ZYBVoiceStateDone);
        // A lost release: the tick finds the key up.
        box.sent.clear();
        box.control(true);
        before = g_mic.opened;
        box.tick(0.5, true);
        CHECK(wait_for([&] { return g_mic.opened == before + 1; }));
        box.tick(0.03, false);
        CHECK(box.sent.size() == 2 && box.sent.back() == cxxime::kVoiceKeyRelease);
        CHECK(!box.keys.needsTicks);
        [box.session cancelVoice];

        // "Hold" with no modifier bound: the combination works by presses, and a pause ends the
        // recording and commits (the service is told "tap").
        patch(service, @"{\"ascii_composer\":{\"switch_key\":{\"Control_R\":\"noop\"}}}",
              [](const cxxime::Config& config) {
                  auto found = config.ascii_switch_key.find("Control_R");
                  return found != config.ascii_switch_key.end() && found->second == "noop";
              });
        CHECK(box.listen());
        CHECK(g_mic.push(fake::sound(1.0)));
        CHECK(!keep_quiet(3));
        ZYBVoiceStatus* paused = box.finished();
        CHECK(paused.state == ZYBVoiceStateDoneCommit && paused.text.length > 0);

        // Stop while recording: "voice" comes after the control server and the plugins.
        CHECK(box.listen());
        g_exit_steps.clear();
        [service stop];
        CHECK(joined_exit_steps().rfind("control plugins voice correction memory translator uni ", 0) == 0);
        CHECK(!g_mic.is_open());
        CHECK(fake::overlay().stopped == 1 && fake::overlay().dead_calls == 0);
        CHECK([box.session takeVoiceStatusWithTextInBox:NO].state == ZYBVoiceStateIdle);
        CHECK(!box.press_voice_key());
        [box.session cancelVoice];
    }

    // Another engine of this process: voice input again.
    ZYBService* second = started(configuration(user, fake_devices()));
    CHECK(g_runs_made == 2 && fake::overlay().started == 2);
    {
        Box box(second);
        CHECK(box.listen());  // the settings were saved
        CHECK(g_mic.push(fake::sound(1.0)));
        CHECK(box.press_voice_key());
        CHECK(box.finished().text.length > 0);
        // Voice off again: the key is nobody's.
        patch(second, @"{\"voice\":{\"enable\":false}}",
              [](const cxxime::Config& config) { return !config.voice_enable; });
        CHECK(!box.press_voice_key());
    }
    [second stop];
    CHECK(fake::overlay().stopped == 2 && fake::overlay().dead_calls == 0);
}

// A data folder move stops voice input before the copy and starts it again on the new folder.
void test_data_move() {
    namespace dm = zyb::datamove;
    fake::reset_overlay();
    fake::reset_recognizers();
    dm::TestHooks hooks;
    hooks.allow_private_tmp = true;
    std::vector<std::string> steps;
    hooks.step = [&](const char* step) {
        if (std::strcmp(step, "stopped") == 0) {
            CHECK(!g_mic.is_open());
            CHECK(joined_exit_steps().find("voice") != std::string::npos);
            CHECK(fake::overlay().stopped == 1);
        }
        steps.push_back(step);
    };
    dm::set_test_hooks(hooks);
    const std::string name = "ZhiyiVoiceMove";
    dm::write_pointer(name, "");
    const std::string user = write_user_settings(dm::default_dir(name));
    const int runs = g_runs_made;
    ZYBService* service = started(
        configuration(zyb::utf8_from_ns([ZYBService defaultUserDataDirectoryNamed:ns(name)]), fake_devices()));
    voice_test::install_models(cxxime::local_data_dir());
    turn_voice_on(service);
    ZYBVoiceKeys* keys = nil;
    {
        Box box(service);
        keys = box.keys;
        CHECK(box.listen());
        g_exit_steps.clear();
        const std::string chosen = g_root + "/elsewhere";
        [[NSFileManager defaultManager] createDirectoryAtPath:ns(chosen)
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
        const std::string request =
            "{\"operation\":\"move\",\"mode\":\"copy\",\"target\":\"" + chosen + "\"}";
        std::shared_ptr<zyb::Core> old = [service currentCore];
        cxxime::ControlMessageType type{};
        std::string response;
        CHECK(old->handle_control_request_for_testing(cxxime::ControlMessageType::kDataFolderRequest,
                                                      request, &type, &response));
        if (response.find("\"accepted\":true") == std::string::npos) {
            std::printf("move answer: %s\n", response.c_str());
        }
        CHECK(wait_for([&] {
            std::shared_ptr<zyb::Core> now = [service currentCore];
            return now != old && now && now->running();
        }, 60));
        CHECK([box.session takeVoiceStatusWithTextInBox:NO].state == ZYBVoiceStateIdle);
    }
    CHECK(g_runs_made == runs + 2 && fake::overlay().started == 2);
    CHECK([service currentCore]->user_dir() != user);
    {
        // The controller's reader (made before the move) serves the new engine.
        Box box(service);
        box.keys = keys;
        CHECK((capabilities_of(box) & cxxime::kClientCapabilityVoiceInput) != 0);
        CHECK(box.listen());
        CHECK(g_mic.push(fake::sound(1.0)));
        CHECK(box.press_voice_key());
        CHECK(box.finished().text.length > 0);
    }
    CHECK(wait_for([&] {
        return std::find(steps.begin(), steps.end(), "deleted") != steps.end();
    }, 60));
    [service stop];
    dm::write_pointer(name, "");
    dm::set_test_hooks(dm::TestHooks{});
}

}  // namespace

// kOwnVoiceRequest as the control server's thread hands it on; mac/voice/tests/voice_sample_test.cc has the rest.
void test_the_voice_sample() {
    const auto request = [](ZYBService* service, std::string payload) {
        const std::shared_ptr<zyb::Core> core = [service currentCore];
        return std::async(std::launch::async, [core, payload] {
            cxxime::ControlMessageType type{};
            std::string answer;
            CHECK(core->handle_control_request_for_testing(cxxime::ControlMessageType::kOwnVoiceRequest, payload, &type, &answer));
            CHECK(type == cxxime::ControlMessageType::kOwnVoiceResult);
            return answer;
        });
    };
    const auto ask = [&](ZYBService* service, const char* op) {
        auto answer = request(service, std::string("{\"op\":\"") + op + "\"}");
        CHECK(wait_for([&] { return answer.wait_for(std::chrono::seconds(0)) == std::future_status::ready; }));
        return answer.get();
    };
    const auto has = [](const std::string& answer, const char* text) { return answer.find(text) != std::string::npos; };
    {
        ZYBService* service = started(configuration(write_user_settings(g_root + "/sample-without/"), nil));
        CHECK(ask(service, "status") == R"({"ok":false,"error":"unavailable"})");
        [service stop];
    }
    const std::string user = write_user_settings(g_root + "/sample/");
    ZYBService* service = started(configuration(user, fake_devices()));
    voice_test::install_models(cxxime::local_data_dir());
    turn_voice_on(service);
    // The settings in force: 2 s of speech are enough here.
    patch(service, @"{\"voice\":{\"own_voice_sample_min_ms\":2000}}",
          [](const cxxime::Config& config) { return config.voice_own_voice_sample_min_ms == 2000; });
    int opened = g_mic.opened;
    CHECK(has(ask(service, "record"), "\"state\":\"recording\""));
    CHECK(wait_for([&] { return g_mic.opened == opened + 1; }));
    CHECK(g_mic.push(fake::sound(3)));
    CHECK(has(ask(service, "stop"), "\"state\":\"saved\""));
    std::vector<float> sample;
    CHECK(cxxime::voice::read_own_voice_sample(&sample) && sample.size() == 48000);
    CHECK([[NSFileManager defaultManager] fileExistsAtPath:ns(user + "local/own-voice-sample.wav")]);
    {
        // One microphone: the voice key takes it from the sample, and a sample does not take it from voice input.
        Box box(service);
        CHECK(has(ask(service, "record"), "\"state\":\"recording\""));
        CHECK(wait_for([&] { return g_mic.is_open(); }));
        CHECK(box.listen());
        CHECK(has(ask(service, "status"), "\"state\":\"cancelled\""));
        CHECK(has(ask(service, "record"), "\"error\":\"busy\""));
        CHECK(box.state() == ZYBVoiceStateListening && g_mic.is_open());
        [box.session cancelVoice];
    }
    // Stopped with a request waiting for the main thread, which is in -stop.
    CHECK(has(ask(service, "record"), "\"state\":\"recording\""));
    CHECK(wait_for([&] { return g_mic.is_open(); }));
    const std::size_t pending = g_environment->pending();
    auto last = request(service, "{\"op\":\"status\"}");
    while (g_environment->pending() == pending) std::this_thread::sleep_for(std::chrono::milliseconds(1));
    const auto begun = std::chrono::steady_clock::now();
    [service stop];
    CHECK(has(last.get(), "unavailable") && !g_mic.is_open());
    CHECK(std::chrono::steady_clock::now() - begun < std::chrono::seconds(10));
}

int main() {
    test_support::start_watchdog(240, "zhiyi_bridge_voice_test");
    const char* bundle = std::getenv("ZHIYI_TEST_DATA_DIR");
    if (!bundle || !*bundle) {
        std::printf("ZHIYI_TEST_DATA_DIR is not set; skipped\n");
        return 77;
    }
    @autoreleasepool {
        g_data = std::string(bundle) + "/";
        // Under /private/tmp: a data folder move refuses the system's temporary folder.
        char pattern[] = "/private/tmp/zhiyi-bridge-voice-XXXXXX";
        if (!mkdtemp(pattern)) {
            std::perror("mkdtemp");
            return 1;
        }
        g_root = pattern;
        setenv("ZHIYI_HOME", g_root.c_str(), 1);
        setenv("HOME", g_root.c_str(), 1);
        @autoreleasepool {
            test_without_devices();
        }
        @autoreleasepool {
            test_voice();
        }
        @autoreleasepool {
            test_the_voice_sample();
        }
        @autoreleasepool {
            test_data_move();
        }
        test_support::remove_tree(g_root);
    }
    const int failures = test_support::failures();
    std::printf("zhiyi_bridge_voice_test: %s (%d failures)\n", failures ? "FAILED" : "ok", failures);
    return failures ? 1 : 0;
}
