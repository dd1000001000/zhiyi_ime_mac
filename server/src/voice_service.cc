// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#include "voice_service.h"

#ifdef _WIN32
#include <windows.h>
#endif

#include <algorithm>
#include <optional>
#include <utility>

#ifdef _WIN32
#include <cxxime/gpu_adapters.h>
#else
#include <zhiyi/unicode.h>
#endif
#ifdef ZHIYI_VOICE_REMOTE
#include "zy_voice_remote.h"
#endif
#include <cxxime/ipc_protocol.h>
#include <cxxime/logging.h>
#include <cxxime/punctuation.h>
#include <cxxime/voice_files.h>

namespace {

// The text waits this long for its client; then the session's keys are freed anyway.
constexpr auto kDoneTimeout = std::chrono::seconds(5);
// The model leaves memory after this long unused.
constexpr auto kModelIdle = std::chrono::minutes(10);

VoiceOverlay::Message message_for(VoiceRecorder::Error error) {
    switch (error) {
    case VoiceRecorder::Error::kNoDevice:
        return VoiceOverlay::Message::kNoMicrophone;
    case VoiceRecorder::Error::kDenied:
        return VoiceOverlay::Message::kMicrophoneDenied;
    default:
        return VoiceOverlay::Message::kMicrophoneFailed;
    }
}

// Full-width punctuation the model writes, as typed in English punctuation mode.
const std::pair<const char*, const char*> kAsciiPunctuation[] = {
    {"\xEF\xBC\x8C", ", "},  // ，
    {"\xE3\x80\x82", ". "},  // 。
    {"\xEF\xBC\x9F", "? "},  // ？
    {"\xEF\xBC\x81", "! "},  // ！
    {"\xEF\xBC\x9A", ": "},  // ：
    {"\xEF\xBC\x9B", "; "},  // ；
    {"\xE3\x80\x81", ", "},  // 、
};

// A change of the bar that goes with a change of state just made under `lock`. macOS makes it
// before letting go, so that a key or a cancel on the main thread cannot come in between and have
// its own bar hidden or covered by this one. Windows lets go first.
template <typename Show>
void show_with_change(std::unique_lock<std::mutex>& lock, Show show) {
#ifdef _WIN32
    lock.unlock();
#else
    (void)lock;
#endif
    show();
}

}  // namespace

VoiceService::VoiceService() = default;

VoiceService::~VoiceService() { stop(); }

bool VoiceService::start(Sessions sessions, const std::shared_ptr<const cxxime::Config>& config) {
    sessions_ = std::move(sessions);
    update_config(config);
    // The stop button: as the owner's voice key.
    const bool overlay = overlay_.start([this] {
        uint32_t owner = 0;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            owner = owner_;
        }
        if (owner) toggle(owner);
    });
    stopping_ = false;
    worker_ = std::thread(&VoiceService::run, this);
    return overlay;
}

void VoiceService::stop() {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (!worker_.joinable()) return;
        stopping_ = true;
        ++generation_;
    }
    close_microphone();
    wake_.notify_all();
    worker_.join();
    overlay_.stop();
}

void VoiceService::update_config(const std::shared_ptr<const cxxime::Config>& config) {
    if (!config) return;
    overlay_.update_config(config);
    std::lock_guard<std::mutex> lock(mutex_);
    config_ = config;
}

void VoiceService::post(std::function<void()> task) {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        tasks_.push_back(std::move(task));
    }
    wake_.notify_all();
}

void VoiceService::run() {
    for (;;) {
        std::function<void()> task;
        uint32_t expired = 0;
        bool unload = false;
        {
            std::unique_lock<std::mutex> lock(mutex_);
            wake_.wait_for(lock, std::chrono::seconds(1), [&] { return stopping_ || !tasks_.empty(); });
            if (stopping_) break;
            if (!tasks_.empty()) {
                task = std::move(tasks_.front());
                tasks_.pop_front();
            }
            const auto now = std::chrono::steady_clock::now();
            if (phase_ == Phase::kDone && now - done_at_ > kDoneTimeout) {
                CXXIME_LOG(L"%s", L"voice: the client did not take the text");
                expired = drop_locked();
            }
            unload = phase_ == Phase::kIdle && (recognizer_ || qwen_) && now - last_used_ > kModelIdle;
        }
        if (expired) {
#ifdef _WIN32
            release_capture(expired);
#else
            // The keys only: finish_recording() stopped the recorder before there was a text.
            // release_capture() would also queue a stop, and after a voice key pressed since the
            // unlock above that stop would end the new recording.
            if (sessions_.set_capture) sessions_.set_capture(expired, false);
#endif
        }
        if (unload) {
            recognizer_.reset();
            qwen_.reset();
            recognizer_model_.clear();
            CXXIME_LOG(L"%s", L"voice: model unloaded (unused)");
        }
        if (task) task();
    }
    bool heard = false;
    recorder_.stop(&heard);
}

uint32_t VoiceService::drop_locked() {
    const uint32_t owner = owner_;
    phase_ = Phase::kIdle;
    owner_ = 0;
    text_.clear();
    commit_ = false;
    ++generation_;
    return owner;
}

void VoiceService::release_capture(uint32_t id) {
    close_microphone();
    if (id && sessions_.set_capture) sessions_.set_capture(id, false);
    // The recording (if any) ends on the worker.
    post([this] {
        bool heard = false;
        if (recorder_.recording()) recorder_.stop(&heard);
    });
}

bool VoiceService::finish_locked(uint32_t id) {
    if (owner_ != id || phase_ != Phase::kListening) return false;
    phase_ = Phase::kRecognizing;
    const uint64_t generation = generation_;
    overlay_.show_recognizing();
    tasks_.push_back([this, generation] { finish_recording(generation); });
    wake_.notify_all();
    return true;
}

void VoiceService::finish(uint32_t id) {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (!finish_locked(id)) return;
    }
    close_microphone();
}

void VoiceService::finish_after_pause(uint64_t generation) {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (generation != generation_ || phase_ != Phase::kListening) return;
        if (!finish_locked(owner_)) return;
        commit_ = true;
    }
    close_microphone();
}

void VoiceService::toggle(uint32_t id) {
    std::shared_ptr<const cxxime::Config> config;
    uint32_t dropped = 0;
    uint64_t generation = 0;
    bool finished = false;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        finished = finish_locked(id);
        if (!finished) {
            if (owner_ == id && phase_ == Phase::kRecognizing) return;
            if (phase_ != Phase::kIdle) {
                dropped = drop_locked();
#ifndef _WIN32
                overlay_.hide();
#endif
            }
            config = config_;
        }
    }
    if (finished) {
        close_microphone();
        return;
    }
    if (dropped) release_capture(dropped);
    // Can it start?
    std::optional<VoiceOverlay::Message> refused;
    if (!config || !config->voice_enable) {
        refused = VoiceOverlay::Message::kDisabled;
    } else if (!sessions_.capabilities ||
               (sessions_.capabilities(id) & cxxime::kClientCapabilityVoiceInput) == 0) {
        refused = VoiceOverlay::Message::kRestartProgram;
    } else if (!cxxime::voice::find_installed(cxxime::voice::parse_voice_model(config->voice_model), nullptr)) {
        refused = VoiceOverlay::Message::kNoModel;
    }
    if (refused) {
        overlay_.show_message(*refused);
        return;
    }
#ifndef _WIN32
    if (sessions_.admit) {
        const int32_t notice = sessions_.admit(id);
        if (notice >= 0) {
            overlay_.show_notice(notice);
            return;
        }
    }
#endif
    if (!sessions_.set_capture || !sessions_.set_capture(id, true)) return;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        phase_ = Phase::kListening;
        owner_ = id;
        text_.clear();
        commit_ = false;
        generation = ++generation_;
#ifdef _WIN32
        overlay_.show_listening();
#else
        // Not "listening" yet, and nothing of before: begin_recording() shows it once sound arrives.
        overlay_.hide();
#endif
#ifdef ZHIYI_VOICE_REMOTE
        // What the worker thread is loading or recognizing now is for a recording that was given
        // up. It is ended, so that the new one's microphone opens at once.
        cxxime::voice::remote::abort_requests();
#endif
        tasks_.push_back([this, generation] { begin_recording(generation); });
    }
    wake_.notify_all();
}

void VoiceService::cancel(uint32_t id) {
    uint32_t dropped = 0;
    {
        std::unique_lock<std::mutex> lock(mutex_);
        if (!id || owner_ != id || phase_ == Phase::kIdle) return;
        dropped = drop_locked();
        show_with_change(lock, [this] { overlay_.hide(); });
    }
    release_capture(dropped);
}

void VoiceService::focus_in(uint32_t id) {
    uint32_t owner = 0;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        owner = owner_;
    }
    if (owner && owner != id) cancel(owner);
}

void VoiceService::focus_out(uint32_t id) { cancel(id); }

void VoiceService::session_ended(uint32_t id) { cancel(id); }

uint32_t VoiceService::state(uint32_t id) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (owner_ != id) return cxxime::kVoiceIdle;
    switch (phase_) {
    case Phase::kListening:
        return cxxime::kVoiceListening;
    case Phase::kRecognizing:
        return cxxime::kVoiceRecognizing;
    case Phase::kDone:
        return cxxime::kVoiceDone;
    default:
        return cxxime::kVoiceIdle;
    }
}

uint32_t VoiceService::take_status(uint32_t id, std::string* text) {
    text->clear();
    uint32_t done = 0;
    bool commit = false;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (owner_ != id || phase_ != Phase::kDone) {
            return owner_ != id                      ? cxxime::kVoiceIdle
                   : phase_ == Phase::kListening     ? cxxime::kVoiceListening
                   : phase_ == Phase::kRecognizing   ? cxxime::kVoiceRecognizing
                                                     : cxxime::kVoiceIdle;
        }
        *text = std::move(text_);
        commit = commit_;
        done = drop_locked();
    }
    if (done && sessions_.set_capture) sessions_.set_capture(done, false);
    if (commit && sessions_.capabilities &&
        (sessions_.capabilities(id) & cxxime::kClientCapabilityVoiceKey) != 0) {
        return cxxime::kVoiceDoneCommit;
    }
    return cxxime::kVoiceDone;
}

#ifndef _WIN32
uint32_t VoiceService::active_session() {
    std::lock_guard<std::mutex> lock(mutex_);
    return phase_ == Phase::kIdle ? 0 : owner_;
}

void VoiceService::show_notice(int32_t message) { overlay_.show_notice(message); }

void VoiceService::set_anchor(double x, double y, double width, double height, int32_t window_level) {
    overlay_.set_anchor(x, y, width, height, window_level);
}
#endif

cxxime::voice::VoiceModel VoiceService::model_kind() {
    std::lock_guard<std::mutex> lock(mutex_);
    return cxxime::voice::parse_voice_model(config_ ? config_->voice_model : std::string());
}

bool VoiceService::ensure_detector(std::string* error) {
    cxxime::voice::InstalledModel installed;
    if (!cxxime::voice::find_installed(model_kind(), &installed)) {
        if (error) *error = "model not installed";
        return false;
    }
    if (detector_.loaded() && detector_model_ == installed.vad) return true;
    if (!detector_.load(installed.vad, error)) return false;
    detector_model_ = installed.vad;
    return true;
}

bool VoiceService::ensure_recognizer(std::string* error) {
    const cxxime::voice::VoiceModel kind = model_kind();
    cxxime::voice::InstalledModel installed;
    if (!cxxime::voice::find_installed(kind, &installed)) {
        if (error) *error = "model not installed";
        return false;
    }
    std::string device;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (config_) device = config_->voice_device;
    }
    last_used_ = std::chrono::steady_clock::now();
    if (kind == cxxime::voice::VoiceModel::kQwen) {
        // The CPU only (its 4-bit weights have no DirectML kernels).
        if (qwen_ && recognizer_model_ == installed.model) return true;
        recognizer_.reset();
        qwen_.reset();
        auto qwen = std::make_unique<cxxime::voice::QwenRecognizer>();
        const auto start = std::chrono::steady_clock::now();
        if (!qwen->load({installed.model, installed.decoder, installed.tokens, installed.mel, installed.config},
                        cxxime::voice::cpu_threads(), error)) {
            return false;
        }
        CXXIME_LOG(L"voice: Qwen3-ASR loaded in %lld ms",
                   static_cast<long long>(std::chrono::duration_cast<std::chrono::milliseconds>(
                                              std::chrono::steady_clock::now() - start)
                                              .count()));
        qwen_ = std::move(qwen);
        recognizer_model_ = installed.model;
        streamed_generation_ = 0;
        return true;
    }
    qwen_.reset();
    if (recognizer_ && recognizer_model_ == installed.model && recognizer_device_ == device) return true;
    recognizer_.reset();
    auto recognizer = std::make_unique<cxxime::voice::SpeechRecognizer>();
    const auto start = std::chrono::steady_clock::now();
    bool loaded = false;
#ifdef _WIN32  // macOS has no graphics card support (a settings file from Windows can name one)
    if (!device.empty()) {
        // The card chosen in Settings, whatever voice.min_gpu_memory_mb is now.
        const std::vector<cxxime::GpuAdapter> adapters = cxxime::list_gpu_adapters(0);
        const cxxime::GpuAdapter* adapter = cxxime::find_gpu_adapter(adapters, device);
        std::string gpu_error = "graphics card not found";
        loaded = adapter && recognizer->load(installed.model, installed.tokens,
                                             static_cast<int>(adapter->index), 0, &gpu_error);
        if (!loaded) {
            CXXIME_LOG(L"voice: graphics card %S failed (%S), using the CPU", device.c_str(),
                       gpu_error.c_str());
        }
    }
#endif
    if (!loaded) {
        loaded = recognizer->load(installed.model, installed.tokens, -1, cxxime::voice::cpu_threads(),
                                  error);
    }
    if (!loaded) return false;
    CXXIME_LOG(L"voice: model loaded in %lld ms",
               static_cast<long long>(std::chrono::duration_cast<std::chrono::milliseconds>(
                                          std::chrono::steady_clock::now() - start)
                                          .count()));
    recognizer_ = std::move(recognizer);
    recognizer_model_ = installed.model;
    recognizer_device_ = device;
    return true;
}

void VoiceService::begin_recording(uint64_t generation) {
    int max_seconds = 60;
    int auto_stop_ms = 0;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (generation != generation_) return;
#ifdef ZHIYI_VOICE_REMOTE
        // Takes back toggle()'s abort -- with the check above, so never that of a newer
        // recording, and also when this one has already been finished -- and limits how often a
        // lost recognizer process is replaced (zy_voice_remote.h).
        cxxime::voice::remote::begin_recording();
#endif
        if (phase_ != Phase::kListening) return;
        if (config_) {
            max_seconds = config_->voice_max_seconds;
            // Only pressed to start and to stop: held, the key's release ends it.
            if (config_->voice_key_mode != "hold") auto_stop_ms = config_->voice_auto_stop_ms;
        }
    }
    std::string error;
    if (!ensure_detector(&error)) {
        CXXIME_LOG(L"voice: speech detector failed: %S", error.c_str());
        recording_failed(generation, VoiceRecorder::Error::kFailed);
        return;
    }
    VoiceRecorder::Listener listener;
    const bool streaming = model_kind() == cxxime::voice::VoiceModel::kQwen;
    step_pending_ = false;
    // voice.auto_stop_ms without speech ends it (before any speech, at least kQuietBeforeSpeech:
    // time to begin).
    static constexpr std::chrono::milliseconds kQuietBeforeSpeech{5000};
    using Clock = std::chrono::steady_clock;
    // The text while speaking: a step once someone has spoken, the next as soon as the last is
    // done and kStepWindows more windows (0.5 s) were recorded.
    static constexpr int kStepWindows = cxxime::voice::kSampleRate / 2 / static_cast<int>(cxxime::voice::kVadWindow);
    listener.level = [this, generation, auto_stop_ms, streaming, started = Clock::now(),
                      last_speech = Clock::time_point{}, ended = false, windows = 0, stepped = 0,
                      spoke = false](float level, bool speaking) mutable {
        overlay_.add_level(level, speaking);
        spoke = spoke || speaking;
        ++windows;
        if (streaming && spoke && windows - stepped >= kStepWindows && !step_pending_.exchange(true)) {
            stepped = windows;
            post([this, generation] { stream_step(generation); });
        }
        if (auto_stop_ms <= 0 || ended) return;
        const auto now = Clock::now();
        if (speaking) last_speech = now;
        const bool heard = last_speech != Clock::time_point{};
        const auto quiet = (std::max)(std::chrono::milliseconds(auto_stop_ms),
                                      heard ? std::chrono::milliseconds(0) : kQuietBeforeSpeech);
        if (now - (heard ? last_speech : started) < quiet) return;
        ended = true;
        finish_after_pause(generation);
    };
#ifdef _WIN32
    listener.error = [this, generation](VoiceRecorder::Error e) {
        post([this, generation, e] { recording_failed(generation, e); });
    };
    listener.limit = [this, generation] {
        // As the voice key: what was recorded is recognized.
        uint32_t owner = 0;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (generation == generation_ && phase_ == Phase::kListening) owner = owner_;
        }
        if (owner) toggle(owner);
    };
#else
    // Here on the recorder's thread, not queued for the worker, which may be loading the model or
    // recognizing for a long time: the bar stops saying "listening" now, and whether the user had
    // finished is asked as of the failure.
    listener.error = [this, generation](VoiceRecorder::Error e) { recording_failed(generation, e); };
    // As the voice key, but from the recorder's thread: never toggle(), which may start a
    // recording and asks the sessions what only the main thread may.
    listener.limit = [this, generation] {
        std::lock_guard<std::mutex> lock(mutex_);
        if (generation == generation_ && phase_ == Phase::kListening) finish_locked(owner_);
    };
    listener.wanted = [this, generation] {
        std::lock_guard<std::mutex> lock(mutex_);
        return generation == generation_ && phase_ == Phase::kListening;
    };
    // The microphone is open and heard from: only now does the bar say so.
    listener.capturing = [this, generation] {
        std::lock_guard<std::mutex> lock(mutex_);
        if (generation == generation_ && phase_ == Phase::kListening) overlay_.show_listening();
    };
#endif
    recorder_.start(&detector_, max_seconds, std::move(listener));
    // The model, while the user speaks (the first time takes about a second).
    if (!ensure_recognizer(&error)) CXXIME_LOG(L"voice: model failed to load: %S", error.c_str());
}

void VoiceService::stream_step(uint64_t generation) {
    uint32_t owner = 0;
    std::string language = "auto";
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (generation != generation_ || phase_ != Phase::kListening) {
            step_pending_ = false;
            return;
        }
        owner = owner_;
        if (config_) language = config_->voice_language;
    }
    std::string error;
    if (!ensure_recognizer(&error) || !qwen_) {
        step_pending_ = false;
        return;
    }
    if (streamed_generation_ != generation) {
        qwen_->start(cxxime::voice::parse_language(language));
        streamed_generation_ = generation;
    }
    const std::vector<float> samples = recorder_.snapshot();
    std::string text;
    const auto start = std::chrono::steady_clock::now();
    const bool ok = qwen_->partial(samples.data(), samples.size(), &text, &error);
    last_used_ = std::chrono::steady_clock::now();
    step_pending_ = false;
    if (!ok) {
        CXXIME_LOG(L"voice: text while speaking failed: %S", error.c_str());
#ifdef ZHIYI_VOICE_REMOTE
        forget_if_given_up(generation);
#endif
        return;
    }
    CXXIME_LOG(L"voice: %.1f s so far recognized in %lld ms", samples.size() / 16000.0,
               static_cast<long long>(
                   std::chrono::duration_cast<std::chrono::milliseconds>(last_used_ - start).count()));
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (generation != generation_ || phase_ != Phase::kListening) return;
    }
    text = tidy(std::move(text), owner);
#ifdef _WIN32
    const int length = MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), nullptr, 0);
    std::wstring wide(static_cast<std::size_t>((std::max)(0, length)), L'\0');
    if (length > 0) MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), wide.data(), length);
#else
    const std::wstring wide = zhiyi::platform::utf8_to_wide(text);
#endif
#ifndef _WIN32
    // Asked again, and kept until the bar has it: this text is not for another recording's.
    std::lock_guard<std::mutex> lock(mutex_);
    if (generation != generation_ || phase_ != Phase::kListening) return;
#endif
    overlay_.show_partial(wide);
}

#ifdef ZHIYI_VOICE_REMOTE
void VoiceService::forget_if_given_up(uint64_t generation) {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (generation == generation_) return;
    }
    // Only refused, not ended: the process and its model are still there.
    if (cxxime::voice::remote::has_worker()) return;
    recognizer_.reset();
    qwen_.reset();
    recognizer_model_.clear();
}
#endif

void VoiceService::recording_failed(uint64_t generation, VoiceRecorder::Error error) {
#ifndef _WIN32
    // Before the lock: the recorder's own lock comes first (its listeners take this one).
    const bool recorded = recorder_.has_samples();
#endif
    uint32_t dropped = 0;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (generation != generation_) return;
#ifndef _WIN32
        // The user finished before the failure was known here: what the device gave until then is
        // recognized.
        if (phase_ == Phase::kDone || (phase_ == Phase::kRecognizing && recorded)) return;
#endif
        dropped = drop_locked();
#ifndef _WIN32
        overlay_.show_message(message_for(error));
        // The recorder is stopped by the worker (this may be the recorder's own thread). Queued
        // before the lock is let go, so ahead of the start of any later recording.
        tasks_.push_back([this] {
            bool heard = false;
            recorder_.stop(&heard);
        });
#endif
    }
#ifdef _WIN32
    bool heard = false;
    recorder_.stop(&heard);
    overlay_.show_message(message_for(error));
#else
    wake_.notify_all();
#endif
    if (dropped && sessions_.set_capture) sessions_.set_capture(dropped, false);
}

void VoiceService::finish_recording(uint64_t generation) {
    bool heard = false;
#ifndef _WIN32
    // A recording finished before the worker got to its start never started the recorder: what
    // stalled() says then is about the one before.
    const bool recorded = recorder_.recording();
#endif
    std::vector<float> samples = recorder_.stop(&heard);
    uint32_t owner = 0;
    std::string language = "auto";
    bool itn = true;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (generation != generation_ || phase_ != Phase::kRecognizing) return;
        owner = owner_;
        if (config_) {
            language = config_->voice_language;
            itn = config_->voice_itn;
        }
    }
    auto end = [&](VoiceOverlay::Message message) {
        uint32_t dropped = 0;
        {
            std::unique_lock<std::mutex> lock(mutex_);
            if (generation != generation_) return;
            dropped = drop_locked();
            show_with_change(lock, [&] { overlay_.show_message(message); });
        }
        if (dropped && sessions_.set_capture) sessions_.set_capture(dropped, false);
    };
#ifndef _WIN32
    // The source stopped without saying so, and the recording was ended before the recorder's
    // watchdog: as the watchdog would have, rather than text with its end missing.
    if (recorded && recorder_.stalled()) {
        end(VoiceOverlay::Message::kMicrophoneFailed);
        return;
    }
#endif
    if (!heard) {
        end(VoiceOverlay::Message::kNoSpeech);
        return;
    }
    std::string error;
    std::string text;
    const auto start = std::chrono::steady_clock::now();
    const cxxime::voice::Language spoken = cxxime::voice::parse_language(language);
    // Qwen after text while speaking: what those steps computed is reused.
    const bool streamed = qwen_ && streamed_generation_ == generation;
    if (!ensure_recognizer(&error) ||
        !(qwen_ ? (streamed ? qwen_->finish(samples.data(), samples.size(), &text, &error)
                            : qwen_->transcribe(samples.data(), samples.size(), spoken, &text, &error))
                : recognizer_->transcribe(samples.data(), samples.size(), spoken, itn, &text, &error))) {
        CXXIME_LOG(L"voice: recognition failed: %S", error.c_str());
#ifdef ZHIYI_VOICE_REMOTE
        forget_if_given_up(generation);  // before end(), which ends the generation itself
#endif
        end(VoiceOverlay::Message::kFailed);
        return;
    }
    last_used_ = std::chrono::steady_clock::now();
    CXXIME_LOG(L"voice: %.1f s recognized in %lld ms", samples.size() / 16000.0,
               static_cast<long long>(std::chrono::duration_cast<std::chrono::milliseconds>(
                                          last_used_ - start)
                                          .count()));
    text = tidy(std::move(text), owner);
    if (text.empty()) {
        end(VoiceOverlay::Message::kNoText);
        return;
    }
    std::unique_lock<std::mutex> lock(mutex_);
    if (generation != generation_) return;
    phase_ = Phase::kDone;
    text_ = std::move(text);
    done_at_ = std::chrono::steady_clock::now();
    show_with_change(lock, [this] { overlay_.hide(); });
}

std::string VoiceService::tidy(std::string text, uint32_t owner) {
    const Sessions::Punctuation punctuation =
        sessions_.punctuation ? sessions_.punctuation(owner) : Sessions::Punctuation{};
    if (punctuation.chinese && punctuation.table) {
        // Each mark as its key types it, Settings' custom punctuation included (issue #43).
        text = cxxime::voice_punctuation(text, *punctuation.table, punctuation.full_shape);
    } else if (!punctuation.chinese) {
        for (const auto& [full, ascii] : kAsciiPunctuation) {
            for (std::size_t at = text.find(full); at != std::string::npos; at = text.find(full, at)) {
                text.replace(at, std::char_traits<char>::length(full), ascii);
            }
        }
        // No double spaces, none at the end.
        for (std::size_t at = text.find("  "); at != std::string::npos; at = text.find("  ", at)) {
            text.erase(at, 1);
        }
        while (!text.empty() && text.back() == ' ') text.pop_back();
    }
    // Room in the answer (cut at a character boundary).
    if (text.size() >= cxxime::kVoiceTextCapacity) {
        std::size_t cut = cxxime::kVoiceTextCapacity - 1;
        while (cut > 0 && (static_cast<unsigned char>(text[cut]) & 0xC0) == 0x80) --cut;
        text.resize(cut);
    }
    return text;
}
