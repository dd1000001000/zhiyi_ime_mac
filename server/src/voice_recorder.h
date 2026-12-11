// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Voice input's recording (docs/voice-input.md): the default microphone through WASAPI in shared
// mode, converted by Windows to 16 kHz mono, on a thread of its own. Every 32 ms window goes to
// the speech detector (voice_recognizer.h) and the level meter of the overlay; the recording
// stays in memory only.
//
// On macOS (mac/voice/voice_recorder_mac.cc) the sound comes from an AudioSource
// (zy_voice_audio_source.h: AVAudioEngine in the input method), the rest is as above, and halt()
// closes the microphone at once, from any thread.
#ifndef CXXIME_SERVER_VOICE_RECORDER_H_
#define CXXIME_SERVER_VOICE_RECORDER_H_

#include <atomic>
#include <chrono>
#include <cstddef>
#include <functional>
#include <memory>
#include <mutex>
#include <thread>
#include <vector>

#include <cxxime/voice_recognizer.h>

class VoiceRecorder {
public:
    enum class Error {
        kNone,
        kNoDevice,  // no microphone
        kDenied,    // Windows' privacy settings do not let desktop apps use the microphone
        kFailed,
    };
    struct Listener {
        // Each window: its level (0..1, for the overlay) and whether someone is speaking.
        std::function<void(float level, bool speaking)> level;
        // F3 "stream": each window's samples (kVadWindow of them) and the detector's verdict, before `level`.
        std::function<void(const float* samples, std::size_t count, bool speaking)> audio;
        // The microphone could not be opened or stopped working (recording has ended). On macOS
        // called as soon as no more samples are taken, which may be before the device is closed.
        std::function<void(Error)> error;
        // The recording reached its longest length (recording has ended).
        std::function<void()> limit;
#ifndef _WIN32
        // Whether the recording is still to be made: asked by start() after halt() can reach
        // it, so a recording given up meanwhile never opens the microphone. Empty: yes.
        std::function<bool()> wanted;
        // The first samples have come: the microphone is open and heard from. Once a recording,
        // on the source's thread, before the first level.
        std::function<void()> capturing;
        // An open source that gives no samples for this long (silence is samples too) has
        // stopped working without saying so: error kFailed.
        std::chrono::milliseconds silence_limit{5000};
        // The same, noticed earlier by whoever ends the recording first: samples had come and
        // then none for this long (stalled()). The device gives its buffers every 0.1 to 0.4 s.
        std::chrono::milliseconds stall_limit{1500};
#endif
    };

#ifdef _WIN32
    VoiceRecorder() = default;
#else
    VoiceRecorder();
#endif
    ~VoiceRecorder();
    VoiceRecorder(const VoiceRecorder&) = delete;
    VoiceRecorder& operator=(const VoiceRecorder&) = delete;

    // Starts recording on the thread. `detector` (reset here) is used by that thread until
    // stop(); the listener is called from it.
    void start(cxxime::voice::SpeechDetector* detector, int max_seconds, Listener listener);
    // Ends recording: the samples (16 kHz, [-1, 1]) and whether the detector heard speech.
    std::vector<float> stop(bool* heard);
    // The samples so far, while recording (for the text while speaking).
    std::vector<float> snapshot();
#ifdef _WIN32
    bool recording() const { return thread_.joinable(); }
#else
    bool recording() const;
    // Closes the microphone now and takes no more samples; what was recorded stays for stop().
    // From any thread, also while another thread is in start() or stop(). When it returns the
    // device is closed -- except when it is called from a listener, or while the device is still
    // being opened: then it is closed as soon as that call returns, by the recorder's thread.
    // Do not call it holding a lock that a listener takes.
    void halt();
    // After the recording ended (halt() or stop()): the source had stopped giving samples before
    // that, so what was recorded is not all that was said. Until the next start().
    bool stalled() const;
    // Whether snapshot() would give any, without the copy.
    bool has_samples();
#endif

private:
#ifdef _WIN32
    void run(int max_seconds);
    void deliver(const float* samples, std::size_t count, std::size_t max_samples);

    std::thread thread_;
    std::atomic<bool> stop_{false};
    cxxime::voice::SpeechDetector* detector_ = nullptr;
    Listener listener_;
    std::mutex mutex_;
    std::vector<float> samples_;
    std::vector<float> window_;  // samples not yet a whole VAD window
    bool limit_reached_ = false;
#else
    struct Impl;
    std::unique_ptr<Impl> impl_;
#endif
};

#endif  // CXXIME_SERVER_VOICE_RECORDER_H_
