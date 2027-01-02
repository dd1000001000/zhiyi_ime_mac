// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What a client's session gives a model plugin, over the real dictionaries, SessionManager and
// host with the made-up plugin (fake_plugin.cc), which records every line it receives: nothing
// until the shell says the client is not a terminal (set_plugins_allowed), nothing from a private
// box, and word choice and next words from the others. Then 混输 with the plugin as the user's own model.

#include "world_support.h"

#include <sys/stat.h>

#include <json.hpp>

#include "own_model.h"
#include "plugin_host.h"
#include "plugin_manifest.h"
#include "plugin_text.h"
#include "word_list_service.h"
#include <cxxime/word_list_control.h>

namespace {

using namespace world_support;
namespace plugin = cxxime::plugin;
using nlohmann::json;

constexpr std::uint64_t kCapabilities = kMacCapabilities | cxxime::kClientCapabilityCandidateRefresh |
                                        cxxime::kClientCapabilityNextWords;

void run() {
    WorldOptions options;
    options.tweak = [](cxxime::Config& config) {
        config.plugins.enable = true;
        config.plugins.rank = "p";
        config.plugins.next = "p";
        // Issue #95: each switch governs its plugin too, so the rank plugin needs laya.rank on.
        config.laya.rank = true;
        config.laya.next_words = true;
    };
    World world(options);
    const std::string record = world.user_dir() + "/record";
    const std::string plugins = world.user_dir() + "/plugins";
    CHECK(::mkdir(plugins.c_str(), 0700) == 0 && ::mkdir((plugins + "/p").c_str(), 0700) == 0);
    const json manifest = {{"protocol", 0},
                           {"name", "p"},
                           {"version", "1"},
                           {"command", {FAKE_PLUGIN}},
                           {"capabilities", {"rank", "next"}},
                           {"env", {{"FAKE_RECORD", record}}}};
    CHECK(write_file(plugins + "/p/plugin.json", manifest.dump()));

    const plugin::HostOptions host_options = plugin::HostOptions::for_user();
    // Never the folder the system may empty.
    CHECK(host_options.consent_path.rfind(world.user_dir(), 0) == 0);
    CHECK(host_options.data_dir.rfind(world.user_dir(), 0) == 0);
    plugin::Manifest loaded;
    std::string error, program;
    CHECK(plugin::load_manifest(host_options.plugins_dir, "p", &loaded, &error));
    CHECK(plugin::resolve_command(loaded, "", &program, &error));
    CHECK(plugin::grant_consent(host_options.consent_path, loaded, program));

    plugin::Host host(host_options);
    host.set_context_caps(world.config()->context);
    host.configure(world.config()->plugins);
    SessionManager& mgr = world.mgr();
    mgr.set_plugin_host(&host);
    mgr.start_background_continuation([](std::uint32_t) -> std::function<void()> { return [] {}; });
    host.start(plugin::Capability::kRank);
    CHECK(wait_for([&] { return host.ready(plugin::Capability::kRank); }, 20000));

    // What the plugin was asked since the last call.
    std::size_t seen = 0;
    const auto asked = [&](const char* method) {
        const std::string all = read_file(record);
        return all.find(std::string("\"method\":\"") + method + "\"", seen) != std::string::npos;
    };
    const auto forget = [&] { seen = read_file(record).size(); };

    Typist t(mgr, kCapabilities);
    CHECK(zhiyi::mac::dispatch_set_context(mgr, t.id(), "\xE4\xBD\xA0\xE5\xA5\xBD", cxxime::kContextTextRead) ==
          cxxime::IPCStatus::OK);
    const auto type_and_commit = [&] {
        t.text("nihao");
        std::this_thread::sleep_for(std::chrono::milliseconds(300));
        t.key(VK_SPACE);
        std::this_thread::sleep_for(std::chrono::milliseconds(300));
        t.key(VK_ESCAPE);
    };

    // A terminal, or a shell that has said nothing: no plugin gets anything.
    forget();
    type_and_commit();
    CHECK(!asked("rank") && !asked("next"));
    CHECK(!mgr.voice_plugin_allowed(t.id()));
    CHECK(mgr.set_plugins_allowed(t.id(), false));
    type_and_commit();
    CHECK(!asked("rank") && !asked("next"));

    CHECK(mgr.set_plugins_allowed(t.id(), true));
    CHECK(mgr.voice_plugin_allowed(t.id()));
    forget();
    t.text("nihao");
    CHECK(wait_for([&] { return asked("rank"); }, 10000));
    t.key(VK_SPACE);
    CHECK(wait_for([&] { return asked("next"); }, 10000));
    t.key(VK_ESCAPE);

    // Windows 1.9.6: an alternative of the user's own list is on the page, and no plugin is told of it.
    {
        const std::string file = world.user_dir() + "/followers.zyf";
        CHECK(write_file(file, "你好\t你好哇哇\n"));
        cxxime::WordListControlRequest import;
        import.operation = cxxime::WordListOperation::kImport;
        import.name = "f";
        import.followers_path = file;
        std::string payload, answer;
        cxxime::WordListControlResult result;
        CHECK(cxxime::encode_word_list_request(import, &payload) && WordListService(&mgr).handle_request(payload, &answer) &&
              cxxime::decode_word_list_result(answer, &result) && result.succeeded);
        mgr.wait_for_word_lists();
    }
    CHECK(zhiyi::mac::dispatch_set_context(mgr, t.id(), "\xE5\xA5\xBD", cxxime::kContextTextRead) == cxxime::IPCStatus::OK);
    forget();
    t.text("nihao");
    bool on_page = false;
    for (const auto& item : t.last().presentation.candidates.items) on_page |= item.text == "你好哇哇";
    CHECK(on_page);
    CHECK(wait_for([&] { return asked("rank"); }, 10000));
    t.key(VK_SPACE);
    CHECK(wait_for([&] { return asked("next"); }, 10000));
    CHECK(read_file(record).find("哇哇") == std::string::npos);
    t.key(VK_ESCAPE);

    // A password box, or any private one.
    CHECK(zhiyi::mac::dispatch_set_context(mgr, t.id(), "", cxxime::kContextPrivate) == cxxime::IPCStatus::OK);
    CHECK(!mgr.voice_plugin_allowed(t.id()));
    std::this_thread::sleep_for(std::chrono::milliseconds(300));
    forget();
    type_and_commit();
    CHECK(!asked("rank") && !asked("next"));

    // Back in an ordinary box, then the client turns out to be a terminal.
    CHECK(zhiyi::mac::dispatch_set_context(mgr, t.id(), "a", cxxime::kContextTextRead) == cxxime::IPCStatus::OK);
    CHECK(mgr.set_plugins_allowed(t.id(), false));
    std::this_thread::sleep_for(std::chrono::milliseconds(300));
    forget();
    type_and_commit();
    CHECK(!asked("rank") && !asked("next"));
    CHECK(!mgr.set_plugins_allowed(0xFFFFFFFFu, true));

    host.stop();
    mgr.stop_background_continuation();
    mgr.set_plugin_host(nullptr);
}

// 混输 written by the user's own model: its sentence takes the place of the engine's, in the script that is typed; one that
// does not read as the keys is counted; and the hint row says why when it does not work.
void run_mixed() {
    WorldOptions options;
    options.tweak = [](cxxime::Config& config) {
        CHECK(config.load_user_json(R"({"playground": {"uni": {"enable": true}}, "ui": {"language": "zh-CN"},)"
                                    R"("languages": {"cycle": ["zh_hans", "en", "mixed"]}})"));
        config.ui_language = "zh-CN";
        config.plugins.enable = true;
        config.plugins.convert = "p";
    };
    World world(options);
    const std::string record = world.user_dir() + "/record";
    const std::string plugins = world.user_dir() + "/plugins";
    CHECK(::mkdir(plugins.c_str(), 0700) == 0 && ::mkdir((plugins + "/p").c_str(), 0700) == 0);
    const json lines = {{"nihao", "拟好"}, {"womenxuexi", "我們學習"}, {"tamenlaile", "他们来了"}, {"xiexie", "再见"},
                        {"wenzhengming", "文徵明"}};
    const json manifest = {{"protocol", 0},
                           {"name", "p"},
                           {"version", "1"},
                           {"command", {FAKE_PLUGIN}},
                           {"capabilities", {"convert"}},
                           {"env", {{"FAKE_RECORD", record}, {"FAKE_CONVERT", lines.dump()}}}};
    CHECK(write_file(plugins + "/p/plugin.json", manifest.dump()));
    const plugin::HostOptions host_options = plugin::HostOptions::for_user();
    plugin::Manifest loaded;
    std::string error, program;
    CHECK(plugin::load_manifest(host_options.plugins_dir, "p", &loaded, &error));
    CHECK(plugin::resolve_command(loaded, "", &program, &error));
    CHECK(plugin::grant_consent(host_options.consent_path, loaded, program));

    plugin::Host host(host_options);
    host.configure(world.config()->plugins);
    OwnModel own(host);
    SessionManager& mgr = world.mgr();
    mgr.set_plugin_host(&host);
    mgr.set_own_model(&own);
    CHECK(mgr.apply_config(world.config()));
    mgr.wait_for_resource_warm_up();
    mgr.start_background_continuation([](std::uint32_t) -> std::function<void()> { return [] {}; });
    const auto asked = [&] {
        const std::string all = read_file(record);
        std::size_t count = 0;
        for (std::size_t at = 0; (at = all.find("\"method\":\"convert\"", at)) != std::string::npos; ++at) ++count;
        return count;
    };

    Typist t(mgr, kCapabilities | cxxime::kClientCapabilityLongText);
    CHECK(mgr.set_plugins_allowed(t.id(), true));
    CHECK(zhiyi::mac::dispatch_set_context(mgr, t.id(), "", cxxime::kContextTextRead | cxxime::kContextNewInputBox) ==
          cxxime::IPCStatus::OK);
    zhiyi::mac::dispatch_set_language(mgr, t.id(), cxxime::LanguageCommand::kMixedTyping);
    CHECK(t.refresh().ime_status.mixed_typing());
    const auto unused = [&] {
        const json status = json::parse(host.status_json())["p"];
        return status.contains("unused") ? status["unused"]["convert"].value("count", 0) : 0;
    };
    // The engine's sentence is there first and may be the same.
    const auto line = [&](const std::string& keys, const std::string& wanted, int of_no_use = 0) {
        const std::size_t before = asked();
        t.text(keys);
        t.key(VK_TAB);
        CHECK(wait_for([&] { return asked() == before + 1; }, 10000));
        CHECK(wait_for([&] { return unused() == of_no_use; }, 10000));
        const bool came = wait_for([&] { return t.refresh().preedit == wanted; }, 10000);
        if (!came) std::printf("  %s: %s\n", keys.c_str(), t.last().preedit.c_str());
        t.key(VK_ESCAPE);
        t.key(VK_ESCAPE);
        return came;
    };
    CHECK(line("nihao", "拟好"));
    CHECK(line("women xuexi", "我们学习"));  // answered in Traditional
    CHECK(line("tamen laile", "他们来了"));
    CHECK(line("wenzhengming", "文徵明"));  // Simplified already: 徵 stays (Windows writes 征)

    // 再见 for "xiexie": the engine's sentence stays, and the plugin's author is told.
    CHECK(line("xiexie", "谢谢", 1));

    // Only an answer in Traditional is changed: characters both scripts have stay in a Simplified one.
    CHECK(plugin::simplified_answer("這個軟體裡面沒有") == "这个软体里面没有");
    CHECK(plugin::simplified_answer("徵求") == "征求");
    for (const char* right : {"乾隆皇后在后面", "慰藉", "你好 hello 😀", "他说「後」是繁体字", "文徵明是明代人", "我爱吃菜薹", ""}) {
        CHECK(plugin::simplified_answer(right) == right);
    }

    // A terminal gives it nothing.
    CHECK(mgr.set_plugins_allowed(t.id(), false));
    const std::size_t before = asked();
    t.text("nihao");
    t.key(VK_TAB);
    std::this_thread::sleep_for(std::chrono::milliseconds(300));
    CHECK(asked() == before && t.refresh().mixed && t.last().mixed->trouble.empty());
    t.key(VK_ESCAPE);
    t.key(VK_ESCAPE);
    CHECK(mgr.set_plugins_allowed(t.id(), true));

    // Its consent is gone: said in the hint row while the engine writes the line.
    CHECK(write_file(host_options.consent_path, "{}"));
    auto config = std::make_shared<cxxime::Config>(*world.config());
    config->plugins.generation = 1;
    host.configure(config->plugins);
    CHECK(mgr.apply_config(config));
    t.text("nihao");
    CHECK(wait_for([&] { return t.refresh().mixed && t.last().mixed->trouble == "⚠ p：插件没有运行"; }, 10000));
    t.key(VK_ESCAPE);

    host.stop();
    own.stop();
    mgr.stop_background_continuation();
    mgr.set_own_model(nullptr);
    mgr.set_plugin_host(nullptr);
}

// The plugin starts for longer than the user waits: the engine's sentence stays and the hint row says that it is
// starting. The next sentence is its own.
void run_slow_start() {
    WorldOptions options;
    options.tweak = [](cxxime::Config& config) {
        CHECK(config.load_user_json(R"({"playground": {"uni": {"enable": true}},)"
                                    R"("languages": {"cycle": ["zh_hans", "en", "mixed"]}})"));
        config.plugins.enable = true;
        config.plugins.convert = "p";
        config.uni.own_model.timeout_ms = 300;
    };
    World world(options);
    const std::string plugins = world.user_dir() + "/plugins";
    CHECK(::mkdir(plugins.c_str(), 0700) == 0 && ::mkdir((plugins + "/p").c_str(), 0700) == 0);
    const json lines = {{"nihao", "拟好"}};
    const json manifest = {{"protocol", 0},
                           {"name", "p"},
                           {"version", "1"},
                           {"command", {FAKE_PLUGIN}},
                           {"capabilities", {"convert"}},
                           {"env", {{"FAKE_START_MS", "2500"}, {"FAKE_CONVERT", lines.dump()}}}};
    CHECK(write_file(plugins + "/p/plugin.json", manifest.dump()));
    const plugin::HostOptions host_options = plugin::HostOptions::for_user();
    plugin::Manifest loaded;
    std::string error, program;
    CHECK(plugin::load_manifest(host_options.plugins_dir, "p", &loaded, &error));
    CHECK(plugin::resolve_command(loaded, "", &program, &error));
    CHECK(plugin::grant_consent(host_options.consent_path, loaded, program));
    plugin::Host host(host_options);
    host.configure(world.config()->plugins);
    OwnModel own(host);
    SessionManager& mgr = world.mgr();
    mgr.set_plugin_host(&host);
    mgr.set_own_model(&own);
    CHECK(mgr.apply_config(world.config()));
    mgr.wait_for_resource_warm_up();
    mgr.start_background_continuation([](std::uint32_t) -> std::function<void()> { return [] {}; });
    {
        using Notice = cxxime::MixedView::Notice;
        Typist t(mgr, kCapabilities | cxxime::kClientCapabilityLongText);
        CHECK(mgr.set_plugins_allowed(t.id(), true));
        CHECK(zhiyi::mac::dispatch_set_context(mgr, t.id(), "", cxxime::kContextTextRead | cxxime::kContextNewInputBox) ==
              cxxime::IPCStatus::OK);
        zhiyi::mac::dispatch_set_language(mgr, t.id(), cxxime::LanguageCommand::kMixedTyping);
        t.refresh();
        t.text("nihao");
        t.key(VK_TAB);
        CHECK(wait_for([&] { return t.refresh().mixed && t.last().mixed->notice == Notice::kStarting; }, 2000));
        CHECK(t.last().preedit == "你好" && t.last().mixed->trouble.empty());
        t.key(VK_ESCAPE);
        t.key(VK_ESCAPE);
        CHECK(wait_for([&] { return host.ready(plugin::Capability::kConvert); }, 10000));
        t.text("nihao");
        t.key(VK_TAB);
        CHECK(wait_for([&] { return t.refresh().preedit == "拟好"; }, 10000));
        CHECK(t.last().mixed && t.last().mixed->notice == Notice::kNone);
        t.key(VK_ESCAPE);
        t.key(VK_ESCAPE);
    }
    host.stop();
    own.stop();
    mgr.stop_background_continuation();
    mgr.set_own_model(nullptr);
    mgr.set_plugin_host(nullptr);
}

}  // namespace

int main() {
    const int skipped = init_world_tests("zhiyi-plugin-session");
    if (skipped != 0) return skipped;
    run();
    run_mixed();
    run_slow_start();
    if (test_support::failures().load() != 0) {
        std::printf("%d check(s) failed; files kept in %s\n", test_support::failures().load(), root().c_str());
        return 1;
    }
    test_support::remove_tree(root());
    std::printf("what a session gives a plugin: ok\n");
    return 0;
}
