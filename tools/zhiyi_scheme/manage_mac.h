// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// zhiyi-scheme on macOS, the scheme manager: the imported and built-in input-scheme packs of the
// user, for the settings program (mac/settings) and the command line. The work is the Windows
// settings program's own (settings/scheme_manager.h, scheme_choices.h); this is its command line.
// Every command prints one JSON object on standard output.
#ifndef CXXIME_TOOLS_SCHEME_MANAGE_MAC_H_
#define CXXIME_TOOLS_SCHEME_MANAGE_MAC_H_

#include <functional>
#include <string>
#include <vector>

namespace cxxime {
namespace scheme_tool {

inline constexpr int kExitDone = 0;
inline constexpr int kExitRefused = 1;  // the JSON says why
inline constexpr int kExitUsage = 2;    // nothing on standard output

struct Environment {
    std::function<void(const std::string&)> out, err;
    // A replaced or removed pack's folder (UTF-8); empty: the user's Trash. Tests inject.
    std::function<bool(const std::string&)> trash;
};

// list, import, export, remove, check, view.
bool is_management_command(const std::string& word);

// `args`: the command and its words and options. The data folders (cxxime::data_path,
// user_data_path) are the caller's to set.
int manage(const std::vector<std::string>& args, const Environment& environment);

// The commands' lines for the usage text.
extern const char kManagementUsage[];

}  // namespace scheme_tool
}  // namespace cxxime

#endif  // CXXIME_TOOLS_SCHEME_MANAGE_MAC_H_
