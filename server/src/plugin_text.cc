// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include "plugin_text.h"

#ifndef _WIN32
#include <zhiyi/unicode.h>

#include <cxxime/script_convert.h>
#include <cxxime/word_counts.h>

#include <algorithm>
#endif

#include <cstddef>

namespace cxxime::plugin {

namespace {

constexpr char32_t kReplacement = 0xFFFD;

// The next code point of UTF-8 `text` at `*at`, advancing past it; an invalid sequence (a bad lead, a
// missing continuation, an overlong form, a surrogate, past U+10FFFF) gives U+FFFD and advances past
// the lead and the continuation bytes that followed it.
char32_t next_code_point(const std::string& text, std::size_t* at) {
    const auto byte = [&](std::size_t i) { return static_cast<unsigned char>(text[i]); };
    const unsigned char lead = byte(*at);
    ++*at;
    if (lead < 0x80) return lead;
    int more = 0;
    char32_t c = 0;
    char32_t least = 0;
    if (lead >= 0xC2 && lead <= 0xDF) {
        more = 1, c = lead & 0x1F, least = 0x80;
    } else if (lead >= 0xE0 && lead <= 0xEF) {
        more = 2, c = lead & 0x0F, least = 0x800;
    } else if (lead >= 0xF0 && lead <= 0xF4) {
        more = 3, c = lead & 0x07, least = 0x10000;
    } else {
        while (*at < text.size() && (byte(*at) & 0xC0) == 0x80) ++*at;
        return kReplacement;
    }
    int read = 0;
    while (read < more && *at < text.size() && (byte(*at) & 0xC0) == 0x80) {
        c = (c << 6) | (byte(*at) & 0x3F);
        ++*at;
        ++read;
    }
    if (read < more || c < least || c > 0x10FFFF || (c >= 0xD800 && c <= 0xDFFF)) return kReplacement;
    return c;
}

void append_utf8(std::string& out, char32_t c) {
    if (c < 0x80) {
        out += static_cast<char>(c);
    } else if (c < 0x800) {
        out += static_cast<char>(0xC0 | (c >> 6));
        out += static_cast<char>(0x80 | (c & 0x3F));
    } else if (c < 0x10000) {
        out += static_cast<char>(0xE0 | (c >> 12));
        out += static_cast<char>(0x80 | ((c >> 6) & 0x3F));
        out += static_cast<char>(0x80 | (c & 0x3F));
    } else {
        out += static_cast<char>(0xF0 | (c >> 18));
        out += static_cast<char>(0x80 | ((c >> 12) & 0x3F));
        out += static_cast<char>(0x80 | ((c >> 6) & 0x3F));
        out += static_cast<char>(0x80 | (c & 0x3F));
    }
}

}  // namespace

bool refused_char(char32_t c) {
    return c < 0x20 || (c >= 0x7F && c <= 0x9F) || c == 0x2028 || c == 0x2029 || c == 0x061C ||
           c == 0x200E || c == 0x200F || (c >= 0x202A && c <= 0x202E) || (c >= 0x2066 && c <= 0x2069);
}

bool invisible_char(char32_t c) {
    return c == 0x20 || c == 0xA0 || c == 0xAD || c == 0x034F || c == 0x115F || c == 0x1160 ||
           c == 0x17B4 || c == 0x17B5 || c == 0x180E || (c >= 0x2000 && c <= 0x200F) || c == 0x202F ||
           c == 0x205F || (c >= 0x2060 && c <= 0x206F) || c == 0x3000 || c == 0x3164 ||
           (c >= 0xFE00 && c <= 0xFE0F) || c == 0xFEFF || c == 0xFFA0 || (c >= 0xFFF9 && c <= 0xFFFB) ||
           (c >= 0xE0000 && c <= 0xE01EF);
}

std::u32string code_points(const std::wstring& units) {
    std::u32string out;
    for (std::size_t i = 0; i < units.size(); ++i) {
        const char32_t c = units[i];
        if (c >= 0xD800 && c <= 0xDBFF && i + 1 < units.size() && units[i + 1] >= 0xDC00 &&
            units[i + 1] <= 0xDFFF) {
            out += 0x10000 + ((c - 0xD800) << 10) + (static_cast<char32_t>(units[i + 1]) - 0xDC00);
            ++i;
        } else {
            out += c;
        }
    }
    return out;
}

#ifndef _WIN32
std::u32string code_points(const std::string& utf8) { return code_points(zhiyi::platform::utf8_to_wide(utf8)); }
#endif

bool plain_text(const std::u32string& chars) {
    bool visible = false;
    for (const char32_t c : chars) {
        if (refused_char(c)) return false;
        if (!invisible_char(c)) visible = true;
    }
    return visible;
}

std::string fold_plugin_text(const std::string& text) {
    std::string out;
    out.reserve(text.size());
    bool visible = false;
    bool space = false;  // a space is owed before the next character (never at the start)
    std::size_t at = 0;
    while (at < text.size()) {
        char32_t c = next_code_point(text, &at);
        if (c < 0x20 || c == 0x2028 || c == 0x2029) c = 0x20;
        if (c == 0x20) {
            space = !out.empty();
            continue;
        }
        if (refused_char(c)) continue;
        if (space) out += ' ';
        space = false;
        append_utf8(out, c);
        if (!invisible_char(c)) visible = true;
    }
    return visible ? out : std::string();
}

#ifndef _WIN32
std::string simplified_answer(const std::string& text) {
    const auto converter = ScriptConverter::shared();
    const std::string converted = converter->convert(text, ConvertDirection::kToSimplified);
    if (converted == text) return text;
    const std::u32string before = code_points(text);
    const std::u32string after = code_points(converted);
    std::u32string from_before[3], from_after[3];
    for (const Variant variant : {Variant::kGeneric, Variant::kTaiwan, Variant::kHongKong}) {
        const std::size_t v = static_cast<std::size_t>(variant);
        from_before[v] = code_points(converter->traditional_text(text, variant));
        from_after[v] = code_points(converter->traditional_text(converted, variant));
        if (from_before[v].size() != before.size() || from_after[v].size() != before.size()) return text;
    }
    if (after.size() != before.size()) return text;
    // Simplified has words with such a character too, most of them names: 文徵明.
    const auto simplified_words = WordCounts::shared(false);
    const auto in_simplified_word = [&](std::size_t at) {
        constexpr std::size_t kLongest = 4;
        if (!simplified_words) return false;
        for (std::size_t from = at - (std::min)(at, kLongest - 1); from <= at; ++from) {
            std::string word;
            for (std::size_t end = from; end < before.size() && end < from + kLongest; ++end) {
                append_utf8(word, before[end]);
                if (end > from && end >= at && simplified_words->log_p(word)) return true;
            }
        }
        return false;
    };
    // Traditional: the conversion changes it, and back again is the same. Simplified: every Traditional writes it
    // in another way. The 台 of a Traditional text is one of these, so they are counted.
    int traditional = 0, simplified = 0;
    for (std::size_t i = 0; i < before.size(); ++i) {
        const auto is = [&](const std::u32string (&forms)[3]) {
            return forms[0][i] == before[i] || forms[1][i] == before[i] || forms[2][i] == before[i];
        };
        if (after[i] != before[i]) traditional += is(from_after) && !in_simplified_word(i);
        else simplified += !is(from_before);
    }
    return traditional > simplified ? converted : text;
}
#endif

}  // namespace cxxime::plugin
