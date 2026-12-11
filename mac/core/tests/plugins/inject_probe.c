// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A library for the test of DYLD_INSERT_LIBRARIES (plugin_host_test.cc): loaded into a program it
// makes the file INJECT_MARKER names.
#include <fcntl.h>
#include <stdlib.h>
#include <unistd.h>

__attribute__((constructor)) static void note_that_loaded(void) {
    const char* marker = getenv("INJECT_MARKER");
    if (marker) {
        const int file = open(marker, O_WRONLY | O_CREAT, 0600);
        if (file >= 0) close(file);
    }
}
