// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Voice input over the voice service (mac/voice, library zhiyi-bridge-voice), with the system it is
// given: the input method gives the real one (system_devices.mm), the tests their own. Nothing here
// refers to the microphone, to its permission or to a window.
#ifndef ZHIYI_BRIDGE_VOICE_FEATURE_H_
#define ZHIYI_BRIDGE_VOICE_FEATURE_H_

#include <functional>
#include <memory>

#include "zy_voice_audio_source.h"
#include "zy_voice_hooks.h"
#include "zyb_voice.h"

namespace zyb {

// A factory of VoiceFeature for StartParams::voice: each run gets a new VoiceHooksMac over
// environment() and records from `source` (set while the run lasts).
VoiceFactory make_voice_factory(
    std::function<std::shared_ptr<zhiyi::mac::VoiceEnvironment>()> environment,
    cxxime::voice::AudioSourceFactory source);

}  // namespace zyb

#endif  // ZHIYI_BRIDGE_VOICE_FEATURE_H_
