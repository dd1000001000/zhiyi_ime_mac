// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The thread rules of AudioSource::Sink (zy_voice_audio_source.h) for a source whose callbacks
// come from the system: never two sink calls at once, none after a failure, none once close()
// has returned.
#ifndef ZHIYI_MAC_VOICE_SINK_GATE_H_
#define ZHIYI_MAC_VOICE_SINK_GATE_H_

#include <atomic>
#include <cstddef>
#include <mutex>
#include <utility>

#include "zy_voice_audio_source.h"

namespace cxxime {
namespace voice {

class SinkGate {
public:
    // Once, before the first call below that is to arrive.
    void open(AudioSource::Sink sink) {
        std::lock_guard<std::mutex> lock(mutex_);
        sink_ = std::move(sink);
    }
    void samples(const float* data, std::size_t count) {
        if (closed_) return;
        std::lock_guard<std::mutex> lock(mutex_);
        if (closed_ || failed_ || !sink_.samples) return;
        sink_.samples(data, count);
    }
    void failed(AudioSource::Status status) {
        if (closed_) return;
        std::lock_guard<std::mutex> lock(mutex_);
        if (closed_ || failed_ || !sink_.failed) return;
        failed_ = true;
        sink_.failed(status);
    }
    // Waits for a call that is running. Not from inside a sink call.
    void close() {
        closed_ = true;
        std::lock_guard<std::mutex> lock(mutex_);
    }

private:
    std::mutex mutex_;
    AudioSource::Sink sink_;
    std::atomic<bool> closed_{false};
    bool failed_ = false;
};

}  // namespace voice
}  // namespace cxxime

#endif  // ZHIYI_MAC_VOICE_SINK_GATE_H_
