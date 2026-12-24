// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// cxxime/gpu_adapters.h on macOS (engine/src/gpu_adapters.cc is the Windows one). A Mac has one graphics
// processor to choose, and only for the offline translator: llama-server runs on Metal, voice input on the
// processor. The settings program offers the same (mac/settings LearningLogic.swift).

#include <cxxime/gpu_adapters.h>

#include <cxxime/machine_translation.h>

namespace cxxime {

std::vector<GpuAdapter> list_gpu_adapters(std::uint64_t) { return {}; }

std::vector<GpuAdapter> list_translator_gpus(std::uint64_t) {
    GpuAdapter metal;
    metal.name = metal.key = mt::kMetalDevice;
    return {metal};
}

const GpuAdapter* find_gpu_adapter(const std::vector<GpuAdapter>& adapters, const std::string& key) {
    for (const GpuAdapter& adapter : adapters) {
        if (adapter.key == key) return &adapter;
    }
    return nullptr;
}

}  // namespace cxxime
