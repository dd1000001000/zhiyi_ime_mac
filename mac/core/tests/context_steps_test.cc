// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The text before the caret as the models get it (Windows 1.9.4): steady_text drops it in blocks, the numbers
// in the settings are steps, and only a plugin gets the user's. No dictionaries.

#include <algorithm>
#include <cstdio>
#include <string>

#include <cxxime/config.h>
#include <cxxime/context_budget.h>
#include <cxxime/model_provider.h>
#include <cxxime/steady_text.h>

#include "test_support.h"

namespace {

using cxxime::Config;
using cxxime::ContextRole;
using cxxime::count_characters;
using cxxime::steady_text;

// `count` characters that do not repeat within a window: 一, 丁, ... from number `from` on.
std::string characters(std::size_t from, std::size_t count) {
    std::string text;
    for (std::size_t i = from; i < from + count; ++i) {
        const unsigned code = 0x4E00 + static_cast<unsigned>(i);
        text += static_cast<char>(0xE0 | (code >> 12));
        text += static_cast<char>(0x80 | ((code >> 6) & 0x3F));
        text += static_cast<char>(0x80 | (code & 0x3F));
    }
    return text;
}

void test_counting() {
    const std::string text = "a\xE4\xBD\xA0\xF0\x9F\x98\x80z";  // a 你 😀 z
    CHECK(count_characters("") == 0 && count_characters(text) == 4);
    CHECK(cxxime::first_characters(text, 0).empty() && cxxime::last_characters(text, 0).empty());
    CHECK(cxxime::first_characters(text, 2) == "a\xE4\xBD\xA0");
    CHECK(cxxime::last_characters(text, 2) == "\xF0\x9F\x98\x80z");
    CHECK(cxxime::first_characters(text, 9) == text && cxxime::last_characters(text, 9) == text);
}

void test_typing_on_keeps_the_start() {
    for (const std::size_t room : {64u, 128u, 256u, 512u}) {
        std::string start, last;
        std::size_t moves = 0, least = room;
        const std::size_t typed = room * 4;
        for (std::size_t length = 1; length <= typed; ++length) {
            const std::string text = characters(0, length);
            const std::string sent = steady_text(text, room, &start);
            CHECK(text.size() >= sent.size() && text.compare(text.size() - sent.size(), sent.size(), sent) == 0);
            CHECK(count_characters(sent) <= room);
            CHECK(steady_text(text, room, &start) == sent);  // asked twice: the same
            if (!last.empty() && sent.compare(0, last.size(), last) != 0) ++moves;
            if (length >= room) least = std::min(least, count_characters(sent));
            last = sent;
        }
        // A window that slides would have moved with every character.
        CHECK(moves >= 1 && moves <= typed / (room / 4) + 1);
        CHECK(least == room * 3 / 4);
    }
}

void test_a_small_window_slides() {
    std::string start;
    CHECK(steady_text(characters(0, 100), 0, &start).empty());
    for (std::size_t length : {40u, 41u, 42u}) {
        CHECK(steady_text(characters(0, length), 32, &start) == characters(length - 32, 32));
    }
    CHECK(steady_text(characters(0, 63), 63, &start) == characters(0, 63));  // full and not cut
}

void test_where_it_is_cut() {
    // The first text of all: whole while under 7/8 of the room, else its last 3/4.
    std::string start;
    CHECK(steady_text(characters(0, 111), 128, &start) == characters(0, 111));
    start.clear();
    CHECK(steady_text(characters(0, 112), 128, &start) == characters(16, 96));
    CHECK(start == characters(16, 32));
    // Up to the room behind that start, then a quarter goes.
    CHECK(steady_text(characters(0, 144), 128, &start) == characters(16, 128));
    CHECK(steady_text(characters(0, 145), 128, &start) == characters(49, 96));
    // The caret went back: the old start is of use while half of the room is behind it.
    start = characters(100, 32);
    CHECK(steady_text(characters(0, 164), 128, &start) == characters(100, 64));
    start = characters(100, 32);
    CHECK(steady_text(characters(0, 163), 128, &start) == characters(67, 96));
    // At the front of the text there is no more to send.
    start = characters(0, 32);
    CHECK(steady_text(characters(0, 40), 128, &start) == characters(0, 40));
    // Another text.
    CHECK(steady_text(characters(5000, 200), 128, &start) == characters(5104, 96));
}

void test_steps() {
    const std::pair<int, int> rows[] = {{-5, 0}, {0, 0}, {1, 0}, {31, 0}, {32, 32}, {100, 64}, {127, 64}, {128, 128},
                                        {300, 256}, {700, 512}, {1023, 512}, {1024, 1024}, {5000, 1024}};
    for (const auto& [chars, step] : rows) {
        if (cxxime::context_step(chars) != step) std::printf("  %d\n", chars);
        CHECK(cxxime::context_step(chars) == step);
    }
}

void test_only_a_plugin_gets_the_users_number() {
    Config config;
    CHECK(config.load_json(R"({"context": {"rank": 700, "compose": 40, "next": 1024, "translate": 1000}})"));
    CHECK(config.context.rank == 512 && config.context.compose == 32 && config.context.next == 1024 &&
          config.context.translate == 512);
    CHECK(cxxime::role_chars(config, ContextRole::kRank) == 128);
    CHECK(cxxime::role_chars(config, ContextRole::kCompose) == 128);
    CHECK(cxxime::role_chars(config, ContextRole::kNext) == 256);
    CHECK(cxxime::role_chars(config, ContextRole::kTranslate) == 32);
    CHECK(config.laya.context_chars == 128 && config.laya.compose_context_chars == 128 &&
          config.laya.english_context_chars == 192);
    // The numbers are kept for a plugin, and go out as they are.
    Config again;
    CHECK(again.load_json(config.to_user_json()) && again.context.rank == 512 && again.context.translate == 512);

    config.plugins.enable = true;
    config.plugins.rank = config.plugins.compose = config.plugins.next = config.plugins.translate = "my.plugin";
    const bool runs = cxxime::kPluginHostAvailable;
    CHECK(cxxime::role_chars(config, ContextRole::kRank) == (runs ? 512 : 128));
    CHECK(cxxime::role_chars(config, ContextRole::kCompose) == (runs ? 32 : 128));
    CHECK(cxxime::role_chars(config, ContextRole::kNext) == (runs ? 1024 : 256));
    CHECK(cxxime::role_chars(config, ContextRole::kTranslate) == (runs ? 512 : 32));
    // The other numbers of the built-in model do not follow.
    CHECK(config.laya.context_chars == 128);
    config.plugins.enable = false;
    CHECK(cxxime::role_chars(config, ContextRole::kRank) == 128);
}

void test_the_own_models_numbers() {
    using cxxime::AdvancedFunction;
    Config config;
    CHECK(config.uni.own_model.rank_chars == 256 && config.uni.own_model.next_chars == 512 &&
          config.uni.own_model.convert_chars == 512);
    CHECK(config.load_json(
        R"({"playground": {"uni": {"own_model": {"rank_chars": 100, "next_chars": 1024, "convert_chars": 33}}}})"));
    CHECK(config.uni.own_model.rank_chars == 64 && config.uni.own_model.next_chars == 1024 &&
          config.uni.own_model.convert_chars == 32);
    // The downloaded model has its own.
    CHECK(cxxime::advanced_chars(config, AdvancedFunction::kRank).before == config.uni.choice.context_chars);
    CHECK(cxxime::advanced_chars(config, AdvancedFunction::kNext).before == config.uni.predict.context_chars);
    CHECK(cxxime::convert_chars(config) == config.mixed.before_chars);
    CHECK(cxxime::own_model(config.plugins, AdvancedFunction::kConvert).empty());
}

}  // namespace

int main() {
    test_counting();
    test_typing_on_keeps_the_start();
    test_a_small_window_slides();
    test_where_it_is_cut();
    test_steps();
    test_only_a_plugin_gets_the_users_number();
    test_the_own_models_numbers();
    if (test_support::failures() != 0) {
        std::printf("%d check(s) failed\n", test_support::failures().load());
        return 1;
    }
    std::printf("all context step checks passed\n");
    return 0;
}
