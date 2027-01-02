// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include "word_list_service.h"

#include <algorithm>
#include <cctype>
#include <cstdio>
#include <fstream>
#include <iterator>
#include <memory>
#include <mutex>
#include <set>
#include <sstream>
#include <stdexcept>
#include <unordered_set>
#include <vector>

#ifdef _WIN32
#include <windows.h>
#else
#include <cerrno>
#include <cstdint>
#include <ctime>
#include <pthread.h>
#include <strings.h>
#include <sys/stat.h>
#include <unistd.h>

#include <zhiyi/file.h>
#include <zhiyi/system.h>
#include <zhiyi/unicode.h>
#endif

#include <json.hpp>

#include <cxxime/config.h>
#include <cxxime/data_path.h>
#include <cxxime/english_lexicon.h>
#include <cxxime/freed_aside.h>
#include <cxxime/listed_words.h>
#include <cxxime/logging.h>
#include <cxxime/word_list.h>
#include <cxxime/word_followers.h>
#include <cxxime/word_list_control.h>

#include "session_manager.h"

namespace {

using json = nlohmann::json;

constexpr char kIndexName[] = "index.json";
using Source = cxxime::WordListInfo;
using Sources = std::vector<Source>;
using Followers = cxxime::WordFollowerTable;
struct Snapshot {
    std::shared_ptr<const Followers> table;
    std::set<std::string> unavailable;  // Display only. Never persist a failed load in the index.
};

// All file operations, including generation selection, are serialized by store_mutex().
std::string index_revision;
std::uint64_t sequence = 0;
std::string generation() {
#ifdef _WIN32
    FILETIME now{};
    GetSystemTimeAsFileTime(&now);
    return std::to_string((static_cast<std::uint64_t>(now.dwHighDateTime) << 32) | now.dwLowDateTime) +
           "-" + std::to_string(++sequence);
#else
    // The same clock as Windows' FILETIME: 100 ns since 1601. The names mean the same in a folder brought from there.
    const std::uint64_t now = static_cast<std::uint64_t>(zhiyi::platform::unix_time_ns()) / 100 + 116444736000000000ULL;
    return std::to_string(now) + "-" + std::to_string(++sequence);
#endif
}
// kGuessed: the words shown (the payload is at most 64 KiB).
constexpr std::size_t kMaxGuessedWords = 500;

#ifndef _WIN32
// The Win32 error values this file puts in a result's error_code, as errno values on macOS (the
// kWordListError* values are protocol constants and keep their numbers). Where the Windows
// settings program tells the values apart, the macOS one must too, so each has its own number:
//   ERROR_OPEN_FAILED -> ENOENT   the file to import, or a kept list's file, cannot be opened
//   ERROR_NOT_FOUND   -> ENODATA  no list or word with that id / text
//   ERROR_WRITE_FAULT -> EIO      a list or the index could not be written
//   ERROR_INVALID_DATA -> EILSEQ  a follower group that cannot be kept as asked
//   ERROR_REVISION_MISMATCH -> ESTALE  the lists, or the file to import, changed since the preview
// (Nothing on Windows tells ERROR_WRITE_FAULT from a general failure either.)
constexpr std::uint32_t ERROR_OPEN_FAILED = ENOENT;
constexpr std::uint32_t ERROR_NOT_FOUND = ENODATA;
constexpr std::uint32_t ERROR_WRITE_FAULT = EIO;
constexpr std::uint32_t ERROR_INVALID_DATA = EILSEQ;
constexpr std::uint32_t ERROR_REVISION_MISMATCH = ESTALE;
#endif

// Thread rules (macOS; Windows runs everything on the pipe server's threads):
//  - Nothing here may run on the input method's main thread, except WordListApplier::apply(), which
//    only asks its thread for a new round. Requests can take seconds (reading and resolving a 64 MB
//    list, F_FULLFSYNC of every file written), and a request has no time limit any more.
//  - store_mutex() makes every read-modify-write of index.json and the list files one step. Only
//    worker threads take it: the settings requests (WordListService), the backup import and
//    export, and the WordListApplier's thread while it reads the lists. The key
//    path must never wait for it, so nothing that holds it may be called under a session lock.
std::mutex& store_mutex() {
    static std::mutex mutex;
    return mutex;
}

#ifdef _WIN32
std::wstring widen(const std::string& s) {
    if (s.empty()) return {};
    const int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
    std::wstring w(static_cast<std::size_t>(n > 0 ? n : 0), L'\0');
    if (n > 0) MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), w.data(), n);
    return w;
}
#else
// A path is opened by its UTF-8 name here.
const std::string& widen(const std::string& s) { return s; }
#endif

std::string directory() { return cxxime::user_data_path("wordlists"); }

#ifdef _WIN32
std::string list_path(const std::string& id) { return directory() + "\\" + id + ".tsv"; }
#else
// user_data_path() joins with '/' here: a backslash would make a file with it in its name.
std::string list_path(const std::string& id) { return directory() + "/" + id + ".tsv"; }
std::string index_path() { return directory() + "/" + kIndexName; }
#endif

// A source can outlive either part. Old ordinary lists keep their original path until edited.
// Generation names never come from an import or backup.
#ifdef _WIN32
std::string data_dir() { return directory() + "\\files"; }
#else
std::string data_dir() { return directory() + "/files"; }
#endif

bool has_words(const Source& info) {
    if (!info.word_file.empty()) return true;
    if (info.format == "followers") return false;
    return info.format != "manual" || info.added || info.existing;
}

#ifdef _WIN32
std::string words_path(const Source& info) {
    return info.word_file.empty() ? list_path(info.id) : data_dir() + "\\" + info.word_file + ".tsv";
}

std::string private_path(const Source& info) {
    return data_dir() + "\\" + info.follower_file + ".private";
}
#else
std::string words_path(const Source& info) {
    return info.word_file.empty() ? list_path(info.id) : data_dir() + "/" + info.word_file + ".tsv";
}

std::string private_path(const Source& info) { return data_dir() + "/" + info.follower_file + ".private"; }
#endif

#ifdef _WIN32
bool ensure_directory() {
    const std::wstring dir = widen(directory());
    return CreateDirectoryW(dir.c_str(), nullptr) || GetLastError() == ERROR_ALREADY_EXISTS;
}
#else
bool ensure_directory() { return zhiyi::platform::create_directory(directory()); }

// DeleteFileW: a missing file is not a problem (the caller has dropped it from the index).
void remove_file(const std::string& path) { ::unlink(path.c_str()); }

// Nothing has this name (a link that leads nowhere has it). *missing: for certain, not for want of permission.
bool path_free(const std::string& path, bool* missing = nullptr) {
    struct stat found = {};
    const bool none = ::lstat(path.c_str(), &found) != 0;
    if (missing) *missing = none && (errno == ENOENT || errno == ENOTDIR);
    return none;
}

// CopyFileW, for the index and its copies: `to` has the old contents or the new, never a part.
bool copy_file(const std::string& from, const std::string& to) {
    std::string contents;
    return zhiyi::platform::read_file(from, 64 * 1024 * 1024, &contents) &&
           zhiyi::platform::write_file_atomically(to, contents);
}

struct LocalTime {
    unsigned year = 0, month = 0, day = 0, hour = 0, minute = 0, second = 0;
};

LocalTime local_time_of(std::time_t seconds) {
    std::tm tm = {};
    localtime_r(&seconds, &tm);
    LocalTime time;
    time.year = static_cast<unsigned>(tm.tm_year + 1900);
    time.month = static_cast<unsigned>(tm.tm_mon + 1);
    time.day = static_cast<unsigned>(tm.tm_mday);
    time.hour = static_cast<unsigned>(tm.tm_hour);
    time.minute = static_cast<unsigned>(tm.tm_min);
    time.second = static_cast<unsigned>(tm.tm_sec);
    return time;
}
#endif

json info_json(const cxxime::WordListInfo& info) {
    return {{"id", info.id},           {"name", info.name},         {"file_name", info.file_name},
            {"format", info.format},   {"language", info.language}, {"imported_at", info.imported_at},
            {"enabled", info.enabled}, {"read", info.read},         {"added", info.added},
            {"existing", info.existing}, {"invalid", info.invalid}, {"pinyin", info.pinyin},
            {"wubi", info.wubi},       {"guessed", info.guessed},   {"source_hash", info.source_hash}};
}

// An id names a file in the folder: letters, digits and '-' only.
bool valid_id(const std::string& id) {
    return !id.empty() && id != "my-all" && id.size() <= 48 &&
           std::all_of(id.begin(), id.end(),
                       [](char c) { return std::isalnum(static_cast<unsigned char>(c)) || c == '-'; });
}

cxxime::WordListInfo parse_info(const json& item) {
    cxxime::WordListInfo info;
    info.id = item.at("id").get<std::string>();
    info.name = item.value("name", std::string{});
    info.file_name = item.value("file_name", std::string{});
    info.format = item.value("format", std::string{});
    info.language = item.value("language", std::string{"zh"});
    info.imported_at = item.value("imported_at", std::string{});
    info.enabled = item.value("enabled", true);
    info.read = item.value("read", std::uint64_t{0});
    info.added = item.value("added", std::uint64_t{0});
    info.existing = item.value("existing", std::uint64_t{0});
    info.invalid = item.value("invalid", std::uint64_t{0});
    info.pinyin = item.value("pinyin", std::uint64_t{0});
    info.wubi = item.value("wubi", std::uint64_t{0});
    info.guessed = item.value("guessed", std::uint64_t{0});
    info.source_hash = item.value("source_hash", std::string{});
    return info;
}

bool save_index(const Sources& lists, bool legacy = false);

#ifdef _WIN32
std::string file_time_text(const std::wstring& path) {
    WIN32_FILE_ATTRIBUTE_DATA data = {};
    SYSTEMTIME utc = {}, local = {};
    if (!GetFileAttributesExW(path.c_str(), GetFileExInfoStandard, &data) ||
        !FileTimeToSystemTime(&data.ftLastWriteTime, &utc) ||
        !SystemTimeToTzSpecificLocalTime(nullptr, &utc, &local)) {
        return {};
    }
    char text[32];
    std::snprintf(text, sizeof(text), "%04u-%02u-%02u %02u:%02u", local.wYear, local.wMonth,
                  local.wDay, local.wHour, local.wMinute);
    return text;
}
#else
std::string file_time_text(const std::string& path) {
    zhiyi::platform::FileInfo info;
    if (!zhiyi::platform::get_file_info(path, &info)) return {};
    // modified_ns is since the Unix epoch; floor to seconds for times before it.
    std::int64_t seconds = info.modified_ns / 1000000000;
    if (info.modified_ns % 1000000000 < 0) --seconds;
    const LocalTime local = local_time_of(static_cast<std::time_t>(seconds));
    char text[32];
    std::snprintf(text, sizeof(text), "%04u-%02u-%02u %02u:%02u", local.year, local.month,
                  local.day, local.hour, local.minute);
    return text;
}
#endif

// The lists of the files in the folder, enabled (index.json lost or damaged: what it said of
// them is gone, their words are not).
std::vector<cxxime::WordListInfo> lists_from_files() {
    std::vector<cxxime::WordListInfo> lists;
#ifdef _WIN32
    WIN32_FIND_DATAW found = {};
    const HANDLE find = FindFirstFileW(widen(directory() + "\\*.tsv").c_str(), &found);
    if (find == INVALID_HANDLE_VALUE) return lists;
    do {
        std::wstring name = found.cFileName;
        if (name.size() <= 4) continue;
        name.resize(name.size() - 4);
        const int n = WideCharToMultiByte(CP_UTF8, 0, name.c_str(), static_cast<int>(name.size()),
                                          nullptr, 0, nullptr, nullptr);
        std::string id(static_cast<std::size_t>(n > 0 ? n : 0), '\0');
        if (n > 0) {
            WideCharToMultiByte(CP_UTF8, 0, name.c_str(), static_cast<int>(name.size()), id.data(),
                                n, nullptr, nullptr);
        }
        cxxime::ResolvedWordList list;
        if (!valid_id(id) || !cxxime::load_word_list(list_path(id), &list)) continue;
        cxxime::WordListInfo info;
        info.id = id;
        info.name = list.name.empty() ? id : list.name;
        info.language = list.language == cxxime::WordListLanguage::kEnglish ? "en" : "zh";
        info.imported_at = file_time_text(widen(list_path(id)));
        info.read = info.added = list.entries.size();
        info.pinyin = list.stats.pinyin;
        info.wubi = list.stats.wubi;
        info.guessed = list.stats.guessed;
        lists.push_back(std::move(info));
    } while (FindNextFileW(find, &found));
    FindClose(find);
#else
    std::vector<zhiyi::platform::DirectoryEntry> entries;
    if (!zhiyi::platform::list_directory(directory(), &entries)) return lists;
    for (const zhiyi::platform::DirectoryEntry& entry : entries) {
        const std::string& name = entry.name;
        if (name.size() <= 4 || name.compare(name.size() - 4, 4, ".tsv") != 0) continue;
        const std::string id = name.substr(0, name.size() - 4);
        cxxime::ResolvedWordList list;
        if (!valid_id(id) || !cxxime::load_word_list(list_path(id), &list)) continue;
        cxxime::WordListInfo info;
        info.id = id;
        info.name = list.name.empty() ? id : list.name;
        info.language = list.language == cxxime::WordListLanguage::kEnglish ? "en" : "zh";
        info.imported_at = file_time_text(list_path(id));
        info.read = info.added = list.entries.size();
        info.pinyin = list.stats.pinyin;
        info.wubi = list.stats.wubi;
        info.guessed = list.stats.guessed;
        lists.push_back(std::move(info));
    }
#endif
    std::sort(lists.begin(), lists.end(),
              [](const auto& a, const auto& b) { return a.id < b.id; });
    return lists;
}

bool migrate_legacy(Sources* lists);

#ifdef _WIN32
bool read_index(const std::wstring& path, Sources* lists, bool* migrated, std::string* revision) {
#else
bool read_index(const std::string& path, Sources* lists, bool* migrated, std::string* revision) {
#endif
    std::ifstream file(path, std::ios::binary);
    if (!file) return false;
    Sources loaded;
    try {
        const json root = json::parse(file);
        if (!root.at("lists").is_array()) return false;
        const int format = root.value("format", 1);
        if (format != 1 && format != 2) return false;
        std::set<std::string> ids;
        for (const json& item : root.at("lists")) {
            Source info = parse_info(item);
            if (!valid_id(info.id) || !ids.insert(info.id).second) return false;
            if (format == 2) {
                info.word_file = item.value("word_file", std::string{});
                info.follower_file = item.value("follower_file", std::string{});
                info.groups = item.value("groups", std::uint64_t{0});
                info.followers = item.value("followers", std::uint64_t{0});
                info.positions = item.value("positions", std::uint64_t{0});
                if ((!info.word_file.empty() && !valid_id(info.word_file)) ||
                    (!info.follower_file.empty() && !valid_id(info.follower_file)) ||
                    (info.follower_file.empty() != (info.groups == 0))) return false;
            }
            loaded.push_back(std::move(info));
        }
        *revision = root.value("revision", std::string{"legacy"});
        *migrated = format == 2;
    } catch (const json::exception&) {
        return false;  // never log a parser diagnostic containing a private word
    }
    *lists = std::move(loaded);
    return true;
}

#ifdef _WIN32
bool managed_files_present() {
    WIN32_FIND_DATAW found{};
    const HANDLE files = FindFirstFileW(widen(data_dir() + "\\*").c_str(), &found);
    if (files == INVALID_HANDLE_VALUE) {
        const DWORD error = GetLastError();
        return error != ERROR_FILE_NOT_FOUND && error != ERROR_PATH_NOT_FOUND;
    }
    bool any = false;
    do {
        if (!(found.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) {
            any = true;
            break;
        }
    } while (FindNextFileW(files, &found));
    FindClose(files);
    return any;
}
#else
bool managed_files_present() {
    std::vector<zhiyi::platform::DirectoryEntry> entries;
    int error = 0;
    if (!zhiyi::platform::list_directory(data_dir(), &entries, &error)) return error != ENOENT && error != ENOTDIR;
    // The system's own hidden files (.DS_Store) say nothing about the lists.
    return std::any_of(entries.begin(), entries.end(),
                       [](const auto& entry) { return !entry.info.is_directory && entry.name[0] != '.'; });
}
#endif

// An interrupted save, or a sharing violation while retiring an old generation,
// can leave files behind. Only touch names produced by generation(), never other
// files, folders, or the legacy word lists in the parent directory.
#ifdef _WIN32
void remove_orphans(const Sources& current, const Sources& recovery = {}) {
    const auto folder = widen(data_dir());
    if (GetFileAttributesW(folder.c_str()) & FILE_ATTRIBUTE_REPARSE_POINT) return;
    std::set<std::wstring> keep;
    for (const auto* lists : {&current, &recovery}) {
        for (const auto& list : *lists) {
            if (!list.word_file.empty()) keep.insert(widen(list.word_file) + L".tsv");
            if (!list.follower_file.empty()) keep.insert(widen(list.follower_file) + L".private");
        }
    }
    WIN32_FIND_DATAW found{};
    const HANDLE files = FindFirstFileW((folder + L"\\*").c_str(), &found);
    if (files == INVALID_HANDLE_VALUE) return;
    do {
        if (found.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) continue;
        const std::wstring name = found.cFileName;
        if (keep.count(name)) continue;
        const auto dash = name.find_first_not_of(L"0123456789");
        if (!dash || dash == std::wstring::npos || name[dash] != L'-') continue;
        const auto dot = name.find_first_not_of(L"0123456789", dash + 1);
        if (dot == dash + 1 || dot == std::wstring::npos) continue;
        if (name.substr(dot) == L".private" || name.substr(dot) == L".tsv")
            DeleteFileW((folder + L"\\" + name).c_str());
    } while (FindNextFileW(files, &found));
    FindClose(files);
}
#else
void remove_orphans(const Sources& current, const Sources& recovery = {}) {
    const std::string folder = data_dir();
    struct stat found = {};
    if (::lstat(folder.c_str(), &found) != 0 || !S_ISDIR(found.st_mode)) return;
    std::set<std::string> keep;
    for (const auto* lists : {&current, &recovery}) {
        for (const auto& list : *lists) {
            if (!list.word_file.empty()) keep.insert(list.word_file + ".tsv");
            if (!list.follower_file.empty()) keep.insert(list.follower_file + ".private");
        }
    }
    std::vector<zhiyi::platform::DirectoryEntry> entries;
    if (!zhiyi::platform::list_directory(folder, &entries)) return;
    for (const auto& entry : entries) {
        const std::string& name = entry.name;
        if (keep.count(name)) continue;
        if (::lstat((folder + "/" + name).c_str(), &found) != 0 || !S_ISREG(found.st_mode)) continue;
        const auto dash = name.find_first_not_of("0123456789");
        if (!dash || dash == std::string::npos || name[dash] != '-') continue;
        const auto dot = name.find_first_not_of("0123456789", dash + 1);
        if (dot == dash + 1 || dot == std::string::npos) continue;
        std::string rest = name.substr(dot);
        // Also what a write that did not finish left behind (write_file_atomically: ".tmp.<process>.<number>").
        const auto temporary = rest.find(".tmp.");
        if (temporary != std::string::npos && temporary && rest.find_first_not_of("0123456789.", temporary + 5) == std::string::npos) {
            rest.resize(temporary);
        }
        if (rest == ".private" || rest == ".tsv") remove_file(folder + "/" + name);
    }
}
#endif

// Never infer ownership or enabled state from a private file. A recovery copy of the
// committed index (including tombstones by omission) is the only way to restore those.
bool load_index(Sources* lists, bool cleanup = false) {
    lists->clear();
    index_revision = "empty";
#ifdef _WIN32
    const std::wstring path = widen(directory() + "\\" + kIndexName);
#else
    const std::string path = index_path();
#endif
    bool migrated = false;
    const bool primary = read_index(path, lists, &migrated, &index_revision);
    if (primary && migrated && !cleanup) return true;

#ifdef _WIN32
    const auto copy = path + L".recovery";
    const bool missing = GetFileAttributesW(copy.c_str()) == INVALID_FILE_ATTRIBUTES &&
                         GetLastError() == ERROR_FILE_NOT_FOUND;
#else
    const auto copy = path + ".recovery";
    bool missing = false;
    path_free(copy, &missing);
#endif
    Sources recovery;
    bool recovered_v2 = false;
    std::string revision;
    const bool readable = !missing && read_index(copy, &recovery, &recovered_v2, &revision);
    if (primary && migrated) {
        if (missing || (readable && recovered_v2)) remove_orphans(*lists, recovery);
        return true;
    }
#ifdef _WIN32
    const bool present = GetFileAttributesW(path.c_str()) != INVALID_FILE_ATTRIBUTES;
#else
    const bool present = !path_free(path);
#endif
    if (readable && recovered_v2) {
        // An older executable can rewrite the header as v1 and lose every file
        // generation. Prefer the last complete v2 state, retaining its v1 rewrite.
#ifdef _WIN32
        if (present) CopyFileW(path.c_str(), (path + L".damaged").c_str(), FALSE);
        if (!CopyFileW(copy.c_str(), path.c_str(), FALSE)) return false;
#else
        if (present) copy_file(path, path + ".damaged");
        if (!copy_file(copy, path)) return false;
#endif
        *lists = std::move(recovery);
        index_revision = std::move(revision);
        if (cleanup) remove_orphans(*lists);
        return true;
    }
    if (primary && (missing || readable)) {
        // A failed first replacement can leave two v1 copies. Prefer the
        // primary v1 metadata to rescanning TSV files and losing list order
        // and switches. Missing v1 paths may instead indicate a downgrade.
        if (managed_files_present()) {
            for (const auto& list : *lists) {
#ifdef _WIN32
                if (GetFileAttributesW(widen(list_path(list.id)).c_str()) == INVALID_FILE_ATTRIBUTES) return false;
#else
                if (path_free(list_path(list.id))) return false;
#endif
            }
        }
        return migrate_legacy(lists);
    }
    // An empty generation directory is normal after an aborted first import. Any
    // files in it require the exact index: scanning the legacy root would lose them.
    lists->clear();
    if (managed_files_present()) return false;
    *lists = lists_from_files();
#ifdef _WIN32
    if (present) MoveFileExW(path.c_str(), (path + L".damaged").c_str(), MOVEFILE_REPLACE_EXISTING);
#else
    if (present) zhiyi::platform::atomic_replace(path, path + ".damaged");
#endif
    if (!migrate_legacy(lists)) return false;
    if (index_revision != "empty" || (!present && lists->empty())) return true;
    return save_index(*lists);
}

#ifdef _WIN32
bool write_file(const std::wstring& path, const std::string& text) {
    std::ofstream file(path, std::ios::binary | std::ios::trunc);
    if (!file) return false;
    file.write(text.data(), static_cast<std::streamsize>(text.size()));
    file.close();
    return !!file;
}
#else
// Written whole and flushed (F_FULLFSYNC) before it gets its name: a list is never half there.
bool write_file(const std::string& path, const std::string& text) {
    return zhiyi::platform::write_file_atomically(path, text);
}
#endif

bool save_index(const Sources& lists, bool legacy) {
    if (!ensure_directory()) return false;
    json array = json::array();
    for (const auto& info : lists) {
        json item = info_json(info);
        if (!info.word_file.empty()) item["word_file"] = info.word_file;
        if (info.groups) {
            item["follower_file"] = info.follower_file;
            item["followers"] = info.followers;
            item["groups"] = info.groups;
            item["positions"] = info.positions;
        }
        array.push_back(std::move(item));
    }
    const auto revision = generation();
    std::string text;
    try {
        text = json{{"format", legacy ? 1 : 2}, {"revision", revision}, {"lists", std::move(array)}}.dump(1);
    } catch (const json::exception&) {
        return false;
    }
#ifdef _WIN32
    const std::wstring target = widen(directory() + "\\" + kIndexName);
    const std::wstring temporary = target + L".tmp";
    const std::wstring recovery = target + L".recovery";
    // A stale recovery copy must never re-enable a source after a failed/crashed write.
    if (!write_file(temporary, text)) return false;
    if (!DeleteFileW(recovery.c_str()) && GetLastError() != ERROR_FILE_NOT_FOUND) return false;
    if (!MoveFileExW(temporary.c_str(), target.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
        CopyFileW(target.c_str(), recovery.c_str(), TRUE);
        DeleteFileW(temporary.c_str());
        return false;
    }
    index_revision = revision;
    if (!legacy) CopyFileW(target.c_str(), recovery.c_str(), TRUE);
    return true;
#else
    const std::string target = index_path();
    const std::string temporary = target + ".tmp";
    const std::string recovery = target + ".recovery";
    // A stale recovery copy must never re-enable a source after a failed/crashed write.
    if (!write_file(temporary, text)) return false;
    if (::unlink(recovery.c_str()) != 0 && errno != ENOENT) {
        remove_file(temporary);
        return false;
    }
    if (!zhiyi::platform::atomic_replace(temporary, target)) {
        if (path_free(recovery)) copy_file(target, recovery);
        remove_file(temporary);
        return false;
    }
    index_revision = revision;
    if (!legacy) copy_file(target, recovery);
    return true;
#endif
}

bool read_private(const Source& source, Followers* table, bool* read_error = nullptr) {
    *table = {};
    return !source.groups ||
           (cxxime::load_word_followers(private_path(source), table, read_error) &&
            table->word_count() == source.groups && table->size() == source.followers &&
            table->position_count() == source.positions);
}

void count_private(Source* info, const Followers& table) {
    info->groups = table.word_count();
    info->followers = table.size();
    info->positions = table.position_count();
}

// The first enabled occurrence wins. Reject a change which would truncate another
// source. Build once, never copy the growing merged table at each step.
bool build_followers(const Sources& lists, Snapshot* snapshot, std::uint32_t* error = nullptr,
                     const Source* proposed = nullptr, const Followers* incoming = nullptr) {
    Followers next;
    if (snapshot) *snapshot = {};
    if (error) *error = cxxime::kWordListErrorStorage;
    const auto append = [&](const Followers& part) {
        if (next.append(part)) return true;
        if (error) *error = cxxime::kWordListErrorFollowerLimit;
        return false;
    };
    for (const auto& source : lists) {
        if (!source.enabled || !source.groups || (proposed && proposed->id == source.id)) continue;
        Followers part;
        if (!read_private(source, &part)) {
            if (snapshot) snapshot->unavailable.insert(private_path(source));
#ifdef _WIN32
            CXXIME_LOG(L"word lists: cannot read followers of %s", widen(source.id).c_str());
#else
            CXXIME_LOG(L"word lists: cannot read followers of %S", source.id.c_str());
#endif
            continue;
        }
        if (!append(part)) return false;
    }
    if (incoming && !append(*incoming)) return false;
    if (snapshot && next.word_count()) snapshot->table = std::make_shared<const Followers>(std::move(next));
    if (error) *error = 0;
    return true;
}

// A preview and a restore use the same cap. When the raw totals are over
// it, check the merged table: repeated alternatives count only once.
bool followers_fit(const Sources& lists, const Source& proposed, const Followers& groups,
                   std::uint32_t* error = nullptr) {
    if (!proposed.enabled || !groups.word_count()) return true;
    std::uint64_t count = groups.size(), keys = groups.word_count();
    for (const auto& item : lists) {
        if (!item.enabled || item.id == proposed.id) continue;
        count += item.followers;
        keys += item.groups;
    }
    return (count <= cxxime::kMaxWordFollowers && keys <= cxxime::kMaxWordFollowers) ||
           build_followers(lists, nullptr, error, &proposed, &groups);
}

// Publish a mixed source together with its new dictionaries. A position-only edit can
// normally go live without a dictionary rebuild, but must join an already pending change.
struct PendingFollowers {
    Snapshot snapshot;
    std::string folder;
    bool waiting = false;
    std::uint64_t ordinary_generation = 0;
} pending;

std::weak_ptr<const Followers> installed;
std::set<std::string> installed_unavailable;

void use_followers(Snapshot snapshot) {
    installed = snapshot.table;
    installed_unavailable = std::move(snapshot.unavailable);
    Followers::set_shared(std::move(snapshot.table));
}

void publish_followers(std::uint64_t generation) {
    std::lock_guard<std::mutex> lock(store_mutex());
    if (pending.waiting && pending.ordinary_generation == generation && pending.folder == directory()) {
        use_followers(std::move(pending.snapshot));
        pending.waiting = false;
    }
}

// References in the index are the commit point. The previous files and the current
// dictionaries remain valid throughout staging, including a failed ordinary + private save.
class SourceWrite {
public:
    explicit SourceWrite(const Sources& before) : before_(before) {}
    ~SourceWrite() {
#ifdef _WIN32
        for (const auto& path : staged_) DeleteFileW(path.c_str());
#else
        for (const auto& path : staged_) remove_file(path);
#endif
    }

    bool words(Source& info, const std::string& contents) {
        if (contents.empty()) {
            info.word_file.clear();
            return true;
        }
        info.word_file = generation();
        return stage(words_path(info), contents);
    }

    bool followers(Source& info, const Followers& table) {
        count_private(&info, table);
        if (!info.groups) {
            info.follower_file.clear();
            return true;
        }
        const std::string bytes = cxxime::serialize_word_followers(table);
        if (bytes.empty() || bytes.size() > cxxime::kMaxWordFollowerFileBytes) return false;
        info.follower_file = generation();
        return stage(private_path(info), bytes);
    }

    std::uint32_t failure = ERROR_WRITE_FAULT;

    bool commit(const Sources& lists, SessionManager* sessions, bool postpone = false) {
        const auto active = [](const Sources& sources, bool priv) {
            std::vector<std::pair<std::string, bool>> paths;
            for (const auto& source : sources) {
                if (priv ? source.groups > 0 : has_words(source))
                    paths.emplace_back(priv ? private_path(source) : words_path(source), source.enabled);
            }
            return paths;
        };
        const bool ordinary = active(before_, false) != active(lists, false);
        const bool changed = active(before_, true) != active(lists, true);
        Snapshot snapshot;
        if (changed && !build_followers(lists, &snapshot, &failure)) return false;
        failure = ERROR_WRITE_FAULT;
#ifdef _WIN32
        std::set<std::wstring> kept;
        std::vector<std::wstring> retired;
#else
        std::set<std::string> kept;
        std::vector<std::string> retired;
#endif
        for (const bool priv : {false, true}) {
            for (const auto& item : active(lists, priv)) kept.insert(widen(item.first));
            for (const auto& item : active(before_, priv)) {
                const auto file = widen(item.first);
                if (!kept.count(file)) retired.push_back(file);
            }
        }
        if (!save_index(lists)) return false;
        // Failed imports during a partial backup restore may have staged orphan parts.
        staged_.erase(std::remove_if(staged_.begin(), staged_.end(),
                                     [&](const auto& path) { return kept.count(path); }), staged_.end());
#ifdef _WIN32
        for (const auto& path : retired) DeleteFileW(path.c_str());
#else
        for (const auto& path : retired) remove_file(path);
#endif
        // save_index just retired the old recovery copy.
        remove_orphans(lists);
        if (ordinary) ++pending.ordinary_generation;
        if (changed) {
            if (sessions && (ordinary || pending.waiting)) {
                pending.snapshot = std::move(snapshot);
                pending.folder = directory();
                pending.waiting = true;
            } else {
                use_followers(std::move(snapshot));
            }
        }
        if ((ordinary || changed) && sessions && !postpone) sessions->apply_word_lists(ordinary, true);
        return true;
    }

private:
    bool stage(const std::string& path, const std::string& bytes) {
        // Establish the commit point before the first new-profile write. A
        // crash must not look like the loss of both indexes of a populated store.
        if (index_revision == "empty" && !save_index(before_)) return false;
        if (!ensure_directory()) return false;
#ifdef _WIN32
        if (!CreateDirectoryW(widen(data_dir()).c_str(), nullptr) && GetLastError() != ERROR_ALREADY_EXISTS) return false;
        const auto file = widen(path);
        if (GetFileAttributesW(file.c_str()) != INVALID_FILE_ATTRIBUTES) return false;
#else
        if (!zhiyi::platform::create_directory(data_dir())) return false;
        const std::string& file = path;
        if (!path_free(file)) return false;
#endif
        staged_.push_back(file);
        return write_file(file, bytes);
    }
    const Sources before_;
#ifdef _WIN32
    std::vector<std::wstring> staged_;
#else
    std::vector<std::string> staged_;
#endif
};

const char* format_name(cxxime::WordListFormat format) {
    switch (format) {
    case cxxime::WordListFormat::kSogouCell:
        return "scel";
    case cxxime::WordListFormat::kRime:
        return "rime";
    case cxxime::WordListFormat::kPinyinText:
        return "pinyin_text";
    case cxxime::WordListFormat::kEnglishText:
        return "english_text";
    default:
        return "";
    }
}

std::uint32_t read_error_code(cxxime::WordListReadError error) {
    switch (error) {
    case cxxime::WordListReadError::kOpen:
        return ERROR_OPEN_FAILED;
    case cxxime::WordListReadError::kTooLarge:
        return cxxime::kWordListErrorTooLarge;
    case cxxime::WordListReadError::kNoWords:
        return cxxime::kWordListErrorNoWords;
    case cxxime::WordListReadError::kNoPinyin:
        return cxxime::kWordListErrorNoPinyin;
    case cxxime::WordListReadError::kExtension:
        return cxxime::kWordListErrorExtension;
    case cxxime::WordListReadError::kFormat:
    default:
        return cxxime::kWordListErrorFormat;
    }
}

std::string file_name_of(const std::string& path) {
    const std::size_t slash = path.find_last_of("\\/");
    return slash == std::string::npos ? path : path.substr(slash + 1);
}

// "lol.scel" -> "lol"; "en.dict.yaml" -> "en".
std::string stem_of(const std::string& file_name) {
    std::string stem = file_name;
    for (const char* suffix : {".dict.yaml", ".yaml", ".yml", ".scel", ".txt", ".csv", ".tsv"}) {
        const std::size_t n = std::char_traits<char>::length(suffix);
#ifdef _WIN32
        if (stem.size() > n && _stricmp(stem.c_str() + stem.size() - n, suffix) == 0) {
#else
        if (stem.size() > n && strcasecmp(stem.c_str() + stem.size() - n, suffix) == 0) {
#endif
            stem.resize(stem.size() - n);
            break;
        }
    }
    return stem;
}

#ifdef _WIN32
std::string local_time_text() {
    SYSTEMTIME now = {};
    GetLocalTime(&now);
    char text[32];
    std::snprintf(text, sizeof(text), "%04u-%02u-%02u %02u:%02u", now.wYear, now.wMonth, now.wDay,
                  now.wHour, now.wMinute);
    return text;
}

std::string new_id(const std::vector<cxxime::WordListInfo>& lists) {
    SYSTEMTIME now = {};
    GetLocalTime(&now);
    for (unsigned n = 0;; ++n) {
        char id[48];
        std::snprintf(id, sizeof(id), "wl%04u%02u%02u%02u%02u%02u-%u", now.wYear, now.wMonth, now.wDay,
                      now.wHour, now.wMinute, now.wSecond, n);
        if (std::none_of(lists.begin(), lists.end(), [&](const auto& l) { return l.id == id; })) return id;
    }
}
#else
std::string local_time_text() {
    const LocalTime now = local_time_of(std::time(nullptr));
    char text[32];
    std::snprintf(text, sizeof(text), "%04u-%02u-%02u %02u:%02u", now.year, now.month, now.day,
                  now.hour, now.minute);
    return text;
}

std::string new_id(const std::vector<cxxime::WordListInfo>& lists) {
    const LocalTime now = local_time_of(std::time(nullptr));
    for (unsigned n = 0;; ++n) {
        char id[48];
        std::snprintf(id, sizeof(id), "wl%04u%02u%02u%02u%02u%02u-%u", now.year, now.month, now.day,
                      now.hour, now.minute, now.second, n);
        if (std::none_of(lists.begin(), lists.end(), [&](const auto& l) { return l.id == id; })) return id;
    }
}
#endif

// Upgrade only once. Keep the old file readable on a failed copy, then stop watching
// it forever. A second import cannot infer how an old merged file was assembled.
bool migrate_legacy(Sources* lists) {
    const auto old = widen(cxxime::word_followers_path());
#ifdef _WIN32
    if (GetFileAttributesW(old.c_str()) == INVALID_FILE_ATTRIBUTES) return true;
#else
    if (path_free(old)) return true;
#endif
    Followers legacy;
    if (!cxxime::load_word_followers(cxxime::word_followers_path(), &legacy)) return false;
    if (!legacy.word_count()) return true;
    // The checkpoint must still request migration if the first copy is interrupted.
    if (index_revision == "empty" && !save_index(*lists, true)) return false;
    Source source;
    source.id = new_id(*lists);
    source.language = "zh";
    source.name = "旧版跟词";
    source.file_name = "word_followers.txt";
    source.format = "followers";
    source.imported_at = local_time_text();
    SourceWrite changes(*lists);
    if (changes.followers(source, legacy)) {
        lists->push_back(source);
        if (changes.commit(*lists, nullptr)) {
#ifdef _WIN32
            DeleteFileW(old.c_str());
#else
            remove_file(old);
#endif
            return true;
        }
        lists->pop_back();
    }
    use_followers({std::make_shared<const Followers>(std::move(legacy)), {}});
    return false;
}

void fill_counts(const cxxime::ResolvedWordList& list, cxxime::WordListInfo* info) {
    info->language = list.language == cxxime::WordListLanguage::kEnglish ? "en" : "zh";
    info->read = list.stats.read;
    info->added = list.stats.added;
    info->existing = list.stats.existing;
    info->invalid = list.stats.invalid;
    info->pinyin = list.stats.pinyin;
    info->wubi = list.stats.wubi;
    info->guessed = list.stats.guessed;
}

// Imported lists of a language (My words is not one of them: it has no limit of lists).
std::size_t count_language(const std::vector<cxxime::WordListInfo>& lists, const std::string& language) {
    return static_cast<std::size_t>(std::count_if(lists.begin(), lists.end(), [&](const auto& l) {
        return !cxxime::is_my_word_list_id(l.id) &&
               (language == "followers" ? !has_words(l) : has_words(l) && l.language == language);
    }));
}

// FNV-1a of the bytes of the file and of the tables it imports, as hex: the same file is
// recognized when imported again.
std::string file_checksum(const std::string& path, const std::vector<std::string>& tables) {
    std::vector<std::string> paths = {path};
    paths.insert(paths.end(), tables.begin(), tables.end());
    std::uint64_t hash = 14695981039346656037ULL;
    char buffer[65536];
    std::uint64_t size = 0;
    for (const std::string& name : paths) {
#ifdef _WIN32
        std::ifstream file(widen(name), std::ios::binary);
#else
        std::ifstream file(name, std::ios::binary);
#endif
        if (!file) return {};
        while (file.read(buffer, sizeof(buffer)) || file.gcount() > 0) {
            const std::streamsize n = file.gcount();
            for (std::streamsize i = 0; i < n; ++i) {
                hash ^= static_cast<unsigned char>(buffer[i]);
                hash *= 1099511628211ULL;
            }
            size += static_cast<std::uint64_t>(n);
        }
    }
    char text[48];
    std::snprintf(text, sizeof(text), "%016llx-%llu", static_cast<unsigned long long>(hash),
                  static_cast<unsigned long long>(size));
    return text;
}

std::string digest(const std::string& bytes) {
    std::uint64_t hash = 14695981039346656037ULL;
    for (unsigned char c : bytes) {
        hash ^= c;
        hash *= 1099511628211ULL;
    }
    return std::to_string(hash) + "-" + std::to_string(bytes.size());
}

// At most `limit` characters (names show in one row and travel in a 64 KiB reply).
std::string first_characters(const std::string& text, std::size_t limit) {
    std::size_t count = 0;
    for (std::size_t i = 0; i < text.size(); ++i) {
        if ((static_cast<unsigned char>(text[i]) & 0xC0) != 0x80 && count++ == limit) {
            return text.substr(0, i);
        }
    }
    return text;
}

std::vector<cxxime::WordListSkipInfo> skip_infos(const cxxime::WordSkips& skips) {
    std::vector<cxxime::WordListSkipInfo> infos;
    for (const cxxime::WordSkip& skip : skips.reasons()) {
        infos.push_back({cxxime::word_skip_name(skip.reason), skip.count, skip.example});
    }
    return infos;
}

constexpr std::size_t kMaxNameCharacters = 48;
constexpr std::size_t kMaxFileNameCharacters = 64;

// Words were added that are not applied yet (WordListControlRequest::more). Guarded by store_mutex().
bool g_words_waiting = false;

struct ListFile {
    cxxime::WordListInfo info;
    std::string contents;
};

// The kept lists, the disabled ones first. A change of the lists waits for the reading only, not until they are applied.
std::vector<ListFile> read_lists(bool with_disabled, std::uint64_t* version) {
    std::lock_guard<std::mutex> lock(store_mutex());
    g_words_waiting = false;
    std::vector<cxxime::WordListInfo> lists;
    if (pending.folder != directory()) {
        pending.folder = directory();
        pending.waiting = false;
        pending.snapshot = {};
        if (const auto current = installed.lock(); current && current == Followers::shared()) use_followers({});
    }
    if (!load_index(&lists, true)) {
        CXXIME_LOG(L"%s", L"word lists: index or migration unavailable");
    } else if (lists.empty() && !pending.waiting) {
        if (const auto current = installed.lock(); current && current == Followers::shared()) use_followers({});
    } else if (!lists.empty() && !pending.waiting) {
        pending.folder = directory();
        pending.waiting = build_followers(lists, &pending.snapshot);
    }
    *version = pending.ordinary_generation;
    std::stable_partition(lists.begin(), lists.end(), [](const cxxime::WordListInfo& info) { return !info.enabled; });
    std::vector<ListFile> files;
    for (cxxime::WordListInfo& info : lists) {
        if (!has_words(info) || (!info.enabled && !with_disabled)) continue;
        std::ifstream file(widen(words_path(info)), std::ios::binary);
        std::ostringstream contents;
        contents << file.rdbuf();
        files.push_back({std::move(info), std::move(contents).str()});
    }
    return files;
}

// Hides what was learned of these words.
void withhold(cxxime::Dict& dict, const std::unordered_set<std::string>& texts) {
    std::unordered_set<std::string> learned;
    if (!texts.empty()) {
        for (const auto& entry : dict.query_candidate_preferences({}, 0, SIZE_MAX)) {
            if (texts.count(entry.text)) learned.insert(entry.text);
        }
    }
    dict.set_withheld(std::move(learned));
}

// What was learned of these words (picks, sentences), in both dictionaries.
void forget_learned(cxxime::Dict* dict, const std::unordered_set<std::string>& texts) {
    if (!dict || texts.empty()) return;
    std::vector<cxxime::LexiconEntryKey> keys;
    for (const auto& entry : dict->query_candidate_preferences({}, 0, SIZE_MAX)) {
        if (texts.count(entry.text)) keys.push_back({entry.text, entry.code});
    }
    if (!keys.empty() && !dict->delete_candidate_preferences_and_save(keys)) {
        CXXIME_LOG(L"%s", L"word lists: learned entries not deleted");
    }
}

// ---- My words (我的词表, word_list.h) ----

const char* status_name(cxxime::MyWordStatus status) {
    switch (status) {
    case cxxime::MyWordStatus::kAdded:
        return "added";
    case cxxime::MyWordStatus::kExisting:
        return "existing";
    case cxxime::MyWordStatus::kInList:
        return "in_list";
    case cxxime::MyWordStatus::kRepeated:
        return "repeated";
    default:
        return "invalid";
    }
}

const char* problem_name(cxxime::MyWordProblem problem) {
    switch (problem) {
    case cxxime::MyWordProblem::kNotPinyin:
        return "not_pinyin";
    case cxxime::MyWordProblem::kSyllableCount:
        return "syllable_count";
    case cxxime::MyWordProblem::kNoReading:
        return "no_reading";
    case cxxime::MyWordProblem::kExtraText:
        return "extra_text";
    case cxxime::MyWordProblem::kMixed:
        return "mixed";
    case cxxime::MyWordProblem::kNotText:
        return "not_text";
    case cxxime::MyWordProblem::kTooLong:
        return "too_long";
    default:
        return "";
    }
}

// "a:li" -> "a li"
std::string spaced(std::string syllables) {
    std::replace(syllables.begin(), syllables.end(), ':', ' ');
    return syllables;
}

cxxime::MyWordLineInfo line_info(const cxxime::MyWordLine& line) {
    cxxime::MyWordLineInfo info;
    info.line = static_cast<std::uint32_t>(line.line);
    info.text = first_characters(line.text, 64);  // a line too long to be a word: its start
    info.language = line.language == cxxime::WordListLanguage::kEnglish ? "en" : "zh";
    info.status = status_name(line.status);
    info.problem = problem_name(line.problem);
    info.syllables = spaced(line.syllables);
    info.wubi = line.wubi;
    info.guessed = line.guessed_reading;
    info.pinyin_known = line.pinyin_known;
    info.wubi_known = line.wubi_known;
    info.code = line.code;
    return info;
}

cxxime::WordListLanguage my_list_language(const std::string& id) {
    return id == cxxime::kMyEnglishWordListId ? cxxime::WordListLanguage::kEnglish
                                              : cxxime::WordListLanguage::kChinese;
}

// My words of a language (`id` my-zh / my-en): an empty list when there is none yet.
cxxime::ResolvedWordList load_mine(const std::vector<cxxime::WordListInfo>& lists, const std::string& id) {
    cxxime::ResolvedWordList list;
    const auto kept = std::find_if(lists.begin(), lists.end(), [&](const auto& l) { return l.id == id; });
    if (kept == lists.end() || !has_words(*kept) || !cxxime::load_word_list(words_path(*kept), &list)) {
        list = cxxime::ResolvedWordList{};
        list.language = my_list_language(id);
    }
    return list;
}

// Writes My words of a language and updates its entry in `lists` (the caller saves the index).
// A personal source may still have followers after its last ordinary word is removed.
bool store_mine(std::vector<cxxime::WordListInfo>* lists, const std::string& id,
                cxxime::ResolvedWordList list, SourceWrite& changes) {
    auto it = std::find_if(lists->begin(), lists->end(), [&](const auto& l) { return l.id == id; });
    if (list.entries.empty() && list.existing_english.empty()) {
        if (it != lists->end()) {
            if (it->groups) {
                list.language = my_list_language(id);
                list.stats = {};
                fill_counts(list, &*it);
                it->word_file.clear();
            } else {
                lists->erase(it);
            }
        }
        return true;
    }
    list.language = my_list_language(id);
    list.name.clear();
    list.stats = cxxime::WordListStats{};
    for (const cxxime::WordListEntry& e : list.entries) {
        list.stats.pinyin += e.syllables.empty() ? 0 : 1;
        list.stats.wubi += e.wubi.empty() ? 0 : 1;
        list.stats.guessed += e.guessed_reading ? 1 : 0;
    }
    list.stats.read = list.stats.added = list.entries.size() + list.existing_english.size();
    if (it == lists->end()) {
        cxxime::WordListInfo info;
        info.id = id;
        info.format = "manual";
        info.enabled = true;
        // My words first, Chinese before English.
        const auto at = id == cxxime::kMyChineseWordListId
                            ? lists->begin()
                            : std::find_if(lists->begin(), lists->end(), [](const auto& l) {
                                  return !cxxime::is_my_word_list_id(l.id);
                              });
        it = lists->insert(at, std::move(info));
    }
    fill_counts(list, &*it);
    it->imported_at = local_time_text();  // the last change
    return changes.words(*it, cxxime::word_list_contents(list));
}

// Chinese words leaving My words: what was learned of the ones no list has any more goes too.
std::unordered_set<std::string> texts_only_removed(const std::vector<cxxime::WordListInfo>& lists,
                                                   std::unordered_set<std::string> texts) {
    for (const auto& info : lists) {
        if (texts.empty()) break;
        cxxime::ResolvedWordList list;
        if (!has_words(info)) continue;
        if (!cxxime::load_word_list(words_path(info), &list)) return {};  // another owner is possible
        for (const auto& e : list.entries) texts.erase(e.text);
    }
    return texts;
}

bool same_word(const cxxime::WordListEntry& entry, const cxxime::MyWordInfo& word,
               cxxime::WordListLanguage language) {
    if (entry.text != word.text) return false;
    return language == cxxime::WordListLanguage::kEnglish ||
           (spaced(entry.reading()) == word.syllables && entry.wubi == word.wubi);
}

cxxime::MyWordInfo word_info(const cxxime::WordListEntry& entry, cxxime::WordListLanguage language) {
    cxxime::MyWordInfo word;
    word.language = language == cxxime::WordListLanguage::kEnglish ? "en" : "zh";
    word.text = entry.text;
    word.syllables = spaced(entry.reading());
    word.wubi = entry.wubi;
    word.guessed = entry.guessed_reading;
    return word;
}

std::string lowercase(std::string text) {
    for (char& c : text) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return text;
}

// A word a search finds: its text holds the query (letters case-insensitive), or its pinyin
// (without spaces) or Wubi code or English letters start with it.
bool word_matches(const cxxime::WordListEntry& entry, const std::string& query) {
    if (query.empty()) return true;
    const std::string q = lowercase(query);
    if (lowercase(entry.text).find(q) != std::string::npos) return true;
    std::string letters;
    for (char c : q) {
        if (c != ' ' && c != '\'') letters += c;
    }
    if (letters.empty()) return false;
    std::string pinyin;
    for (char c : entry.reading()) {
        if (c != ':') pinyin += c;
    }
    return (!pinyin.empty() && pinyin.rfind(letters, 0) == 0) ||
           (!entry.wubi.empty() && entry.wubi.rfind(letters, 0) == 0) ||
           cxxime::english_word_code(entry.text).rfind(letters, 0) == 0;
}

}  // namespace

void apply_word_lists(const WordListTarget& target, const std::atomic<bool>& give_up) {
    cxxime::Dict& pinyin = *target.pinyin;
    cxxime::Dict& wubi = *target.wubi;
    cxxime::ExtensionWords words;
    std::vector<cxxime::ExtensionWord> mine;  // the Chinese words of My words
    std::unordered_set<std::string> off;      // new words that only disabled lists have
    // With nothing learned there is nothing of a disabled list to hide.
    const bool learned = pinyin.candidate_preference_count() + wubi.candidate_preference_count() > 0;
    std::uint64_t version = 0;
    for (ListFile& file : read_lists(learned, &version)) {
        if (give_up) return;
        cxxime::ResolvedWordList list;
        if (!cxxime::parse_word_list_contents(file.contents, &list)) {
            CXXIME_LOG(L"word lists: %S unreadable", file.info.id.c_str());
            continue;
        }
        file.contents = {};
        if (!file.info.enabled) {
            for (auto& e : list.entries) {
                if (e.new_to_system()) off.insert(std::move(e.text));
            }
            continue;
        }
        const auto listed = static_cast<std::ptrdiff_t>(words.listed.size());
        cxxime::collect_extension_words(list, &words);
        if (file.info.id == cxxime::kMyChineseWordListId) mine.assign(words.listed.begin() + listed, words.listed.end());
        if (!off.empty()) {
            for (const auto& e : list.entries) off.erase(e.text);
        }
    }
    if (give_up) return;
    withhold(pinyin, off);
    withhold(wubi, off);
    cxxime::deduplicate_extension_words(&words);
    CXXIME_LOG(L"word lists: applying chinese=%zu pinyin=%zu wubi=%zu english=%zu listed=%zu off=%zu",
               words.listed.size(), words.pinyin.size(), words.wubi.size(), words.english.size(),
               words.listed_english.size(), off.size());
    if (give_up) return;
    // What the user put into My words himself is his own, however common, and is told first.
    cxxime::remove_common_words(pinyin, target.common_word, &words.listed);
    for (cxxime::ExtensionWord& word : words.listed) word.imported = true;
    words.listed.insert(words.listed.end(), std::make_move_iterator(mine.begin()), std::make_move_iterator(mine.end()));
    const std::shared_ptr<const cxxime::ListedWords> listed =
        cxxime::freed_aside(std::make_unique<cxxime::ListedWords>(std::move(words.listed)));
    if (give_up) return;
    cxxime::EnglishLexicon::set_extension(std::move(words.english), std::move(words.listed_english));
    pinyin.set_listed_words(listed);
    wubi.set_listed_words(listed);
    if (!wubi.set_extension(std::move(words.wubi), &give_up) || !pinyin.set_extension(std::move(words.pinyin), &give_up)) return;
    if (!give_up) publish_followers(version);
    if (off.empty()) return;
    withhold(pinyin, off);  // a word may have been picked meanwhile
    withhold(wubi, off);
}

WordListApplier::~WordListApplier() {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        ending_ = true;
        give_up_ = true;
    }
    changed_.notify_all();
    if (thread_.joinable()) thread_.join();
}

void WordListApplier::apply(bool rebuild, bool refresh) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (rebuild) {
        wanted_ = true;
        give_up_ = true;
    }
    refresh_wanted_ |= refresh;
    if (!thread_.joinable()) thread_ = std::thread([this] { run(); });
    changed_.notify_all();
}

void WordListApplier::wait() {
    std::unique_lock<std::mutex> lock(mutex_);
    changed_.wait(lock, [this] { return !wanted_ && !refresh_wanted_ && !applying_; });
}

void WordListApplier::run() {
#ifdef _WIN32
    SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_BELOW_NORMAL);  // the keys first
#else
    pthread_set_qos_class_self_np(QOS_CLASS_UTILITY, 0);  // the keys first
#endif
    std::unique_lock<std::mutex> lock(mutex_);
    while (true) {
        changed_.wait(lock, [this] { return wanted_ || refresh_wanted_ || ending_; });
        if (ending_) return;
        const bool rebuild = wanted_, refresh = refresh_wanted_;
        wanted_ = refresh_wanted_ = give_up_ = false;
        applying_ = true;
        lock.unlock();
        try {
            if (rebuild) {
                const WordListTarget target = target_();
                if (target.pinyin && target.wubi) apply_word_lists(target, give_up_);
            }
            if (refresh && refresh_ && !give_up_) refresh_();
        } catch (const std::exception& e) {  // no memory for them
            CXXIME_LOG(L"word lists: not applied (%S)", e.what());
        }
        lock.lock();
        if (refresh && wanted_) refresh_wanted_ = true;
        applying_ = false;
        changed_.notify_all();
    }
}

namespace {

// A list as a backup's problems name it (My words have no name).
std::string backup_list_name(const cxxime::WordListInfo& info) {
#ifdef _WIN32
    return info.name.empty() ? "wordlists\\" + info.id + ".tsv" : info.name;
#else
    return info.name.empty() ? "wordlists/" + info.id + ".tsv" : info.name;
#endif
}

void add_problem(cxxime::UserBackupProblems* problems, const char* reason, const std::string& name) {
    if (problems) (*problems)[reason].push_back(name);
}

}  // namespace

std::string snapshot_word_lists(std::size_t max_size, cxxime::UserBackupProblems* problems) {
    // 1.9.5 requires format 1 and a valid ordinary TSV in every lists[] entry.
    // Extra fields are ignored. Keep a source without a TSV out of lists[] altogether.
    const std::string begin = R"({"format":1,"lists":[)";
    const std::string extra = R"(],"follower_lists":[)";
    const std::string end = "]}";
    std::lock_guard<std::mutex> lock(store_mutex());
    std::vector<cxxime::WordListInfo> kept;
    if (!load_index(&kept)) {
        add_problem(problems, cxxime::kBackupBroken, "wordlists.json");
        return {};
    }
    // My words first: there is no file to import them from again.
    std::stable_partition(kept.begin(), kept.end(), [](const cxxime::WordListInfo& info) {
        return cxxime::is_my_word_list_id(info.id);
    });
    std::string lists, standalone;
    std::size_t ordinary_count = 0;
    for (const cxxime::WordListInfo& info : kept) {
        const bool ordinary = has_words(info);
        if (!ordinary && !info.groups) continue;
        std::string words;
        if (ordinary) {
            std::ifstream file(widen(words_path(info)), std::ios::binary);
            std::ostringstream contents;
            contents << file.rdbuf();
            words = std::move(contents).str();
            cxxime::ResolvedWordList list;
            if (!file || !cxxime::parse_word_list_contents(words, &list)) {
                add_problem(problems, cxxime::kBackupBroken, backup_list_name(info));
                continue;
            }
        }
        std::string item;
        try {
            json document = info_json(info);
            if (ordinary) document["contents"] = std::move(words);
            else document["before"] = ordinary_count;  // restore the original order of enabled sources
            if (info.groups) {
                Followers table;
                if (!read_private(info, &table)) {
                    add_problem(problems, cxxime::kBackupBroken, backup_list_name(info));
                    if (!ordinary) continue;
                } else {
                    document["follower_groups"] = cxxime::serialize_word_followers(table);
                }
            }
            item = document.dump();
        } catch (const json::exception&) {
            add_problem(problems, cxxime::kBackupBroken, backup_list_name(info));
            continue;
        }
        auto& target = ordinary ? lists : standalone;
        if (!target.empty()) item.insert(0, ",");
        const std::size_t extension = ordinary && standalone.empty() ? 0 : extra.size() + standalone.size();
        if (begin.size() + lists.size() + extension + item.size() + end.size() > max_size) {
            add_problem(problems, cxxime::kBackupTooLarge, backup_list_name(info));
            continue;
        }
        target += item;
        if (ordinary) ++ordinary_count;
    }
    if (!standalone.empty()) lists += extra + standalone;
    return lists.empty() ? std::string() : begin + lists + end;
}

namespace {

struct BackupSource {
    Source info;
    std::string words;
    Followers groups;
};

// Follower rows are already typed. Do not run heuristics (or put their text into a
// validation diagnostic) on them, and never accept a local file reference from an archive.
bool parse_backup(const std::string& contents, std::vector<BackupSource>* lists,
                  cxxime::UserBackupProblems* problems) {
    const json root = json::parse(contents, nullptr, false);
    if (!root.is_object() || !root.contains("format") ||
        (root["format"] != 1 && root["format"] != 2) ||
        !root.contains("lists") || !root["lists"].is_array()) return false;
    // Early 1.9.6 previews used a format-2 list with inline groups and empty contents
    // for a follower-only source. The current writer is also readable by 1.9.5.
    const bool preview = root["format"] == 2;
    const char* field = preview ? "private_groups" : "follower_groups";
    std::set<std::string> ids;
    const auto parse_item = [&](const json& item, bool standalone) {
        Source info;
        try {
            info = parse_info(item);
            info.name = first_characters(info.name, kMaxNameCharacters);
            info.file_name = first_characters(info.file_name, kMaxFileNameCharacters);
            std::string words;
            if (!standalone) words = item.at("contents").get<std::string>();
            cxxime::ResolvedWordList list;
            Followers groups;
            const auto value = item.find(field);
            const bool valid_groups = value != item.end() && value->is_string() &&
                info.id != cxxime::kMyEnglishWordListId &&
                cxxime::parse_saved_word_followers(value->get_ref<const std::string&>(), &groups) &&
                groups.word_count();
            const bool valid_words = words.empty() ? (standalone || preview) && valid_groups
                                                    : cxxime::parse_word_list_contents(words, &list);
            if (valid_id(info.id) && valid_words && ids.insert(info.id).second) {
                // A damaged extension must not prevent recovery of a valid ordinary TSV.
                if (value != item.end() && !valid_groups) {
                    add_problem(problems, cxxime::kBackupBroken, backup_list_name(info));
                    groups = {};
                }
                if (words.empty()) {
                    info.added = info.existing = info.read = 0;
                    info.source_hash.clear();
                }
                if (cxxime::is_my_word_list_id(info.id)) {
                    info.format = "manual";
                    info.language = info.id == cxxime::kMyEnglishWordListId ? "en" : "zh";
                } else if (words.empty()) {
                    info.format = "followers";
                    info.language = "zh";
                } else {
                    info.language = list.language == cxxime::WordListLanguage::kEnglish ? "en" : "zh";
                }
                count_private(&info, groups);
                lists->push_back({std::move(info), std::move(words), std::move(groups)});
                return;
            }
        } catch (const json::exception&) {
        }
        add_problem(problems, cxxime::kBackupBroken, backup_list_name(info));
    };
    const json& ordinary = root["lists"];
    std::size_t next = 0;
    const auto take_ordinary = [&](std::size_t end) {
        while (next < end) parse_item(ordinary[next++], false);
    };
    if (!preview && root.contains("follower_lists")) {
        const json& extra = root["follower_lists"];
        if (!extra.is_array()) {
            add_problem(problems, cxxime::kBackupBroken, "wordlists.json");
        } else {
            for (const auto& item : extra) {
                if (!item.is_object() || !item.contains("before") || !item["before"].is_number_unsigned() ||
                    item["before"] < next || item["before"] > ordinary.size() || item.contains("contents")) {
                    add_problem(problems, cxxime::kBackupBroken, "wordlists.json");
                    continue;
                }
                take_ordinary(item["before"].get<std::size_t>());
                parse_item(item, true);
            }
        }
    }
    take_ordinary(ordinary.size());
    return true;
}

bool same_contents(const Source& source, const Followers& groups) {
    if (source.groups != groups.word_count() || source.followers != groups.size()) return false;
    if (!source.groups) return true;
    Followers previous;
    return read_private(source, &previous) && previous.groups() == groups.groups() &&
           (!groups.position_count() || cxxime::serialize_word_followers(previous) ==
                                       cxxime::serialize_word_followers(groups));
}

// Personal groups merge by word. Never let an older backup change an existing group's
// selected alternatives or position. The ordinary entries retain their existing merge rules.
bool restore_personal(const BackupSource& source, const Source* found, Sources& lists,
                      SourceWrite& changes, bool* updated, bool* limited, cxxime::UserBackupProblems* problems) {
    const auto& id = source.info.id;
    const bool existed = found != nullptr;
    Followers groups;
    // Repair missing or malformed data, but never replace a file we could not read.
    bool read_error = false;
    if (existed && source.groups.word_count() && !read_private(*found, &groups, &read_error)) {
        groups = {};
        if (read_error) add_problem(problems, cxxime::kBackupInUse, backup_list_name(*found));
    }
    const auto old_size = groups.word_count();
    for (const auto& [word, values] : source.groups.groups()) {
        if (read_error) break;
        if (groups.lookup(word)) continue;
        if (!groups.set_position(word, source.groups.position(word)) || !groups.set_values(word, values)) {
            *limited = true;
            break;
        }
    }
    if (groups.word_count() != old_size && !followers_fit(lists, existed ? *found : source.info, groups))
        *limited = true;
    // Keep an existing personal list usable even if only its ordinary words
    // fit. A new source can instead be restored whole with its switch off.
    const bool save_groups = old_size != groups.word_count() && (!*limited || !existed);
    cxxime::ResolvedWordList mine = load_mine(lists, id);
    if (existed && has_words(*found) && mine.entries.empty() && mine.existing_english.empty()) return false;
    std::unordered_set<std::string> keys;
    for (const auto& e : mine.entries) keys.insert(cxxime::my_word_key(e, mine.language));
    for (const auto& e : mine.existing_english) keys.insert(cxxime::my_word_key(e, mine.language));
    const auto original = keys.size();
    if (!source.words.empty()) {
        cxxime::ResolvedWordList theirs;
        if (!cxxime::parse_word_list_contents(source.words, &theirs) || theirs.language != mine.language) return false;
        for (auto& e : theirs.entries) {
            if (keys.insert(cxxime::my_word_key(e, mine.language)).second) mine.entries.push_back(std::move(e));
        }
        for (auto& e : theirs.existing_english) {
            if (keys.insert(cxxime::my_word_key(e, mine.language)).second) mine.existing_english.push_back(std::move(e));
        }
    }
    *updated = original != keys.size() || save_groups;
    if (!*updated) return true;
    Sources next = lists;
    if (original != keys.size() && !store_mine(&next, id, std::move(mine), changes)) return false;
    auto current = std::find_if(next.begin(), next.end(), [&](const auto& l) { return l.id == id; });
    if (current == next.end()) current = next.insert(next.begin(), source.info);
    if (!existed) current->enabled = source.info.enabled && !*limited;
    if (save_groups && !changes.followers(*current, groups)) return false;
    lists = std::move(next);
    return true;
}

}  // namespace

bool validate_word_lists_backup(const std::string& contents) {
    std::vector<BackupSource> lists;
    cxxime::UserBackupProblems problems;
    return parse_backup(contents, &lists, &problems) && problems.empty();
}

#ifndef _WIN32
// The lambdas below capture a structured binding of the loop: C++20, accepted by clang in C++17.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wc++20-extensions"
#endif
void merge_word_lists_backup(SessionManager* sessions, const std::string& contents,
                             std::size_t* imported, std::size_t* skipped,
                             cxxime::UserBackupProblems* problems) {
    std::vector<BackupSource> backup;
    if (!parse_backup(contents, &backup, problems)) {
        add_problem(problems, cxxime::kBackupBroken, "wordlists.json");
        return;
    }
    std::lock_guard<std::mutex> lock(store_mutex());
    Sources lists;
    if (!load_index(&lists)) {
        for (const auto& saved : backup) add_problem(problems, cxxime::kBackupNotWritten, backup_list_name(saved.info));
        return;
    }
    SourceWrite changes(lists);
    std::vector<std::string> taken;  // counted as imported once the index is written
    std::vector<std::string> disabled;  // report switched-off sources only after the commit
    for (auto& saved : backup) {
        auto& info = saved.info;
        const std::string label = backup_list_name(info);
        const auto local = std::find_if(lists.begin(), lists.end(), [&](const auto& l) { return l.id == info.id; });
        if (cxxime::is_my_word_list_id(info.id)) {
            const bool existed = local != lists.end();
            bool updated = false, limited = false;
            if (!restore_personal(saved, existed ? &*local : nullptr, lists, changes, &updated, &limited, problems)) {
                add_problem(problems, cxxime::kBackupNotWritten, label);
                continue;
            }
            if (limited && existed) add_problem(problems, cxxime::kBackupFollowersSkipped, label);
            else if (limited) disabled.push_back(label);
            if (updated) taken.push_back(label);
            else if (skipped) ++*skipped;
            continue;
        }
        if (local != lists.end()) {
            // A previous public restore may have brought only the ordinary part. Attach a
            // missing private part only to an identical ordinary revision and keep local switches.
            if (info.groups && !local->groups && !saved.words.empty() && has_words(*local)) {
                std::ifstream f(widen(words_path(*local)), std::ios::binary);
                std::ostringstream data;
                data << f.rdbuf();
                if (f && data.str() == saved.words) {
                    Source updated = *local;
                    if (!followers_fit(lists, updated, saved.groups)) {
                        add_problem(problems, cxxime::kBackupFollowersSkipped, label);
                    } else if (!changes.followers(updated, saved.groups)) {
                        add_problem(problems, cxxime::kBackupNotWritten, label);
                    } else {
                        *local = std::move(updated);
                        taken.push_back(label);
                    }
                    continue;
                }
            }
            if (skipped) ++*skipped;
            continue;
        }
        const bool kept = std::any_of(lists.begin(), lists.end(), [&](const auto& l) {
            return !cxxime::is_my_word_list_id(l.id) && info.source_hash == l.source_hash &&
                   (info.groups || !info.source_hash.empty()) && same_contents(l, saved.groups);
        });
        if (kept) {
            if (skipped) ++*skipped;
            continue;
        }
        if (count_language(lists, saved.words.empty() ? "followers" : info.language) >= cxxime::kMaxWordListsPerLanguage) {
            add_problem(problems, cxxime::kBackupNoRoom, label);
            continue;
        }
        if (!changes.words(info, saved.words) || !changes.followers(info, saved.groups)) {
            add_problem(problems, cxxime::kBackupNotWritten, label);
            continue;
        }
        if (!followers_fit(lists, info, saved.groups)) {
            info.enabled = false;
            disabled.push_back(label);
        }
        lists.push_back(info);
        taken.push_back(label);
    }
    if (taken.empty()) return;
    if (!changes.commit(lists, sessions)) {
        for (const std::string& name : taken) add_problem(problems, cxxime::kBackupNotWritten, name);
        return;
    }
    for (const auto& name : disabled) add_problem(problems, cxxime::kBackupFollowersDisabled, name);
    if (imported) *imported += taken.size();
}

#ifndef _WIN32
#pragma clang diagnostic pop
#endif

namespace {

using Request = cxxime::WordListControlRequest;
using Answer = cxxime::WordListControlResult;
using Op = cxxime::WordListOperation;

void query_followers(const Request& request, const Followers& table, Answer* result) {
    const std::string query = lowercase(request.query);
    const auto matches = [&](const std::string& t) { return lowercase(t).find(query) != std::string::npos; };
    for (const auto& [anchor, values] : table.groups()) {
        if (!request.anchor.empty() && anchor != request.anchor) continue;
        if (!query.empty() && !matches(anchor) && std::none_of(values.begin(), values.end(), matches)) continue;
        const int position = table.position(anchor);
        const auto add = [&](const std::string& t) {
            if (result->total++ >= request.offset && result->followers.size() < request.limit)
                result->followers.push_back({anchor, t, position, values.size()});
        };
        if (request.position_only) {
            if (position) add({});
            continue;
        }
        if (values.empty()) add({});
        for (const auto& t : values) add(t);
    }
    result->succeeded = true;
}

// Add words appends; an explicit group edit replaces. Imported values are read-only.
bool edit_group(const Request& request, Sources& lists, SourceWrite& changes, Answer& result, bool preview) {
    const bool adding = request.operation != Op::kSetFollowers;
    const std::string id = adding ? cxxime::kMyChineseWordListId : request.id;
    auto item = std::find_if(lists.begin(), lists.end(), [&](const auto& info) { return info.id == id; });
    if ((item == lists.end() && id != cxxime::kMyChineseWordListId) ||
        (id != cxxime::kMyChineseWordListId && !request.position_only)) {
        result.error_code = ERROR_NOT_FOUND;
        return false;
    }
    Followers table;
    if (item != lists.end() && !read_private(*item, &table)) {
        result.error_code = cxxime::kWordListErrorStorage;
        return false;
    }
    const auto& word = request.anchor;
    const auto* prior = table.lookup(word);
    if (id != cxxime::kMyChineseWordListId) {
        if (!prior) {
            result.error_code = ERROR_NOT_FOUND;
            return false;
        }
        // A group without alternatives only stores its position. Clearing
        // that slot would remove the group, possibly the entire import.
        if (prior->empty() && !request.position) {
            result.error_code = ERROR_INVALID_DATA;
            return false;
        }
    }
    std::vector<std::string> values;
    if (adding && prior) values = *prior;
    values.insert(values.end(), request.values.begin(), request.values.end());
    // Do not clear an existing position when just appending another alternative.
    if ((!request.position_only && !table.set_values(word, values)) ||
        ((!adding || request.position) && !table.set_position(word, request.position))) {
        result.error_code = ERROR_INVALID_DATA;
        return false;
    }
    if (preview) return true;
    if (item == lists.end()) {
        if (!table.word_count()) {
            result.error_code = cxxime::kWordListErrorNothingNew;
            return false;
        }
        Source source;
        source.id = id;
        source.language = "zh";
        source.format = "manual";
        source.imported_at = local_time_text();
        item = lists.insert(lists.begin(), source);
    }
    if (!table.word_count() && !has_words(*item)) {
        lists.erase(item);
    } else if (!changes.followers(*item, table)) {
        result.error_code = ERROR_WRITE_FAULT;
        return false;
    }
    return true;
}

#ifndef _WIN32
// The file of a request to look at or import a list: read, and every word looked up in the dictionaries.
struct ImportedFile {
    cxxime::WordListSource source;
    cxxime::WordListReadError error = cxxime::WordListReadError::kNone;
    std::string checksum;
    cxxime::ResolvedWordList list;
};

ImportedFile read_import(const std::string& path, const cxxime::Dict* pinyin, const cxxime::Dict* wubi) {
    ImportedFile file;
    // read_word_list takes a wide path: one code point per element here.
    file.error = cxxime::read_word_list(zhiyi::platform::utf8_to_wide(path), &file.source);
    if (file.error != cxxime::WordListReadError::kNone) return file;
    file.checksum = file_checksum(path, file.source.table_files);
    const auto english = cxxime::EnglishLexicon::builtin();
    file.list = cxxime::resolve_word_list(file.source, pinyin, wubi, english.get());
    return file;
}
#endif

std::unordered_set<std::string> learned_in(const Source& source) {
    std::unordered_set<std::string> texts;
    cxxime::ResolvedWordList removed;
    if (has_words(source) && cxxime::load_word_list(words_path(source), &removed)) {
        const bool english = removed.language == cxxime::WordListLanguage::kEnglish;
        for (const auto& entry : removed.entries) {
            if (english || entry.new_to_system()) texts.insert(entry.text);
        }
    }
    return texts;
}

}  // namespace

bool WordListService::handle_request(const std::string& payload, std::string* response) {
    cxxime::WordListControlRequest request;
    if (!response || !cxxime::decode_word_list_request(payload, &request)) return false;
    cxxime::WordListControlResult result;
    result.operation = request.operation;
#ifdef _WIN32
    const std::shared_ptr<cxxime::Dict> pinyin = sessions_->dictionary(cxxime::UserDictKind::PINYIN);
    const std::shared_ptr<cxxime::Dict> wubi = sessions_->dictionary(cxxime::UserDictKind::WUBI);

    std::lock_guard<std::mutex> lock(store_mutex());
#else
    // The lists themselves are applied by the WordListApplier, which asks for the dictionaries at the
    // start of each round, and a reload asks for a new round. What was learned of removed words is
    // forgotten here, in the dictionaries the sessions use: a reload that swapped them meanwhile would
    // bring it back, so these operations take reload_mutex_ first (the order a reload has) and keep it
    // to their end. A list put in place of another removes words too.
    const bool importing = request.operation == Op::kPreview || request.operation == Op::kImport;
    // A list to import (up to 64 MB) is read and resolved first, with nothing locked: it can take seconds.
    ImportedFile imported;
    if (importing && !request.path.empty()) {
        imported = read_import(request.path, sessions_->dictionary(cxxime::UserDictKind::PINYIN).get(),
                               sessions_->dictionary(cxxime::UserDictKind::WUBI).get());
    }
    std::unique_lock<std::mutex> reload_lock;
    if (request.operation == Op::kRemove || request.operation == Op::kRemoveWords ||
        (request.operation == Op::kImport && !request.id.empty())) {
        reload_lock = sessions_->lock_reload();
    }
    const std::shared_ptr<cxxime::Dict> pinyin = sessions_->dictionary(cxxime::UserDictKind::PINYIN);
    const std::shared_ptr<cxxime::Dict> wubi = sessions_->dictionary(cxxime::UserDictKind::WUBI);

    // Let go of for what takes long and does not need the store: forgetting what was learned of
    // removed words (a flushed write of a dictionary).
    std::unique_lock<std::mutex> lock(store_mutex());
    std::unordered_set<std::string> forget_after_unlock;
#endif
    std::vector<cxxime::WordListInfo> lists;
    if (!load_index(&lists)) {
        result.error_code = cxxime::kWordListErrorStorage;
        return cxxime::encode_word_list_result(result, response);
    }
    const auto find = [&](const std::string& id) {
        return std::find_if(lists.begin(), lists.end(), [&](const auto& l) { return l.id == id; });
    };

    if (!request.revision.empty() && request.revision != index_revision) {
        result.error_code = ERROR_REVISION_MISMATCH;
        result.revision = index_revision;
        return cxxime::encode_word_list_result(result, response);
    }
    SourceWrite changes(lists);
    switch (request.operation) {
    case cxxime::WordListOperation::kList:
        if (g_words_waiting) sessions_->apply_word_lists(true, true);
        result.succeeded = true;
        break;

    case cxxime::WordListOperation::kPreview:
    case cxxime::WordListOperation::kImport: {
        const auto replaced = find(request.id);
        if (!request.id.empty() && (replaced == lists.end() || cxxime::is_my_word_list_id(request.id))) {
            result.error_code = ERROR_NOT_FOUND;
            break;
        }
        Followers groups;
        if (!request.followers_path.empty() &&
            (!cxxime::load_word_followers(request.followers_path, &groups) || !groups.word_count())) {
            result.error_code = cxxime::kWordListErrorFormat;
            break;
        }
        Source& info = result.list;
        cxxime::ResolvedWordList list;
        if (!request.path.empty()) {
#ifdef _WIN32
            cxxime::WordListSource source;
            const auto error = cxxime::read_word_list(widen(request.path), &source);
#else
            const cxxime::WordListSource& source = imported.source;
            const cxxime::WordListReadError error = imported.error;
#endif
            for (const std::string& table : source.missing_tables) {
                if (info.missing_tables.size() == cxxime::kMaxMissingTables) {
                    info.missing_tables.push_back("…");
                    break;
                }
                info.missing_tables.push_back(first_characters(table, kMaxNameCharacters));
            }
            if (error != cxxime::WordListReadError::kNone) {
                info.skips = skip_infos(source.skips);
                result.error_code = read_error_code(error);
                break;
            }
#ifdef _WIN32
            info.source_hash = file_checksum(request.path, source.table_files);
            const auto english = cxxime::EnglishLexicon::builtin();
            list = cxxime::resolve_word_list(source, pinyin.get(), wubi.get(), english.get());
#else
            info.source_hash = imported.checksum;
            list = std::move(imported.list);
#endif
            fill_counts(list, &info);
            info.format = format_name(source.format);
            info.skips = skip_infos(list.skips);
            info.unused_pinyin.count = list.unused_pinyin.count;
            info.unused_pinyin.example = first_characters(list.unused_pinyin.example, kMaxNameCharacters);
        }
        const bool ordinary = !list.entries.empty() || !list.existing_english.empty();
        if (!ordinary && groups.word_count()) {
            info.language = "zh";
            info.format = "followers";
            info.source_hash.clear();
            info.added = info.existing = 0;
        }
        const auto name = file_name_of(!request.name.empty() ? request.name :
                                       !request.path.empty() ? request.path : request.followers_path);
        info.file_name = first_characters(name, kMaxFileNameCharacters);
        info.name = first_characters(list.name.empty() ? stem_of(name) : list.name, kMaxNameCharacters);
        info.imported_at = local_time_text();
        if (replaced != lists.end()) {
            info.id = replaced->id;
            info.enabled = replaced->enabled;
            info.name = replaced->name;
            if (replaced->positions && groups.word_count() && !request.positions_resolved) {
                Followers previous;
                if (!read_private(*replaced, &previous)) {
                    result.error_code = cxxime::kWordListErrorStorage;
                    break;
                }
                for (const auto& [word, values] : previous.groups()) {
                    if (groups.lookup(word) && previous.position(word) && !groups.position(word))
                        groups.set_position(word, previous.position(word));
                }
            }
        }
        count_private(&info, groups);
        list.name = info.name;
        const std::string words = ordinary ? cxxime::word_list_contents(list) : std::string{};
        result.fingerprint = digest(words) + "/" + digest(cxxime::serialize_word_followers(groups));
        if (!request.fingerprint.empty() && request.fingerprint != result.fingerprint) {
            result.error_code = ERROR_REVISION_MISMATCH;
            break;
        }
        const auto same = std::find_if(lists.begin(), lists.end(), [&](const auto& l) {
            return l.id != info.id && !cxxime::is_my_word_list_id(l.id) && l.source_hash == info.source_hash &&
                   (info.groups || !info.source_hash.empty()) && same_contents(l, groups);
        });
        if (same != lists.end()) {
            result.error_code = cxxime::kWordListErrorDuplicate;
            result.existing_name = same->name;
            break;
        }
        const auto bucket = [](const Source& source) {
            return has_words(source) ? source.language : std::string{"followers"};
        };
        if ((replaced == lists.end() || bucket(*replaced) != bucket(info)) &&
            count_language(lists, bucket(info)) >= cxxime::kMaxWordListsPerLanguage) {
            result.error_code = cxxime::kWordListErrorTooMany;
            break;
        }
        if (request.operation == Op::kPreview) {
            if (!followers_fit(lists, info, groups, &result.error_code)) break;
            result.succeeded = true;
            break;
        }
        if (!ordinary && !groups.word_count()) {
            result.error_code = cxxime::kWordListErrorNothingNew;
            break;
        }
        if (info.id.empty()) info.id = new_id(lists);
        if (!changes.words(info, words) || !changes.followers(info, groups)) {
            result.error_code = changes.failure;
            break;
        }
        std::unordered_set<std::string> removed;
        if (replaced == lists.end()) {
            lists.push_back(info);
        } else {
            removed = learned_in(*replaced);
            *replaced = info;
        }
        if (!changes.commit(lists, sessions_)) {
            result.error_code = changes.failure;
            break;
        }
#ifdef _WIN32
        const auto forgotten = texts_only_removed(lists, std::move(removed));
        forget_learned(pinyin.get(), forgotten);
        forget_learned(wubi.get(), forgotten);
#else
        forget_after_unlock = texts_only_removed(lists, std::move(removed));
#endif
        result.succeeded = true;
        break;
    }

    case Op::kSetEnabled:
    case Op::kRemove: {
        const bool personal = request.id == "my-all";
        bool changed = false;
        std::unordered_set<std::string> removed;
        for (auto it = lists.begin(); it != lists.end();) {
            if (personal ? !cxxime::is_my_word_list_id(it->id) : it->id != request.id) {
                ++it;
                continue;
            }
            if (request.operation == Op::kRemove) {
                removed.merge(learned_in(*it));
                it = lists.erase(it);
                changed = true;
            } else {
                changed |= it->enabled != request.enabled;
                it->enabled = request.enabled;
                ++it;
            }
        }
        if (!changed) {
            result.succeeded = personal || find(request.id) != lists.end();
            if (!result.succeeded) result.error_code = ERROR_NOT_FOUND;
            break;
        }
        if (!changes.commit(lists, sessions_)) {
            result.error_code = changes.failure;
            break;
        }
#ifdef _WIN32
        const auto forgotten = texts_only_removed(lists, std::move(removed));
        forget_learned(pinyin.get(), forgotten);
        forget_learned(wubi.get(), forgotten);
#else
        forget_after_unlock = texts_only_removed(lists, std::move(removed));
#endif
        result.succeeded = true;
        break;
    }

    case Op::kQueryFollowers: {
        const auto it = find(request.id);
        if (it == lists.end() && request.id != cxxime::kMyChineseWordListId) {
            result.error_code = ERROR_NOT_FOUND;
            break;
        }
        Followers table;
        if (it != lists.end() && !read_private(*it, &table)) {
            result.error_code = cxxime::kWordListErrorStorage;
            break;
        }
        query_followers(request, table, &result);
        break;
    }

    case Op::kSetFollowers:
        if (edit_group(request, lists, changes, result, false)) {
            result.succeeded = changes.commit(lists, sessions_);
            if (!result.succeeded) result.error_code = changes.failure;
        }
        break;

    case cxxime::WordListOperation::kGuessed: {
        if (find(request.id) == lists.end()) {
            result.error_code = ERROR_NOT_FOUND;
            break;
        }
        cxxime::ResolvedWordList list;
        if (!cxxime::load_word_list(words_path(*find(request.id)), &list)) {
            result.error_code = ERROR_OPEN_FAILED;
            break;
        }
        for (const auto& e : list.entries) {
            if (!e.guessed_reading) continue;
            std::string pinyin_text = e.syllables;
            std::replace(pinyin_text.begin(), pinyin_text.end(), ':', ' ');
            result.words.emplace_back(e.text, std::move(pinyin_text));
            if (result.words.size() >= kMaxGuessedWords) break;
        }
        result.succeeded = true;
        break;
    }

    case cxxime::WordListOperation::kPreviewWords:
    case cxxime::WordListOperation::kAddWords: {
        std::vector<cxxime::MyWordLine> parsed;
        if (!request.text.empty() && !cxxime::parse_my_words(request.text, &parsed)) {
            result.error_code = cxxime::kWordListErrorTooManyLines;
            break;
        }
        cxxime::ResolvedWordList mine_zh = load_mine(lists, cxxime::kMyChineseWordListId);
        cxxime::ResolvedWordList mine_en = load_mine(lists, cxxime::kMyEnglishWordListId);
        const auto missing = [&](const std::string& id, const cxxime::ResolvedWordList& list) {
            const auto it = find(id);
            return it != lists.end() && has_words(*it) && list.entries.empty() && list.existing_english.empty();
        };
        if (missing(cxxime::kMyChineseWordListId, mine_zh) || missing(cxxime::kMyEnglishWordListId, mine_en)) {
            result.error_code = cxxime::kWordListErrorStorage;
            break;
        }
        const auto english = cxxime::EnglishLexicon::builtin();
        cxxime::ResolvedMyWords resolved = cxxime::resolve_my_words(
            std::move(parsed), pinyin.get(), wubi.get(), english.get(), &mine_zh, &mine_en);
        for (const cxxime::MyWordLine& line : resolved.lines) result.lines.push_back(line_info(line));
        if (request.operation == Op::kPreviewWords) {
            result.succeeded = request.anchor.empty() || edit_group(request, lists, changes, result, true);
            break;
        }
        if (!request.anchor.empty() && std::any_of(result.lines.begin(), result.lines.end(),
                                                    [](const auto& line) { return line.status == "invalid"; })) {
            result.error_code = cxxime::kWordListErrorReading;
            break;
        }
        if (request.anchor.empty() && resolved.chinese.empty() && resolved.english.empty() && resolved.english_existing.empty()) {
            result.error_code = cxxime::kWordListErrorNothingNew;
            break;
        }
        bool stored = true;
        if (!resolved.chinese.empty()) {
            for (auto& e : resolved.chinese) mine_zh.entries.push_back(std::move(e));
            stored = store_mine(&lists, cxxime::kMyChineseWordListId, std::move(mine_zh), changes);
        }
        if (stored && (!resolved.english.empty() || !resolved.english_existing.empty())) {
            for (auto& e : resolved.english) mine_en.entries.push_back(std::move(e));
            for (auto& e : resolved.english_existing) mine_en.existing_english.push_back(std::move(e));
            stored = store_mine(&lists, cxxime::kMyEnglishWordListId, std::move(mine_en), changes);
        }
        if (stored && !request.anchor.empty() && !edit_group(request, lists, changes, result, false)) break;
        if (!stored || !changes.commit(lists, sessions_, request.more)) {
            result.error_code = changes.failure;
            break;
        }
        if (request.more) g_words_waiting = true;
        result.succeeded = true;
        break;
    }

    case cxxime::WordListOperation::kQueryWords: {
        // Newest first, Chinese words before English ones.
        std::size_t matched = 0;
        if (!request.id.empty() && find(request.id) == lists.end()) {
            result.error_code = ERROR_NOT_FOUND;
            break;
        }
        std::vector<std::string> ids{cxxime::kMyChineseWordListId, cxxime::kMyEnglishWordListId};
        if (!request.id.empty()) ids = {request.id};
        for (const auto& id : ids) {
            const cxxime::ResolvedWordList mine = load_mine(lists, id);
            for (const auto* words : {&mine.entries, &mine.existing_english}) {
                for (auto e = words->rbegin(); e != words->rend(); ++e) {
                    if (!word_matches(*e, request.query)) continue;
                    if (matched >= request.offset && result.my_words.size() < request.limit) {
                        result.my_words.push_back(word_info(*e, mine.language));
                    }
                    ++matched;
                }
            }
        }
        result.total = matched;
        result.succeeded = true;
        break;
    }

    case cxxime::WordListOperation::kSetReading: {
        cxxime::ResolvedWordList mine = load_mine(lists, cxxime::kMyChineseWordListId);
        const auto it = std::find_if(mine.entries.begin(), mine.entries.end(), [&](const auto& e) {
            return same_word(e, request.word, cxxime::WordListLanguage::kChinese);
        });
        if (it == mine.entries.end()) {
            result.error_code = ERROR_NOT_FOUND;
            break;
        }
        const std::size_t index = static_cast<std::size_t>(it - mine.entries.begin());
        std::vector<cxxime::MyWordLine> parsed;
        if (!cxxime::parse_my_words(request.word.text + " " + request.pinyin, &parsed) || parsed.size() != 1 ||
            parsed[0].written.empty()) {
            result.error_code = cxxime::kWordListErrorReading;
            result.problem = problem_name(cxxime::MyWordProblem::kNotPinyin);
            break;
        }
        // Judged against My words without this entry: the same reading again is not "in the list".
        cxxime::ResolvedWordList others = mine;
        others.entries.erase(others.entries.begin() + static_cast<std::ptrdiff_t>(index));
        cxxime::ResolvedMyWords resolved =
            cxxime::resolve_my_words(std::move(parsed), pinyin.get(), wubi.get(), nullptr, &others, nullptr);
        const cxxime::MyWordLine& line = resolved.lines[0];
        if (line.status == cxxime::MyWordStatus::kInvalid) {
            result.error_code = cxxime::kWordListErrorReading;
            result.problem = problem_name(line.problem);
            break;
        }
        if (line.status != cxxime::MyWordStatus::kAdded) {
            result.error_code = cxxime::kWordListErrorReadingKnown;
            break;
        }
        cxxime::WordListEntry changed = std::move(resolved.chinese[0]);
        changed.frequency = mine.entries[index].frequency;
        mine.entries[index] = std::move(changed);
        if (!store_mine(&lists, cxxime::kMyChineseWordListId, std::move(mine), changes) || !changes.commit(lists, sessions_)) {
            result.error_code = changes.failure;
            break;
        }
        result.succeeded = true;
        break;
    }

    case cxxime::WordListOperation::kRemoveWords: {
        cxxime::ResolvedWordList mine_zh = load_mine(lists, cxxime::kMyChineseWordListId);
        cxxime::ResolvedWordList mine_en = load_mine(lists, cxxime::kMyEnglishWordListId);
        std::unordered_set<std::string> removed_texts;
        std::size_t removed_zh = 0, removed_en = 0;
        for (cxxime::ResolvedWordList* mine : {&mine_zh, &mine_en}) {
            const bool english = mine->language == cxxime::WordListLanguage::kEnglish;
            std::size_t& removed = english ? removed_en : removed_zh;
            for (auto* entries : {&mine->entries, &mine->existing_english}) {
                const auto end =
                    std::remove_if(entries->begin(), entries->end(), [&](const cxxime::WordListEntry& e) {
                        const bool gone = std::any_of(request.words.begin(), request.words.end(), [&](const auto& w) {
                            return w.language == (english ? "en" : "zh") && same_word(e, w, mine->language);
                        });
                        if (gone) {
                            ++removed;
                            if (english ? entries == &mine->entries : e.new_to_system()) removed_texts.insert(e.text);
                        }
                        return gone;
                    });
                entries->erase(end, entries->end());
            }
        }
        if (removed_zh + removed_en == 0) {
            result.error_code = ERROR_NOT_FOUND;
            break;
        }
        if ((removed_zh > 0 &&
             !store_mine(&lists, cxxime::kMyChineseWordListId, std::move(mine_zh), changes)) ||
            (removed_en > 0 &&
             !store_mine(&lists, cxxime::kMyEnglishWordListId, std::move(mine_en), changes)) ||
            !changes.commit(lists, sessions_)) {
            result.error_code = changes.failure;
            break;
        }
#ifdef _WIN32
        const std::unordered_set<std::string> forgotten = texts_only_removed(lists, std::move(removed_texts));
        forget_learned(pinyin.get(), forgotten);
        forget_learned(wubi.get(), forgotten);
#else
        forget_after_unlock = texts_only_removed(lists, std::move(removed_texts));
#endif
        result.succeeded = true;
        break;
    }

    default:
        return false;
    }
#ifndef _WIN32
    // Of the lists in the answer, whatever another request does meanwhile.
    const std::string answered = index_revision;
    if (!forget_after_unlock.empty()) {
        lock.unlock();
        forget_learned(pinyin.get(), forget_after_unlock);
        forget_learned(wubi.get(), forget_after_unlock);
        lock.lock();
    }
    if (reload_lock.owns_lock()) reload_lock.unlock();
#endif
    if (!result.succeeded && (result.error_code == ERROR_WRITE_FAULT ||
                              result.error_code == cxxime::kWordListErrorStorage ||
                              result.error_code == cxxime::kWordListErrorFollowerLimit ||
                              result.error_code == ERROR_INVALID_DATA)) load_index(&lists);
    result.revision = index_revision;
#ifndef _WIN32
    if (result.succeeded) result.revision = answered;
#endif
    if (request.operation != Op::kQueryFollowers && request.operation != Op::kQueryWords) {
        const auto& unavailable = pending.waiting && pending.folder == directory()
                                    ? pending.snapshot.unavailable : installed_unavailable;
        if (!unavailable.empty()) {
            for (auto& list : lists) list.followers_unavailable = list.groups && unavailable.count(private_path(list));
        }
        result.lists = std::move(lists);
    }
    for (;;) {
        if (cxxime::encode_word_list_result(result, response)) return true;
        if (result.followers.size() > 1) result.followers.resize(result.followers.size() / 2);
        else if (result.my_words.size() > 1) result.my_words.resize(result.my_words.size() / 2);
        else break;
    }
    // Keep the result of the operation even for a malformed display name.
    result.lists.clear();
    result.list = {};
    result.words.clear();
    return cxxime::encode_word_list_result(result, response);
}
