// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#include "voice_key.h"

#include <algorithm>
#include <string>
#include <vector>

#include <cxxime/ipc_protocol.h>
#include <cxxime/key_event.h>

#include <zhiyi/vk_codes.h>

namespace zhiyi {
namespace mac {

namespace {

constexpr int kCombination = 1;
constexpr int kModifier = 2;
// A virtual key no key has: fed as "some other key" (mac/ime/Adapter/KeyMap.swift VK.noKey).
constexpr std::uint32_t kNoKey = 0xFC;

// The keys an ascii_composer.switch_key name stands for (text_service_gesture.cpp modifier_keys).
std::vector<std::uint32_t> modifier_keys(const std::string& name) {
    if (name == "Shift_L") return {VK_LSHIFT};
    if (name == "Shift_R") return {VK_RSHIFT};
    if (name == "Shift") return {VK_LSHIFT, VK_RSHIFT};
    if (name == "Control_L") return {VK_LCONTROL};
    if (name == "Control_R") return {VK_RCONTROL};
    if (name == "Control") return {VK_LCONTROL, VK_RCONTROL};
    if (name == "Alt_L") return {VK_LMENU};
    if (name == "Alt_R") return {VK_RMENU};
    if (name == "Alt") return {VK_LMENU, VK_RMENU};
    return {};
}

bool same_bindings(const std::vector<cxxime::GestureBinding>& a,
                   const std::vector<cxxime::GestureBinding>& b) {
    return std::equal(a.begin(), a.end(), b.begin(), b.end(),
                      [](const cxxime::GestureBinding& x, const cxxime::GestureBinding& y) {
                          return x.id == y.id && x.kind == y.kind && x.combination == y.combination &&
                                 x.key == y.key && x.hold == y.hold;
                      });
}

}  // namespace

bool VoiceKeyReader::has_modifier_binding(const cxxime::Config& config) {
    if (!config.voice_enable) return false;
    for (const auto& [name, style] : config.ascii_switch_key) {
        if (style == "toggle_voice" && !modifier_keys(name).empty()) return true;
    }
    return false;
}

std::shared_ptr<const cxxime::Config> VoiceKeyReader::service_config(
    const std::shared_ptr<const cxxime::Config>& config) {
    if (!config || config->voice_key_mode != "hold" || has_modifier_binding(*config)) return config;
    auto tapped = std::make_shared<cxxime::Config>(*config);
    tapped->voice_key_mode = "tap";
    return tapped;
}

void VoiceKeyReader::configure(const cxxime::Config& config) {
    select_keys_ = config.select_second_third;
    std::vector<cxxime::GestureBinding> bindings;
    const bool hold = config.voice_key_mode == "hold";
    const auto hold_ms = static_cast<std::uint32_t>(config.shortcut_hold_ms);
    if (config.voice_enable && config.voice_input_shortcut.enabled()) {
        cxxime::GestureBinding b;
        b.id = kCombination;
        b.combination = config.voice_input_shortcut;
        bindings.push_back(b);
    }
    if (config.voice_enable) {
        for (const auto& [name, style] : config.ascii_switch_key) {
            if (style != "toggle_voice") continue;
            for (std::uint32_t vk : modifier_keys(name)) {
                cxxime::GestureBinding b;
                b.id = kModifier;
                b.kind = cxxime::GestureKeyKind::kModifier;
                b.key = vk;
                b.hold = hold;
                bindings.push_back(b);
            }
        }
    }
    if (hold == hold_ && hold_ms == hold_ms_ && same_bindings(bindings, bindings_)) return;
    hold_ = hold;
    hold_ms_ = hold_ms;
    bindings_ = bindings;
    bound_ = !bindings.empty();
    tracker_.configure(std::move(bindings), hold_ms);
    armed_ = false;
    combination_down_ = 0;
}

bool VoiceKeyReader::key_down(std::uint32_t virtual_key, std::uint32_t modifiers, bool repeat,
                              std::uint64_t now_ms, const Send& send) {
    if (repeat && virtual_key == combination_down_) return true;
    const std::vector<cxxime::Gesture> gestures =
        tracker_.key(virtual_key, false, modifiers, false, now_ms);
    const bool combination = tracker_.owner(virtual_key) == kCombination;
    combination_down_ = combination ? virtual_key : 0;
    handle(gestures, send);
    // No key up will come.
    if (combination) tracker_.key(virtual_key, true, modifiers, false, now_ms);
    return combination;
}

void VoiceKeyReader::modifier(std::uint32_t virtual_key, bool down, std::uint32_t modifiers,
                              bool spoiled, std::uint64_t now_ms, const Send& send) {
    combination_down_ = 0;
    // A modifier cannot go down twice: the release of the press still here never reached us (made
    // while Command was down, say). "hold" ticks and finds that; "tap" runs no timer, and the old
    // press would swallow this one. What the old press was is not known, so it makes no tap.
    if (down && !hold_ && tracker_.owner(virtual_key) >= 0) {
        tracker_.tick(now_ms, [virtual_key](std::uint32_t key) { return key != virtual_key; });
    }
    // A held voice modifier is a long press, however long it lasted.
    if (!down && spoiled && !hold_) other_key(now_ms, send);
    handle(tracker_.key(virtual_key, !down, modifiers, false, now_ms), send);
}

void VoiceKeyReader::other_key(std::uint64_t now_ms, const Send& send) {
    combination_down_ = 0;
    handle(tracker_.key(kNoKey, false, 0, false, now_ms), send);
}

void VoiceKeyReader::tick(std::uint64_t now_ms,
                          const std::function<bool(std::uint32_t)>& held, const Send& send) {
    handle(tracker_.tick(now_ms, held), send);
}

void VoiceKeyReader::focus_lost(const Send& send) {
    combination_down_ = 0;
    handle(tracker_.focus_lost(), send);
    armed_ = false;
}

bool VoiceKeyReader::needs_ticks() const { return hold_ && tracker_.active(); }

bool VoiceKeyReader::picks_candidate(std::uint32_t key) const {
    if (select_keys_ == "shift") return key == VK_LSHIFT || key == VK_RSHIFT;
    if (select_keys_ == "ctrl") return key == VK_LCONTROL || key == VK_RCONTROL;
    return false;
}

// text_service_gesture.cpp _handle_key_gestures; the combination is never a long press here.
void VoiceKeyReader::handle(const std::vector<cxxime::Gesture>& gestures, const Send& send) {
    using cxxime::GestureEnd;
    using cxxime::GestureType;
    for (const cxxime::Gesture& g : gestures) {
        if (g.id == kCombination) {
            if (g.type == GestureType::kPress) send(cxxime::kVoiceKeyPress);
            continue;
        }
        // Issue #98: the engine picks a candidate with it, tapped or held.
        const bool starts = g.type == GestureType::kTap || g.type == GestureType::kHoldStart;
        if (starts && candidates_to_pick_ && picks_candidate(g.key)) continue;
        if (!hold_) {
            if (g.type == GestureType::kTap) send(cxxime::kVoiceKeyPress);
            continue;
        }
        if (g.type == GestureType::kHoldStart) {
            // Started now (a press while recording stops it instead).
            armed_ = send(cxxime::kVoiceKeyPress) == cxxime::kVoiceListening;
        } else if (g.type == GestureType::kHoldEnd) {
            const bool release = armed_ && g.end != GestureEnd::kFocusLost;
            armed_ = false;
            if (release) send(cxxime::kVoiceKeyRelease);
        } else if (g.type == GestureType::kTap || g.type == GestureType::kCancel) {
            const bool cancel = armed_;
            armed_ = false;
            if (cancel) send(cxxime::kVoiceKeyCancel);
        }
    }
}

}  // namespace mac
}  // namespace zhiyi
