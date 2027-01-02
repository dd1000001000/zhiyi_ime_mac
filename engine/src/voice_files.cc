// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#include <cxxime/voice_files.h>

#ifdef _WIN32
#include <windows.h>
#else
#include <zhiyi/unicode.h>
#endif

#include <cstdint>
#include <filesystem>
#include <fstream>

#include <json.hpp>

#include <cxxime/data_path.h>

namespace cxxime {
namespace voice {

namespace {

#ifdef _WIN32
constexpr wchar_t kSeparator[] = L"\\";

std::wstring wide(const std::string& text) {
    if (text.empty()) return {};
    const int length = MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), nullptr, 0);
    std::wstring out(static_cast<std::size_t>(length), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), out.data(), length);
    return out;
}

bool file_exists(const std::wstring& path) {
    const DWORD attributes = GetFileAttributesW(path.c_str());
    return attributes != INVALID_FILE_ATTRIBUTES && (attributes & FILE_ATTRIBUTE_DIRECTORY) == 0;
}
#else
constexpr wchar_t kSeparator[] = L"/";

std::wstring wide(const std::string& text) { return zhiyi::platform::utf8_to_wide(text); }

bool file_exists(const std::wstring& path) {
    std::error_code error;
    return std::filesystem::is_regular_file(std::filesystem::path(path), error);
}
#endif

// A plain folder name (v<N>): no separators or "..".
bool safe_dir(const std::string& dir) {
    return !dir.empty() && dir.size() <= 32 && dir.find_first_of("\\/:") == std::string::npos &&
           dir.find("..") == std::string::npos;
}

// Reads <folder>\voice.json in local_data_dir(): the installed version and its folder (ends in '\').
bool read_installed(const char* folder, std::uint32_t* version, std::wstring* dir) {
    const std::wstring root = wide(local_data_dir()) + wide(folder) + kSeparator;
    std::ifstream file{std::filesystem::path(root + wide(kVoiceInstalled))};
    const nlohmann::json state = nlohmann::json::parse(file, nullptr, false);
    if (!state.is_object() || !state.contains("dir") || !state["dir"].is_string() ||
        !safe_dir(state["dir"].get<std::string>())) {
        return false;
    }
    // "version" is a whole number of 32 bits, or is not there (0). Anything else is no record of an
    // installed model; value() would throw on text or null.
    *version = 0;
    const auto number = state.find("version");
    if (number != state.end()) {
        if (!number->is_number_integer()) return false;
        const auto value = number->get<std::int64_t>();  // above INT64_MAX: negative here
        if (value < 0 || value > UINT32_MAX) return false;
        *version = static_cast<std::uint32_t>(value);
    }
    *dir = root + wide(state["dir"].get<std::string>()) + kSeparator;
    return true;
}

}  // namespace

VoiceModel parse_voice_model(const std::string& name) {
    return name == "qwen3-asr" ? VoiceModel::kQwen : VoiceModel::kSenseVoice;
}

const char* voice_model_name(VoiceModel model) { return model == VoiceModel::kQwen ? "qwen3-asr" : "sensevoice"; }

const char* voice_model_dir(VoiceModel model) { return model == VoiceModel::kQwen ? kQwenVoiceDir : kVoiceDir; }

bool find_installed(InstalledModel* installed) { return find_installed(VoiceModel::kSenseVoice, installed); }

bool find_installed(VoiceModel model, InstalledModel* installed) {
    InstalledModel found;
    if (!read_installed(voice_model_dir(model), &found.version, &found.dir)) return false;
    found.kind = model;
    found.vad = found.dir + wide(kVoiceVadFile);
    if (model == VoiceModel::kQwen) {
        found.model = found.dir + wide(kQwenEncoderFile);
        found.decoder = found.dir + wide(kQwenDecoderFile);
        found.tokens = found.dir + wide(kQwenTokensFile);
        found.mel = found.dir + wide(kQwenMelFile);
        found.config = found.dir + wide(kQwenConfigFile);
        if (!file_exists(found.decoder) || !file_exists(found.mel) || !file_exists(found.config)) return false;
    } else {
        found.model = found.dir + wide(kVoiceModelFile);
        found.tokens = found.dir + wide(kVoiceTokensFile);
    }
    if (!file_exists(found.model) || !file_exists(found.tokens) || !file_exists(found.vad)) return false;
    if (installed) *installed = std::move(found);
    return true;
}

std::wstring find_vad(VoiceModel model) {
    InstalledModel installed;
    if (find_installed(model, &installed)) return installed.vad;
#ifdef _WIN32  // macOS: no detector comes with the program
    wchar_t path[MAX_PATH] = {};
    const DWORD length = GetModuleFileNameW(nullptr, path, MAX_PATH);
    if (length > 0 && length < MAX_PATH) {
        std::wstring beside(path, length);
        beside.resize(beside.find_last_of(L'\\') + 1);
        beside += wide(kVoiceVadFile);
        if (file_exists(beside)) return beside;
    }
#endif
    for (const VoiceModel kind : {VoiceModel::kSenseVoice, VoiceModel::kQwen}) {
        if (find_installed(kind, &installed)) return installed.vad;
    }
    return {};
}

bool find_own_voice_model(InstalledOwnVoice* installed) {
    InstalledOwnVoice found;
    if (!read_installed(kOwnVoiceDir, &found.version, &found.dir)) return false;
    found.model = found.dir + wide(kOwnVoiceModelFile);
    if (!file_exists(found.model) || !file_exists(found.dir + wide(kOwnVoiceWeightsFile))) return false;
    if (installed) *installed = std::move(found);
    return true;
}

}  // namespace voice
}  // namespace cxxime
