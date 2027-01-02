// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// class VoiceOverlay (voice_overlay_mac.h): the calls of the voice service go to
// the window of mac/voice/overlay through zy_voice_overlay.h. None of them waits for the main
// thread.
//
// The window's handle exists from start() to stop(). The settings and the caret's place are kept
// here, so that those given before start() (VoiceService::start reads the settings first) are not
// lost; every call holds the lock and does nothing without a handle, so that a thread that is
// late (a level of the last 32 ms) never touches a freed one.

#include "voice_overlay_mac.h"

#include <mutex>
#include <optional>
#include <utility>

#include <zhiyi/unicode.h>

#include "zy_voice_overlay.h"

static_assert(static_cast<int>(VoiceOverlay::Message::kFailed) == ZY_VOICE_MESSAGE_FAILED &&
                  static_cast<int>(VoiceOverlay::Message::kPluginLanguage) == ZY_VOICE_MESSAGE_PLUGIN_LANGUAGE &&
                  static_cast<int>(VoiceOverlay::Message::kOwnVoiceNotFound) == ZY_VOICE_MESSAGE_OWN_VOICE_NOT_FOUND &&
                  static_cast<int>(VoiceOverlay::Message::kShortened) == ZY_VOICE_MESSAGE_SHORTENED &&
                  ZY_VOICE_MESSAGE_MICROPHONE_ASK == ZY_VOICE_MESSAGE_SHORTENED + 1,
              "VoiceOverlay::Message and ZY_VOICE_MESSAGE_* are one list");
static_assert(static_cast<int>(VoiceOverlay::Message::kMicrophoneDenied) == ZY_VOICE_MESSAGE_MICROPHONE_DENIED,
              "VoiceOverlay::Message and ZY_VOICE_MESSAGE_* are one list");

struct VoiceOverlay::Impl {
    struct Config {
        std::string language;
        std::optional<zy_voice_overlay_theme> theme;
        std::string font;
    };
    struct Anchor {
        double x, y, width, height;
        int32_t level;
    };

    std::mutex mutex;
    zy_voice_overlay* handle = nullptr;
    std::optional<Config> config;
    std::optional<Anchor> anchor;
    VoiceUi::Clicked clicked;    // set before the handle exists, kept until destroyed
    std::uint32_t session = 0;   // whose recording the bar shows; 0 none

    // The stop button, on the main thread: of the recording the bar shows. The service only ends it
    // when it is still that session's (the bar may be a moment behind).
    static void stop_clicked(void* context) {
        auto* self = static_cast<Impl*>(context);
        std::uint32_t session = 0;
        {
            std::lock_guard<std::mutex> lock(self->mutex);
            session = self->session;
        }
        if (session && self->clicked) self->clicked(session, {cxxime::PopupTarget::kStop});
    }

    void apply_config_locked() {
        if (!handle || !config) return;
        zy_voice_overlay_update_config(handle, config->language.c_str(),
                                       config->theme ? &*config->theme : nullptr, config->font.c_str());
    }

    void apply_anchor_locked() {
        if (!handle || !anchor) return;
        zy_voice_overlay_set_anchor(handle, anchor->x, anchor->y, anchor->width, anchor->height,
                                    anchor->level);
    }

    template <typename Call>
    void with_handle(Call call) {
        std::lock_guard<std::mutex> lock(mutex);
        if (handle) call(handle);
    }
};

VoiceOverlay::VoiceOverlay() : impl_(std::make_unique<Impl>()) {}

VoiceOverlay::~VoiceOverlay() { stop(); }

void VoiceOverlay::start(Clicked clicked) {
    std::lock_guard<std::mutex> lock(impl_->mutex);
    if (impl_->handle) return;
    impl_->clicked = std::move(clicked);
    impl_->handle = zy_voice_overlay_start(&Impl::stop_clicked, impl_.get());
    impl_->apply_config_locked();
    impl_->apply_anchor_locked();
}

void VoiceOverlay::stop() {
    zy_voice_overlay* handle = nullptr;
    {
        std::lock_guard<std::mutex> lock(impl_->mutex);
        handle = impl_->handle;
        impl_->handle = nullptr;
        impl_->session = 0;
    }
    // No other call is inside a function with the handle: they all hold the lock above.
    if (handle) zy_voice_overlay_stop(handle);
}

void VoiceOverlay::update_config(const std::shared_ptr<const cxxime::Config>& config) {
    if (!config) return;
    // A skin styles the candidate window only.
    const cxxime::Config& look = config->unskinned_config ? *config->unskinned_config : *config;
    Impl::Config shown;
    shown.language = config->ui_language;
    shown.font = look.font_name;
    // The scheme of the candidate window, as build_theme_from_config (ui/src/theme.cc) picks it.
    // Following the system no theme is given: the bar then takes moon_light or moon_dark by the
    // system's appearance, and changes with it without a new configuration.
    auto scheme = look.preset_color_schemes.find(look.theme);
    if (scheme == look.preset_color_schemes.end()) scheme = look.preset_color_schemes.find("aqua");
    if (!look.theme_follow_system && scheme != look.preset_color_schemes.end()) {
        const auto& colors = scheme->second;
        zy_voice_overlay_theme theme;
        theme.background = static_cast<uint32_t>(colors.back_color) & 0xffffff;
        theme.border = static_cast<uint32_t>(colors.border_color) & 0xffffff;
        theme.text = static_cast<uint32_t>(colors.candidate_text_color) & 0xffffff;
        theme.comment_text = static_cast<uint32_t>(colors.comment_text_color) & 0xffffff;
        theme.accent = static_cast<uint32_t>(colors.hilited_candidate_back_color) & 0xffffff;
        theme.accent_text = static_cast<uint32_t>(colors.hilited_candidate_text_color) & 0xffffff;
        shown.theme = theme;
    }
    std::lock_guard<std::mutex> lock(impl_->mutex);
    impl_->config = std::move(shown);
    impl_->apply_config_locked();
}

void VoiceOverlay::set_anchor(double x, double y, double width, double height, int32_t window_level) {
    std::lock_guard<std::mutex> lock(impl_->mutex);
    impl_->anchor = Impl::Anchor{x, y, width, height, window_level};
    impl_->apply_anchor_locked();
}

void VoiceOverlay::show_listening(std::uint32_t session, const std::wstring& plugin) {
    // The recording goes to a plugin: its name where the text while speaking would be.
    const std::string name = plugin.empty() ? std::string() : zhiyi::platform::wide_to_utf8(L"\u2192 " + plugin);
    impl_->with_handle([&](zy_voice_overlay* handle) {
        impl_->session = session;
        zy_voice_overlay_show_listening(handle);
        if (!name.empty()) zy_voice_overlay_show_partial(handle, name.data(), name.size());
    });
}

void VoiceOverlay::add_level(float level, bool speaking) {
    impl_->with_handle([&](zy_voice_overlay* handle) { zy_voice_overlay_add_level(handle, level, speaking); });
}

void VoiceOverlay::show_partial(const std::wstring& text) {
    const std::string utf8 = zhiyi::platform::wide_to_utf8(text);
    impl_->with_handle(
        [&](zy_voice_overlay* handle) { zy_voice_overlay_show_partial(handle, utf8.data(), utf8.size()); });
}

void VoiceOverlay::show_time_left(int seconds) {
    impl_->with_handle([&](zy_voice_overlay* handle) { zy_voice_overlay_show_time_left(handle, seconds); });
}

void VoiceOverlay::show_recognizing(const std::wstring& plugin, int seconds) {
    const std::string name = zhiyi::platform::wide_to_utf8(plugin);
    impl_->with_handle([&](zy_voice_overlay* handle) {
        if (name.empty()) {
            zy_voice_overlay_show_recognizing(handle);
        } else {
            zy_voice_overlay_show_recognizing_plugin(handle, name.data(), name.size(), seconds, false);
        }
    });
}

void VoiceOverlay::show_recognizing_keeping_text(const std::wstring& plugin, int seconds) {
    const std::string name = zhiyi::platform::wide_to_utf8(plugin);
    impl_->with_handle([&](zy_voice_overlay* handle) {
        zy_voice_overlay_show_recognizing_plugin(handle, name.data(), name.size(), seconds, true);
    });
}

void VoiceOverlay::show_message(std::uint32_t, Message message, const std::wstring& trouble) {
    if (trouble.empty()) {
        show_notice(static_cast<int32_t>(message));
        return;
    }
    const std::string utf8 = zhiyi::platform::wide_to_utf8(trouble);
    impl_->with_handle([&](zy_voice_overlay* handle) {
        impl_->session = 0;
        zy_voice_overlay_show_trouble(handle, static_cast<int32_t>(message), utf8.data(), utf8.size());
    });
}

void VoiceOverlay::show_notice(int32_t message) {
    impl_->with_handle([&](zy_voice_overlay* handle) {
        impl_->session = 0;
        zy_voice_overlay_show_message(handle, message);
    });
}

void VoiceOverlay::hide() {
    impl_->with_handle([&](zy_voice_overlay* handle) {
        impl_->session = 0;
        zy_voice_overlay_hide(handle);
    });
}
