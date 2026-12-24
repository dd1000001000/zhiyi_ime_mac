// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The user's custom phrases (custom_phrases.h, docs/custom-phrases.md) in
// user_data_path("phrases\\phrases.ini"): read at start and again whenever the file changes,
// written by the settings program or by hand, then shared with every session
// (CustomPhraseTable::set_shared).
#ifndef CXXIME_SERVER_PHRASE_SERVICE_H_
#define CXXIME_SERVER_PHRASE_SERVICE_H_

#include <cstddef>
#include <string>
#include <thread>

#ifdef _WIN32
#include <windows.h>
#else
#include <cxxime/dictionary_monitor.h>
#endif

#include <cxxime/user_backup_control.h>

// Threads: start() and stop() are called from the main thread, once. The file is read once in
// start(), then again by a watcher thread of the service whenever it changes
// (load_custom_phrases() on that thread; it only replaces the shared table, which sessions read
// through a shared_ptr, so the key path never waits for it). On macOS the watcher is the shared
// DictionaryMonitor, which polls the file's size and modification time every second and waits
// 300 ms for the writes to settle; a missing file (or folder) is an empty table, and it is read
// when it appears.
class PhraseService {
public:
    PhraseService() = default;
    ~PhraseService() { stop(); }
    PhraseService(const PhraseService&) = delete;
    PhraseService& operator=(const PhraseService&) = delete;

    void start();
    void stop();

private:
#ifdef _WIN32
    void watch();

    std::thread thread_;
    HANDLE stop_event_ = nullptr;
#else
    cxxime::DictionaryMonitor monitor_;
#endif
};

// The phrases file's path (UTF-8).
std::string custom_phrases_path();
// Reads the file into the shared table (none: an empty table).
void load_custom_phrases();

// Backups (user_backup_service.cc): the file's text, empty when there is no phrase; and a
// backup's phrases merged in (those this computer does not have, by letters and text). What
// cannot be read, does not fit (kMaxCustomPhrases) or cannot be written is named in *problems.
// merge_custom_phrases_backup() writes the file (on macOS with a flush to the disk) and reloads the
// table: call it from a worker thread, as the backup import is, not from the key path.
std::string snapshot_custom_phrases(cxxime::UserBackupProblems* problems);
void merge_custom_phrases_backup(const std::string& contents, std::size_t* imported,
                                 cxxime::UserBackupProblems* problems);

#endif  // CXXIME_SERVER_PHRASE_SERVICE_H_
