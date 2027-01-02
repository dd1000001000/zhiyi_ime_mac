// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// No thread of its own: a request does the work, on the control channel's thread. The recorder's
// threads only note what happened (the longest length, a failed microphone), and the next request
// draws the conclusion.
#include "zy_voice_sample.h"

#include <algorithm>
#include <cmath>
#include <condition_variable>
#include <utility>
#include <vector>

#include <json.hpp>

#include <cxxime/logging.h>
#include <cxxime/own_voice.h>
#include <cxxime/voice_files.h>
#include <cxxime/voice_recognizer.h>

#include "zy_voice_vad.h"

namespace zhiyi {
namespace mac {

namespace {

constexpr std::chrono::milliseconds kMainThreadLimit{2000};

std::string refused(const char* error) { return nlohmann::json{{"ok", false}, {"error", error}}.dump(); }

int milliseconds_of(int windows) {
    return static_cast<int>(static_cast<long long>(windows) * static_cast<int>(cxxime::voice::kVadWindow) * 1000 /
                            cxxime::voice::kSampleRate);
}

const char* error_name(VoiceRecorder::Error error) {
    switch (error) {
    case VoiceRecorder::Error::kNoDevice:
        return "no_microphone";
    case VoiceRecorder::Error::kDenied:
        return "microphone_denied";
    default:
        return "microphone_failed";
    }
}

}  // namespace

struct VoiceSampleRecording::System {
    std::mutex mutex;
    std::condition_variable changed;
    std::uint64_t asked = 0;     // the newest question
    std::uint64_t answered = 0;  // the newest one the main thread answered
    std::uint64_t given_up = 0;  // up to here nobody waits any more
    bool ended = false;
    Answer answer;
};

struct VoiceSampleRecording::Link {
    std::function<bool()> in_use;
};

VoiceSampleRecording::VoiceSampleRecording(std::shared_ptr<VoiceEnvironment> environment,
                                           std::function<bool()> in_use, std::chrono::milliseconds patience)
    : environment_(std::move(environment)),
      link_(std::make_shared<Link>()),
      system_(std::make_shared<System>()),
      patience_(patience),
      config_(std::make_shared<cxxime::Config>()) {
    link_->in_use = std::move(in_use);
}

VoiceSampleRecording::~VoiceSampleRecording() { end(); }

void VoiceSampleRecording::update_config(const std::shared_ptr<const cxxime::Config>& config) {
    if (!config) return;
    std::lock_guard<std::mutex> lock(config_mutex_);
    config_ = config;
}

void VoiceSampleRecording::drop() {
    dropped_ = true;
    recorder_.halt();
}

void VoiceSampleRecording::end() {
    link_->in_use = nullptr;
    {
        std::lock_guard<std::mutex> lock(system_->mutex);
        system_->ended = true;
    }
    system_->changed.notify_all();
    drop();
}

// Asks the main thread for the permission, secure input and whether voice input is in use; for a
// recording that only lacks the permission it has the system ask the user. False: no answer.
bool VoiceSampleRecording::ask_system(bool to_record, Answer* answer) {
    std::uint64_t number = 0;
    {
        std::lock_guard<std::mutex> lock(system_->mutex);
        if (system_->ended) return false;
        number = ++system_->asked;
    }
    environment_->run_on_main([environment = environment_, link = link_, system = system_, number, to_record] {
        if (!link->in_use) return;  // ended
        {
            std::lock_guard<std::mutex> lock(system->mutex);
            if (number <= system->given_up) return;
        }
        Answer now;
        now.microphone = environment->microphone();
        now.secure_input = environment->secure_input();
        now.in_use = link->in_use();
        if (to_record && !now.secure_input && !now.in_use &&
            now.microphone == VoiceEnvironment::Microphone::kNotDetermined) {
            environment->request_microphone();
        }
        {
            std::lock_guard<std::mutex> lock(system->mutex);
            system->answer = now;
            system->answered = number;
        }
        system->changed.notify_all();
    });
    std::unique_lock<std::mutex> lock(system_->mutex);
    system_->changed.wait_for(lock, kMainThreadLimit, [&] { return system_->ended || system_->answered >= number; });
    if (system_->ended) return false;
    if (system_->answered < number) {
        system_->given_up = number;
        return false;
    }
    *answer = system_->answer;
    return true;
}

std::string VoiceSampleRecording::handle(const std::string& request) {
    const nlohmann::json asked = nlohmann::json::parse(request, nullptr, false);
    if (!asked.is_object() || !asked.contains("op") || !asked["op"].is_string()) return refused("invalid");
    const std::string op = asked["op"].get<std::string>();
    if (op != "status" && op != "record" && op != "stop" && op != "cancel" && op != "delete") return refused("invalid");

    std::lock_guard<std::mutex> lock(mutex_);
    if (state_ == State::kRecording) {
        // The sound of a window that has gone is never saved for the next one.
        if (forgotten()) dropped_ = true;
        settle(op == "stop");
    }
    asked_ = Clock::now().time_since_epoch().count();
    if (op == "record" || op == "delete") {
        if (state_ == State::kRecording) return refused("busy");
        if (op == "delete" && !cxxime::voice::delete_own_voice_sample()) return refused("not_deleted");
        ended(State::kNone);
    }
    if (op == "cancel" && state_ == State::kRecording) ended(State::kCancelled);

    if (op == "record") dropped_ = false;  // a voice key from here on ends it
    Answer system;
    if (!ask_system(op == "record", &system)) return refused("unavailable");
    if (op == "record") {
        if (system.in_use) return refused("busy");
        record(system);
    } else if (state_ == State::kRecording && system.secure_input) {
        ended(State::kFailed, "secure_input");
    }
    asked_ = Clock::now().time_since_epoch().count();
    return status(system);
}

void VoiceSampleRecording::record(const Answer& system) {
    if (system.secure_input) return ended(State::kFailed, "secure_input");
    if (system.microphone == VoiceEnvironment::Microphone::kDenied) return ended(State::kFailed, "microphone_denied");
    if (system.microphone != VoiceEnvironment::Microphone::kGranted) return ended(State::kFailed, "microphone_ask");
    std::shared_ptr<const cxxime::Config> config;
    {
        std::lock_guard<std::mutex> lock(config_mutex_);
        config = config_;
    }
    // Always with the detector: without it nobody knows whether anything was said.
    const std::wstring vad = find_voice_vad(cxxime::voice::parse_voice_model(config->voice_model));
    if (vad.empty()) return ended(State::kFailed, "no_detector");
    detector_ = std::make_unique<cxxime::voice::SpeechDetector>();
    std::string error;
    if (!detector_->load(vad, &error)) {
        CXXIME_LOG(L"voice: the speech detector failed to load for a sample: %S", error.c_str());
        return ended(State::kFailed, "microphone_failed");
    }
    max_seconds_ = config->voice_own_voice_sample_max_seconds;
    min_speech_ms_ = config->voice_own_voice_sample_min_ms;
    full_ = false;
    failure_ = VoiceRecorder::Error::kNone;
    level_ = 0.0f;
    windows_ = speech_windows_ = 0;
    asked_ = Clock::now().time_since_epoch().count();
    VoiceRecorder::Listener listener;
    listener.wanted = [this] { return !dropped_; };
    listener.level = [this](float level, bool speaking) {
        level_ = level;
        ++windows_;
        if (speaking) ++speech_windows_;
        if (!dropped_ && forgotten()) drop();
    };
    listener.limit = [this] { full_ = true; };
    listener.error = [this](VoiceRecorder::Error why) { failure_ = why; };
    state_ = State::kRecording;
    error_ = "";
    recorder_.start(detector_.get(), max_seconds_, std::move(listener));
}

bool VoiceSampleRecording::forgotten() const {
    return Clock::now() - Clock::time_point(Clock::duration(asked_.load())) > patience_;
}

// A recording that ended by itself, or is `to_end` now: its result.
void VoiceSampleRecording::settle(bool to_end) {
    if (dropped_) return ended(State::kCancelled);
    if (failure_ != VoiceRecorder::Error::kNone) return ended(State::kFailed, error_name(failure_));
    if (!full_ && !to_end) return;
    bool heard = false;
    const std::vector<float> sample = recorder_.stop(&heard);
    if (dropped_) return ended(State::kCancelled);
    if (failure_ != VoiceRecorder::Error::kNone) return ended(State::kFailed, error_name(failure_));
    if (recorder_.stalled()) return ended(State::kFailed, "microphone_failed");
    if (milliseconds_of(speech_windows_) < min_speech_ms_) return ended(State::kFailed, "too_short");
    if (!cxxime::voice::write_own_voice_sample(sample)) return ended(State::kFailed, "not_saved");
    ended(State::kSaved);
}

void VoiceSampleRecording::ended(State state, const char* error) {
    bool heard = false;
    recorder_.stop(&heard);
    detector_.reset();
    state_ = state;
    error_ = error;
}

std::string VoiceSampleRecording::status(const Answer& system) {
    static constexpr const char* kStates[] = {"none", "recording", "saved", "failed", "cancelled"};
    const bool recording = state_ == State::kRecording;
    const int seconds = recording ? milliseconds_of(windows_) / 1000 : 0;
    cxxime::voice::InstalledOwnVoice installed;
    const bool model = cxxime::voice::find_own_voice_model(&installed);
    // Not read again while recording: the page asks many times a second.
    if (!recording) {
        std::vector<float> sample;
        sample_ = cxxime::voice::read_own_voice_sample(&sample);
    }
    return nlohmann::json{
        {"ok", true},
        {"model", model},
        {"model_version", model ? installed.version : 0},
        {"sample", sample_},
        {"detector", !find_voice_vad(cxxime::voice::VoiceModel::kSenseVoice).empty()},
        {"permission", system.microphone == VoiceEnvironment::Microphone::kGranted  ? "granted"
                       : system.microphone == VoiceEnvironment::Microphone::kDenied ? "denied"
                                                                                    : "not_asked"},
        {"state", kStates[static_cast<int>(state_)]},
        {"error", error_},
        {"level", recording ? std::round(level_ * 100.0) / 100.0 : 0.0},
        {"seconds", seconds},
        {"left", recording ? (std::max)(0, max_seconds_ - seconds) : 0}}
        .dump();
}

}  // namespace mac
}  // namespace zhiyi
