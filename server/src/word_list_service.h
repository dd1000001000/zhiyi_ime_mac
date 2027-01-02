// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The user's word lists (word_list.h) kept by the server in user_data_path("wordlists"):
// index.json (name, source, counts, enabled and active file generations) references resolved
// words and optional private follower groups. Legacy <id>.tsv files are still read. The enabled lists are applied to the dictionaries at start, after a
// dictionary reload, and after every change made from the settings program (word_list_control.h), by a
// thread of their own (WordListApplier): a list may have half a million words, which takes seconds.
// My words (我的词表, issue #47) are two such lists, my-zh and my-en, added to word by word; they
// take none of the imported lists' places, and a backup's My words is merged, not skipped.
#ifndef CXXIME_SERVER_WORD_LIST_SERVICE_H_
#define CXXIME_SERVER_WORD_LIST_SERVICE_H_

#include <atomic>
#include <condition_variable>
#include <cstddef>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>

#include <cxxime/dict.h>
#include <cxxime/user_backup_control.h>

class SessionManager;

// Threads (macOS, where the server's code runs in the input method's process): handle_request,
// snapshot_word_lists and merge_word_lists_backup run on worker threads of the shell, never on
// the main thread (a request can read and resolve a 64 MB list and flush every file it writes;
// nothing cuts it short any more). The lists are applied by the WordListApplier's own thread. One
// mutex, private to word_list_service.cc, makes each read-modify-write of index.json and the list
// files one step, and no key-path code may wait for it. A request lets go of it while it reads and
// resolves a file to import, and while it deletes what was learned of removed words; it holds it
// while it writes the files. A request that removes a list or words also holds SessionManager's
// reload_mutex_ (lock_reload), taken before this mutex, so that a dictionary reload cannot swap
// the dictionaries it forgets the words in.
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

// The dictionaries the lists go to.
struct WordListTarget {
    std::shared_ptr<cxxime::Dict> pinyin;
    std::shared_ptr<cxxime::Dict> wubi;
    int common_word = 0;  // playground.uni.common_word
};

// Applies the lists as they are kept now to these dictionaries (and the enabled ones to the English list). What was
// learned of a disabled list's words stays hidden. Ends early when `give_up` is set.
void apply_word_lists(const WordListTarget& target, const std::atomic<bool>& give_up = false);

// Applies the lists in its own thread, for the server's session manager.
class WordListApplier {
public:
    // `target` is asked at the start of each round: the dictionaries may have been read again.
    explicit WordListApplier(std::function<WordListTarget()> target, std::function<void()> refresh = {})
        : target_(std::move(target)), refresh_(std::move(refresh)) {}
    ~WordListApplier();

    // The lists or the dictionaries changed. A round that is under way is given up for a new one.
    // A follower-only change needs no rebuild, just a new page in the sessions showing one.
    void apply(bool rebuild = true, bool refresh = false);
    // Until the last change is applied (tests).
    void wait();

private:
    void run();

    const std::function<WordListTarget()> target_;
    const std::function<void()> refresh_;
    bool refresh_wanted_ = false;
    std::mutex mutex_;
    std::condition_variable changed_;
    bool wanted_ = false;
    bool applying_ = false;
    bool ending_ = false;
    std::atomic<bool> give_up_{false};
    std::thread thread_;  // from the first apply() on
};

// Backups (user_backup_service.cc): every kept list in one JSON document, empty when there is
// none; a backup's document checked before anything is imported; and its lists merged in (the
// ones this computer does not have, by id), applied at once.
// Includes groups and positions. 1.9.5 sees only the ordinary word lists in the same document.
// The document is at most `max_size` bytes; a list that does not fit or read is left out and
// named in *problems. A backup's list that is damaged, does not fit or cannot be written likewise.
std::string snapshot_word_lists(std::size_t max_size = cxxime::kMaxUserBackupEntrySize,
                                cxxime::UserBackupProblems* problems = nullptr);
bool validate_word_lists_backup(const std::string& contents);
void merge_word_lists_backup(SessionManager* sessions, const std::string& contents,
                             std::size_t* imported, std::size_t* skipped,
                             cxxime::UserBackupProblems* problems = nullptr);

#endif  // CXXIME_SERVER_WORD_LIST_SERVICE_H_
