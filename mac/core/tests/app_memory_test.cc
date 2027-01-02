// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Issue #134: an input state for each application (input_methods.memory_scope "app"), as the shell of the
// input method uses it: the key made from a bundle identifier, what is remembered and what never is, and
// app_languages.json with everything that can be wrong with it.

#include <string>
#include <utility>

#include <sys/stat.h>

#include <json.hpp>

#include <cxxime/config.h>
#include <cxxime/data_path.h>
#include <cxxime/ipc_protocol.h>

#include "process_key_dispatch.h"
#include "world_support.h"

namespace {

using namespace world_support;
using nlohmann::json;
using cxxime::LanguageCommand;
using zhiyi::mac::application_key;

const std::string kEditor = "org.example.Editor";
const std::string kChat = "org.example.Chat";

WorldOptions scope(const char* name) {
    WorldOptions options;
    options.tweak = [name](cxxime::Config& config) {
        CHECK(config.load_user_json(std::string(R"({"languages": {"cycle": ["zh_hans", "en"], "memory_scope": ")") + name + "\"}}"));
    };
    return options;
}

// One input box of an application.
struct Box {
    SessionManager& mgr;
    std::uint32_t id = 0;
    Box(World& world, const std::string& application) : mgr(world.mgr()) {
        id = zhiyi::mac::start_session(mgr, kMacCapabilities, application_key(application)).session_id;
        CHECK(id != 0);
        zhiyi::mac::dispatch_focus_in(mgr, id);
    }
    ~Box() { zhiyi::mac::end_session(mgr, id); }
    bool chinese() { return zhiyi::mac::dispatch_get_status(mgr, id).ime_status.chinese_mode(); }
    void english(bool private_box = false) {
        zhiyi::mac::dispatch_set_language(mgr, id, LanguageCommand::kEnglish, private_box);
        CHECK(!chinese());
    }
    void context(std::uint32_t flags) { zhiyi::mac::dispatch_set_context(mgr, id, "", flags); }
};

// Beside the user's data, not in the caches.
std::string file() { return cxxime::user_data_path("local/app_languages.json"); }

json saved(World& world) {
    CHECK(world.mgr().save_input_state());
    return json::parse(read_file(file()), nullptr, false);
}

void test_the_key() {
    const std::string key = application_key(kEditor);
    CHECK(key.size() == 64 && key.find_first_not_of("0123456789abcdef") == std::string::npos);
    CHECK(key == application_key("ORG.example.editor"));
    CHECK(key != application_key(kChat));
    CHECK(application_key("").empty());
}

void test_each_application_has_its_own() {
    World world(scope("app"));
    CHECK(world.mgr().app_memory_enabled());
    {
        Box editor(world, kEditor), chat(world, kChat);
        editor.english();
        CHECK(chat.chinese());
        Box second(world, kEditor);  // another window of it
        CHECK(!second.chinese());
    }
    const json root = saved(world);
    CHECK(root.is_object() && root["version"] == 1 && root["apps"].size() == 1);
    CHECK(root["apps"].contains(application_key(kEditor)));
    CHECK(root["apps"][application_key(kEditor)]["language"] == "en");
    CHECK(read_file(file()).find("xample") == std::string::npos);  // no name
    struct stat info = {};
    CHECK(::stat(file().c_str(), &info) == 0 && (info.st_mode & 077) == 0);

    world.restart();
    Box editor(world, kEditor), chat(world, kChat);
    CHECK(!editor.chinese() && chat.chinese());
}

void test_a_session_goes_to_another_application() {
    World world(scope("app"));
    { Box(world, kEditor).english(); }
    Box box(world, "");
    CHECK(box.chinese());
    zhiyi::mac::bind_application(world.mgr(), box.id, application_key(kEditor));
    CHECK(!box.chinese());
    zhiyi::mac::bind_application(world.mgr(), box.id, application_key(kChat));
    CHECK(box.chinese());
}

void test_what_is_never_remembered() {
    World world(scope("app"));
    const auto apps = [&]() -> std::size_t {
        CHECK(world.mgr().save_input_state());
        return file_exists(file()) ? json::parse(read_file(file()))["apps"].size() : 0;
    };
    {
        // The box was reported as private.
        Box box(world, kEditor);
        box.context(cxxime::kContextTextRead | cxxime::kContextPrivate);
        box.english();
        CHECK(Box(world, kEditor).chinese());
        // The next box of the session has the application's own state again.
        box.context(cxxime::kContextNewInputBox);
        CHECK(box.chinese());
    }
    CHECK(apps() == 0);
    {
        // Only the switch says so.
        Box box(world, kEditor);
        box.english(true);
        CHECK(Box(world, kEditor).chinese());
    }
    CHECK(apps() == 0);
    {
        // An application that is not known: this box alone.
        Box box(world, "");
        box.english();
        CHECK(Box(world, "").chinese() && Box(world, kEditor).chinese());
    }
    CHECK(apps() == 0);
}

void test_switched_off() {
    World world(scope("global"));
    CHECK(!world.mgr().app_memory_enabled());
    Box editor(world, kEditor), chat(world, kChat);
    editor.english();
    CHECK(!chat.chinese());
    CHECK(world.mgr().save_input_state() && !file_exists(file()));
    // Switched on while the boxes are open: the shell's call before each request tells who they are.
    cxxime::Config config = *world.config();
    config.input_methods.memory_scope = "app";
    CHECK(world.mgr().apply_config(std::make_shared<cxxime::Config>(config)));
    zhiyi::mac::bind_application(world.mgr(), editor.id, application_key(kEditor));
    zhiyi::mac::bind_application(world.mgr(), chat.id, application_key(kChat));
    // An application starts as the settings say, whatever the common state was; its own switch is kept.
    CHECK(chat.chinese() && editor.chinese());
    chat.english();
    CHECK(editor.chinese());
    CHECK(saved(world)["apps"].contains(application_key(kChat)));
}

void test_cleared() {
    World world(scope("app"));
    Box editor(world, kEditor);
    editor.english();
    CHECK(saved(world)["apps"].size() == 1);
    CHECK(world.mgr().clear_app_languages());
    CHECK(editor.chinese());
    CHECK(saved(world)["apps"].empty());
    // It cannot be written: said, and nothing is forgotten.
    editor.english();
    CHECK(world.mgr().save_input_state());
    CHECK(::unlink(file().c_str()) == 0 && ::mkdir(file().c_str(), 0700) == 0);
    CHECK(!world.mgr().clear_app_languages());
    CHECK(!editor.chinese());
    CHECK(::rmdir(file().c_str()) == 0);
}

// `contents` is there when the input method starts, then a switch is made and saved.
std::string after_a_switch(const std::string& contents, bool* chinese_before) {
    World world(scope("app"));
    world.shut_down();
    CHECK(write_file(file(), contents));
    world.start();
    Box box(world, kEditor);
    *chinese_before = box.chinese();
    zhiyi::mac::dispatch_set_language(world.mgr(), box.id, *chinese_before ? LanguageCommand::kEnglish : LanguageCommand::kSimplified);
    CHECK(box.chinese() != *chinese_before);
    CHECK(world.mgr().save_input_state());
    return read_file(file());
}

void test_a_wrong_file() {
    std::string good;
    {
        World world(scope("app"));
        Box(world, kEditor).english();
        good = saved(world).dump();
    }
    bool chinese = true;
    CHECK(json::parse(after_a_switch(good, &chinese))["apps"][application_key(kEditor)]["language"] == "zh_hans");
    CHECK(!chinese);
    // One record is broken, another has a name that is no key: the good one is read.
    json mixed = json::parse(good);
    mixed["apps"][application_key(kChat)] = {{"language", 7}};
    mixed["apps"]["org.example.Editor"] = mixed["apps"][application_key(kEditor)];
    const json kept = json::parse(after_a_switch(mixed.dump(), &chinese));
    CHECK(!chinese && kept["apps"].size() == 1);
    // Not JSON: started anew.
    CHECK(json::parse(after_a_switch("{\"apps\": ", &chinese))["apps"].size() == 1 && chinese);
    // A newer format, and a file over 4 MiB: not read and left as they are.
    json newer = json::parse(good);
    newer["version"] = 2;
    CHECK(after_a_switch(newer.dump(), &chinese) == newer.dump() && chinese);
    const std::string large = good + std::string(4 * 1024 * 1024, ' ');
    CHECK(after_a_switch(large, &chinese) == large && chinese);
    // "Clear" is the user's word: it takes their place.
    World world(scope("app"));
    world.shut_down();
    CHECK(write_file(file(), newer.dump()));
    world.start();
    CHECK(world.mgr().clear_app_languages());
    CHECK(json::parse(read_file(file()))["version"] == 1);
}

} // namespace

int main() {
    if (const int skipped = init_world_tests("zhiyi-app-memory-test")) return skipped;
    std::setvbuf(stdout, nullptr, _IONBF, 0);
    test_the_key();
    test_each_application_has_its_own();
    test_a_session_goes_to_another_application();
    test_what_is_never_remembered();
    test_switched_off();
    test_cleared();
    test_a_wrong_file();
    test_support::remove_tree(root());
    if (test_support::failures() == 0) std::printf("app_memory_test: ok\n");
    return test_support::failures() == 0 ? 0 : 1;
}
