// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The control server of the input method process (mac/bridge/README.md): the settings program
// talks to the running engine over the Unix domain socket of mac/control
// (ipc/src/control_server_posix.cc), as the Windows settings program talks to zhiyi-server over its
// pipe. Wired as ServerApp wires it (server/src/server_app.cc):
//
//  * mutations (kPatchUserConfig, kReplaceUserConfig) go to the settings writer
//    (ConfigWriteCoordinator::submit: it waits for the writer thread, which prepares, writes and
//    applies them exactly as a patch from a style key or the menu);
//  * kLexiconRequest goes to handle_lexicon_control_request, kUserBackupRequest to
//    UserBackupService and kWordListRequest to WordListService, over this core's SessionManager
//    and settings writer; kDataFolderRequest (macOS only) to handle_data_folder_request
//    (ZYBDataMove.mm); kPluginRequest (macOS only) to the plugin admin (ZYBPlugins.mm);
//    kMcpRequest to McpService (ZYBMcp.mm); kMemoryRequest to MemoryStore; kUniRequest (macOS
//    only) to UniTrial (ZYBUni.mm); kOwnVoiceRequest (macOS only) to voice input (zyb_voice.h);
//    kListToolsRequest (macOS only) to ListTools (mac/core/list_tools.h); kClearAppLanguages to
//    SessionManager::clear_app_languages;
//  * every configuration the writer applied is published to the subscribers (Core::start calls
//    publish_control_snapshot from the writer's apply handler with to_runtime_json()).
//
// Threads: the handlers run on the server's thread of the client being served, never on the main
// thread (the writer's submit and a backup can take seconds). start_control_server and
// stop_control_server are called by Core::start and Core::exit_sequence on the main thread. The
// server is stopped first in the exit sequence: stop() waits for the handlers that run, and those
// use the SessionManager and the settings writer, which are still running then.
//
// A server that cannot start (another input method process owns the channel: EADDRINUSE; the
// folder is not acceptable; no channel name) is logged and the engine runs without it: typing
// never depends on the control channel.
#import "ZYBInternal.h"

#include <cerrno>
#include <exception>
#include <utility>

#include <cxxime/control_server.h>
#include <zhiyi/plugin.h>

#include "control_socket_posix.h"  // cxxime::control_socket_path
#include "lexicon_control_handler.h"
#include "memory_store.h"
#include "user_backup_service.h"
#include "word_list_service.h"

namespace zyb {

std::string Core::control_socket_path() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return control_path_;
}

std::string control_socket_path_for(const std::string& channel, const std::string& socket_dir) {
    // The user's temporary folder (confstr(_CS_DARWIN_USER_TEMP_DIR), mac/control/README.md)
    // unless a test gave a folder.
    return socket_dir.empty() ? cxxime::control_socket_path(channel)
                              : cxxime::control_socket_path(channel, socket_dir);
}

void Core::start_control_server(const StartParams& params) {
    control_error_.store(0, std::memory_order_release);
    if (!params.runs_background_workers || params.control_channel.empty()) return;

    const std::string path = control_socket_path_for(params.control_channel,
                                                     params.control_socket_dir);
    {
        std::lock_guard<std::mutex> lock(mutex_);
        control_path_ = path;
    }
    // An empty path (not a channel name: lower case letters, digits and '-'; or a path that does
    // not fit sun_path) is refused by ControlServer::start with EINVAL, logged below.
    control_hook_ = params.control_handler_hook;

    // The first snapshot. No configuration can be applied between this read and the start:
    // nothing is queued to the writer before Core::start sets the patch handler and `running_`.
    std::string initial_json;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        initial_json = runtime_json_;
    }
    // A model plugin has no business on this channel (it carries the settings and the consent
    // questions); the processes below the plugin guard are turned away.
    control_options_.refuse_peer = &zhiyi::platform::is_plugin_process;
    bool started = false;
    int error = 0;
    try {
        errno = 0;
        started = control_.start(
            initial_json,
            [this](cxxime::UserConfigMutationKind kind, const std::string& payload,
                   std::string* config_json, unsigned long* error_code) {
                return handle_control_mutation(kind, payload, config_json, error_code);
            },
            [this](cxxime::ControlMessageType request_type, const std::string& payload,
                   cxxime::ControlMessageType* response_type, std::string* response_payload) {
                return handle_control_request(request_type, payload, response_type,
                                              response_payload);
            },
            path, &control_options_);
        error = started ? 0 : errno;
    } catch (...) {
        started = false;
        error = 0;
    }
    if (!started) {
        if (error == 0) error = EIO;
        control_error_.store(error, std::memory_order_release);
        log_error_code("control server not started; the engine runs without it", error);
        return;
    }
    control_started_.store(true, std::memory_order_release);
    log_info("control server started");
}

void Core::stop_control_server() {
    if (!control_started_.load(std::memory_order_acquire)) return;
    // Waits for the handlers that are running (they cannot be interrupted); every client thread is
    // woken and joined, the socket file removed (only if it is still this server's).
    control_.stop();
    control_started_.store(false, std::memory_order_release);
}

void Core::publish_control_snapshot(const std::string& runtime_json) {
    if (!control_started_.load(std::memory_order_acquire)) return;
    // publish_snapshot never waits for a subscriber (the newest snapshot is queued per client).
    if (!control_.publish_snapshot(runtime_json)) {
        log_error("control snapshot not published (too large)");
    }
}

bool Core::handle_control_mutation(cxxime::UserConfigMutationKind kind, const std::string& payload,
                                   std::string* config_json, unsigned long* error_code) {
    if (control_hook_) {
        control_hook_(kind == cxxime::UserConfigMutationKind::kReplace
                          ? cxxime::ControlMessageType::kReplaceUserConfig
                          : cxxime::ControlMessageType::kPatchUserConfig);
    }
    // ServerApp: config_writer_.submit. It waits for the writer thread, which publishes the
    // applied configuration (the apply handler) before this returns.
    if (!writer_.submit(kind, payload, config_json, error_code)) return false;
    // The writer answers with Config::to_runtime_json, which the control server publishes again:
    // here the runtime JSON is runtime_json_of's (the applied skin's look, the expanded panel's
    // cell width), which the apply handler has just published. Answering with the same text
    // publishes nothing twice (and drops nothing of it); a settings apply that failed published
    // nothing, and neither does this.
    if (config_json) *config_json = runtime_json();
    return true;
}

bool Core::handle_control_request(cxxime::ControlMessageType request_type, const std::string& payload,
                                  cxxime::ControlMessageType* response_type,
                                  std::string* response_payload) {
    if (!response_type) return false;
    if (control_hook_) control_hook_(request_type);
    // ServerApp's request handler.
    if (request_type == cxxime::ControlMessageType::kLexiconRequest) {
        *response_type = cxxime::ControlMessageType::kLexiconResult;
        return handle_lexicon_control_request(mgr_, payload, response_payload);
    }
    if (request_type == cxxime::ControlMessageType::kUserBackupRequest) {
        *response_type = cxxime::ControlMessageType::kUserBackupResult;
        UserBackupService backup(
            &mgr_, &writer_,
            {[this](std::string* contents) { return mcp_->backup_changes(contents); },
             [this](const std::string& contents, bool* changed) { return mcp_->merge_changes(contents, changed); }});
        return backup.handle_request(payload, response_payload);
    }
    if (request_type == cxxime::ControlMessageType::kWordListRequest) {
        *response_type = cxxime::ControlMessageType::kWordListResult;
        WordListService word_lists(&mgr_);
        return word_lists.handle_request(payload, response_payload);
    }
    if (request_type == cxxime::ControlMessageType::kMcpRequest) {
        *response_type = cxxime::ControlMessageType::kMcpResult;
        return mcp_->handle_request(payload, response_payload);
    }
    if (request_type == cxxime::ControlMessageType::kDataFolderRequest) {
        // The user data folder: query, check, move (ZYBDataMove.mm). A move is only scheduled
        // here (on_data_move): this handler runs inside the core that the move stops, and the
        // answer is sent before the stop can begin (stop waits for this handler and its write).
        *response_type = cxxime::ControlMessageType::kDataFolderResult;
        return handle_data_folder_request(payload, response_payload);
    }
    if (request_type == cxxime::ControlMessageType::kPluginRequest) {
        // The model plugins (ZYBPlugins.mm): quick answers here, long work on the admin's thread.
        *response_type = cxxime::ControlMessageType::kPluginResult;
        if (!admin_ || !response_payload) return false;
        *response_payload = admin_->handle(payload);
        return true;
    }
    if (request_type == cxxime::ControlMessageType::kMemoryRequest) {
        *response_type = cxxime::ControlMessageType::kMemoryResult;
        return MemoryStore::instance().handle_request(payload, response_payload);
    }
    if (request_type == cxxime::ControlMessageType::kUniRequest) {
        *response_type = cxxime::ControlMessageType::kUniResult;
        if (!uni_trial_ || !response_payload) return false;
        *response_payload = uni_trial_->handle(payload);
        return true;
    }
    if (request_type == cxxime::ControlMessageType::kClearAppLanguages) {
        // Issue #134: what the applications had of their own; the setting itself stays.
        if (!payload.empty() || !response_payload) return false;
        bool ok = false;
        {
            std::lock_guard<std::mutex> lock(save_mutex_);
            ensure_user_dir();
            ok = mgr_.clear_app_languages();
        }
        *response_type = cxxime::ControlMessageType::kMutationResult;
        const cxxime::ControlMutationResult result{ok ? 1u : 0u, ok ? 0u : static_cast<std::uint32_t>(EIO)};
        response_payload->assign(reinterpret_cast<const char*>(&result), sizeof(result));
        return true;
    }
    if (request_type == cxxime::ControlMessageType::kListToolsRequest) {
        // A list to import with alternatives in it, and the preview of a phrase template.
        *response_type = cxxime::ControlMessageType::kListToolsResult;
        if (!list_tools_ || !response_payload) return false;
        *response_payload = list_tools_->handle(payload);
        return true;
    }
    if (request_type == cxxime::ControlMessageType::kOwnVoiceRequest) {
        *response_type = cxxime::ControlMessageType::kOwnVoiceResult;
        if (!response_payload) return false;
        // voice_ is made before the control server starts and ends after it.
        *response_payload = voice_ ? voice_->own_voice(payload) : R"({"ok":false,"error":"unavailable"})";
        return true;
    }
    return false;
}

}  // namespace zyb
