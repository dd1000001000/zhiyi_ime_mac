// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A macOS build without offline translation (-DZHIYI_TRANSLATION=OFF, cmake/ZhiyiMacos.cmake):
// neither the engine's machine_translation.cc nor machine_translator.cc is built. SessionManager asks MachineTranslator for translations only when
// config.mt_enable is set and a device is named; here it never has any, and nothing is started.
// machine_translator.h is used as it is (the members it declares are never touched: there is no
// thread).

#include "machine_translator.h"

namespace cxxime {
namespace mt {

// Declared in cxxime/machine_translation.h, defined in the engine's machine_translation.cc
// (not built here). Nothing is worth translating without a translator.
bool translatable(const std::string&) { return false; }

}  // namespace mt
}  // namespace cxxime

MachineTranslator& MachineTranslator::instance() {
    static MachineTranslator translator;
    return translator;
}

MachineTranslator::~MachineTranslator() = default;

void MachineTranslator::set_callback(Callback) {}

// A translate plugin needs the plugin host, which only machine_translator.cc calls.
void MachineTranslator::set_plugin_host(cxxime::plugin::Host*) {}

bool MachineTranslator::cached(const std::string&, const std::string&, const std::string&,
                               const cxxime::mt::PosLabels&, const std::string&, std::string*) {
    return false;
}

void MachineTranslator::request(std::vector<cxxime::mt::Item>, std::string, Provider, cxxime::mt::PosLabels) {}

void MachineTranslator::stop() {}

void MachineTranslator::unload() {}
