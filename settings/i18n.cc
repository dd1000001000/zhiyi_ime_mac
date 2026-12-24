// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include "i18n.h"

#include <algorithm>
#include <fstream>
#include <sstream>
#include <unordered_map>

#ifdef _WIN32
#include <windows.h>
#else
#include <CoreFoundation/CoreFoundation.h>

#include <zhiyi/file.h>
#endif

#include <json.hpp>

#include <cxxime/data_path.h>
#ifdef _WIN32
#include <cxxime/ui_language.h>
#endif
#include <cxxime/utf8_path.h>

namespace cxxime {
namespace settings {
namespace {

using StringTable = std::unordered_map<std::string, std::wstring>;

StringTable g_strings;   // selected language
StringTable g_fallback;  // kFallbackUiLanguage

std::string ui_file_path(const std::string& code) {
    return cxxime::data_path(("ui." + code + ".json").c_str());
}

bool read_table(const std::string& code, StringTable* table) {
    table->clear();
#ifdef _WIN32
    std::ifstream file(utf8_to_wide_path(ui_file_path(code)), std::ios::binary);
#else
    std::ifstream file(ui_file_path(code), std::ios::binary);
#endif
    if (!file) {
        return false;
    }
    std::stringstream buffer;
    buffer << file.rdbuf();
    const nlohmann::json json = nlohmann::json::parse(buffer.str(), nullptr, false);
    if (!json.is_object()) {
        return false;
    }
    for (const auto& [key, value] : json.items()) {
        if (value.is_string()) {
            (*table)[key] = utf8_to_wide_path(value.get<std::string>());
        }
    }
    return true;
}

std::string primary_subtag(const std::string& code) {
    return code.substr(0, code.find('-'));
}
#ifndef _WIN32

// The first of the user's preferred languages, "zh-Hans-CN", "en-GB"; "en-US" when unknown.
std::string system_ui_locale() {
    std::string locale = "en-US";
    const CFArrayRef languages = CFLocaleCopyPreferredLanguages();
    if (!languages) return locale;
    char text[64] = {};
    if (CFArrayGetCount(languages) > 0 &&
        CFStringGetCString(static_cast<CFStringRef>(CFArrayGetValueAtIndex(languages, 0)), text, sizeof(text),
                           kCFStringEncodingUTF8) &&
        text[0] != '\0') {
        locale = text;
    }
    CFRelease(languages);
    return locale;
}

// ui_language.h (which is Windows only).
std::string ui_table_for_locale(const std::string& locale) {
    if (locale != "zh" && locale.rfind("zh-", 0) != 0) return locale;
    for (const char* traditional : {"zh-TW", "zh-HK", "zh-MO", "zh-Hant"}) {
        if (locale.rfind(traditional, 0) == 0) return "zh-TW";
    }
    return "zh-CN";
}
#endif

} // namespace

std::vector<UiLanguage> available_ui_languages() {
    std::vector<UiLanguage> languages;
#ifdef _WIN32
    const std::wstring pattern = utf8_to_wide_path(cxxime::data_path("ui.*.json"));
    WIN32_FIND_DATAW entry = {};
    HANDLE search = FindFirstFileW(pattern.c_str(), &entry);
    if (search != INVALID_HANDLE_VALUE) {
        do {
            const std::string file = wide_to_utf8_path(entry.cFileName);  // ui.<code>.json
            if (file.size() <= 8) {
                continue;
            }
            const std::string code = file.substr(3, file.size() - 8);
            StringTable table;
            if (read_table(code, &table)) {
                const auto name = table.find("_language_name");
                languages.push_back(
                    {code, name != table.end() ? name->second : utf8_to_wide_path(code)});
            }
        } while (FindNextFileW(search, &entry));
        FindClose(search);
    }
#else
    std::vector<::zhiyi::platform::DirectoryEntry> entries;
    ::zhiyi::platform::list_directory(cxxime::data_dir(), &entries);
    for (const auto& entry : entries) {
        const std::string& file = entry.name;  // ui.<code>.json
        // (ui.mac.<code>.json: the Mac's own words over the table of <code>, no language)
        if (file.size() <= 8 || file.compare(0, 3, "ui.") != 0 || file.compare(0, 7, "ui.mac.") == 0 ||
            file.compare(file.size() - 5, 5, ".json") != 0) {
            continue;
        }
        const std::string code = file.substr(3, file.size() - 8);
        StringTable table;
        if (read_table(code, &table)) {
            const auto name = table.find("_language_name");
            languages.push_back({code, name != table.end() ? name->second : utf8_to_wide_path(code)});
        }
    }
#endif
    std::sort(languages.begin(), languages.end(), [](const UiLanguage& a, const UiLanguage& b) {
        if ((a.code == kDefaultUiLanguage) != (b.code == kDefaultUiLanguage)) {
            return a.code == kDefaultUiLanguage;
        }
        return a.code < b.code;
    });
    return languages;
}

std::string resolve_ui_language(const std::string& setting) {
    const std::vector<UiLanguage> languages = available_ui_languages();
    auto available = [&](const std::string& code) {
        return std::any_of(languages.begin(), languages.end(),
                           [&](const UiLanguage& language) { return language.code == code; });
    };
    if (setting != kAutoUiLanguage && available(setting)) {
        return setting;
    }
#ifdef _WIN32
    const std::string system = cxxime::windows_ui_locale();
#else
    const std::string system = system_ui_locale();
#endif
    if (available(system)) {
        return system;
    }
    // Chinese by script: zh-HK and zh-MO read zh-TW, zh-SG reads zh-CN (ui_language.h).
#ifdef _WIN32
    if (available(cxxime::ui_table_for_locale(system))) {
        return cxxime::ui_table_for_locale(system);
    }
#else
    if (available(ui_table_for_locale(system))) {
        return ui_table_for_locale(system);
    }
#endif
    // Same language, other region (en-GB -> en-US).
    for (const UiLanguage& language : languages) {
        if (primary_subtag(language.code) == primary_subtag(system)) {
            return language.code;
        }
    }
    return kFallbackUiLanguage;
}

void load_ui_strings(const std::string& code) {
    read_table(kFallbackUiLanguage, &g_fallback);
    if (code == kFallbackUiLanguage || !read_table(code, &g_strings)) {
        g_strings = g_fallback;
    }
}

const wchar_t* tr(const char* key) {
    auto found = g_strings.find(key);
    if (found != g_strings.end()) {
        return found->second.c_str();
    }
    found = g_fallback.find(key);
    if (found != g_fallback.end()) {
        return found->second.c_str();
    }
    // Unknown key: show the key itself so the gap is visible.
    static std::unordered_map<std::string, std::wstring> missing;
    auto& text = missing[key];
    if (text.empty()) {
        text = utf8_to_wide_path(key);
    }
    return text.c_str();
}

} // namespace settings
} // namespace cxxime
