// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The voice service with a voice plugin that does not work: the bar names it and says why, in the
// place of the message, and not any more after a normal answer. The plugin host is the real one and
// the plugin mac_plugin_fake, so this program is signed in a made-up application, as the plugin
// host's own tests are (mac/core/tests/plugins). Microphone, recognizers and bar are made up.

#include <signal.h>

#include <algorithm>
#include <cstdio>
#include <fstream>
#include <map>

#include <cxxime/data_path.h>
#include <json.hpp>
#include <zhiyi/plugin.h>

#include "fake_recognizers.h"
#include "plugin_host.h"
#include "service_world.h"
#include "watchdog.h"

namespace {

using namespace voice_test;
using fake::Bar;
namespace plugin = cxxime::plugin;

constexpr std::uint32_t kA = 1;
constexpr char kSign[] = "\xE2\x9A\xA0 ";  // ⚠

// Plugins confirmed by the user, in a folder of the test.
struct Plugins {
    plugin::HostOptions options;

    explicit Plugins(const std::string& root) {
        for (const char* folder : {"", "/plugins", "/data"}) mkdir((root + folder).c_str(), 0700);
        options.plugins_dir = root + "/plugins";
        options.consent_path = root + "/consent.json";
        options.data_dir = root + "/data";
        options.client_version = "test";
        options.restart_backoff = {std::chrono::milliseconds(10)};
        options.stop_grace = std::chrono::milliseconds(500);
    }
    std::string report(const std::string& id) const { return options.data_dir + "/" + id + ".report"; }
    // The process that runs plugin `id`.
    pid_t pid(const std::string& id) const {
        std::ifstream file(report(id));
        const nlohmann::json said = nlohmann::json::parse(file, nullptr, false);
        return said.is_object() ? said.value("pid", 0) : 0;
    }
    // `mode`: FAKE_MODE of fake_plugin.cc. `voice`: "final" or "stream".
    void add(const std::string& id, const std::string& name, const std::string& mode,
             const std::string& voice = "final") {
        const std::string folder = options.plugins_dir + "/" + id;
        mkdir(folder.c_str(), 0700);
        write_file(folder + "/plugin.json",
                   "{\"protocol\":0,\"name\":\"" + name + "\",\"version\":\"1\",\"command\":[\"" FAKE_PLUGIN
                   "\"],\"capabilities\":[\"voice\"],\"voice\":{\"mode\":\"" + voice +
                       "\"},\"env\":{\"FAKE_MODE\":\"" + mode + "\",\"FAKE_REPORT\":\"" + report(id) + "\"}}");
        plugin::Manifest manifest;
        std::string error, program;
        CHECK(plugin::load_manifest(options.plugins_dir, id, &manifest, &error));
        CHECK(plugin::resolve_command(manifest, "", &program, &error));
        CHECK(plugin::grant_consent(options.consent_path, manifest, program));
        CHECK(plugin::grant_voice_ack(options.consent_path, id, plugin::read_consents(options.consent_path)[id].hash));
    }
};

struct Rig {
    std::shared_ptr<Environment> env = std::make_shared<Environment>();
    fake::Microphone mic;
    std::map<std::uint32_t, bool> capture;
    std::shared_ptr<cxxime::Config> config = voice_config();
    plugin::Host host;
    std::unique_ptr<VoiceHooksMac> hooks;

    explicit Rig(const Plugins& plugins) : host(plugins.options) {
        fake::reset_recognizers();
        fake::reset_overlay();
        cxxime::voice::set_audio_source_factory(mic.factory());
        hooks = std::make_unique<VoiceHooksMac>(env, std::chrono::milliseconds(5));
        hooks->set_plugin_host(&host);
        ::VoiceService::Sessions sessions;
        sessions.set_capture = [this](std::uint32_t id, bool capturing) {
            capture[id] = capturing;
            return true;
        };
        sessions.capabilities = [](std::uint32_t) { return std::uint64_t{cxxime::kClientCapabilityVoiceInput}; };
        sessions.external_allowed = [](std::uint32_t) { return true; };
        hooks->start(std::move(sessions), config);
    }
    ~Rig() {
        hooks->stop();
        env->pump();
        host.stop();
        CHECK(fake::overlay().dead_calls == 0);
        hooks.reset();
        cxxime::voice::set_audio_source_factory({});
    }

    // "" is the built-in model.
    void choose(const std::string& id) {
        config = std::make_shared<cxxime::Config>(*config);
        config->plugins.enable = !id.empty();
        config->plugins.voice = id;
        hooks->update_config(config);
        host.configure(config->plugins);
    }
    bool until(const std::function<bool()>& condition) { return wait_for(condition, env.get(), 20000); }
    void record() {
        const int opened = mic.opened;
        hooks->toggle(kA);
        CHECK(hooks->state(kA) == cxxime::kVoiceListening);
        CHECK(until([&] { return mic.opened == opened + 1; }));
        CHECK(mic.push(fake::sound(1.0)));
        hooks->toggle(kA);
    }
    std::string take() {
        CHECK(until([&] { return hooks->state(kA) == cxxime::kVoiceDone; }));
        std::string text;
        CHECK(hooks->take_status(kA, &text) == cxxime::kVoiceDone);
        return text;
    }
    bool idle() { return hooks->state(kA) == cxxime::kVoiceIdle && !capture[kA]; }
    static void says(int message, const std::string& trouble) {
        const fake::OverlayState bar = fake::overlay();
        CHECK(bar.bar == Bar::kMessage);
        CHECK(bar.message == message);
        CHECK(bar.trouble == trouble);
        if (bar.trouble != trouble) std::printf("the bar says \"%s\"\n", bar.trouble.c_str());
    }
};

// Refused at the voice key, on the main thread.
void a_plugin_that_is_not_there(const std::string& root) {
    Plugins plugins(root + "/absent");
    Rig rig(plugins);
    rig.choose("nobody");
    CHECK(rig.until([&] { return rig.host.trouble(plugin::Capability::kVoice).has_value(); }));
    rig.hooks->toggle(kA);
    CHECK(rig.idle() && rig.mic.made == 0);
    Rig::says(ZY_VOICE_MESSAGE_PLUGIN_NOT_READY, std::string(kSign) + "nobody: plugin not running");

    // In the interface's language.
    rig.config->ui_language = "zh-CN";
    rig.choose("nobody");
    CHECK(rig.until([&] { return rig.host.trouble(plugin::Capability::kVoice).has_value(); }));
    rig.hooks->toggle(kA);
    Rig::says(ZY_VOICE_MESSAGE_PLUGIN_NOT_READY,
              std::string(kSign) + "nobody\xEF\xBC\x9A\xE6\x8F\x92\xE4\xBB\xB6\xE6\xB2\xA1\xE6\x9C\x89"
                                   "\xE8\xBF\x90\xE8\xA1\x8C");  // ：插件没有运行
}

// Found out by the service's thread, which shows it while it holds its lock; then answers come.
void a_plugin_that_ends(const std::string& root) {
    Plugins plugins(root + "/ends");
    plugins.add("broken", "Echo ear", "crash");
    plugins.add("ear", "Good ear", "");
    Rig rig(plugins);
    const auto usable = [&] { return rig.host.usable(plugin::Capability::kVoice); };
    rig.choose("broken");
    CHECK(rig.until(usable));
    rig.record();
    CHECK(rig.until([&] { return rig.idle(); }));
    Rig::says(ZY_VOICE_MESSAGE_PLUGIN_FAILED, std::string(kSign) + "Echo ear: plugin not running");

    // The plugin that works, then the built-in model: the text, and the bar is gone.
    for (const char* id : {"ear", ""}) {
        rig.choose(id);
        if (*id) CHECK(rig.until(usable));
        rig.record();
        const std::string text = rig.take();
        CHECK(*id ? text.rfind("heard ", 0) == 0 : text == fake::recognizers().text);
        CHECK(fake::overlay().bar == Bar::kHidden);
    }
    CHECK(fake::overlay().messages.size() == 1);
    // Another message has its own words.
    rig.config->voice_enable = false;
    rig.choose("");
    rig.hooks->toggle(kA);
    Rig::says(ZY_VOICE_MESSAGE_DISABLED, "");
}

// A "stream" plugin's text while speaking: in the input box when the client shows it, and then the bar
// keeps the plugin's name.
void a_plugin_that_streams(const std::string& root) {
    Plugins plugins(root + "/streams");
    plugins.add("live", "Live ear", "", "stream");
    Rig rig(plugins);
    rig.choose("live");
    CHECK(rig.until([&] { return rig.host.usable(plugin::Capability::kVoice); }));
    const std::string name = "\xE2\x86\x92 Live ear";  // →
    const auto poll = [&](bool text_in_box, std::uint32_t want) {
        std::string text = "unchanged";
        CHECK(rig.hooks->take_status(kA, &text, nullptr, text_in_box) == want);
        return text;
    };
    const auto listen = [&](bool text_in_box) {
        const int opened = rig.mic.opened;
        rig.hooks->toggle(kA);
        CHECK(poll(text_in_box, cxxime::kVoiceListening).empty());
        CHECK(rig.until([&] { return rig.mic.opened == opened + 1; }));
        CHECK(rig.mic.push(fake::sound(1.0)));
    };
    // The bar: the name first, then the text, kept while recognizing.
    listen(false);
    CHECK(rig.until([&] { return fake::overlay().partial == "half"; }));
    CHECK(fake::overlay().partials.front() == name);
    CHECK(poll(false, cxxime::kVoiceListening).empty());
    rig.hooks->toggle(kA);
    CHECK(fake::overlay().kept);
    CHECK(rig.take().rfind("streamed ", 0) == 0);

    // The input box, also while recognizing (the plugin is held up).
    const std::size_t shown = fake::overlay().partials.size();
    listen(true);
    CHECK(rig.until([&] { return poll(true, cxxime::kVoiceListening) == "half"; }));
    CHECK(fake::overlay().partial == name && fake::overlay().partials.size() == shown + 1);
    const pid_t pid = plugins.pid("live");
    CHECK(pid > 0);
    if (pid <= 0) return;
    CHECK(kill(pid, SIGSTOP) == 0);
    rig.hooks->toggle(kA);
    CHECK(poll(true, cxxime::kVoiceRecognizing) == "half");
    CHECK(fake::overlay().bar == Bar::kRecognizing && !fake::overlay().kept);
    CHECK(kill(pid, SIGCONT) == 0);
    CHECK(rig.take().rfind("streamed ", 0) == 0);

    // It ends while its text is in the input box: idle, without a text.
    listen(true);
    CHECK(rig.until([&] { return poll(true, cxxime::kVoiceListening) == "half"; }));
    CHECK(kill(pid, SIGKILL) == 0);
    CHECK(rig.until([&] { return rig.idle(); }));
    CHECK(poll(true, cxxime::kVoiceIdle).empty());
    CHECK(fake::overlay().bar == Bar::kMessage && fake::overlay().message == ZY_VOICE_MESSAGE_PLUGIN_FAILED);
}

}  // namespace

int main() {
    test_support::start_watchdog(150, "mac_voice_service_plugin_test");
    const zhiyi::platform::PluginBarrier barrier = zhiyi::platform::plugin_barrier();
    if (barrier == zhiyi::platform::PluginBarrier::kNoDisclaim) {
        std::printf("SKIPPED: this macOS cannot start a plugin responsible for itself; plugins stay off here\n");
        return 77;
    }
    // Anything else missing is a mistake in how this test was built.
    CHECK(barrier == zhiyi::platform::PluginBarrier::kNone);
    const std::string root = test_support::make_temp_dir("zhiyi-voice-plugin");
    const std::string local = root + "/local";
    setenv("ZHIYI_HOME", root.c_str(), 1);
    setenv("ZHIYI_LOCAL_DATA_DIR", local.c_str(), 1);
    cxxime::set_data_dir(ZHIYI_UI_DIR);  // the words of the reasons
    install_models(local);
    a_plugin_that_is_not_there(root);
    a_plugin_that_ends(root);
    a_plugin_that_streams(root);
    test_support::remove_tree(root);
    const int failures = test_support::failures();
    std::printf("%s: %d failures\n", failures ? "FAILED" : "ok", failures);
    return failures ? 1 : 0;
}
