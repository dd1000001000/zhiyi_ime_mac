// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// macOS: what a command line tool shipped in the input method's application (Contents/Helpers:
// zhiyi-skin, zhiyi-scheme) learns from the application around it, so that run from there it works
// on that input method's data. For main_mac.cc files: include once, link CoreFoundation.
#ifndef CXXIME_MAC_HELPER_APPLICATION_H_
#define CXXIME_MAC_HELPER_APPLICATION_H_

#include <CoreFoundation/CoreFoundation.h>
#include <unistd.h>

#include <cstdlib>
#include <string>

#include <cxxime/data_path.h>
#include <zhiyi/file.h>
#include <zhiyi/paths.h>

namespace cxxime {
namespace mac_helper {

// What the application around the tool says about itself; all empty outside an application.
struct Application {
    std::string folder;  // "<...>.app/"
    std::string bundle_id, support_dir, data_subdir, channel;
};

inline std::string utf8_of(CFTypeRef value) {
    if (!value || CFGetTypeID(value) != CFStringGetTypeID()) return {};
    const CFStringRef text = static_cast<CFStringRef>(value);
    char buffer[1024] = {};
    return CFStringGetCString(text, buffer, sizeof(buffer), kCFStringEncodingUTF8) ? std::string(buffer)
                                                                                 : std::string();
}

// A name that is one path component.
inline std::string component(const std::string& name) {
    return name.empty() || name == "." || name == ".." || name.find('/') != std::string::npos ? std::string()
                                                                                            : name;
}

inline Application read_application() {
    namespace platform = ::zhiyi::platform;
    Application result;
    const std::string executable = platform::executable_directory();
    for (const char* tail : {".app/Contents/Helpers/", ".app/Contents/MacOS/"}) {
        const std::string end = tail;
        if (executable.size() > end.size() &&
            executable.compare(executable.size() - end.size(), end.size(), end) == 0) {
            result.folder = executable.substr(0, executable.size() - end.size()) + ".app/";
        }
    }
    std::string bytes;
    if (result.folder.empty() ||
        !platform::read_file(result.folder + "Contents/Info.plist", 1 << 20, &bytes)) {
        return result;
    }
    const CFDataRef data = CFDataCreate(kCFAllocatorDefault, reinterpret_cast<const UInt8*>(bytes.data()),
                                        static_cast<CFIndex>(bytes.size()));
    if (!data) return result;
    const CFPropertyListRef list =
        CFPropertyListCreateWithData(kCFAllocatorDefault, data, kCFPropertyListImmutable, nullptr, nullptr);
    CFRelease(data);
    if (!list) return result;
    if (CFGetTypeID(list) == CFDictionaryGetTypeID()) {
        const CFDictionaryRef info = static_cast<CFDictionaryRef>(list);
        result.bundle_id = utf8_of(CFDictionaryGetValue(info, CFSTR("CFBundleIdentifier")));
        result.support_dir = component(utf8_of(CFDictionaryGetValue(info, CFSTR("ZhiyiAppSupportDir"))));
        result.data_subdir = component(utf8_of(CFDictionaryGetValue(info, CFSTR("ZhiyiDataSubdir"))));
        result.channel = utf8_of(CFDictionaryGetValue(info, CFSTR("ZhiyiControlChannel")));
    }
    CFRelease(list);
    return result;
}

// The input method's user data folder, as +[ZYBService defaultUserDataDirectoryNamed:] finds it
// (mac/bridge/ZYBDataMove.h): the folder its pointer preference names when that can be written,
// else ~/Library/Application Support/<name>/.
inline std::string user_data_folder(const Application& application) {
    namespace platform = ::zhiyi::platform;
    if (application.support_dir.empty() || application.bundle_id.empty()) return {};
    std::string pointed;
    if (platform::read_preference(application.bundle_id, "UserDataFolder." + application.support_dir, &pointed) &&
        !pointed.empty() && pointed.front() == '/' && platform::directory_exists(pointed) &&
        access(pointed.c_str(), W_OK | X_OK) == 0) {
        return pointed;
    }
    const std::string home = platform::home_directory();
    if (home.empty() || home == "/") return {};
    return home + "Library/Application Support/" + application.support_dir;
}

// Where the tool's data is: what `data_dir` and `user_dir` name (the options), else what the
// application around it has. A directory variable names the user folder outright (zhiyi/paths.h).
inline void set_directories(const Application& application, std::string data_dir, std::string user_dir) {
    if (data_dir.empty() && !application.folder.empty() && !application.data_subdir.empty()) {
        data_dir = application.folder + "Contents/Resources/" + application.data_subdir;
    }
    if (!data_dir.empty()) cxxime::set_data_dir(data_dir);
    const char* variable = std::getenv("ZHIYI_USER_DATA_DIR");
    if (user_dir.empty() && !(variable && *variable)) user_dir = user_data_folder(application);
    if (!user_dir.empty()) cxxime::set_user_data_dir(user_dir);
}

}  // namespace mac_helper
}  // namespace cxxime

#endif  // CXXIME_MAC_HELPER_APPLICATION_H_
