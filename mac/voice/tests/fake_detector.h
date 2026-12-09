// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the tests see and set of fake_detector.cc.
#ifndef ZHIYI_MAC_VOICE_TESTS_FAKE_DETECTOR_H_
#define ZHIYI_MAC_VOICE_TESTS_FAKE_DETECTOR_H_

#include <atomic>

namespace fake {

struct Detector {
    std::atomic<bool> hold_load{false};  // load() waits until this is false again
    std::atomic<bool> load_fails{false};
    std::atomic<int> loading{0};
    std::atomic<int> loads{0};
    std::atomic<int> resets{0};
    std::atomic<int> windows{0};  // accept() calls since the last reset
};
Detector& detector();

}  // namespace fake

#endif  // ZHIYI_MAC_VOICE_TESTS_FAKE_DETECTOR_H_
