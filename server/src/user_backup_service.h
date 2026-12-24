// Copyright (c) 2026 CxxIME Contributors. Apache License 2.0.

#ifndef CXXIME_SERVER_USER_BACKUP_SERVICE_H_
#define CXXIME_SERVER_USER_BACKUP_SERVICE_H_

#include <cstdint>
#include <functional>
#include <string>

#include <cxxime/user_backup.h>
#include <cxxime/user_backup_control.h>

class ConfigWriteCoordinator;
class SessionManager;

// The record of AI changes, held by the MCP service (McpService::backup_changes, merge_changes).
struct AiChangesBackup {
    std::function<bool(std::string* contents)> save;
    std::function<const char*(const std::string& contents, bool* changed)> merge;
};

// Inspect, export and import of a user data backup (a control request, user_backup_control.h).
//
// Threads: handle_request() runs on a worker thread of the shell, one thread for each request,
// never on the thread that types (the input method's main thread). It can take seconds: an export
// reads the user data and writes an archive (with a flush to the disk on macOS), an import waits
// for the configuration writer thread (ConfigWriteCoordinator::submit, which reloads the
// dictionaries the new settings need) and merges the data through SessionManager, which takes
// the session locks one at a time. Two requests may overlap; nothing is held across a request,
// but imports run one at a time (they share the staging folder <user data>/.backup-staging).
// On macOS the error codes in the result are errno values (ENOENT, EILSEQ, EACCES, ...).
class UserBackupService {
public:
    UserBackupService(SessionManager* session_manager, ConfigWriteCoordinator* config_writer,
                      AiChangesBackup ai_changes = {});

    bool handle_request(const std::string& payload, std::string* response_payload);

private:
    bool export_backup(const std::wstring& path, std::uint32_t components,
                       cxxime::UserBackupControlResult* result, unsigned long* error);
    // The import after the request was read; the folders' files are unpacked to `staging`.
    void import_backup(const std::wstring& path, cxxime::UserBackupControlRequest* request,
                       const std::wstring& staging, cxxime::UserBackupControlResult* result);

    SessionManager* session_manager_;
    ConfigWriteCoordinator* config_writer_;
    AiChangesBackup ai_changes_;
};

#endif // CXXIME_SERVER_USER_BACKUP_SERVICE_H_
