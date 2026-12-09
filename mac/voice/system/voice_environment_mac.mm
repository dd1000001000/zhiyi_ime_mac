// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// VoiceEnvironment (zy_voice_hooks.h) of the input method. Compiled and linked by the tests but
// never run by them.

#import <AVFoundation/AVFoundation.h>
#import <Carbon/Carbon.h>  // IsSecureEventInputEnabled

#include <pthread.h>

#include <memory>
#include <utility>

#include "zy_voice_system.h"

namespace zhiyi {
namespace mac {

namespace {

class SystemVoiceEnvironment final : public VoiceEnvironment {
public:
    Microphone microphone() override {
        // Without the usage description the system ends a process that asks.
        if (![[NSBundle mainBundle] objectForInfoDictionaryKey:@"NSMicrophoneUsageDescription"]) {
            return Microphone::kDenied;
        }
        switch ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio]) {
        case AVAuthorizationStatusAuthorized:
            return Microphone::kGranted;
        case AVAuthorizationStatusNotDetermined:
            return Microphone::kNotDetermined;
        default:
            return Microphone::kDenied;
        }
    }
    void request_microphone() override {
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio
                                 completionHandler:^(BOOL){
                                 }];
    }
    bool secure_input() override { return IsSecureEventInputEnabled(); }
    bool on_main_thread() override { return pthread_main_np() != 0; }
    void run_on_main(std::function<void()> task) override {
        const std::function<void()> queued = std::move(task);
        dispatch_async(dispatch_get_main_queue(), ^{
            queued();
        });
    }
};

}  // namespace

std::shared_ptr<VoiceEnvironment> make_system_voice_environment() {
    return std::make_shared<SystemVoiceEnvironment>();
}

}  // namespace mac
}  // namespace zhiyi
