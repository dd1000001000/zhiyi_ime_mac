// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the tests see and set of fake_recognizers.cc.
#ifndef ZHIYI_MAC_VOICE_TESTS_FAKE_RECOGNIZERS_H_
#define ZHIYI_MAC_VOICE_TESTS_FAKE_RECOGNIZERS_H_

#include <cstddef>
#include <string>
#include <vector>

namespace fake {

struct Recognizers {
    // Calls wait while these are true (until shutdown() or abort_requests()).
    bool hold_load = false;
    bool hold_run = false;
    // A recognition waits here before it looks whether it is to be sent at all.
    bool hold_send = false;
    bool load_fails = false;
    bool run_fails = false;
    std::string text = "\xE4\xBD\xA0\xE5\xA5\xBD\xEF\xBC\x8C\xE4\xB8\x96\xE7\x95\x8C\xE3\x80\x82";  // 你好，世界。

    int loading = 0;  // calls waiting
    int running = 0;
    // abort_requests() since the last begin_recording(): as the proxy, every call fails.
    bool aborted = false;
    // As the proxy's has_worker(): ending a call that is waiting ends the process and its model;
    // refusing one does not.
    bool worker = false;
    // "begin_recording", "load sense|qwen", "transcribe N", "start", "partial N", "finish N",
    // "shutdown", with N the number of samples; "transcribe N with others" when other people than the
    // user are heard in them (fake_own_voice.h).
    std::vector<std::string> log;
};

// A copy; `change` alters the settings under the lock and wakes what waits.
Recognizers recognizers();
template <typename Change>
void set_recognizers(Change change);
void change_recognizers(void (*change)(Recognizers&, void*), void* context);
void reset_recognizers();
int count(const Recognizers& state, const std::string& prefix);

template <typename Change>
void set_recognizers(Change change) {
    change_recognizers([](Recognizers& state, void* context) { (*static_cast<Change*>(context))(state); }, &change);
}

}  // namespace fake

#endif  // ZHIYI_MAC_VOICE_TESTS_FAKE_RECOGNIZERS_H_
