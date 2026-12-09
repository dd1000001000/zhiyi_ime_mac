// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the input method's own code finds in a data folder, for Tests/PackOracleTests.swift: the
// engine's glossary reader (engine/src/glossary.cc), voice_files.cc and machine_translation.cc, as
// they are, given the data folder the way mac/bridge gives it (cxxime::set_user_data_dir).
//
//   pack-oracle <data folder> <llama-server> [<source> <target> <text>]...
//
// Prints one line per thing found:
//   glossary <id> v<N> entries <n>
//   translator v<N> model <path> prompt <p> name <name>
//   voice <sensevoice|qwen3-asr> v<N> <folder>
//   gloss <source> <target> <text> = <first translation>
//
//   pack-oracle --lookup <pack file>
//
// What cxxime::Glossary finds in one file, for the preview's reader. The queries come on standard
// input, a line with the text and a line with the syllables each (arguments would arrive in another
// Unicode form). "closed" when it does not open the file, else "open <source> <target>" and one
// line per query, "<pos>:<translation in hex>" per
// sense, separated by spaces ("-": nothing).

#include <cxxime/data_path.h>
#include <cxxime/glossary.h>
#include <cxxime/machine_translation.h>
#include <cxxime/voice_files.h>
#include <zhiyi/unicode.h>

#include <cstdio>
#include <iostream>
#include <string>

namespace {

int lookup(const char* path) {
    cxxime::Glossary glossary;
    if (!glossary.open(path)) {
        std::puts("closed");
        return 0;
    }
    std::printf("open %s %s\n", glossary.header().source.c_str(), glossary.header().target.c_str());
    std::string text, syllables;
    while (std::getline(std::cin, text) && std::getline(std::cin, syllables)) {
        const auto senses = glossary.lookup(text, syllables);
        std::string line;
        for (const auto& sense : senses) {
            if (!line.empty()) line += ' ';
            line += std::to_string(static_cast<int>(sense.pos)) + ':';
            for (const unsigned char byte : sense.text) {
                line += "0123456789abcdef"[byte >> 4];
                line += "0123456789abcdef"[byte & 15];
            }
        }
        std::puts(line.empty() ? "-" : line.c_str());
    }
    return 0;
}

} // namespace

int main(int argc, char** argv) {
    if (argc < 3) return 2;
    if (std::string(argv[1]) == "--lookup") return lookup(argv[2]);
    std::string folder = argv[1];
    if (folder.empty() || folder.back() != '/') folder += '/';
    cxxime::set_user_data_dir(folder);

    for (const std::string source : {"zh", "en"}) {
        for (const std::string& target : cxxime::glossary_targets(source)) {
            cxxime::GlossaryHeader header;
            if (cxxime::Glossary::read_header(cxxime::glossary_pack_path(source, target), &header) &&
                header.source == source && header.target == target) {
                std::printf("glossary %s v%u entries %u\n", cxxime::glossary_pack_id(source, target).c_str(),
                            header.content_version, header.entry_count);
            }
        }
    }

    cxxime::mt::Runtime runtime;
    runtime.server_program = argv[2];
    cxxime::mt::InstalledModel model;
    if (cxxime::mt::find_installed(runtime, &model)) {
        std::printf("translator v%u model %s prompt %s name %s\n", model.version, model.model.c_str(),
                    model.prompt.c_str(), model.name.c_str());
    }

    for (const auto kind : {cxxime::voice::VoiceModel::kSenseVoice, cxxime::voice::VoiceModel::kQwen}) {
        cxxime::voice::InstalledModel found;
        if (cxxime::voice::find_installed(kind, &found)) {
            std::printf("voice %s v%u %s\n", cxxime::voice::voice_model_name(kind), found.version,
                        zhiyi::platform::wide_to_utf8(found.dir).c_str());
        }
    }

    for (int i = 3; i + 2 < argc; i += 3) {
        const auto senses = cxxime::glossary_store().lookup(argv[i], argv[i + 1], argv[i + 2], {});
        std::printf("gloss %s %s %s = %s\n", argv[i], argv[i + 1], argv[i + 2],
                    senses.empty() ? "" : senses[0].text.c_str());
    }
    return 0;
}
