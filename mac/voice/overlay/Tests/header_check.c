// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The header must be plain C (build_and_test.sh compiles this with -fsyntax-only).
#include "zy_voice_overlay.h"

int zy_overlay_header_check(void) {
    zy_voice_overlay_theme theme = {0, 0, 0, 0, 0, 0};
    zy_voice_overlay_update_config(NULL, "auto", &theme, NULL);
    return ZY_VOICE_MESSAGE_MICROPHONE_ASK;
}
