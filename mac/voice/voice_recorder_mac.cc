// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// class VoiceRecorder (server/src/voice_recorder.h) for macOS: what server/src/voice_recorder.cc
// does with the sound (512 sample windows, the level meter, the speech detector, the longest
// length), over an AudioSource (zy_voice_audio_source.h). No Apple framework is used here, so the
// tests feed it made-up sound.
//
// Each recording has a thread of its own that opens the source, waits for the end and closes it,
// and calls the listener's error (as soon as no more samples are taken) and limit (once the source
// is closed); level and capturing are called on the source's thread.
// halt() closes the source from the caller's thread, so the microphone does not wait for the
// service's worker. The same thread ends a recording whose source has gone quiet without saying
// that it failed (Listener::silence_limit): nothing else ever would. One that is ended from
// outside before that notes whether the source had stalled (Listener::stall_limit).
//
// Locks. data_mutex (the samples) is held while level and capturing are called, which take the
// service's mutex: the order is recorder then service, as on Windows. mutex (the state) is never
// held while calling out.

#include "voice_recorder.h"

#include <algorithm>
#include <cmath>
#include <condition_variable>
#include <utility>

#include <cxxime/logging.h>

#include "zy_voice_audio_source.h"

namespace {

using cxxime::voice::AudioSource;
using Clock = std::chrono::steady_clock;

std::mutex g_factory_mutex;
cxxime::voice::AudioSourceFactory g_factory;

// The recorder whose sink is running on this thread: stop() of its source must not be called.
thread_local const void* t_inside_sink = nullptr;

VoiceRecorder::Error error_for(AudioSource::Status status) {
    switch (status) {
    case AudioSource::Status::kNoDevice:
        return VoiceRecorder::Error::kNoDevice;
    case AudioSource::Status::kDenied:
        return VoiceRecorder::Error::kDenied;
    default:
        return VoiceRecorder::Error::kFailed;
    }
}

}  // namespace

namespace cxxime {
namespace voice {

void set_audio_source_factory(AudioSourceFactory factory) {
    std::lock_guard<std::mutex> lock(g_factory_mutex);
    g_factory = std::move(factory);
}

}  // namespace voice
}  // namespace cxxime

struct VoiceRecorder::Impl {
    // Set by start() before the thread, read by it and the sink.
    cxxime::voice::SpeechDetector* detector = nullptr;
    Listener listener;
    std::size_t max_samples = 0;

    std::mutex data_mutex;
    std::vector<float> samples;
    std::vector<float> window;  // samples not yet a whole VAD window
    std::atomic<bool> heard_from{false};  // capturing was called
    std::atomic<bool> stalled{false};     // set by the close() that ended the recording

    std::atomic<Clock::rep> last_samples{0};  // when the source last gave any (or was opened)

    std::mutex mutex;  // the state below
    std::condition_variable changed;
    std::shared_ptr<AudioSource> source;  // while it is open
    bool quit = false;                    // stop(): no listener call any more
    bool limit = false;
    AudioSource::Status failure = AudioSource::Status::kOk;
    std::atomic<bool> halted{true};  // no more samples are taken

    std::thread thread;    // start() and stop() only
    bool started = false;  // since the last stop(): the detector's answer is this recording's

    void run();
    void deliver(const float* data, std::size_t count);
    void heard_now() { last_samples = Clock::now().time_since_epoch().count(); }
    void failed(AudioSource::Status status);
    // halt(), and with `quit_too` stop()'s.
    void close(bool quit_too);
};

void VoiceRecorder::Impl::deliver(const float* data, std::size_t count) {
    if (count > 0) heard_now();
    bool full = false;
    {
        std::lock_guard<std::mutex> lock(data_mutex);
        if (halted) return;
        if (count > 0 && !heard_from) {
            heard_from = true;
            if (listener.capturing) listener.capturing();
        }
        const std::size_t room = max_samples > samples.size() ? max_samples - samples.size() : 0;
        count = (std::min)(count, room);
        samples.insert(samples.end(), data, data + count);
        window.insert(window.end(), data, data + count);
        while (window.size() >= cxxime::voice::kVadWindow) {
            double energy = 0.0;
            for (std::size_t i = 0; i < cxxime::voice::kVadWindow; ++i) energy += window[i] * window[i];
            const double rms = std::sqrt(energy / cxxime::voice::kVadWindow);
            // About -50 dB to -10 dB onto 0..1, so a normal voice fills most of the bar.
            const float level = static_cast<float>(
                std::clamp((20.0 * std::log10(rms + 1e-9) + 50.0) / 40.0, 0.0, 1.0));
            const bool speaking = detector && detector->accept(window.data());
            if (listener.audio) listener.audio(window.data(), cxxime::voice::kVadWindow, speaking);
            if (listener.level) listener.level(level, speaking);
            window.erase(window.begin(), window.begin() + cxxime::voice::kVadWindow);
        }
        full = samples.size() >= max_samples;
    }
    if (full) {
        std::lock_guard<std::mutex> lock(mutex);
        // Not when the recording was ended meanwhile (the last window's listener may have).
        if (!halted) {
            limit = true;
            halted = true;
        }
        changed.notify_all();
    }
}

void VoiceRecorder::Impl::failed(AudioSource::Status status) {
    std::lock_guard<std::mutex> lock(mutex);
    if (halted) return;  // ended already: what happens to the device now does not matter
    failure = status == AudioSource::Status::kOk ? AudioSource::Status::kFailed : status;
    halted = true;
    changed.notify_all();
}

void VoiceRecorder::Impl::run() {
    cxxime::voice::AudioSourceFactory factory;
    {
        std::lock_guard<std::mutex> lock(g_factory_mutex);
        factory = g_factory;
    }
    {
        std::lock_guard<std::mutex> lock(mutex);
        if (halted) return;
    }
    // No factory is no microphone: nothing here opens a real device by itself.
    std::shared_ptr<AudioSource> opened;
    if (factory) opened = factory();
    AudioSource::Status status = AudioSource::Status::kFailed;
    if (opened) {
        AudioSource::Sink sink;
        sink.samples = [this](const float* data, std::size_t count) {
            t_inside_sink = this;
            deliver(data, count);
            t_inside_sink = nullptr;
        };
        sink.failed = [this](AudioSource::Status why) {
            t_inside_sink = this;
            failed(why);
            t_inside_sink = nullptr;
        };
        {
            std::lock_guard<std::mutex> lock(mutex);
            if (halted) return;  // given up while the source was made: never opened
        }
        status = opened->start(std::move(sink));
    }
    if (status != AudioSource::Status::kOk) {
        CXXIME_LOG(L"voice: microphone failed status=%d", static_cast<int>(status));
        {
            std::lock_guard<std::mutex> lock(mutex);
            if (halted) return;
            halted = true;
        }
        if (listener.error) listener.error(error_for(status));
        return;
    }
    heard_now();  // the time without samples counts from here
    AudioSource::Status why = AudioSource::Status::kOk;
    {
        std::unique_lock<std::mutex> lock(mutex);
        // A halt() during start() found no source to close: it is closed here, at once. The
        // sink may also have ended it (the limit or a failure) already.
        source = opened;
        while (!halted) {
            const Clock::time_point due =
                Clock::time_point(Clock::duration(last_samples.load())) + listener.silence_limit;
            if (Clock::now() >= due) {
                CXXIME_LOG(L"%s", L"voice: the microphone gives no sound");
                failure = AudioSource::Status::kFailed;
                halted = true;
                break;
            }
            changed.wait_until(lock, due);
        }
        if (!quit) why = failure;  // settled: nothing changes it once halted
    }
    // A failure is told at once, before the device is closed: no samples are taken any more, and
    // closing a device that has stopped working may take long.
    if (why != AudioSource::Status::kOk) {
        CXXIME_LOG(L"voice: microphone stopped status=%d", static_cast<int>(why));
        if (listener.error) listener.error(error_for(why));
    }
    opened->stop();  // also when halt() is closing it: waits for the device to be closed
    bool report_limit = false;
    {
        std::lock_guard<std::mutex> lock(mutex);
        source.reset();
        report_limit = !quit && limit;
    }
    if (report_limit && listener.limit) listener.limit();
}

void VoiceRecorder::Impl::close(bool quit_too) {
    std::shared_ptr<AudioSource> open;
    {
        std::lock_guard<std::mutex> lock(mutex);
        // Only the call that ends the recording asks: later ones find it ended. A source that
        // never gave anything is left to "no speech".
        if (!halted && heard_from &&
            Clock::now() - Clock::time_point(Clock::duration(last_samples.load())) > listener.stall_limit) {
            CXXIME_LOG(L"%s", L"voice: the microphone had stopped giving sound");
            stalled = true;
        }
        halted = true;
        if (quit_too) quit = true;
        open = source;
        changed.notify_all();
    }
    // From the sink (a pause ended the recording) the recorder's thread closes it instead.
    if (open && t_inside_sink != this) open->stop();
}

VoiceRecorder::VoiceRecorder() : impl_(std::make_unique<Impl>()) {}

VoiceRecorder::~VoiceRecorder() {
    bool heard = false;
    stop(&heard);
}

bool VoiceRecorder::recording() const { return impl_->thread.joinable(); }

void VoiceRecorder::start(cxxime::voice::SpeechDetector* detector, int max_seconds, Listener listener) {
    bool heard = false;
    stop(&heard);
    impl_->detector = detector;
    if (detector) detector->reset();
    impl_->listener = std::move(listener);
    impl_->max_samples =
        static_cast<std::size_t>((std::max)(1, max_seconds)) * cxxime::voice::kSampleRate;
    {
        std::lock_guard<std::mutex> lock(impl_->data_mutex);
        impl_->samples.clear();
        impl_->window.clear();
        impl_->heard_from = false;
        impl_->stalled = false;
    }
    {
        std::lock_guard<std::mutex> lock(impl_->mutex);
        impl_->quit = false;
        impl_->limit = false;
        impl_->failure = AudioSource::Status::kOk;
        impl_->halted = false;  // from here on halt() ends this recording
    }
    impl_->started = true;
    // Asked after that: whoever gave the recording up either did so before this question or calls
    // halt() after the line above.
    if (impl_->listener.wanted && !impl_->listener.wanted()) {
        impl_->close(false);
        return;
    }
    impl_->thread = std::thread(&Impl::run, impl_.get());
}

void VoiceRecorder::halt() { impl_->close(false); }

std::vector<float> VoiceRecorder::stop(bool* heard) {
    impl_->close(true);
    if (impl_->thread.joinable()) impl_->thread.join();
    *heard = impl_->started && impl_->detector && impl_->detector->heard();
    impl_->started = false;
    std::lock_guard<std::mutex> lock(impl_->data_mutex);
    std::vector<float> out = std::move(impl_->samples);
    impl_->samples.clear();
    impl_->window.clear();
    return out;
}

bool VoiceRecorder::stalled() const { return impl_->stalled; }

bool VoiceRecorder::has_samples() {
    std::lock_guard<std::mutex> lock(impl_->data_mutex);
    return !impl_->samples.empty();
}

std::vector<float> VoiceRecorder::snapshot() {
    std::lock_guard<std::mutex> lock(impl_->data_mutex);
    return impl_->samples;
}
