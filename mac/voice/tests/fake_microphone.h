// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// An AudioSource the tests drive: no device. The test's thread plays the source's thread (push,
// fail), and what was opened and closed is counted.
#ifndef ZHIYI_MAC_VOICE_TESTS_FAKE_MICROPHONE_H_
#define ZHIYI_MAC_VOICE_TESTS_FAKE_MICROPHONE_H_

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstddef>
#include <memory>
#include <mutex>
#include <thread>
#include <vector>

#include "zy_voice_audio_source.h"

namespace fake {

using cxxime::voice::AudioSource;

class Microphone {
public:
    // Set before a recording.
    std::atomic<AudioSource::Status> start_status{AudioSource::Status::kOk};
    std::atomic<bool> hold_start{false};  // start() waits until this is false again
    // The next stop() of an open source (only that one) waits until this is false again.
    std::atomic<bool> hold_stop{false};

    std::atomic<int> made{0};    // sources made
    std::atomic<int> opened{0};  // start() that opened the "device"
    std::atomic<int> closed{0};
    std::atomic<int> starting{0};  // start() calls that are waiting
    std::atomic<int> stopping{0};  // stop() calls that are waiting

    bool is_open() { return opened.load() > closed.load(); }

    // Samples of the open source, in chunks of `chunk`; false when there is none open.
    bool push(const std::vector<float>& samples, std::size_t chunk = 1600) {
        for (std::size_t at = 0; at < samples.size(); at += chunk) {
            const std::shared_ptr<Stream> stream = current();
            if (!stream) return false;
            std::lock_guard<std::mutex> lock(stream->gate);
            if (stream->stopped) return false;
            stream->sink.samples(samples.data() + at, (std::min)(chunk, samples.size() - at));
        }
        return true;
    }
    // Sends to the sink even after the source was stopped is not possible: that is the contract.
    bool fail(AudioSource::Status status) {
        const std::shared_ptr<Stream> stream = current();
        if (!stream) return false;
        std::lock_guard<std::mutex> lock(stream->gate);
        if (stream->stopped) return false;
        stream->sink.failed(status);
        return true;
    }

    cxxime::voice::AudioSourceFactory factory() {
        return [this]() -> std::unique_ptr<AudioSource> {
            ++made;
            return std::make_unique<Source>(this);
        };
    }

private:
    struct Stream {
        std::mutex gate;  // held during a sink call
        AudioSource::Sink sink;
        std::atomic<bool> stopped{false};
        bool open = false;
    };

    class Source final : public AudioSource {
    public:
        explicit Source(Microphone* owner) : owner_(owner) {}
        ~Source() override { stop(); }
        Status start(Sink sink) override {
            ++owner_->starting;
            while (owner_->hold_start) std::this_thread::sleep_for(std::chrono::milliseconds(1));
            --owner_->starting;
            std::lock_guard<std::mutex> control(control_);
            if (stream_->stopped) return Status::kFailed;
            const Status status = owner_->start_status;
            if (status != Status::kOk) return status;
            stream_->sink = std::move(sink);
            stream_->open = true;
            ++owner_->opened;
            std::lock_guard<std::mutex> lock(owner_->mutex_);
            owner_->stream_ = stream_;
            return Status::kOk;
        }
        void stop() override {
            bool open = false;
            {
                std::lock_guard<std::mutex> control(control_);
                open = stream_->open;
            }
            if (open && owner_->hold_stop && !owner_->stopping.exchange(1)) {
                while (owner_->hold_stop) std::this_thread::sleep_for(std::chrono::milliseconds(1));
            }
            stream_->stopped = true;
            { std::lock_guard<std::mutex> wait(stream_->gate); }
            std::lock_guard<std::mutex> control(control_);
            if (stream_->open) {
                stream_->open = false;
                ++owner_->closed;
            }
        }

    private:
        Microphone* const owner_;
        std::mutex control_;
        const std::shared_ptr<Stream> stream_ = std::make_shared<Stream>();
    };

    std::shared_ptr<Stream> current() {
        std::lock_guard<std::mutex> lock(mutex_);
        return stream_;
    }

    std::mutex mutex_;
    std::shared_ptr<Stream> stream_;
};

// `seconds` of a constant: 0.5 is "speech" to the made-up detector (fake_detector.cc), 0 silence.
inline std::vector<float> sound(double seconds, float value = 0.5f) {
    return std::vector<float>(static_cast<std::size_t>(seconds * 16000), value);
}

}  // namespace fake

#endif  // ZHIYI_MAC_VOICE_TESTS_FAKE_MICROPHONE_H_
