// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// UserBackupService (server/src/user_backup_service.cc, shared/src/user_backup.cc) over a running
// SessionManager, the settings writer and the real dictionaries, each World with a user data
// folder of its own:
//
//  * export, inspect and import of every component, from one World into another (the user
//    lexicon with a character outside the BMP, the candidate order, disabled system words, word
//    lists, custom phrases, settings with the voice sample);
//  * the archive as a file that can be wrong: empty, garbage, cut short at every length, with a
//    byte flipped (CRC and SHA-256 are checked), another format or version, a manifest that lies,
//    entries named "../x" or "/x", duplicates, directories, unknown names, local headers that
//    disagree with the central directory, encrypted or unsupported methods, sizes over the limits
//    (80 MB archive, 64 MB entry);
//  * import is all or nothing: a backup with one bad part changes nothing, and leaves no file;
//  * the errors of the files: a backup that is not there, a directory, no permission, a
//    destination that is missing, read only, a directory, the user's own files (also by a
//    symbolic link, a hard link, another spelling), and a write that runs out of room (the limit
//    of the file size, RLIMIT_FSIZE, with SIGXFSZ ignored: write() answers EFBIG), after which no
//    temporary file is left and the old destination is as it was;
//  * every error code is an errno of ipc/include/cxxime/control_error_codes.h (the test reads the
//    table in that header);
//  * the folders of 1.9.0 (tables, schemes, skins, plugins) file by file: the Finder's files left
//    out, a plugin's program executable again after an import and marked when the backup was
//    downloaded, items already there kept (also on a volume without the exclusive rename), names
//    that clash in case, imports at the same time, the export's own temporary file; and a table
//    the settings tick is opened off the thread that makes the session.
//
// The archives are written by this file, not by the code under test: a zip writer and reader of
// stored entries, and the manifest, so that any single flaw can be made on its own.
//
// Needs the dictionary bundle (ZHIYI_TEST_DATA_DIR, or ctest's fixture).

#include <fcntl.h>
#include <signal.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <dirent.h>
#include <functional>
#include <map>
#include <random>
#include <set>
#include <string>
#include <thread>
#include <vector>

#include <zhiyi/file.h>
#include <zhiyi/sha256.h>
#include <zhiyi/unicode.h>

#include <cxxime/config.h>
#include <cxxime/data_path.h>
#include <cxxime/dict.h>
#include <cxxime/fuzzy_pinyin.h>
#include <cxxime/own_voice.h>
#include <cxxime/profile_stats.h>
#include <cxxime/lexicon_control.h>
#include <cxxime/typo_suppressions.h>
#include <cxxime/skin_manage.h>
#include <cxxime/user_backup.h>
#include <cxxime/user_backup_control.h>
#include <cxxime/word_list_control.h>

#include <json.hpp>

#include "lexicon_control_handler.h"
#include "memory_store.h"
#include "phrase_service.h"
#include "user_backup_service.h"
#include "word_list_service.h"

#include "test_support.h"
#include "watchdog.h"
#include "world_support.h"

#ifndef ZHIYI_ERROR_CODES_H
#error "ZHIYI_ERROR_CODES_H: the path of ipc/include/cxxime/control_error_codes.h"
#endif

namespace {

using namespace world_support;
using namespace cxxime;

// Every component but the device settings: since Windows 1.9.5 no backup has them, and a request for a part
// that a backup lacks is refused.
constexpr std::uint32_t kDevicePart = user_backup_component_flag(UserBackupComponent::kDeviceSettings);
constexpr std::uint32_t kAll = kAllUserBackupComponents & ~kDevicePart;
// 1.9.0: the folders copied file by file (tables, schemes, skins, plugins) are in kAll, and each is
// left out of a backup that has none of its files; the worlds here have none.
constexpr std::uint32_t kFolderParts = user_backup_component_flag(UserBackupComponent::kTables) |
                                       user_backup_component_flag(UserBackupComponent::kSchemes) |
                                       user_backup_component_flag(UserBackupComponent::kSkins) |
                                       user_backup_component_flag(UserBackupComponent::kPlugins);
constexpr std::uint32_t kAllButFolders = kAll & ~kFolderParts;
constexpr std::uint32_t kLexiconPart = user_backup_component_flag(UserBackupComponent::kUserLexicon);
constexpr std::uint32_t kSettingsPart = user_backup_component_flag(UserBackupComponent::kSettings);

const char* const kPairText = "\xF0\xA0\xAE\xB7\xE9\x87\x8E\xE5\xAE\xB6";  // U+20BB7 + 野家

// ---- the table of control_error_codes.h (as in lexicon_control_test.cc) ----

const std::map<std::string, int>& errno_names() {
    static const std::map<std::string, int> names = {
        {"ENOENT", ENOENT},       {"EILSEQ", EILSEQ},     {"EINVAL", EINVAL},
        {"EOVERFLOW", EOVERFLOW}, {"EFBIG", EFBIG},       {"ENOMEM", ENOMEM},
        {"EACCES", EACCES},       {"EROFS", EROFS},       {"ENOSPC", ENOSPC},
        {"EBUSY", EBUSY},         {"EAGAIN", EAGAIN},     {"ETIMEDOUT", ETIMEDOUT},
        {"EADDRINUSE", EADDRINUSE}, {"ENOTSUP", ENOTSUP}, {"ESTALE", ESTALE},
        {"ENODATA", ENODATA},     {"EBADF", EBADF},       {"ECANCELED", ECANCELED},
        {"EIO", EIO},
    };
    return names;
}

const std::set<std::uint32_t>& table_codes() {
    static const std::set<std::uint32_t> codes = [] {
        std::set<std::uint32_t> out;
        const std::string text = read_file(ZHIYI_ERROR_CODES_H);
        const std::size_t begin = text.find("Win32 name");
        const std::size_t end = text.find("These are the values");
        CHECK(begin != std::string::npos && end != std::string::npos && begin < end);
        if (begin == std::string::npos || end == std::string::npos || begin >= end) return out;
        std::size_t line_start = begin;
        while (line_start < end) {
            std::size_t line_end = text.find('\n', line_start);
            if (line_end == std::string::npos || line_end > end) line_end = end;
            const std::string line = text.substr(line_start, line_end - line_start);
            line_start = line_end + 1;
            if (line.compare(0, 2, "//") != 0) continue;
            std::size_t position = 2;
            while (position < line.size()) {
                while (position < line.size() && line[position] == ' ') ++position;
                std::size_t word_end = position;
                while (word_end < line.size() && line[word_end] != ' ' && line[word_end] != ',') ++word_end;
                const auto found = errno_names().find(line.substr(position, word_end - position));
                if (found != errno_names().end()) {
                    out.insert(static_cast<std::uint32_t>(found->second));
                    break;
                }
                position = word_end + 1;
            }
        }
        return out;
    }();
    return codes;
}

// Codes the service sends that the table does not name (a gap of the table or of the
// service): EISDIR from reading a folder as a backup (platform
// read_file) and from replacing a folder by the export (rename), ENOTDIR from a path that goes
// through a file. The test allows exactly these, so that any other value outside the table fails
// it; the Swift side shows an unknown number as a failure with the number (control_error_codes.h).
const std::set<std::uint32_t>& known_gaps() {
    static const std::set<std::uint32_t> gaps = {static_cast<std::uint32_t>(EISDIR),
                                                 static_cast<std::uint32_t>(ENOTDIR)};
    return gaps;
}

std::set<std::uint32_t>& seen_codes() {
    static std::set<std::uint32_t> codes;
    return codes;
}

std::uint32_t seen(std::uint32_t code) {
    seen_codes().insert(code);
    return code;
}

bool in_table_or_gap(std::uint32_t code) {
    return code == 0 || table_codes().count(code) != 0 || known_gaps().count(code) != 0;
}

// ---- a zip writer and reader of stored entries ----

std::uint32_t crc32_of(const std::string& data) {
    static const std::vector<std::uint32_t> table = [] {
        std::vector<std::uint32_t> out(256);
        for (std::uint32_t i = 0; i < 256; ++i) {
            std::uint32_t c = i;
            for (int k = 0; k < 8; ++k) c = (c & 1) ? 0xEDB88320u ^ (c >> 1) : c >> 1;
            out[i] = c;
        }
        return out;
    }();
    std::uint32_t crc = 0xFFFFFFFFu;
    for (const char ch : data) crc = table[(crc ^ static_cast<unsigned char>(ch)) & 0xFF] ^ (crc >> 8);
    return crc ^ 0xFFFFFFFFu;
}

void put16(std::string* out, std::uint32_t value) {
    out->push_back(static_cast<char>(value & 0xFF));
    out->push_back(static_cast<char>((value >> 8) & 0xFF));
}
void put32(std::string* out, std::uint32_t value) {
    put16(out, value & 0xFFFF);
    put16(out, value >> 16);
}

// One file of an archive, and what can be made wrong with it. `data` is what the file holds.
struct ZipEntry {
    std::string name;
    std::string data;
    bool crc_wrong = false;                 // the CRC (local and central) is not the data's
    bool local_name_differs = false;        // the local header names another file
    std::string local_name;
    std::uint16_t flags = 0;
    std::uint16_t method = 0;               // 0 stored; 8: the data is one stored deflate block
    std::int64_t central_uncompressed = -1; // the size the central directory announces
    bool local_crc_zero = false;            // the local header has CRC 0 (the central one is right)
    bool directory = false;
    bool raw_stored = false;                // method 8 with `data` stored as it is (not a stream)
    bool unlisted = false;                  // in the archive, but the manifest does not list it
    bool zeros_compressed = false;          // method 8, `data` (all zero bytes) really compressed
};

std::string deflate_stored(const std::string& data) {
    std::string out;
    out.push_back(1);  // BFINAL, BTYPE 00
    put16(&out, static_cast<std::uint32_t>(data.size()));
    put16(&out, static_cast<std::uint32_t>(~data.size() & 0xFFFF));
    return out + data;
}

// A deflate stream of `count` zero bytes that is much smaller than they are (one block of the
// fixed codes: a literal 0, then matches of 258 bytes at distance 1, about 13 bits each), so that
// an archive under the 80 MB limit can unpack to more than that.
std::string deflate_zeros(std::size_t count) {
    std::string out;
    std::uint32_t bits = 0;
    int used = 0;
    const auto put_bits = [&](std::uint32_t value, int length) {  // least significant bit first
        for (int i = 0; i < length; ++i) {
            bits |= ((value >> i) & 1u) << used;
            if (++used == 8) {
                out.push_back(static_cast<char>(bits));
                bits = 0;
                used = 0;
            }
        }
    };
    const auto put_code = [&](std::uint32_t code, int length) {  // Huffman codes: most significant first
        for (int i = length - 1; i >= 0; --i) put_bits((code >> i) & 1u, 1);
    };
    put_bits(1, 1);  // BFINAL
    put_bits(1, 2);  // BTYPE 01: the fixed codes
    std::size_t left = count;
    if (left > 0) {
        put_code(0x30, 8);  // the literal 0
        --left;
    }
    while (left >= 258) {
        put_code(0xC5, 8);  // length 258 (code 285, no extra bits)
        put_code(0, 5);     // distance 1 (code 0)
        left -= 258;
    }
    for (; left > 0; --left) put_code(0x30, 8);
    put_code(0, 7);  // end of block (256)
    if (used > 0) out.push_back(static_cast<char>(bits));
    return out;
}

std::string build_zip(const std::vector<ZipEntry>& entries, const std::string& comment = {}) {
    std::string out;
    std::string central;
    for (const ZipEntry& entry : entries) {
        const std::string stored = entry.zeros_compressed ? deflate_zeros(entry.data.size())
                                   : entry.method == 8 && !entry.raw_stored ? deflate_stored(entry.data)
                                                                            : entry.data;
        const std::uint32_t crc = entry.crc_wrong ? crc32_of(entry.data) ^ 0x1u : crc32_of(entry.data);
        const std::string local_name = entry.local_name_differs ? entry.local_name : entry.name;
        const std::uint32_t uncompressed = static_cast<std::uint32_t>(entry.data.size());
        const std::uint32_t central_uncompressed = entry.central_uncompressed >= 0
                                                       ? static_cast<std::uint32_t>(entry.central_uncompressed)
                                                       : uncompressed;
        const std::uint32_t offset = static_cast<std::uint32_t>(out.size());
        put32(&out, 0x04034b50);
        put16(&out, 20);
        put16(&out, entry.flags);
        put16(&out, entry.method);
        put16(&out, 0);
        put16(&out, 0x21);  // 1980-01-01
        put32(&out, entry.local_crc_zero ? 0 : crc);
        put32(&out, static_cast<std::uint32_t>(stored.size()));
        put32(&out, uncompressed);
        put16(&out, static_cast<std::uint32_t>(local_name.size()));
        put16(&out, 0);
        out += local_name;
        out += stored;

        put32(&central, 0x02014b50);
        put16(&central, 20);
        put16(&central, 20);
        put16(&central, entry.flags);
        put16(&central, entry.method);
        put16(&central, 0);
        put16(&central, 0x21);
        put32(&central, crc);
        put32(&central, static_cast<std::uint32_t>(stored.size()));
        put32(&central, central_uncompressed);
        put16(&central, static_cast<std::uint32_t>(entry.name.size()));
        put16(&central, 0);
        put16(&central, 0);
        put16(&central, 0);
        put16(&central, 0);
        put32(&central, entry.directory ? 0x10 : 0);
        put32(&central, offset);
        central += entry.name;
    }
    const std::uint32_t central_offset = static_cast<std::uint32_t>(out.size());
    out += central;
    put32(&out, 0x06054b50);
    put16(&out, 0);
    put16(&out, 0);
    put16(&out, static_cast<std::uint32_t>(entries.size()));
    put16(&out, static_cast<std::uint32_t>(entries.size()));
    put32(&out, static_cast<std::uint32_t>(central.size()));
    put32(&out, central_offset);
    put16(&out, static_cast<std::uint32_t>(comment.size()));
    out += comment;
    return out;
}

std::uint32_t get16(const std::string& in, std::size_t at) {
    return static_cast<unsigned char>(in[at]) | (static_cast<std::uint32_t>(static_cast<unsigned char>(in[at + 1])) << 8);
}
std::uint32_t get32(const std::string& in, std::size_t at) { return get16(in, at) | (get16(in, at + 2) << 16); }

// The files of an archive that holds stored entries (what the export writes); empty when it is
// not one.
std::vector<ZipEntry> parse_zip(const std::string& bytes) {
    std::vector<ZipEntry> out;
    if (bytes.size() < 22) return out;
    std::size_t eocd = bytes.size() - 22;
    if (get32(bytes, eocd) != 0x06054b50) return out;
    const std::uint32_t count = get16(bytes, eocd + 10);
    std::size_t at = get32(bytes, eocd + 16);
    for (std::uint32_t i = 0; i < count; ++i) {
        if (at + 46 > bytes.size() || get32(bytes, at) != 0x02014b50) return {};
        const std::uint32_t method = get16(bytes, at + 10);
        const std::uint32_t size = get32(bytes, at + 20);
        const std::uint32_t name_size = get16(bytes, at + 28);
        const std::uint32_t extra_size = get16(bytes, at + 30);
        const std::uint32_t comment_size = get16(bytes, at + 32);
        const std::uint32_t local = get32(bytes, at + 42);
        ZipEntry entry;
        entry.name = bytes.substr(at + 46, name_size);
        if (method != 0 || local + 30 > bytes.size()) return {};
        const std::size_t data_at = local + 30 + get16(bytes, local + 26) + get16(bytes, local + 28);
        if (data_at + size > bytes.size()) return {};
        entry.data = bytes.substr(data_at, size);
        out.push_back(std::move(entry));
        at += 46 + name_size + extra_size + comment_size;
    }
    return out;
}

const char* component_name_of(const std::string& path) {
    UserBackupComponent component;
    return user_backup_component_for_path(path, &component) ? user_backup_component_name(component) : "settings";
}

std::uint32_t component_flag_of(const std::string& path) {
    UserBackupComponent component;
    return user_backup_component_for_path(path, &component) ? user_backup_component_flag(component) : 0;
}

std::string json_text(const std::string& text) { return "\"" + text + "\""; }  // plain ASCII names only

// What a manifest can say wrong. The defaults are what the export writes.
struct ManifestOptions {
    std::string format = "zhiyi-user-backup";
    std::string format_version = "1";      // a JSON value as text
    std::string app_version = "1.0.0";
    std::string created = "2026-01-01T00:00:00Z";
    std::int64_t components_delta = 0;     // added to the component mask
    std::int64_t size_delta = 0;           // added to the size of the first file
    bool wrong_sha_for_first = false;
    bool wrong_component_name_for_first = false;
    bool repeat_first_file = false;
    bool omit_first_file = false;
    bool omit_files = false;
    bool omit_format_version = false;
    std::string extra_file;                // a path listed that is not in the archive
};

std::string make_manifest(const std::vector<ZipEntry>& files, const ManifestOptions& options) {
    std::uint32_t components = 0;
    for (const ZipEntry& file : files) {
        if (!file.unlisted) components |= component_flag_of(file.name);
    }
    std::string out = "{\n  \"format\": " + json_text(options.format) + ",\n";
    if (!options.omit_format_version) out += "  \"format_version\": " + options.format_version + ",\n";
    out += "  \"app_version\": " + json_text(options.app_version) + ",\n";
    out += "  \"created_at_utc\": " + json_text(options.created) + ",\n";
    out += "  \"components\": " + std::to_string(static_cast<std::int64_t>(components) + options.components_delta);
    if (!options.omit_files) {
        out += ",\n  \"files\": [";
        bool first = true;
        const auto add = [&](const ZipEntry& file, bool is_first) {
            if (!first) out += ",";
            first = false;
            std::string sha = zhiyi::platform::sha256_hex(file.data);
            if (is_first && options.wrong_sha_for_first) sha[0] = sha[0] == '0' ? '1' : '0';
            const std::int64_t size = static_cast<std::int64_t>(file.data.size()) + (is_first ? options.size_delta : 0);
            const char* component = is_first && options.wrong_component_name_for_first ? "learning"
                                                                                        : component_name_of(file.name);
            out += "\n    {\"path\": " + json_text(file.name) + ", \"component\": " + json_text(component) +
                   ", \"size\": " + std::to_string(size) + ", \"sha256\": " + json_text(sha) + "}";
        };
        for (std::size_t i = 0; i < files.size(); ++i) {
            if ((i == 0 && options.omit_first_file) || files[i].unlisted) continue;
            add(files[i], i == 0);
        }
        if (options.repeat_first_file && !files.empty()) add(files[0], false);
        if (!options.extra_file.empty()) {
            ZipEntry extra;
            extra.name = options.extra_file;
            add(extra, false);
        }
        out += "\n  ]";
    }
    out += "\n}\n";
    return out;
}

// The archive of these files with the manifest in front of them.
std::string forge(const std::vector<ZipEntry>& files, const ManifestOptions& options = {},
                  const std::string& manifest_name = "manifest.json") {
    std::vector<ZipEntry> all;
    ZipEntry manifest;
    manifest.name = manifest_name;
    manifest.data = make_manifest(files, options);
    all.push_back(std::move(manifest));
    for (const ZipEntry& file : files) all.push_back(file);
    return build_zip(all);
}

ZipEntry file_entry(const std::string& name, const std::string& data) {
    ZipEntry entry;
    entry.name = name;
    entry.data = data;
    return entry;
}

// ---- the service ----

struct Out {
    bool handled = false;
    UserBackupControlResult result;
};

Out run(UserBackupService& service, UserBackupOperation operation, const std::string& path,
        std::uint32_t components = 0) {
    UserBackupControlRequest request;
    request.operation = operation;
    request.path = path;
    request.components = components;
    std::string payload;
    CHECK(encode_user_backup_request(request, &payload));
    Out out;
    std::string response;
    out.handled = service.handle_request(payload, &response);
    if (out.handled) {
        CHECK(decode_user_backup_result(response, &out.result));
        seen(out.result.error_code);
    }
    return out;
}

Out inspect(UserBackupService& service, const std::string& path) {
    return run(service, UserBackupOperation::kInspect, path);
}
Out export_to(UserBackupService& service, const std::string& path, std::uint32_t components = kAll) {
    return run(service, UserBackupOperation::kExport, path, components);
}
Out import_from(UserBackupService& service, const std::string& path, std::uint32_t components = kAll) {
    return run(service, UserBackupOperation::kImport, path, components);
}

std::string temp_name(const std::string& tag) {
    static int counter = 0;
    return root() + "/" + tag + "-" + std::to_string(++counter);
}

std::vector<std::string> files_in(const std::string& dir) {
    std::vector<std::string> names;
    if (DIR* handle = ::opendir(dir.c_str())) {
        while (const dirent* entry = ::readdir(handle)) {
            const std::string name = entry->d_name;
            if (name != "." && name != "..") names.push_back(name);
        }
        ::closedir(handle);
    }
    return names;
}

bool leftover_temporaries(const std::string& dir) {
    for (const std::string& name : files_in(dir)) {
        if (name.find(".tmp.") != std::string::npos) return true;
    }
    return false;
}

// What a World holds that a backup carries, as text, so that two Worlds can be compared.
struct Holdings {
    std::vector<std::string> pinyin_entries;
    std::vector<std::string> wubi_entries;
    std::string config;
    std::string word_lists;
    std::string phrases;
    std::string disabled;
    std::string order;
    bool operator==(const Holdings& other) const {
        return pinyin_entries == other.pinyin_entries && wubi_entries == other.wubi_entries &&
               config == other.config && word_lists == other.word_lists && phrases == other.phrases &&
               disabled == other.disabled && order == other.order;
    }
};

std::vector<std::string> lexicon_entries(SessionManager& mgr, UserDictKind kind) {
    LexiconControlRequest request;
    request.operation = LexiconOperation::kQuery;
    request.kind = kind;
    request.limit = 128;
    std::string payload;
    CHECK(encode_lexicon_request(request, &payload));
    std::string response;
    CHECK(handle_lexicon_control_request(mgr, payload, &response));
    LexiconControlResult result;
    CHECK(decode_lexicon_result(response, &result));
    std::vector<std::string> out;
    for (const auto& entry : result.query.entries) out.push_back(entry.text + "|" + entry.code);
    std::sort(out.begin(), out.end());
    return out;
}

std::string lexicon_call_text(SessionManager& mgr, LexiconControlRequest request) {
    std::string payload;
    CHECK(encode_lexicon_request(request, &payload));
    std::string response;
    CHECK(handle_lexicon_control_request(mgr, payload, &response));
    LexiconControlResult result;
    CHECK(decode_lexicon_result(response, &result));
    std::string out;
    for (const auto& entry : result.query.entries) out += entry.text + "|" + entry.code + ";";
    for (const auto& entry : result.candidate_order.manual_entries) out += entry.text + "|" + entry.code + ";";
    return out;
}

std::string phrases_now() {
    UserBackupProblems problems;
    std::string text = snapshot_custom_phrases(&problems);
    CHECK(problems.empty());
    return text;
}

Holdings holdings(World& world) {
    Holdings out;
    SessionManager& mgr = world.mgr();
    out.pinyin_entries = lexicon_entries(mgr, UserDictKind::PINYIN);
    out.wubi_entries = lexicon_entries(mgr, UserDictKind::WUBI);
    unsigned long error = 0;
    CHECK(world.writer().snapshot_user_config(&out.config, &error));
    out.word_lists = snapshot_word_lists();
    out.phrases = phrases_now();
    LexiconControlRequest disabled;
    disabled.operation = LexiconOperation::kQuery;
    disabled.resource = LexiconResource::kDisabledSystemLexicon;
    disabled.limit = 128;
    out.disabled = lexicon_call_text(mgr, disabled);
    LexiconControlRequest order;
    order.operation = LexiconOperation::kQueryCandidateOrder;
    order.resource = LexiconResource::kManualCandidateOrder;
    order.code = "ni";
    order.limit = 20;
    out.order = lexicon_call_text(mgr, order);
    return out;
}

bool lexicon_ok(SessionManager& mgr, LexiconControlRequest request) {
    std::string payload;
    if (!encode_lexicon_request(request, &payload)) return false;
    std::string response;
    if (!handle_lexicon_control_request(mgr, payload, &response)) return false;
    LexiconControlResult result;
    return decode_lexicon_result(response, &result) && result.succeeded;
}

std::string utf16le_file(const std::string& utf8) {
    std::string out = "\xFF\xFE";
    for (const char16_t unit : zhiyi::platform::utf8_to_utf16(utf8)) {
        out += static_cast<char>(unit & 0xFF);
        out += static_cast<char>(unit >> 8);
    }
    return out;
}

// Fills a World with something of every part of a backup.
void fill(World& world, const std::string& scratch) {
    SessionManager& mgr = world.mgr();
    LexiconControlRequest add;
    add.operation = LexiconOperation::kAdd;
    add.text = kPairText;
    add.code = "jiyejia";
    CHECK(lexicon_ok(mgr, add));
    add.text = "\xE6\xB5\x8B\xE8\xAF\x95\xE8\xAF\x8D";
    add.code = "ceshici";
    CHECK(lexicon_ok(mgr, add));
    add.kind = UserDictKind::WUBI;
    add.text = "\xE6\xB5\x8B\xE8\xAF\x95";
    add.code = "abcd";
    CHECK(lexicon_ok(mgr, add));
    // a disabled system word
    LexiconControlRequest disable;
    disable.operation = LexiconOperation::kDisableSystemEntry;
    disable.resource = LexiconResource::kDisabledSystemLexicon;
    disable.text = "\xE4\xBD\xA0\xE5\xA5\xBD";
    CHECK(lexicon_ok(mgr, disable));
    // a manual order for "ni": the second candidate first
    LexiconControlRequest ask;
    ask.operation = LexiconOperation::kQueryCandidateOrder;
    ask.resource = LexiconResource::kManualCandidateOrder;
    ask.code = "ni";
    ask.limit = 10;
    std::string payload, response;
    CHECK(encode_lexicon_request(ask, &payload));
    CHECK(handle_lexicon_control_request(mgr, payload, &response));
    LexiconControlResult order;
    CHECK(decode_lexicon_result(response, &order));
    CHECK(order.candidate_order.entries.size() >= 2);
    if (order.candidate_order.entries.size() >= 2) {
        LexiconControlRequest set;
        set.operation = LexiconOperation::kSetCandidateOrder;
        set.resource = LexiconResource::kManualCandidateOrder;
        set.code = "ni";
        set.expected_version = order.candidate_order.version;
        const auto& first = order.candidate_order.entries[0];
        const auto& second = order.candidate_order.entries[1];
        set.candidate_order = {{second.text, second.code, second.syllables}, {first.text, first.code, first.syllables}};
        CHECK(lexicon_ok(mgr, set));
    }
    // a word list in UTF-16 and a custom phrase
    WordListService words(&mgr);
    const std::string list_path = scratch + "/words.txt";
    CHECK(write_file(list_path, utf16le_file(std::string(kPairText) + "\tqi ye jia\n"
                                             "\xE6\x99\xBA\xE4\xBB\xA5\xE6\xB5\x8B\xE8\xAF\x95\xE8\xAF\x8D\tzhi yi ce shi ci\n")));
    WordListControlRequest import;
    import.operation = WordListOperation::kImport;
    import.path = list_path;
    std::string list_payload, list_response;
    CHECK(encode_word_list_request(import, &list_payload));
    CHECK(words.handle_request(list_payload, &list_response));
    WordListControlResult list_result;
    CHECK(decode_word_list_result(list_response, &list_result));
    CHECK(list_result.succeeded);
    ::mkdir((world.user_dir() + "/phrases").c_str(), 0700);
    CHECK(write_file(custom_phrases_path(), "zdy,1=" + std::string(kPairText) + "\nwxy,2=\xE6\x88\x91\xE6\x98\xAF\n"));
    load_custom_phrases();
    // settings: two sections a backup carries, and what stays on this computer (user_backup_service.cc): the
    // "privacy" section and the switches profile.enabled, diagnostics.trace_mode, plugins.in_private_boxes
    std::string applied;
    unsigned long error = 0;
    CHECK(world.writer().submit(UserConfigMutationKind::kMergePatch,
                                "{\"engine\":{\"page_size\":5},\"privacy\":{\"experience_program\":true},"
                                "\"profile\":{\"enabled\":false,\"keep_days\":123},"
                                "\"diagnostics\":{\"trace_mode\":\"verbose\"},"
                                "\"plugins\":{\"in_private_boxes\":true}}",
                                &applied, &error));
}

// What fill() leaves, as the import counts it (see test_round_trip_into_another_world).
// The settings of a backup are whole: the sections fill() set (engine, profile), the one a new installation
// begins with (shortcuts: ConfigStore, 1.9.5) and the three the export completes (schema, learning, context:
// ConfigStore::engine_user_json).
constexpr std::uint64_t kCompletedSections = 3;
constexpr std::uint64_t kFilledSettingsSections = 2 + 1 + kCompletedSections;
// The records of the user data (SessionManager::merge_user_data, engine/src/user_data_merge.cc):
// 3 words (2 pinyin, 1 Wubi), the 2 entries of the manual order of "ni", 1 disabled word. The
// learning files are empty.
constexpr std::uint64_t kFilledRecords = 3 + 2 + 1;
constexpr std::uint64_t kFilledImported = kFilledSettingsSections + kFilledRecords + 1 /* word list */ +
                                          2 /* custom phrases */;

// A World with the settings writer (the service needs it) and a service over it.
struct Rig {
    World world;
    UserBackupService service;
    Rig() : world(WorldOptions{false, true, nullptr}), service(&world.mgr(), &world.writer()) {}
};

// The archive the export writes for a filled World, and the filled World's holdings.
struct Exported {
    std::string path;
    std::string bytes;
    Holdings holdings;
};

Exported make_export() {
    Exported out;
    out.path = temp_name("backup") + ".zip";
    Rig rig;
    const std::string scratch = temp_name("scratch");
    ::mkdir(scratch.c_str(), 0700);
    fill(rig.world, scratch);
    out.holdings = holdings(rig.world);
    const Out done = export_to(rig.service, out.path);
    CHECK(done.handled);
    CHECK(done.result.succeeded);
    CHECK(done.result.error_code == 0);
    out.bytes = read_file(out.path);
    return out;
}

// ---- tests ----

void test_round_trip_into_another_world() {
    const Exported exported = make_export();
    CHECK(!exported.bytes.empty());

    // The archive: a manifest and one file for each part, in the layout of user_backup.h.
    const std::vector<ZipEntry> parts = parse_zip(exported.bytes);
    std::set<std::string> names;
    for (const ZipEntry& part : parts) names.insert(part.name);
    for (const char* expected :
         {"manifest.json", "config/settings.json", "lexicon/user_pinyin.tsv",
          "lexicon/user_wubi.tsv", "ranking/candidate_order_pinyin.tsv", "learning/learning_english.json",
          "disabled/disabled_pinyin.tsv", "wordlists/wordlists.json", "phrases/phrases.ini"}) {
        if (names.count(expected) == 0) std::printf("  missing in the archive: %s\n", expected);
        CHECK(names.count(expected) != 0);
    }
    // The manifest is the last entry (Windows 1.9.3: it lists what was really written).
    CHECK(!parts.empty() && parts.back().name == "manifest.json");
    CHECK(names.count("state/input_state.json") == 1);
    CHECK(names.count("state/ai_changes.json") == 0);  // this service has no callbacks for it
    CHECK(names.count("state/own-voice-sample.wav") == 0);  // none was recorded
    CHECK(names.count("config/device.json") == 0);  // since 1.9.5
    for (const std::string& name : names) CHECK(name.find('\\') == std::string::npos);
    for (const ZipEntry& part : parts) {
        // The settings carry nothing of the Privacy page, and not the switch for private boxes.
        if (part.name == "config/settings.json") {
            CHECK(part.data.find("experience_program") == std::string::npos);
            CHECK(part.data.find("privacy") == std::string::npos);
            CHECK(part.data.find("trace_mode") == std::string::npos);
            CHECK(part.data.find("in_private_boxes") == std::string::npos);
            const nlohmann::json settings = nlohmann::json::parse(part.data);
            CHECK(settings.contains("profile") && settings["profile"] == nlohmann::json({{"keep_days", 123}}));
            CHECK(part.data.find("\"version\"") != std::string::npos);  // whole, as Windows writes them
            CHECK(part.data.find("\"context\"") != std::string::npos);
            CHECK(part.data.find("\"page_size\": 5") != std::string::npos);
        }
        if (part.name == "lexicon/user_pinyin.tsv") CHECK(part.data.find(kPairText) != std::string::npos);
    }

    Rig rig;  // a World of its own (a new user data folder)
    const Holdings empty = holdings(rig.world);
    CHECK(empty.pinyin_entries.empty());
    CHECK(empty.phrases.empty());

    const Out inspected = inspect(rig.service, exported.path);
    CHECK(inspected.handled);
    CHECK(inspected.result.succeeded);
    CHECK(inspected.result.error_code == 0);
    CHECK(inspected.result.summary.format_version == kUserBackupFormatVersion);
    CHECK(inspected.result.summary.components == kAllButFolders);
    CHECK(inspected.result.summary.entry_count == parts.size() - 1);
    CHECK(!inspected.result.summary.app_version.empty());
    CHECK(inspected.result.summary.created_at_utc.size() == 20);
    CHECK(holdings(rig.world) == empty);  // looking changes nothing

    const Out imported = import_from(rig.service, exported.path);
    if (!imported.result.succeeded) std::printf("  import: error %u\n", imported.result.error_code);
    CHECK(imported.result.succeeded);
    CHECK(imported.result.error_code == 0);
    // What the settings window shows: how many things were taken and how many were not. The
    // filled World (fill) holds, counted as the service counts them:
    //   settings: 6, one for each section of the merged change (kFilledSettingsSections);
    //   user data: 6 records (3 words, the 2 entries of the order of "ni", 1 disabled word);
    //   word lists: 1 list; custom phrases: 2.
    // Into an empty World everything is taken, nothing is skipped.
    std::printf("  first import: imported %llu, skipped %llu\n",
                static_cast<unsigned long long>(imported.result.imported_count),
                static_cast<unsigned long long>(imported.result.skipped_count));
    CHECK(imported.result.imported_count == kFilledImported);
    CHECK(imported.result.skipped_count == 0);
    // The import says which backup it read: the summary inspect gives.
    CHECK(imported.result.summary.format_version == inspected.result.summary.format_version);
    CHECK(imported.result.summary.components == kAllButFolders);
    CHECK(imported.result.summary.entry_count == inspected.result.summary.entry_count);
    CHECK(imported.result.summary.app_version == inspected.result.summary.app_version);
    CHECK(imported.result.summary.created_at_utc == inspected.result.summary.created_at_utc);
    CHECK(imported.result.summary.total_size == inspected.result.summary.total_size);

    const Holdings after = holdings(rig.world);
    CHECK(after.pinyin_entries == exported.holdings.pinyin_entries);
    CHECK(after.wubi_entries == exported.holdings.wubi_entries);
    CHECK(after.disabled == exported.holdings.disabled);
    CHECK(after.order == exported.holdings.order);
    CHECK(after.phrases == exported.holdings.phrases);
    CHECK(!after.pinyin_entries.empty() && !after.phrases.empty() && !after.disabled.empty());
    CHECK(after.word_lists.find(kPairText) != std::string::npos);
    CHECK(after.config.find("\"page_size\": 5") != std::string::npos);
    CHECK(after.config.find("\"keep_days\": 123") != std::string::npos);
    for (const char* mine : {"experience_program", "trace_mode", "in_private_boxes"}) {
        CHECK(after.config.find(mine) == std::string::npos);
    }

    // Importing the same backup again changes nothing, but the counts are not "all skipped": each
    // part counts by its own rule (written down here and in the README, a question for the
    // settings window rather than a fault):
    //   settings: applied again as one change, its sections count as taken;
    //   user data: each record of the backup replaces the same record (user_data_merge.cc) and
    //     counts as taken; "skipped" there means a record that could not be taken;
    //   word lists: the list is kept already, counted as skipped;
    //   custom phrases: the ones there already are counted nowhere (merge_custom_phrases_backup
    //     reports only what it added).
    const Holdings before_again = holdings(rig.world);
    const Out again = import_from(rig.service, exported.path);
    CHECK(again.result.succeeded);
    std::printf("  second import: imported %llu, skipped %llu\n",
                static_cast<unsigned long long>(again.result.imported_count),
                static_cast<unsigned long long>(again.result.skipped_count));
    CHECK(again.result.imported_count == kFilledSettingsSections + kFilledRecords);
    CHECK(again.result.skipped_count == 1);  // the word list
    CHECK(again.result.summary.created_at_utc == inspected.result.summary.created_at_utc);
    CHECK(holdings(rig.world) == before_again);
}

// Windows 1.8.3: the fuzzy pinyin picks (learning_fuzzy.txt) and the inputs not to correct again
// (learning_typo.txt, issue #64) go into the learning part of a backup, from memory (saved first),
// and an import merges them into the dictionary in use.
void test_fuzzy_and_typo_learning_round_trip() {
    const std::string path = temp_name("learning") + ".zip";
    cxxime::FuzzyGroupUnits units{};
    {
        Rig rig;
        const auto dict = rig.world.mgr().dictionary(UserDictKind::PINYIN);
        CHECK(dict != nullptr);
        if (!dict) return;
        for (int i = 0; i < 6; ++i) dict->fuzzy_picks().add(1, 0);  // the first group, picked fuzzy
        dict->fuzzy_picks().add(0, 2);
        CHECK(dict->typo_suppressions().add("wsihn"));
        units = dict->fuzzy_picks().units();
        const Out done = export_to(rig.service, path, kAll);
        CHECK(done.result.succeeded);
    }
    std::map<std::string, std::string> parts;
    for (const ZipEntry& part : parse_zip(read_file(path))) parts[part.name] = part.data;
    CHECK(parts.count("learning/learning_fuzzy.txt") == 1);
    CHECK(parts.count("learning/learning_typo.txt") == 1);
    CHECK(parts["learning/learning_typo.txt"].find("wsihn") != std::string::npos);

    Rig rig;
    const auto dict = rig.world.mgr().dictionary(UserDictKind::PINYIN);
    CHECK(dict && !dict->typo_suppressions().contains("wsihn"));
    CHECK(dict && dict->fuzzy_picks().units() != units);
    const Out imported = import_from(rig.service, path);
    CHECK(imported.result.succeeded);
    CHECK(dict && dict->typo_suppressions().contains("wsihn"));
    CHECK(dict && dict->fuzzy_picks().units() == units);
    // On disk for the next start.
    CHECK(read_file(rig.world.user_dir() + "/learning_typo.txt").find("wsihn") != std::string::npos);
    CHECK(!read_file(rig.world.user_dir() + "/learning_fuzzy.txt").empty());
    // Clearing the learned data clears them too (SessionManager::clear_candidate_preferences).
    CHECK(rig.world.mgr().clear_candidate_preferences(UserDictKind::PINYIN) == cxxime::IPCStatus::OK);
    CHECK(dict && !dict->typo_suppressions().contains("wsihn"));
    CHECK(dict && dict->fuzzy_picks().units() != units);
    CHECK(read_file(rig.world.user_dir() + "/learning_typo.txt").empty());
    CHECK(read_file(rig.world.user_dir() + "/learning_fuzzy.txt").empty());
}

// learning_fuzzy.txt and learning_typo.txt are optional parts of the learning
// (user_backup_service.cc, kUserDataMappings): an export leaves an empty one out, so that older
// versions still read the backup, and a backup without them (from an older version) still
// imports the learning it has.
void test_optional_fuzzy_and_typo_learning_files() {
    constexpr std::uint32_t kLearningPart = user_backup_component_flag(UserBackupComponent::kLearning);
    // Nothing learned: neither file is in the backup; the required learning files are.
    {
        const Exported exported = make_export();
        std::set<std::string> names;
        for (const ZipEntry& part : parse_zip(exported.bytes)) names.insert(part.name);
        CHECK(names.count("learning/learning_fuzzy.txt") == 0);
        CHECK(names.count("learning/learning_typo.txt") == 0);
        CHECK(names.count("learning/learning_pinyin.tsv") == 1);
        CHECK(names.count("learning/learning_english.json") == 1);
    }
    // Only a typo suppression learned: the empty fuzzy file stays out, the typo file goes in.
    const std::string path = temp_name("typo_only") + ".zip";
    {
        Rig rig;
        const auto dict = rig.world.mgr().dictionary(UserDictKind::PINYIN);
        CHECK(dict != nullptr);
        if (!dict) return;
        CHECK(dict->typo_suppressions().add("wsihn"));
        CHECK(export_to(rig.service, path, kLearningPart).result.succeeded);
    }
    std::vector<ZipEntry> files;
    std::set<std::string> names;
    for (const ZipEntry& part : parse_zip(read_file(path))) {
        names.insert(part.name);
        // An older version's backup of the same learning: no fuzzy or typo file.
        if (part.name != "manifest.json" && part.name != "learning/learning_fuzzy.txt" &&
            part.name != "learning/learning_typo.txt") {
            files.push_back(part);
        }
    }
    CHECK(names.count("learning/learning_fuzzy.txt") == 0);
    CHECK(names.count("learning/learning_typo.txt") == 1);
    CHECK(!files.empty());

    const std::string old_path = temp_name("old_learning") + ".zip";
    CHECK(write_file(old_path, forge(files)));
    Rig rig;
    const auto dict = rig.world.mgr().dictionary(UserDictKind::PINYIN);
    CHECK(dict && dict->typo_suppressions().add("keepme"));
    // The target has fuzzy picks of its own, so that a reset by the import would be seen.
    const cxxime::FuzzyGroupUnits fresh = dict ? dict->fuzzy_picks().units() : cxxime::FuzzyGroupUnits{};
    for (int i = 0; dict && i < 6; ++i) dict->fuzzy_picks().add(1, 0);
    const cxxime::FuzzyGroupUnits units = dict ? dict->fuzzy_picks().units() : cxxime::FuzzyGroupUnits{};
    CHECK(!(units == fresh));
    const Out imported = import_from(rig.service, old_path, kLearningPart);
    CHECK(imported.result.succeeded);
    CHECK(imported.result.summary.components == kLearningPart);
    // What the backup does not have is left as it was.
    CHECK(dict && dict->typo_suppressions().contains("keepme"));
    CHECK(dict && !dict->typo_suppressions().contains("wsihn"));
    CHECK(dict && dict->fuzzy_picks().units() == units);
}

void test_import_merges_with_what_the_world_has() {
    const Exported exported = make_export();
    Rig rig;
    LexiconControlRequest add;
    add.operation = LexiconOperation::kAdd;
    add.text = "\xE6\x88\x91\xE7\x9A\x84\xE8\xAF\x8D";
    add.code = "wodeci";
    CHECK(lexicon_ok(rig.world.mgr(), add));
    CHECK(import_from(rig.service, exported.path, kLexiconPart).result.succeeded);
    const auto entries = lexicon_entries(rig.world.mgr(), UserDictKind::PINYIN);
    CHECK(entries.size() == exported.holdings.pinyin_entries.size() + 1);  // its own word stays
    // the other parts were not asked for: untouched
    CHECK(holdings(rig.world).phrases.empty());
}

void test_selected_components() {
    const Exported exported = make_export();
    Rig rig;
    const std::string path = temp_name("part") + ".zip";
    fill(rig.world, [&] { const std::string d = temp_name("scratch"); ::mkdir(d.c_str(), 0700); return d; }());
    const Out done = export_to(rig.service, path, kLexiconPart);
    CHECK(done.result.succeeded);
    CHECK(done.result.summary.components == kLexiconPart);
    std::set<std::string> names;
    for (const ZipEntry& part : parse_zip(read_file(path))) names.insert(part.name);
    CHECK(names == (std::set<std::string>{"manifest.json", "lexicon/user_pinyin.tsv", "lexicon/user_wubi.tsv"}));

    // a backup of one part cannot give another
    Rig other;
    const Holdings before = holdings(other.world);
    const Out lacking = import_from(other.service, path, kLexiconPart | kSettingsPart);
    CHECK(!lacking.result.succeeded);
    CHECK(seen(lacking.result.error_code) == ENOENT);
    CHECK(holdings(other.world) == before);
    // the part it has can be taken
    CHECK(import_from(other.service, path, kLexiconPart).result.succeeded);
    CHECK(lexicon_entries(other.world.mgr(), UserDictKind::PINYIN) == exported.holdings.pinyin_entries);

    // components the request does not name are not read from the file: no flags is no request
    UserBackupControlRequest nothing;
    nothing.operation = UserBackupOperation::kExport;
    nothing.path = temp_name("nothing") + ".zip";
    nothing.components = 0;
    std::string payload;
    CHECK(!encode_user_backup_request(nothing, &payload));
    CHECK(!file_exists(nothing.path));
}

std::string problems_text(const UserBackupProblems& problems);
std::string forged_with(std::vector<ZipEntry> files, const std::string& name, const std::string& data);
std::vector<ZipEntry> files_of(const std::string& bytes);

// The Privacy page's switches and "plugins in private boxes" stay as they are on each computer (Windows 1.9.5):
// a backup that has them, in its settings or in the device settings of an older version, changes none of them,
// and a whole one (1.9.3 and later) does not remove them.
void test_the_switches_of_this_computer_stay() {
    const Exported exported = make_export();
    const auto config_of = [](Rig& rig) { return nlohmann::json::parse(holdings(rig.world).config); };
    // As an older version wrote it: the switches in the settings, and the part of the device settings.
    std::vector<ZipEntry> files;
    for (const ZipEntry& part : parse_zip(exported.bytes)) {
        if (part.name == "manifest.json") continue;
        ZipEntry changed = part;
        if (part.name == "config/settings.json") {
            changed.data = "{\"engine\":{\"page_size\":6},\"privacy\":{\"experience_program\":true},"
                           "\"profile\":{\"enabled\":true,\"keep_days\":77},"
                           "\"plugins\":{\"in_private_boxes\":true},"
                           "\"diagnostics\":{\"trace_mode\":\"verbose\"}}";
        }
        files.push_back(changed);
    }
    files.push_back(file_entry("config/device.json", "{\"privacy\":{\"experience_program\":true},"
                                                     "\"diagnostics\":{\"trace_mode\":\"verbose\"}}"));
    const std::string old = temp_name("old") + ".zip";
    CHECK(write_file(old, forge(files)));
    const nlohmann::json mine = nlohmann::json::parse(
        R"({"privacy":{"experience_program":false},"profile":{"enabled":false},"diagnostics":{"trace_mode":"off"},)"
        R"("plugins":{"in_private_boxes":false}})");
    for (const std::string& path : {exported.path, old}) {
        const bool whole = path == exported.path;
        {   // This computer has set them: they stay, and the rest comes in.
            Rig rig;
            std::string applied;
            unsigned long error = 0;
            CHECK(rig.world.writer().submit(UserConfigMutationKind::kMergePatch, mine.dump(), &applied, &error));
            CHECK(import_from(rig.service, path, kSettingsPart).result.succeeded);
            const nlohmann::json config = config_of(rig);
            CHECK(config["privacy"] == mine["privacy"]);
            CHECK(config["diagnostics"] == mine["diagnostics"]);
            CHECK(config["plugins"] == mine["plugins"]);
            CHECK(config["profile"] ==
                  nlohmann::json({{"enabled", false}, {"keep_days", whole ? 123 : 77}}));
            CHECK(config["engine"]["page_size"] == (whole ? 5 : 6));
        }
        {   // It has not: nothing of them comes in.
            Rig rig;
            CHECK(import_from(rig.service, path, kSettingsPart).result.succeeded);
            const std::string config = holdings(rig.world).config;
            for (const char* name : {"experience_program", "trace_mode", "in_private_boxes", "\"enabled\""}) {
                CHECK(config.find(name) == std::string::npos);
            }
        }
    }
    // The device settings: an older backup is said to have them, and they are taken without doing anything. One
    // of this version has none.
    Rig rig;
    const Holdings before = holdings(rig.world);
    CHECK(inspect(rig.service, old).result.summary.components == (kAllButFolders | kDevicePart));
    const Out device = import_from(rig.service, old, kDevicePart);
    CHECK(device.result.succeeded && device.result.imported_count == 0);
    const Out none = import_from(rig.service, exported.path, kDevicePart);
    CHECK(!none.result.succeeded && seen(none.result.error_code) == ENOENT);
    CHECK(holdings(rig.world) == before);
}

// A backup from before 1.9.5 without the keys for punctuation and full/half width means the old ones; one that
// says "disabled" means none.
void test_the_switch_keys_of_an_older_backup() {
    const Exported exported = make_export();
    for (const bool older : {true, false}) {
        Rig rig;
        const std::string path = forged_with(
            files_of(exported.bytes), "config/settings.json",
            older ? R"({"engine":{"page_size":5}})"
                  : R"({"shortcuts":{"punct_toggle":"disabled","shape_toggle":"disabled"}})");
        CHECK(import_from(rig.service, path, kSettingsPart).result.succeeded);
        Config config;
        CHECK(config.load(data_path("default.json")) && config.load_user_json(holdings(rig.world).config));
        CHECK(config.punct_toggle_shortcut.enabled() == older && config.shape_toggle_shortcut.enabled() == older);
    }
}

// The voice sample (own_voice.h) goes with the settings (Windows 1.9.5). The one of this computer stays.
void test_the_voice_sample() {
    std::vector<float> theirs(16000 * 10), mine(16000 * 9);
    for (std::size_t i = 0; i < theirs.size(); ++i) theirs[i] = 0.25f * static_cast<float>((i / 40) % 2 ? 1 : -1);
    for (std::size_t i = 0; i < mine.size(); ++i) mine[i] = 0.125f * static_cast<float>((i / 20) % 2 ? 1 : -1);
    const std::string path = temp_name("voice") + ".zip";
    const char kEntry[] = "state/own-voice-sample.wav";
    std::string wav;
    const auto kept = [] {
        std::vector<float> sample;
        return voice::read_own_voice_sample(&sample) ? voice::own_voice_sample_to_wav(sample) : std::string();
    };
    {
        Rig rig;
        CHECK(voice::write_own_voice_sample(theirs));
        wav = kept();
        CHECK(!wav.empty());
        CHECK(export_to(rig.service, path).result.succeeded);
        bool found = false;
        for (const ZipEntry& part : parse_zip(read_file(path))) {
            if (part.name == kEntry) found = part.data == wav;
        }
        CHECK(found);
        // Not with other parts alone.
        const std::string words = temp_name("words") + ".zip";
        CHECK(export_to(rig.service, words, kLexiconPart).result.succeeded);
        for (const ZipEntry& part : parse_zip(read_file(words))) CHECK(part.name != kEntry);
    }
    {
        Rig rig;
        CHECK(kept().empty());
        CHECK(import_from(rig.service, path, kLexiconPart).result.succeeded && kept().empty());
        const Out taken = import_from(rig.service, path, kSettingsPart);
        CHECK(taken.result.succeeded && taken.result.problems.empty() && taken.result.skipped_count == 0);
        CHECK(kept() == wav);
        const std::string file = zhiyi::platform::wide_to_utf8(voice::own_voice_sample_path());
        CHECK(file.compare(0, rig.world.user_dir().size(), rig.world.user_dir()) == 0);  // in this World's folder
        struct stat info = {};
        CHECK(::stat(file.c_str(), &info) == 0 && (info.st_mode & 0077) == 0);  // for the user alone
    }
    {
        Rig rig;
        CHECK(voice::write_own_voice_sample(mine));
        const std::string before = kept();
        const Out out = import_from(rig.service, path, kSettingsPart);
        CHECK(out.result.succeeded && out.result.problems.empty() && out.result.skipped_count == 1);
        CHECK(kept() == before && before != wav);
    }
    {
        Rig rig;
        const Out out = import_from(rig.service, forged_with(files_of(read_file(path)), kEntry, "RIFF?"), kSettingsPart);
        CHECK(out.result.succeeded && kept().empty());
        CHECK(problems_text(out.result.problems) == "broken:own-voice-sample.wav;");
    }
}

// A model plugin the settings choose that is not on this computer: named, and the choice stays in the settings.
void test_plugins_that_are_not_here_are_named() {
    const Exported exported = make_export();
    const std::string path = forged_with(files_of(exported.bytes), "config/settings.json",
                                         R"({"plugins":{"enable":true,"rank":"example.rank","next":"example.next"}})");
    for (const bool here : {false, true}) {
        Rig rig;
        const std::string plugins = rig.world.user_dir() + "/plugins";
        if (here) CHECK(zhiyi::platform::create_directories(plugins + "/example.rank"));
        const Out out = import_from(rig.service, path, kSettingsPart);
        CHECK(out.result.succeeded);
        const std::string problems = problems_text(out.result.problems);
        if (!here) CHECK(problems.find("example.rank") != std::string::npos);
        CHECK(problems.compare(0, 10, "no_plugin:") == 0 && problems.find("example.next") != std::string::npos);
        if (here) CHECK(problems == "no_plugin:example.next;");
        const nlohmann::json config = nlohmann::json::parse(holdings(rig.world).config);
        CHECK(config["plugins"]["rank"] == "example.rank" && config["plugins"]["next"] == "example.next");
    }
}

// A World with nothing of its own: its export leaves the word lists and the custom phrases out
// (there are none: user_backup.h), and that backup is imported with every component asked for,
// as the settings window asks. A part that is really missing is still refused.
void test_a_backup_without_word_lists_or_phrases() {
    constexpr std::uint32_t kListsAndPhrases = user_backup_component_flag(UserBackupComponent::kWordLists) |
                                               user_backup_component_flag(UserBackupComponent::kPhrases);
    Rig empty;
    const std::string path = temp_name("empty") + ".zip";
    const Out done = export_to(empty.service, path, kAll);
    CHECK(done.result.succeeded);
    CHECK(done.result.summary.components == (kAllButFolders & ~kListsAndPhrases));
    std::set<std::string> names;
    std::vector<ZipEntry> files;
    for (const ZipEntry& part : parse_zip(read_file(path))) {
        names.insert(part.name);
        if (part.name != "manifest.json") files.push_back(part);
    }
    CHECK(names.count("config/settings.json") == 1 && names.count("config/device.json") == 0);
    CHECK(names.count("wordlists/wordlists.json") == 0);
    CHECK(names.count("phrases/phrases.ini") == 0);

    {
        Rig other;
        const Holdings before = holdings(other.world);
        const Out all = import_from(other.service, path, kAll);
        if (!all.result.succeeded) std::printf("  import all of a backup without lists: error %u\n", all.result.error_code);
        CHECK(all.result.succeeded);
        CHECK(all.result.error_code == 0);
        CHECK(all.result.summary.components == (kAllButFolders & ~kListsAndPhrases));
        // Nothing but the sections the export completes the settings with, "engine" for the empty list of
        // fuzzy pairs a whole backup without one is read as, and the "shortcuts" of a new installation.
        CHECK(all.result.imported_count == kCompletedSections + 2);
        CHECK(all.result.problems.empty());
        Holdings after = holdings(other.world);
        Config fresh, taken;
        CHECK(fresh.load(data_path("default.json")) && fresh.load_user_json(before.config));
        CHECK(taken.load(data_path("default.json")) && taken.load_user_json(after.config));
        CHECK(fresh.to_user_json() == taken.to_user_json());  // the settings are what they were
        after.config = before.config;
        CHECK(after == before);
        // only the parts it does not have: nothing to take, and no error
        const Out lists = import_from(other.service, path, kListsAndPhrases);
        CHECK(lists.result.succeeded);
        CHECK(lists.result.imported_count == 0 && lists.result.skipped_count == 0);
    }
    {
        // the same backup without the settings: asked for with all, they are missing
        std::vector<ZipEntry> fewer;
        for (const ZipEntry& file : files) {
            if (file.name != "config/settings.json" && file.name.compare(0, 6, "state/") != 0) fewer.push_back(file);
        }
        const std::string lacking = temp_name("lacking") + ".zip";
        CHECK(write_file(lacking, forge(fewer)));
        Rig other;
        const Holdings before = holdings(other.world);
        const Out all = import_from(other.service, lacking, kAll);
        CHECK(!all.result.succeeded);
        CHECK(seen(all.result.error_code) == ENOENT);
        CHECK(holdings(other.world) == before);
        CHECK(import_from(other.service, lacking, kAll & ~kSettingsPart).result.succeeded);
    }
    {
        // The settings writer has stopped (the input method is going away). Since 1.9.0
        // (import_backup, Release 1.9.0 812a2cb2) an import that takes the settings or the tables
        // first reads this computer's settings through the writer (snapshot_user_config), to
        // merge the tables and keep the methods: so even one whose settings change nothing
        // answers ECANCELED now, and takes nothing. 1.8 did not need the writer there.
        const Exported filled = make_export();
        Rig other;
        other.world.writer().stop();
        const Out nothing_to_apply = import_from(other.service, path, kAll);
        CHECK(!nothing_to_apply.result.succeeded);
        CHECK(seen(nothing_to_apply.result.error_code) == ECANCELED);
        // Without the settings the writer is not asked, and the rest goes in. The request still
        // has kTables, but this archive has no table: import_backup drops a folder part the
        // backup has none of (request->components &= ...) before it decides to read the
        // settings, so the tables do not ask the writer either.
        CHECK(import_from(other.service, path, kAll & ~kSettingsPart).result.succeeded);
        const Out with_settings = import_from(other.service, filled.path, kAll);
        CHECK(!with_settings.result.succeeded);
        CHECK(seen(with_settings.result.error_code) == ECANCELED);
        CHECK(lexicon_entries(other.world.mgr(), UserDictKind::PINYIN).empty());
        CHECK(phrases_now().empty());
    }
}

// Windows 1.9.6: the alternatives of the word lists, the phrase templates, how the input state is kept and the key of
// 混输 are in a backup; the applications' own states stay on this computer.
void test_alternatives_and_templates() {
    const std::string settings = R"({"languages":{"memory_scope":"app"},"shortcuts":{"mixed":"Ctrl+Alt+J"}})";
    const std::string path = temp_name("alternatives") + ".zip";
    {
        Rig from;
        std::string applied;
        unsigned long error = 0;
        CHECK(from.world.writer().submit(UserConfigMutationKind::kMergePatch, settings, &applied, &error));
        WordListControlRequest import;
        import.operation = WordListOperation::kImport;
        import.name = "both";
        import.path = temp_name("words") + ".txt";
        import.followers_path = temp_name("groups") + ".zyf";
        CHECK(write_file(import.path, "匀鞭笑阵\tyun bian xiao zhen\n"));
        CHECK(write_file(import.followers_path, "开心\t开心呀呀\n"));
        std::string payload, response;
        WordListControlResult result;
        CHECK(encode_word_list_request(import, &payload));
        CHECK(WordListService(&from.world.mgr()).handle_request(payload, &response));
        CHECK(decode_word_list_result(response, &result) && result.succeeded);
        ::mkdir((from.world.user_dir() + "/phrases").c_str(), 0700);
        CHECK(write_file(custom_phrases_path(),
                         "; 知意输入法快捷短语\nwxy,2=我是\n"
                         R"(; zhiyi-template-v1={"code":"mbyi","outputs":["${upper(word)}"],"position":1,"text":"${let word = \"template\"}"})"
                         "\n"));
        load_custom_phrases();
        ::mkdir((from.world.user_dir() + "/local").c_str(), 0700);
        CHECK(write_file(from.world.user_dir() + "/local/app_languages.json", R"({"version":1,"apps":{}})"));
        CHECK(export_to(from.service, path, kAll).result.succeeded);
    }
    bool settings_seen = false;
    for (const ZipEntry& part : parse_zip(read_file(path))) {
        CHECK(part.name.find("app_languages") == std::string::npos);
        if (part.name != "config/settings.json") continue;
        settings_seen = part.data.find("\"memory_scope\"") != std::string::npos && part.data.find("Ctrl+Alt+J") != std::string::npos;
    }
    CHECK(settings_seen);

    Rig to;
    const Out taken = import_from(to.service, path, kAll);
    CHECK(taken.result.succeeded && taken.result.problems.empty());
    to.world.mgr().wait_for_word_lists();
    const std::string phrases = phrases_now();
    CHECK(phrases.find("zhiyi-template-v1") != std::string::npos && phrases.find("wxy,2=") != std::string::npos);
    const auto offers = [&](const char* keys, const char* word) {
        const std::uint32_t id = zhiyi::mac::start_session(to.world.mgr(), 0).session_id;
        zhiyi::mac::KeyDispatchOutput out;
        for (const char* c = keys; *c; ++c) {
            zhiyi::mac::KeyDispatchInput input;
            input.session_id = id;
            input.event.keycode = static_cast<std::uint32_t>(*c - 'a' + 'A');
            input.was_composing = c != keys;
            out = zhiyi::mac::dispatch_process_key(to.world.mgr(), input);
        }
        bool found = false;
        for (const auto& item : out.presentation.candidates.items) found |= item.text == word;
        zhiyi::mac::end_session(to.world.mgr(), id);
        return found;
    };
    CHECK(offers("kaixin", "开心呀呀"));
    CHECK(offers("yunbianxiaozhen", "匀鞭笑阵"));
    CHECK(offers("mbyi", "TEMPLATE"));
    CHECK(to.world.mgr().app_memory_enabled());
    CHECK(!file_exists(to.world.user_dir() + "/local/app_languages.json"));

    // Once more: nothing twice.
    CHECK(import_from(to.service, path, kAll).result.succeeded);
    CHECK(phrases_now() == phrases);
}

// Every flaw made on its own in an archive built from the parts of a real export (and the
// manifest made again to agree with them, so that the flaw is the only one): inspect and import
// both answer EILSEQ, and the World is as it was.
void test_archives_that_are_wrong() {
    const Exported exported = make_export();
    const std::vector<ZipEntry> parts = parse_zip(exported.bytes);
    std::vector<ZipEntry> files;  // without the manifest
    for (const ZipEntry& part : parts) {
        if (part.name != "manifest.json") files.push_back(part);
    }
    CHECK(files.size() >= 9);

    // the forger is faithful: what it builds from the real parts is read
    Rig rig;
    const Holdings before = holdings(rig.world);
    const auto write_archive = [&](const std::string& bytes) {
        const std::string path = temp_name("forged") + ".zip";
        CHECK(write_file(path, bytes));
        return path;
    };
    {
        const std::string path = write_archive(forge(files));
        const Out good = inspect(rig.service, path);
        if (!good.result.succeeded) std::printf("  the forged archive is not read: error %u\n", good.result.error_code);
        CHECK(good.result.succeeded);
        CHECK(good.result.summary.components == kAllButFolders);
        // the text fields of the manifest at their limit (128 bytes) are read as they are
        ManifestOptions longest;
        longest.app_version = std::string(128, 'v');
        longest.created = std::string(128, 'c');
        const Out at_limit = inspect(rig.service, write_archive(forge(files, longest)));
        CHECK(at_limit.result.succeeded);
        CHECK(at_limit.result.summary.app_version == longest.app_version);
        CHECK(at_limit.result.summary.created_at_utc == longest.created);
    }

    struct Flaw {
        const char* what;
        std::string bytes;
        std::uint32_t error = EILSEQ;
    };
    std::vector<Flaw> flaws;
    const auto with_files = [&](const std::function<void(std::vector<ZipEntry>&)>& change,
                                const ManifestOptions& options = {}) {
        std::vector<ZipEntry> changed = files;
        change(changed);
        return forge(changed, options);
    };
    const auto none = [](std::vector<ZipEntry>&) {};

    flaws.push_back({"empty file", ""});
    flaws.push_back({"one byte", "P"});
    flaws.push_back({"text", "this is not a backup\n"});
    flaws.push_back({"zeros", std::string(4096, '\0')});
    flaws.push_back({"an empty archive", build_zip({})});
    flaws.push_back({"no manifest", build_zip(files)});
    {
        ManifestOptions options;
        options.format = "something-else";
        flaws.push_back({"another format", with_files(none, options)});
        options = {};
        options.format_version = "2";
        flaws.push_back({"version 2", with_files(none, options)});
        options.format_version = "0";
        flaws.push_back({"version 0", with_files(none, options)});
        options.format_version = "-1";
        flaws.push_back({"version -1", with_files(none, options)});
        options.format_version = "4294967295";
        flaws.push_back({"version 2^32-1", with_files(none, options)});
        options.format_version = "null";
        flaws.push_back({"version null", with_files(none, options)});
        options.format_version = "\"1\"";
        flaws.push_back({"version as a string", with_files(none, options)});
        options = {};
        options.omit_format_version = true;
        flaws.push_back({"no version", with_files(none, options)});
        options = {};
        options.app_version = "";
        flaws.push_back({"no app version", with_files(none, options)});
        options = {};
        options.created = std::string(200, 'x');
        flaws.push_back({"a very long date", with_files(none, options)});
        options = {};
        options.created = std::string(129, 'x');
        flaws.push_back({"a date one byte over 128", with_files(none, options)});
        options = {};
        options.app_version = std::string(200, 'x');
        flaws.push_back({"a very long app version", with_files(none, options)});
        options.app_version = std::string(129, 'x');
        flaws.push_back({"an app version one byte over 128", with_files(none, options)});
        options = {};
        options.omit_files = true;
        flaws.push_back({"no list of files", with_files(none, options)});
        options = {};
        options.wrong_sha_for_first = true;
        flaws.push_back({"a SHA-256 that is not the file's", with_files(none, options)});
        options = {};
        options.size_delta = 1;
        flaws.push_back({"a size that is not the file's", with_files(none, options)});
        options = {};
        options.wrong_component_name_for_first = true;
        flaws.push_back({"a component that is not the file's", with_files(none, options)});
        options = {};
        options.components_delta = 1 << 20;
        flaws.push_back({"a component mask with an unknown bit", with_files(none, options)});
        options = {};
        options.components_delta = -static_cast<std::int64_t>(kLexiconPart);
        flaws.push_back({"a component mask that lacks one the files have", with_files(none, options)});
        options = {};
        options.repeat_first_file = true;
        flaws.push_back({"a file listed twice", with_files(none, options)});
        options = {};
        options.omit_first_file = true;
        flaws.push_back({"a file not listed", with_files(none, options)});
        options = {};
        options.extra_file = "lexicon/user_wubi.tsv";
        flaws.push_back({"a file listed that is listed already", with_files(none, options)});
        options = {};
        options.extra_file = "learning/learning_pinyin.tsv";
        flaws.push_back({"a file listed that is not in the archive", with_files(none, options)});
    }
    // An entry of a path the format once had (kept for old backups, never read) that the manifest
    // does not list: only the count of the manifest's files against the archive's entries sees it
    // (the mask and the completeness of the components are as they should be).
    flaws.push_back({"an entry of a retired path that the manifest does not list", with_files([](auto& list) {
                         ZipEntry extra = file_entry("learning/learning_composition.tsv", "old\tsentence\t1\n");
                         extra.unlisted = true;
                         list.push_back(extra);
                     })});
    // The same with a path nothing knows: two checks refuse it (the name is not a known path; the
    // count of files), and the one test cannot tell them apart: a mutation of both is needed.
    flaws.push_back({"an entry of an unknown path that the manifest does not list", with_files([](auto& list) {
                         ZipEntry extra = file_entry("lexicon/evil.tsv", "x\ty\t1\n");
                         extra.unlisted = true;
                         list.push_back(extra);
                     })});
    flaws.push_back({"one file of a component missing (the other is there)", with_files([](auto& list) {
                         list.erase(std::remove_if(list.begin(), list.end(),
                                                   [](const ZipEntry& e) { return e.name == "lexicon/user_wubi.tsv"; }),
                                    list.end());
                         // the manifest is made from what is left, so the mask still has the lexicon
                         // and the lexicon lacks a part
                     })});
    flaws.push_back({"a file added that no component has", with_files([](auto& list) {
                         list.push_back(file_entry("notes.txt", "hello"));
                     })});
    for (const char* name : {"../evil.tsv", "/etc/evil", "lexicon/../../evil", "lexicon/user_pinyin.tsv/../../x",
                             "./lexicon/user_pinyin.tsv", "lexicon//user_pinyin.tsv", "Lexicon/user_pinyin.tsv",
                             "lexicon\\user_pinyin.tsv", "lexicon/user_pinyin.tsv ", "C:/evil", "~/evil",
                             "lexicon/user_pinyin.tsv\x01", ""}) {
        const std::string label = std::string("an entry named ") + (*name ? name : "(nothing)");
        static std::vector<std::string> labels;
        labels.push_back(label);
        flaws.push_back({labels.back().c_str(), with_files([&](auto& list) { list.push_back(file_entry(name, "x")); })});
    }
    flaws.push_back({"the first file renamed to a path outside", with_files([](auto& list) { list[0].name = "../x"; })});
    flaws.push_back({"a directory entry", with_files([](auto& list) {
                         ZipEntry directory = file_entry("lexicon/", "");
                         directory.directory = true;
                         list.push_back(directory);
                     })});
    flaws.push_back({"the same entry twice in the archive", with_files([](auto& list) { list.push_back(list[0]); })});
    flaws.push_back({"a manifest twice", [&] {
                         std::vector<ZipEntry> all;
                         all.push_back(file_entry("manifest.json", make_manifest(files, {})));
                         all.push_back(file_entry("manifest.json", make_manifest(files, {})));
                         for (const ZipEntry& file : files) all.push_back(file);
                         return build_zip(all);
                     }()});
    // A name in the central directory with a NUL inside ("lexicon/user_pinyin.tsv\0x"): read as a
    // C string it is a known path, and the local header names that path; only the length of the
    // central name (shared/src/user_backup.cc, mz_zip_reader_get_filename) tells them apart.
    flaws.push_back({"a central name with a NUL inside", [&] {
                         std::vector<ZipEntry> all;
                         all.push_back(file_entry("manifest.json", make_manifest(files, {})));
                         for (const ZipEntry& file : files) all.push_back(file);
                         ZipEntry& first = all[1];
                         first.local_name_differs = true;
                         first.local_name = first.name;
                         first.name += std::string("\0x", 2);
                         return build_zip(all);
                     }()});
    flaws.push_back({"a CRC that is not the data's", with_files([](auto& list) { list[0].crc_wrong = true; })});
    flaws.push_back({"a local header with another name", with_files([](auto& list) {
                         list[0].local_name_differs = true;
                         list[0].local_name = "../" + list[0].name.substr(0, list[0].name.size() - 3);
                         list[0].local_name.resize(list[0].name.size());
                     })});
    flaws.push_back({"a local header with the CRC 0", with_files([](auto& list) { list[0].local_crc_zero = true; })});
    flaws.push_back({"an encrypted entry", with_files([](auto& list) { list[0].flags = 1; })});
    flaws.push_back({"a method that is not supported (bzip2)", with_files([](auto& list) { list[0].method = 12; })});
    flaws.push_back({"a method that is not known", with_files([](auto& list) { list[0].method = 99; })});
    flaws.push_back({"a deflated entry that is not a deflate stream", with_files([](auto& list) {
                         list[0].method = 8;
                         list[0].raw_stored = true;  // the bytes are the file's own, not a stream
                     })});
    flaws.push_back({"a deflated entry with a reserved block type", with_files([](auto& list) {
                         list[0].method = 8;
                         list[0].raw_stored = true;
                         list[0].data = std::string("\x07\xFF\xFF\xFF", 4);  // BTYPE 11
                     })});
    flaws.push_back({"an entry that announces 65 MB and holds a few bytes", with_files([](auto& list) {
                         list[0].central_uncompressed = 65 * 1024 * 1024;
                     })});
    flaws.push_back({"an entry that announces 4 GB", with_files([](auto& list) {
                         list[0].central_uncompressed = 0xFFFFFFFFll;
                     })});
    flaws.push_back({"settings that are not JSON", with_files([](auto& list) {
                         for (ZipEntry& entry : list) {
                             if (entry.name == "config/settings.json") entry.data = "{not json";
                         }
                     })});
    flaws.push_back({"settings that are an array", with_files([](auto& list) {
                         for (ZipEntry& entry : list) {
                             if (entry.name == "config/settings.json") entry.data = "[1,2,3]";
                         }
                     })});
    // What inspect knows (the archive and its manifest) and what only import knows (the contents
    // of the parts: they are checked by the parts' owners) differ: the first group fails at
    // inspect, the second only at import.
    // Of the contents only the settings refuse the whole import: the other parts are left out one
    // by one and named (test_a_broken_part_is_left_out_and_named).
    const std::set<std::string> content_flaws = {"settings that are not JSON", "settings that are an array"};
    for (const Flaw& flaw : flaws) {
        const std::string path = write_archive(flaw.bytes);
        const bool content = content_flaws.count(flaw.what) != 0;
        const Out looked = inspect(rig.service, path);
        const Out imported = import_from(rig.service, path);
        if (looked.result.succeeded != content || imported.result.succeeded ||
            imported.result.error_code != flaw.error || (!content && looked.result.error_code != flaw.error)) {
            std::printf("  %s: inspect %d/%u, import %d/%u\n", flaw.what, looked.result.succeeded,
                        looked.result.error_code, imported.result.succeeded, imported.result.error_code);
        }
        CHECK(looked.handled && imported.handled);
        CHECK(looked.result.succeeded == content);  // contents are not looked at by inspect
        if (!content) CHECK(seen(looked.result.error_code) == flaw.error);
        CHECK(!imported.result.succeeded);
        CHECK(seen(imported.result.error_code) == flaw.error);
        CHECK(holdings(rig.world) == before);  // nothing was taken, not even the parts before the bad one
    }
    // Nothing the archives name was made outside the user data folder or in it.
    CHECK(!file_exists(root() + "/evil.tsv"));
    CHECK(!file_exists(root() + "/evil"));
    CHECK(!file_exists("/etc/evil"));
    CHECK(!file_exists(rig.world.user_dir() + "/../evil"));
    CHECK(!file_exists(rig.world.user_dir() + "/evil"));
    CHECK(!leftover_temporaries(rig.world.user_dir()));
    CHECK(holdings(rig.world) == before);
}

// What the reader accepts that a stricter one would not. None of it can hurt (the export never
// makes such a file, and what the reader takes is still checked part by part), but each is a
// choice, so each is written down here: when one is tightened, this test says so.
void test_what_the_reader_accepts_that_it_need_not() {
    const Exported exported = make_export();
    std::vector<ZipEntry> files;
    for (const ZipEntry& part : parse_zip(exported.bytes)) {
        if (part.name != "manifest.json") files.push_back(part);
    }
    Rig rig;
    const auto write_archive = [&](const std::string& bytes) {
        const std::string path = temp_name("lenient") + ".zip";
        CHECK(write_file(path, bytes));
        return path;
    };
    // a backup of nothing: the export refuses to write one, inspect reads it
    {
        const std::string path = write_archive(build_zip({file_entry("manifest.json", make_manifest({}, {}))}));
        const Out out = inspect(rig.service, path);
        CHECK(out.result.succeeded);
        CHECK(out.result.summary.components == 0);
        CHECK(out.result.summary.entry_count == 0);
        const Out imported = import_from(rig.service, path, kLexiconPart);
        CHECK(!imported.result.succeeded);
        CHECK(seen(imported.result.error_code) == ENOENT);  // it has none of what was asked
    }
    // a version that is not an integer 1 but reads as 1 (2^32 + 1 as 32 bits; 1.5 cut)
    for (const char* version : {"4294967297", "1.5", "1.9999"}) {
        ManifestOptions options;
        options.format_version = version;
        const std::string path = write_archive(forge(files, options));
        const Out out = inspect(rig.service, path);
        if (!out.result.succeeded) std::printf("  version %s is refused now (good: remove it from this test)\n", version);
        CHECK(out.result.succeeded);
        CHECK(out.result.summary.format_version == 1);
    }
    // an entry of a retired path (a backup of an older version) that the manifest lists is read
    // and left out of what is taken
    {
        std::vector<ZipEntry> with_old = files;
        with_old.push_back(file_entry("learning/learning_composition.tsv", "old\tsentence\t1\n"));
        const std::string path = write_archive(forge(with_old));
        const Out out = inspect(rig.service, path);
        CHECK(out.result.succeeded);
        CHECK(out.result.summary.entry_count == files.size());
        CHECK(import_from(rig.service, path, kAll).result.succeeded);
        CHECK(!file_exists(rig.world.user_dir() + "/learning/learning_composition.tsv"));
    }
    // bytes after the end of the archive
    {
        const std::string path = write_archive(forge(files) + std::string(100, 'x'));
        CHECK(inspect(rig.service, path).result.succeeded);
    }
    // a backup that lacks a part (here the settings) is a backup: it gives what it has
    {
        std::vector<ZipEntry> fewer;
        for (const ZipEntry& file : files) {
            // (state/ belongs to the settings: a backup with it and without the settings is not whole)
            if (file.name != "config/settings.json" && file.name.compare(0, 6, "state/") != 0) {
                fewer.push_back(file);
            }
        }
        const std::string path = write_archive(forge(fewer));
        const Out out = inspect(rig.service, path);
        CHECK(out.result.succeeded);
        CHECK(out.result.summary.components == (kAllButFolders & ~kSettingsPart));
        const Holdings before = holdings(rig.world);
        const Out all = import_from(rig.service, path, kAll);
        CHECK(!all.result.succeeded);
        CHECK(seen(all.result.error_code) == ENOENT);
        CHECK(holdings(rig.world) == before);
        CHECK(import_from(rig.service, path, kAll & ~kSettingsPart).result.succeeded);
    }
    // settings with a value of the wrong type: the loader ignores what it does not take, so the
    // import goes through
    {
        std::vector<ZipEntry> changed = files;
        for (ZipEntry& file : changed) {
            if (file.name == "config/settings.json") file.data = "{\"engine\":{\"page_size\":\"many\"},\"layout\":12}";
        }
        const std::string path = write_archive(forge(changed));
        Rig other;
        const Out out = import_from(other.service, path, kSettingsPart);
        // taken and kept as they are in the user's file, though no setting reads them ...
        CHECK(out.result.succeeded);
        const std::string stored = holdings(other.world).config;
        CHECK(stored.find("\"many\"") != std::string::npos);
        // ... and the loader ignores what it does not take: the page size is the default's
        Config reloaded;
        CHECK(reloaded.load(data_path("default.json")));
        const int default_page_size = reloaded.page_size;
        CHECK(reloaded.load_user_json(stored));
        CHECK(reloaded.page_size == default_page_size);
    }
}

// The size limits of one entry (64 MiB) and of the manifest (32 MiB since 1.9.0, which lists up to
// 50000 entries: shared/src/user_backup.cc kMaxManifestSize) are checked on the sizes the
// archive announces, with entries that really are that large: at the limit is read, one byte
// more is not. (An entry that only announces a size is caught by the unpacking either way.)
void test_the_size_limits_of_an_entry_and_the_manifest() {
    const Exported exported = make_export();
    std::vector<ZipEntry> files;
    for (const ZipEntry& part : parse_zip(exported.bytes)) {
        if (part.name != "manifest.json") files.push_back(part);
    }
    Rig rig;
    const Holdings before = holdings(rig.world);
    const std::string dir = temp_name("limits");
    ::mkdir(dir.c_str(), 0700);
    const std::string path = dir + "/limit.zip";
    const auto with_big_entry = [&](std::size_t size) {
        std::vector<ZipEntry> changed = files;
        for (ZipEntry& file : changed) {
            if (file.name == "lexicon/user_wubi.tsv") file.data.assign(size, '\0');
        }
        return forge(changed);
    };
    {  // exactly 64 MiB: read (its contents are not looked at by inspect)
        CHECK(write_file(path, with_big_entry(static_cast<std::size_t>(kMaxUserBackupEntrySize))));
        const Out out = inspect(rig.service, path);
        if (!out.result.succeeded) std::printf("  64 MiB entry: error %u\n", out.result.error_code);
        CHECK(out.result.succeeded);
    }
    {  // one byte more: not a backup, to inspect and to import
        CHECK(write_file(path, with_big_entry(static_cast<std::size_t>(kMaxUserBackupEntrySize) + 1)));
        const Out out = inspect(rig.service, path);
        CHECK(!out.result.succeeded);
        CHECK(seen(out.result.error_code) == EILSEQ);
        const Out imported = import_from(rig.service, path);
        CHECK(!imported.result.succeeded);
        CHECK(seen(imported.result.error_code) == EILSEQ);
    }
    ::unlink(path.c_str());
    const auto with_manifest_of = [&](std::size_t size) {
        std::vector<ZipEntry> all;
        ZipEntry manifest;
        manifest.name = "manifest.json";
        manifest.data = make_manifest(files, {});
        CHECK(manifest.data.size() < size);
        manifest.data.append(size - manifest.data.size(), ' ');  // JSON allows the blanks
        all.push_back(std::move(manifest));
        for (const ZipEntry& file : files) all.push_back(file);
        return build_zip(all);
    };
    {
        constexpr std::size_t kManifestLimit = 32 * 1024 * 1024;
        CHECK(write_file(path, with_manifest_of(kManifestLimit)));
        CHECK(inspect(rig.service, path).result.succeeded);
        CHECK(write_file(path, with_manifest_of(kManifestLimit + 1)));
        const Out out = inspect(rig.service, path);
        CHECK(!out.result.succeeded);
        CHECK(seen(out.result.error_code) == EILSEQ);
        CHECK(seen(import_from(rig.service, path).result.error_code) == EILSEQ);
    }
    ::unlink(path.c_str());
    CHECK(holdings(rig.world) == before);
}

// The 80 MB limit on what the entries read into memory unpack to, together (shared/src/
// user_backup.cc, memory_total; since 1.9.0 the manifest and the "files/" entries are not counted):
// two entries that each keep the 64 MiB limit, compressed so that the archive itself is small,
// which together with the rest unpack to exactly 80 MiB are read; one byte more is not. Then the
// export's own limits (valid_entries), on the writer that the export uses: an entry over 64 MiB,
// or entries over 80 MiB together, are refused before an archive is made, and nothing is written.
void test_the_total_size_limits() {
    const Exported exported = make_export();
    std::vector<ZipEntry> files;
    for (const ZipEntry& part : parse_zip(exported.bytes)) {
        if (part.name != "manifest.json") files.push_back(part);
    }
    Rig rig;
    const Holdings before = holdings(rig.world);
    const std::string dir = temp_name("total");
    ::mkdir(dir.c_str(), 0700);
    const std::string path = dir + "/total.zip";

    // Every entry unpacked, the manifest aside.
    const auto with_total = [&](std::uint64_t total) {
        std::vector<ZipEntry> changed = files;
        std::size_t first = changed.size(), second = changed.size();
        for (std::size_t i = 0; i < changed.size(); ++i) {
            if (changed[i].name == "lexicon/user_wubi.tsv") first = i;
            if (changed[i].name == "learning/learning_wubi.tsv") second = i;
        }
        CHECK(first < changed.size() && second < changed.size());
        if (first >= changed.size() || second >= changed.size()) return std::string();
        for (const std::size_t i : {first, second}) {
            changed[i].method = 8;
            changed[i].zeros_compressed = true;
            changed[i].data.assign(1, '\0');
        }
        std::uint64_t others = 0;
        for (std::size_t i = 0; i < changed.size(); ++i) {
            if (i != first && i != second) others += changed[i].data.size();
        }
        const std::uint64_t first_size = kMaxUserBackupEntrySize;
        const std::uint64_t second_size = total - others - first_size;
        changed[first].data.assign(first_size, '\0');
        changed[second].data.assign(second_size, '\0');
        CHECK(second_size < kMaxUserBackupEntrySize);
        std::uint64_t unpacked = 0;
        for (const ZipEntry& file : changed) unpacked += file.data.size();
        CHECK(unpacked == total);
        return forge(changed);
    };
    {  // exactly the limit: read
        const std::string bytes = with_total(kMaxUserBackupArchiveSize);
        CHECK(bytes.size() < 4 * 1024 * 1024);  // the archive is small; what it unpacks to is not
        CHECK(write_file(path, bytes));
        const Out out = inspect(rig.service, path);
        if (!out.result.succeeded) std::printf("  80 MiB unpacked: error %u\n", out.result.error_code);
        CHECK(out.result.succeeded);
    }
    {  // one byte more: not a backup, to inspect and to import
        CHECK(write_file(path, with_total(kMaxUserBackupArchiveSize + 1)));
        const Out out = inspect(rig.service, path);
        if (out.result.succeeded) std::printf("  80 MiB + 1 unpacked was read\n");
        CHECK(!out.result.succeeded);
        CHECK(seen(out.result.error_code) == EILSEQ);
        const Out imported = import_from(rig.service, path);
        CHECK(!imported.result.succeeded);
        CHECK(seen(imported.result.error_code) == EILSEQ);
    }
    ::unlink(path.c_str());
    CHECK(holdings(rig.world) == before);

    // The writer's limits.
    const std::string written = dir + "/written.zip";
    const std::wstring wide = zhiyi::platform::utf8_to_wide(written);
    const auto lexicon = [](std::uint64_t pinyin_size, std::uint64_t wubi_size) {
        std::vector<UserBackupEntry> entries(2);
        entries[0].component = UserBackupComponent::kUserLexicon;
        entries[0].path = "lexicon/user_pinyin.tsv";
        entries[0].contents.assign(pinyin_size, 'x');
        entries[1].component = UserBackupComponent::kUserLexicon;
        entries[1].path = "lexicon/user_wubi.tsv";
        entries[1].contents.assign(wubi_size, 'x');
        return entries;
    };
    {  // an entry of exactly 64 MiB is written, and read back
        unsigned long error = 0;
        UserBackupSummary summary;
        CHECK(write_user_backup_archive(wide, lexicon(kMaxUserBackupEntrySize, 1), &summary, &error));
        CHECK(error == 0);
        CHECK(summary.total_size == kMaxUserBackupEntrySize + 1);
        CHECK(inspect(rig.service, written).result.succeeded);
        ::unlink(written.c_str());
    }
    {  // one byte more: refused as data that is not valid, nothing written
        unsigned long error = 0;
        UserBackupSummary summary;
        const bool done = write_user_backup_archive(wide, lexicon(kMaxUserBackupEntrySize + 1, 1), &summary, &error);
        if (done) std::printf("  an entry of 64 MiB + 1 was written\n");
        CHECK(!done);
        CHECK(seen(static_cast<std::uint32_t>(error)) == EILSEQ);
        CHECK(!file_exists(written));
        CHECK(!leftover_temporaries(dir));
    }
    {  // each entry within 64 MiB, together one byte over 80 MiB: refused before the archive is
       // made (EILSEQ)
        unsigned long error = 0;
        UserBackupSummary summary;
        const bool done = write_user_backup_archive(
            wide, lexicon(kMaxUserBackupEntrySize, kMaxUserBackupArchiveSize - kMaxUserBackupEntrySize + 1),
            &summary, &error);
        CHECK(!done);
        if (error != EILSEQ) std::printf("  entries of 80 MiB + 1: error %lu\n", error);
        CHECK(seen(static_cast<std::uint32_t>(error)) == EILSEQ);
        CHECK(!file_exists(written));
    }
    {  // together exactly 80 MiB: written (since 1.9.0 the archive itself has no size limit: the
       // headers and the manifest come on top), and read back
        unsigned long error = 0;
        UserBackupSummary summary;
        const bool done = write_user_backup_archive(
            wide, lexicon(kMaxUserBackupEntrySize, kMaxUserBackupArchiveSize - kMaxUserBackupEntrySize),
            &summary, &error);
        CHECK(done);
        CHECK(error == 0);
        CHECK(summary.total_size == kMaxUserBackupArchiveSize);
        CHECK(inspect(rig.service, written).result.succeeded);
        CHECK(!leftover_temporaries(dir));
        ::unlink(written.c_str());
    }
}

// A deflated entry that is valid is read (the format allows it, and other programs make them).
void test_a_deflated_entry_is_read() {
    const Exported exported = make_export();
    std::vector<ZipEntry> files;
    for (const ZipEntry& part : parse_zip(exported.bytes)) {
        if (part.name != "manifest.json") files.push_back(part);
    }
    for (ZipEntry& file : files) {
        if (file.name == "lexicon/user_pinyin.tsv") file.method = 8;
    }
    Rig rig;
    const std::string path = temp_name("deflated") + ".zip";
    CHECK(write_file(path, forge(files)));
    const Out looked = inspect(rig.service, path);
    if (!looked.result.succeeded) std::printf("  a deflated entry: error %u\n", looked.result.error_code);
    CHECK(looked.result.succeeded);
    CHECK(import_from(rig.service, path, kLexiconPart).result.succeeded);
    CHECK(lexicon_entries(rig.world.mgr(), UserDictKind::PINYIN) == exported.holdings.pinyin_entries);
}

std::string problems_text(const UserBackupProblems& problems) {
    std::string out;
    for (const auto& [reason, names] : problems) {
        for (const std::string& name : names) out += reason + ":" + name + ";";
    }
    return out;
}

// The archive `files` with `name` holding `data`.
std::string forged_with(std::vector<ZipEntry> files, const std::string& name, const std::string& data) {
    bool found = false;
    for (ZipEntry& file : files) {
        if (file.name == name) {
            file.data = data;
            found = true;
        }
    }
    if (!found) files.push_back(file_entry(name, data));
    const std::string path = temp_name("forged") + ".zip";
    CHECK(write_file(path, forge(files)));
    return path;
}

std::vector<ZipEntry> files_of(const std::string& bytes) {
    std::vector<ZipEntry> files;
    for (const ZipEntry& part : parse_zip(bytes)) {
        if (part.name != "manifest.json") files.push_back(part);
    }
    return files;
}

// Settings that cannot be read refuse the whole import: nothing is taken.
void test_broken_settings_take_nothing() {
    const Exported exported = make_export();
    Rig rig;
    const Holdings before = holdings(rig.world);
    {
        const std::string path = forged_with(files_of(exported.bytes), "config/settings.json", "\x01 garbage \xFF");
        const Out out = import_from(rig.service, path);
        CHECK(!out.result.succeeded);
        CHECK(seen(out.result.error_code) == EILSEQ);
        CHECK(holdings(rig.world) == before);
    }
    CHECK(!leftover_temporaries(rig.world.user_dir()));
    CHECK(import_from(rig.service, exported.path).result.succeeded);  // the backup itself is fine
}

// Windows 1.9.3: any other part that cannot be used is left out and named; every other part is
// taken as from the good backup.
void test_a_broken_part_is_left_out_and_named() {
    const Exported exported = make_export();
    const std::vector<ZipEntry> files = files_of(exported.bytes);
    Holdings good;
    {
        Rig rig;
        // Made by the same forger (no notes in its manifest), so that only the broken part differs.
        const std::string path = temp_name("good") + ".zip";
        CHECK(write_file(path, forge(files)));
        const Out out = import_from(rig.service, path);
        CHECK(out.result.succeeded && out.result.problems.empty());
        good = holdings(rig.world);
    }
    struct Case {
        const char* part;
        std::string data;
        const char* problems;
        std::uint64_t lost;  // things of the good backup that do not come in
    };
    const std::string garbage = "\x01 garbage \xFF";
    const std::vector<Case> cases = {
        {"lexicon/user_pinyin.tsv", garbage, "bad_lines:user_pinyin.tsv (1);", 2},
        {"lexicon/user_pinyin.tsv", "\xED\xA0\x80\tceshi\t1\t\n", "bad_lines:user_pinyin.tsv (1);", 2},
        {"lexicon/user_wubi.tsv", garbage, "bad_lines:user_wubi.tsv (1);", 1},
        {"disabled/disabled_pinyin.tsv", garbage, "bad_lines:disabled_pinyin.tsv (1);", 1},
        {"ranking/candidate_order_pinyin.tsv", garbage, "bad_lines:candidate_order_pinyin.tsv (1);", 2},
        {"learning/learning_english.json", garbage, "broken:learning_english.json;", 0},
        {"wordlists/wordlists.json", garbage, "broken:wordlists.json;", 1},
        {"phrases/phrases.ini", "; only a comment\n", "broken:phrases.ini;", 2},
        {"state/input_state.json", garbage, "broken:input_state.json;", 0},
        {"state/profile_stats.json", garbage, "broken:profile_stats.json;", 0},
    };
    for (const Case& test : cases) {
        Rig rig;
        const Holdings empty = holdings(rig.world);
        const Out out = import_from(rig.service, forged_with(files, test.part, test.data));
        const std::string problems = problems_text(out.result.problems);
        if (problems != test.problems) std::printf("  %s: problems [%s]\n", test.part, problems.c_str());
        CHECK(out.result.succeeded);
        CHECK(out.result.error_code == 0);
        CHECK(problems == test.problems);
        if (out.result.imported_count != kFilledImported - test.lost) {
            std::printf("  %s: imported %llu\n", test.part, static_cast<unsigned long long>(out.result.imported_count));
        }
        CHECK(out.result.imported_count == kFilledImported - test.lost);
        const Holdings after = holdings(rig.world);
        const std::string part = test.part;
        const auto expect = [&](const auto Holdings::*field, const char* broken) {
            CHECK(after.*field == (part == broken ? empty : good).*field);
        };
        expect(&Holdings::pinyin_entries, "lexicon/user_pinyin.tsv");
        expect(&Holdings::wubi_entries, "lexicon/user_wubi.tsv");
        expect(&Holdings::disabled, "disabled/disabled_pinyin.tsv");
        expect(&Holdings::order, "ranking/candidate_order_pinyin.tsv");
        expect(&Holdings::phrases, "phrases/phrases.ini");
        CHECK(after.config == good.config);
        CHECK((after.word_lists.find(kPairText) != std::string::npos) == (part != "wordlists/wordlists.json"));
        CHECK(!leftover_temporaries(rig.world.user_dir()));
    }
}

// One line that cannot be used costs that line only.
void test_a_bad_line_of_a_lexicon() {
    const Exported exported = make_export();
    std::vector<ZipEntry> files = files_of(exported.bytes);
    std::string lexicon;
    for (const ZipEntry& file : files) {
        if (file.name == "lexicon/user_pinyin.tsv") lexicon = file.data;
    }
    CHECK(!lexicon.empty());
    Rig rig;
    const Out out = import_from(rig.service, forged_with(files, "lexicon/user_pinyin.tsv", lexicon + "no tab here\n"));
    CHECK(out.result.succeeded);
    CHECK(problems_text(out.result.problems) == "bad_lines:user_pinyin.tsv (1);");
    CHECK(out.result.imported_count == kFilledImported);
    CHECK(lexicon_entries(rig.world.mgr(), UserDictKind::PINYIN) == exported.holdings.pinyin_entries);
}

// The record of AI changes comes with a Windows backup. Without the MCP callbacks (this build may
// have no MCP service) it is passed over without a word; with them it is saved and merged.
void test_ai_changes_with_and_without_callbacks() {
    const Exported exported = make_export();
    const std::string record = "{\"changes\":[1]}";
    const std::string path = forged_with(files_of(exported.bytes), "state/ai_changes.json", record);
    {
        Rig rig;
        CHECK(inspect(rig.service, path).result.succeeded);
        const Out out = import_from(rig.service, path);
        CHECK(out.result.succeeded && out.result.problems.empty());
        CHECK(out.result.imported_count == kFilledImported);
    }
    Rig rig;
    std::string merged;
    bool save_works = true;
    const char* answer = nullptr;
    AiChangesBackup callbacks;
    callbacks.save = [&](std::string* contents) { *contents = record; return save_works; };
    callbacks.merge = [&](const std::string& contents, bool* changed) {
        merged = contents;
        *changed = answer == nullptr;
        return answer;
    };
    UserBackupService service(&rig.world.mgr(), &rig.world.writer(), callbacks);
    const Out out = import_from(service, path);
    CHECK(out.result.succeeded && out.result.problems.empty());
    CHECK(merged == record);
    CHECK(out.result.imported_count == kFilledImported + 1);
    answer = kBackupNotWritten;
    CHECK(problems_text(import_from(service, path).result.problems) == "not_written:ai_changes.json;");
    merged.clear();
    CHECK(import_from(service, path, kLexiconPart).result.succeeded);
    CHECK(merged.empty());  // it belongs to the settings

    const std::string own = temp_name("own") + ".zip";
    CHECK(export_to(service, own).result.problems.empty());
    std::map<std::string, std::string> parts;
    for (const ZipEntry& part : parse_zip(read_file(own))) parts[part.name] = part.data;
    CHECK(parts["state/ai_changes.json"] == record);
    save_works = false;  // named, and the rest is exported
    const Out partly = export_to(service, own);
    CHECK(partly.result.succeeded);
    CHECK(problems_text(partly.result.problems) == "broken:ai_changes.json;");
}

// The language, punctuation and width in use and the typing counts go from one computer to another, into
// the running state and its files; the larger count of a day stays, so the same backup twice adds nothing.
void test_the_state_files_round_trip() {
    cxxime::ProfileStats& stats = cxxime::ProfileStats::instance();
    const auto count = [&] {
        const nlohmann::json days = stats.to_json()["days"];
        return days.contains("2026-12-22") ? days["2026-12-22"].dump() : std::string();
    };
    const std::string path = temp_name("state") + ".zip";
    std::string state, counted;
    {
        Rig rig;
        stats.reset_for_testing();
        stats.set_today_for_testing("2026-12-22");
        stats.load(rig.world.user_dir() + "/profile_stats.json");
        stats.configure(*rig.world.config());
        for (int i = 0; i < 3; ++i) stats.count_commit(cxxime::Language::kHans, "full", "\xE4\xBD\xA0\xE5\xA5\xBD");
        bool changed = false;
        CHECK(rig.world.mgr().import_input_state(
            R"({"language":"en","last_chinese":"zh_hans","chinese_punct":false,"full_shape":true})", &changed));
        CHECK(changed);
        state = rig.world.mgr().input_state_json();
        counted = count();
        CHECK(!counted.empty());
        CHECK(export_to(rig.service, path).result.problems.empty());
    }
    std::map<std::string, std::string> parts;
    for (const ZipEntry& part : parse_zip(read_file(path))) parts[part.name] = part.data;
    CHECK(parts["state/input_state.json"] == state);
    CHECK(parts.count("state/profile_stats.json") == 1);
    {
        Rig rig;
        stats.reset_for_testing();
        stats.set_today_for_testing("2026-12-22");
        const std::string file = rig.world.user_dir() + "/profile_stats.json";
        stats.load(file);
        CHECK(count().empty() && rig.world.mgr().input_state_json() != state);
        const Out out = import_from(rig.service, path);
        CHECK(out.result.succeeded && out.result.problems.empty());
        CHECK(rig.world.mgr().input_state_json() == state);
        CHECK(read_file(rig.world.user_dir() + "/input_state.json") == state);
        CHECK(count() == counted);
        CHECK(read_file(file).find("2026-12-22") != std::string::npos);
        CHECK(import_from(rig.service, path).result.succeeded);
        CHECK(count() == counted);
        // They belong to the settings: words alone leave them.
        bool changed = false;
        CHECK(rig.world.mgr().import_input_state(R"({"language":"zh_hans"})", &changed));
        const std::string other = rig.world.mgr().input_state_json();
        CHECK(other != state);
        CHECK(import_from(rig.service, path, kLexiconPart).result.succeeded);
        CHECK(rig.world.mgr().input_state_json() == other);
        // A damaged one is named; the other one is taken.
        stats.reset_for_testing();
        stats.set_today_for_testing("2026-12-22");
        stats.load(temp_name("counts") + ".json");
        const Out broken = import_from(
            rig.service, forged_with(files_of(read_file(path)), "state/input_state.json", "[1]"));
        CHECK(broken.result.succeeded);
        CHECK(problems_text(broken.result.problems) == "broken:input_state.json;");
        CHECK(rig.world.mgr().input_state_json() == other);
        CHECK(count() == counted);
    }
    stats.reset_for_testing();
    stats.set_today_for_testing("");
}

// The settings of a 1.9.3 backup are whole: what they lack goes back to its default, but not the
// privacy choice of this computer. Those of an older backup (no note) are added to this one's.
void test_whole_settings_replace_and_older_ones_add() {
    const Exported exported = make_export();
    const std::vector<ZipEntry> files = files_of(exported.bytes);
    for (const bool whole : {true, false}) {
        Rig rig;
        std::string applied;
        unsigned long error = 0;
        CHECK(rig.world.writer().submit(UserConfigMutationKind::kMergePatch,
                                        R"({"engine":{"fuzzy_groups":["z_zh"]},"ui":{"scale":1.5},"privacy":{"mine":true}})",
                                        &applied, &error));
        // forge() writes no notes, as a version before 1.9.3.
        const std::string path = whole ? exported.path
                                       : forged_with(files, "config/settings.json", "{\"engine\":{\"page_size\":5}}");
        CHECK(import_from(rig.service, path, kSettingsPart).result.succeeded);
        const std::string config = holdings(rig.world).config;
        CHECK(config.find("\"page_size\": 5") != std::string::npos);
        CHECK(config.find("\"mine\": true") != std::string::npos);
        CHECK((config.find("z_zh") == std::string::npos) == whole);
        CHECK((config.find("\"scale\"") == std::string::npos) == whole);
    }
}

// A name the user gave a skin comes back with it.
void test_skin_names_come_back() {
    const std::string path = temp_name("skin") + ".zip";
    const std::uint32_t skins = user_backup_component_flag(UserBackupComponent::kSkins);
    std::string names_file;
    {
        Rig rig;
        const std::string user = rig.world.user_dir();
        ::mkdir((user + "/skins").c_str(), 0700);
        ::mkdir((user + "/skins/blue").c_str(), 0700);
        CHECK(write_file(user + "/skins/blue/skin.json", R"({"schema_version":1,"name":"Blue"})"));
        CHECK(rename_user_skin({user + "/skins", {}}, "blue", "\xE6\x88\x91\xE7\x9A\x84").ok);
        names_file = read_file(user + "/skins/.names.json");
        CHECK(!names_file.empty());
        CHECK(export_to(rig.service, path, kAll).result.succeeded);
    }
    Rig rig;
    const Out out = import_from(rig.service, path, skins);
    CHECK(out.result.succeeded && out.result.problems.empty());
    CHECK(read_file(rig.world.user_dir() + "/skins/.names.json") == names_file);
}

// A byte flipped anywhere, and the archive cut anywhere: an error (EILSEQ) and no change, or, for
// a byte that no check reads (a time stamp), the same backup.
void test_flipped_and_truncated_archives() {
    const Exported exported = make_export();
    Rig rig;
    Holdings before = holdings(rig.world);
    const std::string path = temp_name("fuzz") + ".zip";
    std::mt19937 random(12345);

    // cut at every length of a stride
    const std::size_t stride = std::max<std::size_t>(1, exported.bytes.size() / 400);
    for (std::size_t length = 0; length < exported.bytes.size(); length += stride) {
        CHECK(write_file(path, exported.bytes.substr(0, length)));
        const Out looked = inspect(rig.service, path);
        const Out imported = import_from(rig.service, path);
        if (looked.result.succeeded || imported.result.succeeded) std::printf("  cut to %zu: read\n", length);
        CHECK(!looked.result.succeeded);
        CHECK(!imported.result.succeeded);
        CHECK(seen(looked.result.error_code) == EILSEQ);
        CHECK(seen(imported.result.error_code) == EILSEQ);
    }
    CHECK(holdings(rig.world) == before);

    // a byte of the data of an entry flipped: the CRC and the SHA-256 see it
    const std::vector<ZipEntry> parts = parse_zip(exported.bytes);
    int ignored = 0;
    for (int round = 0; round < 300; ++round) {
        std::string bytes = exported.bytes;
        const std::size_t at = random() % bytes.size();
        bytes[at] = static_cast<char>(bytes[at] ^ (1 << (random() % 8)));
        CHECK(write_file(path, bytes));
        const Out looked = inspect(rig.service, path);
        const Out imported = import_from(rig.service, path);
        CHECK(looked.handled && imported.handled);
        CHECK(looked.result.succeeded == imported.result.succeeded);
        if (!looked.result.succeeded) {
            CHECK(seen(looked.result.error_code) == EILSEQ);
            CHECK(seen(imported.result.error_code) == EILSEQ);
            CHECK(holdings(rig.world) == before);
        } else {
            // only bytes no check reads (the time stamps, the version fields): the same backup,
            // and the import took what the backup has
            CHECK(looked.result.summary.components == kAllButFolders);
            CHECK(imported.result.succeeded);
            CHECK(holdings(rig.world).pinyin_entries == exported.holdings.pinyin_entries);
            before = holdings(rig.world);
            ++ignored;
        }
    }
    std::printf("  (%d of 300 flipped bytes were in places no check reads)\n", ignored);
    CHECK(ignored < 100);  // most bytes are data, and the data is checked
    // a flipped byte inside the data of an entry is always seen
    std::size_t data_flips = 0;
    for (const ZipEntry& part : parts) {
        const std::size_t at = exported.bytes.find(part.data);
        if (part.data.empty() || at == std::string::npos) continue;
        for (int round = 0; round < 3; ++round) {
            std::string bytes = exported.bytes;
            const std::size_t position = at + random() % part.data.size();
            bytes[position] = static_cast<char>(bytes[position] ^ 0x20);
            CHECK(write_file(path, bytes));
            const Out looked = inspect(rig.service, path);
            if (looked.result.succeeded) std::printf("  a flipped byte in %s was not seen\n", part.name.c_str());
            CHECK(!looked.result.succeeded);
            CHECK(seen(looked.result.error_code) == EILSEQ);
            ++data_flips;
        }
    }
    CHECK(data_flips > 20);
    // random bytes, and a valid start followed by random bytes
    for (int round = 0; round < 50; ++round) {
        std::string bytes(1 + random() % 3000, '\0');
        for (char& ch : bytes) ch = static_cast<char>(random());
        if (round % 2) bytes = exported.bytes.substr(0, 30) + bytes;
        CHECK(write_file(path, bytes));
        const Out looked = inspect(rig.service, path);
        CHECK(!looked.result.succeeded);
        CHECK(seen(looked.result.error_code) == EILSEQ);
    }
}

// ---- the files ----

void test_errors_of_the_backup_file() {
    const Exported exported = make_export();
    Rig rig;
    const Holdings before = holdings(rig.world);
    const std::string dir = temp_name("files");
    ::mkdir(dir.c_str(), 0700);

    // not there
    {
        const Out out = inspect(rig.service, dir + "/missing.zip");
        CHECK(!out.result.succeeded);
        CHECK(seen(out.result.error_code) == ENOENT);
        const Out imported = import_from(rig.service, dir + "/missing.zip");
        CHECK(seen(imported.result.error_code) == ENOENT);
        CHECK(!imported.result.succeeded);
        const Out below = inspect(rig.service, dir + "/missing/dir/x.zip");
        CHECK(seen(below.result.error_code) == ENOENT);
        const Out file_below = inspect(rig.service, exported.path + "/inside.zip");  // a file is no folder
        CHECK(!file_below.result.succeeded);
        CHECK(in_table_or_gap(file_below.result.error_code));
    }
    // a folder
    {
        const Out out = inspect(rig.service, dir);
        CHECK(!out.result.succeeded);
        CHECK(out.result.error_code != 0);
        if (known_gaps().count(out.result.error_code) != 0) {
            std::printf("  (a folder as the backup: %u, which the table does not name)\n", out.result.error_code);
        }
    }
    // not readable
    if (geteuid() != 0) {
        const std::string path = dir + "/locked.zip";
        CHECK(write_file(path, exported.bytes));
        CHECK(::chmod(path.c_str(), 0) == 0);
        const Out out = inspect(rig.service, path);
        CHECK(!out.result.succeeded);
        CHECK(seen(out.result.error_code) == EACCES);
        CHECK(!import_from(rig.service, path).result.succeeded);
        ::chmod(path.c_str(), 0600);
    }
    // a named pipe is no file (and must not block): not a regular file
    {
        const std::string path = dir + "/pipe.zip";
        CHECK(::mkfifo(path.c_str(), 0600) == 0);
        const Out out = inspect(rig.service, path);
        CHECK(!out.result.succeeded);
        CHECK(seen(out.result.error_code) == EINVAL);
    }
    // a symbolic link to the backup is the backup; a dangling one is not there
    {
        const std::string link = dir + "/link.zip";
        CHECK(::symlink(exported.path.c_str(), link.c_str()) == 0);
        CHECK(inspect(rig.service, link).result.succeeded);
        const std::string dangling = dir + "/dangling.zip";
        CHECK(::symlink((dir + "/nowhere").c_str(), dangling.c_str()) == 0);
        CHECK(seen(inspect(rig.service, dangling).result.error_code) == ENOENT);
    }
    // larger than the 80 MB of the entries read into memory, made sparse: since 1.9.0 the archive
    // itself has no size limit (its "files/" entries are streamed), so it is read, and found not
    // to be a backup, at that size and at one byte more
    {
        const std::string path = dir + "/huge.zip";
        const int fd = ::open(path.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0600);
        CHECK(fd >= 0);
        CHECK(::ftruncate(fd, static_cast<off_t>(kMaxUserBackupArchiveSize) + 1) == 0);
        ::close(fd);
        const Out out = inspect(rig.service, path);
        CHECK(!out.result.succeeded);
        CHECK(seen(out.result.error_code) == EILSEQ);
        CHECK(seen(import_from(rig.service, path).result.error_code) == EILSEQ);
        const int fd2 = ::open(path.c_str(), O_WRONLY);
        CHECK(::ftruncate(fd2, static_cast<off_t>(kMaxUserBackupArchiveSize)) == 0);
        ::close(fd2);
        const Out at_limit = inspect(rig.service, path);
        CHECK(!at_limit.result.succeeded);
        CHECK(seen(at_limit.result.error_code) == EILSEQ);
        ::unlink(path.c_str());
    }
    CHECK(holdings(rig.world) == before);
}

void test_the_service_that_is_not_set_up_and_requests_that_are_not_requests() {
    Rig rig;
    {
        UserBackupService without(nullptr, nullptr);
        const Out out = inspect(without, "/nonexistent.zip");
        CHECK(out.handled);
        CHECK(!out.result.succeeded);
        CHECK(seen(out.result.error_code) == EBADF);
        CHECK(seen(export_to(without, temp_name("x") + ".zip").result.error_code) == EBADF);
        CHECK(seen(import_from(without, "/nonexistent.zip").result.error_code) == EBADF);
        UserBackupService half(&rig.world.mgr(), nullptr);
        CHECK(seen(inspect(half, "/nonexistent.zip").result.error_code) == EBADF);
    }
    // a path that is not UTF-8 is not JSON: the decoder does not take it
    const std::vector<std::string> payloads = {
        "",
        "x",
        "{}",
        "{\"operation\":\"inspect\"}",
        "{\"operation\":\"inspect\",\"path\":\"\"}",
        "{\"operation\":\"inspect\",\"path\":7}",
        "{\"operation\":\"destroy\",\"path\":\"/x\"}",
        "{\"operation\":\"export\",\"path\":\"/x\"}",  // an export of nothing: no components
        "{\"operation\":\"export\",\"path\":\"/x\",\"components\":0}",
        "{\"operation\":\"export\",\"path\":\"/x\",\"components\":65536}",
        "{\"operation\":\"export\",\"path\":\"/x\",\"components\":-1}",
        "{\"operation\":\"import\",\"path\":\"/x\",\"components\":\"1\"}",
        "{\"operation\":\"inspect\",\"path\":\"/\xE8\xAF\"}",                     // truncated UTF-8
        "{\"operation\":\"inspect\",\"path\":\"/\xC0\xAF\"}",                     // overlong
        "{\"operation\":\"inspect\",\"path\":\"/\xED\xA0\x80\"}",                 // a surrogate
        "{\"operation\":\"inspect\",\"path\":\"/\\ud800\"}",                      // a lone high surrogate
        "{\"operation\":\"inspect\",\"path\":\"/\\udc00x\"}",                     // a lone low surrogate
    };
    for (const std::string& payload : payloads) {
        std::string response;
        const bool handled = rig.service.handle_request(payload, &response);
        if (handled) std::printf("  a payload was handled: %s\n", payload.c_str());
        CHECK(!handled);
    }
    // a path with a character outside the BMP, as UTF-8 and as an escaped pair, is a path
    const std::string dir = temp_name("path-\xF0\x9F\x98\x80");
    CHECK(::mkdir(dir.c_str(), 0700) == 0);
    const std::string path = dir + "/backup-" + kPairText + ".zip";
    const Out exported = export_to(rig.service, path, kLexiconPart);
    CHECK(exported.result.succeeded);
    CHECK(file_exists(path));
    CHECK(inspect(rig.service, path).result.succeeded);
    // the escaped form of the same path
    std::string response;
    CHECK(rig.service.handle_request("{\"operation\":\"inspect\",\"path\":\"" + dir + "/backup-\\ud842\\udfb7\\u91ce\\u5bb6.zip\"}",
                                     &response));
    UserBackupControlResult decoded;
    CHECK(decode_user_backup_result(response, &decoded));
    CHECK(decoded.succeeded);
    // a path of 32769 bytes is too long for a request
    UserBackupControlRequest request;
    request.operation = UserBackupOperation::kInspect;
    request.path = std::string(32769, 'a');
    std::string payload;
    CHECK(!encode_user_backup_request(request, &payload));
}

void test_export_destinations() {
    Rig rig;
    const std::string scratch = temp_name("scratch");
    ::mkdir(scratch.c_str(), 0700);
    fill(rig.world, scratch);
    const Holdings before = holdings(rig.world);
    const std::string dir = temp_name("dest");
    ::mkdir(dir.c_str(), 0700);

    // a folder that is not there; a file where a folder should be
    {
        const Out out = export_to(rig.service, dir + "/missing/backup.zip");
        CHECK(!out.result.succeeded);
        CHECK(seen(out.result.error_code) == ENOENT);
        CHECK(!file_exists(dir + "/missing"));
        CHECK(write_file(dir + "/file", "x"));
        const Out below = export_to(rig.service, dir + "/file/backup.zip");
        CHECK(!below.result.succeeded);
        CHECK(in_table_or_gap(seen(below.result.error_code)));
        CHECK(read_file(dir + "/file") == "x");
    }
    // a folder as the destination: nothing is replaced, no temporary file is left
    {
        const std::string folder = dir + "/folder";
        CHECK(::mkdir(folder.c_str(), 0700) == 0);
        const Out out = export_to(rig.service, folder);
        CHECK(!out.result.succeeded);
        CHECK(in_table_or_gap(seen(out.result.error_code)));
        CHECK(out.result.error_code != 0);
        struct stat info;
        CHECK(::stat(folder.c_str(), &info) == 0 && S_ISDIR(info.st_mode));
        CHECK(!leftover_temporaries(dir));
    }
    // a folder nobody may write to
    if (geteuid() != 0) {
        const std::string locked = dir + "/locked";
        CHECK(::mkdir(locked.c_str(), 0500) == 0);
        const Out out = export_to(rig.service, locked + "/backup.zip");
        CHECK(!out.result.succeeded);
        CHECK(seen(out.result.error_code) == EACCES);
        CHECK(!file_exists(locked + "/backup.zip"));
        ::chmod(locked.c_str(), 0700);
    }
    // an existing file that may not be replaced stays as it is
    if (geteuid() != 0) {
        const std::string path = dir + "/readonly.zip";
        CHECK(write_file(path, "old"));
        CHECK(::chmod(path.c_str(), 0400) == 0);
        const Out out = export_to(rig.service, path);
        CHECK(!out.result.succeeded);
        CHECK(seen(out.result.error_code) == EACCES);
        CHECK(read_file(path) == "old");
        CHECK(!leftover_temporaries(dir));
        ::chmod(path.c_str(), 0600);
    }
    // an existing backup is replaced whole
    {
        const std::string path = dir + "/again.zip";
        CHECK(write_file(path, "old contents"));
        const Out out = export_to(rig.service, path);
        CHECK(out.result.succeeded);
        CHECK(inspect(rig.service, path).result.succeeded);
        CHECK(!leftover_temporaries(dir));
    }
    // a path that is empty or a folder's name with a slash
    {
        const Out slash = export_to(rig.service, dir + "/");
        CHECK(!slash.result.succeeded);
        CHECK(in_table_or_gap(seen(slash.result.error_code)));
    }
    CHECK(holdings(rig.world) == before);
}

// An export onto the user's own files is refused, however the file is named, and the file is as
// it was.
void test_export_never_replaces_the_users_own_files() {
    Rig rig;
    const std::string scratch = temp_name("scratch");
    ::mkdir(scratch.c_str(), 0700);
    fill(rig.world, scratch);
    const std::string user = rig.world.user_dir();
    const std::string dir = temp_name("alias");
    ::mkdir(dir.c_str(), 0700);

    for (const char* file : {"default.json", "user_pinyin.tsv", "user_wubi.tsv", "candidate_order_pinyin.tsv",
                             "learning_pinyin.tsv", "learning_english.json", "disabled_pinyin.tsv",
                             "disabled_wubi.tsv", "candidate_order_wubi.tsv", "learning_wubi.tsv"}) {
        const std::string own = user + "/" + file;
        // the file may not be there yet (a lexicon not saved): make it, so that the sentinel is read
        const std::string sentinel = std::string("SENTINEL ") + file;
        const bool existed = file_exists(own);
        std::string old;
        if (existed) {
            old = read_file(own);
        } else {
            CHECK(write_file(own, sentinel));
            old = sentinel;
        }
        const auto refused = [&](const std::string& path, const char* how) {
            const Out out = export_to(rig.service, path, kLexiconPart);
            if (out.result.succeeded || out.result.error_code != EACCES) {
                std::printf("  %s (%s): succeeded=%d error=%u\n", file, how, out.result.succeeded, out.result.error_code);
            }
            CHECK(!out.result.succeeded);
            CHECK(seen(out.result.error_code) == EACCES);
            CHECK(read_file(own) == old);
        };
        refused(own, "the path itself");
        refused(user + "/./" + file, "with a dot");
        refused(user + "/../" + user.substr(user.rfind('/') + 1) + "/" + file, "with a dot dot");
        const std::string symlink_path = dir + "/sym-" + file;
        CHECK(::symlink(own.c_str(), symlink_path.c_str()) == 0);
        refused(symlink_path, "a symbolic link");
        const std::string hardlink_path = dir + "/hard-" + file;
        CHECK(::link(own.c_str(), hardlink_path.c_str()) == 0);
        refused(hardlink_path, "a hard link");
        // a link to the folder
        const std::string folder_link = dir + "/folder-link";
        ::unlink(folder_link.c_str());
        CHECK(::symlink(user.c_str(), folder_link.c_str()) == 0);
        refused(folder_link + "/" + file, "through a link to the folder");
        // the same name in capitals: the same file on a volume that ignores case; where it does
        // not, a file that is not there yet is still refused (Windows compares them so)
        std::string capitals = file;
        for (char& ch : capitals) ch = static_cast<char>(std::toupper(static_cast<unsigned char>(ch)));
        if (capitals != file) {
            refused(user + "/" + capitals, "in capitals");
            // The file is not there at all (only the name is): the answer is the same, because
            // Windows compares names without case and the export must not depend on the volume.
            CHECK(::unlink(own.c_str()) == 0);
            const Out out = export_to(rig.service, user + "/" + capitals, kLexiconPart);
            if (out.result.succeeded || out.result.error_code != EACCES) {
                std::printf("  %s in capitals, not there: succeeded=%d error=%u\n", file, out.result.succeeded,
                            out.result.error_code);
            }
            CHECK(!out.result.succeeded);
            CHECK(seen(out.result.error_code) == EACCES);
            CHECK(!file_exists(user + "/" + capitals));
            CHECK(write_file(own, old));  // put it back
        }
        if (!existed) ::unlink(own.c_str());
    }
    // another file in the same folder is fine
    const Out fine = export_to(rig.service, user + "/my-backup.zip", kLexiconPart);
    CHECK(fine.result.succeeded);
}

void test_export_that_runs_out_of_room() {
    Rig rig;
    const std::string scratch = temp_name("scratch");
    ::mkdir(scratch.c_str(), 0700);
    fill(rig.world, scratch);
    const std::string dir = temp_name("full");
    ::mkdir(dir.c_str(), 0700);
    const Holdings before = holdings(rig.world);

    const std::string existing = dir + "/old.zip";
    const std::string old_bytes = "an older backup, not a good one";
    CHECK(write_file(existing, old_bytes));

    // A file size limit with SIGXFSZ ignored: write() answers EFBIG once the limit is reached,
    // the same way a full disk answers ENOSPC. Set around the call and put back.
    struct rlimit old_limit;
    CHECK(::getrlimit(RLIMIT_FSIZE, &old_limit) == 0);
    void (*old_handler)(int) = ::signal(SIGXFSZ, SIG_IGN);
    const auto with_limit = [&](rlim_t bytes, const std::function<void()>& body) {
        struct rlimit limit = old_limit;
        limit.rlim_cur = bytes;
        CHECK(::setrlimit(RLIMIT_FSIZE, &limit) == 0);
        body();
        CHECK(::setrlimit(RLIMIT_FSIZE, &old_limit) == 0);
    };
    // (the archive of the lexicon alone is about 1.5 kB, the whole one a few kB: the limits cut
    // the write before the first byte, after one, and in the middle)
    for (const rlim_t limit : {static_cast<rlim_t>(0), static_cast<rlim_t>(1), static_cast<rlim_t>(300),
                               static_cast<rlim_t>(700)}) {
        for (const std::uint32_t components : {kAll, kLexiconPart}) {
            Out fresh, replaced;
            with_limit(limit, [&] {
                fresh = export_to(rig.service, dir + "/new.zip", components);
                replaced = export_to(rig.service, existing, components);
            });
            if (fresh.result.succeeded || replaced.result.succeeded) {
                std::printf("  limit %llu components %u: the export went through\n",
                            static_cast<unsigned long long>(limit), components);
            }
            CHECK(fresh.handled && replaced.handled);
            CHECK(!fresh.result.succeeded);
            CHECK(!replaced.result.succeeded);
            if (fresh.result.error_code != EFBIG) {
                std::printf("  limit %llu: error %u\n", static_cast<unsigned long long>(limit), fresh.result.error_code);
            }
            CHECK(seen(fresh.result.error_code) == EFBIG);
            CHECK(seen(replaced.result.error_code) == EFBIG);
            CHECK(!file_exists(dir + "/new.zip"));       // nothing half written under the name
            CHECK(read_file(existing) == old_bytes);      // the older one is as it was
            CHECK(!leftover_temporaries(dir));            // and no temporary file stays
        }
    }
    ::signal(SIGXFSZ, old_handler);
    // with room again it works
    const Out fine = export_to(rig.service, dir + "/new.zip");
    CHECK(fine.result.succeeded);
    CHECK(inspect(rig.service, dir + "/new.zip").result.succeeded);
    CHECK(holdings(rig.world) == before);
}

// Many requests at once (the shell runs each on a worker thread): exports, inspects and imports
// together; every export is a whole archive, and the World is not damaged (ThreadSanitizer).
void test_requests_at_the_same_time() {
    const Exported exported = make_export();
    Rig rig;
    CHECK(import_from(rig.service, exported.path).result.succeeded);
    const std::string dir = temp_name("parallel");
    ::mkdir(dir.c_str(), 0700);
    std::atomic<int> done{0};
    std::vector<std::thread> threads;
    for (int t = 0; t < 4; ++t) {
        threads.emplace_back([&, t] {
            for (int i = 0; i < 4; ++i) {
                const std::string path = dir + "/t" + std::to_string(t) + ".zip";
                const Out out = t % 2 == 0 ? export_to(rig.service, path)
                                           : import_from(rig.service, exported.path, kAll & ~kSettingsPart);
                CHECK(out.result.succeeded);
                if (t % 2 == 0) CHECK(inspect(rig.service, path).result.succeeded);
                ++done;
            }
        });
    }
    for (std::thread& thread : threads) thread.join();
    CHECK(done == 16);
    CHECK(!leftover_temporaries(dir));
    CHECK(inspect(rig.service, dir + "/t0.zip").result.succeeded);
}

// ---- the folders (1.9.0): tables, schemes, skins and plugins, file by file ----

// Writes `bytes` to `path`, making its folders first.
bool put(const std::string& path, const std::string& bytes, mode_t mode = 0600) {
    const std::size_t slash = path.rfind('/');
    return zhiyi::platform::create_directories(path.substr(0, slash)) && write_file(path, bytes) &&
           ::chmod(path.c_str(), mode) == 0;
}

mode_t mode_of(const std::string& path) {
    struct stat status = {};
    return ::lstat(path.c_str(), &status) == 0 ? status.st_mode & 07777 : 0;
}

bool quarantined(const std::string& path) {
    return ::getxattr(path.c_str(), "com.apple.quarantine", nullptr, 0, 0, XATTR_NOFOLLOW) > 0;
}

// The start of a 64-bit Mach-O program: all that plugin_admin.cc looks at to give it its x bit.
const std::string kMachO = std::string("\xCF\xFA\xED\xFE", 4) + std::string(60, '\0');
const char kTable[] = "aa\t\xE5\xB7\xA5\nab\t\xE5\xBC\x8F\n";  // 工, 式
const char kTableEntry[] =
    R"({"id":"mytab","name":"Mine","lang":"zh_hans","file":"tables/mytab/source/mine.txt"})";
const char kSkin[] = R"({"schema_version":1,"name":"Blue"})";
const char kPlugin[] =
    R"({"protocol":0,"name":"Fake","version":"1","command":["fake.exe"],)"
    R"("command_macos":["bin/tool","--fast"],"capabilities":["next"]})";
const char kModelName[] = "models/\xE6\xA8\xA1\xE5\x9E\x8B.bin";  // 模型.bin

// The xiaohe scheme of the source tree (the test bundle has no schemes); "" when it is not there.
std::string xiaohe_scheme() {
    std::string tree = __FILE__;
    for (int up = 0; up < 4 && tree.rfind('/') != std::string::npos; ++up) tree.erase(tree.rfind('/'));
    return read_file(tree + "/data/schemes/shuangpin/xiaohe_shuangpin/scheme.json");
}

// A World's user folders with something of each: a table (with a half-written file that is not
// one of its files), a scheme, a skin and a plugin with a program and a model, an aux-code file,
// and the Finder's files that must stay out.
void fill_folders(Rig& rig) {
    const std::string user = rig.world.user_dir();
    CHECK(put(user + "/tables/mytab/source/mine.txt", kTable));
    CHECK(put(user + "/tables/mytab.user.tsv", ""));
    CHECK(put(user + "/tables/mytab.words.tsv", "aaab\t\xE5\xB7\xA5\xE5\xBC\x8F\n"));
    CHECK(put(user + "/tables/mytab.tmp", "half written"));
    std::string applied;
    unsigned long error = 0;
    CHECK(rig.world.writer().submit(UserConfigMutationKind::kMergePatch,
                                    std::string(R"({"shape_tables":[)") + kTableEntry + "]}", &applied,
                                    &error));
    const std::string scheme = xiaohe_scheme();
    if (!scheme.empty()) CHECK(put(user + "/schemes/shuangpin/xiaohe_shuangpin/scheme.json", scheme));
    CHECK(put(user + "/skins/blue/skin.json", kSkin));
    CHECK(put(user + "/skins/blue/.DS_Store", "finder"));
    CHECK(put(user + "/skins/blue/._skin.json", "apple double"));
    CHECK(put(user + "/plugins/fake/plugin.json", kPlugin));
    CHECK(put(user + "/plugins/fake/bin/tool", kMachO, 0755));
    CHECK(put(user + "/plugins/fake/" + kModelName, "weights", 0644));
    CHECK(put(user + "/plugins/fake/.DS_Store", "finder"));
    CHECK(put(user + "/auxcode/aux_user.tsv", "\xE5\xA5\xBD\tnz\n"));
}

std::set<std::string> names_of(const std::string& archive) {
    std::set<std::string> names;
    for (const ZipEntry& part : parse_zip(read_file(archive))) names.insert(part.name);
    return names;
}

// Exports a filled World's folders. The plugins stay out since Windows 1.9.5 (they may hold keys); the archive
// returned has them as an older version wrote them, which is still taken.
std::string export_folders() {
    Rig rig;
    fill_folders(rig);
    const std::string path = temp_name("folders") + ".zip";
    const Out out = export_to(rig.service, path, kAll);
    CHECK(out.result.succeeded);
    constexpr std::uint32_t kPluginsPart = user_backup_component_flag(UserBackupComponent::kPlugins);
    CHECK((out.result.summary.components & kFolderParts) == (kFolderParts & ~kPluginsPart));
    std::vector<ZipEntry> files;
    for (const ZipEntry& part : parse_zip(read_file(path))) {
        CHECK(part.name.compare(0, 14, "files/plugins/") != 0);
        if (part.name != "manifest.json") files.push_back(part);
    }
    files.push_back(file_entry("files/plugins/fake/plugin.json", kPlugin));
    files.push_back(file_entry("files/plugins/fake/bin/tool", kMachO));
    files.push_back(file_entry(std::string("files/plugins/fake/") + kModelName, "weights"));
    const std::string older = temp_name("older-folders") + ".zip";
    CHECK(write_file(older, forge(files)));
    return older;
}

// What the import of export_folders() leaves in a World.
void check_imported_folders(const std::string& user) {
    CHECK(read_file(user + "/tables/mytab/source/mine.txt") == kTable);
    CHECK(file_exists(user + "/tables/mytab.user.tsv"));
    CHECK(read_file(user + "/tables/mytab.words.tsv") == "aaab\t\xE5\xB7\xA5\xE5\xBC\x8F\n");
    CHECK(!file_exists(user + "/tables/mytab.tmp"));
    if (!xiaohe_scheme().empty()) {
        CHECK(read_file(user + "/schemes/shuangpin/xiaohe_shuangpin/scheme.json") == xiaohe_scheme());
    }
    CHECK(read_file(user + "/skins/blue/skin.json") == kSkin);
    CHECK(!file_exists(user + "/skins/blue/.DS_Store") && !file_exists(user + "/skins/blue/._skin.json"));
    CHECK(read_file(user + "/plugins/fake/plugin.json") == kPlugin);
    CHECK(read_file(user + "/plugins/fake/" + kModelName) == "weights");
    CHECK(!file_exists(user + "/plugins/fake/.DS_Store"));
    CHECK(read_file(user + "/auxcode/aux_user.tsv") == "\xE5\xA5\xBD\tnz\n");
    CHECK(!file_exists(user + "/.backup-staging"));
}

// Export and import of the folders between two Worlds: the files the backup carries, not the
// Finder's; a plugin's program comes back executable (the format keeps no x bits) and the model
// beside it does not; a downloaded backup's quarantine goes on the plugin's files; an item the
// World has already is kept, also an empty folder of that name.
void test_folders_round_trip() {
    const std::string path = export_folders();
    const std::set<std::string> names = names_of(path);
    for (const char* name :
         {"files/tables/mytab/source/mine.txt", "files/tables/mytab.user.tsv", "files/tables/mytab.words.tsv",
          "files/skins/blue/skin.json", "files/plugins/fake/plugin.json", "files/plugins/fake/bin/tool",
          "files/auxcode/aux_user.tsv"}) {
        if (names.count(name) == 0) std::printf("  not in the backup: %s\n", name);
        CHECK(names.count(name) == 1);
    }
    CHECK(names.count(std::string("files/plugins/fake/") + kModelName) == 1);
    CHECK(names.count("files/tables/mytab.tmp") == 0);
    for (const std::string& name : names) {
        CHECK(name.find(".DS_Store") == std::string::npos && name.find("/._") == std::string::npos);
    }
    if (!xiaohe_scheme().empty()) {
        CHECK(names.count("files/schemes/shuangpin/xiaohe_shuangpin/scheme.json") == 1);
    }
    // Downloaded: the backup carries the quarantine mark (a copy, so the first stays without it).
    const std::string downloaded = temp_name("downloaded") + ".zip";
    CHECK(write_file(downloaded, read_file(path)));
    const char mark[] = "0083;00000000;Safari;";
    CHECK(::setxattr(downloaded.c_str(), "com.apple.quarantine", mark, sizeof(mark) - 1, 0, 0) == 0);

    {
        Rig other;
        const std::string user = other.world.user_dir();
        const Out out = import_from(other.service, path, kAll);
        if (!out.result.succeeded) std::printf("  folder import: error %u\n", out.result.error_code);
        CHECK(out.result.succeeded);
        check_imported_folders(user);
        CHECK((mode_of(user + "/plugins/fake/bin/tool") & S_IXUSR) != 0);
        CHECK((mode_of(user + "/plugins/fake/" + kModelName) & 0111) == 0);
        CHECK(!quarantined(user + "/plugins/fake/bin/tool"));  // the backup had no mark
        std::string config;
        unsigned long error = 0;
        CHECK(other.world.writer().snapshot_user_config(&config, &error));
        CHECK(config.find("\"mytab\"") != std::string::npos);
        // Again: every item is here now and stays as it is; the program keeps its x bit.
        CHECK(::chmod((user + "/plugins/fake/bin/tool").c_str(), 0700) == 0);
        CHECK(put(user + "/skins/blue/skin.json", R"({"schema_version":1,"name":"Mine"})"));
        const Out again = import_from(other.service, path, kAll);
        CHECK(again.result.succeeded);
        CHECK(again.result.skipped_count >= 4);  // the table, the skin, the plugin, aux_user.tsv
        CHECK(read_file(user + "/skins/blue/skin.json") == R"({"schema_version":1,"name":"Mine"})");
        CHECK(mode_of(user + "/plugins/fake/bin/tool") == 0700);
    }
    {
        // From the downloaded copy: the plugin's files are marked, as a downloaded plugin's are.
        Rig other;
        const std::string user = other.world.user_dir();
        CHECK(import_from(other.service, downloaded, kAll).result.succeeded);
        CHECK((mode_of(user + "/plugins/fake/bin/tool") & S_IXUSR) != 0);
        CHECK(quarantined(user + "/plugins/fake/bin/tool"));
        CHECK(quarantined(user + "/plugins/fake/plugin.json"));
        CHECK(quarantined(user + "/plugins/fake/" + kModelName));
    }
    {
        // Only some parts: without the plugins nothing of them comes in.
        Rig other;
        const std::string user = other.world.user_dir();
        const std::uint32_t skins = user_backup_component_flag(UserBackupComponent::kSkins);
        CHECK(import_from(other.service, path, skins).result.succeeded);
        CHECK(read_file(user + "/skins/blue/skin.json") == kSkin);
        CHECK(!file_exists(user + "/plugins/fake"));
        CHECK(!file_exists(user + "/tables/mytab"));
    }
    for (const bool exclusive_rename : {true, false}) {
        // An empty folder where an item goes is this World's: not replaced (rename() alone would
        // replace it). The same on a volume without the exclusive rename (exFAT, SMB), simulated.
        zhiyi::platform::set_rename_exclusive_unsupported_for_testing(!exclusive_rename);
        Rig other;
        const std::string user = other.world.user_dir();
        CHECK(zhiyi::platform::create_directories(user + "/skins/blue"));
        const Out out = import_from(other.service, path, kAll);
        CHECK(out.result.succeeded);
        CHECK(files_in(user + "/skins/blue").empty());
        CHECK(read_file(user + "/plugins/fake/plugin.json") == kPlugin);
        CHECK((mode_of(user + "/plugins/fake/bin/tool") & S_IXUSR) != 0);
        CHECK(!file_exists(user + "/.backup-staging"));
        zhiyi::platform::set_rename_exclusive_unsupported_for_testing(false);
    }
}

// The user files of a built-in table are merged, not kept or replaced: every computer has the table.
// Names in the archive and in the problems have '/'.
void test_builtin_table_files_are_merged() {
    const std::string mine = "aaab\t\xE5\xB7\xA5\xE5\xBC\x8F\n";    // 工式
    const std::string theirs = "aaac\t\xE5\xBC\x8F\xE5\xB7\xA5\n";  // 式工
    const std::string path = temp_name("builtin") + ".zip";
    {
        Rig rig;
        CHECK(put(rig.world.user_dir() + "/tables/cangjie5.words.tsv", theirs));
        CHECK(put(rig.world.user_dir() + "/tables/cangjie5.user.tsv", "\xE5\xBC\x8F\xE5\xB7\xA5\taaad\t1\t\n"));
        const Out out = export_to(rig.service, path, kAll);
        CHECK(out.result.succeeded && out.result.problems.empty());
    }
    CHECK(names_of(path).count("files/tables/cangjie5.words.tsv") == 1);
    Rig rig;
    const std::string file = rig.world.user_dir() + "/tables/cangjie5.words.tsv";
    CHECK(put(file, mine));
    const Out out = import_from(rig.service, path, kAll);
    if (!out.result.problems.empty()) std::printf("  %s\n", problems_text(out.result.problems).c_str());
    CHECK(out.result.succeeded && out.result.problems.empty());
    const std::string merged = read_file(file);
    CHECK(merged.find("aaab") != std::string::npos && merged.find("aaac") != std::string::npos);
    CHECK(read_file(rig.world.user_dir() + "/tables/cangjie5.user.tsv").find("aaad") != std::string::npos);
    const Out again = import_from(rig.service, path, kAll);
    CHECK(again.result.succeeded && read_file(file) == merged);
}

// Two "files/" entries that are one file on a volume that ignores case: the second cannot be
// made (O_EXCL), so the import fails and takes nothing, as on Windows. A path that would go
// through a link the backup itself made cannot exist (a backup holds no links).
void test_folder_entries_that_clash() {
    Rig rig;
    const std::string user = rig.world.user_dir();
    const long sensitive = ::pathconf(user.c_str(), _PC_CASE_SENSITIVE);
    if (sensitive != 0) {
        std::printf("  (the test folder's volume tells case apart: the clash is not tried)\n");
        return;
    }
    const std::string path = temp_name("clash") + ".zip";
    CHECK(write_file(path, forge({file_entry("files/skins/blue/skin.json", kSkin),
                                  file_entry("files/skins/blue/SKIN.json", kSkin)})));
    const Out out = import_from(rig.service, path, user_backup_component_flag(UserBackupComponent::kSkins));
    CHECK(!out.result.succeeded);
    CHECK(out.result.error_code != 0);
    CHECK(!file_exists(user + "/skins/blue"));
    CHECK(!file_exists(user + "/.backup-staging"));
}

// Imports of the folders at the same time (each request on a thread of its own): one at a time
// through the one staging folder, every one succeeds, and the items come in once.
void test_folder_imports_at_the_same_time() {
    const std::string path = export_folders();
    Rig rig;
    const std::string user = rig.world.user_dir();
    std::atomic<int> succeeded{0};
    std::vector<std::thread> threads;
    for (int t = 0; t < 4; ++t) {
        threads.emplace_back([&] {
            const Out out = import_from(rig.service, path, kAll & ~kSettingsPart);
            if (out.result.succeeded) ++succeeded;
        });
    }
    for (std::thread& thread : threads) thread.join();
    CHECK(succeeded == 4);
    CHECK(read_file(user + "/skins/blue/skin.json") == kSkin);
    CHECK((mode_of(user + "/plugins/fake/bin/tool") & S_IXUSR) != 0);
    CHECK(!file_exists(user + "/.backup-staging"));
}

// The export's temporary file is its own (O_EXCL, a new name each time): a file at the old fixed
// name "<path>.tmp" is left alone, and the archive replaced keeps its permissions.
void test_export_temporary_file() {
    Rig rig;
    fill_folders(rig);
    const std::string dir = temp_name("temporary");
    ::mkdir(dir.c_str(), 0700);
    const std::string path = dir + "/backup.zip";
    CHECK(write_file(path + ".tmp", "someone else's"));
    CHECK(export_to(rig.service, path, kAll).result.succeeded);
    CHECK(mode_of(path) == 0600);  // a new file is private
    CHECK(read_file(path + ".tmp") == "someone else's");
    CHECK(::chmod(path.c_str(), 0644) == 0);
    CHECK(export_to(rig.service, path, kAll).result.succeeded);
    CHECK(mode_of(path) == 0644);  // replaced, with the permissions it had
    CHECK(inspect(rig.service, path).result.succeeded);
    // Nothing of the export's own is left: the archive, and the file the test put there.
    std::vector<std::string> left = files_in(dir);
    std::sort(left.begin(), left.end());
    CHECK((left == std::vector<std::string>{"backup.zip", "backup.zip.tmp"}));
}

// A table the settings tick is opened (an imported one compiled) before a session needs it, and
// not by the thread that makes or switches the session (the main thread of the input method):
// apply_config opens it on the settings writer's thread, initialize leaves it to a worker of its
// own (session_manager.h, warm_up_resources). This is the table a backup brings in.
void test_tables_are_opened_off_the_calling_thread() {
    const char* const kTicked =
        R"("languages":{"zh_hans":{"methods":["full","table:mytab"]}},"engine":{"input_style":"table:mytab"})";
    {
        Rig rig;
        CHECK(put(rig.world.user_dir() + "/tables/mytab/source/mine.txt", kTable));
        std::string applied;
        unsigned long error = 0;
        CHECK(rig.world.writer().submit(UserConfigMutationKind::kMergePatch,
                                        std::string(R"({"shape_tables":[)") + kTableEntry + "]," + kTicked + "}",
                                        &applied, &error));
        const std::uint64_t before = SessionManager::resource_loads_on_this_thread();
        Typist typist(rig.world.mgr());
        typist.text("aa");
        CHECK(typist.committed() == "\xE5\xB7\xA5");  // 工 (two codes: committed): the table is in use
        typist.end();
        CHECK(SessionManager::resource_loads_on_this_thread() == before);
        // The control: a reload opens it again on the thread that reloads (a control thread),
        // before the sessions are aligned, and the counter sees that.
        CHECK(rig.world.mgr().reload_dictionaries() == cxxime::IPCStatus::OK);
        CHECK(SessionManager::resource_loads_on_this_thread() == before + 1);
    }
    {
        // Started with the table ticked: initialize (on this thread) asks the worker.
        WorldOptions options;
        options.tweak = [&](Config& config) {
            CHECK(put(cxxime::user_data_path("tables/mytab/source/mine.txt"), kTable));
            CHECK(config.load_user_json(std::string(R"({"shape_tables":[)") + kTableEntry + "]," + kTicked + "}"));
        };
        World world(options);
        world.mgr().wait_for_resource_warm_up();
        const std::uint64_t before = SessionManager::resource_loads_on_this_thread();
        Typist typist(world.mgr());
        typist.text("aa");
        CHECK(typist.committed() == "\xE5\xB7\xA5");
        typist.end();
        CHECK(SessionManager::resource_loads_on_this_thread() == before);
    }
}

// 记忆: notes.json goes into the archive as state/notes.json and its notes join those of the other computer. The list of
// what 自动记忆 changed stays behind; notes that cannot be read are named instead of being left out in silence.
void test_notes() {
    MemoryStore& store = MemoryStore::instance();
    const auto begin = [&store](const World& world) {
        store.stop();
        store.begin_new_run();
        store.configure(*world.config());
        store.load(world.user_dir() + "/notes.json");
    };
    const auto add = [&store](const char* text) {
        std::string answer;
        CHECK(store.handle_request(nlohmann::json{{"operation", "add"}, {"text", text}, {"global", false}}.dump(), &answer));
        CHECK(nlohmann::json::parse(answer).value("ok", false));
    };
    const std::string first = "\xE6\x88\x91\xE4\xBD\x8F\xE5\x9C\xA8\xE6\x9D\xAD\xE5\xB7\x9E";  // 我住在杭州
    const std::string path = temp_name("notes") + ".zip";
    {
        Rig rig;
        begin(rig.world);
        add(first.c_str());
        CHECK(file_exists(rig.world.user_dir() + "/notes.json"));
        CHECK(export_to(rig.service, path).result.succeeded);
        bool found = false;
        for (const ZipEntry& part : parse_zip(read_file(path))) found = found || part.name == "state/notes.json";
        CHECK(found);
        if (::geteuid() != 0) {  // root reads every file
            ::chmod((rig.world.user_dir() + "/notes.json").c_str(), 0);
            begin(rig.world);
            const Out without = export_to(rig.service, temp_name("notes") + ".zip");
            CHECK(!without.result.problems.empty());
            ::chmod((rig.world.user_dir() + "/notes.json").c_str(), 0600);
        }
    }
    {
        Rig rig;
        begin(rig.world);
        add("another one");
        CHECK(import_from(rig.service, path).result.succeeded);
        CHECK(store.notes().size() == 2);
        CHECK(read_file(rig.world.user_dir() + "/notes.json").find(first) != std::string::npos);
        CHECK(import_from(rig.service, path).result.succeeded);
        CHECK(store.notes().size() == 2);  // not twice
    }
    store.stop();
    store.begin_new_run();
}

void test_every_code_is_in_the_table() {
    CHECK(!table_codes().empty());
    for (const std::uint32_t code : seen_codes()) {
        const bool known = code == 0 || table_codes().count(code) != 0 || known_gaps().count(code) != 0;
        if (!known) std::printf("  a code that is not in the table: %u\n", code);
        CHECK(known);
    }
    for (const int expected : {EILSEQ, ENOENT, EBADF, EACCES, EFBIG, EINVAL}) {
        if (seen_codes().count(static_cast<std::uint32_t>(expected)) == 0) {
            std::printf("  the test did not see errno %d\n", expected);
        }
        CHECK(seen_codes().count(static_cast<std::uint32_t>(expected)) != 0);
    }
    // the values the code sends are the errno values of this system, not Windows ones
    CHECK(seen_codes().count(13) == (EACCES == 13 ? 1u : 0u));
    for (const std::uint32_t code : seen_codes()) {
        if (code != 0) CHECK(code != 5 || EIO == 5);  // ERROR_ACCESS_DENIED (5) is EIO here
    }
}

}  // namespace

int main() {
    test_support::start_watchdog(1500, "user_backup_service_test");
    if (init_world_tests("zhiyi-backup-test") != 0) return 77;
    const std::vector<std::pair<const char*, std::function<void()>>> tests = {
        {"round trip into another world", test_round_trip_into_another_world},
        {"fuzzy and typo learning round trip", test_fuzzy_and_typo_learning_round_trip},
        {"optional fuzzy and typo learning files", test_optional_fuzzy_and_typo_learning_files},
        {"import merges", test_import_merges_with_what_the_world_has},
        {"selected components", test_selected_components},
        {"the switches of this computer stay", test_the_switches_of_this_computer_stay},
        {"the switch keys of an older backup", test_the_switch_keys_of_an_older_backup},
        {"the voice sample", test_the_voice_sample},
        {"plugins the settings choose", test_plugins_that_are_not_here_are_named},
        {"a backup without word lists or phrases", test_a_backup_without_word_lists_or_phrases},
        {"alternatives and templates (1.9.6)", test_alternatives_and_templates},
        {"archives that are wrong", test_archives_that_are_wrong},
        {"what the reader accepts", test_what_the_reader_accepts_that_it_need_not},
        {"size limits of an entry and the manifest", test_the_size_limits_of_an_entry_and_the_manifest},
        {"total size limits (read and write)", test_the_total_size_limits},
        {"a deflated entry is read", test_a_deflated_entry_is_read},
        {"broken settings take nothing", test_broken_settings_take_nothing},
        {"a broken part is left out and named", test_a_broken_part_is_left_out_and_named},
        {"a bad line of a lexicon", test_a_bad_line_of_a_lexicon},
        {"ai changes with and without callbacks", test_ai_changes_with_and_without_callbacks},
        {"the state files round trip", test_the_state_files_round_trip},
        {"whole settings replace, older ones add", test_whole_settings_replace_and_older_ones_add},
        {"skin names come back", test_skin_names_come_back},
        {"flipped and truncated archives", test_flipped_and_truncated_archives},
        {"errors of the backup file", test_errors_of_the_backup_file},
        {"service not set up, no requests", test_the_service_that_is_not_set_up_and_requests_that_are_not_requests},
        {"export destinations", test_export_destinations},
        {"export keeps the user's files", test_export_never_replaces_the_users_own_files},
        {"export runs out of room", test_export_that_runs_out_of_room},
        {"requests at the same time", test_requests_at_the_same_time},
        {"folders round trip", test_folders_round_trip},
        {"built-in table files are merged", test_builtin_table_files_are_merged},
        {"folder entries that clash", test_folder_entries_that_clash},
        {"folder imports at the same time", test_folder_imports_at_the_same_time},
        {"export temporary file", test_export_temporary_file},
        {"tables opened off the calling thread", test_tables_are_opened_off_the_calling_thread},
        {"notes of the memory", test_notes},
        {"every code is in the table", test_every_code_is_in_the_table},
    };
    const char* only = std::getenv("ZHIYI_TEST_ONLY");
    for (const auto& [name, run] : tests) {
        if (only && *only && std::string(name).find(only) == std::string::npos) continue;
        const int before = test_support::failures().load();
        const auto start = Clock::now();
        run();
        std::printf("%-40s %s (%lld ms)\n", name, test_support::failures().load() == before ? "ok" : "FAILED",
                    static_cast<long long>(std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now() - start).count()));
    }
    if (test_support::failures().load() != 0) {
        std::printf("%d check(s) failed; files kept in %s\n", test_support::failures().load(), root().c_str());
        return 1;
    }
    test_support::remove_tree(root());
    std::printf("all user backup checks passed\n");
    return 0;
}
