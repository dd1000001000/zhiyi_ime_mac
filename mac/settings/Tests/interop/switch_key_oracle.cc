// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// switch-key-oracle <data/default.json> <requests> <answers>: what the C++ code itself says about
// switch keys and voice input, for Tests/SwitchKeyOracleTests.swift to compare the Swift port with:
// the shortcut
// rules (shared/src/keyboard_shortcut.cc), the configuration as the engine loads it
// (engine/src/config.cc, as ConfigStore::build_effective_config does: the package file, then the
// user's), and the boxes of the Windows settings program (settings/switch_keys.cc).
// <requests> is a JSON array, <answers> the array of answers in the same order.

#include <cstdio>
#include <fstream>
#include <string>

#include <json.hpp>

#include <cxxime/config.h>
#include <cxxime/keyboard_shortcut.h>

#include "switch_keys.h"

namespace {

using cxxime::Config;
using cxxime::KeyboardShortcut;
using cxxime::settings::KeyChoice;
using cxxime::settings::kSwitchKeyCount;
using nlohmann::json;

// The switch keys of a configuration: as it is reported to the settings program, and as the
// Windows boxes read it. With them the "voice" section as it is reported.
json describe(const Config& config) {
    const json whole = json::parse(config.to_user_json());
    json out;
    out["document"]["shortcuts"] = whole.at("shortcuts");
    out["document"]["ascii_composer"] = whole.at("ascii_composer");
    out["document"]["voice"] = whole.at("voice");
    out["valid"] = cxxime::switch_keys_valid(config);
    out["choices"] = json::array();
    for (int slot = 0; slot < kSwitchKeyCount; ++slot) {
        const KeyChoice choice = cxxime::settings::switch_key_choice(config, slot);
        json item;
        if (choice.kind == KeyChoice::Kind::kTap) {
            item["tap"] = choice.tap_key;
        } else if (choice.kind == KeyChoice::Kind::kCombo) {
            item["combo"] = cxxime::keyboard_shortcut_string(choice.combo);
        }
        out["choices"].push_back(std::move(item));
    }
    return out;
}

json answer(const std::string& package, const json& request) {
    const std::string op = request.at("op").get<std::string>();
    json out = json::object();
    if (op == "parse") {
        KeyboardShortcut shortcut;
        const bool parsed =
            cxxime::parse_keyboard_shortcut(request.at("text").get<std::string>(), &shortcut);
        out["ok"] = parsed;
        if (parsed) {
            out["modifiers"] = shortcut.modifiers;
            out["key"] = shortcut.virtual_key;
        }
    } else if (op == "rules") {
        const KeyboardShortcut shortcut = {request.at("modifiers").get<uint32_t>(),
                                           request.at("key").get<uint32_t>()};
        out["valid"] = cxxime::is_valid_keyboard_shortcut(shortcut);
        out["common"] = cxxime::is_common_app_shortcut(shortcut);
        out["switch"] = cxxime::is_valid_input_mode_shortcut(shortcut);
        out["text"] = cxxime::keyboard_shortcut_string(shortcut);
    } else {
        Config config;
        if (!config.load(package) || !config.load_user_json(request.at("user").dump())) {
            out["error"] = "load";
            return out;
        }
        if (op == "reset") cxxime::reset_switch_keys(config);
        out = describe(config);
    }
    return out;
}

}  // namespace

int main(int argc, char** argv) {
    if (argc != 4) return 2;
    std::ifstream in(argv[2]);
    if (!in) return 2;
    const json requests = json::parse(in, nullptr, false);
    if (!requests.is_array()) return 2;
    json answers = json::array();
    for (const json& request : requests) answers.push_back(answer(argv[1], request));
    std::ofstream out(argv[3]);
    out << answers.dump();
    return out ? 0 : 1;
}
