// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// OwnVoiceGate (cxxime/own_voice.h) without a model, in place of the model's half of
// engine/src/own_voice.cc: the user is who speaks with positive samples, everybody else has
// negative ones and is muted.

#include <algorithm>
#include <chrono>
#include <memory>
#include <thread>

#include <cxxime/own_voice.h>

#include "fake_own_voice.h"

namespace fake {

OwnVoice& own_voice() {
    static OwnVoice state;
    return state;
}

void reset_own_voice() {
    OwnVoice& state = own_voice();
    state.load_fails = state.run_fails = state.hold_run = false;
    state.loads = state.runs = state.running = state.interrupts = 0;
}

}  // namespace fake

namespace cxxime {
namespace voice {

struct OwnVoiceGate::Impl {
    bool loaded = false;
};

OwnVoiceGate::OwnVoiceGate() : impl_(std::make_unique<Impl>()) {}
OwnVoiceGate::~OwnVoiceGate() = default;
bool OwnVoiceGate::loaded() const { return impl_->loaded; }
void OwnVoiceGate::unload() { impl_->loaded = false; }

bool OwnVoiceGate::load(const std::wstring&, int, std::string* error) {
    ++fake::own_voice().loads;
    impl_->loaded = !fake::own_voice().load_fails;
    if (!impl_->loaded && error) *error = "made-up speaker model error";
    return impl_->loaded;
}

GateResult OwnVoiceGate::run(const std::vector<float>&, const std::vector<float>& recording, const GateOptions&,
                             const std::function<bool()>& cancelled, std::vector<float>* gated, std::string* error) {
    fake::OwnVoice& state = fake::own_voice();
    ++state.runs;
    ++state.running;
    while (state.hold_run && !(cancelled && cancelled())) std::this_thread::sleep_for(std::chrono::milliseconds(1));
    --state.running;
    if (cancelled && cancelled()) return GateResult::kCancelled;
    if (state.run_fails || !impl_->loaded) {
        if (error) *error = impl_->loaded ? "made-up speaker error" : "not loaded";
        return GateResult::kFailed;
    }
    std::vector<float> kept = recording;
    for (float& value : kept) value = std::max(value, 0.0f);
    if (std::none_of(kept.begin(), kept.end(), [](float value) { return value > 0; })) return GateResult::kNotFound;
    *gated = std::move(kept);
    return GateResult::kOk;
}

void OwnVoiceGate::interrupt() { ++fake::own_voice().interrupts; }

}  // namespace voice
}  // namespace cxxime
