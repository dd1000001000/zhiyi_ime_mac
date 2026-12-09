// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Where things are kept, and the one preference that cannot live in the data directory itself.
// All paths are UTF-8; directories end in '/'.
//
// Tests and tools must never touch the real user's data. Each directory is chosen by the first
// of: set_directory_override(), its environment variable, ZHIYI_HOME (standing in for the home
// directory, for everything below and for the preferences), the real home directory.
//
//   directory    variable              default
//   kUserData    ZHIYI_USER_DATA_DIR   ~/Library/Application Support/ZhiyiIME/
//   kLocalData   ZHIYI_LOCAL_DATA_DIR  ~/Library/Caches/ZhiyiIME/
//   kLogs        ZHIYI_LOG_DIR         ~/Library/Logs/ZhiyiIME/
//   kResources   ZHIYI_RESOURCE_DIR    <bundle>.app/Contents/Resources/, outside a bundle the
//                                      executable's directory (ZHIYI_HOME does not move it)
//   kTemporary   ZHIYI_TEMP_DIR        $TMPDIR
#ifndef ZHIYI_PATHS_H_
#define ZHIYI_PATHS_H_

#include <string>

namespace zhiyi {
namespace platform {

enum class Directory { kUserData, kLocalData, kLogs, kResources, kTemporary };

// The directory, created when missing (not kResources). Empty when it cannot be made.
std::string directory(Directory which);
// Where it is, whether or not it is there; creates nothing. Empty only when there is no home
// directory to put it in.
std::string directory_location(Directory which);
// Empty `path` removes the override.
void set_directory_override(Directory which, const std::string& path);

std::string home_directory();       // ZHIYI_HOME, $HOME or the account's; ends in '/'
std::string executable_path();      // resolved, no symbolic links
std::string executable_directory(); // ends in '/'
std::string process_name();         // the executable's file name

// Strings kept with CFPreferences (the registry values of the Windows version). With ZHIYI_HOME
// set they are files under ZHIYI_HOME/Library/Preferences/ instead, so a test never reads or
// changes the user's own settings.
// This domain is shared by both build channels and is not the bundle identifier.
inline constexpr char kPreferencesDomain[] = "com.zhiyi.inputmethod.shared";

// False when there is no such preference.
bool read_preference(const std::string& domain, const std::string& key, std::string* value);
// An empty value removes the preference. False when it could not be saved.
bool write_preference(const std::string& domain, const std::string& key, const std::string& value);

} // namespace platform
} // namespace zhiyi

#endif // ZHIYI_PATHS_H_
