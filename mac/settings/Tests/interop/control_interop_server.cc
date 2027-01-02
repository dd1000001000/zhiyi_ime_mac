// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The input method's side of the control channel, for the settings program's interop tests
// (Tests/InteropTests.swift): the real cxxime::ControlServer (ipc/src/control_server_posix.cc,
// control_socket_posix.cc, control_protocol.cc, built from those files as they are) with an
// in-memory configuration, wired like server/src/server_app.cc wires it (the mutation handler
// returns the configuration it applied, the request handler answers kLexiconRequest,
// kUserBackupRequest and kWordListRequest, and a configuration changed elsewhere is published).
// The word list and backup requests go through the real codecs (ipc/src/word_list_control.cc and
// user_backup_control.cc, included below as they are) to small services that read and write the
// files the requests name, the way the input method's services do:
//   word lists: preview/import read the file at `path` (one word per line, "~word" a word whose
//     reading was worked out, "!word" a line of the wrong format, "?word" a word known without its
//     pinyin, "@name" a table that was not found; no file ENOENT, no line kWordListErrorNoWords, a file name kept
//     already kWordListErrorDuplicate); import keeps it as "list-<n>"; list, set_enabled, remove,
//     guessed act on the kept lists (an unknown id ENODATA). Operations "echo" and "slow" (not
//     real ones) echo the request, "slow" after 1.5 s.
//   My words: see my_words_answer. The box "fields" is previewed as lines that set every member.
//   alternatives (Windows 1.9.6): `followers_path` (the engine's own file) is kept with its list, or
//     takes the place of what the list `id` has; query_followers and set_followers read and change
//     that, refused with ESTALE when `revision` is not the current one ("r<n>", another after every
//     change). kListToolsRequest goes to the input method's own ListTools (mac/core/list_tools.cc)
//     over this service, when the engine's archive was built (ZHIYI_INTEROP_TOOLS).
//   backups: inspect/import read the file at `path`, which must start with the line
//     "ZHIYI-INTEROP-BACKUP" (no file ENOENT, another file EILSEQ); export writes that line and the
//     configuration to `path` with the writer the input method's export uses
//     (zhiyi::platform::write_file_atomically, platform/macos/file.cc, built as it is: a temporary
//     file `<path>.tmp.<pid>.<n>` renamed over `path`; its errno when it cannot). What the member
//     "interop_problems" of that configuration holds is what an export or import left out. A request the
//     decoder refuses closes the connection, as the input method does.
// Built by mac/settings/build_settings.sh with /usr/bin/c++; nothing here is part of the product.
//
//   control_interop_server serve <socket-path> <initial-config-json>
//       prints "ready <epoch> <revision>", then reads commands, one per line, on stdin:
//         publish <json>       the configuration changed elsewhere: publish_snapshot
//         dump                 prints "config <json>"
//         counts               prints "counts lexicon=<n> clear_pinyin=<n> clear_wubi=<n> clear_profile=<n>
//                              patches=<n> clear_apps=<n>" (clear_profile: clear_profile_stats with the kind and
//                              resource lexicon_control.cc decode_lexicon_request asks for)
//         lexicon-fail <code>  lexicon results say "failed" with this error code from now on
//         features             prints "features wordlist" (+ " backup" when the backup codec was
//                              built: it needs shared/include on the include path)
//         last-wordlist        prints "wordlist <json>": the last word list request as
//                              decode_word_list_request read it (operation, path, id, enabled; more when set)
//         last-backup          prints "backup <json>": the last backup request as
//                              decode_user_backup_request read it (operation, path, components)
//         quit                 stop() and exit 0
//       The configuration is a JSON object. A merge patch is applied with RFC 7386; afterwards
//       engine.page_size is clamped to 3...9 (what an engine that normalises a value does). A patch
//       with a member "__fail": <code> is refused with that error code.
//   control_interop_server encode <type> <epoch> <revision> <payload-hex>
//       prints the hex of build_control_packet, or "refused"
//   control_interop_server parse <packet-hex>
//       prints "ok <type> <epoch> <revision> <payload-hex>" (parse_control_packet), or "refused"
//   control_interop_server decode-result <payload-hex>
//       prints "ok <succeeded> <error_code>" (decode_control_mutation_result), or "refused"
//   control_interop_server decode-subscribe <payload-hex>
//       prints "ok <process_id> <pointer_size> <reserved>" (decode_control_subscribe), or "refused"
//   control_interop_server path <channel> <temp-dir>
//       prints "path <control_socket_path(channel, temp_dir)>", or "refused" for an empty result
//   control_interop_server reencode-wordlist <payload-hex>
//       prints "ok <json>": decode_word_list_request, then encode_word_list_request of what was
//       read; or "refused" (the decoder refuses it)

#include <cxxime/control_protocol.h>
#include <cxxime/control_server.h>
#include <zhiyi/file.h>

#if ZHIYI_INTEROP_TOOLS
#include <cxxime/word_followers.h>
#include "list_tools.h"
#endif

#include "control_socket_posix.h"

#include <unistd.h>

#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <iostream>
#include <map>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include <json.hpp>

#include <cerrno>
#include <fstream>
#include <sstream>

// The codecs as they are (one translation unit: each .cc has its own parse_operation, so one is
// renamed while it is read).
#define parse_operation word_list_parse_operation
#include "word_list_control.cc"
#undef parse_operation
#if __has_include(<cxxime/user_backup.h>)
#define ZHIYI_INTEROP_BACKUP 1
#include "user_backup_control.cc"
#else
#define ZHIYI_INTEROP_BACKUP 0
#endif

namespace {

using json = nlohmann::json;

std::string to_hex(const std::uint8_t* data, std::size_t size) {
    static const char digits[] = "0123456789abcdef";
    std::string out;
    out.reserve(size * 2);
    for (std::size_t i = 0; i < size; ++i) {
        out.push_back(digits[data[i] >> 4]);
        out.push_back(digits[data[i] & 15]);
    }
    return out;
}

bool from_hex(const std::string& text, std::string* out) {
    if (text.size() % 2 != 0) return false;
    out->clear();
    for (std::size_t i = 0; i < text.size(); i += 2) {
        char* end = nullptr;
        const std::string byte = text.substr(i, 2);
        const long value = std::strtol(byte.c_str(), &end, 16);
        if (end != byte.c_str() + 2) return false;
        out->push_back(static_cast<char>(value));
    }
    return true;
}

std::string hex_arg(int argc, char** argv, int index) {
    // An empty payload is passed as "-".
    if (index >= argc) return "";
    const std::string value = argv[index];
    return value == "-" ? "" : value;
}

struct State {
    std::mutex mutex;
    json config;
    int lexicon_requests = 0;
    int clear_pinyin = 0;
    int clear_wubi = 0;
    int clear_profile = 0;
    int patches = 0;
    int clear_apps = 0;
    unsigned long lexicon_fail = 0;
    std::vector<cxxime::WordListInfo> lists;
    std::vector<std::vector<std::pair<std::string, std::string>>> guessed;  // per kept list
    int next_list = 0;
    int revision = 1;
#if ZHIYI_INTEROP_TOOLS
    std::map<std::string, cxxime::WordFollowerTable> followers;  // by list; "my-zh": My words
#endif
    json last_word_list = nullptr;
    json last_backup = nullptr;
    std::vector<cxxime::MyWordInfo> my_words;  // oldest first
};

// The whole file at `path`; false with errno when it cannot be read.
bool read_file(const std::string& path, std::string* contents, unsigned long* error_code) {
    errno = 0;
    std::FILE* file = std::fopen(path.c_str(), "rb");
    if (!file) {
        *error_code = errno ? static_cast<unsigned long>(errno) : EIO;
        return false;
    }
    contents->clear();
    char chunk[4096];
    std::size_t n = 0;
    while ((n = std::fread(chunk, 1, sizeof chunk, file)) > 0) contents->append(chunk, n);
    std::fclose(file);
    return true;
}

std::string base_name(const std::string& path) {
    const std::size_t slash = path.rfind('/');
    return slash == std::string::npos ? path : path.substr(slash + 1);
}

const char* word_list_operation(cxxime::WordListOperation operation) { return cxxime::operation_name(operation); }

// The words of a line, split at spaces.
std::vector<std::string> words_of(const std::string& line) {
    std::istringstream in(line);
    std::vector<std::string> out;
    std::string word;
    while (in >> word) out.push_back(word);
    return out;
}

bool is_ascii_text(const std::string& text) {
    for (char c : text) {
        if (static_cast<unsigned char>(c) >= 0x80) return false;
    }
    return true;
}

// A line with every member of MyWordLineInfo somewhere, and every status.
std::vector<cxxime::MyWordLineInfo> every_field() {
    std::vector<cxxime::MyWordLineInfo> lines(6);
    for (std::size_t i = 0; i < lines.size(); ++i) {
        lines[i].line = static_cast<std::uint32_t>(i + 1);
        lines[i].language = "zh";
        lines[i].text = "\xE8\xA1\x8C\xE9\x95\xBF";  // 行长
        lines[i].status = "added";
    }
    lines[0].syllables = "hang zhang";
    lines[0].wubi = "tvta";
    lines[0].guessed = true;
    lines[0].pinyin_known = true;
    lines[1].wubi_known = true;
    lines[1].syllables = "xing chang";
    lines[2].language = "en";
    lines[2].text = "say \"hi\"\t\\";
    lines[2].code = "sayhi";
    lines[3].status = "invalid";
    lines[3].problem = "syllable_count";
    lines[4].status = "existing";
    lines[5].status = "in_list";
    return lines;
}

// My words of the input method, small: a line of ASCII is an English word; else the first word is
// the Chinese word (Wubi code "wb"), the others its reading ("~": worked out). set_reading with
// "bad" is refused as not_pinyin; to a reading the word has already, as known.
void my_words_answer(State& state, const cxxime::WordListControlRequest& request,
                     cxxime::WordListControlResult* result) {
    auto fail = [result](std::uint32_t code) {
        result->succeeded = false;
        result->error_code = code;
    };
    auto same = [](const cxxime::MyWordInfo& a, const cxxime::MyWordInfo& b) {
        return a.language == b.language && a.text == b.text &&
               (a.language == "en" || (a.syllables == b.syllables && a.wubi == b.wubi));
    };
    switch (request.operation) {
    case cxxime::WordListOperation::kPreviewWords:
    case cxxime::WordListOperation::kAddWords: {
        if (request.text == "fields") {
            result->lines = every_field();
            return;
        }
        std::istringstream box(request.text);
        std::string line;
        std::vector<cxxime::MyWordInfo> added;
        std::uint32_t number = 0;
        while (std::getline(box, line)) {
            ++number;
            const std::vector<std::string> parts = words_of(line);
            if (parts.empty() || parts[0][0] == '#') continue;
            cxxime::MyWordInfo word;
            if (is_ascii_text(line)) {
                word.language = "en";
                word.text = line;
            } else {
                word.language = "zh";
                word.text = parts[0];
                word.wubi = "wb";
                for (std::size_t i = 1; i < parts.size(); ++i) {
                    if (parts[i] == "~") {
                        word.guessed = true;
                        continue;
                    }
                    if (!word.syllables.empty()) word.syllables += ' ';
                    word.syllables += parts[i];
                }
            }
            cxxime::MyWordLineInfo info;
            info.line = number;
            info.text = word.text;
            info.language = word.language;
            info.syllables = word.syllables;
            info.wubi = word.wubi;
            info.guessed = word.guessed;
            info.status = "added";
            for (const cxxime::MyWordInfo& kept : state.my_words) {
                if (same(kept, word)) info.status = "in_list";
            }
            if (info.status == "added") added.push_back(word);
            result->lines.push_back(info);
        }
        if (result->lines.size() > 100) {
            result->lines.clear();
            fail(cxxime::kWordListErrorTooManyLines);
            return;
        }
        if (request.operation == cxxime::WordListOperation::kAddWords) {
            if (added.empty()) fail(cxxime::kWordListErrorNothingNew);
            state.my_words.insert(state.my_words.end(), added.begin(), added.end());
        }
        return;
    }
    case cxxime::WordListOperation::kQueryWords: {
        std::size_t matched = 0;
        for (auto word = state.my_words.rbegin(); word != state.my_words.rend(); ++word) {
            if (word->text.find(request.query) == std::string::npos) continue;
            if (matched >= request.offset && result->my_words.size() < request.limit) result->my_words.push_back(*word);
            ++matched;
        }
        result->total = matched;
        return;
    }
    case cxxime::WordListOperation::kSetReading:
        for (cxxime::MyWordInfo& word : state.my_words) {
            if (!same(word, request.word)) continue;
            if (request.pinyin == "bad") {
                result->problem = "not_pinyin";
                fail(cxxime::kWordListErrorReading);
            } else if (request.pinyin == word.syllables) {
                fail(cxxime::kWordListErrorReadingKnown);
            } else {
                word.syllables = request.pinyin;
                word.guessed = false;
            }
            return;
        }
        fail(ENODATA);
        return;
    case cxxime::WordListOperation::kRemoveWords: {
        const std::size_t before = state.my_words.size();
        for (const cxxime::MyWordInfo& gone : request.words) {
            for (std::size_t i = 0; i < state.my_words.size();) {
                if (same(state.my_words[i], gone)) {
                    state.my_words.erase(state.my_words.begin() + static_cast<std::ptrdiff_t>(i));
                } else {
                    ++i;
                }
            }
        }
        if (before == state.my_words.size()) fail(ENODATA);
        return;
    }
    default:
        fail(EILSEQ);
        return;
    }
}

// The word list service of the input method, small: see the comment at the top.
bool word_list_answer(State& state, const std::string& payload, std::string* response) {
    cxxime::WordListControlRequest request;
    if (!cxxime::decode_word_list_request(payload, &request)) return false;
    std::lock_guard<std::mutex> lock(state.mutex);
    state.last_word_list = {{"operation", word_list_operation(request.operation)}, {"path", request.path},
                            {"id", request.id}, {"enabled", request.enabled}};
    if (request.more) state.last_word_list["more"] = true;
    cxxime::WordListControlResult result;
    result.operation = request.operation;
    result.succeeded = true;
    auto fail = [&result](unsigned long code) {
        result.succeeded = false;
        result.error_code = static_cast<std::uint32_t>(code);
    };
    std::size_t index = state.lists.size();
    for (std::size_t i = 0; i < state.lists.size(); ++i) {
        if (state.lists[i].id == request.id) index = i;
    }
    const std::string revision = "r" + std::to_string(state.revision);
    result.revision = revision;
    if (!request.revision.empty() && request.revision != revision) {
        fail(ESTALE);
        result.lists = state.lists;
        return cxxime::encode_word_list_result(result, response);
    }
    switch (request.operation) {
    case cxxime::WordListOperation::kList:
        break;
#if ZHIYI_INTEROP_TOOLS
    case cxxime::WordListOperation::kQueryFollowers: {
        std::vector<cxxime::WordFollowerInfo> rows;
        for (const auto& group : state.followers[request.id].groups()) {
            const std::string& word = group.first;
            const int position = state.followers[request.id].position(word);
            if (!request.anchor.empty() ? word != request.anchor : word.find(request.query) == std::string::npos) continue;
            if (group.second.empty() || request.position_only) {
                rows.push_back({word, "", position, group.second.size()});
                continue;
            }
            for (const auto& value : group.second) rows.push_back({word, value, position, group.second.size()});
        }
        result.total = rows.size();
        for (std::size_t i = request.offset; i < rows.size() && i < request.offset + request.limit; ++i) {
            result.followers.push_back(rows[i]);
        }
        break;
    }
    case cxxime::WordListOperation::kSetFollowers: {
        cxxime::WordFollowerTable& table = state.followers[request.id];
        if (!request.position_only && !table.set_values(request.anchor, request.values)) fail(EILSEQ);
        if (result.succeeded && !table.set_position(request.anchor, request.position)) fail(EILSEQ);
        ++state.revision;
        break;
    }
#endif
    case cxxime::WordListOperation::kPreview:
    case cxxime::WordListOperation::kImport: {
        std::string contents;
        unsigned long code = 0;
        if ((!request.path.empty() || request.followers_path.empty()) && !read_file(request.path, &contents, &code)) {
            fail(code);
            break;
        }
        cxxime::WordListInfo info;
#if ZHIYI_INTEROP_TOOLS
        cxxime::WordFollowerTable table;
        if (!request.followers_path.empty()) {
            std::string bytes;
            if (!read_file(request.followers_path, &bytes, &code) || !cxxime::parse_saved_word_followers(bytes, &table)) {
                fail(code ? code : EILSEQ);
                break;
            }
            info.followers = table.size();
            info.groups = table.word_count();
            info.positions = table.position_count();
        }
#endif
        info.file_name = request.name.empty() ? base_name(request.path) : request.name;
        const std::size_t dot = info.file_name.rfind('.');
        info.name = dot == std::string::npos ? info.file_name : info.file_name.substr(0, dot);
        info.format = "pinyin_text";
        info.language = "zh";
        std::vector<std::pair<std::string, std::string>> guessed;
        std::istringstream lines(contents);
        std::string line;
        while (std::getline(lines, line)) {
            if (!line.empty() && line.back() == '\r') line.pop_back();
            if (line.empty()) continue;
            if (line[0] == '@') {
                info.missing_tables.push_back(line.substr(1));
                continue;
            }
            ++info.read;
            if (line[0] == '!') {
                ++info.invalid;
                if (info.skips.empty()) info.skips.push_back({"format", 0, line.substr(1)});
                ++info.skips[0].count;
                continue;
            }
            if (line[0] == '?' && ++info.unused_pinyin.count == 1) info.unused_pinyin.example = line.substr(1);
            ++info.added;
            ++info.pinyin;
            if (line[0] == '~') {
                ++info.guessed;
                guessed.emplace_back(line.substr(1), "a li");
            }
        }
        if (info.read == 0 && info.groups == 0) {
            fail(cxxime::kWordListErrorNoWords);
            result.list = info;
            break;
        }
        for (const cxxime::WordListInfo& kept : state.lists) {
            if (kept.file_name == info.file_name && kept.id != request.id) {
                fail(cxxime::kWordListErrorDuplicate);
                result.existing_name = kept.name;
            }
        }
        if (!result.succeeded) break;
        result.fingerprint = "f" + std::to_string(contents.size());
        if (!request.fingerprint.empty() && request.fingerprint != result.fingerprint) {
            fail(ESTALE);
            break;
        }
        if (request.operation == cxxime::WordListOperation::kImport && index < state.lists.size()) {
            info.id = request.id;
            info.imported_at = "2026-12-08 08:00";
            info.enabled = state.lists[index].enabled;
            state.lists[index] = info;
            state.guessed[index] = guessed;
            ++state.revision;
        } else if (request.operation == cxxime::WordListOperation::kImport) {
            ++state.revision;
            info.id = "list-" + std::to_string(++state.next_list);
            info.imported_at = "2026-12-07 14:30";
            state.lists.push_back(info);
            state.lists.back().skips.clear();
            state.lists.back().missing_tables.clear();
            state.lists.back().unused_pinyin = {};
            state.guessed.push_back(guessed);
        }
#if ZHIYI_INTEROP_TOOLS
        if (request.operation == cxxime::WordListOperation::kImport) state.followers[info.id] = table;
#endif
        result.list = info;
        break;
    }
    case cxxime::WordListOperation::kSetEnabled:
        if (index == state.lists.size()) {
            fail(ENODATA);
        } else {
            state.lists[index].enabled = request.enabled;
        }
        break;
    case cxxime::WordListOperation::kRemove:
        if (index == state.lists.size()) {
            fail(ENODATA);
        } else {
            state.lists.erase(state.lists.begin() + static_cast<std::ptrdiff_t>(index));
            state.guessed.erase(state.guessed.begin() + static_cast<std::ptrdiff_t>(index));
        }
        break;
    case cxxime::WordListOperation::kGuessed:
        if (index == state.lists.size()) {
            fail(ENODATA);
        } else {
            result.words = state.guessed[index];
        }
        break;
    case cxxime::WordListOperation::kPreviewWords:
    case cxxime::WordListOperation::kAddWords:
    case cxxime::WordListOperation::kQueryWords:
    case cxxime::WordListOperation::kSetReading:
    case cxxime::WordListOperation::kRemoveWords:
        my_words_answer(state, request, &result);
        break;
    default:
        fail(EILSEQ);
        break;
    }
    result.lists = state.lists;
    return cxxime::encode_word_list_result(result, response);
}

#if ZHIYI_INTEROP_BACKUP
const char kBackupHeader[] = "ZHIYI-INTEROP-BACKUP\n";

// The backup service of the input method, small: see the comment at the top.
bool backup_answer(State& state, const std::string& payload, std::string* response) {
    cxxime::UserBackupControlRequest request;
    if (!cxxime::decode_user_backup_request(payload, &request)) return false;
    std::lock_guard<std::mutex> lock(state.mutex);
    state.last_backup = {{"operation", cxxime::operation_name(request.operation)}, {"path", request.path},
                         {"components", request.components}};
    cxxime::UserBackupControlResult result;
    result.operation = request.operation;
    unsigned long code = 0;
    std::string contents;
    if (request.operation == cxxime::UserBackupOperation::kExport) {
        contents = std::string(kBackupHeader) + state.config.dump() + "\n";
        int error = 0;
        if (!zhiyi::platform::write_file_atomically(request.path, contents, &error)) {
            code = error ? static_cast<unsigned long>(error) : EIO;
        }
    } else if (read_file(request.path, &contents, &code)) {
        if (contents.rfind(kBackupHeader, 0) != 0) code = EILSEQ;
    }
    result.succeeded = code == 0;
    result.error_code = static_cast<std::uint32_t>(code);
    if (result.succeeded) {
        result.summary.format_version = cxxime::kUserBackupFormatVersion;
        result.summary.components = request.operation == cxxime::UserBackupOperation::kInspect
                                        ? cxxime::kPortableUserBackupComponents
                                        : request.components;
        result.summary.app_version = "interop";
        result.summary.created_at_utc = "2026-12-07T06:30:00Z";
        result.summary.entry_count = 1;
        result.summary.total_size = contents.size();
        if (request.operation == cxxime::UserBackupOperation::kImport) result.imported_count = 1;
        const json config = json::parse(contents.substr(sizeof(kBackupHeader) - 1), nullptr, false);
        if (request.operation != cxxime::UserBackupOperation::kInspect && config.is_object()) {
            result.problems = config.value("interop_problems", cxxime::UserBackupProblems());
        }
    }
    return cxxime::encode_user_backup_result(result, response);
}
#endif

void normalise(json* config) {
    if (config->contains("engine") && (*config)["engine"].is_object() &&
        (*config)["engine"].contains("page_size") && (*config)["engine"]["page_size"].is_number_integer()) {
        long long size = (*config)["engine"]["page_size"].get<long long>();
        if (size < 3) size = 3;
        if (size > 9) size = 9;
        (*config)["engine"]["page_size"] = size;
    }
}

int serve(const std::string& socket_path, const std::string& initial) {
    State state;
    try {
        state.config = json::parse(initial);
    } catch (...) {
        std::cerr << "bad initial configuration\n";
        return 2;
    }
    normalise(&state.config);

#if ZHIYI_INTEROP_TOOLS
    zhiyi::mac::ListTools tools([&state](const std::string& payload, std::string* response) {
        return word_list_answer(state, payload, response);
    });
#endif
    cxxime::ControlServer server;
    const bool started = server.start(
        state.config.dump(),
        [&state](cxxime::UserConfigMutationKind kind, const std::string& payload,
                 std::string* config_json, unsigned long* error_code) {
            std::lock_guard<std::mutex> lock(state.mutex);
            ++state.patches;
            json patch;
            try {
                patch = json::parse(payload);
            } catch (...) {
                *error_code = EILSEQ;
                return false;
            }
            if (patch.is_object() && patch.contains("__fail") && patch["__fail"].is_number_unsigned()) {
                *error_code = patch["__fail"].get<unsigned long>();
                return false;
            }
            if (kind == cxxime::UserConfigMutationKind::kReplace) {
                if (!patch.is_object()) {
                    *error_code = EILSEQ;
                    return false;
                }
                state.config = patch;
            } else {
                state.config.merge_patch(patch);
            }
            normalise(&state.config);
            *config_json = state.config.dump();
            return true;
        },
        [&](cxxime::ControlMessageType request_type, const std::string& payload,
                 cxxime::ControlMessageType* response_type, std::string* response_payload) {
            if (request_type == cxxime::ControlMessageType::kClearAppLanguages) {
                std::lock_guard<std::mutex> lock(state.mutex);
                ++state.clear_apps;
                *response_type = cxxime::ControlMessageType::kMutationResult;
                const cxxime::ControlMutationResult done = {1, 0};
                response_payload->assign(reinterpret_cast<const char*>(&done), sizeof done);
                return true;
            }
#if ZHIYI_INTEROP_TOOLS
            if (request_type == cxxime::ControlMessageType::kListToolsRequest) {
                *response_type = cxxime::ControlMessageType::kListToolsResult;
                *response_payload = tools.handle(payload);
                return true;
            }
#endif
            json request;
            try {
                request = json::parse(payload);
            } catch (...) {
                return false;
            }
            const std::string operation =
                request.contains("operation") && request["operation"].is_string()
                    ? request["operation"].get<std::string>()
                    : std::string();
            if (request_type == cxxime::ControlMessageType::kLexiconRequest) {
                *response_type = cxxime::ControlMessageType::kLexiconResult;
                unsigned long fail = 0;
                {
                    std::lock_guard<std::mutex> lock(state.mutex);
                    ++state.lexicon_requests;
                    fail = state.lexicon_fail;
                    if (operation == "clear" && fail == 0) {
                        const std::string kind = request.value("kind", "");
                        if (kind == "pinyin") ++state.clear_pinyin;
                        if (kind == "wubi") ++state.clear_wubi;
                    }
                    if (operation == "clear_profile_stats" && fail == 0 && request.value("kind", "") == "pinyin" &&
                        request.value("resource", "") == "user_lexicon") {
                        ++state.clear_profile;
                    }
                }
                json result = {{"operation", operation.empty() ? "unknown" : operation},
                               {"succeeded", fail == 0},
                               {"error_code", fail}};
                *response_payload = result.dump();
                return true;
            }
            if (request_type == cxxime::ControlMessageType::kWordListRequest) {
                *response_type = cxxime::ControlMessageType::kWordListResult;
                if (operation == "slow" || operation == "echo") {
                    if (operation == "slow") std::this_thread::sleep_for(std::chrono::milliseconds(1500));
                    json result = {{"operation", operation}, {"succeeded", true}, {"error_code", 0},
                                   {"echo", request}};
                    *response_payload = result.dump();
                    return true;
                }
                return word_list_answer(state, payload, response_payload);
            }
#if ZHIYI_INTEROP_BACKUP
            if (request_type == cxxime::ControlMessageType::kUserBackupRequest) {
                *response_type = cxxime::ControlMessageType::kUserBackupResult;
                return backup_answer(state, payload, response_payload);
            }
#endif
            // A backup request without the backup codec: refused (the server closes the
            // connection), as a backup service that cannot read a request does.
            return false;
        },
        socket_path);
    if (!started) {
        std::cout << "failed " << errno << std::endl;
        return 1;
    }
    const cxxime::ConfigGeneration generation = server.generation();
    std::cout << "ready " << generation.server_epoch << " " << generation.revision << std::endl;

    std::string line;
    while (std::getline(std::cin, line)) {
        if (line.rfind("publish ", 0) == 0) {
            std::string text;
            {
                std::lock_guard<std::mutex> lock(state.mutex);
                try {
                    state.config = json::parse(line.substr(8));
                } catch (...) {
                    std::cout << "bad json" << std::endl;
                    continue;
                }
                text = state.config.dump();
            }
            cxxime::ConfigGeneration published;
            const bool ok = server.publish_snapshot(text, &published);
            std::cout << (ok ? "published " : "publish-failed ") << published.revision << std::endl;
        } else if (line == "dump") {
            std::lock_guard<std::mutex> lock(state.mutex);
            std::cout << "config " << state.config.dump() << std::endl;
        } else if (line == "counts") {
            std::lock_guard<std::mutex> lock(state.mutex);
            std::cout << "counts lexicon=" << state.lexicon_requests << " clear_pinyin=" << state.clear_pinyin
                      << " clear_wubi=" << state.clear_wubi << " clear_profile=" << state.clear_profile
                      << " patches=" << state.patches << " clear_apps=" << state.clear_apps << std::endl;
        } else if (line.rfind("lexicon-fail ", 0) == 0) {
            std::lock_guard<std::mutex> lock(state.mutex);
            state.lexicon_fail = std::strtoul(line.c_str() + 13, nullptr, 10);
            std::cout << "ok" << std::endl;
        } else if (line == "features") {
            std::cout << "features wordlist" << (ZHIYI_INTEROP_BACKUP ? " backup" : "") << std::endl;
        } else if (line == "last-wordlist") {
            std::lock_guard<std::mutex> lock(state.mutex);
            std::cout << "wordlist " << state.last_word_list.dump() << std::endl;
        } else if (line == "last-backup") {
            std::lock_guard<std::mutex> lock(state.mutex);
            std::cout << "backup " << state.last_backup.dump() << std::endl;
        } else if (line == "quit") {
            break;
        }
    }
    server.stop();
    std::cout << "stopped" << std::endl;
    return 0;
}

}  // namespace

int main(int argc, char** argv) {
    if (argc < 2) {
        std::cerr << "usage: see the comment at the top of control_interop_server.cc\n";
        return 2;
    }
    const std::string command = argv[1];
    if (command == "serve" && argc == 4) {
        return serve(argv[2], argv[3]);
    }
    if (command == "encode" && argc >= 5) {
        std::string payload;
        const std::string hex = hex_arg(argc, argv, 5);
        // "big:<n>" makes a payload of n bytes (more than a command line should carry).
        if (hex.rfind("big:", 0) == 0) {
            payload.assign(std::strtoul(hex.c_str() + 4, nullptr, 10), 'x');
        } else if (!from_hex(hex, &payload)) {
            return 2;
        }
        std::vector<std::uint8_t> packet;
        const auto type = static_cast<cxxime::ControlMessageType>(std::strtoul(argv[2], nullptr, 10));
        const cxxime::ConfigGeneration generation = {std::strtoull(argv[3], nullptr, 10),
                                                     std::strtoull(argv[4], nullptr, 10)};
        if (!cxxime::build_control_packet(type, generation, payload.data(), payload.size(), &packet)) {
            std::cout << "refused" << std::endl;
            return 0;
        }
        std::cout << to_hex(packet.data(), packet.size()) << std::endl;
        return 0;
    }
    if (command == "parse" && argc >= 2) {
        std::string packet;
        if (!from_hex(hex_arg(argc, argv, 2), &packet)) return 2;
        cxxime::ControlMessage message;
        if (!cxxime::parse_control_packet(packet.data(), packet.size(), &message)) {
            std::cout << "refused" << std::endl;
            return 0;
        }
        std::cout << "ok " << static_cast<unsigned>(message.type) << " " << message.generation.server_epoch << " "
                  << message.generation.revision << " "
                  << to_hex(reinterpret_cast<const std::uint8_t*>(message.payload.data()), message.payload.size())
                  << std::endl;
        return 0;
    }
    if (command == "path" && argc == 4) {
        const std::string path = cxxime::control_socket_path(std::string(argv[2]), std::string(argv[3]));
        std::cout << (path.empty() ? std::string("refused") : "path " + path) << std::endl;
        return 0;
    }
    if (command == "reencode-wordlist" && argc == 3) {
        std::string payload;
        if (!from_hex(hex_arg(argc, argv, 2), &payload)) return 2;
        cxxime::WordListControlRequest request;
        std::string encoded;
        if (!cxxime::decode_word_list_request(payload, &request) ||
            !cxxime::encode_word_list_request(request, &encoded)) {
            std::cout << "refused" << std::endl;
            return 0;
        }
        std::cout << "ok " << encoded << std::endl;
        return 0;
    }
    if (command == "decode-result" || command == "decode-subscribe") {
        std::string payload;
        if (!from_hex(hex_arg(argc, argv, 2), &payload)) return 2;
        if (command == "decode-result") {
            cxxime::ControlMutationResult result;
            if (!cxxime::decode_control_mutation_result(payload, &result)) {
                std::cout << "refused" << std::endl;
                return 0;
            }
            std::cout << "ok " << result.succeeded << " " << result.error_code << std::endl;
        } else {
            cxxime::ControlSubscribe subscribe;
            if (!cxxime::decode_control_subscribe(payload, &subscribe)) {
                std::cout << "refused" << std::endl;
                return 0;
            }
            std::cout << "ok " << subscribe.process_id << " " << subscribe.pointer_size << " " << subscribe.reserved
                      << std::endl;
        }
        return 0;
    }
    std::cerr << "unknown command\n";
    return 2;
}
