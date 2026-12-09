// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A thread test that deadlocks must fail, not hang ctest until its own timeout (which says
// nothing about where): start_watchdog() ends the process with a message and exit code 2 when the
// test has not finished in time. Armed once in main(); finish by returning from main().
#ifndef ZHIYI_MAC_CORE_TESTS_WATCHDOG_H_
#define ZHIYI_MAC_CORE_TESTS_WATCHDOG_H_

#include <chrono>
#include <cstdio>
#include <thread>

#include <unistd.h>

namespace test_support {

inline void start_watchdog(int seconds, const char* name) {
    std::thread([seconds, name] {
        std::this_thread::sleep_for(std::chrono::seconds(seconds));
        std::fprintf(stderr, "WATCHDOG: %s did not finish in %d s (deadlock?)\n", name, seconds);
        std::fflush(stderr);
        _exit(2);
    }).detach();
}

}  // namespace test_support

#endif  // ZHIYI_MAC_CORE_TESTS_WATCHDOG_H_
