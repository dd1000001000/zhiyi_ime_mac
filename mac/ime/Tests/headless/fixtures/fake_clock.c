// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A clock for the headless key checklist (check.sh "@clock EPOCH") and for the corpus self-test:
// loaded into a process with DYLD_INSERT_LIBRARIES, it makes time() answer the number of seconds
// in the environment variable ZHIYI_FAKE_TIME (0 when it is not set), so that the built-in date,
// time and weekday phrases (rq, sj, xq) are the same on every day. Only time() is replaced (that
// is what the engine reads: engine/src/engine.cc phrase_time); the process is started with TZ=UTC
// so that the local time is the time of the epoch.
//
//   cc -dynamiclib -o fake_clock.dylib fake_clock.c
//
// macOS refuses DYLD_INSERT_LIBRARIES for a program with the hardened runtime, which build_app.sh
// signs the app with: check.sh loads it into a copy of the app signed ad hoc without it.
#include <stdlib.h>
#include <time.h>

static time_t fake_time(time_t* out) {
    const char* value = getenv("ZHIYI_FAKE_TIME");
    const time_t now = value ? (time_t)strtoll(value, NULL, 10) : 0;
    if (out) *out = now;
    return now;
}

__attribute__((used)) static const struct {
    const void* replacement;
    const void* replacee;
} interposers[] __attribute__((section("__DATA,__interpose"))) = {
    {(const void*)fake_time, (const void*)time},
};
