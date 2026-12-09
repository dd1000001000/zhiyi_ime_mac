// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// SpeechDetector (cxxime/voice_recognizer.h) without a model, in place of
// engine/src/voice_recognizer.cc: a window is speech when its mean size is over 0.2, and speech
// was heard after 8 such windows in a row. Also that file's two small functions.

#include <chrono>
#include <cmath>
#include <memory>
#include <thread>

#include <cxxime/voice_recognizer.h>

#include "fake_detector.h"

namespace fake {

Detector& detector() {
    static Detector state;
    return state;
}

}  // namespace fake

namespace cxxime {
namespace voice {

struct SpeechDetector::Impl {
    int run = 0;
    bool heard = false;
};

SpeechDetector::SpeechDetector() = default;
SpeechDetector::~SpeechDetector() = default;

bool SpeechDetector::loaded() const { return impl_ != nullptr; }

bool SpeechDetector::load(const std::wstring&, std::string* error) {
    fake::Detector& state = fake::detector();
    ++state.loading;
    while (state.hold_load) std::this_thread::sleep_for(std::chrono::milliseconds(1));
    --state.loading;
    if (state.load_fails) {
        if (error) *error = "made-up detector error";
        return false;
    }
    ++state.loads;
    impl_ = std::make_unique<Impl>();
    return true;
}

void SpeechDetector::reset() {
    ++fake::detector().resets;
    fake::detector().windows = 0;
    if (impl_) *impl_ = Impl();
}

bool SpeechDetector::accept(const float* window) {
    ++fake::detector().windows;
    if (!impl_) return false;
    double sum = 0;
    for (std::size_t i = 0; i < kVadWindow; ++i) sum += std::fabs(window[i]);
    const bool speaking = sum / kVadWindow > 0.2;
    impl_->run = speaking ? impl_->run + 1 : 0;
    if (impl_->run >= 8) impl_->heard = true;
    return speaking;
}

bool SpeechDetector::heard() const { return impl_ && impl_->heard; }

Language parse_language(const std::string& name) {
    return name == "zh"    ? Language::kMandarin
           : name == "en"  ? Language::kEnglish
           : name == "yue" ? Language::kCantonese
                           : Language::kAuto;
}

int cpu_threads() { return 2; }

}  // namespace voice
}  // namespace cxxime
