// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Everything the input method's voice library refers to is there (every object of it is linked,
// CMakeLists.txt), and the public interfaces' headers compile together.

#include <cstdio>

#include <cxxime/qwen_asr.h>
#include <cxxime/voice_files.h>
#include <cxxime/voice_recognizer.h>

#include "zy_voice_audio_source.h"
#include "zy_voice_overlay.h"
#include "zy_voice_remote.h"

// VoiceOverlay::Message and the overlay's numbers are one list (zy_voice_overlay.h).
static_assert(ZY_VOICE_MESSAGE_FAILED == 8 && ZY_VOICE_MESSAGE_OWN_VOICE_NOT_FOUND == 16 &&
                  ZY_VOICE_MESSAGE_SHORTENED == 17 && ZY_VOICE_MESSAGE_MICROPHONE_ASK == 18 &&
                  ZY_VOICE_MESSAGE_SECURE_INPUT == 19,
              "the overlay's messages");

int main() {
    cxxime::voice::SpeechRecognizer sense;
    cxxime::voice::QwenRecognizer qwen;
    std::printf("%d%d %s\n", sense.loaded(), qwen.loaded(),
                cxxime::voice::voice_model_name(cxxime::voice::VoiceModel::kQwen));
    return sense.loaded() || qwen.loaded() ? 1 : 0;
}
