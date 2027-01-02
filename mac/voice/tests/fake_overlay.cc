// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// zy_voice_overlay.h without a window: records what it is told.

#include <mutex>

#include "fake_overlay.h"

struct zy_voice_overlay {
    zy_voice_overlay_stop_fn clicked = nullptr;
    void* context = nullptr;
    bool alive = true;
};

namespace {

std::mutex g_mutex;
fake::OverlayState g_state;
zy_voice_overlay* g_current = nullptr;  // handles are never freed, so a late call is seen
std::function<void()> g_at_recognizing;

template <typename Change>
void with(zy_voice_overlay* overlay, Change change) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!overlay || !overlay->alive) {
        ++g_state.dead_calls;
        return;
    }
    change(g_state);
}

}  // namespace

namespace fake {

OverlayState overlay() {
    std::lock_guard<std::mutex> lock(g_mutex);
    return g_state;
}

void reset_overlay() {
    std::lock_guard<std::mutex> lock(g_mutex);
    g_state = OverlayState();
    g_current = nullptr;
    g_at_recognizing = {};
}

void at_recognizing(std::function<void()> hook) {
    std::lock_guard<std::mutex> lock(g_mutex);
    g_at_recognizing = std::move(hook);
}

void click_stop() {
    zy_voice_overlay* overlay = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_mutex);
        overlay = g_current;
        if (!overlay || !overlay->alive || g_state.bar != Bar::kListening) return;
    }
    if (overlay->clicked) overlay->clicked(overlay->context);
}

}  // namespace fake

extern "C" {

zy_voice_overlay* zy_voice_overlay_start(zy_voice_overlay_stop_fn stop_clicked, void* context) {
    std::lock_guard<std::mutex> lock(g_mutex);
    g_current = new zy_voice_overlay{stop_clicked, context, true};
    ++g_state.started;
    return g_current;
}

void zy_voice_overlay_stop(zy_voice_overlay* overlay) {
    with(overlay, [&](fake::OverlayState& state) {
        overlay->alive = false;
        ++state.stopped;
        state.bar = fake::Bar::kHidden;
    });
}

void zy_voice_overlay_update_config(zy_voice_overlay* overlay, const char* ui_language,
                                    const zy_voice_overlay_theme* theme, const char* font_family) {
    with(overlay, [&](fake::OverlayState& state) {
        state.language = ui_language ? ui_language : "";
        state.font = font_family ? font_family : "";
        state.has_theme = theme != nullptr;
        if (theme) state.theme = *theme;
    });
}

void zy_voice_overlay_show_listening(zy_voice_overlay* overlay) {
    with(overlay, [](fake::OverlayState& state) {
        state.bar = fake::Bar::kListening;
        state.partial.clear();
        state.time_left = -1;
    });
}

void zy_voice_overlay_add_level(zy_voice_overlay* overlay, float, bool speaking) {
    with(overlay, [&](fake::OverlayState& state) {
        ++state.levels;
        if (speaking) ++state.speaking_levels;
    });
}

void zy_voice_overlay_show_partial(zy_voice_overlay* overlay, const char* utf8, size_t length) {
    with(overlay, [&](fake::OverlayState& state) {
        if (state.bar != fake::Bar::kListening) return;
        state.partial.assign(utf8 ? utf8 : "", utf8 ? length : 0);
        state.partials.push_back(state.partial);
    });
}

void zy_voice_overlay_show_time_left(zy_voice_overlay* overlay, int32_t seconds) {
    with(overlay, [&](fake::OverlayState& state) {
        if (state.bar != fake::Bar::kListening) return;
        state.time_left = seconds;
        state.times_left.push_back(seconds);
    });
}

void zy_voice_overlay_show_recognizing(zy_voice_overlay* overlay) {
    std::function<void()> hook;
    {
        std::lock_guard<std::mutex> lock(g_mutex);
        hook = g_at_recognizing;
    }
    if (hook) hook();
    with(overlay, [](fake::OverlayState& state) { state.bar = fake::Bar::kRecognizing; });
}

void zy_voice_overlay_show_recognizing_plugin(zy_voice_overlay* overlay, const char* name, size_t length,
                                              int32_t seconds, bool keep_text) {
    with(overlay, [&](fake::OverlayState& state) {
        state.bar = fake::Bar::kRecognizing;
        state.plugin.assign(name ? name : "", name ? length : 0);
        state.seconds = seconds;
        state.kept = keep_text;
    });
}

void zy_voice_overlay_show_message(zy_voice_overlay* overlay, int32_t message) {
    with(overlay, [&](fake::OverlayState& state) {
        state.bar = fake::Bar::kMessage;
        state.message = message;
        state.messages.push_back(message);
        state.trouble.clear();
    });
}

void zy_voice_overlay_show_trouble(zy_voice_overlay* overlay, int32_t message, const char* utf8, size_t length) {
    with(overlay, [&](fake::OverlayState& state) {
        state.bar = fake::Bar::kMessage;
        state.message = message;
        state.messages.push_back(message);
        state.trouble.assign(utf8 ? utf8 : "", utf8 ? length : 0);
    });
}

void zy_voice_overlay_hide(zy_voice_overlay* overlay) {
    with(overlay, [](fake::OverlayState& state) { state.bar = fake::Bar::kHidden; });
}

void zy_voice_overlay_set_anchor(zy_voice_overlay* overlay, double x, double, double, double,
                                 int32_t client_window_level) {
    with(overlay, [&](fake::OverlayState& state) {
        state.anchor_x = x;
        state.anchor_level = client_window_level;
    });
}

}  // extern "C"
