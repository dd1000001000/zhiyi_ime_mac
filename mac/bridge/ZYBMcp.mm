// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Settings changed by an AI app (docs/settings-mcp.md) in the input method's process: McpService
// (server/src/mcp_service.h) wired as ServerApp wires it. zhiyi-mcp and the Playground page ask it over
// the control channel (kMcpRequest, ZYBControl.mm); its record of changes travels in a backup. A change
// goes through the settings writer, whose apply handler publishes it as any other.
#import "ZYBInternal.h"

#include <chrono>
#include <utility>

#include <cxxime/data_path.h>
#include <cxxime/glossary.h>
#include <cxxime/gpu_adapters.h>

#include "installed_models.h"
#include "mcp_service.h"
#include "models_settings.h"

namespace zyb {

namespace {

// No card tests: a Mac has one graphics processor to choose (settings/gpu_adapters_mac.cc).
cxxime::settings::models_page::ModelFacts installed_models() {
    namespace models_page = cxxime::settings::models_page;
    models_page::ModelFacts facts;
    facts.translator = models_page::installed_translator();
    facts.voice[0] = models_page::installed_voice_model(false);
    facts.voice[1] = models_page::installed_voice_model(true);
    facts.voice_model_id = models_page::voice_model_id();
    facts.translator_model_id = models_page::translator_model_id();
    return facts;
}

}  // namespace

void Core::start_mcp(const std::function<bool()>& light_mode) {
    McpService::Environment mcp;
    mcp.default_config = cxxime::data_path("default.json");
    mcp.history_file = cxxime::user_data_path("ai_changes.json");
    mcp.schemes_folder = cxxime::user_data_path("schemes");
    const cxxime::plugin::HostOptions plugins = cxxime::plugin::HostOptions::for_user();
    mcp.plugins_folder = plugins.plugins_dir;
    mcp.plugin_consents = plugins.consent_path;
    mcp.skins = cxxime::default_skin_roots();
    mcp.models = &installed_models;
    mcp.voice_cards = [](int) { return std::vector<cxxime::GpuAdapter>(); };
    mcp.translator_cards = [](int min_memory_mb) { return cxxime::list_translator_gpus(min_memory_mb); };
    mcp.remember_used_card = [](const std::string&, const cxxime::GpuAdapter&, const std::string&) {};
    mcp.glossary_installed = [](const std::string& source, const std::string& target) {
        cxxime::GlossaryHeader header;
        return cxxime::Glossary::read_header(cxxime::glossary_pack_path(source, target), &header);
    };
    mcp.typing_language = [this] { return mgr_.typing_language(); };
    mcp.windows_light = light_mode;
    mcp.settings_changed = [this] { post_input_state_notification(); };
    mcp.now = &std::chrono::steady_clock::now;
    mcp_ = std::make_unique<McpService>(&writer_, std::move(mcp));
}

}  // namespace zyb
