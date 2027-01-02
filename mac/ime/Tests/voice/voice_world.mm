// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#import "voice_world.h"

#import <CoreFoundation/CoreFoundation.h>

#import "ZYBInternal.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <functional>
#include <memory>
#include <string>
#include <thread>
#include <utility>

#include <cxxime/data_path.h>
#include <cxxime/uni_model.h>

#include "fake_recognizers.h"
#include "service_world.h"
#include "uni_queue.h"
#include "voice_feature.h"

namespace {

using zhiyi::mac::VoiceEnvironment;
using Clock = std::chrono::steady_clock;

fake::Microphone g_mic;
VoiceEnvironment::Microphone g_permission = VoiceEnvironment::Microphone::kGranted;
bool g_secure = false;

// The input method's main thread is this program's.
class Environment final : public VoiceEnvironment {
public:
    Microphone microphone() override { return g_permission; }
    void request_microphone() override {}
    bool secure_input() override { return g_secure; }
    bool on_main_thread() override { return [NSThread isMainThread]; }
    void run_on_main(std::function<void()> task) override {
        dispatch_async(dispatch_get_main_queue(), ^{
          task();
        });
    }
};

void turn() { CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, true); }

namespace uni = cxxime::uni;

// What the made-up model writes: the words of a few inputs of 混输, the text with a few wrong words
// put right for 改错, and for anything else what it was given.
std::string answer_text(const uni::Prompt& prompt) {
    std::string text = prompt.input;
    if (prompt.tag == uni::kTagPinyin) {
        text.erase(std::remove(text.begin(), text.end(), ' '), text.end());
        for (const auto& [keys, words] : {std::pair("womenyonggithub", "我们用github"), std::pair("nihao", "你好"),
                                          std::pair("jintian", "今天")}) {
            if (text == keys) return words;
        }
    } else if (prompt.tag == uni::kTagCorrectHans) {
        for (const auto& [wrong, right] : {std::pair("公圆", "公园"), std::pair("以经", "已经")}) {
            for (std::size_t at = 0; (at = text.find(wrong, at)) != std::string::npos;) {
                text.replace(at, std::string(wrong).size(), right);
            }
        }
    }
    return text;
}

std::atomic<int> g_answers{0};  // on their way (the engine's own queue joins its threads instead)

UniQueue::Ticket write_answer(const uni::Prompt& prompt, std::function<void(uni::Written)> done) {
    static std::atomic<UniQueue::Ticket> tickets{0};
    uni::Written written;
    written.status = uni::Status::kOk;
    written.text = answer_text(prompt);
    written.tokens = {{written.text, 0.9f}};
    written.ended = true;
    ++g_answers;
    std::thread([written = std::move(written), done = std::move(done)] {
        std::this_thread::sleep_for(std::chrono::milliseconds(20));
        done(written);
        --g_answers;
    }).detach();
    return ++tickets;
}

bool wait_open() {
    const auto deadline = Clock::now() + std::chrono::seconds(5);
    while (!g_mic.is_open()) {
        if (Clock::now() > deadline) return false;
        turn();
    }
    return true;
}

}  // namespace

@implementation ZYTVoiceWorld

+ (ZYBVoiceDevices*)devices {
    return [[ZYBVoiceDevices alloc]
        initWithFactory:zyb::make_voice_factory([] { return std::make_shared<Environment>(); },
                                                g_mic.factory())];
}

+ (void)prepare:(ZYBServiceConfiguration*)configuration {
    // 改错 has its shortcut only while its model is installed (1.9.5): files of that name, never started, because
    // the answers come from the made-up models below.
    const std::string folder = std::string(configuration.userDataDirectory.fileSystemRepresentation) + "/uni/";
    [NSFileManager.defaultManager createDirectoryAtPath:[NSString stringWithUTF8String:(folder + "v1").c_str()]
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];
    voice_test::write_file(folder + "v1/base.gguf", "x");
    voice_test::write_file(folder + "v1/correct.gguf", "x");
    voice_test::write_file(folder + "uni.json",
                           R"({"version":1,"dir":"v1","base":{"version":"1","file":"base.gguf"},)"
                           R"("loras":[{"id":"correct","base":"1","file":"correct.gguf"}]})");
    uni::set_places_for_testing(folder, "/usr/bin/true");
    configuration.startParamsHookForTesting = ^(zyb::StartParams* params) {
      params->mixed_model_for_testing = {
          [](const cxxime::Config& config) { return config.uni.enable; }, [] { return true; },
          [](const UniQueue::Options&, UniQueue::Priority, uni::Lora, uni::Prompt prompt, int, int,
             std::function<void(uni::Written)> done) { return write_answer(prompt, std::move(done)); },
          [](UniQueue::Ticket) {}};
      CorrectionModel correction;
      correction.usable = [](const cxxime::Config& config, UniQueue::Options*) {
          return config.uni.enable && config.uni.correct.enable;
      };
      correction.loaded = [] { return true; };
      correction.write = [](const UniQueue::Options&, uni::Prompt prompt, int, int,
                            std::function<void(uni::Written)> done) { return write_answer(prompt, std::move(done)); };
      correction.cancel = [](UniQueue::Ticket) {};
      params->correction_model_for_testing = std::move(correction);
    };
}

+ (void)installModels {
    voice_test::install_models(cxxime::local_data_dir());
}

+ (void)waitForAnswers {
    while (g_answers > 0) turn();
}

+ (BOOL)command:(NSString*)name {
    if ([name isEqualToString:@"speak"]) {
        return wait_open() && g_mic.push(fake::sound(1.0));
    }
    if ([name isEqualToString:@"open"]) return wait_open();
    if ([name hasPrefix:@"quiet:"]) {
        const auto end = Clock::now() +
                         std::chrono::milliseconds([[name substringFromIndex:6] integerValue]);
        while (Clock::now() < end && g_mic.push(fake::sound(0.05, 0.0f))) {
            const auto next = Clock::now() + std::chrono::milliseconds(50);
            while (Clock::now() < next) turn();
        }
        return YES;
    }
    if ([name hasPrefix:@"hears:"]) {
        const std::string text = [name substringFromIndex:6].UTF8String;
        fake::set_recognizers([&](fake::Recognizers& state) { state.text = text; });
        return YES;
    }
    if ([name hasPrefix:@"permission:"]) {
        NSString* value = [name substringFromIndex:11];
        if ([value isEqualToString:@"granted"]) {
            g_permission = VoiceEnvironment::Microphone::kGranted;
        } else if ([value isEqualToString:@"ask"]) {
            g_permission = VoiceEnvironment::Microphone::kNotDetermined;
        } else if ([value isEqualToString:@"denied"]) {
            g_permission = VoiceEnvironment::Microphone::kDenied;
        } else {
            return NO;
        }
        return YES;
    }
    if ([name isEqualToString:@"secure:on"] || [name isEqualToString:@"secure:off"]) {
        g_secure = [name isEqualToString:@"secure:on"];
        return YES;
    }
    if ([name isEqualToString:@"click-stop"]) {
        if (!wait_open()) return NO;
        fake::click_stop();
        return YES;
    }
    if ([name isEqualToString:@"mic-fail"]) {
        return wait_open() && g_mic.fail(cxxime::voice::AudioSource::Status::kNoDevice);
    }
    return NO;
}

+ (NSDictionary<NSString*, id>*)report {
    const fake::OverlayState overlay = fake::overlay();
    static NSString* const kBars[] = {@"hidden", @"listening", @"recognizing", @"message"};
    static NSString* const kMessages[] = {
        @"no_speech", @"no_text",     @"no_microphone",   @"microphone_denied", @"microphone_failed",
        @"no_model",  @"disabled",    @"restart_program", @"failed",
        // A voice plugin's, nobody but others, the text that was cut, then the two of macOS.
        @"plugin_not_ready",  @"plugin_loading", @"plugin_failed",    @"plugin_timeout",
        @"plugin_private",    @"plugin_settings_changed",             @"plugin_language",
        @"own_voice_not_found", @"shortened",         @"microphone_ask",    @"secure_input"};
    static_assert(sizeof(kMessages) / sizeof(kMessages[0]) == ZY_VOICE_MESSAGE_SECURE_INPUT + 1,
                  "a name for every ZY_VOICE_MESSAGE_*");
    NSMutableArray<NSString*>* messages = [NSMutableArray array];
    for (int message : overlay.messages) {
        [messages addObject:message >= 0 && message <= ZY_VOICE_MESSAGE_SECURE_INPUT ? kMessages[message] : @"?"];
    }
    return @{
        @"recordings" : @(g_mic.opened.load()),
        @"mic_open" : g_mic.is_open() ? @YES : @NO,
        @"bar" : kBars[static_cast<int>(overlay.bar)],
        @"messages" : messages,
    };
}

@end
