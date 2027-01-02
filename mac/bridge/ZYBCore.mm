// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// zyb::Core: the engine service of the input method process, wired as ServerApp wires it
// (server/src/server_app.cc: initialize, prepare_user_data_shutdown, finalize) minus everything
// that is Windows shell code (window, pipes, UI presenter, hotkey). The control server is the macOS
// one (Unix domain socket), wired in ZYBControl.mm. Voice input (zyb_voice.h) is there when the
// start was given a VoiceFactory: started after the engine, given the new settings by the writer,
// stopped right after the control server -- before a data folder move copies the user data, and
// before the SessionManager it uses goes.
//
// Offline translation (machine_translator.h; no-ops in a build without ZHIYI_TRANSLATION): what
// arrives after its page was shown is told to the sessions, which fetch their page again (Windows
// writes the translations into the page its presenter holds). The exit sequence, which also runs
// before a data folder move, ends the model server.
//
// Threads: start, stop, create_session and end_session are for the main thread. The settings
// writer applies new settings on its own thread; the dictionary monitor reloads on its own thread;
// the save worker, the log maintenance, the phrase watcher and the translator have theirs. None of
// them calls into
// Objective-C but through on_config_changed / on_candidates_changed, which hop to the main queue.
#import "ZYBInternal.h"

#import <CoreFoundation/CoreFoundation.h>
#import <Foundation/Foundation.h>
#import <os/log.h>

#include <cerrno>
#include <exception>
#include <utility>
#include <vector>

#include <json.hpp>

#include <zhiyi/file.h>

#include <cxxime/config.h>
#include <cxxime/data_path.h>
#include <cxxime/dictionary_manifest.h>
#include <cxxime/experience_log.h>
#include <cxxime/problem_log.h>
#include <cxxime/profile_stats.h>

#include "machine_translator.h"
#include "memory_store.h"
#include "memory_worker.h"
#include "uni_queue.h"
#include "word_list_service.h"

// laya_rerank.h only declares; laya_needs lives in model_provider.cc, which every build compiles.
#include <cxxime/laya_rerank.h>

#ifndef ZYB_LAYA_MODEL_BUILT
#define ZYB_LAYA_MODEL_BUILT 0
#endif

namespace zyb {

namespace {

os_log_t bridge_log() {
    static os_log_t log = os_log_create("zhiyi.ime", "bridge");
    return log;
}

std::string with_slash(std::string path) {
    if (!path.empty() && path.back() != '/') path += '/';
    return path;
}

// What the shell cannot have (ZhiyiBridge.h, ZYBClientCapabilities): voice without voice input;
// the two that need the refresh notifier unless the service runs the continuation workers. With voice input the
// bridge takes the long text for every shell (-takeVoiceStatusWithTextInBox: gives it as one string).
std::uint64_t usable_capabilities(std::uint64_t requested, bool background_refresh, bool voice) {
    std::uint64_t dropped = 0;
    if (voice) {
        requested |= cxxime::kClientCapabilityLongVoiceText;
    } else {
        dropped |= cxxime::kClientCapabilityVoiceInput | cxxime::kClientCapabilityVoiceKey |
                   cxxime::kClientCapabilityLongVoiceText;
    }
    if (!background_refresh) {
        dropped |= cxxime::kClientCapabilityCandidateRefresh | cxxime::kClientCapabilityNextWords;
    }
    return requested & ~dropped;
}

}  // namespace

bool system_appearance_is_light() {
    // The global domain as the other processes wrote it (the system writes it when the appearance
    // changes); "Dark" or nothing (light, also the light phase of "Auto").
    CFPreferencesAppSynchronize(kCFPreferencesAnyApplication);
    CFPropertyListRef value =
        CFPreferencesCopyAppValue(CFSTR("AppleInterfaceStyle"), kCFPreferencesAnyApplication);
    const bool dark = value && CFGetTypeID(value) == CFStringGetTypeID() &&
                      CFStringCompare(static_cast<CFStringRef>(value), CFSTR("Dark"),
                                      kCFCompareCaseInsensitive) == kCFCompareEqualTo;
    if (value) CFRelease(value);
    return !dark;
}

bool laya_model_built() { return ZYB_LAYA_MODEL_BUILT != 0; }
bool laya_model_needs_log(bool model_needed) { return model_needed && !laya_model_built(); }
bool finish_model_loads_for_exit(std::chrono::milliseconds limit) {
#if ZYB_LAYA_MODEL_BUILT
    return cxxime::finish_model_loads_for_exit(limit);
#else
    (void)limit;  // the stub LayaRerank loads nothing
    return true;
#endif
}

void log_info(const char* message) { os_log_info(bridge_log(), "%{public}s", message); }
void log_error(const char* message) { os_log_error(bridge_log(), "%{public}s", message); }
void log_error_code(const char* message, long code) {
    os_log_error(bridge_log(), "%{public}s (%ld)", message, code);
}

Core::~Core() {
    // A Core that is dropped while running (the service object was released without stop) ends
    // the same way.
    stop();
}

bool Core::start(const StartParams& params, StartFailure* failure) {
    StartFailure scratch;
    if (!failure) failure = &scratch;
    *failure = StartFailure();

    if (running() || !exit_done_) {
        failure->code = ZYBErrorAlreadyStarted;
        failure->description = "The engine service of this object has already been started.";
        return false;
    }
    if (params.data_dir.empty() || params.user_dir.empty()) {
        failure->code = ZYBErrorDataMissing;
        failure->description = "The data folder or the user data folder is not set.";
        return false;
    }

    const std::string data_dir = with_slash(params.data_dir);
    const std::string user_dir = with_slash(params.user_dir);
    user_dir_ = user_dir;
    data_dir_ = data_dir;
    data_folder_name_ = params.data_folder_name;
    bundle_dir_ = params.bundle_dir;
    fail_apply_ = params.fail_apply_for_testing;
    exit_step_hook_ = params.exit_step_hook;
    trash_ = params.trash_for_testing;
    // The engine keeps these process-wide (data_path.h): the dictionaries, the settings, the
    // caches (<user>/local/) and the logs (<user>/logs/) are all found through them.
    cxxime::set_data_dir(data_dir);
    cxxime::set_user_data_dir(user_dir);
    if (!zhiyi::platform::create_directories(user_dir.substr(0, user_dir.size() - 1))) {
        failure->code = ZYBErrorDataMissing;
        failure->description = "The user data folder cannot be created.";
        failure->os_error = errno;
        return false;
    }
    // What the Windows box lists when the engine does not start.
    const std::vector<std::string> engine_paths = {cxxime::data_path("pinyin.dict.bin"),
                                                   cxxime::data_path("default.json"), data_dir,
                                                   user_dir};
    if (!zhiyi::platform::directory_exists(data_dir.substr(0, data_dir.size() - 1)) ||
        !zhiyi::platform::file_exists(cxxime::data_path("pinyin.dict.bin")) ||
        !zhiyi::platform::file_exists(cxxime::data_path("dictionary_manifest.json"))) {
        failure->code = ZYBErrorDataMissing;
        failure->description = "The dictionaries are not in the data folder.";
        failure->step = ZYBStartStepEngine;
        failure->paths = engine_paths;
        return false;
    }

    // ServerApp::initialize, step by step.
    const std::string dict_path = cxxime::data_path("pinyin.dict.bin");
    std::shared_ptr<const cxxime::Config> initial_config;
    unsigned long config_error = 0;
    ConfigStoreFailure config_failure = ConfigStoreFailure::kNone;
    // The parser reads only a skin's picture headers; here they are decoded (server_app.cc).
    store_.set_skin_image_check(check_skin_images);
    // skin_light / skin_dark follow the system appearance (server_app.cc: Windows' app mode). Read
    // on the writer's thread when it applies settings, and on any thread by appearance_changed.
    const SkinLoader::LightMode light_mode = params.light_mode_for_testing
                                                 ? params.light_mode_for_testing
                                                 : SkinLoader::LightMode(system_appearance_is_light);
    store_.set_skin_light_mode(light_mode);
    if (!store_.initialize(cxxime::data_path("default.json"), cxxime::user_data_path("default.json"),
                           cxxime::data_path("themes.json"), &initial_config, &config_error,
                           &config_failure) ||
        !initial_config) {
        failure->code = ZYBErrorConfigInvalid;
        failure->os_error = static_cast<int>(config_error);
        failure->paths = {cxxime::data_path("default.json"), cxxime::user_data_path("default.json"),
                          cxxime::data_path("themes.json")};
        // config_failure_message of server_app.cc names these.
        switch (config_failure) {
        case ConfigStoreFailure::kUserConfig:
            failure->description = "The user's settings file (default.json) cannot be read or is not valid.";
            failure->step = ZYBStartStepUserConfig;
            break;
        case ConfigStoreFailure::kThemes:
            failure->description = "The themes file (themes.json) cannot be read or is not valid.";
            failure->step = ZYBStartStepThemes;
            break;
        case ConfigStoreFailure::kBaseConfig:
            failure->description = "The package settings (default.json) cannot be read or are not valid.";
            failure->step = ZYBStartStepDefaultConfig;
            break;
        case ConfigStoreFailure::kNone:
        default:
            failure->description = "The package settings (default.json) cannot be read or are not valid.";
            failure->step = ZYBStartStepConfig;
            break;
        }
        cxxime::log_problem("service", failure->description);
        return false;
    }
    if (params.query_deadline_ms >= 0) {
        mgr_.set_query_deadline_ms(static_cast<std::uint32_t>(params.query_deadline_ms));
    }
    // The experience log is one object of the process that keeps the logs folder of its first
    // run: a core started again on another folder (a data folder move) starts a new run of it,
    // in <this user folder>/logs/, as a new process would (mgr_.initialize configures it).
    cxxime::ExperienceLog::instance().begin_new_run();
    // Issue #78: the Profile page's counts, read once; only this process writes the file
    // (server_app.cc). Settings first: load() trims by keep_days and keeps latency buckets only for
    // the same bounds. Read again from this user folder when the core starts on another one.
    cxxime::ProfileStats::instance().configure(*initial_config);
    cxxime::ProfileStats::instance().load(cxxime::user_data_path("profile_stats.json"));
    // 高级模型 and 记忆 are the process' too (server_app.cc): empty again before this run's folder is
    // read. The limits of the notes come from the settings; initialize configures both.
    UniQueue::instance().begin_new_run();
    MemoryWorker::instance().begin_new_run();
    MemoryStore::instance().begin_new_run();
    MemoryStore::instance().configure(*initial_config);
    MemoryStore::instance().load(cxxime::user_data_path("notes.json"));
    if (params.mixed_model_for_testing) mgr_.set_mixed_model(*params.mixed_model_for_testing);
    if (!mgr_.initialize(dict_path, initial_config)) {
        failure->code = ZYBErrorEngineInitFailed;
        failure->description = "A dictionary does not load.";
        failure->step = ZYBStartStepEngine;
        failure->paths = engine_paths;
        cxxime::log_problem("service", failure->description);
        return false;
    }
    exit_done_ = false;
    // Called on the translator's thread. It must not wait for the main thread: the exit sequence
    // joins that thread from there.
    MachineTranslator::instance().set_callback(
        [this](const MachineTranslator::Glosses&, const MachineTranslator::Shown&) { notify_sessions(); });
    background_refresh_ = params.background_refresh;
    logged_laya_not_built_ = false;
    // Issue #95: the built-in model is needed by any of laya.rank, laya.compose and laya.next_words whose
    // scenario has no plugin chosen (laya_needs).
    if (laya_model_needs_log(cxxime::laya_needs(*initial_config).any())) {
        // A build without the context model (-DZHIYI_LAYA=OFF): those settings have no effect.
        log_error("the settings need the context model (laya.rank, laya.compose or laya.next_words), but it is not built");
        logged_laya_not_built_ = true;
    }
    {
        std::lock_guard<std::mutex> lock(mutex_);
        runtime_json_ = runtime_json_of(*initial_config);
        ui_language_ = initial_config->ui_language;
        config_ = initial_config;
    }

    // ServerApp: the model plugins. Before voice input, which asks the host for a voice plugin.
    plugins_ = std::make_unique<cxxime::plugin::Host>(cxxime::plugin::HostOptions::for_user());
    plugins_->set_context_caps(initial_config->context, initial_config->uni.own_model);  // before the settings, for the first request
    plugins_->configure(initial_config->plugins);
    own_model_ = std::make_unique<OwnModel>(*plugins_);
    mgr_.set_plugin_host(plugins_.get());
    mgr_.set_own_model(own_model_.get());  // 混输 with a plugin in the place of 高级模型
    MemoryWorker::instance().set_own_model(own_model_.get());
    MachineTranslator::instance().set_plugin_host(plugins_.get());  // a translate plugin

    // 高级选词 and 高级联想.
    mgr_.set_score_model(params.score_model_for_testing ? *params.score_model_for_testing : queue_model(),
                         initial_config);

    // ServerApp's voice_.start. Before the writer, whose thread gives it the new settings.
    if (params.voice) {
        voice_ = params.voice();
        if (voice_) {
            voice_->start(mgr_, initial_config, plugins_.get());
            voice_started_ = true;
        }
    }

    start_correction(params, initial_config);
    uni_trial_ = std::make_unique<UniTrial>(params.uni_measure_for_testing);
    list_tools_ = std::make_unique<zhiyi::mac::ListTools>(
        [this](const std::string& payload, std::string* response) {
            return WordListService(&mgr_).handle_request(payload, response);
        });

    // The settings writer (ServerApp's config_writer_.start, with the handlers of
    // mac/core/tests/session_test.cc: prepare, write, apply or cancel).
    writer_started_ = writer_.start(
        &store_,
        [this](const std::shared_ptr<const cxxime::Config>& config) {
            // The writer thread. (fail_apply_: tests only, the apply fails.)
            if ((fail_apply_ && fail_apply_()) || !mgr_.apply_config(config)) {
                mgr_.cancel_prepared_config();
                log_error("prepared settings could not be applied");
                return;
            }
            std::string json = runtime_json_of(*config);
            // ServerApp: voice_.update_config. Before config() has them: a voice key read by the
            // new settings meets a service that has them too.
            if (voice_) voice_->update_config(config);
            correction_->update_config(config);
            UniQueue::instance().update_config(*config);
            // New plugin settings: a composition kept across the change asks the newly chosen
            // plugin now, not at the next key.
            plugins_->set_context_caps(config->context, config->uni.own_model);
            if (plugins_->configure(config->plugins)) mgr_.plugins_reconfigured();
            // The aux codes of the methods ticked now, a table for each scheme (server_app.cc).
            aux_codes_.update_config(aux_schemes_in_use(*config));
            {
                std::lock_guard<std::mutex> lock(mutex_);
                runtime_json_ = json;
                ui_language_ = config->ui_language;
                config_ = config;
            }
            if (on_config_changed) on_config_changed(json);
            // ServerApp: control_server_.publish_snapshot(config->to_runtime_json()).
            // (here with the applied skin's look).
            publish_control_snapshot(json);
        },
        [this](const std::shared_ptr<const cxxime::Config>& config, unsigned long* error_code) {
            return mgr_.prepare_config(config, error_code);
        },
        [this]() { mgr_.cancel_prepared_config(); });
    if (!writer_started_) {
        failure->code = ZYBErrorWorkerStartFailed;
        failure->description = "The settings writer did not start.";
        failure->step = ZYBStartStepConfigWriter;
        exit_sequence();
        return false;
    }

    start_plugin_admin();
    // Set before the control server starts: McpService tells the settings program through it.
    input_state_notification_ = params.input_state_notification;
    start_mcp(light_mode);

    // The control server (ServerApp starts it after the writer, before the patch handler). With
    // runs_background_workers and a channel only; a failure is logged and the engine goes on.
    start_control_server(params);

    // The handler only queues (session_manager.h); set while no session exists.
    mgr_.set_config_patch_handler([this](const std::string& merge_patch_json) {
        if (!writer_.enqueue_patch(merge_patch_json)) log_error("settings patch not queued");
    });
    patch_handler_set_ = true;
    // Issue #62 (server_app.cc 1.9.0): an open settings window follows a switched language or
    // method. Once the method's patch is written, the language is saved too (not at the next
    // tick; off the key path, on the writer's thread) and the window told by a distributed
    // notification with no payload. Only while the settings program listens (a subscriber of the
    // control server), as the Windows server asks settings_window_open.
    input_state_hook_ = params.input_state_saved_for_testing;
    mgr_.set_input_switch_handler([this]() {
        if (!control_running() || control_.subscriber_count() == 0) return;
        if (!writer_.run_after_writes([this]() { input_state_switched(); })) {
            log_error("input_state notice not queued");
        }
    });
    mgr_.drop_legacy_initial_state();

    // The WM_SETTINGCHANGE "ImmersiveColorSet" of the Windows server: the system tells every
    // process when the appearance changes. Delivered on this (the main) thread's run loop, which is
    // also where exit_sequence removes it, so none arrives after that.
    appearance_observer_ = [[NSDistributedNotificationCenter defaultCenter]
        addObserverForName:@"AppleInterfaceThemeChangedNotification"
                    object:nil
                     queue:nil
                usingBlock:^(NSNotification*) {
                  appearance_changed();
                }];

    if (params.next_words_source) mgr_.set_next_words_source(params.next_words_source);
    if (background_refresh_) {
        // Called on a worker thread with no lock held: it only decides and queues to the main
        // queue (session_manager.h, RefreshNotifier).
        mgr_.start_background_continuation([this](std::uint32_t session_id) -> std::function<void()> {
            {
                std::lock_guard<std::mutex> lock(mutex_);
                if (notifying_sessions_.count(session_id) == 0) return {};
            }
            auto notify = on_candidates_changed;
            if (!notify) return {};
            return [notify, session_id]() { notify(session_id); };
        });
        continuation_started_ = true;
    }

    if (params.runs_background_workers) {
        const std::string manifest_path = cxxime::dictionary_manifest_path_for_dict(dict_path);
        // The reload is the monitor's thread's work: never the main thread's.
        monitor_started_ = monitor_.start({manifest_path}, [this]() {
            const bool reloaded = mgr_.reload_dictionaries() == cxxime::IPCStatus::OK;
            if (reloaded) {
                notify_sessions();
                // server_app.cc: what the settings program shows as installed is read again.
                control_.republish_snapshot();
                post_input_state_notification();
            }
            return reloaded;
        });
        if (!monitor_started_) log_error("dictionary monitor did not start");

        phrases_.start();  // custom phrases, read again whenever the file changes
        phrases_started_ = true;
        {
            // As ServerApp starts it. The settings in force: the writer may have applied since.
            const std::shared_ptr<const cxxime::Config> current = this->config();
            aux_codes_.start(aux_schemes_in_use(*current));
            aux_codes_started_ = true;
        }
        maintenance_.start();
        maintenance_started_ = true;
        saver_started_ = saver_.start([this](bool force) {
            std::lock_guard<std::mutex> lock(save_mutex_);
            ensure_user_dir();
            if (!mgr_.save_input_state()) log_error("input_state save failed");
            if (!cxxime::ProfileStats::instance().flush(force)) log_error("profile_stats save failed");
            list_tools_->drop_idle();
            return mgr_.save_candidate_preferences(force);
        });
        if (!saver_started_) {
            failure->code = ZYBErrorWorkerStartFailed;
            failure->description = "The save worker did not start.";
            exit_sequence();
            return false;
        }
    }

    running_.store(true, std::memory_order_release);
    return true;
}

void Core::stop() {
    if (exit_done_) return;
    // From here on the sessions answer "invalid session" (they check running()).
    running_.store(false, std::memory_order_release);
    // Sessions first: set_config_patch_handler is cleared only when none is left.
    std::vector<std::uint32_t> remaining;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        remaining.assign(live_sessions_.begin(), live_sessions_.end());
        live_sessions_.clear();
        notifying_sessions_.clear();
    }
    for (std::uint32_t id : remaining) {
        if (correction_) correction_->close(id);
        zhiyi::mac::end_session(mgr_, id, voice());
    }
    exit_sequence();
}

// ServerApp::finalize and prepare_user_data_shutdown, for what this port has: the order of the
// header (ZhiyiBridge.h, -stop). Each step only for what was started.
void Core::exit_sequence() {
    // Not a step: no appearance change may queue settings from here on.
    if (appearance_observer_) {
        [[NSDistributedNotificationCenter defaultCenter] removeObserver:appearance_observer_];
        appearance_observer_ = nil;
    }
    // First: no control request may run while the rest is taken down. stop() waits for the
    // handlers that run; they use the SessionManager and the settings writer, both running still
    // (a backup import or a mutation waits for the writer, which is stopped last).
    exit_step("control", [&] {
        if (mcp_) mcp_->stop();  // a request that reads a plugin's folder gives up
        if (voice_started_) voice_->end_requests();  // one that waits for this thread
        stop_control_server();
    });
    // Model plugins next: every request waiting for one ends at once, so neither voice input, the
    // translator nor a worker joined below waits for a plugin's answer. Not destroyed here.
    exit_step("plugins", [&] {
        // A question on screen is withdrawn, an import under way ends. The writer still runs.
        if (admin_) admin_->stop();
        if (plugins_) plugins_->stop();
        if (own_model_) own_model_->stop();  // 混输, 改错 and 自动记忆 have heard of it then
    });
    // Voice input: what is being recorded or recognized is dropped, the recognizer processes
    // (which read the models in the user data folder) end, and its threads are joined. Not
    // destroyed here: the writer, still running, may give it settings.
    if (voice_started_) {
        exit_step("voice", [&] {
            voice_started_ = false;
            voice_->stop();
        });
    }
    // 改错 asks the queue of 高级模型 and the sessions; its window goes from the screen. Then 自动记忆,
    // which asks the same queue, before the notes it writes.
    exit_step("correction", [&] {
        if (correction_) correction_->stop();
    });
    exit_step("memory", [] {
        MemoryWorker::instance().stop();
        MemoryWorker::instance().set_own_model(nullptr);  // it outlives this core
        MemoryStore::instance().stop();
    });
    // The model server and the thread that asks it: it reads the model in the user data folder
    // (which a data folder move is about to copy) and reports to this core. The callback is
    // cleared first; unload() cuts short what the thread waits for and joins it, so no callback
    // runs after this step. The server also ends by itself if this process is killed
    // (ZHIYI_PARENT_PID, scripts/llama_server_pos).
    exit_step("translator", [] {
        MachineTranslator::instance().set_callback({});
        MachineTranslator::instance().unload();
        MachineTranslator::instance().set_plugin_host(nullptr);  // it outlives this core
    });
    // The server of 高级模型 (its files are in the user data folder too): what waits for an answer gets
    // "cancelled", so that the workers joined next do not wait for the model.
    exit_step("uni", [&] {
        if (uni_trial_) uni_trial_->stop();
        UniQueue::instance().stop();
    });
    exit_step("continuation", [&] {
        mgr_.stop_background_continuation();  // before anything it reports to; idempotent
        continuation_started_ = false;
    });
    exit_step("maintenance", [&] {
        if (maintenance_started_) {
            maintenance_.stop();
            maintenance_started_ = false;
        }
    });
    exit_step("monitor", [&] {
        if (monitor_started_) {
            monitor_.stop();
            monitor_started_ = false;
        }
    });
    exit_step("phrases", [&] {
        if (phrases_started_) {
            phrases_.stop();
            phrases_started_ = false;
        }
    });
    exit_step("aux_codes", [&] {
        if (aux_codes_started_) {
            aux_codes_.stop();  // before a data folder move copies the user's packs
            aux_codes_started_ = false;
        }
    });
    // prepare_user_data_shutdown
    exit_step("english_learning", [&] {
        ensure_user_dir();
        if (!mgr_.close_english_learning()) log_error("english_learning shutdown flush failed");
    });
    exit_step("experience_log", [&] { cxxime::ExperienceLog::instance().flush(); });
    exit_step("candidate_preferences", [&] {
        if (!mgr_.freeze_and_save_candidate_preferences()) {
            log_error("candidate_preference shutdown flush failed");
        }
    });
    exit_step("saver", [&] {
        if (saver_started_) {
            saver_.stop();  // one more forced save on its thread, then it ends
            saver_started_ = false;
        }
    });
    exit_step("input_state", [&] {
        if (!mgr_.save_input_state()) log_error("input_state shutdown save failed");
    });
    exit_step("profile_stats", [&] {
        if (!cxxime::ProfileStats::instance().flush(true)) {
            log_error("profile_stats shutdown save failed");
        }
    });
    exit_step("patch_handler", [&] {
        if (patch_handler_set_) {
            mgr_.set_config_patch_handler({});
            mgr_.set_input_switch_handler({});
            patch_handler_set_ = false;
        }
    });
    exit_step("writer", [&] {
        if (writer_started_) {
            writer_.stop();  // drains what is queued
            writer_started_ = false;
        }
    });
    exit_done_ = true;
}

// The writer's thread, after a language or method switch was written (the input switch handler).
void Core::input_state_switched() {
    {
        std::lock_guard<std::mutex> lock(save_mutex_);
        ensure_user_dir();
        if (!mgr_.save_input_state()) log_error("input_state save failed");
    }
    post_input_state_notification();
    if (input_state_hook_) input_state_hook_();
}

void Core::post_input_state_notification() {
    if (input_state_notification_.empty()) return;
    // No payload: the settings program reads input_state.json and the settings again.
    [[NSDistributedNotificationCenter defaultCenter]
        postNotificationName:ns_from_utf8(input_state_notification_)
                      object:nil
                    userInfo:nil
          deliverImmediately:YES];
}

// One step of the exit sequence; a test sees its name as it begins (StartParams::exit_step_hook).
// The name and the work are one statement, so they cannot be reordered apart.
void Core::exit_step(const char* name, const std::function<void()>& step) {
    if (exit_step_hook_) exit_step_hook_(name);
    step();
}

std::uint32_t Core::create_session(std::uint64_t capabilities, const std::string& application) {
    if (!running()) return 0;
    const zhiyi::mac::SessionStart start = zhiyi::mac::start_session(
        mgr_, usable_capabilities(capabilities, background_refresh_, voice() != nullptr),
        zhiyi::mac::application_key(application));
    if (start.session_id == 0 || start.status != cxxime::IPCStatus::OK) {
        if (start.session_id != 0) zhiyi::mac::end_session(mgr_, start.session_id, voice());
        return 0;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    live_sessions_.insert(start.session_id);
    return start.session_id;
}

void Core::end_session(std::uint32_t session_id) {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (live_sessions_.erase(session_id) == 0) return;  // ended already, or stop did it
        notifying_sessions_.erase(session_id);
    }
    if (correction_) correction_->close(session_id);
    zhiyi::mac::end_session(mgr_, session_id, voice());
}

std::shared_ptr<const cxxime::Config> Core::config() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return config_;
}

bool Core::session_alive(std::uint32_t session_id) {
    if (!running()) return false;
    std::lock_guard<std::mutex> lock(mutex_);
    return live_sessions_.count(session_id) != 0;
}

void Core::set_session_notifies(std::uint32_t session_id, bool notifies) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (notifies && live_sessions_.count(session_id) != 0) {
        notifying_sessions_.insert(session_id);
    } else {
        notifying_sessions_.erase(session_id);
    }
}

bool Core::enqueue_patch(const std::string& merge_patch_json) {
    if (!running()) return false;
    // The writer would only find out on its own thread: refuse what is not a JSON object here.
    const nlohmann::json patch = nlohmann::json::parse(merge_patch_json, nullptr, false);
    if (!patch.is_object()) return false;
    return writer_.enqueue_patch(merge_patch_json);
}

void Core::appearance_changed() {
    if (!running() || !store_.skin_mode_outdated()) return;
    // An empty patch: the writer reads the settings again, and the skin loader takes the other
    // skin (configDidChange follows).
    if (!writer_.enqueue_patch("{}")) log_error("appearance change not queued");
}

std::string Core::runtime_json() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return runtime_json_;
}

std::string Core::ui_language() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return ui_language_;
}

void Core::ensure_user_dir() {
    if (user_dir_.size() < 2) return;
    const std::string path = user_dir_.substr(0, user_dir_.size() - 1);
    if (zhiyi::platform::directory_exists(path)) return;
    if (!zhiyi::platform::create_directories(path)) {
        log_error_code("the user data folder is gone and cannot be made again", errno);
    } else {
        log_info("the user data folder was made again");
    }
}

void Core::notify_sessions() {
    auto notify = on_candidates_changed;
    if (!notify) return;
    std::vector<std::uint32_t> ids;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        ids.assign(notifying_sessions_.begin(), notifying_sessions_.end());
    }
    for (std::uint32_t id : ids) notify(id);
}

bool Core::save_tick() {
    if (!running()) return false;
    std::lock_guard<std::mutex> lock(save_mutex_);
    ensure_user_dir();
    const bool state = mgr_.save_input_state();
    const bool profile = cxxime::ProfileStats::instance().flush(false);
    list_tools_->drop_idle();
    const bool preferences = mgr_.save_candidate_preferences(false);
    return state && profile && preferences;
}

}  // namespace zyb
