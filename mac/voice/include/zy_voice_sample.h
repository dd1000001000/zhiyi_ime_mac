// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The voice sample of "only my own voice" (cxxime/own_voice.h), recorded for the settings program:
// it asks over the control channel (kOwnVoiceRequest, mac/bridge/README.md), and the input method,
// which has the microphone and its permission, records. What settings/models_services.cc does on
// Windows. Nothing is told about the sound but its level, and nothing about where the file is.
//
//   {"op":"status"} {"op":"record"} {"op":"stop"} {"op":"cancel"} {"op":"delete"}
//     -> {"ok":true,"model":B,"model_version":N,"sample":B,"detector":B,
//         "permission":"granted"|"not_asked"|"denied",
//         "state":"none"|"recording"|"saved"|"failed"|"cancelled","error":E,
//         "level":0..1,"seconds":N,"left":N}
//      | {"ok":false,"error":"invalid"|"unavailable"|"busy"|"not_deleted"}
//   E, when "failed": "too_short", "not_saved", "no_microphone", "microphone_denied", "microphone_ask"
//   (the system asks now), "microphone_failed", "secure_input", "no_detector"; else "".
#ifndef ZHIYI_VOICE_SAMPLE_H_
#define ZHIYI_VOICE_SAMPLE_H_

#include <atomic>
#include <chrono>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <string>

#include <cxxime/config.h>

#include "voice_recorder.h"
#include "zy_voice_hooks.h"

namespace zhiyi {
namespace mac {

class VoiceSampleRecording {
public:
    // `in_use`: whether voice input has the microphone or a text waiting; asked on the main thread,
    // never after end(). A recording that nobody asks about for `patience` is dropped: the window
    // it was for has gone.
    VoiceSampleRecording(std::shared_ptr<VoiceEnvironment> environment, std::function<bool()> in_use,
                         std::chrono::milliseconds patience = std::chrono::seconds(5));
    ~VoiceSampleRecording();  // end(), and no handle() may be running

    void update_config(const std::shared_ptr<const cxxime::Config>& config);  // any thread

    // One request, answered. Any thread but the main one, for which it waits a moment.
    std::string handle(const std::string& request);
    // Voice input wants the microphone: what is recorded is dropped. Any thread; does not wait for handle().
    void drop();
    // Main thread: drops the recording, and every handle(), also one that waits, answers "unavailable".
    void end();

private:
    using Clock = std::chrono::steady_clock;
    enum class State { kNone, kRecording, kSaved, kFailed, kCancelled };
    struct Answer {  // the main thread's
        VoiceEnvironment::Microphone microphone = VoiceEnvironment::Microphone::kNotDetermined;
        bool secure_input = false;
        bool in_use = false;
    };
    struct System;  // that answer, and whoever waits for it
    struct Link;    // main thread: this object's in_use, gone after end()

    bool ask_system(bool to_record, Answer* answer);
    void record(const Answer& system);
    void settle(bool to_end);
    void ended(State state, const char* error = "");
    std::string status(const Answer& system);
    bool forgotten() const;

    const std::shared_ptr<VoiceEnvironment> environment_;
    const std::shared_ptr<Link> link_;
    const std::shared_ptr<System> system_;
    const std::chrono::milliseconds patience_;

    std::mutex config_mutex_;
    std::shared_ptr<const cxxime::Config> config_;

    std::mutex mutex_;  // one request at a time; never taken on the main thread
    State state_ = State::kNone;
    const char* error_ = "";
    bool sample_ = false;  // there is one, as last looked at
    int max_seconds_ = 0;
    int min_speech_ms_ = 0;

    // Shared with the recorder's threads.
    std::atomic<bool> dropped_{false};
    std::atomic<bool> full_{false};
    std::atomic<VoiceRecorder::Error> failure_{VoiceRecorder::Error::kNone};
    std::atomic<float> level_{0.0f};
    std::atomic<int> windows_{0};         // of kVadWindow samples
    std::atomic<int> speech_windows_{0};  // with speech
    std::atomic<Clock::rep> asked_{0};    // the last request

    // The recorder's threads use the detector: declared first, so destroyed after the recorder.
    std::unique_ptr<cxxime::voice::SpeechDetector> detector_;
    VoiceRecorder recorder_;
};

}  // namespace mac
}  // namespace zhiyi

#endif  // ZHIYI_VOICE_SAMPLE_H_
