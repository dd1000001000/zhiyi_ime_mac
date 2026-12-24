// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include "manage_mac.h"

#include <json.hpp>

#include <cxxime/config.h>
#include <cxxime/data_path.h>
#include <cxxime/scheme_package.h>
#include <cxxime/shuangpin_pack.h>

#include "scheme_choices.h"
#include "scheme_manager.h"

namespace cxxime {
namespace scheme_tool {

const char kManagementUsage[] =
    "  zhiyi-scheme list\n"
    "  zhiyi-scheme import <zip|table> [--replace|--rename] [--column <n>]\n"
    "               (a file that is not a zip: a plain aux-code table, converted; a CSV with several\n"
    "               schemes answers needs_column and its columns: import again with --column)\n"
    "  zhiyi-scheme export shuangpin|aux <scheme> <zip>\n"
    "  zhiyi-scheme remove shuangpin|aux <scheme>    (an imported pack; to the Trash)\n"
    "  zhiyi-scheme check  shuangpin|aux <scheme>    (an imported pack)\n"
    "  zhiyi-scheme view   shuangpin|aux <scheme>    (the key map; the code table)\n"
    "  <scheme>: a built-in id, or custom:<id>. These print JSON. --data-dir <dir>, --user-data <dir>.\n";

namespace {

namespace manager = cxxime::settings::scheme_manager;
namespace choices = cxxime::settings::schemes;
using json = nlohmann::ordered_json;

// (file names and arguments need not be UTF-8: what is not is replaced, never an exception)
void print(const Environment& environment, const json& value) {
    if (environment.out) environment.out(value.dump(-1, ' ', false, json::error_handler_t::replace) + "\n");
}

int usage(const Environment& environment) {
    if (environment.err) environment.err(std::string("usage:\n") + kManagementUsage);
    return kExitUsage;
}

int refuse(const Environment& environment, const std::string& key, const std::vector<std::string>& args = {}) {
    print(environment, {{"ok", false}, {"error_key", key}, {"error_args", args}});
    return kExitRefused;
}

const char* kind_name(SchemeKind kind) { return kind == SchemeKind::kShuangpin ? "shuangpin" : "aux"; }

bool kind_of(const std::string& word, SchemeKind* kind) {
    if (word == "shuangpin") *kind = SchemeKind::kShuangpin;
    else if (word == "aux") *kind = SchemeKind::kAuxCode;
    else return false;
    return true;
}

const char* state_name(manager::State state) {
    switch (state) {
        case manager::State::kOk: return "ok";
        case manager::State::kWarnings: return "warnings";
        case manager::State::kFailed: return "failed";
        case manager::State::kChanged: return "changed";
        case manager::State::kNotChecked: return "not_checked";
        case manager::State::kNoData: return "no_data";
    }
    return "failed";
}

// The full pinyin syllables a shuangpin pack is compiled over; empty when the data has none.
std::vector<std::string> syllables() {
    std::vector<std::string> out;
    if (!read_syllabary_file(data_path("pinyin.spellings.bin"), &out)) out.clear();
    return out;
}

json issues_of(const SchemeReport& report) {
    json issues = json::array();
    for (const SchemeIssue& issue : report.issues()) {
        issues.push_back({{"error", issue.error}, {"key", issue.key}, {"args", issue.args}, {"where", issue.where}});
        if (issues.size() >= 100) break;
    }
    return issues;
}

json entries_of(SchemeKind kind, const manager::Places& places) {
    const std::vector<manager::Entry> chinese = manager::list_entries(kind, places, true);
    const std::vector<manager::Entry> english = manager::list_entries(kind, places, false);
    // What the General page's menu offers (a broken pack is only in the manager).
    const std::vector<choices::Choice> offered = choices::list_choices(kind, "", places.schemes_root, true);
    json out = json::array();
    for (const manager::Entry& entry : chinese) {
        std::string name_en = entry.name;
        for (const manager::Entry& other : english) {
            if (other.ref == entry.ref) name_en = other.name;
        }
        out.push_back({{"ref", entry.ref},
                       {"id", entry.id},
                       {"builtin", entry.builtin},
                       {"label_key", entry.label_key},
                       {"name", entry.name},
                       {"name_en", name_en},
                       {"version", entry.version},
                       {"author", entry.author},
                       {"license", entry.license},
                       {"format", entry.format},
                       {"folder", entry.folder},
                       {"state", state_name(entry.state)},
                       {"warnings", entry.warnings},
                       {"error", entry.error},
                       {"can_delete", entry.can_delete()},
                       {"can_export", entry.can_export()},
                       {"selectable", choices::index_of(offered, entry.ref) >= 0}});
    }
    return out;
}

int list(const Environment& environment) {
    const manager::Places places = manager::default_places();
    print(environment, {{"ok", true},
                        {"shuangpin", entries_of(SchemeKind::kShuangpin, places)},
                        {"aux", entries_of(SchemeKind::kAuxCode, places)}});
    return kExitDone;
}

// tables.import_max_bad_ratio of the settings (default.json, then the user's file), as the Windows
// settings program passes its draft's (issue #91).
double import_max_bad_ratio() {
    Config config;
    config.load(data_path("default.json"));
    config.load_user(user_data_path("default.json"));
    return config.tables_import_max_bad_ratio;
}

int import_pack(const std::vector<std::string>& words, choices::Collision collision, int column,
                const Environment& environment) {
    const manager::Places places = manager::default_places();
    const std::vector<std::string> syllabary = syllables();
    const choices::ImportResult result = choices::import_zip(
        words[0], places.schemes_root, syllabary, collision,
        environment.trash ? std::function<bool(const std::string&)>(environment.trash)
                          : std::function<bool(const std::string&)>(),
        column, import_max_bad_ratio(), [&places, &syllabary] {
            // How the characters are read and typed: a table's codes may start with the pinyin.
            return choices::load_aux_readings(data_path("pinyin.dict.bin"), places.shuangpin_builtin, syllabary);
        });
    if (result.ok) {
        // The list's state of the new pack: this check.
        manager::save_report(choices::kind_folder(places.schemes_root, result.kind) + "/" + result.id,
                             result.report);
    }
    json out = {{"ok", result.ok},
                {"kind", kind_name(result.kind)},
                {"id", result.id},
                {"ref", result.id.empty() ? std::string() : result.ref()},
                {"id_taken", result.id_taken},
                {"replaced", result.replaced},
                {"renamed", result.renamed},
                {"issues", issues_of(result.report)},
                {"ignored_files", result.ignored_files},
                {"error_key", result.error_key},
                {"error_args", result.error_args}};
    // A plain table made into a pack (issue #91): how it read (aux_import.done, skipped_example, dropped,
    // reading_removed, no_aux).
    if (result.converted) {
        out["converted"] = true;
        out["format"] = result.format;
        out["encoding"] = result.encoding;
        out["chars"] = result.chars;
        out["skipped"] = result.skipped;
        out["skipped_examples"] = result.skipped_examples;
        out["dropped"] = result.dropped;
        out["dropped_examples"] = result.dropped_examples;
        out["reading"] = result.reading;  // a ui.*.json key; "" when no pinyin was taken off
        out["no_aux"] = result.no_aux;
    }
    // A CSV of several schemes and no --column: nothing done; their names (aux_import.pick_column).
    if (result.needs_column) {
        out["needs_column"] = true;
        out["columns"] = result.columns;
    }
    // The id "keep both" would install under; empty: none is left.
    if (result.id_taken) out["free_id"] = choices::free_id(places.schemes_root, result.kind, result.id);
    print(environment, out);
    return result.ok ? kExitDone : kExitRefused;
}

}  // namespace

bool is_management_command(const std::string& word) {
    for (const char* command : {"list", "import", "export", "remove", "check", "view"}) {
        if (word == command) return true;
    }
    return false;
}

int manage(const std::vector<std::string>& args, const Environment& environment) {
    if (args.empty()) return usage(environment);
    const std::string& command = args[0];
    std::vector<std::string> words;
    bool replace = false, rename = false;
    int column = -1;
    for (std::size_t i = 1; i < args.size(); ++i) {
        if (command == "import" && args[i] == "--replace") replace = true;
        else if (command == "import" && args[i] == "--rename") rename = true;
        else if (command == "import" && args[i] == "--column" && column < 0 && i + 1 < args.size()) {
            // 0 = the first column after the character; at most a few hundred columns are sane
            const std::string& number = args[++i];
            if (number.empty() || number.size() > 3 ||
                number.find_first_not_of("0123456789") != std::string::npos) {
                return usage(environment);
            }
            column = std::stoi(number);
        }
        else if (args[i].rfind("--", 0) == 0) return usage(environment);
        else words.push_back(args[i]);
    }
    if (command == "list") return words.empty() ? list(environment) : usage(environment);
    if (command == "import") {
        if (words.size() != 1 || (replace && rename)) return usage(environment);
        return import_pack(words, replace  ? choices::Collision::kReplace
                                  : rename ? choices::Collision::kRename
                                           : choices::Collision::kFail,
                           column, environment);
    }

    SchemeKind kind = SchemeKind::kShuangpin;
    if (words.size() != (command == "export" ? 3u : 2u) || !kind_of(words[0], &kind)) return usage(environment);
    const manager::Places places = manager::default_places();
    const manager::Entry entry = manager::find_entry(kind, words[1], places, true);
    const bool found = entry.error != "scheme.err_not_found";

    if (command == "export") {
        std::string error;
        if (!found || !manager::export_zip(entry, places, words[2], &error)) {
            return refuse(environment, found ? error : "scheme.err_not_found");
        }
        print(environment, {{"ok", true}});
        return kExitDone;
    }
    if (command == "remove") {
        if (!found) return refuse(environment, "scheme.err_not_found");
        const manager::DeleteResult result = manager::delete_imported(entry, places, {}, environment.trash);
        if (!result.ok) return refuse(environment, result.error_key);
        print(environment, {{"ok", true}, {"fallback", result.fallback}});
        return kExitDone;
    }
    if (command == "check") {
        if (!found || entry.builtin) return refuse(environment, "scheme.err_not_found");
        const manager::CheckResult result = manager::recheck(entry, syllables());
        print(environment, {{"ok", result.ok}, {"issues", issues_of(result.report)}});
        return result.ok ? kExitDone : kExitRefused;
    }
    if (command == "view") {
        if (!found) return refuse(environment, "scheme.err_not_found");
        if (kind == SchemeKind::kShuangpin) {
            const manager::KeyMap map = manager::key_map(entry, syllables());
            json keys = json::array();
            for (const manager::KeyCell& cell : map.keys) {
                keys.push_back(
                    {{"key", std::string(1, cell.key)}, {"initials", cell.initials}, {"finals", cell.finals}});
            }
            print(environment, {{"ok", map.ok},
                                {"error", map.error},
                                {"keys", keys},
                                {"zero_initials", map.zero_initials},
                                {"exceptions", map.exceptions},
                                {"single_key_codes", map.single_key_codes},
                                {"erhua_key", map.erhua_key ? std::string(1, map.erhua_key) : std::string()}});
            return map.ok ? kExitDone : kExitRefused;
        }
        const manager::TableSummary table = manager::table_summary(entry, places);
        print(environment, {{"ok", table.ok},
                            {"error", table.error},
                            {"lines_read", table.lines_read},
                            {"skipped", table.skipped},
                            {"characters", table.characters},
                            {"common_total", table.common_total},
                            {"common_covered", table.common_covered},
                            {"max_code_len", table.max_code_len},
                            {"samples", table.samples}});
        return table.ok ? kExitDone : kExitRefused;
    }
    return usage(environment);
}

}  // namespace scheme_tool
}  // namespace cxxime
