// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the microphone source does between the device and the recorder: the conversion to 16 kHz
// mono (system/pcm_converter.mm, on buffers made here), the sink's thread rules
// (system/sink_gate.h) and the order of its start (system/config_watch.h, with an object that is
// no audio engine). No audio device is opened or looked for.

#import <AVFAudio/AVFAudio.h>

#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <thread>
#include <vector>

#include "config_watch.h"
#include "pcm_converter.h"
#include "sink_gate.h"
#include "test_support.h"
#include "watchdog.h"

namespace {

using cxxime::voice::AudioSource;
using cxxime::voice::PcmConverter;
using cxxime::voice::SinkGate;

// `frames` of a tone from sample `from`, the given channels all `gain[c]` loud.
AVAudioPCMBuffer* tone(double rate, std::vector<float> gain, std::size_t from, std::size_t frames, bool interleaved) {
    AVAudioChannelLayout* layout = nil;
    if (gain.size() > 2) {
        layout = [[AVAudioChannelLayout alloc]
            initWithLayoutTag:kAudioChannelLayoutTag_DiscreteInOrder | static_cast<UInt32>(gain.size())];
    }
    AVAudioFormat* format =
        layout ? [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32
                                                  sampleRate:rate
                                                 interleaved:interleaved
                                               channelLayout:layout]
               : [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32
                                                  sampleRate:rate
                                                    channels:static_cast<AVAudioChannelCount>(gain.size())
                                                 interleaved:interleaved];
    AVAudioPCMBuffer* buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format
                                                            frameCapacity:static_cast<AVAudioFrameCount>(frames)];
    buffer.frameLength = static_cast<AVAudioFrameCount>(frames);
    for (std::size_t c = 0; c < gain.size(); ++c) {
        for (std::size_t i = 0; i < frames; ++i) {
            buffer.floatChannelData[c][i * buffer.stride] =
                gain[c] * static_cast<float>(std::sin(2.0 * M_PI * 440.0 * static_cast<double>(from + i) / rate));
        }
    }
    return buffer;
}

void convert(double rate, std::vector<float> gain, bool interleaved, double expected_amplitude) {
    PcmConverter converter;
    std::vector<float> out;
    const std::size_t chunk = static_cast<std::size_t>(rate / 10);
    for (int i = 0; i < 10; ++i) CHECK(converter.convert(tone(rate, gain, i * chunk, chunk, interleaved), &out));
    // A second of sound, less what the resampler still holds.
    CHECK(out.size() > 15600 && out.size() <= 16100);
    double energy = 0;
    int crossings = 0;
    float largest_step = 0;
    for (std::size_t i = 1000; i < out.size(); ++i) {
        energy += static_cast<double>(out[i]) * out[i];
        crossings += (out[i - 1] < 0) != (out[i] < 0);
        largest_step = std::max(largest_step, std::fabs(out[i] - out[i - 1]));
    }
    const double seconds = static_cast<double>(out.size() - 1000) / 16000.0;
    const double amplitude = std::sqrt(2.0 * energy / static_cast<double>(out.size() - 1000));
    CHECK(std::fabs(amplitude - expected_amplitude) < 0.02);
    CHECK(std::fabs(crossings / seconds / 2.0 - 440.0) < 5.0);  // still 440 Hz at 16 kHz
    // No jumps between the chunks (a 440 Hz sine moves by 0.17 of its size at most).
    CHECK(largest_step < 0.19 * expected_amplitude);
}

void conversion() {
    convert(48000, {0.5f}, false, 0.5);
    convert(44100, {0.5f}, false, 0.5);
    convert(96000, {0.5f}, false, 0.5);
    convert(16000, {0.5f}, false, 0.5);
    convert(24000, {0.5f}, false, 0.5);                // a headset
    convert(48000, {0.6f, 0.2f}, false, 0.4);          // two channels are averaged
    convert(48000, {0.6f, 0.2f}, true, 0.4);           // interleaved too
    convert(48000, {0.5f, 0.0f, 0.0f, 0.0f}, false, 0.5);  // of many, the first
    PcmConverter converter;
    std::vector<float> out;
    CHECK(converter.convert(tone(48000, {0.5f}, 0, 4800, false), &out));
    const std::size_t first = out.size();
    CHECK(converter.convert(tone(44100, {0.5f}, 0, 4410, false), &out));  // the device changed
    CHECK(out.size() > first + 1400);
    AVAudioFormat* integers = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatInt16
                                                               sampleRate:48000
                                                                 channels:1
                                                              interleaved:NO];
    AVAudioPCMBuffer* other = [[AVAudioPCMBuffer alloc] initWithPCMFormat:integers frameCapacity:480];
    other.frameLength = 480;
    CHECK(!converter.convert(other, &out));
    CHECK(!converter.convert(nil, &out));
}

void gate() {
    SinkGate gate;
    std::atomic<int> samples{0}, failures{0}, inside{0};
    std::atomic<bool> overlapped{false}, hold{false};
    AudioSource::Sink sink;
    sink.samples = [&](const float*, std::size_t count) {
        if (++inside != 1) overlapped = true;
        while (hold) std::this_thread::sleep_for(std::chrono::milliseconds(1));
        samples += static_cast<int>(count);
        --inside;
    };
    sink.failed = [&](AudioSource::Status) { ++failures; };
    const float one = 1.0f;
    gate.samples(&one, 1);  // before it is open: nothing
    gate.open(sink);
    std::vector<std::thread> threads;
    for (int t = 0; t < 4; ++t) {
        threads.emplace_back([&] {
            for (int i = 0; i < 2000; ++i) gate.samples(&one, 1);
        });
    }
    for (std::thread& thread : threads) thread.join();
    CHECK(!overlapped && samples == 8000);
    // close() waits for the call that is running.
    hold = true;
    std::thread running([&] { gate.samples(&one, 1); });
    while (inside == 0) std::this_thread::yield();
    std::atomic<bool> closed{false};
    std::thread closer([&] {
        gate.close();
        closed = true;
    });
    std::this_thread::sleep_for(std::chrono::milliseconds(30));
    CHECK(!closed);
    hold = false;
    running.join();
    closer.join();
    CHECK(samples == 8001);
    gate.samples(&one, 1);
    gate.failed(AudioSource::Status::kFailed);
    CHECK(samples == 8001 && failures == 0);
    // One failure, and nothing after it.
    SinkGate failing;
    failing.open(sink);
    failing.failed(AudioSource::Status::kNoDevice);
    failing.failed(AudioSource::Status::kNoDevice);
    failing.samples(&one, 1);
    CHECK(failures == 1 && samples == 8001);
}

// A change of the device while the engine is being started is not missed.
void watched_from_before_the_start() {
    NSNotificationCenter* center = [NSNotificationCenter defaultCenter];
    NSNotificationName name = AVAudioEngineConfigurationChangeNotification;
    NSObject* engine = [[NSObject alloc] init];  // stands for the engine
    NSObject* other = [[NSObject alloc] init];
    dispatch_queue_t queue = dispatch_queue_create("zhiyi.voice.test", DISPATCH_QUEUE_SERIAL);
    __block std::atomic<int> changes{0};
    std::atomic<int>* counted = &changes;
    id observer = nil;
    const AudioSource::Status status = cxxime::voice::start_watched(
        name, engine, queue, [counted] { ++*counted; }, &observer, [&] {
            [center postNotificationName:name object:engine];  // as the engine starts
            return AudioSource::Status::kNoDevice;
        });
    CHECK(status == AudioSource::Status::kNoDevice && observer != nil);
    dispatch_sync(queue, ^{
    });
    CHECK(changes == 1);
    [center postNotificationName:name object:engine];  // and later ones
    [center postNotificationName:name object:other];   // of this engine only
    dispatch_sync(queue, ^{
    });
    CHECK(changes == 2);
    [center removeObserver:observer];
    [center postNotificationName:name object:engine];
    dispatch_sync(queue, ^{
    });
    CHECK(changes == 2);
}

}  // namespace

int main() {
    test_support::start_watchdog(60, "mac_voice_audio_convert_test");
    @autoreleasepool {
        conversion();
        gate();
        watched_from_before_the_start();
    }
    const int failures = test_support::failures();
    std::printf("%s: %d failures\n", failures ? "FAILED" : "ok", failures);
    return failures ? 1 : 0;
}
