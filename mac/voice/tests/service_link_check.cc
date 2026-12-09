// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Everything the voice service and the system library refer to is there (every object of both is
// linked, CMakeLists.txt; the overlay's functions are fake_overlay.cc), and their headers compile
// together. Nothing of the system library is called.

#include <cstdio>

#include "zy_voice_hooks.h"
#include "zy_voice_overlay.h"
#include "zy_voice_remote.h"
#include "zy_voice_system.h"

int main() {
    // Addresses only.
    const bool linked = &cxxime::voice::make_microphone_source != nullptr &&
                        &zhiyi::mac::make_system_voice_environment != nullptr;
    std::printf("%s\n", linked ? "linked" : "missing");
    return linked ? 0 : 1;
}
