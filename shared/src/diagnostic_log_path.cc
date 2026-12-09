// Copyright (c) 2026 CxxIME Contributors. Apache License 2.0.

#include <cxxime/diagnostic_log_path.h>

#include <string>

#include <cxxime/data_path.h>

#ifdef _WIN32

#include <windows.h>
#include <shlobj.h>

namespace cxxime {
namespace {

using GetCurrentPackageFamilyNameFn = LONG(WINAPI*)(UINT32*, PWSTR);

std::wstring current_package_family_name() {
    HMODULE kernel32 = GetModuleHandleW(L"kernel32.dll");
    if (!kernel32) {
        return {};
    }

    auto get_package_family_name = reinterpret_cast<GetCurrentPackageFamilyNameFn>(
        GetProcAddress(kernel32, "GetCurrentPackageFamilyName"));
    if (!get_package_family_name) {
        return {};
    }

    UINT32 length = 0;
    if (get_package_family_name(&length, nullptr) != ERROR_INSUFFICIENT_BUFFER || length <= 1) {
        return {};
    }

    std::wstring family_name(static_cast<size_t>(length), L'\0');
    if (get_package_family_name(&length, &family_name[0]) != ERROR_SUCCESS) {
        return {};
    }
    family_name.resize(static_cast<size_t>(length - 1));
    return family_name;
}

bool create_directory(const std::wstring& path) {
    return CreateDirectoryW(path.c_str(), nullptr) != FALSE ||
        GetLastError() == ERROR_ALREADY_EXISTS;
}

std::wstring resolve_diagnostic_log_directory() {
    PWSTR known_folder = nullptr;
    const std::wstring package_family = current_package_family_name();
    if (!package_family.empty()) {
        const DWORD flags = KF_FLAG_NO_PACKAGE_REDIRECTION | KF_FLAG_DONT_VERIFY;
        if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_LocalAppData, flags, nullptr, &known_folder)) &&
            known_folder) {
            std::wstring root(known_folder);
            CoTaskMemFree(known_folder);
            root += L"\\Packages\\";
            root += package_family;
            root += L"\\LocalState";
            if (!create_directory(root)) {
                return {};
            }
            root += L"\\zhiyi";
            if (!create_directory(root)) {
                return {};
            }
            root += L"\\logs";
            return create_directory(root) ? root : std::wstring();
        }
        CoTaskMemFree(known_folder);
        return {};
    }

    // In the user data directory (%USERPROFILE%\zhiyi\ or the chosen data folder).
    const std::string user_dir = user_data_dir();
    if (user_dir.empty()) {
        return {};
    }
    const int length = MultiByteToWideChar(CP_UTF8, 0, user_dir.c_str(),
                                           static_cast<int>(user_dir.size()), nullptr, 0);
    std::wstring root(static_cast<size_t>(length > 0 ? length : 0), L'\0');
    if (length > 0) {
        MultiByteToWideChar(CP_UTF8, 0, user_dir.c_str(), static_cast<int>(user_dir.size()),
                            &root[0], length);
    }
    root += L"logs";
    return create_directory(root) ? root : std::wstring();
}

bool resolve_diagnostic_log_directory_is_packaged() {
    return !current_package_family_name().empty();
}

} // namespace

std::wstring diagnostic_log_directory() {
    static const std::wstring directory = resolve_diagnostic_log_directory();
    return directory;
}

bool diagnostic_log_directory_is_packaged() {
    static const bool packaged = resolve_diagnostic_log_directory_is_packaged();
    return packaged;
}

} // namespace cxxime

#else  // !_WIN32

// macOS has no packaged hosts: every log is in ~/Library/Logs/ZhiyiIME (zhiyi/paths.h), wherever
// the user data is. set_user_data_dir() moves the logs to <that directory>/logs.

#include <zhiyi/file.h>
#include <zhiyi/paths.h>
#include <zhiyi/unicode.h>

#include "data_path_internal.h"

namespace cxxime {

namespace platform = ::zhiyi::platform;

// Without a trailing '/'; empty when it cannot be made. Not cached, so it follows the overrides.
std::wstring diagnostic_log_directory() {
    const std::string user_dir = internal::user_data_dir_override();
    if (!user_dir.empty()) {
        const std::string logs = user_dir + "logs";
        return platform::create_directory(logs) ? platform::utf8_to_wide(logs) : std::wstring();
    }
    std::string logs = platform::directory(platform::Directory::kLogs);
    while (logs.size() > 1 && logs.back() == '/') logs.pop_back();
    return platform::utf8_to_wide(logs);
}

bool diagnostic_log_directory_is_packaged() { return false; }

} // namespace cxxime

#endif  // _WIN32
