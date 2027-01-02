// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the engine and the input method's settings store, as they are, make of custom punctuation,
// for Tests/PunctuationOracleTests.swift to compare the settings program with.
//
//   punctuation-oracle load <data-dir> <inputs> <outputs>
//       each input is a user settings file (JSON): loaded over <data-dir>/default.json
//       (engine/src/config.cc) and applied to <data-dir>/punctuation.json (punctuation.cc).
//   punctuation-oracle store <data-dir> <user-file> <inputs> <outputs>
//       ConfigStore (server/src/config_store.cc) over <user-file>; each input is a merge patch,
//       applied and written to the file as the input method does.
//
// Both files are records of a 32-bit little-endian length and that many bytes. Each output is
// {"ok":false} or {"ok":true,"keys":<punctuation.keys of the runtime snapshot>,
// "half":{key:[kind,text...]},"full":{...},"join":"<keys, sorted>", "langs":{...}}: "half", "full"
// and "join" are Simplified's table; "langs" has each language's ("zh_hans", "zh_hant", "en"):
// {"keys":<its list in the snapshot>,"half","full","join"} of language_punctuation, and for
// "zh_hant" also "corner" and "curly": its table after that preset (apply_hant_punctuation_preset).

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <memory>
#include <string>
#include <vector>

#include <json.hpp>

#include <cxxime/config.h>
#include <cxxime/input_methods.h>
#include <cxxime/problem_log.h>
#include <cxxime/punctuation.h>
#include <cxxime/uni_model.h>

#include "config_store.h"

// The store logs its failures into the diagnostics folder of the user: not from a test.
namespace cxxime {
void log_problem(const char*, const std::string&) {}
std::string windows_error_text(unsigned long code) { return std::to_string(code); }
// The store asks whether 改错 has a model, for its key alone (1.9.5): nothing of the punctuation.
bool uni::correct_ready(const Config&) { return true; }
}  // namespace cxxime

namespace {

bool read_record(std::FILE* in, std::string* out) {
    unsigned char head[4];
    if (std::fread(head, 1, 4, in) != 4) return false;
    const std::uint32_t size = head[0] | head[1] << 8 | head[2] << 16 |
                               static_cast<std::uint32_t>(head[3]) << 24;
    out->resize(size);
    return size == 0 || std::fread(&(*out)[0], 1, size, in) == size;
}

void write_record(std::FILE* out, const std::string& bytes) {
    const auto size = static_cast<std::uint32_t>(bytes.size());
    for (int shift = 0; shift < 32; shift += 8) std::fputc((size >> shift) & 0xFF, out);
    std::fwrite(bytes.data(), 1, bytes.size(), out);
}

nlohmann::json entry_json(const cxxime::PunctEntry& entry) {
    nlohmann::json out = nlohmann::json::array();
    if (entry.type == cxxime::PunctType::COMMIT) {
        out = {"commit", entry.commit};
    } else {
        const bool pair = entry.type == cxxime::PunctType::PAIR;
        out.push_back(pair ? "pair" : "alternatives");
        for (const auto& text : pair ? entry.pair : entry.alternatives) out.push_back(text);
    }
    return out;
}

std::string describe(const cxxime::Config& config, const std::string& data_dir) {
    const auto defaults = cxxime::load_punctuation_file(data_dir + "/punctuation.json");
    if (!defaults) return R"({"ok":false})";
    const cxxime::PunctMapping table =
        cxxime::apply_punctuation_config(*defaults, config.punctuation);
    nlohmann::json out;
    out["ok"] = true;
    out["keys"] = nlohmann::json::parse(config.to_runtime_json())["punctuation"]["keys"];
    for (const auto& [key, entry] : table.half_shape) out["half"][key] = entry_json(entry);
    for (const auto& [key, entry] : table.full_shape) out["full"][key] = entry_json(entry);
    std::string join = table.join_code;
    std::sort(join.begin(), join.end());
    out["join"] = join;
    const nlohmann::json snapshot = nlohmann::json::parse(config.to_runtime_json())["punctuation"];
    const auto table_json = [](const cxxime::PunctMapping& mapping) {
        nlohmann::json described;
        for (const auto& [key, entry] : mapping.half_shape) described["half"][key] = entry_json(entry);
        for (const auto& [key, entry] : mapping.full_shape) described["full"][key] = entry_json(entry);
        std::string keys = mapping.join_code;
        std::sort(keys.begin(), keys.end());
        described["join"] = keys;
        return described;
    };
    const std::pair<const char*, cxxime::Language> languages[] = {
        {"zh_hans", cxxime::Language::kHans}, {"zh_hant", cxxime::Language::kHant}, {"en", cxxime::Language::kEnglish}};
    for (const auto& [name, language] : languages) {
        nlohmann::json described = table_json(cxxime::language_punctuation(*defaults, config, language));
        const std::string id = name;
        described["keys"] = id == "zh_hans" ? snapshot["keys"] : snapshot[id]["keys"];
        if (language == cxxime::Language::kHant) {
            for (const char* preset : {"corner", "curly"}) {
                cxxime::Config chosen = config;
                if (!cxxime::apply_hant_punctuation_preset(*defaults, preset, chosen.punctuation_hant)) continue;
                described[preset] = table_json(cxxime::language_punctuation(*defaults, chosen, language));
            }
        }
        out["langs"][id] = described;
    }
    return out.dump();
}

}  // namespace

int main(int argc, char** argv) {
    const std::string mode = argc > 1 ? argv[1] : "";
    if (!((mode == "load" && argc == 5) || (mode == "store" && argc == 6))) return 2;
    const std::string data_dir = argv[2];
    std::FILE* in = std::fopen(argv[argc - 2], "rb");
    std::FILE* out = std::fopen(argv[argc - 1], "wb");
    if (!in || !out) return 2;
    ConfigStore store;
    std::shared_ptr<const cxxime::Config> stored;
    if (mode == "store" && !store.initialize(data_dir + "/default.json", argv[3],
                                             data_dir + "/themes.json", &stored)) {
        return 3;
    }
    std::string bytes;
    while (read_record(in, &bytes)) {
        if (mode == "load") {
            cxxime::Config config;
            if (!config.load(data_dir + "/default.json") || !config.load_user_json(bytes)) {
                write_record(out, R"({"ok":false})");
                continue;
            }
            write_record(out, describe(config, data_dir));
        } else {
            PreparedConfigUpdate update;
            unsigned long error = 0;
            if (!store.prepare_update({{cxxime::UserConfigMutationKind::kMergePatch, bytes}},
                                      &update, &error) ||
                !store.commit_update(update, &error)) {
                write_record(out, R"({"ok":false})");
                continue;
            }
            write_record(out, describe(*update.config, data_dir));
        }
    }
    std::fclose(in);
    return std::fclose(out) == 0 ? 0 : 1;
}
