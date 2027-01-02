// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the Windows program's Languages & input rules (settings/input_view_model.cc of v1.9.1) and
// the engine's configuration (engine/src/config.cc, input_methods.cc) make of a user file, for
// Tests/InputOracleTests.swift to compare the Swift port (Core/InputRules.swift) with.
//
//   input-oracle <default.json> <inputs> <outputs>
//
// Both files are records of a 32-bit little-endian length and that many bytes. Each input is
// {"user": <user settings file>, "hant_ready": bool, "schemes": {"shuangpin": [ids], "aux": [ids]},
//  "op": "load" | "set" | "copy" | "reset" | "now" | "tick_mixed", ...}:
//   set:   "path", "value"                      input::set
//   copy:  "language", "method", "from_language", "from_method"
//   reset: "language", "method"                 input::reset with <default.json> alone
//   now:   "state" (input_state.json), "mixed_ready"
//   tick_mixed: "on"
//   zhuyin_keys: "layouts" (the text of zhuyin_layouts.json), "layout"   input::zhuyin_keyboard
// Each output is {"ok": false} (the user file does not load) or {"ok": true, "error": "none" | ...,
// "changed": bool, "runtime": <to_runtime_json>, "values": {path: value}, "enabled": {path: bool},
// "now": {...}, "zhuyin": {...}}, the values after the operation.
//
// settings_view_model.cc does not build here (it needs the whole settings program): the four
// functions input_view_model.cc calls from it are below, as v1.9.1 has them.

#include <cstdint>
#include <cstdio>
#include <string>
#include <utility>
#include <vector>

#include <json.hpp>

#include <cxxime/config.h>
#include <cxxime/input_methods.h>

#include "input_view_model.h"

namespace cxxime {
namespace settings {

std::string input_style_of(const Config& config) {
    if (config.input_mode == 1) return "wubi";
    switch (config.pinyin_style) {
    case PinyinStyle::kShuangpin:
        return "shuangpin";
    default:
        return "full";
    }
}

bool set_input_style(Config& config, const std::string& style) {
    if (style == "wubi") {
        config.input_mode = 1;
        return true;
    }
    if (style != "full" && style != "shuangpin") return false;
    config.input_mode = 0;
    config.pinyin_style = style == "shuangpin" ? PinyinStyle::kShuangpin : PinyinStyle::kFull;
    return true;
}

bool same_input_methods(const InputMethodsConfig& left, const InputMethodsConfig& right) {
    const auto written = [](const InputMethodsConfig& methods) {
        Config config;
        config.input_methods = methods;
        config.input_methods.in_user_file = true;
        nlohmann::json j = nlohmann::json::object();
        write_input_methods(config, j);
        return j;
    };
    return written(left) == written(right);
}

void flat_from_input_methods(Config& config) {
    InputMethodsConfig& m = config.input_methods;
    const PinyinMethodSettings& p = m.hans_pinyin["full"];
    config.fuzzy_pinyin = p.fuzzy_pinyin;
    config.fuzzy_groups = p.fuzzy_groups;
    config.advanced.aux_code = p.aux_code;
    config.advanced.aux_code_scheme = p.aux_code_scheme;
    config.advanced.aux_code_key = p.aux_code_key;
    config.advanced.aux_code_match = p.aux_code_match;
    config.advanced.aux_code_show = p.aux_code_show;
    config.advanced.aux_direct = p.aux_direct;
    config.advanced.aux_gather_key = p.aux_gather_key;
    config.advanced.aux_direct_sentence = p.aux_direct_sentence;
    config.advanced.aux_direct_first = p.aux_direct_first;
    config.english.mixed_in_chinese = p.mixed_in_chinese;
    config.english.mixed_in_sentence = p.mixed_in_sentence;
    config.mixed_space = p.mixed_space;
    config.shuangpin_scheme = m.hans_pinyin["shuangpin"].shuangpin_scheme;
    config.wubi_auto_commit = m.hans_wubi.auto_commit_unique;
    config.wubi_commit_first_on_fifth_key = m.hans_wubi.commit_on_overflow;
    config.wubi_restart_on_fifth_after_miss = m.hans_wubi.empty_code != "keep";
    config.wubi_code_hint = m.hans_wubi.code_hint;
    config.wubi_pinyin_lookup = m.hans_wubi.pinyin_lookup;
    config.table = m.hans_wubi;
    config.english.correction = m.en_words.correction;
    config.auto_space = m.en_words.auto_space;
}

}  // namespace settings
}  // namespace cxxime

namespace {

namespace input = cxxime::settings::input;
using cxxime::settings::general::SetError;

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

const char* error_text(SetError error) {
    switch (error) {
    case SetError::kNone: return "none";
    case SetError::kUnknownPath: return "unknown_path";
    case SetError::kWrongType: return "wrong_type";
    case SetError::kBadValue: return "bad_value";
    case SetError::kDisabled: return "disabled";
    }
    return "?";
}

cxxime::Language language_of(const nlohmann::json& request, const char* key) {
    const auto parsed = cxxime::parse_language_id(request.value(key, std::string()));
    return parsed ? *parsed : cxxime::Language::kHans;
}

std::string answer(const std::string& defaults_path, const std::string& bytes) {
    const nlohmann::json request = nlohmann::json::parse(bytes, nullptr, false);
    if (!request.is_object()) return R"({"ok":false})";
    cxxime::Config config;
    if (!config.load(defaults_path) || !config.load_user_json(request["user"].dump())) return R"({"ok":false})";
    const bool hant_ready = request.value("hant_ready", false);
    const nlohmann::json schemes = request.value("schemes", nlohmann::json::object());
    const std::string before = config.to_runtime_json();
    const std::string op = request.value("op", std::string());
    nlohmann::json out;
    out["ok"] = true;
    out["error"] = "none";
    if (op == "set") {
        input::SetContext context;
        context.hant_ready = hant_ready;
        context.scheme_ok = [&schemes](cxxime::SchemeKind kind, const std::string& value, const std::string& configured) {
            if (value == configured || value.rfind("custom:", 0) == 0) return true;
            const nlohmann::json list = schemes.value(kind == cxxime::SchemeKind::kShuangpin ? "shuangpin" : "aux",
                                                      nlohmann::json::array());
            for (const auto& item : list) {
                if (item == value) return true;
            }
            return false;
        };
        out["error"] = error_text(input::set(config, request.value("path", std::string()), request["value"], context));
    } else if (op == "copy") {
        out["error"] = input::copy_from(config, language_of(request, "language"), request.value("method", std::string()),
                                        language_of(request, "from_language"),
                                        request.value("from_method", std::string()))
                           ? "none" : "refused";
    } else if (op == "reset") {
        cxxime::Config defaults;
        if (!defaults.load(defaults_path)) return R"({"ok":false})";
        out["error"] = input::reset(config, language_of(request, "language"), request.value("method", std::string()),
                                    defaults)
                           ? "none" : "refused";
    } else if (op == "now") {
        out["now"] = input::now_json(config, request.value("state", nlohmann::json()), hant_ready,
                                     request.value("mixed_ready", false));
    } else if (op == "tick_mixed") {
        input::tick_mixed(config, request.value("on", false));
    } else if (op == "zhuyin_keys") {
        out["zhuyin"] = input::zhuyin_keyboard(request.value("layouts", std::string()), request.value("layout", std::string()));
    } else if (op != "load") {
        return R"({"ok":false})";
    }
    const std::string runtime = config.to_runtime_json();
    out["changed"] = runtime != before;
    out["runtime"] = nlohmann::json::parse(runtime);
    out["values"] = nlohmann::json::object();
    out["enabled"] = nlohmann::json::object();
    for (const std::string& path : input::paths(config, hant_ready)) {
        out["values"][path] = input::value(config, path, hant_ready);
        out["enabled"][path] = input::enabled(config, path);
    }
    return out.dump();
}

}  // namespace

int main(int argc, char** argv) {
    if (argc != 4) return 2;
    std::FILE* in = std::fopen(argv[2], "rb");
    std::FILE* out = std::fopen(argv[3], "wb");
    if (!in || !out) return 2;
    std::string bytes;
    while (read_record(in, &bytes)) write_record(out, answer(argv[1], bytes));
    std::fclose(in);
    return std::fclose(out) == 0 ? 0 : 1;
}
