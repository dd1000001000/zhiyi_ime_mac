// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Voice input's bar on macOS (docs/voice-input.md), what VoiceBar (a popup of the popup host) is to
// the Windows server: the calls of the voice service go to the window of mac/voice/overlay through
// zy_voice_overlay.h. While recording it shows a microphone, a waveform that moves while someone
// speaks and a stop button, and the text recognized so far; then that the speech is being turned
// into text; or a short message that goes away by itself. It never takes the focus.
#ifndef ZHIYI_VOICE_OVERLAY_MAC_H_
#define ZHIYI_VOICE_OVERLAY_MAC_H_

#include <cstdint>
#include <memory>
#include <string>

#include <cxxime/config.h>

#include "voice_ui.h"

class VoiceOverlay : public VoiceUi {
public:
    VoiceOverlay();
    ~VoiceOverlay() override;
    VoiceOverlay(const VoiceOverlay&) = delete;
    VoiceOverlay& operator=(const VoiceOverlay&) = delete;

    void start(Clicked clicked) override;
    void stop() override;
    void update_config(const std::shared_ptr<const cxxime::Config>& config) override;

    // With a plugin its name follows the waveform (F3 8.1: the recording goes to it).
    void show_listening(std::uint32_t session, const std::wstring& plugin) override;
    void add_level(float level, bool speaking) override;
    void show_partial(const std::wstring& text) override;
    void show_time_left(int seconds) override;
    // With a plugin: its name and the seconds waited, and that Esc cancels.
    void show_recognizing(const std::wstring& plugin = {}, int seconds = -1) override;
    // F3 "stream": recognizing, the plugin's last text while speaking still shown (greyed).
    void show_recognizing_keeping_text(const std::wstring& plugin, int seconds) override;
    void show_message(std::uint32_t session, Message message, const std::wstring& trouble) override;
    void hide() override;

    // A ZY_VOICE_MESSAGE_* number (zy_voice_overlay.h): also the messages only macOS has.
    void show_notice(int32_t message) override;
    // Where the caret is and the level of the client's window (zy_voice_overlay_set_anchor).
    void set_anchor(double x, double y, double width, double height, int32_t window_level) override;

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

#endif  // ZHIYI_VOICE_OVERLAY_MAC_H_
