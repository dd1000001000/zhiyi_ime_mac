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
#include <strings.h>

#include <zhiyi/file.h>
#include <zhiyi/unicode.h>
#endif

#include <json.hpp>

#include <cxxime/config.h>
#include <cxxime/data_path.h>
#include <cxxime/english_lexicon.h>
#include <cxxime/listed_words.h>
#include <cxxime/logging.h>
#include <cxxime/word_list.h>
#include <cxxime/word_list_control.h>

#include "session_manager.h"

namespace {

using json = nlohmann::json;

constexpr char kIndexName[] = "index.json";
// kGuessed: the words shown (the payload is at most 64 KiB).
constexpr std::size_t kMaxGuessedWords = 500;

#ifndef _WIN32
// The Win32 error values this file puts in a result's error_code, as errno values on macOS (the
// kWordListError* values are protocol constants and keep their numbers). Where the Windows
// settings program tells the values apart, the macOS one must too, so each has its own number:
//   ERROR_OPEN_FAILED -> ENOENT   the file to import, or a kept list's file, cannot be opened
//   ERROR_NOT_FOUND   -> ENODATA  no list or word with that id / text
//   ERROR_WRITE_FAULT -> EIO      a list or the index could not be written
// (Nothing on Windows tells ERROR_WRITE_FAULT from a general failure either.)
constexpr std::uint32_t ERROR_OPEN_FAILED = ENOENT;
constexpr std::uint32_t ERROR_NOT_FOUND = ENODATA;
constexpr std::uint32_t ERROR_WRITE_FAULT = EIO;
#endif

// Thread rules (macOS; Windows runs everything on the pipe server's threads):
//  - Nothing here may run on the input method's main thread, except apply_word_lists() while the
//    dictionaries are loaded at start. Requests can take seconds (reading and resolving a 64 MB
//    list, F_FULLFSYNC of every file written), and a request has no time limit any more.
//  - store_mutex() makes every read-modify-write of index.json and the list files one step. Only
//    worker threads take it: the settings requests (WordListService), the backup import and
//    export, and the dictionary load (apply_word_lists, from the thread that reloads). The key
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
#endif

std::string directory() { return cxxime::user_data_path("wordlists"); }

#ifdef _WIN32
std::string list_path(const std::string& id) { return directory() + "\\" + id + ".tsv"; }
#else
// user_data_path() joins with '/' here: a backslash would make a file with it in its name.
std::string list_path(const std::string& id) { return directory() + "/" + id + ".tsv"; }
std::string index_path() { return directory() + "/" + kIndexName; }
#endif

#ifdef _WIN32
bool ensure_directory() {
    const std::wstring dir = widen(directory());
    return CreateDirectoryW(dir.c_str(), nullptr) || GetLastError() == ERROR_ALREADY_EXISTS;
}
#else
bool ensure_directory() { return zhiyi::platform::create_directory(directory()); }

// DeleteFileW: a missing file is not a problem (the caller has dropped it from the index).
void remove_file(const std::string& path) { std::remove(path.c_str()); }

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
    return !id.empty() && id.size() <= 48 &&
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

bool save_index(const std::vector<cxxime::WordListInfo>& lists);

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

// The kept lists. When index.json is unreadable, or missing beside list files, it is made again
// from those files (the unreadable one kept as index.json.damaged): false only when that fails,
// and then nothing may be changed (a change would write an index without the lists).
bool load_index(std::vector<cxxime::WordListInfo>* lists) {
    lists->clear();
#ifdef _WIN32
    const std::wstring path = widen(directory() + "\\" + kIndexName);
#else
    const std::string path = index_path();
#endif
    bool present = false;
    {
        std::ifstream file(path, std::ios::binary);
        present = static_cast<bool>(file);
        if (present) {
            try {
                const json root = json::parse(file);
                for (const json& item : root.at("lists")) {
                    cxxime::WordListInfo info = parse_info(item);
                    if (!valid_id(info.id)) throw std::invalid_argument("list id");
                    lists->push_back(std::move(info));
                }
                return true;
            } catch (const std::exception& e) {
                CXXIME_LOG(L"word lists: index unreadable (%S), made again from the lists", e.what());
                lists->clear();
            }
        }
    }
    *lists = lists_from_files();
    if (!present && lists->empty()) return true;  // nothing kept yet
    if (present) {
#ifdef _WIN32
        MoveFileExW(path.c_str(), (path + L".damaged").c_str(), MOVEFILE_REPLACE_EXISTING);
#else
        zhiyi::platform::atomic_replace(path, path + ".damaged");
#endif
    }
    if (!save_index(*lists)) {
        CXXIME_LOG(L"%s", L"word lists: index could not be written again");
        lists->clear();
        return false;
    }
    return true;
}

bool save_index(const std::vector<cxxime::WordListInfo>& lists) {
    if (!ensure_directory()) return false;
    json array = json::array();
    for (const auto& info : lists) array.push_back(info_json(info));
    std::string text;
    try {
        text = json{{"format", 1}, {"lists", std::move(array)}}.dump(1);
    } catch (const json::exception&) {
        return false;
    }
#ifdef _WIN32
    const std::wstring target = widen(directory() + "\\" + kIndexName);
    const std::wstring temporary = target + L".tmp";
    {
        std::ofstream file(temporary, std::ios::binary | std::ios::trunc);
        if (!file || !file.write(text.data(), static_cast<std::streamsize>(text.size()))) return false;
    }
    return MoveFileExW(temporary.c_str(), target.c_str(),
                       MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
#else
    // A temporary file beside it, flushed (F_FULLFSYNC), renamed over it.
    return zhiyi::platform::write_file_atomically(index_path(), text);
#endif
}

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
        return l.language == language && !cxxime::is_my_word_list_id(l.id);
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

// Words were added that apply_locked has not given to the dictionaries yet
// (WordListControlRequest::more). Guarded by store_mutex().
bool g_words_waiting = false;
int g_common_word = cxxime::Config{}.uni.common_word;  // apply_word_lists; guarded too

// Caller holds store_mutex().
void apply_locked(cxxime::Dict* pinyin, cxxime::Dict* wubi) {
    g_words_waiting = false;
    cxxime::ExtensionWords words;
    std::vector<cxxime::ExtensionWord> mine;  // the Chinese words of My words
    std::vector<std::string> disabled_texts;
    std::unordered_set<std::string> enabled_texts;
    std::vector<cxxime::WordListInfo> lists;
    if (!load_index(&lists)) {
        CXXIME_LOG(L"%s", L"word lists: index damaged, no list applied");
    }
    for (const cxxime::WordListInfo& info : lists) {
        cxxime::ResolvedWordList list;
        if (!cxxime::load_word_list(list_path(info.id), &list)) {
            CXXIME_LOG(L"word lists: %S unreadable", info.id.c_str());
            continue;
        }
        if (info.enabled) {
            const auto listed = static_cast<std::ptrdiff_t>(words.listed.size());
            cxxime::collect_extension_words(list, &words);
            if (info.id == cxxime::kMyChineseWordListId) mine.assign(words.listed.begin() + listed, words.listed.end());
            for (const auto& e : list.entries) enabled_texts.insert(e.text);
        } else {
            for (const auto& e : list.entries) {
                if (e.new_to_system()) disabled_texts.push_back(e.text);
            }
        }
    }
    cxxime::deduplicate_extension_words(&words);
    std::vector<std::string> withheld;
    for (std::string& text : disabled_texts) {
        if (!enabled_texts.count(text)) withheld.push_back(std::move(text));
    }
    std::sort(withheld.begin(), withheld.end());
    withheld.erase(std::unique(withheld.begin(), withheld.end()), withheld.end());
    CXXIME_LOG(L"word lists: applying chinese=%zu pinyin=%zu wubi=%zu english=%zu listed=%zu withheld=%zu",
               words.listed.size(), words.pinyin.size(), words.wubi.size(), words.english.size(),
               words.listed_english.size(), withheld.size());
    // What the user put into My words himself is his own, however common, and is told first.
    if (pinyin) cxxime::remove_common_words(*pinyin, g_common_word, &words.listed);
    for (cxxime::ExtensionWord& word : words.listed) word.imported = true;
    words.listed.insert(words.listed.end(), std::make_move_iterator(mine.begin()), std::make_move_iterator(mine.end()));
    const auto listed = std::make_shared<const cxxime::ListedWords>(std::move(words.listed));
    if (pinyin) {
        pinyin->set_listed_words(listed);
        pinyin->set_extension(std::move(words.pinyin), withheld);
    }
    if (wubi) {
        wubi->set_listed_words(listed);
        wubi->set_extension(std::move(words.wubi), withheld);
    }
    cxxime::EnglishLexicon::set_extension(std::move(words.english), std::move(words.listed_english));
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
    const bool kept = std::any_of(lists.begin(), lists.end(), [&](const auto& l) { return l.id == id; });
    if (!kept || !cxxime::load_word_list(list_path(id), &list)) {
        list = cxxime::ResolvedWordList{};
        list.language = my_list_language(id);
    }
    return list;
}

// Writes My words of a language and updates its entry in `lists` (the caller saves the index).
// An empty list leaves `lists`; its file is named in `*emptied`, to delete once the index is saved.
bool store_mine(std::vector<cxxime::WordListInfo>* lists, const std::string& id,
                cxxime::ResolvedWordList list, std::vector<std::string>* emptied) {
    auto it = std::find_if(lists->begin(), lists->end(), [&](const auto& l) { return l.id == id; });
    if (list.entries.empty() && list.existing_english.empty()) {
        if (it != lists->end()) {
            lists->erase(it);
            emptied->push_back(id);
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
    if (!ensure_directory() || !cxxime::write_word_list(list_path(id), list)) return false;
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
    return true;
}

// Chinese words leaving My words: what was learned of the ones no list has any more goes too.
std::unordered_set<std::string> texts_only_removed(const std::vector<cxxime::WordListInfo>& lists,
                                                   std::unordered_set<std::string> texts) {
    for (const auto& info : lists) {
        if (texts.empty()) break;
        cxxime::ResolvedWordList list;
        if (!cxxime::load_word_list(list_path(info.id), &list)) continue;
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

void apply_word_lists(cxxime::Dict* pinyin, cxxime::Dict* wubi, int common_word) {
    std::lock_guard<std::mutex> lock(store_mutex());
    g_common_word = common_word;
    apply_locked(pinyin, wubi);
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
    const std::string begin = R"({"format":1,"lists":[)";
    const std::string end = "]}";
    std::lock_guard<std::mutex> lock(store_mutex());
    std::vector<cxxime::WordListInfo> kept;
    load_index(&kept);
    // My words first: there is no file to import them from again.
    std::stable_partition(kept.begin(), kept.end(), [](const cxxime::WordListInfo& info) {
        return cxxime::is_my_word_list_id(info.id);
    });
    std::string lists;
    for (const cxxime::WordListInfo& info : kept) {
#ifdef _WIN32
        std::ifstream file(widen(list_path(info.id)), std::ios::binary);
#else
        std::ifstream file(list_path(info.id), std::ios::binary);
#endif
        std::ostringstream contents;
        contents << file.rdbuf();
        cxxime::ResolvedWordList list;
        if (!file || !cxxime::parse_word_list_contents(contents.str(), &list)) {
            add_problem(problems, cxxime::kBackupBroken, backup_list_name(info));
            continue;
        }
        std::string item;
        try {
            json document = info_json(info);
            document["contents"] = contents.str();
            item = document.dump();
        } catch (const json::exception&) {
            add_problem(problems, cxxime::kBackupBroken, backup_list_name(info));
            continue;
        }
        if (!lists.empty()) item.insert(0, ",");
        if (begin.size() + lists.size() + item.size() + end.size() > max_size) {
            add_problem(problems, cxxime::kBackupTooLarge, backup_list_name(info));
            continue;
        }
        lists += item;
    }
    return lists.empty() ? std::string() : begin + lists + end;
}

namespace {

// The lists of a backup's document, each with its words; one that is damaged is named in
// *problems. False when the document itself is damaged.
bool parse_backup(const std::string& contents,
                  std::vector<std::pair<cxxime::WordListInfo, std::string>>* lists,
                  cxxime::UserBackupProblems* problems) {
    const json root = json::parse(contents, nullptr, false);
    if (!root.is_object() || !root.contains("format") || root["format"] != 1 ||
        !root.contains("lists") || !root["lists"].is_array()) {
        return false;
    }
    for (const json& item : root["lists"]) {
        cxxime::WordListInfo info;
        try {
            info = parse_info(item);
            info.name = first_characters(info.name, kMaxNameCharacters);
            info.file_name = first_characters(info.file_name, kMaxFileNameCharacters);
            std::string words = item.at("contents").get<std::string>();
            cxxime::ResolvedWordList list;
            if (valid_id(info.id) && cxxime::parse_word_list_contents(words, &list)) {
                lists->emplace_back(std::move(info), std::move(words));
                continue;
            }
        } catch (const json::exception&) {
        }
        add_problem(problems, cxxime::kBackupBroken, backup_list_name(info));
    }
    return true;
}

}  // namespace

bool validate_word_lists_backup(const std::string& contents) {
    std::vector<std::pair<cxxime::WordListInfo, std::string>> lists;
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
    std::vector<std::pair<cxxime::WordListInfo, std::string>> backup;
    if (!parse_backup(contents, &backup, problems)) {
        add_problem(problems, cxxime::kBackupBroken, "wordlists.json");
        return;
    }
#ifndef _WIN32
    // The lists end up applied to the dictionaries the sessions use: no reload may swap them
    // between the dictionary() reads and the apply (reload_mutex_ before the store's, the order
    // a reload has).
    std::unique_lock<std::mutex> reload_lock;
    if (sessions) reload_lock = sessions->lock_reload();
#endif
    std::lock_guard<std::mutex> lock(store_mutex());
    std::vector<cxxime::WordListInfo> lists;
    if (!load_index(&lists)) {
        for (const auto& [info, words] : backup) {
            add_problem(problems, cxxime::kBackupNotWritten, backup_list_name(info));
        }
        return;
    }
    std::vector<std::string> taken;  // counted as imported once the index is written
    for (auto& [info, words] : backup) {
        // My words: the backup's words this computer does not have are added to its own.
        if (cxxime::is_my_word_list_id(info.id)) {
            cxxime::ResolvedWordList theirs;
            if (!cxxime::parse_word_list_contents(words, &theirs)) continue;
            const bool existed =
                std::any_of(lists.begin(), lists.end(), [&](const auto& l) { return l.id == info.id; });
            cxxime::ResolvedWordList mine = load_mine(lists, info.id);
            std::unordered_set<std::string> keys;
            for (const auto& e : mine.entries) keys.insert(cxxime::my_word_key(e, mine.language));
            for (const auto& e : mine.existing_english) keys.insert(cxxime::my_word_key(e, mine.language));
            std::size_t added = 0;
            for (auto& e : theirs.entries) {
                if (keys.insert(cxxime::my_word_key(e, mine.language)).second) {
                    mine.entries.push_back(std::move(e));
                    ++added;
                }
            }
            for (auto& e : theirs.existing_english) {
                if (mine.language == cxxime::WordListLanguage::kEnglish &&
                    keys.insert(cxxime::my_word_key(e, mine.language)).second) {
                    mine.existing_english.push_back(std::move(e));
                    ++added;
                }
            }
            std::vector<std::string> emptied;
            if (added == 0) {
                if (skipped) ++*skipped;
                continue;
            }
            if (!store_mine(&lists, info.id, std::move(mine), &emptied)) {
                add_problem(problems, cxxime::kBackupNotWritten, backup_list_name(info));
                continue;
            }
            if (!existed) {
                for (auto& l : lists) {
                    if (l.id == info.id) l.enabled = info.enabled;
                }
            }
            taken.push_back(backup_list_name(info));
            continue;
        }
        // Kept already (the same list, or one made from the same file).
        const bool kept = std::any_of(lists.begin(), lists.end(), [&](const auto& l) {
            return l.id == info.id || (!info.source_hash.empty() && l.source_hash == info.source_hash);
        });
        if (kept) {
            if (skipped) ++*skipped;
            continue;
        }
        if (count_language(lists, info.language) >= cxxime::kMaxWordListsPerLanguage) {
            add_problem(problems, cxxime::kBackupNoRoom, backup_list_name(info));
            continue;
        }
#ifdef _WIN32
        const std::wstring path = widen(list_path(info.id));
        std::ofstream file;
        if (ensure_directory()) file.open(path, std::ios::binary | std::ios::trunc);
        file.write(words.data(), static_cast<std::streamsize>(words.size()));
        file.close();
        if (!file) {
            DeleteFileW(path.c_str());
            add_problem(problems, cxxime::kBackupNotWritten, backup_list_name(info));
            continue;
        }
#else
        // Written whole and flushed (the Windows code writes in place): a list is never half there.
        if (!ensure_directory() ||
            !zhiyi::platform::write_file_atomically(list_path(info.id), words)) {
            add_problem(problems, cxxime::kBackupNotWritten, backup_list_name(info));
            continue;
        }
#endif
        lists.push_back(info);
        taken.push_back(backup_list_name(info));
    }
    if (taken.empty()) return;
    if (!save_index(lists)) {
        for (const std::string& name : taken) add_problem(problems, cxxime::kBackupNotWritten, name);
        return;
    }
    if (imported) *imported += taken.size();
    if (sessions) {
        apply_locked(sessions->dictionary(cxxime::UserDictKind::PINYIN).get(),
                     sessions->dictionary(cxxime::UserDictKind::WUBI).get());
    }
}

#ifndef _WIN32
#pragma clang diagnostic pop
#endif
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
    // A change of the lists is applied to the dictionaries the sessions use, and a reload swaps
    // them for new ones that read the lists as they were then: a change applied to the retired
    // ones would be lost until the next reload. So an operation that applies takes reload_mutex_
    // before it reads the dictionaries and the store (the order a reload has; Windows holds the
    // store for the whole request, which a reload's apply waits for), and keeps it to its end.
    // Import takes it later, after the long unlocked part, and reads the dictionaries again then.
    std::unique_lock<std::mutex> reload_lock;
    switch (request.operation) {
    case cxxime::WordListOperation::kSetEnabled:
    case cxxime::WordListOperation::kRemove:
    case cxxime::WordListOperation::kAddWords:
    case cxxime::WordListOperation::kSetReading:
    case cxxime::WordListOperation::kRemoveWords:
        reload_lock = sessions_->lock_reload();
        break;
    case cxxime::WordListOperation::kList: {
        // Applies only the words that wait (WordListControlRequest::more), so only then waits for a
        // running reload.
        bool words_waiting = false;
        {
            std::lock_guard<std::mutex> store_lock(store_mutex());
            words_waiting = g_words_waiting;
        }
        if (words_waiting) reload_lock = sessions_->lock_reload();
        break;
    }
    default:
        break;
    }
    std::shared_ptr<cxxime::Dict> pinyin = sessions_->dictionary(cxxime::UserDictKind::PINYIN);
    std::shared_ptr<cxxime::Dict> wubi = sessions_->dictionary(cxxime::UserDictKind::WUBI);

    // Let go of for what takes long and does not need the store: reading and resolving a list to
    // import, and forgetting what was learned of removed words (a flushed write of a dictionary).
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

    switch (request.operation) {
    case cxxime::WordListOperation::kList:
#ifdef _WIN32
        if (g_words_waiting) apply_locked(pinyin.get(), wubi.get());
#else
        // Without the lock (words added since the look above): the next kList applies them.
        if (g_words_waiting && reload_lock.owns_lock()) apply_locked(pinyin.get(), wubi.get());
#endif
        result.succeeded = true;
        break;

    case cxxime::WordListOperation::kPreview:
    case cxxime::WordListOperation::kImport: {
#ifdef _WIN32
        const std::wstring path = widen(request.path);
#endif
        // Another extension: refused before the file is read at all.
        if (!cxxime::word_list_extension_supported(file_name_of(request.path))) {
            result.error_code = cxxime::kWordListErrorExtension;
            break;
        }
        cxxime::WordListSource source;
#ifdef _WIN32
        const cxxime::WordListReadError error = cxxime::read_word_list(path, &source);
#else
        // The file (up to 64 MB) is read and parsed with the store unlocked; the checks that need
        // the lists follow, in the order they have on Windows.
        lock.unlock();
        // read_word_list takes a wide path: one code point per element here.
        const cxxime::WordListReadError error =
            cxxime::read_word_list(zhiyi::platform::utf8_to_wide(request.path), &source);
        const std::string checksum = error == cxxime::WordListReadError::kNone
                                         ? file_checksum(request.path, source.table_files)
                                         : std::string();
        lock.lock();
        if (!load_index(&lists)) {  // the lists may have changed meanwhile
            result.error_code = cxxime::kWordListErrorStorage;
            break;
        }
#endif
        cxxime::WordListInfo& info = result.list;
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
        const std::string checksum = file_checksum(request.path, source.table_files);
#endif
        const auto same = std::find_if(lists.begin(), lists.end(), [&](const auto& l) {
            return !checksum.empty() && l.source_hash == checksum;
        });
        if (same != lists.end()) {
            result.error_code = cxxime::kWordListErrorDuplicate;
            result.existing_name = same->name;
            break;
        }
        const char* language = source.language == cxxime::WordListLanguage::kEnglish ? "en" : "zh";
        if (count_language(lists, language) >= cxxime::kMaxWordListsPerLanguage) {
            result.list.language = language;
            result.error_code = cxxime::kWordListErrorTooMany;
            break;
        }
        const auto english = cxxime::EnglishLexicon::builtin();
#ifndef _WIN32
        // Looking every word up in the dictionaries is the long part: not under the lock.
        lock.unlock();
#endif
        cxxime::ResolvedWordList list =
            cxxime::resolve_word_list(source, pinyin.get(), wubi.get(), english.get());
        info.file_name = first_characters(file_name_of(request.path), kMaxFileNameCharacters);
        info.name = first_characters(!list.name.empty() ? list.name : stem_of(file_name_of(request.path)),
                                     kMaxNameCharacters);
        info.source_hash = checksum;
        info.format = format_name(source.format);
        info.imported_at = local_time_text();
        fill_counts(list, &info);
        info.skips = skip_infos(list.skips);
        info.unused_pinyin.count = list.unused_pinyin.count;
        info.unused_pinyin.example = first_characters(list.unused_pinyin.example, kMaxNameCharacters);
        if (request.operation == cxxime::WordListOperation::kPreview) {
            result.succeeded = true;
            break;
        }
#ifndef _WIN32
        // Another request may have kept this file, or filled the language, while it was resolved.
        // From here to the end the dictionaries are the live ones, and stay so (a reload that
        // ran while the list was resolved has swapped them).
        reload_lock = sessions_->lock_reload();
        lock.lock();
        pinyin = sessions_->dictionary(cxxime::UserDictKind::PINYIN);
        wubi = sessions_->dictionary(cxxime::UserDictKind::WUBI);
        if (!load_index(&lists)) {
            result.error_code = cxxime::kWordListErrorStorage;
            break;
        }
        const auto kept_meanwhile = std::find_if(lists.begin(), lists.end(), [&](const auto& l) {
            return !checksum.empty() && l.source_hash == checksum;
        });
        if (kept_meanwhile != lists.end()) {
            result.error_code = cxxime::kWordListErrorDuplicate;
            result.existing_name = kept_meanwhile->name;
            break;
        }
        if (count_language(lists, language) >= cxxime::kMaxWordListsPerLanguage) {
            result.error_code = cxxime::kWordListErrorTooMany;
            break;
        }
#endif
        if (list.entries.empty() && list.existing_english.empty()) {
            result.error_code = cxxime::kWordListErrorNothingNew;
            break;
        }
        info.id = new_id(lists);
        list.name = info.name;
        if (!ensure_directory() || !cxxime::write_word_list(list_path(info.id), list)) {
            result.error_code = ERROR_WRITE_FAULT;
            break;
        }
        lists.push_back(info);
        if (!save_index(lists)) {
#ifdef _WIN32
            DeleteFileW(widen(list_path(info.id)).c_str());
#else
            remove_file(list_path(info.id));
#endif
            lists.pop_back();
            result.error_code = ERROR_WRITE_FAULT;
            break;
        }
        apply_locked(pinyin.get(), wubi.get());
        result.succeeded = true;
        break;
    }

    case cxxime::WordListOperation::kSetEnabled: {
        const auto it = find(request.id);
        if (it == lists.end()) {
            result.error_code = ERROR_NOT_FOUND;
            break;
        }
        if (it->enabled != request.enabled) {
            it->enabled = request.enabled;
            if (!save_index(lists)) {
                result.error_code = ERROR_WRITE_FAULT;
                load_index(&lists);
                break;
            }
            apply_locked(pinyin.get(), wubi.get());
        }
        result.succeeded = true;
        break;
    }

    case cxxime::WordListOperation::kRemove: {
        const auto it = find(request.id);
        if (it == lists.end()) {
            result.error_code = ERROR_NOT_FOUND;
            break;
        }
        // The words only this list has: what was learned of them goes with it. Not of the system's.
        std::unordered_set<std::string> texts;
        cxxime::ResolvedWordList removed;
        if (cxxime::load_word_list(list_path(it->id), &removed)) {
            for (const auto& e : removed.entries) {
                if (e.new_to_system()) texts.insert(e.text);
            }
        }
        const std::string id = it->id;
        lists.erase(it);
        for (const auto& other : lists) {
            cxxime::ResolvedWordList list;
            if (!cxxime::load_word_list(list_path(other.id), &list)) continue;
            for (const auto& e : list.entries) texts.erase(e.text);
        }
        if (!save_index(lists)) {
            result.error_code = ERROR_WRITE_FAULT;
            load_index(&lists);
            break;
        }
#ifdef _WIN32
        DeleteFileW(widen(list_path(id)).c_str());
#else
        remove_file(list_path(id));
#endif
        apply_locked(pinyin.get(), wubi.get());
        if (removed.language == cxxime::WordListLanguage::kChinese) {
#ifdef _WIN32
            forget_learned(pinyin.get(), texts);
            forget_learned(wubi.get(), texts);
#else
            forget_after_unlock = std::move(texts);
#endif
        }
        result.succeeded = true;
        break;
    }

    case cxxime::WordListOperation::kGuessed: {
        if (find(request.id) == lists.end()) {
            result.error_code = ERROR_NOT_FOUND;
            break;
        }
        cxxime::ResolvedWordList list;
        if (!cxxime::load_word_list(list_path(request.id), &list)) {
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
        if (!cxxime::parse_my_words(request.text, &parsed)) {
            result.error_code = cxxime::kWordListErrorTooManyLines;
            break;
        }
        cxxime::ResolvedWordList mine_zh = load_mine(lists, cxxime::kMyChineseWordListId);
        cxxime::ResolvedWordList mine_en = load_mine(lists, cxxime::kMyEnglishWordListId);
        const auto english = cxxime::EnglishLexicon::builtin();
        cxxime::ResolvedMyWords resolved = cxxime::resolve_my_words(
            std::move(parsed), pinyin.get(), wubi.get(), english.get(), &mine_zh, &mine_en);
        for (const cxxime::MyWordLine& line : resolved.lines) result.lines.push_back(line_info(line));
        if (request.operation == cxxime::WordListOperation::kPreviewWords) {
            result.succeeded = true;
            break;
        }
        if (resolved.chinese.empty() && resolved.english.empty() && resolved.english_existing.empty()) {
            result.error_code = cxxime::kWordListErrorNothingNew;
            break;
        }
        std::vector<std::string> emptied;
        bool stored = true;
        if (!resolved.chinese.empty()) {
            for (auto& e : resolved.chinese) mine_zh.entries.push_back(std::move(e));
            stored = store_mine(&lists, cxxime::kMyChineseWordListId, std::move(mine_zh), &emptied);
        }
        if (stored && (!resolved.english.empty() || !resolved.english_existing.empty())) {
            for (auto& e : resolved.english) mine_en.entries.push_back(std::move(e));
            for (auto& e : resolved.english_existing) mine_en.existing_english.push_back(std::move(e));
            stored = store_mine(&lists, cxxime::kMyEnglishWordListId, std::move(mine_en), &emptied);
        }
        if (!stored || !save_index(lists)) {
            result.error_code = ERROR_WRITE_FAULT;
            load_index(&lists);
            break;
        }
        if (request.more) {
            g_words_waiting = true;
        } else {
            apply_locked(pinyin.get(), wubi.get());
        }
        result.succeeded = true;
        break;
    }

    case cxxime::WordListOperation::kQueryWords: {
        // Newest first, Chinese words before English ones.
        std::size_t matched = 0;
        for (const char* id : {cxxime::kMyChineseWordListId, cxxime::kMyEnglishWordListId}) {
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
        std::vector<std::string> emptied;
        if (!store_mine(&lists, cxxime::kMyChineseWordListId, std::move(mine), &emptied) || !save_index(lists)) {
            result.error_code = ERROR_WRITE_FAULT;
            load_index(&lists);
            break;
        }
        apply_locked(pinyin.get(), wubi.get());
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
                            if (!english && e.new_to_system()) removed_texts.insert(e.text);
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
        std::vector<std::string> emptied;
        if ((removed_zh > 0 &&
             !store_mine(&lists, cxxime::kMyChineseWordListId, std::move(mine_zh), &emptied)) ||
            (removed_en > 0 &&
             !store_mine(&lists, cxxime::kMyEnglishWordListId, std::move(mine_en), &emptied)) ||
            !save_index(lists)) {
            result.error_code = ERROR_WRITE_FAULT;
            load_index(&lists);
            break;
        }
#ifdef _WIN32
        for (const std::string& id : emptied) DeleteFileW(widen(list_path(id)).c_str());
#else
        for (const std::string& id : emptied) remove_file(list_path(id));
#endif
        apply_locked(pinyin.get(), wubi.get());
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
    if (lock.owns_lock()) lock.unlock();
    if (!forget_after_unlock.empty()) {
        forget_learned(pinyin.get(), forget_after_unlock);
        forget_learned(wubi.get(), forget_after_unlock);
    }
    if (reload_lock.owns_lock()) reload_lock.unlock();
#endif
    result.lists = std::move(lists);
    if (!cxxime::encode_word_list_result(result, response)) {
        // A list name that cannot be sent (not UTF-8): send the outcome alone.
        result.lists.clear();
        result.list = {};
        result.words.clear();
        return cxxime::encode_word_list_result(result, response);
    }
    return true;
}
