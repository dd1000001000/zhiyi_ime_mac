// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A stand-in for zhiyi-asr-worker for the tests of the voice model's trial run
// (Sources/Core/SpeechTrial.swift): the worker's own loop (mac/voice/worker/worker_loop.cc, as it
// is) over a made-up recognizer. The "model" file says how it behaves ("load-fail",
// "transcribe-fail", "hang"), and what it was asked goes to <model>.log. Every recording is
// compared with the sound voice::time_recognition makes: build_settings.sh takes that loop out of
// engine/src/voice_recognizer.cc (trial_sound.inc).

#include <unistd.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <string>
#include <vector>

#include <cxxime/voice_recognizer.h>

#include "worker_loop.h"

namespace {

namespace asr = zhiyi::asr;

std::vector<float> windows_sound() {
    using cxxime::voice::kSampleRate;
    using cxxime::voice::kTimedSeconds;
    constexpr double kPi = 3.14159265358979323846;
#include "trial_sound.inc"
    return sound;
}

class Backend : public asr::Backend {
public:
    asr::Result load(std::uint32_t kind, int threads, int gpu_device,
                     const std::vector<std::string>& files) override {
        log_ = files.empty() ? std::string() : files[0] + ".log";
        std::ifstream file(files.empty() ? std::string() : files[0]);
        std::getline(file, mode_);
        std::string line = "load " + std::to_string(kind) + " " + std::to_string(threads) + " " +
                           std::to_string(gpu_device) + " " + std::to_string(getpid());
        for (const std::string& name : files) line += " " + name;
        log(line);
        if (mode_ == "hang") sleep(60);
        return result(mode_ != "load-fail");
    }
    asr::Result transcribe(std::uint32_t language, bool itn, const std::vector<float>& samples) override {
        const std::vector<float> sound = windows_sound();
        double difference = samples.size() > sound.size() ? 1.0 : 0.0;
        for (std::size_t i = 0; i < std::min(samples.size(), sound.size()); ++i) {
            difference = std::max(difference, static_cast<double>(std::fabs(samples[i] - sound[i])));
        }
        log("transcribe " + std::to_string(language) + " " + (itn ? "1" : "0") + " " +
            std::to_string(samples.size()) + (difference < 1e-6 ? " same" : " different"));
        usleep(2000);
        return result(mode_ != "transcribe-fail");
    }
    asr::Result start(std::uint32_t) override { return result(false); }
    asr::Result partial(const std::vector<float>&) override { return result(false); }
    asr::Result finish(const std::vector<float>&) override { return result(false); }

private:
    static asr::Result result(bool ok) { return {ok, "", ok ? "" : "made up"}; }
    void log(const std::string& line) { std::ofstream(log_, std::ios::app) << line << "\n"; }

    std::string log_;
    std::string mode_;
};

}  // namespace

int main() {
    Backend backend;
    asr::serve(backend);
}
