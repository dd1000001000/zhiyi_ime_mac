// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What an AI app may see and change (server/src/mcp_service.h, settings/settings_catalog.h) on macOS:
// the real settings file and writer in a folder of its own, the repository's data/, no dictionaries and
// no input method. The clock, the models and the languages typed are made up.

#include <sys/stat.h>
#include <unistd.h>

#include <array>
#include <chrono>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <functional>
#include <map>
#include <memory>
#include <set>
#include <string>
#include <vector>

#include <json.hpp>

#include <cxxime/data_path.h>
#include <cxxime/input_methods.h>
#include <cxxime/machine_translation.h>
#include <cxxime/model_provider.h>
#include <cxxime/user_backup_control.h>
#include <zhiyi/file.h>

#include "config_store.h"
#include "config_write_coordinator.h"
#include "i18n.h"
#include "mcp_methods.h"
#include "mcp_service.h"
#include "plugin_manifest.h"
#include "settings_catalog.h"
#include "switch_keys.h"

#include "test_support.h"

namespace {

namespace fs = std::filesystem;
namespace models_page = cxxime::settings::models_page;
using Json = nlohmann::json;

std::string read_text(const std::string& path) {
    std::string text;
    CHECK(::zhiyi::platform::read_file(path, 16 << 20, &text));
    return text;
}

void write_text(const std::string& path, const std::string& text) {
    fs::create_directories(fs::path(path).parent_path());
    std::ofstream(path, std::ios::binary) << text;
}

// data/ as it is in the application: the shared files and the Mac's own words.
std::string make_data_folder(const std::string& parent) {
    const std::string folder = parent + "/data/";
    fs::create_directories(folder);
    const std::vector<std::string> sources = {ZHIYI_SOURCE_DIR "/data", ZHIYI_SOURCE_DIR "/mac/settings/Resources"};
    for (const std::string& source : sources) {
        for (const auto& entry : fs::directory_iterator(source)) {
            if (entry.path().extension() == ".json") fs::create_symlink(entry.path(), folder + entry.path().filename().string());
        }
    }
    return folder;
}

struct World {
    std::string folder = test_support::make_temp_dir("zhiyi-mcp");
    std::string user = folder + "/user/";
    std::string data = make_data_folder(folder);
    ConfigStore store;
    ConfigWriteCoordinator writer;
    std::unique_ptr<McpService> service;
    models_page::ModelFacts models;
    std::vector<std::string> pack_targets = {"en", "ja", "zh"};
    std::vector<cxxime::GpuAdapter> cards = cxxime::list_translator_gpus();
    std::chrono::steady_clock::time_point now{};
    std::chrono::seconds step{60};  // between two calls
    int settings_changed = 0;

    explicit World(const Json& settings = Json::object()) {
        fs::create_directories(user);
        cxxime::set_data_dir(data);
        cxxime::set_user_data_dir(user);
        write_text(user + "default.json", settings.dump());
        std::shared_ptr<const cxxime::Config> config;
        CHECK(store.initialize(data + "default.json", user + "default.json", data + "themes.json", &config));
        CHECK(writer.start(&store, [](const std::shared_ptr<const cxxime::Config>&) {}));
        models.translator.present = true;
        models.translator.version = 1;
        models.translator_model_id = "translator-v1";
        models.voice[0].present = models.voice[1].present = true;
        open();
    }
    ~World() {
        service.reset();
        writer.stop();
        test_support::remove_tree(folder);
    }

    void open() {
        McpService::Environment environment;
        environment.default_config = data + "default.json";
        environment.history_file = user + "ai_changes.json";
        environment.schemes_folder = user + "schemes";
        environment.plugins_folder = user + "plugins";
        environment.plugin_consents = user + "plugin_consent.json";
        environment.skins = {user + "skins", data + "skins"};
        environment.models = [this] { return models; };
        environment.voice_cards = [](int) { return std::vector<cxxime::GpuAdapter>(); };
        environment.translator_cards = [this](int) { return cards; };
        environment.remember_used_card = [](const std::string&, const cxxime::GpuAdapter&, const std::string&) {};
        environment.glossary_installed = [this](const std::string& source, const std::string& target) {
            return source != target && std::count(pack_targets.begin(), pack_targets.end(), target) > 0;
        };
        environment.typing_language = [] { return cxxime::Language::kHans; };
        environment.windows_light = [] { return true; };
        environment.settings_changed = [this] { ++settings_changed; };
        environment.now = [this] { return now; };
        service = std::make_unique<McpService>(&writer, std::move(environment));
    }

    Json request(const Json& payload) {
        std::string text;
        if (!service->handle_request(payload.dump(), &text)) return nullptr;
        return Json::parse(text);
    }
    // {"result": ...} or {"error": ...}
    Json call(const std::string& name, const Json& arguments = Json::object()) {
        now += step;
        return request({{"operation", "call"}, {"client", "Test app"}, {"name", name}, {"arguments", arguments}});
    }
    Json change(const std::string& method, const std::vector<std::pair<std::string, std::string>>& changes) {
        Json list = Json::array();
        for (const auto& [name, value] : changes) list.push_back({{"name", name}, {"value", value}});
        return call(method, {{"changes", list}});
    }
    // As the user does in the settings program.
    void user_patch(const Json& patch) {
        std::string text;
        unsigned long error = 0;
        CHECK(writer.submit(cxxime::UserConfigMutationKind::kMergePatch, patch.dump(), &text, &error));
    }
    void open_methods(bool on, const std::vector<std::string>& names = {}) {
        Json methods = Json::object();
        for (const auto& method : cxxime::settings::mcp_methods()) {
            if (names.empty() || std::count(names.begin(), names.end(), method.name)) methods[method.name] = on;
        }
        user_patch({{"playground", {{"mcp", {{"enable", true}, {"methods", methods}}}}}});
    }
    std::string saved() const { return read_text(user + "default.json"); }
    Json setting(const std::string& name) {
        const Json answer = call("list_settings", {{"query", name}});
        if (answer.contains("result")) {
            for (const Json& one : answer["result"]["settings"]) {
                if (one["name"] == name) return one;
            }
        }
        return nullptr;
    }
    std::set<std::string> tools() {
        std::set<std::string> names;
        const Json answer = request({{"operation", "tools"}, {"client", "Test app"}});
        for (const Json& tool : answer["tools"]) names.insert(tool["name"]);
        return names;
    }
};

std::string code(const Json& answer) {
    return answer.is_object() && answer.contains("error") ? answer["error"]["code"].get<std::string>() : "ok";
}

// Off until the user turns it on; then the first six methods, and each by its own switch.
void test_switches() {
    World world;
    CHECK(world.tools().empty());
    CHECK(code(world.call("list_settings")) == "mcp_off");
    CHECK(code(world.change("change_typing", {{"engine.emoji_candidates", "false"}})) == "mcp_off");

    world.user_patch({{"playground", {{"mcp", {{"enable", true}}}}}});
    CHECK((world.tools() == std::set<std::string>{"list_settings", "list_skins", "list_changes", "change_appearance",
                                                  "use_skin", "change_typing"}));
    const std::string before = world.saved();
    for (const auto& method : cxxime::settings::mcp_methods()) {
        const std::string name = method.name;
        if (world.tools().count(name)) continue;
        // A method that is off is refused by its name too.
        const Json answer = world.change(name, {{"update.notify", "false"}});
        CHECK(code(answer) == "method_off");
    }
    CHECK(world.saved() == before);
    CHECK(code(world.call("change_everything")) == "unknown_method");

    world.open_methods(false, {"change_typing"});
    CHECK(code(world.change("change_typing", {{"engine.emoji_candidates", "false"}})) == "method_off");
    CHECK(world.request({{"operation", "remove"}}).is_null());
    CHECK(world.request("tools").is_null());
}

void test_whole_or_not_at_all() {
    World world;
    world.open_methods(true);
    const std::string before = world.saved();
    const std::vector<std::vector<std::pair<std::string, std::string>>> bad = {
        {{"engine.emoji_candidates", "false"}, {"engine.slash_symbols", "perhaps"}},
        {{"engine.emoji_candidates", "false"}, {"engine.no_such_setting", "true"}},
        {{"engine.emoji_candidates", "false"}, {"style.layout", "vertical"}},   // another method's
        {{"engine.emoji_candidates", "false"}, {"playground.mcp.enable", "true"}},
        {{"engine.emoji_candidates", "false"}, {"engine.emoji_candidates", "true"}},
    };
    for (const auto& changes : bad) {
        CHECK(code(world.change("change_typing", changes)) != "ok");
        CHECK(world.saved() == before);
    }
    CHECK(world.settings_changed == 0);
    CHECK(world.call("list_changes")["result"]["changes"].empty());

    const Json answer = world.change("change_typing", {{"engine.emoji_candidates", "false"}, {"engine.slash_symbols", "false"}});
    CHECK(code(answer) == "ok");
    CHECK(answer["result"]["changed"].size() == 2);
    CHECK(world.settings_changed == 1);
    // Only what changed is in the user's file: the Mac's file is not filled with every setting.
    Json file = Json::parse(world.saved());
    file.erase("playground");
    CHECK((file == Json{{"engine", {{"emoji_candidates", false}, {"slash_symbols", false}}}}));
}

// Nothing under playground can be changed or put in by a trick, whatever is open.
void test_own_switches() {
    World world;
    world.open_methods(true);
    const std::string before = world.saved();
    for (const auto& method : cxxime::settings::mcp_methods()) {
        if (!method.write || std::string(method.name) == "use_skin") continue;
        for (const char* path : {"playground.mcp.enable", "playground.mcp.methods.change_system", "playground.mcp.calls_per_minute",
                                 "playground"}) {
            const std::string why = code(world.change(method.name, {{path, "true"}}));
            CHECK(why == "user_only" || why == "unknown_setting");
        }
        CHECK(code(world.call(method.name, {{"changes", {{{"name", "x"}, {"value", "y"}, {"playground", true}}}}})) == "bad_value");
        CHECK(code(world.call(method.name, {{"playground", true}})) == "bad_value");
        CHECK(code(world.call(method.name, {{"changes", {{{"name", "x"}, {"value", true}}}}})) == "bad_value");
    }
    CHECK(world.saved() == before);
    const Json listed = world.call("list_settings", {{"query", "playground mcp"}});
    CHECK(listed.dump().find("playground.mcp") == std::string::npos);
}

void test_rate_limit() {
    World world({{"playground", {{"mcp", {{"enable", true}, {"calls_per_minute", 5}, {"writes_per_minute", 2}}}}}});
    world.step = std::chrono::seconds(1);
    CHECK(code(world.change("change_typing", {{"engine.emoji_candidates", "false"}})) == "ok");
    CHECK(code(world.change("change_typing", {{"engine.emoji_candidates", "true"}})) == "ok");
    CHECK(code(world.change("change_typing", {{"engine.emoji_candidates", "false"}})) == "too_fast");
    CHECK(code(world.call("list_skins")) == "ok");
    CHECK(code(world.call("list_skins")) == "ok");
    CHECK(code(world.call("list_skins")) == "too_fast");  // the refused change is a call too
    world.now += std::chrono::minutes(1);
    CHECK(code(world.change("change_typing", {{"engine.emoji_candidates", "false"}})) == "ok");
    Json many = Json::array();
    for (int i = 0; i < 21; ++i) many.push_back({{"name", "engine.emoji_candidates"}, {"value", "true"}});
    CHECK(code(world.call("change_typing", {{"changes", many}})) == "too_many");
}

// Another value the setting takes, "" for none.
std::string another_value(const Json& setting) {
    const std::string now = setting["value"];
    if (setting.contains("allowed")) {
        for (const Json& value : setting["allowed"]) {
            if (value != now) return value;
        }
        return "";
    }
    const std::string name = setting["name"];
    if (name.rfind("shortcuts.", 0) == 0) return now == "Control+Option+F7" ? "F8" : "Control+Option+F7";
    if (name.rfind("context.", 0) == 0) return now == "33" ? "34" : "33";
    return "";
}

// Every setting an AI app is offered can be changed, reads as asked for, is recorded, and set to the old
// values of the record is as it was.
void test_put_back() {
    World world;
    world.open_methods(true);
    world.user_patch({{"learning", {{"chinese_target", "en"}}}, {"voice", {{"enable", true}}}});
    world.user_patch({{"playground", {{"mcp", {{"settings_per_reply", 200}}}}},
                      {"languages", {{"zh_hans", {{"methods", {"full", "shuangpin", "wubi"}}}}}}});
    std::set<std::string> pages;
    const Json tools = world.request({{"operation", "tools"}});
    for (const Json& tool : tools["tools"]) {
        if (tool["name"] == "list_settings") {
            for (const Json& page : tool["inputSchema"]["properties"]["page"]["enum"]) pages.insert(page);
        }
    }
    CHECK(pages.size() >= 8);
    int changed = 0;
    for (const std::string& page : pages) {
        const Json listed = world.call("list_settings", {{"page", page}});
        CHECK(code(listed) == "ok" && !listed["result"]["settings"].empty());
        for (const Json& one : listed["result"]["settings"]) {
            if (!one["available"].get<bool>()) {
                CHECK(!one["needs"].get<std::string>().empty());
                continue;
            }
            const std::string value = another_value(one), name = one["name"];
            if (value.empty()) continue;
            const auto values = [&] {
                std::map<std::string, std::string> all;
                for (const std::string& p : pages) {
                    const Json answer = world.call("list_settings", {{"page", p}});
                    for (const Json& s : answer["result"]["settings"]) all[s["name"]] = s["value"];
                }
                return all;
            };
            const auto before = values();
            const Json answer = world.change(one["change_with"], {{name, value}});
            // A key two switches would have, or a pair that goes together: told, and nothing is changed.
            if (code(answer) != "ok") {
                std::printf("%s = %s: %s\n", name.c_str(), value.c_str(), answer.dump().c_str());
                CHECK(false);
                continue;
            }
            ++changed;
            CHECK(!answer["result"]["changed"].empty());
            const Json record = world.call("list_changes")["result"]["changes"][0];
            CHECK(record["method"] == one["change_with"]);
            std::vector<std::pair<std::string, std::string>> old;
            for (const Json& item : record["items"]) old.emplace_back(item["name"], item["old"]);
            const Json back = world.change(one["change_with"], old);
            const auto after = values();
            if (code(back) != "ok" || after != before) {
                std::printf("%s = %s is not put back: %s\n", name.c_str(), value.c_str(), back.dump().c_str());
                for (const auto& [key, text] : before) {
                    if (after.count(key) == 0 || after.at(key) != text) std::printf("  %s was %s\n", key.c_str(), text.c_str());
                }
                CHECK(false);
            }
        }
    }
    std::printf("settings changed and put back: %d\n", changed);
    CHECK(changed > 50);
}

// What the Mac has not, or has otherwise.
void test_mac_differences() {
    World world;
    world.open_methods(true);
    for (const char* path : {"startup.autostart", "voice.device", "ascii_composer.caps_action"}) {
        CHECK(world.setting(path).is_null());
        for (const char* method : {"change_system", "change_voice", "change_keys"}) {
            CHECK(code(world.change(method, {{path, "true"}})) == "unknown_setting");
        }
    }
    const std::string tools = world.request({{"operation", "tools"}}).dump();
    for (const char* word : {"Windows", "this PC", "Caps Lock do,"}) CHECK(tools.find(word) == std::string::npos);

    // Keys: the Mac's names are taken, the file has the shared ones.
    const Json key = world.setting("shortcuts.punct_toggle");
    CHECK(key["format"].get<std::string>().find("Windows") == std::string::npos);
    CHECK(code(world.change("change_keys", {{"shortcuts.punct_toggle", "Control+Option+P"}})) == "ok");
    CHECK(world.setting("shortcuts.punct_toggle")["value"] == "Ctrl+Alt+P");
    CHECK(code(world.change("change_keys", {{"shortcuts.punct_toggle", "right option"}})) == "ok");
    CHECK(world.setting("shortcuts.punct_toggle")["value"] == "Right Alt");
    const Json history = world.request({{"operation", "history"}, {"skip", 0}, {"limit", 1}});
    CHECK(history["changes"][0]["items"][0]["old_text"] == "Control+Option+P");
    CHECK(history["changes"][0]["items"][0]["new_text"] == "Right Option");
    for (const char* bad : {"Cmd+P", "Command+Shift+P", "\xE2\x8C\x98P"}) {
        const Json answer = world.change("change_keys", {{"shortcuts.punct_toggle", bad}});
        CHECK(code(answer) == "bad_value");
        CHECK(answer["error"]["message"].get<std::string>().find("Command key") != std::string::npos);
    }
    CHECK(code(world.change("change_keys", {{"shortcuts.punct_toggle", "P"}})) == "bad_value");  // a letter that is typed
    // The key of 混输 is the user's to give away.
    const Json mixed_key = world.change("change_keys", {{"shortcuts.punct_toggle", "Control+Option+M"}});
    CHECK(code(mixed_key) == "key_taken");
    const Json f12 = world.change("change_keys", {{"shortcuts.punct_toggle", "F12"}});
    CHECK(code(f12) == "bad_value" && f12.dump().find("Windows") == std::string::npos);

    // A combination is not held on a Mac.
    const Json hold = world.change("change_voice", {{"voice.enable", "true"}, {"shortcuts.voice_input", "Ctrl+Alt+V"}, {"voice.key_mode", "hold"}});
    CHECK(code(hold) == "ok" && hold["result"]["note"].get<std::string>().find("cannot be held") != std::string::npos);

    // The translator's device: the graphics or the processor, without a trial.
    world.user_patch({{"learning", {{"chinese_target", "en"}, {"translator", true}, {"translator_device", "metal"}}}});
    Json device = world.setting("learning.translator_device");
    CHECK(device["value"] == "metal" && (device["allowed"] == Json{"metal", "cpu"}));
    CHECK(code(world.change("change_translation", {{"learning.translator_device", "cpu"}})) == "ok");
    device = world.setting("learning.translator_device");
    CHECK(device["value"] == "cpu" && (device["allowed"] == Json{"cpu", "metal"}));
    CHECK(code(world.change("change_translation", {{"learning.translator_device", "metal"}})) == "ok");
    CHECK(code(world.change("change_translation", {{"learning.translator_device", "NVIDIA"}})) == "not_available");
    // From a backup of a Windows computer.
    world.user_patch({{"learning", {{"translator", false}, {"translator_device", "NVIDIA GeForce"}}}});
    CHECK(code(world.change("change_translation", {{"learning.translator", "true"}})) == "ok");
    CHECK(Json::parse(world.saved())["learning"]["translator_device"] != "NVIDIA GeForce");

    // How much text goes to a model: only with a plugin chosen, and only the steps the page offers (Windows 1.9.4).
    CHECK(code(world.change("change_models", {{"context.rank", "512"}})) == "not_available");
    CHECK(world.setting("context.rank")["available"] == false);
    world.user_patch({{"plugins", {{"enable", true}, {"rank", "helper"}}}});
    CHECK(code(world.change("change_models", {{"context.rank", "500"}})) == "bad_value");
    // It applies at once.
    const Json length = world.change("change_models", {{"context.rank", "512"}});
    CHECK(code(length) == "ok" && !length["result"].contains("note"));
    CHECK(Json::parse(world.saved())["context"]["rank"] == 512);
}

void add_skin(const World& world, const std::string& id, const std::string& name) {
    write_text(world.user + "skins/" + id + "/skin.json", Json{{"format", 1}, {"name", name}}.dump());
}

// Names the user made are not told.
// The settings of Windows 1.9.4: their values, and what they need.
void test_new_settings() {
    World world;
    world.open_methods(true);
    const auto method_of = [&](const std::string& name) {
        const Json one = world.setting(name);
        CHECK(!one.is_null());
        return one.is_null() ? std::string() : one.value("change_with", std::string());
    };
    const std::string keys = "shortcuts.select_second_third", box = "voice.text_in_box";
    for (const auto& [name, value, bad] : std::vector<std::array<std::string, 3>>{{keys, "ctrl", "alt"}, {box, "true", "yes"}}) {
        const std::string method = method_of(name);
        const std::string before = world.saved();
        CHECK(code(world.change(method, {{name, bad}})) == "bad_value" && world.saved() == before);
        const Json answer = world.change(method, {{name, value}});
        if (code(answer) != "ok") std::printf("  %s: %s\n", name.c_str(), answer.dump().c_str());
        CHECK(code(answer) == "ok" && world.setting(name)["value"] == value);
    }
    // The aux word first: only with the two switches above it on (from 1.9.5 not that for sentences).
    const std::string shuangpin = "methods.zh_hans.shuangpin.", first = shuangpin + "aux_direct_first";
    for (const char* needed : {"aux_code", "aux_direct"}) {
        CHECK(code(world.change("change_typing", {{first, "true"}})) != "ok");
        CHECK(code(world.change("change_typing", {{shuangpin + needed, "true"}})) == "ok");
    }
    CHECK(code(world.change("change_typing", {{first, "true"}})) == "ok");
    CHECK(Json::parse(world.saved())["methods"]["zh_hans"]["shuangpin"]["aux_direct_first"] == true);
    CHECK(world.setting("methods.zh_hans.full.aux_direct_first").is_null());
    // Listed, but nothing changes it for an AI app, whatever method it tries (from 1.9.5).
    const std::string before = world.saved();
    CHECK(!world.setting("diagnostics.trace_mode").is_null());
    CHECK(!world.setting("diagnostics.trace_mode").contains("change_with"));
    for (const char* method : {"change_typing", "change_models"}) {
        CHECK(code(world.change(method, {{"diagnostics.trace_mode", "true"}})) == "user_only");
    }
    CHECK(world.saved() == before);
}

void test_names() {
    World world;
    world.open_methods(true);
    write_text(world.user + "schemes/shuangpin/my-secret-scheme/scheme.json",
               Json{{"format", 1}, {"kind", "shuangpin"}, {"id", "my-secret-scheme"}, {"name", "Secret"}}.dump());
    world.user_patch({{"engine", {{"shuangpin_scheme", "custom:my-secret-scheme"}}}});
    world.user_patch({{"methods", {{"zh_hans", {{"shuangpin", {{"shuangpin_scheme", "custom:my-secret-scheme"}}}}}}}});
    add_skin(world, "my-secret-skin", "Skin");
    std::string all = world.call("list_skins").dump();
    for (const char* page : {"input", "general", "skin", "keys", "voice", "learning", "models"}) {
        all += world.call("list_settings", {{"page", page}}).dump();
    }
    CHECK(all.find("my-secret") == std::string::npos);
    CHECK(all.find("imported_") != std::string::npos);
    // An unknown name is echoed short, on one line.
    const Json answer = world.change("change_typing", {{std::string(500, 'x') + "\n", "1"}});
    CHECK(code(answer) == "unknown_setting" && answer.dump().size() < 400);
}

void test_plugins() {
    // ZhiyiMcp.cmake signs this test as the input method is; without that no plugin is one here.
    CHECK(cxxime::kPluginHostAvailable);
    World world({{"plugins", {{"enable", true}, {"rank", "helper"}}}, {"laya", {{"rank", false}}}});
    world.open_methods(true);
    const std::string folder = world.user + "plugins";
    write_text(folder + "/helper/plugin.json",
               Json{{"protocol", 0}, {"name", "Helper"}, {"version", "1"}, {"command", {"windows.exe"}},
                    {"command_macos", {"/bin/sh"}}, {"capabilities", {"rank", "next"}}}.dump());
    // Not confirmed by the user: it cannot be chosen, nor be let work.
    std::string before = world.saved();
    CHECK(code(world.change("change_models", {{"plugins.next", "helper"}})) == "user_only");
    CHECK(code(world.change("change_typing", {{"laya.rank", "true"}})) == "user_only");
    CHECK(world.saved() == before);

    cxxime::plugin::Manifest manifest;
    std::string error, program;
    CHECK(cxxime::plugin::load_manifest(folder, "helper", &manifest, &error));
    CHECK(cxxime::plugin::resolve_command(manifest, "", &program, &error));
    CHECK(cxxime::plugin::grant_consent(world.user + "plugin_consent.json", manifest, program));
    CHECK(code(world.change("change_models", {{"plugins.next", "helper"}})) == "ok");
    // With change_models off no plugin gets more of what is typed.
    world.open_methods(false, {"change_models"});
    before = world.saved();
    CHECK(code(world.change("change_typing", {{"laya.rank", "true"}})) == "method_off");
    CHECK(world.saved() == before);
    world.open_methods(true, {"change_models"});
    CHECK(code(world.change("change_typing", {{"laya.rank", "true"}})) == "ok");
    CHECK(code(world.change("change_typing", {{"laya.rank", "false"}})) == "ok");
    // The confirmation covers every file of the plugin.
    write_text(folder + "/helper/more.py", "x");
    CHECK(code(world.change("change_typing", {{"laya.rank", "true"}})) == "user_only");
}

// 高级选词 by the user's own model: the same switch as 选词's lets it work, and only the user chooses it.
void test_the_plugin_of_the_advanced_word_choice() {
    World world({{"plugins", {{"enable", true}, {"advanced_rank", "own"}}},
                 {"laya", {{"rank", false}}},
                 {"playground", {{"uni", {{"enable", true}, {"choice", {{"enable", true}}}}}}}});
    world.open_methods(true);
    const std::string folder = world.user + "plugins";
    write_text(folder + "/own/plugin.json",
               Json{{"protocol", 0}, {"name", "Own"}, {"version", "1"}, {"command", {"windows.exe"}},
                    {"command_macos", {"/bin/sh"}}, {"capabilities", {"rank"}}}.dump());
    std::string before = world.saved();
    const Json refused = world.change("change_typing", {{"laya.rank", "true"}});
    CHECK(code(refused) == "user_only" && refused["error"]["page"] == "playground");
    CHECK(code(world.change("change_models", {{"plugins.advanced_rank", "own"}})) == "user_only");
    world.open_methods(false, {"change_models"});
    CHECK(code(world.change("change_typing", {{"laya.rank", "true"}})) == "method_off");
    world.open_methods(true, {"change_models"});
    CHECK(Json::parse(world.saved())["laya"] == Json::parse(before)["laya"]);

    cxxime::plugin::Manifest manifest;
    std::string error, program;
    CHECK(cxxime::plugin::load_manifest(folder, "own", &manifest, &error));
    CHECK(cxxime::plugin::resolve_command(manifest, "", &program, &error));
    CHECK(cxxime::plugin::grant_consent(world.user + "plugin_consent.json", manifest, program));
    CHECK(code(world.change("change_typing", {{"laya.rank", "true"}})) == "ok");
    // Switched off itself, it gets nothing: the switch of 选词 needs no consent of it.
    write_text(folder + "/own/more.py", "x");
    world.user_patch({{"laya", {{"rank", false}}}, {"playground", {{"uni", {{"choice", {{"enable", false}}}}}}}});
    world.open_methods(false, {"change_models"});
    CHECK(code(world.change("change_typing", {{"laya.rank", "true"}})) == "ok");
}

void test_skins() {
    World world;
    world.open_methods(true);
    CHECK(code(world.call("use_skin", {{"id", "no-such"}, {"mode", "always"}})) == "unknown_skin");
    CHECK(code(world.call("use_skin", {{"id", "x"}})) == "bad_value");
    const Json skins = world.call("list_skins")["result"]["skins"];
    CHECK(skins.size() >= 2);
    const Json before = world.call("list_skins");
    for (const Json& skin : skins) {
        if (skin["in_use"].get<bool>()) continue;
        CHECK(code(world.call("use_skin", {{"id", skin["id"]}, {"mode", "always"}})) == "ok");
        const Json items = world.call("list_changes")["result"]["changes"][0]["items"];
        for (const Json& item : items) {
            if (item["old"] != "none") CHECK(code(world.call("use_skin", {{"id", item["old"]}, {"mode", item["name"]}})) == "ok");
        }
        CHECK(world.call("list_skins") == before);
        break;
    }
}

void test_record() {
    World world;
    world.open_methods(true);
    world.request({{"operation", "tools"}, {"client", "Test app"}, {"connected", true}});
    CHECK(code(world.change("change_appearance", {{"engine.page_size", "8"}})) == "ok");
    Json history = world.request({{"operation", "history"}, {"skip", 0}, {"limit", 5}});
    CHECK(history["last_connection"]["client"] == "Test app");
    CHECK(history["changes"].size() == 1 && history["more"] == 0);
    CHECK(history["changes"][0]["client"] == "Test app");
    CHECK(history["changes"][0]["time"].get<std::string>().size() == 19);
    CHECK(history["changes"][0]["items"][0]["new"] == "8");

    std::string backup;
    CHECK(world.service->backup_changes(&backup));
    // It is read again by the next process, and a backup is added once.
    world.open();
    CHECK(world.request({{"operation", "history"}})["changes"].size() == 1);
    bool changed = true;
    CHECK(world.service->merge_changes(backup, &changed) == nullptr && !changed);
    Json other = Json::parse(backup);
    other["changes"][0]["time"] = "2020-01-01 00:00:00";
    CHECK(world.service->merge_changes(other.dump(), &changed) == nullptr && changed);
    CHECK(world.request({{"operation", "history"}})["changes"].size() == 2);
    CHECK(std::string(world.service->merge_changes("nonsense", &changed)) == cxxime::kBackupBroken);

    // A record that cannot be written is told; the change is made.
    fs::remove(world.user + "ai_changes.json");
    fs::create_directory(world.user + "ai_changes.json");
    write_text(world.user + "ai_changes.json/x", "x");
    const Json answer = world.change("change_appearance", {{"engine.page_size", "6"}});
    CHECK(code(answer) == "ok" && answer["result"]["recorded"] == false);
}

// The shared list against this build: every setting it names is one here, with its texts and its method,
// and every setting of the tables is in the list, or named as one that is not.
void test_catalog() {
    namespace settings = cxxime::settings;
    const std::string folder = test_support::make_temp_dir("zhiyi-mcp");
    const std::string data = make_data_folder(folder);
    cxxime::set_data_dir(data);
    settings::SettingsCatalog catalog;
    std::string error;
    CHECK(settings::load_settings_catalog(data + "settings_catalog.json", &catalog, &error));
    const Json shared = Json::parse(read_text(data + "settings_catalog.json"));
    const std::set<std::string> not_here = {"startup.autostart", "voice.device", "ascii_composer.caps_action"};
    CHECK(shared["settings"].size() == catalog.entries.size() + not_here.size());

    cxxime::Config config;
    CHECK(config.load(data + "default.json"));
    settings::normalize_loaded(config);
    cxxime::PunctMapping punctuation;
    settings::SettingsFacts facts;
    facts.hant_ready = true;
    facts.ui_languages = [] { return std::vector<std::string>{"zh-CN", "en-US"}; };
    facts.scheme_choices = [](cxxime::SchemeKind kind, const std::string& configured) {
        return settings::schemes::list_choices(kind, configured, "", true);
    };
    facts.punctuation_defaults = [&]() -> const cxxime::PunctMapping& { return punctuation; };
    facts.translations.installed = [](const std::string&, const std::string&) { return true; };
    facts.translations.plugin_targets = [](const cxxime::Config&, const std::string&, std::vector<std::string>*) { return false; };
    const settings::CatalogView view(catalog, facts, {});
    const std::vector<settings::CatalogItem> items = view.items(config);
    std::set<const settings::CatalogEntry*> used;
    std::set<std::string> paths;
    for (const settings::CatalogItem& item : items) {
        used.insert(item.entry);
        CHECK(paths.insert(item.path).second);
        const std::string value = view.value(config, item);
        CHECK(!value.empty());
        if (value.empty()) std::printf("  %s\n", item.path.c_str());
    }
    std::set<std::string> user_only;
    for (const settings::CatalogEntry& entry : catalog.entries) {
        const bool known = used.count(&entry) > 0;
        if (!known) std::printf("no setting for %s\n", entry.path.c_str());
        CHECK(known);
        if (entry.method.empty()) {
            user_only.insert(entry.path);
            continue;
        }
        const settings::McpMethod* method = settings::find_mcp_method(entry.method);
        CHECK(method && method->write);
    }
    // Listed, but only the user changes them (from 1.9.5).
    CHECK((user_only == std::set<std::string>{"methods.mixed.en", "methods.mixed.space", "methods.mixed.expand_on_down",
                                              "profile.enabled", "privacy.experience_program", "privacy.collect_input",
                                              "diagnostics.trace_mode"}));
    for (const settings::SettingsTable& table : settings::settings_tables(facts)) {
        for (const std::string& path : table.paths_of(config)) {
            const bool told = paths.count(path) || catalog.find_other(path) || not_here.count(path);
            if (!told) std::printf("not in settings_catalog.json: %s\n", path.c_str());
            CHECK(told);
        }
    }
    // Texts, in each language.
    CHECK(settings::available_ui_languages().size() == 3);  // ui.mac.*.json is no language
    for (const settings::UiLanguage& language : settings::available_ui_languages()) {
        const Json words = Json::parse(read_text(data + "ui." + language.code + ".json"));
        const auto has = [&](const std::string& key) {
            if (!key.empty() && !words.contains(key)) std::printf("ui.%s.json has no %s\n", language.code.c_str(), key.c_str());
            CHECK(key.empty() || words.contains(key));
        };
        for (const settings::CatalogEntry& entry : catalog.entries) {
            has(entry.title);
            has(entry.group);
            has(entry.description);
            for (const auto& choice : entry.choices) has(choice.second);
        }
        for (const settings::McpMethod& method : settings::mcp_methods()) {
            has(method.title_key);
            has(std::string(method.title_key) + "_desc");
        }
    }
    // The package names every method, and the ones that are on are the first six.
    const Json methods = Json::parse(read_text(data + "default.json"))["playground"]["mcp"]["methods"];
    CHECK(methods.size() == settings::mcp_methods().size());
    int on = 0;
    for (const settings::McpMethod& method : settings::mcp_methods()) {
        const std::string name = method.name;
        CHECK(methods.contains(name));
        on += methods.value(name, false) ? 1 : 0;
    }
    CHECK(on == 6);
    CHECK(Json::parse(read_text(data + "default.json"))["playground"]["mcp"]["enable"] == false);
    test_support::remove_tree(folder);
}

void test_key_names() {
    using cxxime::settings::KeyChoice;
    const auto name_of = [](const char* text) {
        KeyChoice choice;
        return cxxime::settings::parse_key_choice(text, &choice) ? cxxime::settings::key_choice_name(choice) : std::string("-");
    };
    CHECK(name_of("Control+Shift+P") == "Ctrl+Shift+P");
    CHECK(name_of("option + control + p") == name_of("Ctrl+Alt+P"));
    CHECK(name_of("Left Control") == "Left Ctrl");
    CHECK(name_of("Opt") == "Alt");
    CHECK(name_of("none") == "none");
    for (const char* bad : {"", "+", "Command", "Cmd+P", "Control+Ctrl+P", "F12", "Optional+P"}) CHECK(name_of(bad) == "-");
}

}  // namespace

int main() {
    test_key_names();
    test_catalog();
    test_switches();
    test_whole_or_not_at_all();
    test_own_switches();
    test_rate_limit();
    test_mac_differences();
    test_new_settings();
    test_names();
    test_plugins();
    test_the_plugin_of_the_advanced_word_choice();
    test_skins();
    test_record();
    test_put_back();
    std::printf("%d failures\n", test_support::failures().load());
    return test_support::failures() == 0 ? 0 : 1;
}
