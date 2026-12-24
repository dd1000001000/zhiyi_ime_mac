// Copyright (c) 2026 CxxIME Contributors. Apache License 2.0.

#ifndef CXXIME_SERVER_CONFIG_WRITE_COORDINATOR_H_
#define CXXIME_SERVER_CONFIG_WRITE_COORDINATOR_H_

#include <functional>
#include <memory>
#include <string>

#include <cxxime/config.h>
#include <cxxime/control_protocol.h>

class ConfigStore;

// Writes the user's settings, one change at a time, on one writer thread of its own.
//
// Threads (the macOS input method calls this in its own process):
//  - start() and stop() are called from the main thread, at start and at the end (stop() drains
//    the requests already queued, then joins the writer thread).
//  - enqueue_patch() is for the main thread (the settings UI): it only queues the patch under a
//    short lock and returns. It is safe from any thread, but nothing after it may wait for the
//    writer.
//  - submit() and snapshot_user_config() wait until the writer has finished the request, and that
//    can take hundreds of milliseconds (PrepareHandler loads dictionaries, commit flushes the
//    file to the disk): call them from a worker thread (a control request), never from the main
//    thread, which would stop typing meanwhile.
//  - Every handler runs on the writer thread, outside the coordinator's lock and never at the same
//    time as another handler call: PrepareHandler (the new settings are checked and what they need
//    is loaded), then the file is written, then ApplyHandler (SessionManager::apply_config, which
//    has to take its own locks; it runs while the main thread may be typing) or, when writing
//    failed after a successful prepare, CancelHandler.
//  - ConfigStore is used on the writer thread only.
// Error codes (*error_code) are Windows error codes on Windows and errno values elsewhere
// (EILSEQ invalid data, EINVAL, ECANCELED for a request dropped at stop(), ...).
class ConfigWriteCoordinator {
public:
    using ApplyHandler = std::function<void(const std::shared_ptr<const cxxime::Config>& config)>;
    using PrepareHandler = std::function<bool(
        const std::shared_ptr<const cxxime::Config>& config, unsigned long* error_code)>;
    using CancelHandler = std::function<void()>;
    // Gets the user's settings as saved now; the merge patch to save, "" for nothing.
    using EditFunction = std::function<std::string(const std::string& user_config_json)>;

    ConfigWriteCoordinator();
    ~ConfigWriteCoordinator();

    ConfigWriteCoordinator(const ConfigWriteCoordinator&) = delete;
    ConfigWriteCoordinator& operator=(const ConfigWriteCoordinator&) = delete;

    bool start(ConfigStore* store, ApplyHandler apply_handler,
               PrepareHandler prepare_handler = {}, CancelHandler cancel_handler = {});
    void stop();

    bool submit(cxxime::UserConfigMutationKind kind, const std::string& payload,
                std::string* config_json, unsigned long* error_code);
    // Reads, changes and saves in one turn of the writer's thread, so no other change comes between.
    // `edit` runs there: it must not call this class. True when it was saved or there was nothing to save.
    bool update(EditFunction edit, unsigned long* error_code);
    bool enqueue_patch(const std::string& merge_patch_json);
    // Runs `task` on the writer's thread once every change asked for before is written.
    bool run_after_writes(std::function<void()> task);
    bool snapshot_user_config(std::string* user_config_json, unsigned long* error_code);

private:
    class Impl;
    std::unique_ptr<Impl> impl_;
};

#endif // CXXIME_SERVER_CONFIG_WRITE_COORDINATOR_H_
