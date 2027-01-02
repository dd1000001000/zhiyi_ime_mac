// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A macOS build without offline translation (-DZHIYI_TRANSLATION=OFF, cmake/ZhiyiMacos.cmake):
// machine_translator.cc is not built. (The engine's machine_translation.cc is: the advanced model shares code
// with it.) SessionManager asks MachineTranslator for translations only when config.mt_enable is set and a device is
// named; here it never has any, and nothing is started.
// machine_translator.h is used as it is (the members it declares are never touched: there is no
// thread).

#include "machine_translator.h"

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

void MachineTranslator::request(std::vector<cxxime::mt::Item>, std::string, Provider, cxxime::mt::PosLabels,
                                std::optional<Glosses>, Shown) {}

// "Translate everything with the model": never ready here, so the language packs translate as without the switch.
bool MachineTranslator::ready(const Provider&) { return false; }

void MachineTranslator::leave_to_pack(const std::vector<cxxime::mt::Item>&, const std::string&, Provider) {}

void MachineTranslator::forget_expired() {}

void MachineTranslator::stop() {}

void MachineTranslator::unload() {}
