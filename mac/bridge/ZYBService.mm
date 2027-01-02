// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// ZYBService (the engine service of the process), ZYBServiceConfiguration and the input method's
// menu. The engine work is zyb::Core (ZYBCore.mm); this file is the Objective-C face of it and
// the hops to the main queue.
#import "ZYBInternal.h"

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <chrono>
#include <exception>
#include <mutex>
#include <vector>

#include <cxxime/config.h>
#include <cxxime/context_budget.h>
#include <cxxime/ime_menu.h>
#include <cxxime/ipc_protocol.h>
#include <cxxime/model_provider.h>

#include <zhiyi/paths.h>
#include <zhiyi/unicode.h>

namespace {

// One running service per process: the engine keeps process-wide paths (cxxime::data_dir ...).
std::atomic<bool> g_service_running{false};

NSError* make_error(ZYBErrorCode code, NSString* description, int os_error, ZYBStartStep step,
                    const std::vector<std::string>& paths) {
    NSMutableDictionary* info = [NSMutableDictionary dictionary];
    info[NSLocalizedDescriptionKey] = description;
    NSMutableArray<NSString*>* names = [NSMutableArray array];
    for (const std::string& path : paths) [names addObject:zyb::ns_from_utf8(path)];
    info[ZYBStartStepErrorKey] = @(step);
    info[ZYBStartPathsErrorKey] = names;
    if (os_error != 0) {
        info[NSUnderlyingErrorKey] = [NSError errorWithDomain:NSPOSIXErrorDomain code:os_error userInfo:nil];
    }
    return [NSError errorWithDomain:ZYBErrorDomain code:code userInfo:info];
}

NSString* ns_from_wide(const std::wstring& text) {
    if (text.empty()) return @"";
    // wchar_t is UTF-32 here (4 bytes), arm64 is little-endian.
    NSString* converted = [[NSString alloc] initWithBytes:text.data()
                                                   length:text.size() * sizeof(wchar_t)
                                                 encoding:NSUTF32LittleEndianStringEncoding];
    return converted ?: @"";
}

// One data folder move (ZYBDataMove.h), from the stop of the old core to the end of the deletion.
// `cancel` and `copied` are shared with the move queue; the other fields are written by the queue
// before it posts to the main queue (`copy_finished`, `copy_ok`, `error`, `undone`: the main thread
// reads them only in a block the queue posted, or after a dispatch_sync on the queue), or on the
// main thread only (`abandoned`, `switched`).
struct MoveRun {
    zyb::datamove::Plan plan;
    std::string previous_pointer;
    zyb::datamove::Undo undo;
    std::atomic<bool> cancel{false};
    std::atomic<std::uint64_t> copied{0};
    bool copy_finished = false;
    bool copy_ok = false;
    std::string error;
    bool undone = false;  // the copy was undone (once only: a second undo could delete data)
    bool abandoned = false;
    bool switched = false;
};

void move_step(const char* step) {
    const auto hook = zyb::datamove::test_hooks().step;
    if (hook) hook(step);
}

// On the move queue only: removes the copy and puts replaced data back, the first time it is
// called for `run`. Undoing twice is not harmless: after "replace" the first undo puts the data
// that was there back at the target, which a second one would take for the copy.
void undo_once(const std::shared_ptr<MoveRun>& run) {
    if (run->undone) return;
    zyb::datamove::undo_copy(run->plan, run->undo);
    run->undone = true;
    move_step("undone");
}

bool is_state_command(cxxime::ImeMenuCommand command) {
    return command != cxxime::ImeMenuCommand::kSettings &&
           command != cxxime::ImeMenuCommand::kAbout && command != cxxime::ImeMenuCommand::kExit;
}

}  // namespace

// ---------------------------------------------------------------------------------------------

// The shell's capability bits are the engine's (shared/include/cxxime/ipc_protocol.h).
static_assert(static_cast<std::uint64_t>(ZYBClientCapabilityExpandedPanel) ==
                  cxxime::kClientCapabilityExpandedPanel &&
              static_cast<std::uint64_t>(ZYBClientCapabilityNextWordKeys) ==
                  cxxime::kClientCapabilityNextWordKeys &&
              static_cast<std::uint64_t>(ZYBClientCapabilityCompositionOnly) ==
                  cxxime::kClientCapabilityCompositionOnly &&
              static_cast<std::uint64_t>(ZYBClientCapabilityLongText) == cxxime::kClientCapabilityLongText &&
              static_cast<std::uint64_t>(ZYBClientCapabilityCorrection) == cxxime::kClientCapabilityCorrection &&
              static_cast<std::uint64_t>(ZYBClientCapabilityWordEditing) == cxxime::kClientCapabilityWordEditing &&
              static_cast<std::uint64_t>(ZYBClientCapabilityMethodCommit) == cxxime::kClientCapabilityMethodCommit &&
              static_cast<std::uint64_t>(ZYBClientCapabilityLongVoiceText) == cxxime::kClientCapabilityLongVoiceText,
              "ZYBClientCapabilities follows ipc_protocol.h");
// The menu commands, languages and tables are the engine's (ime_menu.h, ipc_protocol.h).
static_assert(static_cast<std::uint32_t>(ZYBMenuCommandTraditional) ==
                      static_cast<std::uint32_t>(cxxime::ImeMenuCommand::kTraditional) &&
                  static_cast<std::uint32_t>(ZYBMenuCommandEnglishLetters) ==
                      static_cast<std::uint32_t>(cxxime::ImeMenuCommand::kEnglishLetters) &&
                  static_cast<std::uint32_t>(ZYBMenuCommandZhuyin) ==
                      static_cast<std::uint32_t>(cxxime::ImeMenuCommand::kZhuyin) &&
                  static_cast<std::uint32_t>(ZYBMenuCommandJyutping) ==
                      static_cast<std::uint32_t>(cxxime::ImeMenuCommand::kJyutping) &&
                  static_cast<std::uint32_t>(ZYBMenuCommandCangjie5) ==
                      static_cast<std::uint32_t>(cxxime::ImeMenuCommand::kCangjie5) &&
                  static_cast<std::uint32_t>(ZYBMenuCommandCangjie3) ==
                      static_cast<std::uint32_t>(cxxime::ImeMenuCommand::kCangjie3) &&
                  static_cast<std::uint32_t>(ZYBMenuCommandQuick3) ==
                      static_cast<std::uint32_t>(cxxime::ImeMenuCommand::kQuick3) &&
                  static_cast<std::uint32_t>(ZYBMenuCommandArray30) ==
                      static_cast<std::uint32_t>(cxxime::ImeMenuCommand::kArray30) &&
                  static_cast<std::uint32_t>(ZYBMenuCommandMixedTyping) ==
                      static_cast<std::uint32_t>(cxxime::ImeMenuCommand::kMixedTyping),
              "ZYBMenuCommand follows ime_menu.h");
static_assert(static_cast<std::uint32_t>(ZYBLanguageSimplified) ==
                      static_cast<std::uint32_t>(cxxime::LanguageCommand::kSimplified) &&
                  static_cast<std::uint32_t>(ZYBLanguageEnglish) ==
                      static_cast<std::uint32_t>(cxxime::LanguageCommand::kEnglish) &&
                  static_cast<std::uint32_t>(ZYBLanguageTraditional) ==
                      static_cast<std::uint32_t>(cxxime::LanguageCommand::kTraditional) &&
                  static_cast<std::uint32_t>(ZYBLanguageMixedTyping) ==
                      static_cast<std::uint32_t>(cxxime::LanguageCommand::kMixedTyping) &&
                  static_cast<std::uint32_t>(ZYBLanguageNext) ==
                      static_cast<std::uint32_t>(cxxime::LanguageCommand::kNext),
              "ZYBLanguage follows ipc_protocol.h");

@implementation ZYBServiceConfiguration {
    NSArray<NSString*>* (^_nextWordsSourceForTesting)(NSString*);
    NSString* _controlSocketDirectoryForTesting;
    void (^_controlHandlerHookForTesting)(NSInteger);
    BOOL (^_failApplyForTesting)(void);
    void (^_exitStepHookForTesting)(const char*);
    BOOL (^_trashForTesting)(NSString*);
    BOOL (^_lightModeForTesting)(void);
    void (^_inputStateSavedForTesting)(void);
    void (^_startParamsHookForTesting)(zyb::StartParams*);
}

@synthesize nextWordsSourceForTesting = _nextWordsSourceForTesting;
@synthesize controlSocketDirectoryForTesting = _controlSocketDirectoryForTesting;
@synthesize controlHandlerHookForTesting = _controlHandlerHookForTesting;
@synthesize failApplyForTesting = _failApplyForTesting;
@synthesize exitStepHookForTesting = _exitStepHookForTesting;
@synthesize trashForTesting = _trashForTesting;
@synthesize lightModeForTesting = _lightModeForTesting;
@synthesize inputStateSavedForTesting = _inputStateSavedForTesting;
@synthesize startParamsHookForTesting = _startParamsHookForTesting;

- (instancetype)init {
    self = [super init];
    if (self) {
        _dataDirectory = @"";
        _userDataDirectory = @"";
        _runsBackgroundWorkers = YES;
        _backgroundRefresh = NO;
        _queryDeadlineMilliseconds = -1;  // the engine's own (500 ms); 0 is "no deadline"
        _controlChannel = @"";            // no control server
    }
    return self;
}

@end

// ---------------------------------------------------------------------------------------------

@interface ZYBService ()
- (void)deliverConfig:(NSString*)json from:(zyb::Core*)source;
- (void)askPlugin:(const cxxime::plugin::Question&)question answer:(std::function<void(bool)>)answer from:(zyb::Core*)source;
- (void)withdrawPluginQuestionFrom:(zyb::Core*)source;
- (void)deliverCandidates:(std::uint32_t)sessionID from:(zyb::Core*)source;
- (void)deliverCorrectionApply:(std::uint32_t)sessionID from:(zyb::Core*)source;
- (void)runDataMove:(const zyb::datamove::Plan&)plan from:(zyb::Core*)source;
- (void)finishDataMoveCopy:(std::shared_ptr<MoveRun>)run;
- (void)failDataMove:(std::shared_ptr<MoveRun>)run error:(const std::string&)error undo:(BOOL)undo;
- (void)restartAfterFailedMove:(std::shared_ptr<MoveRun>)run error:(const std::string&)error;
- (void)releaseLostEngine;
@end

@implementation ZYBService {
    // The core is replaced by start and read from any thread (runtimeConfigJSON,
    // enqueueConfigPatch): under _coreMutex.
    std::mutex _coreMutex;
    std::shared_ptr<zyb::Core> _core;
    BOOL _ownsProcessSlot;
    BOOL _engineLost;  // main thread
    // The live sessions of this run, to deliver notifications to. Main thread only; weak values.
    NSMapTable<NSNumber*, ZYBSession*>* _sessions;
    void (^_configDidChange)(NSString*);
    void (^_pluginQuestionHandler)(ZYBPluginQuestion*, void (^)(BOOL));
    void (^_pluginQuestionWithdrawn)(void);
    // What the running core was started with; a data folder move starts the next core with the
    // same, but the new folder.
    zyb::StartParams _params;
    // The data folder move under way (main thread), and the queue its copy and deletion run on.
    std::shared_ptr<MoveRun> _run;
    dispatch_queue_t _moveQueue;
}

@synthesize configDidChange = _configDidChange;
@synthesize pluginQuestionHandler = _pluginQuestionHandler;
@synthesize pluginQuestionWithdrawn = _pluginQuestionWithdrawn;
@synthesize engineLost = _engineLost;

- (instancetype)init {
    self = [super init];
    if (self) {
        _sessions = [NSMapTable strongToWeakObjectsMapTable];
        _moveQueue = dispatch_queue_create(
            "zhiyi.bridge.data-move",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    }
    return self;
}

- (void)dealloc {
    // The process slot and the engine's threads end with the object, as with -stop.
    [self stop];
}

+ (NSString*)defaultUserDataDirectoryNamed:(NSString*)name {
    if (name.length == 0) return @"";
    // The folder the channel's pointer names (a data folder move put the data there), when it can
    // be used; else <home>/Library/Application Support/<name>/ with home ZHIYI_HOME (tests,
    // headless runs), else $HOME, else the account's: platform/paths.h. ZYBDataMove.h.
    return zyb::ns_from_utf8(zyb::datamove::resolve(zyb::utf8_from_ns(name)).dir);
}

- (std::shared_ptr<zyb::Core>)coreForTesting {
    return [self currentCore];
}

- (std::shared_ptr<zyb::Core>)currentCore {
    std::lock_guard<std::mutex> lock(_coreMutex);
    return _core;
}

- (BOOL)isRunning {
    std::shared_ptr<zyb::Core> core = [self currentCore];
    return core && core->running();
}

- (BOOL)startWithConfiguration:(ZYBServiceConfiguration*)configuration error:(NSError**)error {
    const auto fail = [&](ZYBErrorCode code, NSString* description, int os_error,
                          ZYBStartStep step = ZYBStartStepOther,
                          const std::vector<std::string>& paths = {}) -> BOOL {
        if (error) *error = make_error(code, description, os_error, step, paths);
        return NO;
    };
    try {
        if (_ownsProcessSlot) {
            return fail(ZYBErrorAlreadyStarted, @"The service is already running.", 0);
        }
        if (g_service_running.exchange(true)) {
            return fail(ZYBErrorAlreadyStarted, @"Another service is running in this process.", 0);
        }
        zyb::StartParams params;
        params.data_dir = zyb::utf8_from_ns(configuration.dataDirectory);
        params.user_dir = zyb::utf8_from_ns(configuration.userDataDirectory);
        params.runs_background_workers = configuration.runsBackgroundWorkers;
        params.background_refresh = configuration.backgroundRefresh;
        params.query_deadline_ms = configuration.queryDeadlineMilliseconds;
        params.control_channel = zyb::utf8_from_ns(configuration.controlChannel);
        params.control_socket_dir = zyb::utf8_from_ns(configuration.controlSocketDirectoryForTesting);
        // The data can be moved when it is its channel's folder (+defaultUserDataDirectoryNamed:
        // gave it): then the next launch finds it again through the pointer.
        params.data_folder_name = zyb::datamove::name_for(zyb::datamove::with_slash(params.user_dir));
        NSString* bundle = [[NSBundle mainBundle] bundlePath];
        if ([bundle hasSuffix:@".app"]) params.bundle_dir = zyb::utf8_from_ns(bundle);
        if (void (^hook)(NSInteger) = configuration.controlHandlerHookForTesting) {
            params.control_handler_hook = [hook](cxxime::ControlMessageType type) {
                hook(static_cast<NSInteger>(type));
            };
        }
        if (BOOL (^fail)(void) = configuration.failApplyForTesting) {
            params.fail_apply_for_testing = [fail]() { return fail() == YES; };
        }
        if (void (^step)(const char*) = configuration.exitStepHookForTesting) {
            params.exit_step_hook = [step](const char* name) { step(name); };
        }
        if (BOOL (^trash)(NSString*) = configuration.trashForTesting) {
            params.trash_for_testing = [trash](const std::string& path) { return trash(zyb::ns_from_utf8(path)) == YES; };
        }
        if (BOOL (^light)(void) = configuration.lightModeForTesting) {
            params.light_mode_for_testing = [light]() { return light() == YES; };
        }
        // Issue #62: what an open settings window listens for after a language or method switch.
        if (NSString* identifier = [[NSBundle mainBundle] bundleIdentifier]; identifier.length > 0) {
            params.input_state_notification =
                zyb::utf8_from_ns([identifier stringByAppendingString:ZYBInputStateChangedSuffix]);
        }
        if (void (^saved)(void) = configuration.inputStateSavedForTesting) {
            params.input_state_saved_for_testing = [saved]() { saved(); };
        }
        if (NSArray<NSString*>* (^source)(NSString*) = configuration.nextWordsSourceForTesting) {
            params.next_words_source = [source](const std::string&, const std::string& language,
                                                std::size_t) {
                std::vector<std::string> words;
                for (NSString* word in source(zyb::ns_from_utf8(language))) {
                    words.push_back(zyb::utf8_from_ns(word));
                }
                return words;
            };
        }

        if (ZYBVoiceDevices* devices = configuration.voiceDevices) params.voice = [devices factory];
        if (void (^hook)(zyb::StartParams*) = configuration.startParamsHookForTesting) hook(&params);

        zyb::StartFailure failure;
        if (![self startCoreWithParams:params failure:&failure]) {
            g_service_running.store(false);
            return fail(failure.code, zyb::ns_from_utf8(failure.description), failure.os_error,
                        failure.step, failure.paths);
        }
        _params = params;
        _ownsProcessSlot = YES;
        _engineLost = NO;
        return YES;
    } catch (const std::exception&) {
        zyb::log_error("start failed: exception");
    } catch (...) {
        zyb::log_error("start failed: unknown exception");
    }
    if (!_ownsProcessSlot) g_service_running.store(false);
    return fail(ZYBErrorInternal, @"The service failed to start (internal error).", 0);
}

// A core over `params`, made current when it started (the callbacks only hop to the main queue).
- (BOOL)startCoreWithParams:(const zyb::StartParams&)params failure:(zyb::StartFailure*)failure {
    auto core = std::make_shared<zyb::Core>();
    // Worker threads of the engine reach Objective-C only through these, and only by queueing to
    // the main queue (never from inside a call of this service or a session).
    __weak ZYBService* weak_self = self;
    zyb::Core* raw_core = core.get();
    core->on_config_changed = [weak_self, raw_core](const std::string& json) {
        NSString* text = zyb::ns_from_utf8(json);
        dispatch_async(dispatch_get_main_queue(), ^{
          [weak_self deliverConfig:text from:raw_core];
        });
    };
    core->on_candidates_changed = [weak_self, raw_core](std::uint32_t session_id) {
        dispatch_async(dispatch_get_main_queue(), ^{
          [weak_self deliverCandidates:session_id from:raw_core];
        });
    };
    // A control client thread, after the move was accepted; the answer is written after this
    // returns, and the stop of this core waits for that (ZYBControl.mm).
    core->on_data_move = [weak_self, raw_core](const zyb::datamove::Plan& plan) {
        const zyb::datamove::Plan scheduled = plan;
        dispatch_async(dispatch_get_main_queue(), ^{
          ZYBService* service = weak_self;
          if (!service) {
              zyb::datamove::update_status([&](zyb::datamove::Status& status) {
                  if (status.id == scheduled.id) {
                      status.state = "failed";
                      status.error = "stopped";
                  }
              });
              return;
          }
          [service runDataMove:scheduled from:raw_core];
        });
    };
    // The admin's thread: the question goes to the screen from the main queue. A core that is
    // gone by then, or a shell that cannot ask, answers no.
    core->on_plugin_question = [weak_self, raw_core](const cxxime::plugin::Question& question,
                                                     std::function<void(bool)> answer) {
        const cxxime::plugin::Question asked = question;
        dispatch_async(dispatch_get_main_queue(), ^{
          ZYBService* service = weak_self;
          if (!service) {
              answer(false);
              return;
          }
          [service askPlugin:asked answer:answer from:raw_core];
        });
        return true;
    };
    core->on_plugin_question_withdrawn = [weak_self, raw_core] {
        dispatch_async(dispatch_get_main_queue(), ^{
          [weak_self withdrawPluginQuestionFrom:raw_core];
        });
    };
    core->correction_panel = [weak_self]() -> id<ZYBCorrectionPanel> { return weak_self.correctionPanel; };
    core->on_correction_apply = [weak_self, raw_core](std::uint32_t session_id) {
        dispatch_async(dispatch_get_main_queue(), ^{
          [weak_self deliverCorrectionApply:session_id from:raw_core];
        });
    };
    if (!core->start(params, failure)) return NO;
    {
        std::lock_guard<std::mutex> lock(_coreMutex);
        _core = std::move(core);
    }
    [_sessions removeAllObjects];
    return YES;
}

- (BOOL)restartCoreAt:(const std::string&)userDirectory {
    zyb::StartParams params = _params;
    params.user_dir = userDirectory;
    zyb::StartFailure failure;
    try {
        if ([self startCoreWithParams:params failure:&failure]) {
            _params.user_dir = userDirectory;
            // The settings of the folder now in use (use_existing: the data there may have
            // others): the shell applies them as after any change (window style, theme, the
            // adapter's keys). A core fires on_config_changed only for a change its writer
            // applied, never for the settings it starts with. Queued as those are (the shell's
            // block never runs inside a step of the move), and only while this core runs.
            std::shared_ptr<zyb::Core> core = [self currentCore];
            NSString* json = zyb::ns_from_utf8(core->runtime_json());
            zyb::Core* raw_core = core.get();
            __weak ZYBService* weak_self = self;
            dispatch_async(dispatch_get_main_queue(), ^{
              [weak_self deliverConfig:json from:raw_core];
            });
            return YES;
        }
    } catch (...) {
    }
    zyb::log_error("the engine did not start again after a data folder move");
    return NO;
}

// ---- Moving the user data folder (ZYBDataMove.h) ----
//
// Main thread: stop the core (its exit sequence saves everything; the control server goes first,
// after the answer to the move was written), then the copy on the move queue; back on the main
// thread: switch the pointer and start a core on the new folder; then the old folder is deleted on
// the queue. A copy that fails is undone on the queue and the core starts again on the old
// folder; a pointer that cannot be written, or a new folder whose core does not start, switch
// back and do the same. Sessions of the stopped core answer ZYBStatusInvalidSession; the shell
// makes new ones.

- (void)askPlugin:(const cxxime::plugin::Question&)question
           answer:(std::function<void(bool)>)answer
             from:(zyb::Core*)source {
    const std::shared_ptr<zyb::Core> core = [self currentCore];
    void (^handler)(ZYBPluginQuestion*, void (^)(BOOL)) = _pluginQuestionHandler;
    if (!core || core.get() != source || !core->running() || !handler) {
        answer(false);
        return;
    }
    const std::function<void(bool)> reply = answer;
    handler([[ZYBPluginQuestion alloc] initWithQuestion:question], ^(BOOL yes) {
      reply(yes == YES);
    });
}

// Also from a core that is being stopped: its question must leave the screen.
- (void)withdrawPluginQuestionFrom:(zyb::Core*)source {
    (void)source;
    if (void (^block)(void) = _pluginQuestionWithdrawn) block();
}

- (void)runDataMove:(const zyb::datamove::Plan&)plan from:(zyb::Core*)source {
    using namespace zyb::datamove;
    std::shared_ptr<zyb::Core> core = [self currentCore];
    if (!core || core.get() != source || !core->running() || _run || !_ownsProcessSlot) {
        update_status([&](Status& status) {
            if (status.id == plan.id) {
                status.state = "failed";
                status.error = "stopped";
            }
        });
        return;
    }
    auto run = std::make_shared<MoveRun>();
    run->plan = plan;
    run->previous_pointer = read_pointer(plan.name);
    _run = run;
    update_status([](Status& status) { status.state = "stopping"; });
    try {
        core->stop();
    } catch (...) {
        zyb::log_error("stop before a data folder move failed: exception");
    }
    [_sessions removeAllObjects];
    move_step("stopped");
    update_status([](Status& status) { status.state = "copying"; });
    __weak ZYBService* weak_self = self;
    dispatch_async(_moveQueue, ^{
      std::string error;
      const bool ok = copy_data(run->plan, &run->undo, &error, &run->cancel, &run->copied);
      if (!ok) undo_once(run);
      run->copy_ok = ok;
      run->error = error;
      run->copy_finished = true;
      update_status([&](Status& status) { status.copied_bytes = run->copied.load(); });
      move_step("copied");
      dispatch_async(dispatch_get_main_queue(), ^{
        [weak_self finishDataMoveCopy:run];
      });
    });
}

- (void)finishDataMoveCopy:(std::shared_ptr<MoveRun>)run {
    using namespace zyb::datamove;
    if (run->abandoned || _run != run) return;
    const Plan& plan = run->plan;
    if (!run->copy_ok) {
        // The queue undid the copy already.
        [self failDataMove:run error:(run->error.empty() ? "copy_failed" : run->error) undo:NO];
        return;
    }
    update_status([](Status& status) { status.state = "starting"; });
    if (!write_pointer(plan.name, plan.to_default ? std::string() : plan.to)) {
        [self failDataMove:run error:"switch_failed" undo:YES];
        return;
    }
    run->switched = true;
    if (![self restartCoreAt:plan.to]) {
        // The new folder does not start (its settings cannot be read ...): back to the old one,
        // which was not touched. (use_existing copied nothing: there is nothing to undo.)
        write_pointer(plan.name, run->previous_pointer);
        run->switched = false;
        [self failDataMove:run error:"start_failed" undo:(plan.mode != Mode::kUseExisting)];
        return;
    }
    move_step("started");
    update_status([](Status& status) { status.state = "deleting_old"; });
    __weak ZYBService* weak_self = self;
    dispatch_async(_moveQueue, ^{
      const std::uint64_t replaced_left = drop_aside(run->undo);
      const Removed removed = remove_data(
          run->plan.from, run->plan.mode == Mode::kUseExisting ? nullptr : &run->undo.copied);
      const std::uint64_t left = replaced_left + removed.left;
      move_step("deleted");
      dispatch_async(dispatch_get_main_queue(), ^{
        // "done" and the end of the run together, on the main thread: a move asked for as soon as
        // the status says done is not refused by a run that is still set.
        ZYBService* service = weak_self;
        if (service) [service endDataMove:run];
        update_status([&](Status& status) {
            if (status.id != run->plan.id) return;
            status.state = "done";
            status.left = left;
            status.other = removed.other;
        });
      });
    });
}

- (void)endDataMove:(std::shared_ptr<MoveRun>)run {
    if (_run == run) _run.reset();
}

// A move that failed before the switch (or was switched back): the copy is undone on the move
// queue (never the main thread: a big copy takes a while to delete), then, back on the main
// thread, the status says why and a core starts again on the old folder. A -stop meanwhile
// (abandoned) waits for the undo and starts nothing.
- (void)failDataMove:(std::shared_ptr<MoveRun>)run error:(const std::string&)error undo:(BOOL)undo {
    __weak ZYBService* weak_self = self;
    const std::string why = error;
    dispatch_async(_moveQueue, ^{
      if (undo) undo_once(run);
      dispatch_async(dispatch_get_main_queue(), ^{
        [weak_self restartAfterFailedMove:run error:why];
      });
    });
}

- (void)restartAfterFailedMove:(std::shared_ptr<MoveRun>)run error:(const std::string&)error {
    if (_run != run) return;  // -stop came first (it ends the run): nothing starts again
    zyb::datamove::update_status([&](zyb::datamove::Status& status) {
        status.state = "failed";
        status.error = error;
    });
    if (![self restartCoreAt:run->plan.from]) [self releaseLostEngine];
    _run.reset();
}

// No core runs and the service will not start one by itself: the shell is told (engineLost) and
// the process slot is free again, so that it can start the service anew.
- (void)releaseLostEngine {
    _engineLost = YES;
    [_sessions removeAllObjects];
    if (_ownsProcessSlot) {
        _ownsProcessSlot = NO;
        g_service_running.store(false);
    }
}

- (void)loseEngineForTesting {
    std::shared_ptr<zyb::Core> core = [self currentCore];
    try {
        if (core) core->stop();
    } catch (...) {
        zyb::log_error("stop failed: exception");
    }
    [self releaseLostEngine];
}

+ (BOOL)finishModelLoadsForExitWithTimeout:(NSTimeInterval)seconds {
    // (!(x > 0) also catches NaN; an hour is more than any caller means.)
    const double bounded = !(seconds > 0) ? 0 : std::min(seconds, 3600.0);
    try {
        return zyb::finish_model_loads_for_exit(
            std::chrono::milliseconds(static_cast<long long>(bounded * 1000)));
    } catch (...) {
        zyb::log_error("waiting for the model failed: exception");
    }
    return NO;
}

// -stop while a move runs: the copy is cancelled and undone (or, when it had finished but was
// not switched yet, undone), a deletion is waited for. No core is started again. After the switch
// the new folder is the data (the pointer names it): it is never undone.
- (void)abandonDataMove {
    std::shared_ptr<MoveRun> run = _run;
    if (!run) return;
    run->abandoned = true;
    run->cancel.store(true, std::memory_order_release);
    // Everything queued so far (the copy, an undo, the deletion) ends first: -stop returns with
    // the files as they stay.
    dispatch_sync(_moveQueue, ^{
                  });
    if (!run->switched) {
        // The copy, when it finished (a cancelled or failed one was undone on the queue already).
        // -stop waits for it: this is the end of the process.
        if (run->copy_finished) {
            dispatch_sync(_moveQueue, ^{
              undo_once(run);
            });
        }
        zyb::datamove::update_status([&](zyb::datamove::Status& status) {
            if (status.id == run->plan.id && status.state != "failed") {
                status.state = "failed";
                status.error = "stopped";
            }
        });
    }
    _run.reset();
}

- (void)stop {
    [self abandonDataMove];
    std::shared_ptr<zyb::Core> core = [self currentCore];
    if (!core) return;
    try {
        core->stop();
    } catch (...) {
        zyb::log_error("stop failed: unknown exception");
    }
    [_sessions removeAllObjects];
    if (_ownsProcessSlot) {
        _ownsProcessSlot = NO;
        g_service_running.store(false);
    }
}

- (ZYBSession*)createSessionWithCapabilities:(ZYBClientCapabilities)capabilities {
    return [self createSessionWithCapabilities:capabilities applicationIdentifier:nil];
}

- (ZYBSession*)createSessionWithCapabilities:(ZYBClientCapabilities)capabilities
                       applicationIdentifier:(NSString*)applicationIdentifier {
    std::shared_ptr<zyb::Core> core = [self currentCore];
    if (!core || !core->running()) return nil;
    try {
        const std::string application = zyb::utf8_from_ns(applicationIdentifier);
        const std::uint32_t id = core->create_session(static_cast<std::uint64_t>(capabilities), application);
        if (id == 0) return nil;
        ZYBSession* session = [[ZYBSession alloc] initWithCore:core
                                                      sessionID:id
                                                    application:zhiyi::mac::application_key(application)];
        [_sessions setObject:session forKey:@(id)];
        return session;
    } catch (...) {
        zyb::log_error("createSession failed: exception");
    }
    return nil;
}

- (BOOL)saveTick {
    std::shared_ptr<zyb::Core> core = [self currentCore];
    if (!core) return NO;
    if ([NSThread isMainThread]) {
        // Contract: never on the main thread (it writes to disk). It is done anyway, rather
        // than losing the save, and the misuse is logged.
        zyb::log_error("saveTick called on the main thread");
    }
    try {
        return core->save_tick();
    } catch (...) {
        zyb::log_error("saveTick failed: exception");
    }
    return NO;
}

// ---- Notifications, on the main queue ----

- (void)deliverConfig:(NSString*)json from:(zyb::Core*)source {
    std::shared_ptr<zyb::Core> core = [self currentCore];
    if (!core || core.get() != source || !core->running()) return;
    void (^block)(NSString*) = _configDidChange;
    if (block) block(json);
}

- (void)deliverCandidates:(std::uint32_t)sessionID from:(zyb::Core*)source {
    std::shared_ptr<zyb::Core> core = [self currentCore];
    if (!core || core.get() != source || !core->running()) return;
    [[_sessions objectForKey:@(sessionID)] deliverCandidatesChanged];
}

- (void)deliverCorrectionApply:(std::uint32_t)sessionID from:(zyb::Core*)source {
    std::shared_ptr<zyb::Core> core = [self currentCore];
    if (!core || core.get() != source || !core->running()) return;
    [[_sessions objectForKey:@(sessionID)] deliverCorrectionApply];
}

// ---- The window of 改错 (ZYBCorrection.mm) ----

- (void)withCorrectionWindow:(void (^)(zyb::CorrectionWindow* window))call {
    std::shared_ptr<zyb::Core> core = [self currentCore];
    if (!core || !core->running() || !core->correction_window()) return;
    try {
        call(core->correction_window());
    } catch (...) {
        zyb::log_error("an event of the correction window failed: exception");
    }
}

- (void)correctionPanelToggledChange:(NSInteger)index {
    if (index < 0) return;
    [self withCorrectionWindow:^(zyb::CorrectionWindow* window) {
      window->toggled(static_cast<std::size_t>(index));
    }];
}

- (void)correctionPanelApply {
    [self withCorrectionWindow:^(zyb::CorrectionWindow* window) {
      window->apply();
    }];
}

- (void)correctionPanelClosed {
    [self withCorrectionWindow:^(zyb::CorrectionWindow* window) {
      window->closed();
    }];
}

// ---- Settings ----

- (NSString*)runtimeConfigJSON {
    std::shared_ptr<zyb::Core> core = [self currentCore];
    if (!core) return @"";
    return zyb::ns_from_utf8(core->runtime_json());
}

// The settings in force; null when the service does not run.
- (std::shared_ptr<const cxxime::Config>)runningConfig {
    std::shared_ptr<zyb::Core> core = [self currentCore];
    return core && core->running() ? core->config() : nullptr;
}

- (NSInteger)contextReadUnits {
    const std::shared_ptr<const cxxime::Config> config = [self runningConfig];
    return config ? cxxime::context_read_units(*config) : 0;
}

- (NSInteger)contextReadUnitsWithMixedTyping:(BOOL)mixedTyping {
    const std::shared_ptr<const cxxime::Config> config = [self runningConfig];
    if (!config) return 0;
    const int units = cxxime::context_read_units(*config);
    return mixedTyping ? std::max({units, cxxime::convert_chars(*config), config->mixed.before_chars}) : units;
}

- (NSInteger)textAfterCaretUnitsWithMixedTyping:(BOOL)mixedTyping {
    const std::shared_ptr<const cxxime::Config> config = [self runningConfig];
    if (!config) return 0;
    const int units = cxxime::uni_after_units(*config);
    return mixedTyping ? std::max(units, config->mixed.after_chars) : units;
}

- (ZYBCorrectionLimits)correctionLimits {
    ZYBCorrectionLimits limits = {};
    const std::shared_ptr<const cxxime::Config> config = [self runningConfig];
    if (!config) return limits;
    limits.enabled = config->uni.enable && config->uni.correct.enable;
    limits.maxChars = config->uni.correct.max_chars;
    limits.sentenceChars = config->uni.correct.sentence_chars;
    limits.beforeChars = config->uni.correct.before_chars;
    limits.afterChars = config->uni.correct.after_chars;
    return limits;
}

- (BOOL)nextWordsWanted {
    const std::shared_ptr<const cxxime::Config> config = [self runningConfig];
    // SessionManager::schedule_next_words: one switch for the built-in model and a plugin, on its own
    // (issue #95: not under laya.rank / laya.compose).
    return config && config->laya.next_words;
}

- (BOOL)autoPairWanted {
    const std::shared_ptr<const cxxime::Config> config = [self runningConfig];
    return config && config->punctuation_auto_pair;
}

- (BOOL)caretBeforeWanted {
    const std::shared_ptr<const cxxime::Config> config = [self runningConfig];
    return config && config->english_spaced();
}

- (BOOL)voicePluginChosen {
    const std::shared_ptr<const cxxime::Config> config = [self runningConfig];
    return config && cxxime::voice_plugin_chosen(*config);
}

- (void)systemAppearanceDidChange {
    std::shared_ptr<zyb::Core> core = [self currentCore];
    if (!core) return;
    try {
        core->appearance_changed();
    } catch (...) {
        zyb::log_error("systemAppearanceDidChange failed: exception");
    }
}

- (BOOL)enqueueConfigPatch:(NSString*)mergePatchJSON {
    std::shared_ptr<zyb::Core> core = [self currentCore];
    if (!core || mergePatchJSON.length == 0) return NO;
    try {
        return core->enqueue_patch(zyb::utf8_from_ns(mergePatchJSON));
    } catch (...) {
        zyb::log_error("enqueueConfigPatch failed: exception");
    }
    return NO;
}

- (BOOL)uiLanguageIsChinese {
    std::shared_ptr<zyb::Core> core = [self currentCore];
    return cxxime::ime_menu_uses_chinese(core ? core->ui_language() : std::string("auto"));
}

// ---- Menu ----

// The short name of the shuangpin scheme loaded, which the menu shows for an imported one
// (GET_SCHEME_NAME on Windows); empty when none is loaded.
- (std::wstring)importedSchemeName:(bool)chinese {
    std::shared_ptr<zyb::Core> core = [self currentCore];
    if (!core || !core->running()) return {};
    const SessionManager::SchemeNames names = core->sessions().loaded_scheme_names();
    return zhiyi::platform::utf8_to_wide(chinese ? names.chinese : names.english);
}

- (NSArray<ZYBMenuItem*>*)menuItemsForStatus:(ZYBImeStatus*)status includeSettings:(BOOL)includeSettings {
    NSMutableArray<ZYBMenuItem*>* items = [NSMutableArray array];
    try {
        const cxxime::ImeStatus engine_status = zyb::engine_status_from(status);
        const bool chinese = [self uiLanguageIsChinese];
        bool carry_group = false;  // a skipped item's separator goes to the next one
        const std::wstring imported = [self importedSchemeName:chinese];
        // The languages and methods ticked in the settings (ime_menu_items), not every item
        // kImeMenuItems has.
        std::shared_ptr<zyb::Core> core = [self currentCore];
        const cxxime::ImeMenuChoices choices =
            core && core->running() ? core->sessions().menu_choices() : cxxime::ImeMenuChoices{};
        for (const cxxime::ImeMenuItem& item : cxxime::ime_menu_items(choices, engine_status)) {
            if (item.command == cxxime::ImeMenuCommand::kSettings && !includeSettings) {
                carry_group = carry_group || item.starts_group;
                continue;
            }
            const bool starts_group = item.starts_group || carry_group;
            carry_group = false;
            [items addObject:[[ZYBMenuItem alloc]
                                 initWithCommand:static_cast<ZYBMenuCommand>(item.command)
                                           title:ns_from_wide(
                                                     cxxime::ime_menu_item_label(item, chinese, engine_status, imported))
                                         checked:cxxime::ime_menu_command_checked(item.command, engine_status)
                                     startsGroup:starts_group
                                  isStateCommand:is_state_command(item.command)]];
        }
    } catch (...) {
        zyb::log_error("menuItems failed: exception");
    }
    return [items copy];
}

- (NSString*)summaryForStatus:(ZYBImeStatus*)status {
    try {
        const bool chinese = [self uiLanguageIsChinese];
        return ns_from_wide(cxxime::ime_status_summary(zyb::engine_status_from(status), chinese,
                                                       [self importedSchemeName:chinese]));
    } catch (...) {
        zyb::log_error("summary failed: exception");
    }
    return @"";
}

@end
