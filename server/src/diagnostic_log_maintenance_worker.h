// Copyright (c) 2026 CxxIME Contributors. Apache License 2.0.

#ifndef CXXIME_SERVER_DIAGNOSTIC_LOG_MAINTENANCE_WORKER_H_
#define CXXIME_SERVER_DIAGNOSTIC_LOG_MAINTENANCE_WORKER_H_

#include <condition_variable>
#include <mutex>
#include <thread>

// Removes old and surplus diagnostic logs: once when it starts and then every six hours, on a
// thread of its own (it lists and deletes files, so never on the key path).
//
// Threads: start() and stop() are called from the main thread; stop() wakes the worker and joins
// it (a cleanup in progress finishes first). It uses only its own mutex and the files.
class DiagnosticLogMaintenanceWorker {
public:
    DiagnosticLogMaintenanceWorker() = default;
    ~DiagnosticLogMaintenanceWorker();

    DiagnosticLogMaintenanceWorker(const DiagnosticLogMaintenanceWorker&) = delete;
    DiagnosticLogMaintenanceWorker& operator=(const DiagnosticLogMaintenanceWorker&) = delete;

    void start();
    void stop();

private:
    void run();

    std::mutex mutex_;
    std::condition_variable condition_;
    std::thread thread_;
    bool stop_requested_ = false;
};

#endif // CXXIME_SERVER_DIAGNOSTIC_LOG_MAINTENANCE_WORKER_H_
