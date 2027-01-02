// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// 高级选词 in a terminal: the downloaded model may be asked, a plugin not, also when the settings choose the plugin
// while the question for the model waits. Over the real dictionaries, SessionManager and host with the made-up plugin;
// the built-in model is fake_laya_rerank.cc, without which nobody would ask 高级选词.

#include "world_support.h"

#include <sys/stat.h>

#include <atomic>

#include <json.hpp>

#include "plugin_host.h"
#include "plugin_manifest.h"
#include "uni_scorer.h"

namespace {

using namespace world_support;
namespace plugin = cxxime::plugin;
using nlohmann::json;

constexpr std::uint64_t kCapabilities = kMacCapabilities | cxxime::kClientCapabilityCandidateRefresh;

void run() {
    WorldOptions options;
    options.tweak = [](cxxime::Config& config) {
        config.laya.rank = true;
        config.uni.enable = true;
        config.uni.device = "cpu";
        config.uni.choice.enable = true;
        config.uni.correct.enable = true;
        config.english.word_mode = true;
        config.laya.continuation_delay_ms = 1000;
        config.plugins.enable = true;
        config.plugins.convert = "p";  // so that it runs before it is chosen
    };
    World world(options);
    const std::string record = world.user_dir() + "/record";
    const std::string plugins = world.user_dir() + "/plugins";
    CHECK(::mkdir(plugins.c_str(), 0700) == 0 && ::mkdir((plugins + "/p").c_str(), 0700) == 0);
    const json manifest = {{"protocol", 0},
                           {"name", "p"},
                           {"version", "1"},
                           {"command", {FAKE_PLUGIN}},
                           {"capabilities", {"rank", "convert", "correct"}},
                           {"env", {{"FAKE_RECORD", record}}}};
    CHECK(write_file(plugins + "/p/plugin.json", manifest.dump()));
    const plugin::HostOptions host_options = plugin::HostOptions::for_user();
    plugin::Manifest loaded;
    std::string error, program;
    CHECK(plugin::load_manifest(host_options.plugins_dir, "p", &loaded, &error));
    CHECK(plugin::resolve_command(loaded, "", &program, &error));
    CHECK(plugin::grant_consent(host_options.consent_path, loaded, program));

    plugin::Host host(host_options);
    host.configure(world.config()->plugins);
    SessionManager& mgr = world.mgr();
    mgr.set_plugin_host(&host);
    std::atomic<int> scored{0};
    ScoreModel model;
    model.ready = [] { return true; };
    model.score = [&](const cxxime::Config&, cxxime::uni::Lora, cxxime::uni::Prompt, std::vector<std::string>, int,
                      std::function<void(cxxime::uni::Scores)>) {
        ++scored;
        return false;
    };
    mgr.set_score_model(model, world.config());
    CHECK(mgr.apply_config(world.config()));
    mgr.start_background_continuation([](std::uint32_t) -> std::function<void()> { return [] {}; });
    host.start(plugin::Capability::kConvert);
    CHECK(wait_for([&] { return host.ready(plugin::Capability::kConvert); }, 20000));

    const auto open = [&](Typist& t, const char* context, bool plugins_allowed) {
        CHECK(mgr.set_plugins_allowed(t.id(), plugins_allowed));
        CHECK(zhiyi::mac::dispatch_set_context(mgr, t.id(), context, cxxime::kContextTextRead) == cxxime::IPCStatus::OK);
        zhiyi::mac::dispatch_set_language(mgr, t.id(), cxxime::LanguageCommand::kEnglish);
    };
    Typist terminal(mgr, kCapabilities);
    open(terminal, "in the terminal", false);
    terminal.text("hel");
    CHECK(wait_for([&] { return scored == 1; }, 10000));  // the downloaded model is asked there
    terminal.key(VK_ESCAPE);

    terminal.text("wor");
    auto config = std::make_shared<cxxime::Config>(*world.config());
    config->plugins.advanced_rank = "p";
    config->plugins.correct = "p";
    host.configure(config->plugins);
    CHECK(mgr.apply_config(config));
    CHECK(scored == 1);  // the question was still waiting

    // One worker asks in the order the questions are due: with this one the terminal's has had its turn.
    Typist other(mgr, kCapabilities);
    open(other, "in a window", true);
    other.text("wor");
    CHECK(wait_for([&] { return read_file(record).find("in a window") != std::string::npos; }, 20000));
    CHECK(read_file(record).find("in the terminal") == std::string::npos);
    CHECK(scored == 1);
    other.key(VK_ESCAPE);

    // With the plugin chosen from the start: nothing from a terminal or a private box, neither for 改错.
    const auto may_correct = [&](const Typist& t) {
        bool may = true, traditional = false;
        std::string after;
        CHECK(mgr.correction_session(t.id(), &may, &traditional, &after));
        return may;
    };
    CHECK(!may_correct(terminal) && may_correct(other));
    terminal.key(VK_ESCAPE);
    terminal.text("wor");
    Typist secret(mgr, kCapabilities);
    open(secret, "", true);
    CHECK(zhiyi::mac::dispatch_set_context(mgr, secret.id(), "in a private box", cxxime::kContextPrivate) ==
          cxxime::IPCStatus::OK);
    secret.text("wor");
    CHECK(!may_correct(secret));
    Typist last(mgr, kCapabilities);
    open(last, "in the last window", true);
    last.text("wor");
    CHECK(wait_for([&] { return read_file(record).find("in the last window") != std::string::npos; }, 20000));
    const std::string all = read_file(record);
    std::size_t asked = 0;
    for (std::size_t at = 0; (at = all.find("\"method\":\"rank\"", at)) != std::string::npos; ++at) ++asked;
    CHECK(asked == 2);  // of the two windows
    CHECK(all.find("in the terminal") == std::string::npos && all.find("in a private box") == std::string::npos);
    CHECK(scored == 1);

    host.stop();
    mgr.stop_background_continuation();
    mgr.set_plugin_host(nullptr);
}

}  // namespace

int main() {
    const int skipped = init_world_tests("zhiyi-plugin-choice");
    if (skipped != 0) return skipped;
    run();
    if (test_support::failures().load() != 0) {
        std::printf("%d check(s) failed; files kept in %s\n", test_support::failures().load(), root().c_str());
        return 1;
    }
    test_support::remove_tree(root());
    std::printf("whom a waiting question goes to: ok\n");
    return 0;
}
