// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Voice input (docs/voice-input.md), one recording at a time for the session whose voice key
// started it:
//
//   idle --voice key--> listening --voice key / stop button / longest length--> recognizing
//        --> done (the client takes the text: VOICE_STATUS) --> idle
//
// While listening and recognizing the session's keys do not reach the input box
// (Engine::set_voice_capture). Esc, the client's VOICE_CANCEL, another session getting the focus
// or the session ending drop it. A recording without speech (the VAD heard nothing) or without
// text shows a message and ends. The model is loaded on first use and unloaded after a while
// unused; recording, loading and recognizing run on threads of their own, never on the IPC
// thread.
//
// voice.model picks the recognizer (voice_files.h). With Qwen3-ASR (qwen_asr.h) the recording so
// far is recognized again while listening, one step at a time on the worker: the next as soon as
// the last is done and 0.5 s more was recorded (about every 0.3 s for a sentence of 10 s), and the
// text goes to the bar (VoiceOverlay::show_partial); when recording ends the whole recording is
// recognized once more for the text that goes in.
//
// On macOS the service runs in the input method (mac/voice/include/zy_voice_hooks.h): recognition is in
// a child process, and the microphone is closed at once when a recording ends or is dropped, also
// while the worker thread is loading the model or recognizing. A new recording ends what the
// worker still does for an old one, so that its microphone opens at once, and the bar says
// "listening" only when sound arrives. A microphone that fails or goes quiet ends the recording
// with its message at once, without the worker.
#ifndef CXXIME_SERVER_VOICE_SERVICE_H_
#define CXXIME_SERVER_VOICE_SERVICE_H_

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>

#include <cxxime/config.h>
#include <cxxime/punct_types.h>
#include <cxxime/qwen_asr.h>
#include <cxxime/voice_files.h>
#include <cxxime/voice_recognizer.h>

#include "voice_overlay.h"
#include "voice_recorder.h"

class VoiceService {
public:
    // What the service needs of the sessions.
    struct Sessions {
        std::function<bool(uint32_t id, bool capturing)> set_capture;
        std::function<uint64_t(uint32_t id)> capabilities;
        // What the session's punctuation types (else the text's punctuation is made ASCII).
        struct Punctuation {
            bool chinese = true;      // Chinese punctuation on
            bool full_shape = false;
            std::shared_ptr<const cxxime::PunctMapping> table;  // with the custom punctuation
        };
        std::function<Punctuation(uint32_t id)> punctuation;
#ifndef _WIN32
        // Asked by toggle() when a recording could start: -1 to record, else the
        // ZY_VOICE_MESSAGE_* shown instead (secure input, the microphone permission).
        std::function<int32_t(uint32_t id)> admit;
#endif
    };

    VoiceService();
    ~VoiceService();

    bool start(Sessions sessions, const std::shared_ptr<const cxxime::Config>& config);
    void stop();
    void update_config(const std::shared_ptr<const cxxime::Config>& config);

    // The voice key of session `id`: starts recording, or ends it.
    void toggle(uint32_t id);
    // The end of a long press of the voice key: session `id`'s recording ends and is recognized.
    void finish(uint32_t id);
    // Esc while recording, or the client's VOICE_CANCEL.
    void cancel(uint32_t id);
    void focus_in(uint32_t id);   // another session's recording is dropped
    void focus_out(uint32_t id);  // this session's is
    void session_ended(uint32_t id);

    // kVoice* (ipc_protocol.h) for session `id`.
    uint32_t state(uint32_t id);
    // VOICE_STATUS: as state(), and when done the text, once (the session's keys are then free).
    uint32_t take_status(uint32_t id, std::string* text);

#ifndef _WIN32
    // The session whose recording or text there is now; 0 none.
    uint32_t active_session();
    // The voice bar (VoiceOverlay::show_notice, set_anchor).
    void show_notice(int32_t message);
    void set_anchor(double x, double y, double width, double height, int32_t window_level);
#endif

private:
    enum class Phase { kIdle, kListening, kRecognizing, kDone };

    void post(std::function<void()> task);
    void run();
    // Drops the recording of the owner (mutex_ held); returns the session to free.
    uint32_t drop_locked();
    // Recording of session `id` ends and is recognized (mutex_ held); false when it is not
    // recording.
    bool finish_locked(uint32_t id);
    // Recording ended: macOS closes the microphone now (mutex_ not held). Windows: nothing, the
    // worker stops the recorder.
    void close_microphone() {
#ifndef _WIN32
        recorder_.halt();
#endif
    }
    // A pause of voice.auto_stop_ms ended recording `generation`: recognized, and the text goes
    // in at once.
    void finish_after_pause(uint64_t generation);
    void release_capture(uint32_t id);
    void begin_recording(uint64_t generation);
    void finish_recording(uint64_t generation);
    // The microphone's failure. On the worker; macOS: also on the recorder's thread.
    void recording_failed(uint64_t generation, VoiceRecorder::Error error);
#ifdef ZHIYI_VOICE_REMOTE
    // A request for recording `generation` failed and that recording is no more: perhaps toggle()
    // ended it, and the recognizer process with it. The next recording then loads the model anew
    // while the user speaks, not when its text is wanted. A process that is still there is kept.
    // On the worker.
    void forget_if_given_up(uint64_t generation);
#endif
    bool ensure_detector(std::string* error);
    bool ensure_recognizer(std::string* error);
    // The text while speaking, on the worker (Qwen only).
    void stream_step(uint64_t generation);
    cxxime::voice::VoiceModel model_kind();
    std::string tidy(std::string text, uint32_t owner);

    Sessions sessions_;
    VoiceOverlay overlay_;

    std::mutex mutex_;
    Phase phase_ = Phase::kIdle;
    uint32_t owner_ = 0;
    uint64_t generation_ = 0;
    std::string text_;
    bool commit_ = false;  // the text goes in at once (ended by a pause)
    std::chrono::steady_clock::time_point done_at_{};
    std::shared_ptr<const cxxime::Config> config_;

    // The worker's own.
    std::thread worker_;
    std::condition_variable wake_;
    std::deque<std::function<void()>> tasks_;
    bool stopping_ = false;
    VoiceRecorder recorder_;
    cxxime::voice::SpeechDetector detector_;
    std::wstring detector_model_;
    std::unique_ptr<cxxime::voice::SpeechRecognizer> recognizer_;
    std::unique_ptr<cxxime::voice::QwenRecognizer> qwen_;
    std::wstring recognizer_model_;
    // The text while speaking: a step is queued or running (set by the recorder's thread).
    std::atomic<bool> step_pending_{false};
    uint64_t streamed_generation_ = 0;  // the recording qwen_->start() was called for
    std::string recognizer_device_;
    std::chrono::steady_clock::time_point last_used_{};
};

#endif  // CXXIME_SERVER_VOICE_SERVICE_H_
