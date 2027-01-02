// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The default switch keys on macOS (mac/ime/README.md, "Default shortcuts on macOS"): the input
// style key is Ctrl+; because macOS takes Ctrl+Space for "Select the previous input source", and
// nothing the engine can be set to consume involves Command. No session and no dictionary: the
// defaults of Config, what a bad "shortcuts" block falls back to, and what the user can still set.

#include <string>

#include <zhiyi/vk_codes.h>

#include <cxxime/config.h>
#include <cxxime/key_event.h>
#include <cxxime/keyboard_shortcut.h>

#include "test_support.h"

namespace {

using cxxime::Config;
using cxxime::KeyboardShortcut;
using cxxime::kKeyModifierAlt;
using cxxime::kKeyModifierControl;
using cxxime::kKeyModifierShift;

// The defaults the macOS port documents.
void check_mac_defaults(const Config& c) {
    CHECK(c.english_style_shortcut == (KeyboardShortcut{kKeyModifierControl, VK_OEM_1}));
    // From 1.9.5 nothing for the punctuation and the width (Ctrl+. and Shift+Space before).
    CHECK(!c.punct_toggle_shortcut.enabled());
    CHECK(!c.shape_toggle_shortcut.enabled());
    CHECK(!c.ascii_toggle_shortcut.enabled());
    CHECK(!c.voice_input_shortcut.enabled());
    CHECK(!c.activate_ime_shortcut.enabled());
    CHECK(cxxime::keyboard_shortcut_string(c.english_style_shortcut) == "Ctrl+;");
}

// Chinese/English is a tap of Shift ("code": the letters typed so far are committed first).
void check_switch_keys(const Config& c) {
    const auto key = [&](const char* name) {
        const auto it = c.ascii_switch_key.find(name);
        return it == c.ascii_switch_key.end() ? std::string("<none>") : it->second;
    };
    CHECK(key("Shift_L") == "code");
    CHECK(key("Shift_R") == "code");
    CHECK(key("Control_L") == "noop");
    CHECK(key("Control_R") == "noop");
    // Option does nothing alone: not listed in data/default.json, "noop" after a reset.
    for (const char* option : {"Alt_L", "Alt_R"}) {
        CHECK(key(option) == "<none>" || key(option) == "noop");
    }
}

void test_default_values() {
    Config c;
    check_mac_defaults(c);
    CHECK(cxxime::switch_keys_valid(c));
    for (const KeyboardShortcut* s :
         {&c.english_style_shortcut, &c.punct_toggle_shortcut, &c.shape_toggle_shortcut}) {
        if (!s->enabled()) continue;
        CHECK(cxxime::is_valid_input_mode_shortcut(*s));
        // Option is typed symbols; Command cannot be a shortcut at all (the mask has no Command).
        CHECK((s->modifiers & kKeyModifierAlt) == 0);
        CHECK((s->modifiers & ~cxxime::kShortcutModifierMask) == 0);
        CHECK(!(s->modifiers == kKeyModifierControl && s->virtual_key == VK_SPACE));
    }
    // No Ctrl+Shift combination is a default of anything.
    for (const KeyboardShortcut* s : {&c.english_style_shortcut, &c.punct_toggle_shortcut,
                                      &c.shape_toggle_shortcut, &c.ascii_toggle_shortcut,
                                      &c.voice_input_shortcut}) {
        CHECK(s->modifiers != (kKeyModifierControl | kKeyModifierShift));
    }
    // A Command bit on a key is not part of a shortcut: the key event of the shell never has one,
    // and a shortcut with other bits than Shift/Ctrl/Alt matches nothing.
    cxxime::KeyEvent event;
    event.keycode = VK_OEM_1;
    event.modifiers = kKeyModifierControl;
    CHECK(c.english_style_shortcut.matches(event));
    event.keycode = VK_SPACE;
    CHECK(!c.english_style_shortcut.matches(event));
}

void test_empty_config_keeps_the_defaults() {
    Config c;
    CHECK(c.load_json("{}"));
    check_mac_defaults(c);
    // A shortcuts block that names none of them changes nothing.
    Config d;
    CHECK(d.load_json("{\"shortcuts\":{\"page_up\":\"-\"}}"));
    check_mac_defaults(d);
}

// The shipped data/default.json (what the app merges default.mac.json into) gives the same
// shortcuts, and the tap keys; reset_switch_keys (a bad block) gives the same tap keys.
void test_default_json() {
    Config c;
    CHECK(c.load(ZHIYI_DEFAULT_JSON));
    check_mac_defaults(c);
    check_switch_keys(c);
    Config d;
    CHECK(d.load_json("{\"shortcuts\":{\"english_style\":\"Ctrl+Z\"}}"));
    check_switch_keys(d);
}

void test_bad_block_falls_back_to_the_mac_defaults() {
    // A common application shortcut is not a switch key: the whole set resets, to Ctrl+; and not
    // to the Windows Ctrl+Space.
    {
        Config c;
        CHECK(c.load_json("{\"shortcuts\":{\"english_style\":\"Ctrl+Z\",\"punct_toggle\":\"Ctrl+,\"}}"));
        check_mac_defaults(c);
    }
    // Two keys that are the same.
    {
        Config c;
        CHECK(c.load_json("{\"shortcuts\":{\"english_style\":\"Ctrl+.\",\"punct_toggle\":\"Ctrl+.\"}}"));
        check_mac_defaults(c);
    }
    // Not a shortcut at all.
    {
        Config c;
        CHECK(c.load_json("{\"shortcuts\":{\"shape_toggle\":\"Cmd+Space\"}}"));
        check_mac_defaults(c);
    }
    // A conflict with the ascii toggle.
    {
        Config c;
        CHECK(c.load_json("{\"shortcuts\":{\"ascii_toggle\":\"Ctrl+;\"}}"));
        check_mac_defaults(c);
    }
}

void test_user_choices_are_kept() {
    // Ctrl+Space still works as a choice (it reaches the input method when the user has turned
    // the system shortcut off).
    {
        Config c;
        CHECK(c.load_json("{\"shortcuts\":{\"english_style\":\"Ctrl+Space\"}}"));
        CHECK(c.english_style_shortcut == (KeyboardShortcut{kKeyModifierControl, VK_SPACE}));
        CHECK(!c.punct_toggle_shortcut.enabled());
    }
    // The two that have no key any more can still be given one.
    {
        Config c;
        CHECK(c.load_json("{\"shortcuts\":{\"punct_toggle\":\"Ctrl+.\",\"shape_toggle\":\"Shift+Space\"}}"));
        CHECK(c.punct_toggle_shortcut == (KeyboardShortcut{kKeyModifierControl, VK_OEM_PERIOD}));
        CHECK(c.shape_toggle_shortcut == (KeyboardShortcut{kKeyModifierShift, VK_SPACE}));
    }
    // The style key off, a Chinese/English combination and a voice key on.
    {
        Config c;
        CHECK(c.load_json("{\"shortcuts\":{\"english_style\":\"disabled\",\"ascii_toggle\":\"Ctrl+E\","
                          "\"voice_input\":\"F5\"}}"));
        CHECK(!c.english_style_shortcut.enabled());
        CHECK(c.ascii_toggle_shortcut == (KeyboardShortcut{kKeyModifierControl, 'E'}));
        CHECK(c.voice_input_shortcut.enabled());
        CHECK(!c.punct_toggle_shortcut.enabled());
    }
}

} // namespace

int main() {
    test_default_values();
    test_empty_config_keeps_the_defaults();
    test_default_json();
    test_bad_block_falls_back_to_the_mac_defaults();
    test_user_choices_are_kept();
    const int failed = test_support::failures().load();
    std::printf(failed == 0 ? "all shortcut default checks passed\n" : "%d check(s) failed\n", failed);
    return failed == 0 ? 0 : 1;
}
