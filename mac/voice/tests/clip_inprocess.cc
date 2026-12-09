// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The real recognizers in this process, for clip_regression_test.cc to compare the worker's text
// with (clip_pipe.h).
//
//   clip_inprocess sensevoice|qwen3 <model folder>

#include <signal.h>

#include <cstdio>
#include <string>
#include <vector>

#include <cxxime/qwen_asr.h>
#include <cxxime/voice_recognizer.h>

#include "clip_pipe.h"

namespace voice = cxxime::voice;

int main(int argc, char** argv) {
    if (argc != 3) return 64;
    signal(SIGPIPE, SIG_IGN);
    const bool qwen = std::string(argv[1]) == "qwen3";
    const std::string dir = argv[2];
    voice::SpeechRecognizer sense;
    voice::QwenRecognizer recognizer;
    std::string error;
    const bool loaded =
        qwen ? recognizer.load(clip::qwen_files(dir), voice::cpu_threads(), &error)
             : sense.load(clip::wide(dir + "/model.int8.onnx"), clip::wide(dir + "/tokens.txt"), -1,
                          voice::cpu_threads(), &error);
    if (!loaded) {
        std::fprintf(stderr, "clip_inprocess: %s\n", error.c_str());
        return 1;
    }
    for (;;) {
        std::uint32_t request[2];
        if (!clip::read_exact(0, request, sizeof(request))) return 0;
        std::vector<float> samples(request[1]);
        if (!clip::read_exact(0, samples.data(), samples.size() * sizeof(float))) return 1;
        std::string all, text;
        bool ok = true;
        if (request[0] == clip::kStream) {
            recognizer.start(voice::Language::kAuto);
            for (std::size_t end = clip::kStep; ok && end <= samples.size(); end += clip::kStep) {
                ok = recognizer.partial(samples.data(), end, &text, &error);
                all += text + "\n";
            }
            ok = ok && recognizer.finish(samples.data(), samples.size(), &text, &error);
        } else if (qwen) {
            ok = recognizer.transcribe(samples.data(), samples.size(), voice::Language::kAuto, &text, &error);
        } else {
            ok = sense.transcribe(samples.data(), samples.size(), voice::Language::kAuto,
                                  request[0] != clip::kPlain, &text, &error);
        }
        all += text;
        const std::uint32_t head[2] = {ok ? 1u : 0u, static_cast<std::uint32_t>(all.size())};
        if (!clip::write_exact(1, head, sizeof(head)) || !clip::write_exact(1, all.data(), all.size())) return 1;
    }
}
