// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the tests see and set of fake_own_voice.cc.
#ifndef ZHIYI_MAC_VOICE_TESTS_FAKE_OWN_VOICE_H_
#define ZHIYI_MAC_VOICE_TESTS_FAKE_OWN_VOICE_H_

#include <atomic>

namespace fake {

struct OwnVoice {
    std::atomic<bool> load_fails{false};
    std::atomic<bool> run_fails{false};
    std::atomic<bool> hold_run{false};  // run() waits until this is false again, or it is cancelled
    std::atomic<int> loads{0};
    std::atomic<int> runs{0};
    std::atomic<int> running{0};
    std::atomic<int> interrupts{0};
};
OwnVoice& own_voice();
void reset_own_voice();

}  // namespace fake

#endif  // ZHIYI_MAC_VOICE_TESTS_FAKE_OWN_VOICE_H_
