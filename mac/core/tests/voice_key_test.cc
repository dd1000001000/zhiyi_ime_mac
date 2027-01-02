// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// zhiyi::mac::VoiceKeyReader (../voice_key.h) with a made-up clock and a made-up engine: the
// bindings, tap and hold, short presses, lost releases, other keys meanwhile, the focus, and the
// settings the voice service gets.

#include <cstdint>
#include <cstdio>
#include <memory>
#include <string>
#include <vector>

#include <cxxime/ipc_protocol.h>
#include <cxxime/key_event.h>

#include <zhiyi/vk_codes.h>

#include "test_support.h"
#include "voice_key.h"

namespace {

using cxxime::kVoiceKeyCancel;
using cxxime::kVoiceKeyPress;
using cxxime::kVoiceKeyRelease;
using zhiyi::mac::VoiceKeyReader;

constexpr std::uint32_t kSemicolon = 0xBA;
constexpr std::uint32_t kControl = cxxime::kKeyModifierControl;
constexpr std::uint32_t kShift = cxxime::kKeyModifierShift;
constexpr std::uint32_t kAlt = cxxime::kKeyModifierAlt;

// What was sent, and an engine that records as the real one does.
struct Engine {
    std::vector<std::uint32_t> sent;
    std::uint32_t state = cxxime::kVoiceIdle;
    bool refuses = false;

    VoiceKeyReader::Send send() {
        return [this](std::uint32_t code) {
            sent.push_back(code);
            if (code == kVoiceKeyPress) {
                if (state == cxxime::kVoiceListening) {
                    state = cxxime::kVoiceRecognizing;
                } else if (!refuses) {
                    state = cxxime::kVoiceListening;
                }
            } else if (code == kVoiceKeyRelease) {
                state = cxxime::kVoiceRecognizing;
            } else if (code == kVoiceKeyCancel) {
                state = cxxime::kVoiceIdle;
            }
            return state;
        };
    }
    // What was sent since the last call, as letters: P press, R release, C cancel.
    std::string take() {
        std::string out;
        for (std::uint32_t code : sent) {
            out += code == kVoiceKeyPress ? 'P' : code == kVoiceKeyRelease ? 'R' : code == kVoiceKeyCancel ? 'C' : '?';
        }
        sent.clear();
        return out;
    }
};

cxxime::Config config(const std::string& mode, const std::string& modifier_name = "",
                      bool combination = false, bool enabled = true) {
    cxxime::Config c;
    c.voice_enable = enabled;
    c.voice_key_mode = mode;
    c.shortcut_hold_ms = 400;
    c.ascii_switch_key.clear();
    c.ascii_switch_key["Shift_L"] = "commit_code";  // another binding that must not matter
    if (!modifier_name.empty()) c.ascii_switch_key[modifier_name] = "toggle_voice";
    c.voice_input_shortcut = {};
    if (combination) {
        c.voice_input_shortcut.modifiers = kControl;
        c.voice_input_shortcut.virtual_key = kSemicolon;
    }
    return c;
}

const auto all_held = [](std::uint32_t) { return true; };
const auto none_held = [](std::uint32_t) { return false; };

void test_unbound() {
    for (const auto& c : {config("tap"), config("tap", "Control_R", true, /*enabled=*/false),
                          config("hold", "Control_R", true, false)}) {
        VoiceKeyReader reader;
        reader.configure(c);
        Engine engine;
        CHECK(!reader.bound());
        CHECK(!reader.key_down(kSemicolon, kControl, false, 0, engine.send()));
        reader.modifier(VK_RCONTROL, true, kControl, false, 10, engine.send());
        CHECK(!reader.needs_ticks());
        reader.tick(1000, all_held, engine.send());
        reader.modifier(VK_RCONTROL, false, 0, false, 1100, engine.send());
        CHECK(engine.take().empty());
    }
    // Before any configure.
    VoiceKeyReader reader;
    Engine engine;
    CHECK(!reader.key_down(kSemicolon, kControl, false, 0, engine.send()));
    CHECK(engine.take().empty());
}

void test_combination() {
    for (const char* mode : {"tap", "hold"}) {
        VoiceKeyReader reader;
        reader.configure(config(mode, "", true));
        Engine engine;
        CHECK(reader.bound());
        CHECK(reader.key_down(kSemicolon, kControl, false, 0, engine.send()));
        CHECK(engine.take() == "P");
        // The auto-repeat of the held combination is its own and does nothing.
        CHECK(reader.key_down(kSemicolon, kControl, true, 500, engine.send()));
        CHECK(reader.key_down(kSemicolon, kControl, true, 600, engine.send()));
        CHECK(engine.take().empty());
        // Never held: there is no key up to end it.
        CHECK(!reader.needs_ticks());
        reader.tick(2000, none_held, engine.send());
        CHECK(engine.take().empty());
        CHECK(reader.key_down(kSemicolon, kControl, false, 3000, engine.send()));  // stops
        CHECK(engine.take() == "P");
        // Not the combination: another modifier set, another key.
        CHECK(!reader.key_down(kSemicolon, kControl | kShift, false, 4000, engine.send()));
        CHECK(!reader.key_down(kSemicolon, 0, false, 4000, engine.send()));
        CHECK(!reader.key_down('A', kControl, false, 4000, engine.send()));
        // Caps Lock on does not matter.
        CHECK(reader.key_down(kSemicolon, kControl | cxxime::kKeyModifierCapsLock, false, 4100, engine.send()));
        CHECK(engine.take() == "P");
        // A repeat of another key after the combination is not swallowed.
        CHECK(!reader.key_down('A', 0, false, 5000, engine.send()));
        CHECK(!reader.key_down('A', 0, true, 5100, engine.send()));
        CHECK(!reader.key_down(kSemicolon, 0, true, 5200, engine.send()));
    }
}

void test_tap() {
    VoiceKeyReader reader;
    reader.configure(config("tap", "Control_R"));
    Engine engine;
    reader.modifier(VK_RCONTROL, true, kControl, false, 0, engine.send());
    CHECK(engine.take().empty());
    CHECK(!reader.needs_ticks());  // a tap needs no timer
    reader.modifier(VK_RCONTROL, false, 0, false, 100, engine.send());
    CHECK(engine.take() == "P");
    // The left Control is not bound.
    reader.modifier(VK_LCONTROL, true, kControl, false, 200, engine.send());
    reader.modifier(VK_LCONTROL, false, 0, false, 250, engine.send());
    CHECK(engine.take().empty());
    // The shell says it was no tap.
    reader.modifier(VK_RCONTROL, true, kControl, false, 300, engine.send());
    reader.modifier(VK_RCONTROL, false, 0, true, 2000, engine.send());
    CHECK(engine.take().empty());
    // Another key meanwhile: a combination, not a tap.
    reader.modifier(VK_RCONTROL, true, kControl, false, 2100, engine.send());
    CHECK(!reader.key_down('C', kControl, false, 2150, engine.send()));
    reader.modifier(VK_RCONTROL, false, 0, false, 2200, engine.send());
    CHECK(engine.take().empty());
    // Command, Caps Lock and the like meanwhile.
    reader.modifier(VK_RCONTROL, true, kControl, false, 2300, engine.send());
    reader.other_key(2350, engine.send());
    reader.modifier(VK_RCONTROL, false, 0, false, 2400, engine.send());
    CHECK(engine.take().empty());
    // Another modifier meanwhile.
    reader.modifier(VK_RCONTROL, true, kControl, false, 2500, engine.send());
    reader.modifier(VK_LSHIFT, true, kControl | kShift, false, 2550, engine.send());
    reader.modifier(VK_LSHIFT, false, kControl, false, 2600, engine.send());
    reader.modifier(VK_RCONTROL, false, 0, false, 2650, engine.send());
    CHECK(engine.take().empty());
    // Pressed while another modifier is held: not alone.
    reader.modifier(VK_LSHIFT, true, kShift, false, 2700, engine.send());
    reader.modifier(VK_RCONTROL, true, kShift | kControl, false, 2750, engine.send());
    reader.modifier(VK_RCONTROL, false, kShift, false, 2800, engine.send());
    reader.modifier(VK_LSHIFT, false, 0, false, 2850, engine.send());
    CHECK(engine.take().empty());
    // And a plain tap still works afterwards.
    reader.modifier(VK_RCONTROL, true, kControl, false, 3000, engine.send());
    reader.modifier(VK_RCONTROL, false, 0, false, 3050, engine.send());
    CHECK(engine.take() == "P");
}

// Tap mode runs no timer, so a release the shell never gave (one made while Command was down, or
// one no event told of) leaves the press behind. The next down says that it is over.
void test_tap_with_a_lost_release() {
    VoiceKeyReader reader;
    reader.configure(config("tap", "Control_R"));
    Engine engine;
    // Released while Command was down: the shell gives Command as another key, the release not.
    reader.modifier(VK_RCONTROL, true, kControl, false, 0, engine.send());
    reader.other_key(50, engine.send());
    reader.modifier(VK_RCONTROL, true, kControl, false, 1000, engine.send());
    CHECK(engine.take().empty());
    reader.modifier(VK_RCONTROL, false, 0, false, 1100, engine.send());
    CHECK(engine.take() == "P");
    // Lost with nothing else pressed: no tap is made up for the press that was lost, neither then
    // nor at the next down.
    reader.modifier(VK_RCONTROL, true, kControl, false, 2000, engine.send());
    reader.modifier(VK_RCONTROL, true, kControl, false, 3000, engine.send());
    CHECK(engine.take().empty());
    reader.modifier(VK_RCONTROL, false, 0, false, 3100, engine.send());
    CHECK(engine.take() == "P");
    // The new press is judged by itself: another modifier with it is no tap.
    reader.modifier(VK_RCONTROL, true, kControl, false, 4000, engine.send());
    reader.modifier(VK_RCONTROL, true, kShift | kControl, false, 5000, engine.send());
    reader.modifier(VK_RCONTROL, false, kShift, false, 5100, engine.send());
    CHECK(engine.take().empty());
    // Both sides bound: the other side's press is not the lost one's business.
    reader.configure(config("tap", "Control"));
    reader.modifier(VK_RCONTROL, true, kControl, false, 6000, engine.send());
    reader.other_key(6050, engine.send());
    reader.modifier(VK_LCONTROL, true, kControl, false, 7000, engine.send());
    reader.modifier(VK_LCONTROL, false, 0, false, 7100, engine.send());
    CHECK(engine.take() == "P");
    reader.modifier(VK_RCONTROL, true, kControl, false, 8000, engine.send());
    reader.modifier(VK_RCONTROL, false, 0, false, 8100, engine.send());
    CHECK(engine.take() == "P");
}

void test_names() {
    const struct {
        const char* name;
        std::vector<std::uint32_t> keys;
        std::uint32_t modifier;
    } cases[] = {
        {"Shift_L", {VK_LSHIFT}, kShift},     {"Shift_R", {VK_RSHIFT}, kShift},
        {"Shift", {VK_LSHIFT, VK_RSHIFT}, kShift},
        {"Control_L", {VK_LCONTROL}, kControl}, {"Control_R", {VK_RCONTROL}, kControl},
        {"Control", {VK_LCONTROL, VK_RCONTROL}, kControl},
        {"Alt_L", {VK_LMENU}, kAlt},          {"Alt_R", {VK_RMENU}, kAlt},
        {"Alt", {VK_LMENU, VK_RMENU}, kAlt},
    };
    const std::uint32_t all[] = {VK_LSHIFT, VK_RSHIFT, VK_LCONTROL, VK_RCONTROL, VK_LMENU, VK_RMENU};
    for (const auto& c : cases) {
        VoiceKeyReader reader;
        cxxime::Config settings = config("tap");
        settings.ascii_switch_key.clear();
        settings.ascii_switch_key[c.name] = "toggle_voice";
        reader.configure(settings);
        CHECK(VoiceKeyReader::has_modifier_binding(settings));
        for (std::uint32_t vk : all) {
            Engine engine;
            reader.modifier(vk, true, vk <= VK_RSHIFT ? kShift : vk <= VK_RCONTROL ? kControl : kAlt, false, 0,
                            engine.send());
            reader.modifier(vk, false, 0, false, 50, engine.send());
            bool bound = false;
            for (std::uint32_t k : c.keys) bound = bound || k == vk;
            const std::string sent = engine.take();
            if (sent != (bound ? "P" : "")) std::printf("name %s key %X sent '%s'\n", c.name, vk, sent.c_str());
            CHECK(sent == (bound ? "P" : ""));
        }
    }
    cxxime::Config caps = config("tap");
    caps.ascii_switch_key["Caps_Lock"] = "toggle_voice";
    CHECK(!VoiceKeyReader::has_modifier_binding(caps));
}

void test_hold() {
    VoiceKeyReader reader;
    reader.configure(config("hold", "Control_R"));
    {
        Engine engine;
        reader.modifier(VK_RCONTROL, true, kControl, false, 1000, engine.send());
        CHECK(reader.needs_ticks());
        reader.tick(1100, all_held, engine.send());
        reader.tick(1399, all_held, engine.send());
        CHECK(engine.take().empty());
        reader.tick(1400, all_held, engine.send());
        CHECK(engine.take() == "P");
        reader.tick(1500, all_held, engine.send());
        reader.tick(9000, all_held, engine.send());
        CHECK(engine.take().empty());
        // However long it lasted, and whatever the shell thinks of it as a tap.
        reader.modifier(VK_RCONTROL, false, 0, /*spoiled=*/true, 9100, engine.send());
        CHECK(engine.take() == "R");
        CHECK(!reader.needs_ticks());
    }
    {  // too short: nothing at all
        Engine engine;
        reader.modifier(VK_RCONTROL, true, kControl, false, 10000, engine.send());
        reader.tick(10300, all_held, engine.send());
        reader.modifier(VK_RCONTROL, false, 0, false, 10350, engine.send());
        CHECK(engine.take().empty());
        CHECK(!reader.needs_ticks());
    }
    {  // refused (no model, no permission): the release ends nothing
        Engine engine;
        engine.refuses = true;
        reader.modifier(VK_RCONTROL, true, kControl, false, 20000, engine.send());
        reader.tick(20400, all_held, engine.send());
        reader.modifier(VK_RCONTROL, false, 0, false, 21000, engine.send());
        CHECK(engine.take() == "P");
    }
    {  // the release is lost: the tick finds the key up
        Engine engine;
        reader.modifier(VK_RCONTROL, true, kControl, false, 30000, engine.send());
        reader.tick(30400, all_held, engine.send());
        CHECK(engine.take() == "P");
        std::uint32_t asked = 0;
        reader.tick(30430, [&](std::uint32_t vk) { asked = vk; return false; }, engine.send());
        CHECK(asked == VK_RCONTROL);
        CHECK(engine.take() == "R");
        CHECK(!reader.needs_ticks());
        reader.modifier(VK_RCONTROL, false, 0, false, 30500, engine.send());  // late: nothing
        CHECK(engine.take().empty());
    }
    {  // lost before the long press began: nothing
        Engine engine;
        reader.modifier(VK_RCONTROL, true, kControl, false, 40000, engine.send());
        reader.tick(40100, none_held, engine.send());
        reader.tick(41000, none_held, engine.send());
        CHECK(engine.take().empty());
        CHECK(!reader.needs_ticks());
    }
    {  // another key while recording: dropped
        Engine engine;
        reader.modifier(VK_RCONTROL, true, kControl, false, 50000, engine.send());
        reader.tick(50400, all_held, engine.send());
        CHECK(engine.take() == "P");
        CHECK(!reader.key_down('C', kControl, false, 50600, engine.send()));
        CHECK(engine.take() == "C");
        reader.modifier(VK_RCONTROL, false, 0, false, 50900, engine.send());
        CHECK(engine.take().empty());
    }
    {  // another key before it began: never starts
        Engine engine;
        reader.modifier(VK_RCONTROL, true, kControl, false, 60000, engine.send());
        reader.other_key(60100, engine.send());
        reader.tick(61000, all_held, engine.send());
        reader.modifier(VK_RCONTROL, false, 0, false, 61100, engine.send());
        CHECK(engine.take().empty());
    }
    {  // the input box loses the focus: nothing is sent, now or at the release
        Engine engine;
        reader.modifier(VK_RCONTROL, true, kControl, false, 70000, engine.send());
        reader.tick(70400, all_held, engine.send());
        CHECK(engine.take() == "P");
        reader.focus_lost(engine.send());
        CHECK(!reader.needs_ticks());
        reader.modifier(VK_RCONTROL, false, 0, false, 70600, engine.send());
        reader.tick(71000, all_held, engine.send());
        CHECK(engine.take().empty());
    }
    {  // settings that say the same about the voice key keep the press
        Engine engine;
        reader.modifier(VK_RCONTROL, true, kControl, false, 80000, engine.send());
        reader.tick(80400, all_held, engine.send());
        CHECK(engine.take() == "P");
        reader.configure(config("hold", "Control_R"));
        CHECK(reader.needs_ticks());
        reader.modifier(VK_RCONTROL, false, 0, false, 80600, engine.send());
        CHECK(engine.take() == "R");
    }
    {  // other voice key settings meanwhile: forgotten
        Engine engine;
        reader.modifier(VK_RCONTROL, true, kControl, false, 81000, engine.send());
        reader.tick(81400, all_held, engine.send());
        CHECK(engine.take() == "P");
        cxxime::Config longer = config("hold", "Control_R");
        longer.shortcut_hold_ms += 100;
        reader.configure(longer);
        CHECK(!reader.needs_ticks());
        reader.modifier(VK_RCONTROL, false, 0, false, 81600, engine.send());
        CHECK(engine.take().empty());
        reader.configure(config("hold", "Control_R"));
    }
    {  // the hold time is the setting's
        cxxime::Config slow = config("hold", "Control_R");
        slow.shortcut_hold_ms = 900;
        VoiceKeyReader other;
        other.configure(slow);
        Engine engine;
        other.modifier(VK_RCONTROL, true, kControl, false, 0, engine.send());
        other.tick(899, all_held, engine.send());
        CHECK(engine.take().empty());
        other.tick(900, all_held, engine.send());
        CHECK(engine.take() == "P");
    }
}

void test_service_config() {
    const auto shared = [](cxxime::Config c) { return std::make_shared<const cxxime::Config>(std::move(c)); };
    const auto held = shared(config("hold", "Control_R", true));
    CHECK(VoiceKeyReader::service_config(held) == held);
    const auto tapped = shared(config("tap", "", true));
    CHECK(VoiceKeyReader::service_config(tapped) == tapped);
    // Only a combination, which cannot be held here: as "tap", and the rest as it was.
    cxxime::Config c = config("hold", "", true);
    c.voice_auto_stop_ms = 1234;
    const auto only_combination = shared(c);
    const auto given = VoiceKeyReader::service_config(only_combination);
    CHECK(given != only_combination);
    CHECK(given->voice_key_mode == "tap");
    CHECK(given->voice_auto_stop_ms == 1234);
    CHECK(given->voice_enable);
    CHECK(only_combination->voice_key_mode == "hold");
    CHECK(VoiceKeyReader::service_config(nullptr) == nullptr);
}

// A voice combination that is also another switch shortcut never reaches the reader (or the Windows
// text service, whose gesture slots would give the other one priority): the settings loader, which
// both use, takes neither.
void test_no_shared_combination() {
    for (const char* other : {"english_style", "punct_toggle", "shape_toggle", "ascii_toggle"}) {
        cxxime::Config loaded;
        CHECK(loaded.load_json(std::string(R"({"voice":{"enable":true},"shortcuts":{"voice_input":"Ctrl+J",")") +
                               other + R"(":"Ctrl+J"}})"));
        CHECK(!loaded.voice_input_shortcut.enabled());
        VoiceKeyReader reader;
        reader.configure(loaded);
        Engine engine;
        CHECK(!reader.key_down('J', kControl, false, 0, engine.send()));
        CHECK(engine.take().empty());
    }
    // Alone it is the voice key.
    cxxime::Config alone;
    CHECK(alone.load_json(R"({"voice":{"enable":true},"shortcuts":{"voice_input":"Ctrl+J"}})"));
    VoiceKeyReader reader;
    reader.configure(alone);
    Engine engine;
    CHECK(reader.key_down('J', kControl, false, 0, engine.send()));
    CHECK(engine.take() == "P");
}

// Issue #98: a modifier that picks a candidate is no voice key while there is one to pick.
void test_a_modifier_that_picks_a_candidate() {
    const struct {
        const char* setting;
        const char* bound;
        std::uint32_t key, flag;
        bool gives_way;
    } cases[] = {{"ctrl", "Control_R", VK_RCONTROL, kControl, true}, {"ctrl", "Control_L", VK_LCONTROL, kControl, true},
                 {"shift", "Shift_R", VK_RSHIFT, kShift, true},      {"shift", "Control_R", VK_RCONTROL, kControl, false},
                 {"ctrl", "Shift_R", VK_RSHIFT, kShift, false},      {"ctrl", "Alt_R", VK_RMENU, kAlt, false},
                 {"semicolon_quote", "Control_R", VK_RCONTROL, kControl, false}, {"", "Control_R", VK_RCONTROL, kControl, false}};
    for (const auto& c : cases) {
        for (const bool hold : {false, true}) {
            for (const bool to_pick : {true, false}) {
                VoiceKeyReader reader;
                cxxime::Config settings = config(hold ? "hold" : "tap", c.bound, true);
                settings.select_second_third = c.setting;
                reader.configure(settings);
                Engine engine;
                reader.set_candidates_to_pick(to_pick);
                reader.modifier(c.key, true, c.flag, false, 0, engine.send());
                if (hold) reader.tick(500, all_held, engine.send());
                reader.modifier(c.key, false, 0, false, hold ? 900 : 100, engine.send());
                const std::string sent = engine.take();
                CHECK(sent == (to_pick && c.gives_way ? "" : hold ? "PR" : "P"));
                // The combination is no pick, whatever is shown.
                CHECK(reader.key_down(kSemicolon, kControl, false, 2000, engine.send()));
                CHECK(engine.take() == "P");
            }
        }
    }
    // The setting alone, changed with the same voice settings, counts at once.
    VoiceKeyReader reader;
    cxxime::Config settings = config("tap", "Control_R");
    reader.configure(settings);
    settings.select_second_third = "ctrl";
    reader.configure(settings);
    reader.set_candidates_to_pick(true);
    Engine engine;
    reader.modifier(VK_RCONTROL, true, kControl, false, 0, engine.send());
    reader.modifier(VK_RCONTROL, false, 0, false, 100, engine.send());
    CHECK(engine.take().empty());
}

}  // namespace

int main() {
    test_unbound();
    test_combination();
    test_tap();
    test_tap_with_a_lost_release();
    test_names();
    test_hold();
    test_service_config();
    test_no_shared_combination();
    test_a_modifier_that_picks_a_candidate();
    const int failed = test_support::failures().load();
    std::printf("voice key: %s (%d failed checks)\n", failed ? "FAILED" : "ok", failed);
    return failed ? 1 : 0;
}
