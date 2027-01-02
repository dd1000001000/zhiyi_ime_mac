// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the input method's own code (find_installed of engine/src/uni_model.cc) finds of the advanced
// model, for Tests/UniOracleTests.swift.
//
//   uni-oracle <data folder> <llama-server> <0.5b|1.7b>
//
// Prints nothing when there is no model, else
//   uni v<N> <base file>
//   lora <id> <file> [<can>]...

#include <cxxime/data_path.h>
#include <cxxime/uni_model.h>
#include <zhiyi/unicode.h>

#include <cstdio>
#include <string>

int main(int argc, char** argv) {
    if (argc != 4) return 2;
    std::string folder = argv[1];
    if (folder.empty() || folder.back() != '/') folder += '/';
    cxxime::set_user_data_dir(folder);
    cxxime::uni::set_places_for_testing("", argv[2]);  // the folder is the product's, below the data folder

    cxxime::uni::InstalledModel model;
    if (!cxxime::uni::find_installed(std::string(argv[3]) == "1.7b", &model)) return 0;
    std::printf("uni v%u %s\n", model.version, zhiyi::platform::wide_to_utf8(model.base).c_str());
    for (const auto& lora : model.loras) {
        std::printf("lora %s %s", cxxime::uni::lora_id(lora.lora), zhiyi::platform::wide_to_utf8(lora.file).c_str());
        for (const std::string& can : lora.can) std::printf(" %s", can.c_str());
        std::printf("\n");
    }
    return 0;
}
