// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the tests of this folder share: run each case by name, and answers of the model made by hand.
#ifndef ZHIYI_MAC_UNI_FUNCTIONS_SUPPORT_H_
#define ZHIYI_MAC_UNI_FUNCTIONS_SUPPORT_H_

#include <cstdio>
#include <string>

#include <cxxime/uni_model.h>

#include "test_support.h"
#include "watchdog.h"

namespace uni_functions {

namespace uni = cxxime::uni;

inline uni::Written written(const std::string& text, uni::Status status = uni::Status::kOk, bool ended = true,
                            float probability = 0.95f) {
    uni::Written out;
    out.status = status;
    out.text = text;
    out.tokens = {{text, probability}};
    out.ended = ended;
    return out;
}

struct Case {
    const char* name;
    void (*run)();
};

// The exit code. A name on the command line runs that case alone.
template <std::size_t N>
int run_cases(const Case (&cases)[N], int argc, char** argv) {
    for (const Case& one : cases) {
        if (argc > 1 && std::string(argv[1]) != one.name) continue;
        const int before = test_support::failures();
        one.run();
        std::printf("%s %s\n", test_support::failures() == before ? "ok    " : "FAILED", one.name);
        std::fflush(stdout);
    }
    return test_support::failures() == 0 ? 0 : 1;
}

}  // namespace uni_functions

#endif  // ZHIYI_MAC_UNI_FUNCTIONS_SUPPORT_H_
