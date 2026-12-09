// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#include "pcm_converter.h"

#include <cstddef>

#include <cxxime/voice_recognizer.h>

namespace cxxime {
namespace voice {

bool PcmConverter::convert(AVAudioPCMBuffer* buffer, std::vector<float>* out) {
    if (!buffer || buffer.format.commonFormat != AVAudioPCMFormatFloat32 || !buffer.floatChannelData) return false;
    const double rate = buffer.format.sampleRate;
    const AVAudioChannelCount channels = buffer.format.channelCount;
    if (!(rate > 0) || channels == 0) return false;
    const AVAudioFrameCount frames = buffer.frameLength;
    if (frames == 0) return true;

    std::vector<float> mono(frames);
    const float* first = buffer.floatChannelData[0];
    const NSUInteger stride = buffer.stride;
    if (channels == 2) {
        const float* second = buffer.floatChannelData[1];
        for (std::size_t i = 0; i < frames; ++i) mono[i] = 0.5f * (first[i * stride] + second[i * stride]);
    } else {
        // An interface with many inputs has the microphone on one of them; averaging would bury it.
        for (std::size_t i = 0; i < frames; ++i) mono[i] = first[i * stride];
    }
    if (rate == kSampleRate) {
        converter_ = nil;
        out->insert(out->end(), mono.begin(), mono.end());
        return true;
    }

    AVAudioFormat* from = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:rate channels:1];
    AVAudioFormat* to = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:kSampleRate channels:1];
    if (!converter_ || rate_ != rate) {
        converter_ = [[AVAudioConverter alloc] initFromFormat:from toFormat:to];
        rate_ = rate;
        if (!converter_) return false;
        converter_.primeMethod = AVAudioConverterPrimeMethod_None;
    }
    AVAudioPCMBuffer* input = [[AVAudioPCMBuffer alloc] initWithPCMFormat:from frameCapacity:frames];
    if (!input) return false;
    input.frameLength = frames;
    for (std::size_t i = 0; i < frames; ++i) input.floatChannelData[0][i] = mono[i];

    const AVAudioFrameCount capacity = static_cast<AVAudioFrameCount>(frames * (kSampleRate / rate)) + 64;
    __block BOOL given = NO;
    for (;;) {
        AVAudioPCMBuffer* output = [[AVAudioPCMBuffer alloc] initWithPCMFormat:to frameCapacity:capacity];
        if (!output) return false;
        NSError* error = nil;
        const AVAudioConverterOutputStatus status = [converter_
            convertToBuffer:output
                      error:&error
         withInputFromBlock:^AVAudioBuffer*(AVAudioPacketCount, AVAudioConverterInputStatus* state) {
             if (given) {
                 *state = AVAudioConverterInputStatus_NoDataNow;
                 return nil;
             }
             given = YES;
             *state = AVAudioConverterInputStatus_HaveData;
             return input;
         }];
        if (status == AVAudioConverterOutputStatus_Error) return false;
        const float* data = output.floatChannelData[0];
        out->insert(out->end(), data, data + output.frameLength);
        if (status != AVAudioConverterOutputStatus_HaveData || output.frameLength == 0) return true;
    }
}

}  // namespace voice
}  // namespace cxxime
