// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the tests see of fake_overlay.cc, which stands in for mac/voice/overlay (Swift).
#ifndef ZHIYI_MAC_VOICE_TESTS_FAKE_OVERLAY_H_
#define ZHIYI_MAC_VOICE_TESTS_FAKE_OVERLAY_H_

#include <functional>
#include <string>
#include <vector>

#include "zy_voice_overlay.h"

namespace fake {

enum class Bar { kHidden, kListening, kRecognizing, kMessage };

struct OverlayState {
    Bar bar = Bar::kHidden;
    int message = -1;  // the last message shown
    std::vector<int> messages;
    std::string trouble;  // the text shown in the last message's place ("" its words)
    std::string partial;
    std::vector<std::string> partials;
    int time_left = -1;           // the seconds left on the bar (-1 none)
    std::vector<int> times_left;  // all that were shown
    std::string plugin;  // the last plugin shown recognizing, with its seconds and kept text
    int seconds = -1;
    bool kept = false;
    int levels = 0;
    int speaking_levels = 0;
    int started = 0;
    int stopped = 0;
    int dead_calls = 0;  // a function called with a handle that was stopped
    std::string language, font;
    bool has_theme = false;
    zy_voice_overlay_theme theme = {};
    double anchor_x = 0;
    int anchor_level = 0;
};

OverlayState overlay();  // a copy
void reset_overlay();
// Called in show_recognizing(), on its thread, before the bar changes: where a test puts
// something between the end of a recording and the closing of its microphone.
void at_recognizing(std::function<void()> hook);
// The stop button, as the window calls it (on the main thread).
void click_stop();

}  // namespace fake

#endif  // ZHIYI_MAC_VOICE_TESTS_FAKE_OVERLAY_H_
