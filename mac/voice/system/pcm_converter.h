// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the microphone gives, as the recognizers want it: 16 kHz mono float. Objective-C++ only.
// Not thread safe; one per stream.
#ifndef ZHIYI_MAC_VOICE_PCM_CONVERTER_H_
#define ZHIYI_MAC_VOICE_PCM_CONVERTER_H_

#import <AVFAudio/AVFAudio.h>

#include <vector>

namespace cxxime {
namespace voice {

class PcmConverter {
public:
    // Appends the 16 kHz mono form of `buffer` (float PCM of any rate; two channels are
    // averaged, of more than two the first is taken). False when the format cannot be used.
    bool convert(AVAudioPCMBuffer* buffer, std::vector<float>* out);

private:
    AVAudioConverter* converter_ = nil;  // for rate_
    double rate_ = 0;
};

}  // namespace voice
}  // namespace cxxime

#endif  // ZHIYI_MAC_VOICE_PCM_CONVERTER_H_
