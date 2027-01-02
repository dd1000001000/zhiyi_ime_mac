// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#include "overlay_check.h"

#include <atomic>
#include <cstring>
#include <thread>
#include <vector>

// VoiceOverlay::Message has eighteen values; the two of macOS follow them.
static_assert(ZY_VOICE_MESSAGE_FAILED == 8, "kFailed");
static_assert(ZY_VOICE_MESSAGE_PLUGIN_NOT_READY == 9, "the first plugin message");
static_assert(ZY_VOICE_MESSAGE_PLUGIN_LANGUAGE == 15, "the last plugin message");
static_assert(ZY_VOICE_MESSAGE_OWN_VOICE_NOT_FOUND == 16, "kOwnVoiceNotFound");
static_assert(ZY_VOICE_MESSAGE_SHORTENED == 17, "the last of VoiceOverlay::Message");
static_assert(ZY_VOICE_MESSAGE_MICROPHONE_ASK == 18, "the first macOS addition");
static_assert(ZY_VOICE_MESSAGE_SECURE_INPUT == 19, "the second");

extern "C" long zy_overlay_check_hammer(zy_voice_overlay* overlay, int threads, int rounds) {
    std::atomic<long> calls{0};
    std::vector<std::thread> all;
    for (int t = 0; t < threads; ++t) {
        all.emplace_back([overlay, rounds, t, &calls] {
            const zy_voice_overlay_theme theme = {0xffffff, 0xcccccc, 0x000000, 0x666666, 0xd77800, 0xffffff};
            const char* text = "so far \xE4\xBD\xA0\xE5\xA5\xBD \xF0\x9F\x91\x8D";
            for (int i = 0; i < rounds; ++i) {
                zy_voice_overlay_update_config(overlay, i % 2 ? "en-US" : "zh-CN", i % 3 ? &theme : nullptr,
                                               i % 5 ? nullptr : "Menlo");
                zy_voice_overlay_set_anchor(overlay, 100 + t, 100 + i % 7, 1, 18, 0);
                zy_voice_overlay_show_listening(overlay);
                zy_voice_overlay_add_level(overlay, (i % 10) / 10.0f, i % 2 == 0);
                zy_voice_overlay_show_partial(overlay, text, std::strlen(text));
                zy_voice_overlay_show_time_left(overlay, i % 12 - 1);
                zy_voice_overlay_show_partial(overlay, nullptr, 0);
                zy_voice_overlay_show_recognizing(overlay);
                zy_voice_overlay_show_recognizing_plugin(overlay, text, std::strlen(text), i % 90, i % 2 == 0);
                zy_voice_overlay_show_message(overlay, i % 20);
                zy_voice_overlay_show_trouble(overlay, i % 20, text, i % 3 ? std::strlen(text) : 0);
                zy_voice_overlay_hide(overlay);
                calls += 12;
            }
        });
    }
    for (std::thread& thread : all) thread.join();
    return calls.load();
}

extern "C" void zy_overlay_check_recording(zy_voice_overlay* overlay, const char* partial, int finish) {
    std::thread([=] {
        zy_voice_overlay_show_listening(overlay);
        for (int i = 0; i < 40; ++i) zy_voice_overlay_add_level(overlay, 0.5f, true);
        if (partial) zy_voice_overlay_show_partial(overlay, partial, std::strlen(partial));
        if (finish) zy_voice_overlay_show_recognizing(overlay);
    }).join();
}

extern "C" void zy_overlay_check_stop_on_thread(zy_voice_overlay* overlay) {
    std::thread([overlay] { zy_voice_overlay_stop(overlay); }).join();
}
