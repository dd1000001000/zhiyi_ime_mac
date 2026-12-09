// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// zhiyi-asr-worker (Contents/Helpers/zhiyi-asr-worker): voice input's recognizers in a process of
// their own, run by the input method's proxy (../remote_recognizer.cc) over stdin and stdout
// (../asr_protocol.h). It never opens a microphone and reads only the model files it is given.
// ONNX Runtime is opened as @rpath/libonnxruntime.dylib: Contents/Frameworks.
//
//   zhiyi-asr-worker             serves the proxy (worker_loop.h)
//   zhiyi-asr-worker --selftest  whether ONNX Runtime can be opened (packaging checks)

#include <cstdio>
#include <cstring>
#include <memory>

#include <cxxime/qwen_asr.h>
#include <cxxime/voice_recognizer.h>
#include <zhiyi/unicode.h>

#include "../asr_protocol.h"
#include "laya/reranker.h"  // load_onnx_runtime
#include "worker_loop.h"

namespace {

namespace asr = zhiyi::asr;
namespace voice = cxxime::voice;

voice::Language language_of(std::uint32_t value) {
    return value <= static_cast<std::uint32_t>(voice::Language::kCantonese)
               ? static_cast<voice::Language>(value)
               : voice::Language::kAuto;
}

class Recognizers : public asr::Backend {
public:
    asr::Result load(std::uint32_t kind, int threads, int gpu_device,
                     const std::vector<std::string>& files) override {
        sense_.reset();
        qwen_.reset();
        std::vector<std::wstring> wide;
        for (const std::string& file : files) wide.push_back(zhiyi::platform::utf8_to_wide(file));
        asr::Result result;
        if (kind == asr::kSenseVoice && wide.size() == 2) {
            auto sense = std::make_unique<voice::SpeechRecognizer>();
            result.ok = sense->load(wide[0], wide[1], gpu_device, threads, &result.error);
            if (result.ok) sense_ = std::move(sense);
        } else if (kind == asr::kQwen && wide.size() == 5) {
            auto qwen = std::make_unique<voice::QwenRecognizer>();
            result.ok = qwen->load({wide[0], wide[1], wide[2], wide[3], wide[4]}, threads, &result.error);
            if (result.ok) qwen_ = std::move(qwen);
        } else {
            result.error = "unknown model kind";
        }
        return result;
    }

    asr::Result transcribe(std::uint32_t language, bool itn, const std::vector<float>& samples) override {
        asr::Result result;
        if (sense_) {
            result.ok = sense_->transcribe(samples.data(), samples.size(), language_of(language), itn,
                                           &result.text, &result.error);
        } else if (qwen_) {
            result.ok = qwen_->transcribe(samples.data(), samples.size(), language_of(language),
                                          &result.text, &result.error);
        } else {
            result.error = "model not loaded";
        }
        return result;
    }

    asr::Result start(std::uint32_t language) override {
        if (!qwen_) return {false, {}, "no text while speaking with this model"};
        qwen_->start(language_of(language));
        return {true, {}, {}};
    }

    asr::Result partial(const std::vector<float>& samples) override { return step(samples, false); }
    asr::Result finish(const std::vector<float>& samples) override { return step(samples, true); }

private:
    asr::Result step(const std::vector<float>& samples, bool final) {
        if (!qwen_) return {false, {}, "no text while speaking with this model"};
        asr::Result result;
        result.ok = final ? qwen_->finish(samples.data(), samples.size(), &result.text, &result.error)
                          : qwen_->partial(samples.data(), samples.size(), &result.text, &result.error);
        return result;
    }

    std::unique_ptr<voice::SpeechRecognizer> sense_;
    std::unique_ptr<voice::QwenRecognizer> qwen_;
};

}  // namespace

int main(int argc, char** argv) {
    if (argc == 2 && std::strcmp(argv[1], "--selftest") == 0) {
        std::string why;
        if (!laya::load_onnx_runtime(&why)) {
            std::fprintf(stderr, "zhiyi-asr-worker: %s\n", why.c_str());
            return 1;
        }
        std::printf("zhiyi-asr-worker: ONNX Runtime opened\n");
        return 0;
    }
    if (argc != 1) {
        std::fprintf(stderr, "usage: zhiyi-asr-worker [--selftest]\n");
        return 64;
    }
    // Never destroyed: serve() ends the process, possibly while a recognizer is at work.
    static Recognizers* recognizers = new Recognizers;
    asr::serve(*recognizers);
}
