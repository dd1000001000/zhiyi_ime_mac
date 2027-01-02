// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Private to the bridge (mac/bridge/*.mm): the C++ side of ZhiyiBridge.h. Never imported by Swift.
//
//  * zyb::Core         one running engine service: SessionManager, the settings (ConfigStore and
//                      ConfigWriteCoordinator), the control server (ZYBControl.mm) and the worker
//                      threads of ServerApp, started and stopped in the order of
//                      ServerApp::initialize / finalize. Pure C++ (the sources are Objective-C++
//                      only for the logging).
//  * conversions       cxxime / zhiyi::mac values -> the immutable ZYB value objects, and the
//                      failed answers.
//  * ZYBSession (initWithCore:...) the private initializer ZYBService uses.
#ifndef ZHIYI_BRIDGE_INTERNAL_H_
#define ZHIYI_BRIDGE_INTERNAL_H_

#import "ZhiyiBridge.h"

#include <atomic>
#include <chrono>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <set>
#include <optional>
#include <string>
#include <thread>
#include <vector>
#include <unordered_set>

#include <cxxime/control_protocol.h>
#include <cxxime/control_server.h>
#include <cxxime/correction_wire.h>
#include <cxxime/ipc_protocol.h>
#include <cxxime/mixed_view.h>
#include <cxxime/skin_package.h>
#include <cxxime/uni_model.h>

#include "ZYBDataMove.h"
#include "aux_code_service.h"
#include "candidate_preference_save_worker.h"
#include "config_store.h"
#include "config_write_coordinator.h"
#include "correction_service.h"
#include "correction_ui.h"
#include "own_model.h"
#include "plugin_trouble.h"
#include "diagnostic_log_maintenance_worker.h"
#include "list_tools.h"
#include "phrase_service.h"
#include "control_socket_posix.h"  // cxxime::ControlSocketOptions
#include "mcp_service.h"
#include "plugin_admin.h"
#include "plugin_host.h"
#include "process_key_dispatch.h"
#include "session_manager.h"
#include "uni_scorer.h"
#include "zyb_voice.h"

#include <cxxime/dictionary_monitor.h>

NS_ASSUME_NONNULL_BEGIN

namespace zyb {

// ---- Logging: os_log, subsystem "zhiyi.ime", category "bridge". Never typed text. ----

// `message` is a static or non-sensitive string (an event name, an error code).
void log_info(const char* message);
void log_error(const char* message);
void log_error_code(const char* message, long code);

// ---- User skins (ZYBSkin.mm) ----

// The skin loader's image check: every picture decoded, under the crash guard.
bool check_skin_images(const cxxime::SkinPackage& package, std::string* failed);
// What the shell and the control subscribers get: Config::to_runtime_json, with "skin_look"
// (cxxime/skin_look.h) while a skin is applied.
std::string runtime_json_of(const cxxime::Config& config);

// ---- 高级模型 (ZYBUni.mm) ----

// 高级选词 and 高级联想 over the process' UniQueue, as server_app.cc's queue_model.
ScoreModel queue_model();

// kUniRequest: the state of 高级模型, its speed test (Model::time_conversion, as Settings' test_uni on
// Windows) and ending the server that runs. One JSON object each way (mac/bridge/README.md).
class UniTrial {
public:
    // The time of one conversion in ms; 0: the model does not work there.
    using Measure = std::function<int(const cxxime::uni::InstalledModel& installed, const std::string& device,
                                      int threads, int context_tokens, const std::atomic<bool>& cancel)>;
    explicit UniTrial(Measure measure);  // null: the real one
    ~UniTrial();
    UniTrial(const UniTrial&) = delete;
    UniTrial& operator=(const UniTrial&) = delete;

    std::string handle(const std::string& request);  // any thread; never waits for a test
    void stop();                                      // cancels a test and joins it

private:
    enum class State { kNone, kRunning, kDone, kFailed, kCancelled };
    void run(const cxxime::uni::InstalledModel& installed, const std::string& device, int threads, int context_tokens);
    std::string status(bool large);

    Measure measure_;
    std::atomic<bool> cancel_{false};
    std::mutex mutex_;  // the rest
    bool stopped_ = false;
    State state_ = State::kNone;
    std::string device_;
    int device_ms_ = 0, cpu_ms_ = 0;
    std::thread thread_;
};

// ---- 改错 (ZYBCorrection.mm) ----

// CorrectionStart on the Mac: left < right and bottom < top in screen points, y upward (all 0:
// unknown), `window` is the window level. Text that is not whole characters is kUnreadable.
cxxime::CorrectionStart correction_start(cxxime::CorrectionRead read, NSString* text, NSString* before,
                                         NSRect rect, NSInteger level);
// CorrectionService::edits for `text`, which was sent; empty when they do not fit it.
NSArray<ZYBTextEdit*>* text_edits(const std::string& encoded, const std::string& text);
// The table of words for Config::ui_language, "zh-CN", "zh-TW" or "en-US" (cxxime::ime_ui_table); another value follows the system's first language.
std::string ui_table_code(const std::string& ui_language);
// The UTF-16 offset of every character of `text`, and of its end.
std::vector<std::size_t> utf16_offsets(const std::wstring& text);

// The shell's window as CorrectionService sees it: every call is queued to the main queue in order.
// What the panel tells comes on the main thread; about a text before the present one it does nothing.
class CorrectionWindow : public std::enable_shared_from_this<CorrectionWindow> {
public:
    // `panel` is asked on the main thread each time; it may be nil.
    explicit CorrectionWindow(std::function<id<ZYBCorrectionPanel> _Nullable()> panel);
    std::unique_ptr<CorrectionUi> make_ui();
    bool visible() const { return visible_; }

    void toggled(std::size_t change);
    void apply();
    void closed();

private:
    class Ui;
    void click(cxxime::PopupHit hit);

    const std::function<id<ZYBCorrectionPanel> _Nullable()> panel_;
    __weak id<ZYBCorrectionPanel> shown_on_ = nil;  // main thread: hidden there, also when the service has gone
    std::atomic<std::uint64_t> opened_{0};     // the number of the text shown
    std::atomic<std::uint64_t> delivered_{0};  // of the one the panel was told about
    std::atomic<bool> visible_{false};
    std::mutex mutex_;  // the three below
    std::shared_ptr<CorrectionUi::Clicked> clicked_;
    std::uint32_t session_ = 0;  // whose text it shows
    std::shared_ptr<const cxxime::Config> config_;
};

// ---- The service core ----

struct StartParams {
    std::string data_dir;   // with a trailing '/'
    std::string user_dir;   // with a trailing '/'
    bool runs_background_workers = true;
    bool background_refresh = false;
    std::int64_t query_deadline_ms = -1;  // < 0: the engine's own
    // Tests only: where the next words come from instead of the model (SessionManager::
    // set_next_words_source, set before the continuation workers start).
    SessionManager::NextWordsSource next_words_source;
    // The control channel (ZYBControl.mm): "dev" or "release" (CHANNEL of
    // mac/package/product.env). Empty: no control server. The server runs only with
    // runs_background_workers (the input method process, not the tests that drive the saves).
    std::string control_channel;
    // Tests only: the folder of the socket instead of confstr(_CS_DARWIN_USER_TEMP_DIR). It must
    // be the user's, mode 0700 (mac/control/README.md).
    std::string control_socket_dir;
    // Tests only: called on the server's client thread at the start of every control mutation
    // (kPatchUserConfig / kReplaceUserConfig) and request (kLexiconRequest ...), before the
    // product handler runs; lets a test hold a request in flight.
    std::function<void(cxxime::ControlMessageType type)> control_handler_hook;
    // Voice input (zyb_voice.h; ZYBServiceConfiguration.voiceDevices). Empty: none.
    VoiceFactory voice;
    // The data folder (ZYBDataMove.h): the channel's support folder name when user_dir is that
    // channel's folder (then kDataFolderRequest can move it), else empty; the app bundle (for the
    // "inside the app" refusal), empty outside an app.
    std::string data_folder_name;
    std::string bundle_dir;
    // Tests only: the writer's apply handler treats the apply as failed while this returns true
    // (nothing may be published then).
    std::function<bool()> fail_apply_for_testing;
    // Tests only: called on the main thread with the name of each step of the exit sequence as
    // it begins ("control", "plugins", "voice" (with voice input only),
    // "correction", "memory", "translator", "uni", "continuation", "maintenance", "monitor", "phrases",
    // "aux_codes", "english_learning", "experience_log", "candidate_preferences", "saver", "input_state",
    // "profile_stats", "patch_handler", "writer").
    std::function<void(const char* step)> exit_step_hook;
    // Tests only: where a deleted or replaced plugin goes instead of the user's Trash.
    std::function<bool(const std::string& path)> trash_for_testing;
    // Tests only: whether the system appearance is light (skin_light / skin_dark), instead of
    // system_appearance_is_light. Called on any thread.
    std::function<bool()> light_mode_for_testing;
    // Issue #62: the distributed notification posted after a language or method switch was saved
    // while the settings program listens (Core::input_state_switched); empty: none. The service
    // gives "<the app's bundle identifier>.inputStateChanged".
    std::string input_state_notification;
    // Tests only: called on the writer's thread after that save (and the notification).
    std::function<void()> input_state_saved_for_testing;
    // Tests only: other models for 混输, 高级选词 and 高级联想, 改错 and the speed test.
    std::optional<MixedModel> mixed_model_for_testing;
    std::optional<ScoreModel> score_model_for_testing;
    std::optional<CorrectionModel> correction_model_for_testing;
    UniTrial::Measure uni_measure_for_testing;
};

// Whether the system appearance is light (the AppleInterfaceStyle preference is not "Dark"): the
// mode skin_light / skin_dark follow, as Windows' app mode on Windows. Any thread; no AppKit.
bool system_appearance_is_light();

// Whether this build has the context model (-DZHIYI_LAYA=ON: the bridge is compiled with
// ZYB_LAYA_MODEL_BUILT=1). Without it, settings that need the built-in model (laya_needs: laya.rank,
// laya.compose or laya.next_words with no plugin chosen for it) are logged at start.
bool laya_model_built();
bool laya_model_needs_log(bool model_needed);

// The context model's loader before the process ends (cxxime::finish_model_loads_for_exit,
// laya_rerank.h): true when exit() may run; true at once in a build without the model.
bool finish_model_loads_for_exit(std::chrono::milliseconds limit);

// The socket the control server of `channel` listens on (ZYBControl.mm): in `socket_dir` when it
// is not empty (tests), else in the user's temporary folder (confstr(_CS_DARWIN_USER_TEMP_DIR)).
// Empty when the channel is not a name or the path does not fit sun_path. Core::start uses this
// and nothing else to choose the path.
std::string control_socket_path_for(const std::string& channel, const std::string& socket_dir);

struct StartFailure {
    ZYBErrorCode code = ZYBErrorInternal;
    std::string description;  // no path, no user name
    int os_error = 0;         // errno, 0 when none
    // For the screen only (ZYBStartStepErrorKey, ZYBStartPathsErrorKey).
    ZYBStartStep step = ZYBStartStepOther;
    std::vector<std::string> paths;
};

class Core {
public:
    Core() = default;
    ~Core();
    Core(const Core&) = delete;
    Core& operator=(const Core&) = delete;

    // Set before start(); called on worker threads (they only hop to the main queue).
    //  on_config_changed: after the writer applied new settings, with the new runtime JSON.
    //  on_candidates_changed: the engine has a better page for the session (the notifier of
    //  SessionManager::start_background_continuation, for sessions that asked for it; offline
    //  translations that arrived or a dictionary reload, for every session that notifies).
    std::function<void(const std::string& runtime_json)> on_config_changed;
    std::function<void(std::uint32_t session_id)> on_candidates_changed;
    // A data folder move was accepted (kDataFolderRequest "move", on a control client thread,
    // after the status became "scheduled"): the service must stop this core and run the move
    // (ZYBService.mm). It only queues to the main queue; the answer is sent after it returns.
    std::function<void(const datamove::Plan& plan)> on_data_move;
    // The consent to a model plugin (kPluginRequest "confirm"): puts the question on screen and
    // calls `answer` later, from any thread. On the admin's thread; only queues to the main queue.
    // Not set: nobody is asked and nothing is confirmed.
    std::function<bool(const cxxime::plugin::Question& question, std::function<void(bool)> answer)> on_plugin_question;
    // The question asked last is not waiting any more.
    std::function<void()> on_plugin_question_withdrawn;
    // 改错: the shell's window (main thread; nil: none), and Replace was clicked in it (any thread).
    std::function<id<ZYBCorrectionPanel> _Nullable()> correction_panel;
    std::function<void(std::uint32_t session_id)> on_correction_apply;

    // The order of ServerApp::initialize. Main thread. false: *failure says why, nothing runs.
    bool start(const StartParams& params, StartFailure* failure);
    // Ends every session, then the exit sequence (ServerApp::finalize / prepare_user_data_shutdown).
    // Main thread, idempotent, blocks.
    void stop();

    bool running() const { return running_.load(std::memory_order_acquire); }
    // The last start() logged that the settings need the model (laya_needs) in a build without it. Main thread.
    bool logged_laya_not_built() const { return logged_laya_not_built_; }
    bool background_refresh() const { return background_refresh_; }
    SessionManager& sessions() { return mgr_; }
    // Voice input of this run; nullptr without it, and from the exit sequence on. Main thread.
    VoiceFeature* voice() const { return voice_started_ ? voice_.get() : nullptr; }
    // The settings in force. Any thread.
    std::shared_ptr<const cxxime::Config> config() const;

    // 改错 (ZYBCorrection.mm). Main thread. nullptr before the first start.
    CorrectionService* correction() const { return correction_.get(); }
    CorrectionWindow* correction_window() const { return correction_window_.get(); }
    // Nothing without a window to show it in.
    void begin_correction(std::uint32_t session_id, const cxxime::CorrectionStart& start);
    bool correction_open(std::uint32_t session_id) const;

    // Capabilities the shell cannot have are dropped. 0: no session could be made.
    // `application`: its bundle identifier, "" when it is not known.
    std::uint32_t create_session(std::uint64_t capabilities, const std::string& application = {});
    void end_session(std::uint32_t session_id);
    // Whether `session_id` is a session of this run that was not ended.
    bool session_alive(std::uint32_t session_id);
    // The bridge notifies sessions whose shell installed candidatesDidChange.
    void set_session_notifies(std::uint32_t session_id, bool notifies);

    // Any thread.
    bool enqueue_patch(const std::string& merge_patch_json);
    // The system appearance changed (light / dark): when the skin was chosen by it (skin_light /
    // skin_dark) and no longer fits, the settings are built again (an empty patch through the
    // writer), as the Windows server does on WM_SETTINGCHANGE "ImmersiveColorSet". Any thread.
    void appearance_changed();
    std::string runtime_json() const;
    std::string ui_language() const;
    // One pass of the periodic save; serialized with the save worker. Any thread but main.
    bool save_tick();

    // The control server (ZYBControl.mm). Any thread.
    //  control_running: it was started by start() and not stopped yet.
    //  control_socket_path: the socket it listens on (also when it failed: the path it tried).
    //  control_start_error: 0, or the errno of the failed start (EADDRINUSE: another process owns
    //  the channel; EINVAL: the channel name is not valid).
    bool control_running() const { return control_started_.load(std::memory_order_acquire); }
    std::string control_socket_path() const;
    int control_start_error() const { return control_error_.load(std::memory_order_acquire); }
    // The user data folder this core was started with (trailing '/').
    const std::string& user_dir() const { return user_dir_; }
    // Tests only: a control request as the server's client thread makes it (the same handler).
    bool handle_control_request_for_testing(cxxime::ControlMessageType request_type,
                                            const std::string& payload,
                                            cxxime::ControlMessageType* response_type,
                                            std::string* response_payload) {
        return handle_control_request(request_type, payload, response_type, response_payload);
    }

private:
    void exit_sequence();
    // The user data folder is made again when something removed it while the service runs (the
    // saves and the exit sequence write into it). Cheap when it is there.
    void ensure_user_dir();
    // After a dictionary reload, and when offline translations arrived (the translator's thread):
    // every session that installed candidatesDidChange is told, so that its shell asks for the
    // page again; refresh_candidates adds the translations to the page without moving it. A reload
    // rebuilds the engine of each session and keeps a
    // composition that is open where it can be read again in the new dictionaries (letters,
    // cursor, picks, page, highlight: Engine::apply_runtime_state(.., true)); one that cannot be
    // (inline ASCII, letters that would mean something else) is dropped and the shell finds out
    // by the answer (any thread).
    void notify_sessions();
    // ZYBControl.mm. start_control_server never fails the start: a server that cannot start is
    // logged and the engine runs without it. stop_control_server waits for the handlers that run.
    void start_control_server(const StartParams& params);
    void stop_control_server();
    // From the writer's apply handler (the writer thread), after runtime_json_ was set.
    void publish_control_snapshot(const std::string& runtime_json);
    bool handle_control_mutation(cxxime::UserConfigMutationKind kind, const std::string& payload,
                                 std::string* config_json, unsigned long* error_code);
    bool handle_control_request(cxxime::ControlMessageType request_type, const std::string& payload,
                                cxxime::ControlMessageType* response_type,
                                std::string* response_payload);
    // ZYBPlugins.mm: what settings may ask about model plugins (server/src/plugin_admin.h).
    void start_plugin_admin();
    // ZYBCorrection.mm. After mgr_ and voice input, before the writer.
    void start_correction(const StartParams& params, const std::shared_ptr<const cxxime::Config>& config);
    // ZYBMcp.mm: the settings an AI app may see and change (server/src/mcp_service.h).
    void start_mcp(const std::function<bool()>& light_mode);
    // ZYBDataMove.mm: query, check and move of the user data folder.
    bool handle_data_folder_request(const std::string& payload, std::string* response_payload);
    void exit_step(const char* name, const std::function<void()>& step);
    // The input switch handler's work on the writer's thread: input_state.json, then the notice.
    void input_state_switched();
    // Tells the settings program to read the settings and input_state.json again. Any thread.
    void post_input_state_notification();
    std::string input_state_notification_;
    std::function<void()> input_state_hook_;
    std::string user_dir_;
    std::string data_dir_;
    std::string data_folder_name_;
    std::string bundle_dir_;
    std::function<bool()> fail_apply_;
    std::function<void(const char*)> exit_step_hook_;
    std::function<bool(const std::string&)> trash_;
    // The observer of the system's appearance change (main thread; removed by exit_sequence).
    id _Nullable appearance_observer_ = nil;

    // User model plugins (server/src/plugin_host.h): nothing runs unless one is enabled and chosen.
    // Before mgr_ and voice_, which use it: destroyed after them.
    std::unique_ptr<cxxime::plugin::Host> plugins_;
    // 混输, 改错 and 自动记忆 with a plugin in the place of 高级模型 (server/src/own_model.h). The same.
    std::unique_ptr<OwnModel> own_model_;
    SessionManager mgr_;
    // Before writer_ as control_ below: the writer's thread gives it the new settings. After
    // mgr_: it uses the SessionManager until its stop().
    std::unique_ptr<VoiceFeature> voice_;
    bool voice_started_ = false;  // main thread
    // The same place and reason as voice_.
    std::shared_ptr<CorrectionWindow> correction_window_;
    std::unique_ptr<CorrectionService> correction_;
    std::uint32_t correction_session_ = 0;  // of the last text; main thread
    ConfigStore store_;
    // Before writer_: the writer's thread publishes to it, so it must be destroyed after the
    // writer (members are destroyed in reverse order). Its handlers use mgr_ and writer_: the exit
    // sequence stops it first, while both still run.
    cxxime::ControlServer control_;
    ConfigWriteCoordinator writer_;
    // After writer_ and plugins_, which it uses; the control server's handlers use it, and the
    // exit sequence stops that first. Made before the control server starts, stopped with the
    // plugins.
    std::unique_ptr<cxxime::plugin::Admin> admin_;
    // The same: made before the control server starts, told to stop just before it.
    std::unique_ptr<McpService> mcp_;
    std::unique_ptr<UniTrial> uni_trial_;
    // The same. Its requests end with the control server's.
    std::unique_ptr<zhiyi::mac::ListTools> list_tools_;
    cxxime::ControlSocketOptions control_options_;
    CandidatePreferenceSaveWorker saver_;
    cxxime::DictionaryMonitor monitor_;
    PhraseService phrases_;
    // The aux-code tables (aux_code_service.h), one for each scheme a ticked method uses.
    AuxCodeService aux_codes_;
    DiagnosticLogMaintenanceWorker maintenance_;

    std::atomic<bool> running_{false};
    bool background_refresh_ = false;
    bool logged_laya_not_built_ = false;
    // What was started, so that a failed start and stop undo exactly that.
    bool writer_started_ = false;
    bool patch_handler_set_ = false;
    bool continuation_started_ = false;
    bool monitor_started_ = false;
    bool phrases_started_ = false;
    bool aux_codes_started_ = false;
    bool maintenance_started_ = false;
    bool saver_started_ = false;
    bool exit_done_ = true;
    std::atomic<bool> control_started_{false};
    std::atomic<int> control_error_{0};
    std::function<void(cxxime::ControlMessageType)> control_hook_;  // set before the server starts

    mutable std::mutex mutex_;  // the fields below
    std::string runtime_json_;
    std::shared_ptr<const cxxime::Config> config_;
    std::string ui_language_ = "auto";
    std::set<std::uint32_t> live_sessions_;
    std::unordered_set<std::uint32_t> notifying_sessions_;
    std::string control_path_;

    std::mutex save_mutex_;
};

// ---- Conversions (ZYBValues.mm) ----

NSString* ns_from_utf8(const std::string& text);
NSString* ns_from_utf16(const std::u16string& text);
std::string utf8_from_ns(NSString* text);

ZYBStatus zyb_status(cxxime::IPCStatus status);

// A key result of this status with everything else empty and eaten NO.
ZYBKeyResult* failed_key_result(ZYBStatus status);
ZYBStatusResult* failed_status_result(ZYBStatus status);
ZYBKeyResult* key_result_from(const zhiyi::mac::KeyDispatchOutput& output);
ZYBStatusResult* status_result_from(const zhiyi::mac::StatusOutput& output);
ZYBImeStatus* ime_status_from(const cxxime::ImeStatus& status);
cxxime::ImeStatus engine_status_from(ZYBImeStatus* status);

}  // namespace zyb

// The initializers of the value classes (ZYBValues.mm); the properties are readonly in the
// public header, so nothing outside the bridge can change a value.
@interface ZYBImeStatus ()
- (instancetype)initWithEngineStatus:(const cxxime::ImeStatus&)status;
- (cxxime::ImeStatus)engineStatus;
@end
@interface ZYBKeyResult ()
- (instancetype)initWithOutput:(const zhiyi::mac::KeyDispatchOutput&)output;
@end
@interface ZYBMixedView ()
// A view that decode_mixed_view passed: its offsets are on characters.
- (instancetype)initWithView:(const cxxime::MixedView&)view;
@end
@interface ZYBTextEdit ()
- (instancetype)initWithRange:(NSRange)range text:(NSString*)text;
@end
@interface ZYBCandidate ()
// A cell of the expanded panel (cxxime::Candidate: `comment` is the hint the bar shows).
- (instancetype)initWithCandidate:(const cxxime::Candidate&)candidate;
@end
@interface ZYBExpandedCell ()
- (instancetype)initWithCandidate:(const cxxime::Candidate&)candidate
                            place:(const cxxime::ExpandedCellPlace&)place;
@end
@interface ZYBExpandedPanel ()
- (instancetype)initWithView:(const cxxime::ExpandedCandidateView&)view;
@end
@interface ZYBStatusResult ()
- (instancetype)initWithOutput:(const zhiyi::mac::StatusOutput&)output;
@end
@interface ZYBMenuItem ()
- (instancetype)initWithCommand:(ZYBMenuCommand)command
                          title:(NSString*)title
                        checked:(BOOL)checked
                    startsGroup:(BOOL)startsGroup
                 isStateCommand:(BOOL)isStateCommand;
@end

// Tests only (mac/bridge/tests): the next words source of the engine, the folder of the control
// socket (instead of the user's temporary folder), a hook called at the start of every control
// handler (StartParams::control_handler_hook; the argument is a cxxime::ControlMessageType), a
// failing settings apply and the steps of the exit sequence. Not in the public header.
@interface ZYBServiceConfiguration ()
@property (nonatomic, copy, nullable) NSArray<NSString*>* (^nextWordsSourceForTesting)(NSString* language);
@property (nonatomic, copy, nullable) NSString* controlSocketDirectoryForTesting;
@property (nonatomic, copy, nullable) void (^controlHandlerHookForTesting)(NSInteger messageType);
// StartParams::fail_apply_for_testing and exit_step_hook.
@property (nonatomic, copy, nullable) BOOL (^failApplyForTesting)(void);
@property (nonatomic, copy, nullable) void (^exitStepHookForTesting)(const char* step);
// StartParams::trash_for_testing.
@property (nonatomic, copy, nullable) BOOL (^trashForTesting)(NSString* path);
// StartParams::light_mode_for_testing.
@property (nonatomic, copy, nullable) BOOL (^lightModeForTesting)(void);
// Issue #62: called on the writer's thread after a language or method switch was saved for the
// settings program (StartParams::input_state_saved_for_testing).
@property (nonatomic, copy, nullable) void (^inputStateSavedForTesting)(void);
// Changes the start as it is about to be used: the fakes of StartParams.
@property (nonatomic, copy, nullable) void (^startParamsHookForTesting)(zyb::StartParams* params);
@end

@interface ZYBVoiceDevices ()
- (instancetype)initWithFactory:(zyb::VoiceFactory)factory;
- (zyb::VoiceFactory)factory;
@end
@interface ZYBPluginQuestion ()
- (instancetype)initWithQuestion:(const cxxime::plugin::Question&)question;
@end
@interface ZYBVoiceStatus ()
- (instancetype)initWithState:(uint32_t)state text:(NSString*)text;
@end

@interface ZYBService ()
// The engine core of the running (or last) start (any thread).
- (std::shared_ptr<zyb::Core>)currentCore;
// Tests only: the engine core of the running (or last) start; nullptr before the first start.
- (std::shared_ptr<zyb::Core>)coreForTesting;
@end

@interface ZYBSession ()
// Tests only: the engine core behind the session (its SessionManager).
- (std::shared_ptr<zyb::Core>)coreForTesting;
// Called by ZYBService on the main thread. `core` keeps the engine alive while the session lives.
// `application`: zhiyi::mac::application_key of its bundle identifier, "" when not known.
- (instancetype)initWithCore:(std::shared_ptr<zyb::Core>)core
                   sessionID:(uint32_t)sessionID
                 application:(std::string)application;
// The main-queue delivery of the notifier: calls candidatesDidChange unless the session ended or
// is inside a call (then later).
- (void)deliverCandidatesChanged;
// The same for correctionApplyRequested.
- (void)deliverCorrectionApply;
@end

NS_ASSUME_NONNULL_END

#endif  // ZHIYI_BRIDGE_INTERNAL_H_
