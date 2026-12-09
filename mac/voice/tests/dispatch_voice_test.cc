// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Voice input from the keys: mac/core's dispatch and a real SessionManager over the test
// dictionaries, with the macOS voice hooks and voice_sessions() as the shell will use them. The
// microphone, detector, recognizers and overlay are made up.
//
// Needs the dictionary bundle of the mac_core tests (world_support.h); skipped (77) without it.

#include <unistd.h>

#include <cstdio>

#include <cxxime/key_event.h>

#include "fake_recognizers.h"
#include "service_world.h"
#include "watchdog.h"
#include "world_support.h"

namespace {

using namespace voice_test;
using zhiyi::mac::KeyDispatchOutput;

const std::string kText = "\xE4\xBD\xA0\xE5\xA5\xBD\xEF\xBC\x8C\xE4\xB8\x96\xE7\x95\x8C\xE3\x80\x82";  // 你好，世界。

struct Client {
    SessionManager& mgr;
    VoiceHooksMac& hooks;
    std::uint32_t id = 0;
    bool composing = false;
    std::string committed;

    Client(SessionManager& manager, VoiceHooksMac& voice, std::uint64_t capabilities)
        : mgr(manager), hooks(voice) {
        id = zhiyi::mac::start_session(mgr, capabilities).session_id;
        CHECK(id != 0);
        zhiyi::mac::dispatch_focus_in(mgr, id, &hooks);
    }
    KeyDispatchOutput send(std::uint32_t vk, bool up) {
        zhiyi::mac::KeyDispatchInput input;
        input.session_id = id;
        input.event.keycode = vk;
        input.event.is_key_up = up;
        input.was_composing = composing;
        const KeyDispatchOutput out = zhiyi::mac::dispatch_process_key(mgr, input, &hooks);
        committed += out.commit_text;
        if (!up) composing = out.composing;
        return out;
    }
    KeyDispatchOutput key(std::uint32_t vk) {
        const KeyDispatchOutput down = send(vk, false);
        send(vk, true);
        return down;
    }
    void type(const char* letters) {
        for (const char* c = letters; *c; ++c) key(world_support::vk_for(*c));
    }
};

void run() {
    world_support::WorldOptions options;
    options.tweak = [](cxxime::Config& config) {
        config.voice_enable = true;
        config.voice_model = "sensevoice";
        config.voice_auto_stop_ms = 0;
        config.voice_input_shortcut = {0, VK_F8};
    };
    world_support::World world(options);
    // With a user data folder set, the models are looked for under it (data_path.h).
    install_models(cxxime::local_data_dir());
    CHECK(cxxime::voice::find_installed(cxxime::voice::VoiceModel::kSenseVoice, nullptr));
    auto env = std::make_shared<Environment>();
    fake::Microphone mic;
    cxxime::voice::set_audio_source_factory(mic.factory());
    VoiceHooksMac hooks(env);
    CHECK(hooks.start(zhiyi::mac::voice_sessions(world.mgr()), world.config()));
    const std::uint64_t capabilities = world_support::kMacCapabilities | cxxime::kClientCapabilityVoiceInput;
    Client client(world.mgr(), hooks, capabilities);

    auto listen = [&](std::uint32_t vk) {
        const int opened = mic.opened;
        const KeyDispatchOutput out = client.key(vk);
        CHECK(out.eaten);
        CHECK(out.voice_state == cxxime::kVoiceListening);
        CHECK(wait_for([&] { return mic.opened == opened + 1; }, env.get()));
        return out;
    };
    auto text = [&](std::uint32_t want) {
        CHECK(wait_for([&] { return hooks.state(client.id) == want; }, env.get()));
        std::string out;
        CHECK(hooks.take_status(client.id, &out) == want);
        return out;
    };
    auto types_again = [&] {
        client.type("ni");
        CHECK(client.composing);
        client.key(VK_ESCAPE);
        CHECK(!client.composing);
    };

    // The voice key: what was being typed goes in as typed, and recording starts.
    client.type("ni");
    CHECK(client.composing);
    const KeyDispatchOutput started = listen(VK_F8);
    CHECK(started.commit_text == "ni");
    // While recording nothing reaches the input box.
    client.committed.clear();
    const KeyDispatchOutput letter = client.key('A');
    CHECK(letter.eaten && !letter.composing && letter.voice_state == cxxime::kVoiceListening);
    CHECK(client.key(VK_SPACE).eaten && client.committed.empty());
    // Esc drops it.
    const KeyDispatchOutput escape = client.key(VK_ESCAPE);
    CHECK(escape.eaten && escape.voice_state == cxxime::kVoiceIdle);
    CHECK(!mic.is_open());
    types_again();

    // The voice key again ends it; the text is taken once, then the keys are free.
    listen(VK_F8);
    CHECK(mic.push(fake::sound(1.0)));
    CHECK(client.key(VK_F8).voice_state == cxxime::kVoiceRecognizing);
    CHECK(!mic.is_open());
    CHECK(client.key('A').eaten);  // held until the text is taken
    CHECK(text(cxxime::kVoiceDone) == kText);
    types_again();

    // English punctuation of the session, read through voice_sessions().
    CHECK(world.mgr().toggle_punct(client.id).first == cxxime::IPCStatus::OK);
    listen(VK_F8);
    CHECK(mic.push(fake::sound(1.0)));
    client.key(VK_F8);
    CHECK(text(cxxime::kVoiceDone) == "\xE4\xBD\xA0\xE5\xA5\xBD, \xE4\xB8\x96\xE7\x95\x8C.");
    CHECK(world.mgr().toggle_punct(client.id).first == cxxime::IPCStatus::OK);

    // Focus out drops it and frees the keys.
    listen(VK_F8);
    zhiyi::mac::dispatch_focus_out(world.mgr(), client.id, &hooks);
    CHECK(!mic.is_open() && hooks.state(client.id) == cxxime::kVoiceIdle);
    zhiyi::mac::dispatch_focus_in(world.mgr(), client.id, &hooks);
    types_again();

    // Another session gets the focus; a session ends.
    {
        Client other(world.mgr(), hooks, capabilities);
        zhiyi::mac::dispatch_focus_in(world.mgr(), client.id, &hooks);
        listen(VK_F8);
        zhiyi::mac::dispatch_focus_in(world.mgr(), other.id, &hooks);
        CHECK(!mic.is_open() && hooks.state(client.id) == cxxime::kVoiceIdle);
        zhiyi::mac::dispatch_focus_in(world.mgr(), client.id, &hooks);
        types_again();
        listen(VK_F8);
        zhiyi::mac::end_session(world.mgr(), client.id, &hooks);
        CHECK(!mic.is_open() && hooks.active_session() == 0);
    }

    // A client that reads the voice key itself (a long press).
    Client holder(world.mgr(), hooks, capabilities | cxxime::kClientCapabilityVoiceKey);
    CHECK(holder.key(VK_F8).voice_state == cxxime::kVoiceIdle);  // the engine leaves the shortcut
    auto press = [&] {
        const int opened = mic.opened;
        CHECK(holder.send(cxxime::kVoiceKeyPress, false).voice_state == cxxime::kVoiceListening);
        CHECK(wait_for([&] { return mic.opened == opened + 1; }, env.get()));
    };
    press();
    CHECK(mic.push(fake::sound(1.0)));
    CHECK(holder.send(cxxime::kVoiceKeyRelease, false).voice_state == cxxime::kVoiceRecognizing);
    CHECK(!mic.is_open());
    CHECK(wait_for([&] { return hooks.state(holder.id) == cxxime::kVoiceDone; }, env.get()));
    std::string out;
    CHECK(hooks.take_status(holder.id, &out) == cxxime::kVoiceDone && out == kText);
    press();
    CHECK(holder.send(cxxime::kVoiceKeyCancel, false).voice_state == cxxime::kVoiceIdle);
    CHECK(!mic.is_open());

    hooks.stop();
    cxxime::voice::set_audio_source_factory({});
}

}  // namespace

int main() {
    test_support::start_watchdog(240, "mac_voice_dispatch_test");
    const int skipped = world_support::init_world_tests("zhiyi-voice-dispatch");
    if (skipped) return skipped;
    run();
    test_support::remove_tree(world_support::root());
    const int failures = test_support::failures();
    std::printf("%s: %d failures\n", failures ? "FAILED" : "ok", failures);
    return failures ? 1 : 0;
}
