// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The AudioSource of the input method: the default input device through AVAudioEngine. Compiled
// and linked by the tests but never run by them.
//
// Nothing here waits for the main thread. When the device or its format changes, the engine stops
// by itself; it is started again with the new one, and when that fails the recording ends with
// an error.

#import <AVFoundation/AVFoundation.h>

#include <memory>
#include <mutex>
#include <vector>

#include <cxxime/logging.h>

#include "config_watch.h"
#include "pcm_converter.h"
#include "sink_gate.h"
#include "zy_voice_system.h"

namespace cxxime {
namespace voice {

namespace {

// Kept by the blocks that may still run when the source is gone.
struct Capture {
    std::mutex mutex;  // everything below but the gate
    AVAudioEngine* engine = nil;
    id observer = nil;
    bool stopped = false;
    const std::shared_ptr<SinkGate> gate = std::make_shared<SinkGate>();
    const dispatch_queue_t queue = dispatch_queue_create("zhiyi.voice.microphone", DISPATCH_QUEUE_SERIAL);

    // The tap and the engine's start.
    AudioSource::Status run_locked() {
        @try {
            AVAudioInputNode* input = engine.inputNode;
            AVAudioFormat* format = [input inputFormatForBus:0];
            if (!(format.sampleRate > 0) || format.channelCount == 0) return AudioSource::Status::kNoDevice;
            const std::shared_ptr<SinkGate> sink = gate;
            const std::shared_ptr<PcmConverter> converter = std::make_shared<PcmConverter>();
            // nil: the bus's own format. About 100 ms at a time.
            [input installTapOnBus:0
                        bufferSize:static_cast<AVAudioFrameCount>(format.sampleRate / 10)
                            format:nil
                             block:^(AVAudioPCMBuffer* buffer, AVAudioTime*) {
                                 std::vector<float> samples;
                                 if (!converter->convert(buffer, &samples)) {
                                     sink->failed(AudioSource::Status::kFailed);
                                     return;
                                 }
                                 if (!samples.empty()) sink->samples(samples.data(), samples.size());
                             }];
            [engine prepare];
            NSError* error = nil;
            if (![engine startAndReturnError:&error]) {
                CXXIME_LOG(L"voice: audio engine failed code=%lld", static_cast<long long>(error.code));
                return AudioSource::Status::kFailed;
            }
        } @catch (NSException*) {
            return AudioSource::Status::kFailed;
        }
        return AudioSource::Status::kOk;
    }

    void halt_engine_locked() {
        @try {
            [engine.inputNode removeTapOnBus:0];
            [engine stop];
        } @catch (NSException*) {
        }
    }

    void close_locked() {
        if (observer) [[NSNotificationCenter defaultCenter] removeObserver:observer];
        observer = nil;
        if (engine) halt_engine_locked();
        engine = nil;  // releases the device
    }

    void reconfigure() {
        AudioSource::Status status = AudioSource::Status::kOk;
        {
            std::lock_guard<std::mutex> lock(mutex);
            if (stopped || !engine) return;
            halt_engine_locked();
            status = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeAudio]
                         ? run_locked()
                         : AudioSource::Status::kNoDevice;
        }
        // Not under the lock: the sink's owner closes the source next.
        if (status != AudioSource::Status::kOk) gate->failed(status);
    }
};

class MicrophoneSource final : public AudioSource {
public:
    ~MicrophoneSource() override { stop(); }

    Status start(Sink sink) override {
        std::lock_guard<std::mutex> lock(capture_->mutex);
        if (capture_->stopped || capture_->engine) return Status::kFailed;
        // Never ask here: the voice hooks did, and touching the input node without it would.
        if ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio] != AVAuthorizationStatusAuthorized) {
            return Status::kDenied;
        }
        if (![AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeAudio]) return Status::kNoDevice;
        capture_->gate->open(std::move(sink));
        capture_->engine = [[AVAudioEngine alloc] init];
        const std::weak_ptr<Capture> weak = capture_;
        // Watched before the start. A change during it restarts the engine once the lock is free.
        // (reconfigure() runs on the queue, not on the engine's own thread, which must not be
        // kept in the engine.)
        const Status status = start_watched(
            AVAudioEngineConfigurationChangeNotification, capture_->engine, capture_->queue,
            [weak] {
                if (const std::shared_ptr<Capture> capture = weak.lock()) capture->reconfigure();
            },
            &capture_->observer, [this] { return capture_->run_locked(); });
        if (status != Status::kOk) {
            capture_->gate->close();
            capture_->close_locked();  // ends the watch too
        }
        return status;
    }

    void stop() override {
        capture_->gate->close();  // first: no sink call once this returns
        std::lock_guard<std::mutex> lock(capture_->mutex);
        capture_->stopped = true;
        capture_->close_locked();
    }

private:
    const std::shared_ptr<Capture> capture_ = std::make_shared<Capture>();
};

}  // namespace

std::unique_ptr<AudioSource> make_microphone_source() { return std::make_unique<MicrophoneSource>(); }

}  // namespace voice
}  // namespace cxxime
