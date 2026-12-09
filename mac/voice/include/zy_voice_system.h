// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The real microphone, permission and secure input, for the input method only (library
// zhiyi-voice-system, mac/voice/system). No test calls anything here: they would open the
// microphone or ask for it.
#ifndef ZHIYI_VOICE_SYSTEM_H_
#define ZHIYI_VOICE_SYSTEM_H_

#include <memory>

#include "zy_voice_audio_source.h"
#include "zy_voice_hooks.h"

namespace cxxime {
namespace voice {

// The default input device through AVAudioEngine, converted to 16 kHz mono. One per recording:
//   set_audio_source_factory(make_microphone_source);
std::unique_ptr<AudioSource> make_microphone_source();

}  // namespace voice
}  // namespace cxxime

namespace zhiyi {
namespace mac {

// AVCaptureDevice's authorization, IsSecureEventInputEnabled and the main queue. A program
// without NSMicrophoneUsageDescription in its Info.plist is "denied": asking would end it.
std::shared_ptr<VoiceEnvironment> make_system_voice_environment();

}  // namespace mac
}  // namespace zhiyi

#endif  // ZHIYI_VOICE_SYSTEM_H_
