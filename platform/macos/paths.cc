// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include <zhiyi/paths.h>

#include <CoreFoundation/CoreFoundation.h>
#include <mach-o/dyld.h>
#include <pwd.h>
#include <unistd.h>

#include <climits>
#include <cstdlib>
#include <mutex>
#include <vector>

#include <zhiyi/file.h>

namespace zhiyi {
namespace platform {

namespace {

constexpr char kAppDirectory[] = "ZhiyiIME";
constexpr int kDirectoryCount = 5;

std::mutex g_override_mutex;
std::string g_overrides[kDirectoryCount];

std::string environment(const char* name) {
    const char* value = std::getenv(name);
    return value ? value : "";
}

std::string with_slash(std::string path) {
    if (!path.empty() && path.back() != '/') path += '/';
    return path;
}

const char* variable_of(Directory which) {
    switch (which) {
    case Directory::kUserData:
        return "ZHIYI_USER_DATA_DIR";
    case Directory::kLocalData:
        return "ZHIYI_LOCAL_DATA_DIR";
    case Directory::kLogs:
        return "ZHIYI_LOG_DIR";
    case Directory::kResources:
        return "ZHIYI_RESOURCE_DIR";
    case Directory::kTemporary:
        return "ZHIYI_TEMP_DIR";
    }
    return "";
}

std::string resource_directory() {
    const std::string executable = executable_directory();
    const std::string tail = ".app/Contents/MacOS/";
    if (executable.size() > tail.size() &&
        executable.compare(executable.size() - tail.size(), tail.size(), tail) == 0) {
        return executable.substr(0, executable.size() - std::string("MacOS/").size()) +
               "Resources/";
    }
    return executable;
}

std::string default_directory(Directory which) {
    if (which == Directory::kResources) return resource_directory();
    if (which == Directory::kTemporary) {
        const std::string temporary = environment("TMPDIR");
        return with_slash(temporary.empty() ? "/tmp" : temporary);
    }
    const std::string home = home_directory();
    if (home.empty()) return {};
    const char* parent = which == Directory::kUserData    ? "Library/Application Support/"
                         : which == Directory::kLocalData ? "Library/Caches/"
                                                          : "Library/Logs/";
    return home + parent + kAppDirectory + "/";
}

struct CfString {
    explicit CfString(const std::string& text)
        : value(CFStringCreateWithBytes(
              kCFAllocatorDefault, reinterpret_cast<const UInt8*>(text.data()),
              static_cast<CFIndex>(text.size()), kCFStringEncodingUTF8, false)) {}
    ~CfString() {
        if (value) CFRelease(value);
    }
    CfString(const CfString&) = delete;
    CfString& operator=(const CfString&) = delete;
    CFStringRef value;
};

bool to_utf8(CFStringRef string, std::string* out) {
    const CFRange all = CFRangeMake(0, CFStringGetLength(string));
    CFIndex needed = 0;
    CFStringGetBytes(string, all, kCFStringEncodingUTF8, 0, false, nullptr, 0, &needed);
    out->resize(static_cast<std::size_t>(needed));
    return CFStringGetBytes(string, all, kCFStringEncodingUTF8, 0, false,
                            reinterpret_cast<UInt8*>(&(*out)[0]), needed, nullptr) == all.length;
}

// The file standing in for a preference under ZHIYI_HOME; empty when ZHIYI_HOME is not set.
std::string test_preference_directory() {
    const std::string home = environment("ZHIYI_HOME");
    return home.empty() ? std::string() : with_slash(home) + "Library/Preferences/";
}

} // namespace

std::string home_directory() {
    std::string home = environment("ZHIYI_HOME");
    if (home.empty()) home = environment("HOME");
    if (home.empty()) {
        passwd entry = {};
        passwd* found = nullptr;
        std::vector<char> buffer(16384);
        if (getpwuid_r(getuid(), &entry, buffer.data(), buffer.size(), &found) == 0 && found &&
            found->pw_dir) {
            home = found->pw_dir;
        }
    }
    return with_slash(home);
}

std::string executable_path() {
    uint32_t size = 0;
    _NSGetExecutablePath(nullptr, &size);
    std::vector<char> buffer(size + 1, '\0');
    if (_NSGetExecutablePath(buffer.data(), &size) != 0) return {};
    char resolved[PATH_MAX] = {};
    return realpath(buffer.data(), resolved) ? std::string(resolved) : std::string(buffer.data());
}

std::string executable_directory() {
    const std::string path = executable_path();
    const std::size_t slash = path.find_last_of('/');
    return slash == std::string::npos ? std::string() : path.substr(0, slash + 1);
}

std::string process_name() {
    const std::string path = executable_path();
    return path.substr(path.find_last_of('/') + 1);
}

void set_directory_override(Directory which, const std::string& path) {
    std::lock_guard<std::mutex> lock(g_override_mutex);
    g_overrides[static_cast<int>(which)] = with_slash(path);
}

std::string directory_location(Directory which) {
    std::string path;
    {
        std::lock_guard<std::mutex> lock(g_override_mutex);
        path = g_overrides[static_cast<int>(which)];
    }
    if (path.empty()) path = with_slash(environment(variable_of(which)));
    if (path.empty()) path = default_directory(which);
    return path;
}

std::string directory(Directory which) {
    const std::string path = directory_location(which);
    if (path.empty() || which == Directory::kResources) return path;
    return create_directories(path.substr(0, path.size() - 1)) || path == "/" ? path
                                                                              : std::string();
}

bool read_preference(const std::string& domain, const std::string& key, std::string* value) {
    value->clear();
    const std::string test_directory = test_preference_directory();
    if (!test_directory.empty()) {
        return read_file(test_directory + domain + "." + key, 1 << 20, value) && !value->empty();
    }
    const CfString domain_string(domain);
    const CfString key_string(key);
    if (!domain_string.value || !key_string.value) return false;
    CFPropertyListRef stored = CFPreferencesCopyAppValue(key_string.value, domain_string.value);
    if (!stored) return false;
    const bool found = CFGetTypeID(stored) == CFStringGetTypeID() &&
                       to_utf8(static_cast<CFStringRef>(stored), value) && !value->empty();
    CFRelease(stored);
    if (!found) value->clear();
    return found;
}

bool write_preference(const std::string& domain, const std::string& key, const std::string& value) {
    const std::string test_directory = test_preference_directory();
    if (!test_directory.empty()) {
        const std::string path = test_directory + domain + "." + key;
        if (value.empty()) return !file_exists(path) || unlink(path.c_str()) == 0;
        return create_directories(test_directory.substr(0, test_directory.size() - 1)) &&
               write_file_atomically(path, value);
    }
    const CfString domain_string(domain);
    const CfString key_string(key);
    const CfString value_string(value);
    if (!domain_string.value || !key_string.value || !value_string.value) return false;
    CFPreferencesSetAppValue(key_string.value, value.empty() ? nullptr : value_string.value,
                             domain_string.value);
    return CFPreferencesAppSynchronize(domain_string.value);
}

} // namespace platform
} // namespace zhiyi
