// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// ZYBSystemVoiceDevices in a build with voice input: the only place that refers to the microphone
// (make_microphone_source), to its permission (make_system_voice_environment) and to the voice
// bar's window (zy_voice_overlay_enable_window). A library of its own (zhiyi-bridge-voice-system):
// a program that never calls ZYBSystemVoiceDevices links none of it.
#import "ZYBInternal.h"

#include "voice_feature.h"
#include "zy_voice_overlay.h"
#include "zy_voice_system.h"

ZYBVoiceDevices* ZYBSystemVoiceDevices(void) {
    return [[ZYBVoiceDevices alloc]
        initWithFactory:zyb::make_voice_factory(
                            [] {
                                zy_voice_overlay_enable_window();
                                return zhiyi::mac::make_system_voice_environment();
                            },
                            cxxime::voice::make_microphone_source)];
}
