// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What a client's session gives a model plugin, over the real dictionaries, SessionManager and
// host with the made-up plugin (fake_plugin.cc), which records every line it receives: nothing
// until the shell says the client is not a terminal (set_plugins_allowed), nothing from a private
// box, and word choice and next words from the others.

#include "world_support.h"

#include <sys/stat.h>

#include <json.hpp>

#include "plugin_host.h"
#include "plugin_manifest.h"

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
    mgr.set_plugin_host(nullptr);
}

}  // namespace

int main() {
    const int skipped = init_world_tests("zhiyi-plugin-session");
    if (skipped != 0) return skipped;
    run();
    if (test_support::failures().load() != 0) {
        std::printf("%d check(s) failed; files kept in %s\n", test_support::failures().load(), root().c_str());
        return 1;
    }
    test_support::remove_tree(root());
    std::printf("what a session gives a plugin: ok\n");
    return 0;
}
