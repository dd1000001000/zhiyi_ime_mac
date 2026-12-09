// Copyright (c) 2026 CxxIME Contributors. Apache License 2.0.

#ifndef CXXIME_CANDIDATE_PREFERENCE_SAVE_WORKER_H_
#define CXXIME_CANDIDATE_PREFERENCE_SAVE_WORKER_H_

#include <condition_variable>
#include <functional>
#include <mutex>
#include <thread>

// Calls the save callback once a second on a thread of its own, and once more (force = true) when
// it is stopped, so what the user chose since the last save is written without the key path
// waiting for the disk.
//
// Threads: start() and stop() are called from the main thread (stop() joins, so it returns after
// the last forced save; do not call it from the callback or while holding a lock the callback
// takes). The callback (SessionManager::save_candidate_preferences) runs only on the worker
// thread, while the main thread keeps typing: it must take the session locks for a short time
// only and write the files (which flush to the disk, tens of milliseconds on macOS) without any
// lock held that process_key takes.
class CandidatePreferenceSaveWorker {
public:
    using SaveCallback = std::function<bool(bool force)>;

    ~CandidatePreferenceSaveWorker();
    bool start(SaveCallback callback);
    void stop();

private:
    void run();

    SaveCallback callback_;
    std::condition_variable condition_;
    std::mutex mutex_;
    std::thread thread_;
    bool stopping_ = false;
};

#endif // CXXIME_CANDIDATE_PREFERENCE_SAVE_WORKER_H_
