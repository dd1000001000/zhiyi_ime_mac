// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The file work of settings/tables_service.cc (Windows v1.9.3) on macOS: the same steps and the
// same answers, with '/' paths, std::filesystem copies, rename(2) and the Trash. See table_tool.h.

#include "table_tool.h"

#include <algorithm>
#include <cerrno>
#include <cstdint>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <optional>
#include <sstream>
#include <system_error>

#include <unistd.h>

#include <json.hpp>

#include <cxxime/candidate_store.h>
#include <cxxime/data_path.h>
#include <cxxime/dict.h>
#include <cxxime/dictionary_manifest.h>
#include <cxxime/input_methods.h>
#include <cxxime/mapped_file.h>
#include <cxxime/table_compiler.h>
#include <cxxime/table_files.h>
#include <cxxime/table_source.h>
#include <cxxime/table_word_code.h>
#include <cxxime/utf8_path.h>
#include <zhiyi/trash.h>

namespace cxxime {
namespace table_tool {

const char kUsage[] =
    "  zhiyi-table preview <file> [limits]\n"
    "  zhiyi-table import <file> --lang zh_hans|zh_hant [--name N] [--default-name S --number K]\n"
    "                     [--taken id,id...] [--sha256 S] [limits]\n"
    "  zhiyi-table reimport <id> <file> --lang L --name N [--short-code-first 0|1] [--sha256 S] [limits]\n"
    "  zhiyi-table delete <id>        (its folder and user files to the Trash, its compiled files removed)\n"
    "  zhiyi-table discard <id>       (the same, removed for good: an import just made and not kept)\n"
    "  zhiyi-table info <lang> <method> [--file tables/<id>/source/<name>]\n"
    "  zhiyi-table reset <lang> <method>      (the options the table's file gives)\n"
    "  zhiyi-table words <lang> <method>\n"
    "  zhiyi-table word-code <lang> <method> <text>\n"
    "  zhiyi-table add-word <lang> <method> <text> [--code C]\n"
    "  zhiyi-table delete-word <lang> <method> <text> <code>\n"
    "  zhiyi-table export-tsv <lang> <method> <out>\n"
    "  zhiyi-table export-original <tables/<id>/source/<name>> <out>\n"
    "  limits: --max-entries N --max-bad-ratio R --utf8-bad-ratio R --full-code-share R\n"
    "  <method>: wubi or table:<id>. These print JSON. --data-dir <dir>, --user-data <dir>, --cache-dir <dir>.\n"
    "  --  ends the options: the arguments after it are words (a <text> or <file> starting with --).\n";

namespace {

namespace fs = std::filesystem;
using json = nlohmann::json;

// Names the page never shows (tables_service.cc kBlockedNames, UTF-8 bytes), lower case for Latin.
const char* const kBlockedNames[] = {"\xE5\x98\xB8\xE8\x9D\xA6\xE7\xB1\xB3", "\xE5\x91\x92\xE8\x99\xBE\xE7\xB1\xB3",
                                     "\xE5\x98\xB8\xE8\x99\xBE\xE7\xB1\xB3", "\xE7\x84\xA1\xE8\x9D\xA6\xE7\xB1\xB3",
                                     "\xE6\x97\xA0\xE8\x99\xBE\xE7\xB1\xB3", "boshiamy"};

// Free keys for temporary pinyin when ` is a code key.
constexpr char kLookupKeys[] = "`';[]/";
constexpr std::size_t kMaxTableNameBytes = 64;  // input_view_model.h

struct Places {
    std::string user_dir;   // ends in '/'
    std::string cache_dir;  // ends in '/'
};

std::string with_slash(std::string dir) {
    if (!dir.empty() && dir.back() != '/') dir += '/';
    return dir;
}

std::string file_name(const std::string& path) {
    const std::size_t slash = path.find_last_of('/');
    return slash == std::string::npos ? path : path.substr(slash + 1);
}

std::string lower(std::string text) {
    for (char& c : text) {
        if (c >= 'A' && c <= 'Z') c = static_cast<char>(c - 'A' + 'a');
    }
    return text;
}

bool exists(const std::string& path) {
    std::error_code error;
    return fs::exists(utf8_fs_path(path), error);
}

void remove_tree(const std::string& path) {
    std::error_code error;
    fs::remove_all(utf8_fs_path(path), error);
}

std::string table_folder(const Places& places, const std::string& id) { return places.user_dir + "tables/" + id + "/"; }
std::string source_folder(const Places& places, const std::string& id) { return table_folder(places, id) + "source/"; }
std::string cache_prefix(const Places& places, const std::string& id) { return places.cache_dir + id; }

std::string words_path(const Places& places, Language language, const std::string& method) {
    if (language == Language::kEnglish) return {};
    if (method == "wubi") return places.user_dir + (language == Language::kHant ? "words_wubi_hant.tsv" : "words_wubi.tsv");
    const std::string id(table_id_of(method));
    return id.empty() ? std::string() : places.user_dir + "tables/" + id + ".words.tsv";
}

// The full path of a "shape_tables" file (tables/<id>/source/<name>); "" for anything else:
// relative, no "..", no ':' (imported_table_source_path's rules).
std::string imported_source(const Places& places, const std::string& relative) {
    if (relative.compare(0, 7, "tables/") != 0 || relative.find("..") != std::string::npos ||
        relative.find(':') != std::string::npos || relative.find('\\') != std::string::npos) {
        return {};
    }
    return places.user_dir + relative;
}

// The compiled files of `id` out of the way. The input method may have them mapped: on macOS
// MappedFile::rename_away unlinks, and the mapping stays valid.
bool clear_compiled(const Places& places, const std::string& id) {
    const std::string prefix = cache_prefix(places, id);
    ::unlink((prefix + ".json").c_str());
    return MappedFile::rename_away(prefix + ".dict.bin") && MappedFile::rename_away(prefix + ".dict.idx");
}

// Copies the read files into `folder`; a file in a sub-folder of the first file's folder keeps
// that sub-folder (a Rime import_tables "flypy/flypy.primary"), so the copy reads as the original does.
bool copy_sources(const std::vector<std::string>& files, const std::string& folder, std::vector<std::string>* copied) {
    for (const std::string& file : files) {
        const std::string target = folder + table_source_relative_path(files.front(), file);
        std::error_code error;
        fs::create_directories(utf8_fs_path(target).parent_path(), error);
        if (error) return false;
        if (!fs::copy_file(utf8_fs_path(file), utf8_fs_path(target), fs::copy_options::none, error) || error) return false;
        copied->push_back(target);
    }
    return true;
}

std::string schema_name(const std::vector<std::string>& files) {
    for (const std::string& file : files) {
        const std::string name = file_name(file);
        const std::string tail = ".schema.yaml";
        if (name.size() > tail.size() && lower(name).compare(name.size() - tail.size(), tail.size(), tail) == 0) {
            return name;
        }
    }
    return {};
}

std::string fill(std::string text, const std::string& value) {
    const std::size_t mark = text.find("{0}");
    if (mark != std::string::npos) text.replace(mark, 3, value);
    return text;
}

// tables_service.cc fit_name: at most kMaxTableNameBytes, cut at a whole character.
std::string fit_name(std::string name) {
    if (name.size() <= kMaxTableNameBytes) return name;
    std::size_t end = kMaxTableNameBytes;
    while (end > 0 && (static_cast<unsigned char>(name[end]) & 0xC0) == 0x80) --end;  // inside a character
    name.resize(end);
    return name;
}

bool write_file(const std::string& path, const std::string& bytes) {
    std::error_code error;
    fs::create_directories(utf8_fs_path(path).parent_path(), error);
    const std::string temporary = path + ".tmp";
    {
        std::ofstream out(utf8_fs_path(temporary), std::ios::binary | std::ios::trunc);
        if (!out || !out.write(bytes.data(), static_cast<std::streamsize>(bytes.size())) || !out.flush()) return false;
    }
    if (std::rename(temporary.c_str(), path.c_str()) != 0) {
        ::unlink(temporary.c_str());
        return false;
    }
    return true;
}

bool good_text(const std::string& text) {
    return !text.empty() && text.size() <= kTableMaxTextBytes && text.find_first_of("\t\r\n") == std::string::npos;
}

bool blocked_name(const std::string& name) {
    const std::string text = lower(name);
    for (const char* blocked : kBlockedNames) {
        if (text.find(blocked) != std::string::npos) return true;
    }
    return false;
}

json options_json(const TableOptions& t) {
    return {{"max_code_len", t.max_code_len},
            {"auto_commit_unique", t.auto_commit_unique},
            {"commit_on_overflow", t.commit_on_overflow},
            {"commit_before_empty_code", t.commit_before_empty_code},
            {"empty_code", t.empty_code},
            {"select_keys", t.select_keys},
            {"select_keys_custom", t.select_keys_custom},
            {"short_code_first", t.short_code_first},
            {"words", t.words},
            {"code_hint", t.code_hint},
            {"pinyin_lookup", t.pinyin_lookup},
            {"pinyin_lookup_key", t.pinyin_lookup_key},
            {"mix_pinyin", t.mix_pinyin}};
}

// tables_service.cc file_options: what the file gives, with a free key for temporary pinyin.
TableOptions file_options(const json& meta) {
    if (!meta.is_object()) return TableOptions{};
    TableOptions options = table_file_options(meta);
    const std::string alphabet = meta.value("alphabet", std::string());
    options.pinyin_lookup = false;
    for (const char key : std::string(kLookupKeys)) {
        if (alphabet.find(key) == std::string::npos) {
            options.pinyin_lookup = true;
            options.pinyin_lookup_key = std::string(1, key);
            break;
        }
    }
    if (!options.pinyin_lookup) options.pinyin_lookup_key = "`";
    return options;
}

json read_json_file(const std::string& path) {
    std::string text;
    if (path.empty() || !read_text_file_utf8(path, &text)) return nullptr;
    json value = json::parse(text, nullptr, false);
    return value.is_object() ? value : json(nullptr);
}

json read_meta(const Places& places, const std::string& id) { return read_json_file(cache_prefix(places, id) + ".json"); }

// ---- import

struct Imported {
    bool ok = false;
    std::string error, detail;
    json table;  // {id, name, lang, file, schema?, entries, sha256}
    TableOptions options;
    int old_max_code_len = 0;  // reimport: the longest code the old file gave (0: not known)
};

struct Inspection {
    std::string path;
    TableSourceResult result;
    TableSource source;
};

Inspection inspect(const std::string& path, const TableLimits& limits) {
    Inspection inspection;
    inspection.path = path;
    inspection.result = read_table_source(path, "", limits, &inspection.source);
    return inspection;
}

// What was left out of the file (tables_service.cc skipped_json), for the preview and after a
// reimport: {badLines, unreadableLines, warnings: [{code, count}]}; {} for a refused file unless its
// bad lines are the reason.
json skipped_json(const Inspection& inspection) {
    const TableSourceError error = inspection.result.error;
    if (error != TableSourceError::kNone && error != TableSourceError::kTooManyBadLines &&
        error != TableSourceError::kCodeTooLong && error != TableSourceError::kUnreadable) {
        return json::object();
    }
    const TableSource& source = inspection.source;
    json bad = json::array();
    for (const TableBadLine& line : source.bad_lines) bad.push_back({{"file", line.file}, {"line", line.line}, {"reason", line.reason}});
    json warnings = json::array();
    const auto warn = [&](const char* code, std::size_t count) {
        if (count > 0) warnings.push_back({{"code", code}, {"count", count}});
    };
    warn("use_preset_vocabulary", source.use_preset_vocabulary ? 1 : 0);
    warn("lowered_codes", source.lowered_codes);
    warn("uncoded_rows", source.uncoded_rows);
    warn("outside_rows", source.outside_rows);
    warn("command_rows", source.command_rows);
    warn("punctuation_rows", source.punctuation_rows);
    warn("lookup_rows", source.lookup_rows);
    warn("extra_columns", source.extra_column_rows);
    warn("algebra", source.algebra_skipped ? 1 : 0);
    return {{"badLines", {{"count", source.bad_line_count}, {"first", bad}}},
            {"unreadableLines", source.unreadable_lines},
            {"warnings", warnings}};
}

json preview_json(const Inspection& inspection) {
    if (!inspection.result.ok()) {
        json refused = skipped_json(inspection);
        refused["error"] = {{"code", table_source_error_name(inspection.result.error)}, {"detail", inspection.result.detail}};
        return refused;
    }
    const TableSource& source = inspection.source;
    json head = json::array();
    for (std::size_t i = 0; i < source.entries.size() && head.size() < 6; ++i) {
        head.push_back(source.entries[i].code + "\t" + source.entries[i].text);
    }
    json extra_select = json::array();
    for (const auto& [key, candidate] : source.extra_select_keys) extra_select.push_back({std::string(1, key), candidate});
    const TableScriptGuess guess = guess_table_script(source.entries);
    json preview = {
            {"format", table_format_name(source.format)},
            {"encoding", text_encoding_name(source.encoding)},
            {"alphabet", source.alphabet},
            {"maxCodeLen", source.max_code_length},
            {"entries", source.entries.size()},
            {"selkey", source.select_keys},
            {"extraSelect", extra_select},
            {"name", blocked_name(source.name) ? std::string() : fit_name(source.name)},
            {"hasRule", source.encoder.has_value()},
            {"headLines", head},
            {"scriptGuess", {{"lang", guess.lang}, {"percent", guess.lang == "zh_hant" ? guess.hant_percent : guess.hans_percent}}}};
    preview.update(skipped_json(inspection));
    return preview;
}

json table_json(const std::string& id, const std::string& name, Language language, const std::vector<std::string>& copied,
                const json& meta) {
    json table = {{"id", id},
                  {"name", name},
                  {"lang", std::string(language_id(language))},
                  {"file", "tables/" + id + "/source/" + file_name(copied.front())}};
    const std::string schema = schema_name(copied);
    if (!schema.empty()) table["schema"] = "tables/" + id + "/source/" + schema;
    table["entries"] = meta.value("entries", static_cast<std::int64_t>(0));
    table["sha256"] = table_sources_sha256(copied);
    return table;
}

Imported import_table(const Places& places, const Inspection& inspection, Language language, const std::string& name,
                      const std::string& default_name, int number, const std::vector<std::string>& taken) {
    Imported out;
    if (!inspection.result.ok()) {
        out.error = table_source_error_name(inspection.result.error);
        out.detail = inspection.result.detail;
        return out;
    }
    // Ids in use: the settings' and the folders already under tables/ (a table being deleted).
    std::vector<std::string> ids = taken;
    std::error_code error;
    for (const auto& entry : fs::directory_iterator(utf8_fs_path(places.user_dir + "tables"), error)) {
        const std::string entry_name = entry.path().filename().string();
        ids.push_back(entry_name.substr(0, entry_name.find('.')));  // <id>/ and <id>.user.tsv alike
    }
    const std::string id = make_table_id(file_name(inspection.path), ids);
    const std::string folder = table_folder(places, id);
    std::vector<std::string> copied;
    if (!copy_sources(inspection.source.files, source_folder(places, id), &copied) || copied.empty()) {
        remove_tree(folder);
        out.error = "copy";
        return out;
    }
    std::string chosen = name;
    if (chosen.empty() && !blocked_name(inspection.source.name)) chosen = inspection.source.name;
    if (chosen.empty()) {  // the file's name without its extension
        const std::string file = file_name(inspection.path);
        chosen = file.substr(0, file.find('.'));
        if (blocked_name(chosen)) chosen.clear();
    }
    if (chosen.empty()) chosen = fill(default_name, std::to_string(number));
    chosen = fit_name(std::move(chosen));

    TableCompileOptions options;
    options.id = id;
    options.name = chosen;
    options.lang = std::string(language_id(language));
    json meta;
    std::string compile_error;
    fs::create_directories(utf8_fs_path(places.cache_dir), error);
    if (!clear_compiled(places, id) || !compile_table(inspection.source, options, cache_prefix(places, id), &meta, &compile_error)) {
        remove_tree(folder);
        clear_compiled(places, id);
        out.error = "compile";
        out.detail = compile_error;
        return out;
    }
    out.ok = true;
    out.table = table_json(id, chosen, language, copied, meta);
    out.options = file_options(meta);
    return out;
}

Imported reimport_table(const Places& places, const std::string& id, const std::string& name, Language language,
                        const Inspection& inspection, bool short_code_first,
                        const std::function<bool(const std::string&)>& trash) {
    Imported out;
    if (!inspection.result.ok()) {
        out.error = table_source_error_name(inspection.result.error);
        out.detail = inspection.result.detail;
        return out;
    }
    const std::string folder = table_folder(places, id);
    std::error_code error;
    const std::string fresh = folder + "source.new/";
    remove_tree(fresh);
    std::vector<std::string> copied;
    if (!copy_sources(inspection.source.files, fresh, &copied) || copied.empty()) {
        remove_tree(fresh);
        out.error = "copy";
        return out;
    }
    const json old_meta = read_meta(places, id);
    if (old_meta.is_object()) out.old_max_code_len = file_options(old_meta).max_code_len;
    TableCompileOptions options;
    options.id = id;
    options.name = name;
    options.lang = std::string(language_id(language));
    options.short_code_first = short_code_first;
    json meta;
    std::string compile_error;
    fs::create_directories(utf8_fs_path(places.cache_dir), error);
    if (!clear_compiled(places, id) || !compile_table(inspection.source, options, cache_prefix(places, id), &meta, &compile_error)) {
        remove_tree(fresh);
        out.error = "compile";
        out.detail = compile_error;
        return out;
    }
    // The old files to the Trash, the new ones take their place.
    const std::string current = folder + "source";
    if (exists(current) && !trash(current)) {
        remove_tree(fresh);
        out.error = "recycle";
        return out;
    }
    std::string fresh_folder = fresh;
    fresh_folder.pop_back();
    if (std::rename(fresh_folder.c_str(), current.c_str()) != 0) {
        out.error = "copy";
        return out;
    }
    std::vector<std::string> kept;
    for (const std::string& path : copied) kept.push_back(current + "/" + path.substr(fresh.size()));
    out.ok = true;
    out.table = table_json(id, name, language, kept, meta);
    out.options = file_options(meta);
    return out;
}

bool delete_files(const Places& places, const std::string& id, const std::function<bool(const std::string&)>& remove) {
    if (id.empty()) return false;
    std::string folder = table_folder(places, id);
    folder.pop_back();
    const std::string base = places.user_dir + "tables/" + id;
    bool ok = true;
    for (const std::string& path : {folder, base + ".user.tsv", base + ".learning.tsv", base + ".order.tsv",
                                    base + ".disabled.tsv", base + ".words.tsv"}) {
        if (!exists(path)) continue;
        if (!remove(path)) ok = false;
    }
    if (ok) clear_compiled(places, id);
    return ok;
}

// ---- the files of a table method

struct TableFiles {
    std::string dict;
    std::string meta;  // "" for Wubi 86
    bool wubi86 = false;
};

TableFiles table_files(const Places& places, const DictionaryManifest& manifest, Language language, const std::string& method) {
    TableFiles files;
    const auto role = [&](const std::string& name) {
        const DictionaryManifestFile* file = manifest.find_role(name);
        return file ? file->absolute_path : std::string();
    };
    if (language == Language::kEnglish) return files;
    if (method == "wubi") {
        files.dict = role(language == Language::kHant ? "wubi_hant_dict" : "wubi_dict");
        files.wubi86 = true;
        return files;
    }
    const std::string id(table_id_of(method));
    if (id.empty()) return files;
    if (!valid_table_id(id)) {  // a built-in table's id
        files.dict = role("table_" + id + "_dict");
        files.meta = role("table_" + id + "_meta");
    } else {
        files.dict = cache_prefix(places, id) + ".dict.bin";
        files.meta = cache_prefix(places, id) + ".json";
    }
    return files;
}

DictionaryManifest manifest() {
    DictionaryManifest m;
    load_dictionary_manifest(dictionary_manifest_default_path(), m);
    return m;
}

bool export_tsv(const TableFiles& files, const std::string& words_file, const std::string& out_path, std::string* error);

struct TableWord {
    std::string code, text;
};

std::vector<TableWord> read_words(const std::string& path) {
    std::vector<TableWord> words;
    std::string text;
    if (path.empty() || !read_text_file_utf8(path, &text)) return words;
    std::istringstream lines(text);
    std::string line;
    while (std::getline(lines, line)) {
        if (!line.empty() && line.back() == '\r') line.pop_back();
        if (line.empty() || line[0] == '#') continue;
        const std::size_t tab = line.find('\t');
        if (tab == std::string::npos || tab == 0 || tab + 1 >= line.size()) continue;
        words.push_back({line.substr(0, tab), line.substr(tab + 1)});
    }
    return words;
}

bool write_words(const std::string& path, const std::vector<TableWord>& words) {
    std::string out = "# Zhiyi table words: code<Tab>text\n";
    for (const TableWord& word : words) out += word.code + '\t' + word.text + '\n';
    return !path.empty() && write_file(path, out);
}

bool export_tsv(const TableFiles& files, const std::string& words_file, const std::string& out_path, std::string* error) {
    Dict dict(UserDictKind::WUBI);
    if (files.dict.empty() || !dict.open_dict(files.dict)) {
        *error = "dict";
        return false;
    }
    std::string out = "# code\ttext\tweight\n";
    const CandidateStoreView store = dict.candidate_store();
    for (std::uint32_t i = 0; i < store.entry_count; ++i) {
        const CandidateStoreEntry& e = store.entries[i];
        if (!candidate_store_range_inside(e.text_offset, e.text_len, store.string_size) ||
            !candidate_store_range_inside(e.syllable_ids_offset, e.syllable_ids_len, store.string_size)) {
            continue;
        }
        out.append(store.strings + e.syllable_ids_offset, e.syllable_ids_len);
        out += '\t';
        out.append(store.strings + e.text_offset, e.text_len);
        out += '\t' + std::to_string(e.frequency) + '\n';
    }
    for (const TableWord& word : read_words(words_file)) out += word.code + '\t' + word.text + "\t0\n";
    if (!write_file(out_path, out)) {
        *error = "write";
        return false;
    }
    return true;
}

bool export_original(const Places& places, const std::string& relative, const std::string& out_path, int* skipped,
                     std::string* error) {
    *skipped = 0;
    const std::string main = imported_source(places, relative);
    std::error_code fs_error;
    if (main.empty() || !exists(main)) {
        *error = "missing";
        return false;
    }
    if (!fs::copy_file(utf8_fs_path(main), utf8_fs_path(out_path), fs::copy_options::overwrite_existing, fs_error) ||
        fs_error) {
        *error = "write";
        return false;
    }
    const fs::path target_folder = utf8_fs_path(out_path).parent_path();
    for (const auto& entry : fs::recursive_directory_iterator(utf8_fs_path(main).parent_path(), fs_error)) {
        if (!entry.is_regular_file(fs_error) || entry.path() == utf8_fs_path(main)) continue;
        const fs::path target = target_folder / fs::relative(entry.path(), utf8_fs_path(main).parent_path(), fs_error);
        std::error_code copy_error;
        fs::create_directories(target.parent_path(), copy_error);
        if (fs::exists(target, copy_error) || !fs::copy_file(entry.path(), target, fs::copy_options::none, copy_error) ||
            copy_error) {
            ++*skipped;
        }
    }
    return true;
}

// ---- words (造词)

struct WordCoder {
    std::string alphabet;
    int max_code_length = 0;
    std::optional<TableEncoder> encoder;
    TableCharacterCodes codes;
};

bool load_word_coder(const TableFiles& files, WordCoder* coder) {
    *coder = WordCoder{};
    Dict dict(UserDictKind::WUBI);
    if (files.dict.empty() || !dict.open_dict(files.dict)) return false;
    coder->codes.add_dict(dict);
    if (files.wubi86) {
        coder->alphabet = "abcdefghijklmnopqrstuvwxyz";
        coder->max_code_length = 4;
        coder->encoder = wubi86_encoder();
        return true;
    }
    const json meta = read_json_file(files.meta);
    if (!meta.is_object()) return false;
    coder->alphabet = meta.value("alphabet", std::string());
    coder->max_code_length = meta.value("max_code_length", 0);
    if (meta.contains("encoder")) coder->encoder = table_encoder_from_json(meta["encoder"]);
    return !coder->alphabet.empty();
}

// "" when fine, else the error code (tables_service.cc word_error_name).
std::string word_code(const WordCoder& coder, const std::string& text, std::string* code) {
    code->clear();
    if (!good_text(text)) return "bad_text";
    if (!coder.encoder) return "no_rule";
    *code = table_word_code(text, *coder.encoder, coder.codes);
    return code->empty() ? "no_code" : "";
}

std::string add_word(const WordCoder& coder, std::vector<TableWord>& words, const std::string& text, const std::string& code) {
    if (!good_text(text)) return "bad_text";
    std::string chosen = code;
    if (chosen.empty()) {
        const std::string error = word_code(coder, text, &chosen);
        if (!error.empty()) return error;
    }
    const bool keys_ok =
        std::all_of(chosen.begin(), chosen.end(), [&](char key) { return coder.alphabet.find(key) != std::string::npos; });
    if (!keys_ok || chosen.size() > static_cast<std::size_t>(coder.max_code_length)) return "bad_code";
    for (const TableWord& word : words) {
        if (word.code == chosen && word.text == text) return "exists";
    }
    words.push_back({chosen, text});
    return "";
}

json words_json(const std::vector<TableWord>& words) {
    json list = json::array();
    for (const TableWord& word : words) list.push_back({{"code", word.code}, {"text", word.text}});
    return list;
}

// ---- the command line

void print(const Environment& environment, const json& value) {
    if (environment.out) environment.out(value.dump(-1, ' ', false, json::error_handler_t::replace) + "\n");
}

int usage(const Environment& environment) {
    if (environment.err) environment.err(std::string("usage:\n") + kUsage);
    return kExitUsage;
}

int refuse(const Environment& environment, const std::string& error, const std::string& detail = {},
           json more = json::object()) {
    more.update({{"ok", false}, {"error", error}, {"detail", detail}});
    print(environment, more);
    return kExitRefused;
}

int done(const Environment& environment, json value) {
    value["ok"] = true;
    print(environment, value);
    return kExitDone;
}

// The words of the command and its --options (each option takes one value).
struct Command {
    std::vector<std::string> words;
    std::vector<std::pair<std::string, std::string>> options;
    bool bad = false;

    std::string option(const std::string& name, const std::string& otherwise = {}) const {
        for (const auto& [key, value] : options) {
            if (key == name) return value;
        }
        return otherwise;
    }
    bool has(const std::string& name) const {
        return std::any_of(options.begin(), options.end(), [&](const auto& item) { return item.first == name; });
    }
};

// "--" ends the options: every argument after it is a word, also one that starts with "--" (a
// word or a file name the user typed).
Command parse(const std::vector<std::string>& args) {
    Command command;
    bool words_only = false;
    for (std::size_t i = 0; i < args.size(); ++i) {
        if (!words_only && args[i] == "--") {
            words_only = true;
        } else if (!words_only && args[i].size() > 2 && args[i].compare(0, 2, "--") == 0) {
            if (i + 1 >= args.size()) {
                command.bad = true;
                break;
            }
            command.options.emplace_back(args[i].substr(2), args[i + 1]);
            ++i;
        } else {
            command.words.push_back(args[i]);
        }
    }
    return command;
}

bool number_of(const std::string& text, double* value) {
    if (text.empty()) return false;
    char* end = nullptr;
    errno = 0;
    const double read = std::strtod(text.c_str(), &end);
    if (errno != 0 || !end || *end != '\0' || !(read >= 0)) return false;
    *value = read;
    return true;
}

bool limits_of(const Command& command, TableLimits* limits) {
    double value = 0;
    if (command.has("max-entries")) {
        if (!number_of(command.option("max-entries"), &value) || value < 1) return false;
        limits->max_entries = static_cast<std::size_t>(value);
    }
    const struct {
        const char* name;
        double* field;
    } ratios[] = {{"max-bad-ratio", &limits->max_bad_ratio},
                  {"utf8-bad-ratio", &limits->utf8_bad_ratio},
                  {"full-code-share", &limits->full_code_share}};
    for (const auto& ratio : ratios) {
        if (!command.has(ratio.name)) continue;
        if (!number_of(command.option(ratio.name), &value) || value > 1) return false;
        *ratio.field = value;
    }
    return true;
}

bool chinese(const std::string& word, Language* language) {
    const auto parsed = parse_language_id(word);
    if (!parsed || *parsed == Language::kEnglish) return false;
    *language = *parsed;
    return true;
}

// "wubi" or "table:<id>" (a built-in id or one an imported table can have).
bool table_method(const std::string& method) {
    if (method == "wubi") return true;
    const std::string id(table_id_of(method));
    return !id.empty() && (valid_table_id(id) || std::find(builtin_methods(Language::kHant).begin(),
                                                           builtin_methods(Language::kHant).end(),
                                                           method) != builtin_methods(Language::kHant).end());
}

// An imported table's id (valid_table_id).
bool imported_id(const std::string& id) { return valid_table_id(id); }

std::vector<std::string> split(const std::string& text, char separator) {
    std::vector<std::string> out;
    std::string part;
    std::istringstream in(text);
    while (std::getline(in, part, separator)) {
        if (!part.empty()) out.push_back(part);
    }
    return out;
}

int run_command(const Command& command, const Environment& environment, const Places& places) {
    const std::vector<std::string>& w = command.words;
    const std::string& verb = w[0];
    const auto trash = environment.trash ? environment.trash
                                         : std::function<bool(const std::string&)>(
                                               [](const std::string& path) { return zhiyi::platform::move_to_trash(path); });
    TableLimits limits;
    if (!limits_of(command, &limits)) return usage(environment);

    if (verb == "preview" && w.size() == 2) {
        const Inspection inspection = inspect(w[1], limits);
        json answer = {{"preview", preview_json(inspection)}};
        if (inspection.result.ok()) answer["sha256"] = table_sources_sha256(inspection.source.files);
        return done(environment, answer);
    }
    if (verb == "import" && w.size() == 2) {
        Language language = Language::kHans;
        if (!chinese(command.option("lang"), &language)) return usage(environment);
        const std::string name = command.option("name");
        if (name.find_first_of("\t\r\n") != std::string::npos) return usage(environment);
        double number = 1;
        if (command.has("number") && !number_of(command.option("number"), &number)) return usage(environment);
        const Inspection inspection = inspect(w[1], limits);
        if (inspection.result.ok() && command.has("sha256") &&
            table_sources_sha256(inspection.source.files) != command.option("sha256")) {
            return refuse(environment, "changed");
        }
        const Imported result = import_table(places, inspection, language, name, command.option("default-name", "{0}"),
                                             static_cast<int>(number), split(command.option("taken"), ','));
        if (!result.ok) return refuse(environment, result.error, result.detail);
        return done(environment, {{"table", result.table}, {"options", options_json(result.options)}});
    }
    if (verb == "reimport" && w.size() == 3) {
        Language language = Language::kHans;
        if (!imported_id(w[1]) || !chinese(command.option("lang"), &language)) return usage(environment);
        const std::string name = command.option("name");
        if (name.empty()) return usage(environment);
        const Inspection inspection = inspect(w[2], limits);
        if (inspection.result.ok() && command.has("sha256") &&
            table_sources_sha256(inspection.source.files) != command.option("sha256")) {
            return refuse(environment, "changed");
        }
        const Imported result = reimport_table(places, w[1], name, language, inspection,
                                               command.option("short-code-first", "1") != "0", trash);
        const json skipped = skipped_json(inspection);
        if (!result.ok) return refuse(environment, result.error, result.detail, {{"skipped", skipped}});
        return done(environment, {{"table", result.table},
                                  {"options", options_json(result.options)},
                                  {"oldMaxCodeLen", result.old_max_code_len},
                                  {"skipped", skipped}});
    }
    if ((verb == "delete" || verb == "discard") && w.size() == 2) {
        if (!imported_id(w[1])) return usage(environment);
        const auto remove_for_good = [](const std::string& path) {
            std::error_code error;
            fs::remove_all(utf8_fs_path(path), error);
            return !error;
        };
        const bool removed = delete_files(places, w[1], verb == "delete" ? trash : remove_for_good);
        return done(environment, {{"filesRemoved", removed}});
    }
    if (verb == "export-original" && w.size() == 3) {
        int skipped = 0;
        std::string error;
        if (!export_original(places, w[1], w[2], &skipped, &error)) return refuse(environment, error);
        return done(environment, {{"path", w[2]}, {"skipped", skipped}});
    }

    // The commands of one table method: <lang> <method> ...
    Language language = Language::kHans;
    if (w.size() < 3 || !chinese(w[1], &language) || !table_method(w[2])) return usage(environment);
    const std::string& method = w[2];
    const std::string id(table_id_of(method));
    const bool imported = !id.empty() && imported_id(id);
    const std::string words_file = words_path(places, language, method);
    const DictionaryManifest m = manifest();
    const TableFiles files = table_files(places, m, language, method);

    if ((verb == "info" || verb == "reset") && w.size() == 3) {
        json meta;
        json info = {{"builtin", !imported}, {"words", read_words(words_file).size()}};
        if (imported) {
            const std::string relative = command.option("file");
            if (!relative.empty()) {
                const std::string source = imported_source(places, relative);
                info["missing"] = source.empty() || !exists(source);
                info["file"] = file_name(relative);
            }
            meta = read_meta(places, id);
        } else {
            info["missing"] = files.dict.empty() || !exists(files.dict);
            meta = read_json_file(files.meta);
        }
        if (meta.is_object()) {
            info["format"] = meta.value("format", std::string());
            info["encoding"] = meta.value("encoding", std::string());
            info["warnings"] = meta.value("warnings", json::array());
            info["hasRule"] = meta.contains("encoder") && meta["encoder"].is_object();
            info["entries"] = meta.value("entries", static_cast<std::int64_t>(0));
            // What the file gives: an imported table's as its import wrote them, a built-in
            // table's as the input method reads them while the settings have none.
            info["options"] = options_json(imported ? file_options(meta) : table_file_options(meta));
        } else {
            info["hasRule"] = method == "wubi";
            info["options"] = nullptr;
        }
        if (verb == "reset") {
            if (info["options"].is_null()) return refuse(environment, method == "wubi" ? "bad_request" : "missing");
            return done(environment, {{"options", info["options"]}});
        }
        return done(environment, info);
    }
    if (verb == "export-tsv" && w.size() == 4) {
        std::string error;
        if (!export_tsv(files, words_file, w[3], &error)) return refuse(environment, error);
        return done(environment, {{"path", w[3]}, {"skipped", 0}});
    }
    if (verb == "words" && w.size() == 3) {
        WordCoder coder;
        const bool loaded = load_word_coder(files, &coder);
        return done(environment, {{"words", words_json(read_words(words_file))}, {"hasRule", loaded && coder.encoder.has_value()}});
    }
    if ((verb == "word-code" && w.size() == 4) || (verb == "add-word" && w.size() == 4)) {
        WordCoder coder;
        if (!load_word_coder(files, &coder)) return refuse(environment, "missing");
        if (verb == "word-code") {
            std::string code;
            const std::string error = word_code(coder, w[3], &code);
            if (!error.empty()) return refuse(environment, error);
            return done(environment, {{"code", code}});
        }
        std::vector<TableWord> words = read_words(words_file);
        const std::string error = add_word(coder, words, w[3], command.option("code"));
        if (!error.empty()) return refuse(environment, error);
        if (!write_words(words_file, words)) return refuse(environment, "write");
        return done(environment, {{"words", words_json(words)}});
    }
    if (verb == "delete-word" && w.size() == 5) {
        std::vector<TableWord> words = read_words(words_file);
        const auto it = std::find_if(words.begin(), words.end(),
                                     [&](const TableWord& word) { return word.text == w[3] && word.code == w[4]; });
        if (it == words.end()) return refuse(environment, "missing");
        words.erase(it);
        if (!write_words(words_file, words)) return refuse(environment, "write");
        return done(environment, {{"words", words_json(words)}});
    }
    return usage(environment);
}

}  // namespace

int run(const std::vector<std::string>& args, const Environment& environment) {
    const Command command = parse(args);
    if (command.bad || command.words.empty()) return usage(environment);
    Places places;
    places.user_dir = with_slash(user_data_dir());
    places.cache_dir = with_slash(environment.cache_dir.empty() ? with_slash(local_data_dir()) + "tables" : environment.cache_dir);
    if (places.user_dir == "/") return refuse(environment, "missing", "no user data folder");
    return run_command(command, environment, places);
}

}  // namespace table_tool
}  // namespace cxxime
