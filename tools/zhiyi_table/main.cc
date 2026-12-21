// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// zhiyi-table on macOS (table_tool.h). The application ships it in Contents/Helpers, next to the
// settings program: run from there it works on that input method's data (its dictionary manifest,
// the user data folder, also after a data folder move), named by the Info.plist of the application
// around it. Options say otherwise:
//   --data-dir <dir>   the packaged data (the dictionary manifest and the built-in tables)
//   --user-data <dir>  the user data folder (tables/ goes under it)
//   --cache-dir <dir>  the compiled tables (default: <local data>/tables)
//   --trash-dir <dir>  what would go to the Trash is moved into this folder instead (tests)

#include <cstdio>
#include <filesystem>
#include <string>
#include <system_error>
#include <vector>

#include <cxxime/problem_log.h>

#include "mac_helper_application.h"
#include "table_tool.h"

int main(int argc, char** argv) {
    cxxime::disable_problem_log();  // the tool's problems are not the input method's
    std::vector<std::string> args;
    std::string data_dir, user_dir, cache_dir, trash_dir;
    for (int i = 1; i < argc; ++i) {
        const std::string arg = argv[i];
        std::string* value = arg == "--data-dir"    ? &data_dir
                             : arg == "--user-data" ? &user_dir
                             : arg == "--cache-dir" ? &cache_dir
                             : arg == "--trash-dir" ? &trash_dir
                                                    : nullptr;
        if (!value) {
            args.push_back(arg);
        } else if (i + 1 >= argc || !*argv[i + 1]) {
            std::fprintf(stderr, "error: %s needs a value\n", arg.c_str());
            return cxxime::table_tool::kExitUsage;
        } else {
            *value = argv[++i];
        }
    }
    cxxime::mac_helper::set_directories(cxxime::mac_helper::read_application(), data_dir, user_dir);

    cxxime::table_tool::Environment environment;
    environment.out = [](const std::string& text) { std::fwrite(text.data(), 1, text.size(), stdout); };
    environment.err = [](const std::string& text) { std::fwrite(text.data(), 1, text.size(), stderr); };
    environment.cache_dir = cache_dir;
    if (!trash_dir.empty()) {
        environment.trash = [trash_dir](const std::string& path) {
            namespace fs = std::filesystem;
            std::error_code error;
            const fs::path from(path);
            fs::path to = fs::path(trash_dir) / from.filename();
            for (int n = 2; fs::exists(to, error); ++n) to = fs::path(trash_dir) / (from.filename().string() + " " + std::to_string(n));
            fs::rename(from, to, error);
            return !error;
        };
    }
    return cxxime::table_tool::run(args, environment);
}
