// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Where the macOS recorder (class VoiceRecorder, server/src/voice_recorder.h) gets its sound:
// AVAudioEngine in the input method, a file in the tests. Everything else the recorder does (VAD
// windows of 512 samples, the level meter, the longest length) is the same for both and is not
// part of this interface. README.md, "Audio source".
//
// Threads.
//  * start() is called once per object, by one thread, and does not wait for the first samples.
//  * The source calls the sink on a thread of its own (it may be a different one each time), never
//    two calls at once, and never from inside start().
//  * stop() may be called from any thread but inside a sink call, from several threads at once,
//    more than once, and without start(). When a stop() returns, no sink call is running and none
//    will begin, and the device is closed. A start() after a stop() opens nothing.
//  * So a sink call may take the caller's locks only if stop() is never called with them held.
//  * Nothing here waits for the main thread (no dispatch_sync to it): stop() is called while the
//    main thread may be joining the caller.
#ifndef ZHIYI_VOICE_AUDIO_SOURCE_H_
#define ZHIYI_VOICE_AUDIO_SOURCE_H_

#include <cstddef>
#include <functional>
#include <memory>

namespace cxxime {
namespace voice {

class AudioSource {
public:
    // As VoiceRecorder::Error.
    enum class Status {
        kOk,
        kNoDevice,  // no microphone, or the one in use went away
        kDenied,    // macOS does not allow this program to use the microphone
        kFailed,
    };
    struct Sink {
        // 16 kHz mono samples in [-1, 1], any number at a time, in order.
        std::function<void(const float* samples, std::size_t count)> samples;
        // Capture ended by itself (never kOk); at most once, and nothing follows it.
        std::function<void(Status)> failed;
    };

    virtual ~AudioSource() = default;  // as stop()
    // Opens the device and starts delivering. Anything but kOk: nothing was started and the sink
    // is never called. Never asks for the permission: without it, kDenied.
    virtual Status start(Sink sink) = 0;
    virtual void stop() = 0;
};

using AudioSourceFactory = std::function<std::unique_ptr<AudioSource>()>;

// The source each recording is made from (voice_recorder_mac.cc). There is no default: without
// one a recording fails, so that nothing opens the microphone unless it was asked to. The input
// method sets make_microphone_source (zy_voice_system.h) before the voice service starts.
void set_audio_source_factory(AudioSourceFactory factory);

}  // namespace voice
}  // namespace cxxime

#endif  // ZHIYI_VOICE_AUDIO_SOURCE_H_
