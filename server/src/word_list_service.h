// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The user's word lists (word_list.h) kept by the server in user_data_path("wordlists"):
// index.json (each list's name, source, counts, enabled) and one <id>.tsv per list (the resolved
// words, Zhiyi's own format). The enabled lists are applied to the dictionaries at start, after a
// dictionary reload, and after every change made from the settings program (word_list_control.h).
// My words (我的词表, issue #47) are two such lists, my-zh and my-en, added to word by word; they
// take none of the imported lists' places, and a backup's My words is merged, not skipped.
#ifndef CXXIME_SERVER_WORD_LIST_SERVICE_H_
#define CXXIME_SERVER_WORD_LIST_SERVICE_H_

#include <cstddef>
#include <string>

#include <cxxime/dict.h>
#include <cxxime/user_backup_control.h>

class SessionManager;

// Threads (macOS, where the server's code runs in the input method's process): handle_request,
// snapshot_word_lists and merge_word_lists_backup run on worker threads of the shell, never on
// the main thread (a request can read and resolve a 64 MB list and flush every file it writes;
// nothing cuts it short any more). apply_word_lists is called by whatever loads the dictionaries
// (at start and on a reload), also off the key path. One mutex, private to word_list_service.cc,
// makes each read-modify-write of index.json and the list files one step, and no key-path code
// may wait for it. A request lets go of it while it reads and resolves a file to import, and
// while it deletes what was learned of removed words; it holds it while it writes the files.
// A request that applies lists to the live dictionaries also holds SessionManager's
// reload_mutex_ (lock_reload), taken before this mutex, while it writes and applies, so that a
// dictionary reload cannot swap the dictionaries between the two (the new ones would read the
// lists before the write and the change would be missing from them): an import waits for a
// running reload at the end, not at the start; the other requests wait for it at the start.
//
// Where error_code is not one of the kWordListError* protocol constants it is an errno value
// outside Windows: ENOENT where Windows has ERROR_OPEN_FAILED (a file cannot be opened), ENODATA
// for ERROR_NOT_FOUND (no such list or word), EIO for ERROR_WRITE_FAULT (a write failed).
class WordListService {
public:
    explicit WordListService(SessionManager* sessions) : sessions_(sessions) {}

    // A kWordListRequest payload -> the kWordListResult payload.
    bool handle_request(const std::string& payload, std::string* response);

private:
    SessionManager* sessions_;
};

// Applies the enabled lists to these dictionaries (and the English list); a disabled list's
// words are withheld (what was learned of them stays hidden). `common_word`: playground.uni.common_word, kept for the
// changes that follow.
void apply_word_lists(cxxime::Dict* pinyin, cxxime::Dict* wubi, int common_word);

// Backups (user_backup_service.cc): every kept list in one JSON document, empty when there is
// none; a backup's document checked before anything is imported; and its lists merged in (the
// ones this computer does not have, by id), applied at once.
// The document is at most `max_size` bytes; a list that does not fit or read is left out and
// named in *problems. A backup's list that is damaged, does not fit or cannot be written likewise.
std::string snapshot_word_lists(std::size_t max_size = cxxime::kMaxUserBackupEntrySize,
                                cxxime::UserBackupProblems* problems = nullptr);
bool validate_word_lists_backup(const std::string& contents);
void merge_word_lists_backup(SessionManager* sessions, const std::string& contents,
                             std::size_t* imported, std::size_t* skipped,
                             cxxime::UserBackupProblems* problems = nullptr);

#endif  // CXXIME_SERVER_WORD_LIST_SERVICE_H_
