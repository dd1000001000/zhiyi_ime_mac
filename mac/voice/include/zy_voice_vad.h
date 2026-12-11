// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Which speech detector (Silero VAD) a recording uses (find_vad of server/src/voice_builtin.cc).
// Each voice model's download brings one. The application ships none of its own.

#pragma once

#include <string>

#include <cxxime/voice_files.h>

namespace zhiyi {

// The VAD of the chosen model; else, as for a voice plugin, that of any model installed. Empty:
// no voice model is installed.
inline std::wstring find_voice_vad(cxxime::voice::VoiceModel chosen) {
    cxxime::voice::InstalledModel installed;
    if (cxxime::voice::find_installed(chosen, &installed)) return installed.vad;
    for (const auto kind : {cxxime::voice::VoiceModel::kSenseVoice, cxxime::voice::VoiceModel::kQwen}) {
        if (cxxime::voice::find_installed(kind, &installed)) return installed.vad;
    }
    return {};
}

}  // namespace zhiyi
