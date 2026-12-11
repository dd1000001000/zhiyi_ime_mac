// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// zhiyi-skin on macOS (skin_tool.h). The application ships it in Contents/Helpers, next to the
// settings program: run from there it works on that input method's data (the same skins folder,
// also after a data folder move), its packaged skins and its control socket, all named by the
// Info.plist of the application around it. Options say otherwise:
//   --data-dir <dir>   the packaged data (themes.json, skins/)
//   --user-data <dir>  the user data folder (the skins are in its skins/)
//   --channel <name>   the control channel ("dev" or "release"), --socket <path> its socket

#include <cstdio>
#include <string>
#include <vector>

#include <cxxime/problem_log.h>

#include "control_socket_posix.h"
#include "mac_helper_application.h"
#include "skin_tool.h"

int main(int argc, char** argv) {
    cxxime::disable_problem_log();  // the tool's problems are not the input method's
    std::vector<std::string> args;
    std::string data_dir, user_dir, channel, socket;
    for (int i = 1; i < argc; ++i) {
        const std::string arg = argv[i];
        std::string* value = arg == "--data-dir"    ? &data_dir
                             : arg == "--user-data" ? &user_dir
                             : arg == "--channel"   ? &channel
                             : arg == "--socket"    ? &socket
                                                    : nullptr;
        if (!value) {
            args.push_back(arg);
        } else if (i + 1 >= argc || !*argv[i + 1]) {
            std::fprintf(stderr, "错误 / error: %s needs a value\n", arg.c_str());
            return cxxime::skin_tool::kExitError;
        } else {
            *value = argv[++i];
        }
    }

    const cxxime::mac_helper::Application application = cxxime::mac_helper::read_application();
    cxxime::mac_helper::set_directories(application, data_dir, user_dir);
    if (channel.empty()) channel = application.channel;

    cxxime::skin_tool::Environment environment;
    environment.out = [](const std::string& text) { std::fwrite(text.data(), 1, text.size(), stdout); };
    environment.err = [](const std::string& text) { std::fwrite(text.data(), 1, text.size(), stderr); };
    environment.socket_path = !socket.empty()    ? socket
                              : !channel.empty() ? cxxime::control_socket_path(channel)
                                                 : std::string();
    return cxxime::skin_tool::run(args, environment);
}
