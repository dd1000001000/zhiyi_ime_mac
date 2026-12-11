// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#import "voice_world.h"

#import <CoreFoundation/CoreFoundation.h>

#import "ZYBInternal.h"

#include <chrono>
#include <memory>

#include <cxxime/data_path.h>

#include "service_world.h"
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

+ (void)installModels {
    voice_test::install_models(cxxime::local_data_dir());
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
        // A voice plugin's, then the two of macOS.
        @"plugin_not_ready",  @"plugin_loading", @"plugin_failed",    @"plugin_timeout",
        @"plugin_private",    @"plugin_settings_changed",             @"plugin_language",
        @"microphone_ask",    @"secure_input"};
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
