// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#include "ui_table.h"

#ifdef _WIN32
#include <windows.h>
#else
#include <zhiyi/unicode.h>
#endif

#include <fstream>
#include <iterator>

#include <json.hpp>

#include <cxxime/data_path.h>

namespace {

#ifdef _WIN32
std::wstring wide(const std::string& text) {
    const int length = MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), nullptr, 0);
    std::wstring result(static_cast<std::size_t>(length), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), result.data(), length);
    return result;
}
#else
std::wstring wide(const std::string& text) { return zhiyi::platform::utf8_to_wide(text); }
#endif

}  // namespace

UiTable::UiTable(const std::string& json_text) {
    const nlohmann::json table = nlohmann::json::parse(json_text, nullptr, false);
    if (!table.is_object()) return;
    for (const auto& [key, value] : table.items()) {
        if (value.is_string()) words_.emplace(key, wide(value.get_ref<const std::string&>()));
    }
}

std::wstring UiTable::word(const char* key, const std::wstring& fallback) const {
    const auto found = words_.find(key);
    return found != words_.end() && !found->second.empty() ? found->second : fallback;
}

std::string UiTable::read(const std::string& code) {
    const std::string path = cxxime::data_path(("ui." + code + ".json").c_str());
#ifdef _WIN32
    std::ifstream file(wide(path), std::ios::binary);
#else
    std::ifstream file(path, std::ios::binary);
#endif
    return std::string(std::istreambuf_iterator<char>(file), {});
}
