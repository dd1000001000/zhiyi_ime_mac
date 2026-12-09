// Copyright (c) 2026 CxxIME Contributors. Apache License 2.0.

#include <cxxime/data_path.h>
#include <mutex>

#ifdef _WIN32

#include <windows.h>
#include <shlobj.h>

namespace cxxime {

// Protects data_dir_override from concurrent read/write.
// set_data_dir() is called once at startup, but data_dir() may be called
// from any thread (TSF DLL loaded in multiple processes).
static std::mutex g_override_mutex;
static std::string g_data_dir_override;
static std::string g_user_data_dir_override;
static HMODULE g_module_handle = nullptr;

void set_module_handle(HMODULE hModule) {
    std::lock_guard<std::mutex> lock(g_override_mutex);
    g_module_handle = hModule;
}

void set_data_dir(const std::string& dir) {
    std::lock_guard<std::mutex> lock(g_override_mutex);
    g_data_dir_override = dir;
    if (!dir.empty() && dir.back() != '\\') {
        g_data_dir_override += '\\';
    }
}

void set_user_data_dir(const std::string& dir) {
    std::lock_guard<std::mutex> lock(g_override_mutex);
    g_user_data_dir_override = dir;
    if (!dir.empty() && dir.back() != '\\') {
        g_user_data_dir_override += '\\';
    }
}

std::string data_dir() {
    {
        std::lock_guard<std::mutex> lock(g_override_mutex);
        if (!g_data_dir_override.empty()) return g_data_dir_override;
    }

#ifdef CXXIME_DATA_DIR
    return CXXIME_DATA_DIR;
#else
    // Production: <dll_dir>\data\ (magic static — thread-safe init)
    static std::string cached;
    if (cached.empty()) {
        HMODULE mod = nullptr;
        {
            std::lock_guard<std::mutex> lock(g_override_mutex);
            mod = g_module_handle;
        }
        wchar_t modPath[MAX_PATH];
        if (GetModuleFileNameW(mod, modPath, MAX_PATH)) {
            std::wstring dataDir(modPath);
            dataDir.erase(dataDir.rfind(L'\\') + 1);
            dataDir += L"data\\";
            int len =
                WideCharToMultiByte(CP_UTF8, 0, dataDir.c_str(), -1, nullptr, 0, nullptr, nullptr);
            if (len > 1) {
                cached.resize(len - 1);
                WideCharToMultiByte(CP_UTF8, 0, dataDir.c_str(), -1, &cached[0], len, nullptr,
                                    nullptr);
            }
        }
    }
    return cached;
#endif
}

std::string data_path(const char* filename) { return data_dir() + filename; }

namespace {

constexpr wchar_t kRegistryValue[] = L"DataDirectory";
const wchar_t* g_registry_key = L"Software\\ZhiyiIME";

std::string to_utf8(const std::wstring& text) {
    if (text.empty()) return {};
    const int len = WideCharToMultiByte(CP_UTF8, 0, text.c_str(), static_cast<int>(text.size()),
                                        nullptr, 0, nullptr, nullptr);
    std::string out(static_cast<size_t>(len > 0 ? len : 0), '\0');
    if (len > 0) {
        WideCharToMultiByte(CP_UTF8, 0, text.c_str(), static_cast<int>(text.size()), &out[0], len,
                            nullptr, nullptr);
    }
    return out;
}

std::wstring to_wide(const std::string& text) {
    if (text.empty()) return {};
    const int len = MultiByteToWideChar(CP_UTF8, 0, text.c_str(), static_cast<int>(text.size()),
                                        nullptr, 0);
    std::wstring out(static_cast<size_t>(len > 0 ? len : 0), L'\0');
    if (len > 0) {
        MultiByteToWideChar(CP_UTF8, 0, text.c_str(), static_cast<int>(text.size()), &out[0], len);
    }
    return out;
}

std::wstring known_folder(int csidl, const wchar_t* tail) {
    wchar_t buf[MAX_PATH] = {};
    if (FAILED(SHGetFolderPathW(nullptr, csidl, nullptr, 0, buf))) return {};
    return std::wstring(buf) + tail;
}

bool is_directory(const std::wstring& path) {
    const DWORD attributes = GetFileAttributesW(path.c_str());
    return attributes != INVALID_FILE_ATTRIBUTES && (attributes & FILE_ATTRIBUTE_DIRECTORY);
}

std::wstring chosen_folder_wide() {
    wchar_t buf[MAX_PATH * 2] = {};
    DWORD size = sizeof(buf) - sizeof(wchar_t);
    if (RegGetValueW(HKEY_CURRENT_USER, g_registry_key, kRegistryValue, RRF_RT_REG_SZ, nullptr, buf,
                     &size) != ERROR_SUCCESS) {
        return {};
    }
    std::wstring folder(buf);
    while (folder.size() > 3 && (folder.back() == L'\\' || folder.back() == L'/')) folder.pop_back();
    return folder;
}

// <chosen folder>\zhiyi\ when the folder exists (and the zhiyi folder can be made), else empty.
std::wstring chosen_data_root() {
    const std::wstring folder = chosen_folder_wide();
    if (folder.empty() || !is_directory(folder)) return {};
    std::wstring root = folder;
    if (root.back() != L'\\') root += L'\\';
    root += L"zhiyi\\";
    CreateDirectoryW(root.c_str(), nullptr);
    return is_directory(root) ? root : std::wstring();
}

std::string ensure_dir(const std::wstring& dir) {
    if (dir.empty()) return {};
    CreateDirectoryW(dir.c_str(), nullptr);
    return to_utf8(dir);
}

}  // namespace

std::string chosen_data_folder() { return to_utf8(chosen_folder_wide()); }

bool set_chosen_data_folder(const std::string& folder) {
    if (folder.empty()) {
        const LSTATUS status = RegDeleteKeyValueW(HKEY_CURRENT_USER, g_registry_key, kRegistryValue);
        return status == ERROR_SUCCESS || status == ERROR_FILE_NOT_FOUND;
    }
    const std::wstring value = to_wide(folder);
    return RegSetKeyValueW(HKEY_CURRENT_USER, g_registry_key, kRegistryValue, REG_SZ, value.c_str(),
                           static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t))) == ERROR_SUCCESS;
}

bool chosen_data_folder_unavailable() {
    return !chosen_folder_wide().empty() && chosen_data_root().empty();
}

void set_data_folder_registry_key_for_test(const wchar_t* key) { g_registry_key = key; }

std::string default_user_data_dir() { return ensure_dir(known_folder(CSIDL_PROFILE, L"\\zhiyi\\")); }

std::string default_local_data_dir() {
    return ensure_dir(known_folder(CSIDL_LOCAL_APPDATA, L"\\zhiyi\\"));
}

std::string user_data_dir() {
    {
        std::lock_guard<std::mutex> lock(g_override_mutex);
        if (!g_user_data_dir_override.empty()) {
            return g_user_data_dir_override;
        }
    }
    const std::wstring root = chosen_data_root();
    return root.empty() ? default_user_data_dir() : to_utf8(root);
}

std::string local_data_dir() {
    {
        std::lock_guard<std::mutex> lock(g_override_mutex);
        if (!g_user_data_dir_override.empty()) {
            return ensure_dir(to_wide(g_user_data_dir_override) + L"local\\");
        }
    }
    const std::wstring root = chosen_data_root();
    return root.empty() ? default_local_data_dir() : ensure_dir(root + L"local\\");
}

std::string local_data_path(const char* filename) { return local_data_dir() + filename; }

std::string user_data_path(const char* filename) { return user_data_dir() + filename; }

} // namespace cxxime

#else  // !_WIN32

// macOS: the same rules with UTF-8 paths and '/'. The read-only data is in the bundle's
// Resources, user data in Application Support, caches in Caches (zhiyi/paths.h), and the chosen
// data folder is a preference instead of a registry value.

#include <cstdlib>

#include <zhiyi/file.h>
#include <zhiyi/paths.h>
#include <zhiyi/unicode.h>

#include "data_path_internal.h"

namespace cxxime {

namespace platform = ::zhiyi::platform;

namespace {

constexpr char kPreferenceKey[] = "DataDirectory";

// Protects the three strings below.
std::mutex g_override_mutex;
std::string g_data_dir_override;
std::string g_user_data_dir_override;
std::string g_preference_domain = platform::kPreferencesDomain;

std::string with_slash(const std::string& dir) {
    if (dir.empty() || dir.back() == '/') return dir;
    return dir + '/';
}

std::string preference_domain() {
    std::lock_guard<std::mutex> lock(g_override_mutex);
    return g_preference_domain;
}

// `dir` ends in '/'. Returned whether or not it could be made, as on Windows.
std::string ensure_dir(const std::string& dir) {
    if (dir.empty()) return {};
    platform::create_directory(dir.substr(0, dir.size() - 1));
    return dir;
}

// Made when missing, and returned whether or not that worked, as on Windows: later reads and
// writes then fail at that place instead of taking a bare file name in the working directory.
std::string made_directory(platform::Directory which) {
    platform::directory(which);
    return platform::directory_location(which);
}

// <chosen folder>/zhiyi/ when the folder exists (and the zhiyi folder can be made), else empty.
std::string chosen_data_root() {
    const std::string folder = chosen_data_folder();
    // A relative path would depend on the working directory.
    if (folder.empty() || folder.front() != '/' || !platform::directory_exists(folder)) return {};
    const std::string root = with_slash(folder) + "zhiyi";
    platform::create_directory(root);
    return platform::directory_exists(root) ? root + '/' : std::string();
}

// The chosen root in effect. A directory variable (zhiyi/paths.h) names its place outright, so
// tests and tools that set it are never sent to the folder in the preferences.
std::string active_data_root(const char* directory_variable) {
    const char* value = std::getenv(directory_variable);
    if (value && *value) return {};
    return chosen_data_root();
}

}  // namespace

namespace internal {

std::string user_data_dir_override() {
    std::lock_guard<std::mutex> lock(g_override_mutex);
    return g_user_data_dir_override;
}

}  // namespace internal

void set_data_dir(const std::string& dir) {
    std::lock_guard<std::mutex> lock(g_override_mutex);
    g_data_dir_override = with_slash(dir);
}

void set_user_data_dir(const std::string& dir) {
    std::lock_guard<std::mutex> lock(g_override_mutex);
    g_user_data_dir_override = with_slash(dir);
}

std::string data_dir() {
    {
        std::lock_guard<std::mutex> lock(g_override_mutex);
        if (!g_data_dir_override.empty()) return g_data_dir_override;
    }

#ifdef CXXIME_DATA_DIR
    return CXXIME_DATA_DIR;
#else
    // Production: <bundle>.app/Contents/Resources/data/, outside a bundle <exe_dir>/data/.
    const std::string resources = platform::directory(platform::Directory::kResources);
    return resources.empty() ? std::string() : resources + "data/";
#endif
}

std::string data_path(const char* filename) { return data_dir() + filename; }

std::string chosen_data_folder() {
    std::string folder;
    if (!platform::read_preference(preference_domain(), kPreferenceKey, &folder)) return {};
    while (folder.size() > 1 && folder.back() == '/') folder.pop_back();
    return folder;
}

bool set_chosen_data_folder(const std::string& folder) {
    return platform::write_preference(preference_domain(), kPreferenceKey, folder);
}

bool chosen_data_folder_unavailable() {
    return !chosen_data_folder().empty() && chosen_data_root().empty();
}

// The "key" names a preferences domain here; separators become '.' so it stays one name.
void set_data_folder_registry_key_for_test(const wchar_t* key) {
    std::string domain = key ? platform::wide_to_utf8(key) : std::string();
    for (char& ch : domain) {
        if (ch == '\\' || ch == '/') ch = '.';
    }
    std::lock_guard<std::mutex> lock(g_override_mutex);
    g_preference_domain = domain.empty() ? std::string(platform::kPreferencesDomain) : domain;
}

std::string default_user_data_dir() { return made_directory(platform::Directory::kUserData); }

std::string default_local_data_dir() { return made_directory(platform::Directory::kLocalData); }

std::string user_data_dir() {
    const std::string override_dir = internal::user_data_dir_override();
    if (!override_dir.empty()) return override_dir;
    const std::string root = active_data_root("ZHIYI_USER_DATA_DIR");
    return root.empty() ? default_user_data_dir() : root;
}

std::string local_data_dir() {
    const std::string override_dir = internal::user_data_dir_override();
    if (!override_dir.empty()) return ensure_dir(override_dir + "local/");
    // Setting only the user data variable also keeps the caches out of the chosen folder.
    const char* user = std::getenv("ZHIYI_USER_DATA_DIR");
    const std::string root =
        user && *user ? std::string() : active_data_root("ZHIYI_LOCAL_DATA_DIR");
    return root.empty() ? default_local_data_dir() : ensure_dir(root + "local/");
}

std::string local_data_path(const char* filename) { return local_data_dir() + filename; }

std::string user_data_path(const char* filename) { return user_data_dir() + filename; }

} // namespace cxxime

#endif  // _WIN32
