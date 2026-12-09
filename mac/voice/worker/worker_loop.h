// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// zhiyi-asr-worker's side of asr_protocol.h: requests from stdin, replies to stdout, a Backend in
// between (the real recognizers in worker_main.cc, a made-up one in the tests).
//
// The process ends by itself:
//  * with status 0 as soon as stdin closes or the parent is gone, also while a request is being
//    worked on (stdin is read by a thread of its own), so no model outlives the input method;
//  * with status 2 on anything that is not a frame of the protocol.
// Replies go to a private copy of stdout; descriptor 1 itself is /dev/null, so that nothing a
// library prints gets between the frames.
#ifndef ZHIYI_MAC_VOICE_WORKER_LOOP_H_
#define ZHIYI_MAC_VOICE_WORKER_LOOP_H_

#include <cstdint>
#include <string>
#include <vector>

namespace zhiyi {
namespace asr {

struct Result {
    bool ok = false;
    std::string text;
    std::string error;
};

class Backend {
public:
    virtual ~Backend() = default;
    // kind: kSenseVoice or kQwen; files in the order of asr_protocol.h, UTF-8.
    virtual Result load(std::uint32_t kind, int threads, int gpu_device,
                        const std::vector<std::string>& files) = 0;
    virtual Result transcribe(std::uint32_t language, bool itn, const std::vector<float>& samples) = 0;
    virtual Result start(std::uint32_t language) = 0;
    virtual Result partial(const std::vector<float>& samples) = 0;
    virtual Result finish(const std::vector<float>& samples) = 0;
};

// Serves until the process ends (above).
[[noreturn]] void serve(Backend& backend);

// Where serve() writes its replies (for the tests' made-up worker, to write nonsense).
int reply_descriptor();

}  // namespace asr
}  // namespace zhiyi

#endif  // ZHIYI_MAC_VOICE_WORKER_LOOP_H_
