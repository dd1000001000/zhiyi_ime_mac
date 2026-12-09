// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include "phrase_service.h"

#include <algorithm>
#include <fstream>
#include <iterator>
#include <memory>
#include <vector>

#ifndef _WIN32
#include <zhiyi/file.h>
#endif

#include <cxxime/custom_phrases.h>
#include <cxxime/data_path.h>
#include <cxxime/logging.h>

namespace {

#ifdef _WIN32
constexpr DWORD kSettleMs = 300;  // a save often comes as several writes
#else
constexpr std::uint32_t kSettleMs = 300;  // a save often comes as several writes
#endif
constexpr std::size_t kMaxFileBytes = 64ULL * 1024ULL * 1024ULL;

#ifdef _WIN32

std::wstring widen(const std::string& text) {
    if (text.empty()) return {};
    const int size = MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), nullptr, 0);
    std::wstring out(static_cast<std::size_t>((std::max)(0, size)), L'\0');
    if (size > 0) MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), out.data(), size);
    return out;
}

#endif  // _WIN32

std::string directory() { return cxxime::user_data_path("phrases"); }

#ifdef _WIN32
bool read_file(const std::string& path, std::string* contents) {
    std::ifstream in(widen(path), std::ios::binary);
    if (!in) return false;
    in.seekg(0, std::ios::end);
    const std::streamoff size = in.tellg();
    if (size < 0 || static_cast<std::uint64_t>(size) > kMaxFileBytes) return false;
    in.seekg(0);
    contents->assign(std::istreambuf_iterator<char>(in), {});
    return true;
}

// Written whole to a temporary file first, then moved over: the watcher never reads half a file.
bool write_file(const std::string& path, const std::string& contents) {
    CreateDirectoryW(widen(directory()).c_str(), nullptr);
    const std::wstring target = widen(path);
    const std::wstring temporary = target + L".tmp";
    {
        std::ofstream out(temporary, std::ios::binary | std::ios::trunc);
        if (!out) return false;
        out << "\xEF\xBB\xBF" << contents;
        if (!out) return false;
    }
    return MoveFileExW(temporary.c_str(), target.c_str(), MOVEFILE_REPLACE_EXISTING) != 0;
}
#else
// The paths are UTF-8; user_data_path() joins with '/', so there is no separator of our own in
// the names below.
bool read_file(const std::string& path, std::string* contents) {
    return zhiyi::platform::read_file(path, kMaxFileBytes, contents);
}

// Written whole to a temporary file beside it, flushed to the disk (F_FULLFSYNC) and renamed over:
// the watcher never reads half a file. Slow (tens of milliseconds): worker threads only.
bool write_file(const std::string& path, const std::string& contents) {
    zhiyi::platform::create_directories(directory());
    return zhiyi::platform::write_file_atomically(path, "\xEF\xBB\xBF" + contents);
}
#endif

}  // namespace

#ifdef _WIN32
std::string custom_phrases_path() { return cxxime::user_data_path("phrases\\phrases.ini"); }
#else
std::string custom_phrases_path() { return cxxime::user_data_path("phrases/phrases.ini"); }
#endif

void load_custom_phrases() {
    std::string contents;
    std::vector<cxxime::CustomPhrase> phrases;
    if (read_file(custom_phrases_path(), &contents)) phrases = cxxime::parse_custom_phrases(contents);
    const std::size_t count = phrases.size();
    cxxime::CustomPhraseTable::set_shared(
        std::make_shared<const cxxime::CustomPhraseTable>(std::move(phrases)));
#ifndef _WIN32
    (void)count;  // only the log below reads it, and log calls are compiled out of release builds
#endif
    CXXIME_LOG(L"custom_phrases event=load count=%zu", count);
}

#ifdef _WIN32
void PhraseService::start() {
    load_custom_phrases();
    stop_event_ = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (!stop_event_) return;
    thread_ = std::thread([this]() { watch(); });
}

void PhraseService::stop() {
    if (stop_event_) SetEvent(stop_event_);
    if (thread_.joinable()) thread_.join();
    if (stop_event_) CloseHandle(stop_event_);
    stop_event_ = nullptr;
}

void PhraseService::watch() {
    // The folder is watched (the file may not exist yet, and saves replace it).
    CreateDirectoryW(widen(directory()).c_str(), nullptr);
    HANDLE change = FindFirstChangeNotificationW(
        widen(directory()).c_str(), FALSE,
        FILE_NOTIFY_CHANGE_FILE_NAME | FILE_NOTIFY_CHANGE_LAST_WRITE | FILE_NOTIFY_CHANGE_SIZE);
    if (change == INVALID_HANDLE_VALUE) {
        CXXIME_LOG(L"%s", L"custom_phrases event=watch result=failed");
        return;
    }
    const HANDLE handles[] = {stop_event_, change};
    while (WaitForMultipleObjects(2, handles, FALSE, INFINITE) == WAIT_OBJECT_0 + 1) {
        // Let the writes settle, then read once.
        if (WaitForSingleObject(stop_event_, kSettleMs) == WAIT_OBJECT_0) break;
        if (!FindNextChangeNotification(change)) break;
        load_custom_phrases();
    }
    FindCloseChangeNotification(change);
}
#else
void PhraseService::start() {
    zhiyi::platform::create_directories(directory());
    // Watching starts before the first read, so a change in between is read twice, not missed.
    cxxime::DictionaryMonitorOptions options;
    options.debounce_ms = kSettleMs;
    monitor_.start({custom_phrases_path()},
                   []() {
                       load_custom_phrases();
                       return true;
                   },
                   options);
    load_custom_phrases();
}

void PhraseService::stop() { monitor_.stop(); }
#endif

std::string snapshot_custom_phrases() {
    std::string contents;
    if (!read_file(custom_phrases_path(), &contents)) return {};
    const auto phrases = cxxime::parse_custom_phrases(contents);
    return phrases.empty() ? std::string() : cxxime::serialize_custom_phrases(phrases);
}

bool validate_custom_phrases_backup(const std::string& contents) {
    return contents.size() <= kMaxFileBytes && !cxxime::parse_custom_phrases(contents).empty();
}

bool merge_custom_phrases_backup(const std::string& contents, std::size_t* imported) {
    std::string current;
    std::vector<cxxime::CustomPhrase> phrases;
    if (read_file(custom_phrases_path(), &current)) phrases = cxxime::parse_custom_phrases(current);
    std::size_t added = 0;
    for (cxxime::CustomPhrase& phrase : cxxime::parse_custom_phrases(contents)) {
        const bool known = std::any_of(phrases.begin(), phrases.end(), [&](const cxxime::CustomPhrase& p) {
            return p.code == phrase.code && p.text == phrase.text;
        });
        if (known || phrases.size() >= cxxime::kMaxCustomPhrases) continue;
        phrases.push_back(std::move(phrase));
        ++added;
    }
    if (imported) *imported = added;
    if (added == 0) return true;
    if (!write_file(custom_phrases_path(), cxxime::serialize_custom_phrases(phrases))) return false;
    load_custom_phrases();
    return true;
}
