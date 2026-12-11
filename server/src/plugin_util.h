// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Small helpers shared by the model plugin sources (plugin_*.cc).
#ifndef CXXIME_SERVER_PLUGIN_UTIL_H_
#define CXXIME_SERVER_PLUGIN_UTIL_H_

#include <string>

#ifdef _WIN32
#include <windows.h>
#else
#include <zhiyi/file.h>
#include <zhiyi/unicode.h>
#endif

namespace cxxime::plugin {

#ifdef _WIN32
inline std::wstring wide(const std::string& text) {
    if (text.empty()) return {};
    const int size = static_cast<int>(text.size());
    const int length = MultiByteToWideChar(CP_UTF8, 0, text.data(), size, nullptr, 0);
    std::wstring out(static_cast<std::size_t>(length > 0 ? length : 0), L'\0');
    if (length > 0) MultiByteToWideChar(CP_UTF8, 0, text.data(), size, &out[0], length);
    return out;
}

inline std::string utf8(const std::wstring& text) {
    if (text.empty()) return {};
    const int size = static_cast<int>(text.size());
    const int length = WideCharToMultiByte(CP_UTF8, 0, text.data(), size, nullptr, 0, nullptr, nullptr);
    std::string out(static_cast<std::size_t>(length > 0 ? length : 0), '\0');
    if (length > 0) {
        WideCharToMultiByte(CP_UTF8, 0, text.data(), size, &out[0], length, nullptr, nullptr);
    }
    return out;
}

// The length of UTF-8 `text` as Windows counts it.
inline std::size_t utf16_units(const std::string& text) { return wide(text).size(); }

// Writes `bytes` beside `path`, then renames over it: a reader sees the old file or the new one.
inline bool replace_file(const std::wstring& path, const std::string& bytes) {
    const std::wstring temporary = path + L".tmp" + std::to_wstring(GetCurrentProcessId());
    HANDLE file = CreateFileW(temporary.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
                              FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE) return false;
    DWORD written = 0;
    const bool ok = WriteFile(file, bytes.data(), static_cast<DWORD>(bytes.size()), &written, nullptr) &&
                    written == bytes.size();
    CloseHandle(file);
    if (ok && MoveFileExW(temporary.c_str(), path.c_str(), MOVEFILE_REPLACE_EXISTING)) return true;
    DeleteFileW(temporary.c_str());
    return false;
}
#else
// The names are Windows': the form of a text the system's file functions take, UTF-8 here already.
inline const std::string& wide(const std::string& text) { return text; }
inline const std::string& utf8(const std::string& text) { return text; }

// The length of UTF-8 `text` as Windows counts it (the limits are the same on both systems).
inline std::size_t utf16_units(const std::string& text) {
    return zhiyi::platform::utf8_to_utf16(text).size();
}

inline bool replace_file(const std::string& path, const std::string& bytes) {
    return zhiyi::platform::write_file_atomically(path, bytes);
}
#endif

}  // namespace cxxime::plugin

#endif  // CXXIME_SERVER_PLUGIN_UTIL_H_
