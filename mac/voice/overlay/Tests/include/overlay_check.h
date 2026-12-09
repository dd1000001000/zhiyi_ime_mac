// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The C++ side of the tests: drives the C interface the way the voice service will.
#ifndef ZHIYI_VOICE_OVERLAY_CHECK_H_
#define ZHIYI_VOICE_OVERLAY_CHECK_H_

#include "zy_voice_overlay.h"

#ifdef __cplusplus
extern "C" {
#endif

// `threads` std::threads each call every function `rounds` times and are joined here, while the
// calling thread (the main thread) waits: a function that waited for it would never return.
// Returns the number of calls made.
long zy_overlay_check_hammer(zy_voice_overlay* overlay, int threads, int rounds);

// The calls of one recording on a std::thread, joined here: listening, levels, text, recognizing
// when `finish`.
void zy_overlay_check_recording(zy_voice_overlay* overlay, const char* partial, int finish);

// zy_voice_overlay_stop on a std::thread, joined here.
void zy_overlay_check_stop_on_thread(zy_voice_overlay* overlay);

#ifdef __cplusplus
}
#endif

#endif  // ZHIYI_VOICE_OVERLAY_CHECK_H_
