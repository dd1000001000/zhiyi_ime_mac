// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include <zhiyi/unicode.h>

#include <CoreFoundation/CoreFoundation.h>
#include <wctype.h>
#include <xlocale.h>

#include <algorithm>

static_assert(sizeof(wchar_t) == 4, "this implementation expects a UTF-32 wchar_t");

namespace zhiyi {
namespace platform {

namespace {

constexpr char32_t kReplacement = 0xFFFD;

bool is_surrogate(char32_t c) { return c >= 0xD800 && c <= 0xDFFF; }

// The code point at `*offset`; false for an invalid sequence, of which the longest well-formed
// start (at least one byte) is skipped.
bool next_utf8(std::string_view text, std::size_t* offset, char32_t* code_point) {
    const auto byte = [&](std::size_t i) { return static_cast<unsigned char>(text[i]); };
    const unsigned char lead = byte((*offset)++);
    if (lead < 0x80) {
        *code_point = lead;
        return true;
    }
    int following = 0;
    unsigned char low = 0x80, high = 0xBF; // the range of the first following byte
    char32_t value = 0;
    if (lead >= 0xC2 && lead <= 0xDF) {
        following = 1;
        value = lead & 0x1F;
    } else if (lead >= 0xE0 && lead <= 0xEF) {
        following = 2;
        value = lead & 0x0F;
        if (lead == 0xE0) low = 0xA0;  // overlong
        if (lead == 0xED) high = 0x9F; // surrogates
    } else if (lead >= 0xF0 && lead <= 0xF4) {
        following = 3;
        value = lead & 0x07;
        if (lead == 0xF0) low = 0x90;
        if (lead == 0xF4) high = 0x8F; // above U+10FFFF
    } else {
        return false;
    }
    for (int i = 0; i < following; ++i) {
        if (*offset >= text.size() || byte(*offset) < low || byte(*offset) > high) return false;
        value = (value << 6) | (byte((*offset)++) & 0x3F);
        low = 0x80;
        high = 0xBF;
    }
    *code_point = value;
    return true;
}

bool next_utf16(std::u16string_view text, std::size_t* offset, char32_t* code_point) {
    const char32_t first = text[(*offset)++];
    if (!is_surrogate(first)) {
        *code_point = first;
        return true;
    }
    if (first <= 0xDBFF && *offset < text.size() && text[*offset] >= 0xDC00 &&
        text[*offset] <= 0xDFFF) {
        *code_point = 0x10000 + ((first - 0xD800) << 10) + (text[(*offset)++] - 0xDC00);
        return true;
    }
    return false;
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

void append_utf16(std::u16string& out, char32_t c) {
    if (c < 0x10000) {
        out += static_cast<char16_t>(c);
    } else {
        c -= 0x10000;
        out += static_cast<char16_t>(0xD800 + (c >> 10));
        out += static_cast<char16_t>(0xDC00 + (c & 0x3FF));
    }
}

void append_wide(std::wstring& out, char32_t c) { out += static_cast<wchar_t>(c); }

// Converts UTF-8 into `*out`. Strict: false at the first invalid sequence.
template <typename String, typename Append>
bool from_utf8(std::string_view utf8, String* out, Append append, bool strict) {
    out->clear();
    out->reserve(utf8.size());
    std::size_t offset = 0;
    while (offset < utf8.size()) {
        char32_t c = 0;
        if (!next_utf8(utf8, &offset, &c)) {
            if (strict) {
                out->clear();
                return false;
            }
            c = kReplacement;
        }
        append(*out, c);
    }
    return true;
}

bool decode_encoding(std::string_view bytes, CFStringEncoding encoding, std::string* utf8) {
    utf8->clear();
    if (bytes.empty()) return true;
    CFStringRef string =
        CFStringCreateWithBytes(kCFAllocatorDefault, reinterpret_cast<const UInt8*>(bytes.data()),
                                static_cast<CFIndex>(bytes.size()), encoding, false);
    if (!string) return false;
    const CFRange all = CFRangeMake(0, CFStringGetLength(string));
    CFIndex needed = 0;
    CFStringGetBytes(string, all, kCFStringEncodingUTF8, 0, false, nullptr, 0, &needed);
    utf8->resize(static_cast<std::size_t>(needed));
    const CFIndex converted =
        CFStringGetBytes(string, all, kCFStringEncodingUTF8, 0, false,
                         reinterpret_cast<UInt8*>(&(*utf8)[0]), needed, nullptr);
    CFRelease(string);
    if (converted != all.length) {
        utf8->clear();
        return false;
    }
    return true;
}

bool is_gbk_lead(unsigned char byte) { return byte >= 0x81 && byte <= 0xFE; }
bool is_gbk_trail(unsigned char byte) { return byte >= 0x40 && byte <= 0xFE && byte != 0x7F; }

// The user-defined areas of code page 936, which Windows maps to the private use area U+E000..
// U+E765 and CoreFoundation does not decode (but for one pair). 0 for a pair outside them.
char32_t cp936_user_defined(unsigned char lead, unsigned char trail) {
    if (trail >= 0xA1 && trail <= 0xFE) {
        if (lead >= 0xAA && lead <= 0xAF) return 0xE000 + (lead - 0xAA) * 94 + (trail - 0xA1);
        if (lead >= 0xF8 && lead <= 0xFE) return 0xE234 + (lead - 0xF8) * 94 + (trail - 0xA1);
    }
    if (lead >= 0xA1 && lead <= 0xA7 && trail >= 0x40 && trail <= 0xA0 && trail != 0x7F) {
        return 0xE4C6 + (lead - 0xA1) * 96 + (trail - 0x40) - (trail > 0x7F ? 1 : 0);
    }
    return 0;
}

// Appends a stretch of GBK without the characters above. When CoreFoundation refuses it: strict is
// false; lenient goes character by character, '?' for each one it does not know.
bool append_gbk_run(std::string_view run, bool strict, std::string* utf8) {
    const CFStringEncoding encoding = kCFStringEncodingDOSChineseSimplif;
    std::string part;
    if (decode_encoding(run, encoding, &part)) {
        *utf8 += part;
        return true;
    }
    if (strict) return false;
    std::size_t i = 0;
    while (i < run.size()) {
        const auto lead = static_cast<unsigned char>(run[i]);
        const bool pair = is_gbk_lead(lead) && i + 1 < run.size() &&
                          is_gbk_trail(static_cast<unsigned char>(run[i + 1]));
        const std::size_t length = pair ? 2 : 1;
        if (lead < 0x80) {
            *utf8 += run[i];
        } else if (decode_encoding(run.substr(i, length), encoding, &part)) {
            *utf8 += part;
        } else {
            *utf8 += '?';
        }
        i += length;
    }
    return true;
}

// Code page 936: what CoreFoundation decodes, plus the euro sign (the byte 0x80) and the
// user-defined areas.
bool decode_cp936(std::string_view bytes, bool strict, std::string* utf8) {
    utf8->clear();
    std::size_t run = 0; // where the stretch left for CoreFoundation begins
    std::size_t i = 0;
    while (i < bytes.size()) {
        const auto lead = static_cast<unsigned char>(bytes[i]);
        const auto trail =
            i + 1 < bytes.size() ? static_cast<unsigned char>(bytes[i + 1]) : (unsigned char)0;
        const bool pair = is_gbk_lead(lead) && is_gbk_trail(trail);
        const std::size_t length = pair ? 2 : 1;
        const char32_t own = lead == 0x80 ? 0x20AC : pair ? cp936_user_defined(lead, trail) : 0;
        if (own) {
            if (!append_gbk_run(bytes.substr(run, i - run), strict, utf8)) {
                utf8->clear();
                return false;
            }
            append_utf8(*utf8, own);
            run = i + length;
        }
        i += length;
    }
    if (!append_gbk_run(bytes.substr(run), strict, utf8)) {
        utf8->clear();
        return false;
    }
    return true;
}

} // namespace

std::u16string utf8_to_utf16(std::string_view utf8) {
    std::u16string out;
    from_utf8(utf8, &out, append_utf16, false);
    return out;
}

bool utf8_to_utf16_strict(std::string_view utf8, std::u16string* utf16) {
    return from_utf8(utf8, utf16, append_utf16, true);
}

std::wstring utf8_to_wide(std::string_view utf8) {
    std::wstring out;
    from_utf8(utf8, &out, append_wide, false);
    return out;
}

bool utf8_to_wide_strict(std::string_view utf8, std::wstring* wide) {
    return from_utf8(utf8, wide, append_wide, true);
}

std::string utf16_to_utf8(std::u16string_view utf16) {
    std::string out;
    out.reserve(utf16.size() * 3);
    std::size_t offset = 0;
    while (offset < utf16.size()) {
        char32_t c = 0;
        if (!next_utf16(utf16, &offset, &c)) c = kReplacement;
        append_utf8(out, c);
    }
    return out;
}

bool utf16_to_utf8_strict(std::u16string_view utf16, std::string* utf8) {
    utf8->clear();
    std::size_t offset = 0;
    while (offset < utf16.size()) {
        char32_t c = 0;
        if (!next_utf16(utf16, &offset, &c)) {
            utf8->clear();
            return false;
        }
        append_utf8(*utf8, c);
    }
    return true;
}

std::string wide_to_utf8(std::wstring_view wide) {
    std::string out;
    out.reserve(wide.size() * 3);
    for (const wchar_t unit : wide) {
        char32_t c = static_cast<char32_t>(unit);
        if (c > 0x10FFFF || is_surrogate(c)) c = kReplacement;
        append_utf8(out, c);
    }
    return out;
}

std::wstring utf16_to_wide(std::u16string_view utf16) {
    std::wstring out;
    out.reserve(utf16.size());
    std::size_t offset = 0;
    while (offset < utf16.size()) {
        char32_t c = 0;
        if (!next_utf16(utf16, &offset, &c)) c = kReplacement;
        append_wide(out, c);
    }
    return out;
}

std::u16string wide_to_utf16(std::wstring_view wide) {
    std::u16string out;
    out.reserve(wide.size());
    for (const wchar_t unit : wide) {
        char32_t c = static_cast<char32_t>(unit);
        if (c > 0x10FFFF || is_surrogate(c)) c = kReplacement;
        append_utf16(out, c);
    }
    return out;
}

std::u16string utf16_from_bytes(const char* data, std::size_t size, bool big_endian) {
    std::u16string out(size / 2, u'\0');
    for (std::size_t i = 0; i < out.size(); ++i) {
        const auto first = static_cast<unsigned char>(data[2 * i]);
        const auto second = static_cast<unsigned char>(data[2 * i + 1]);
        out[i] = static_cast<char16_t>(big_endian ? (first << 8) | second : first | (second << 8));
    }
    return out;
}

namespace {

std::string normalized(const std::string& utf8, CFStringNormalizationForm form) {
    if (std::all_of(utf8.begin(), utf8.end(), [](unsigned char c) { return c < 0x80; })) return utf8;
    std::u16string units;
    if (!utf8_to_utf16_strict(utf8, &units)) return utf8;
    CFMutableStringRef text = CFStringCreateMutable(nullptr, 0);
    if (!text) return utf8;
    CFStringAppendCharacters(text, reinterpret_cast<const UniChar*>(units.data()), static_cast<CFIndex>(units.size()));
    CFStringNormalize(text, form);
    std::u16string out(static_cast<std::size_t>(CFStringGetLength(text)), u'\0');
    CFStringGetCharacters(text, CFRangeMake(0, CFStringGetLength(text)), reinterpret_cast<UniChar*>(&out[0]));
    CFRelease(text);
    return utf16_to_utf8(out);
}

// The character tables of Unicode, whatever the process's locale is.
locale_t unicode_locale() {
    static const locale_t locale = newlocale(LC_CTYPE_MASK, "UTF-8", nullptr);
    return locale;  // nullptr stands for the "C" locale in the calls below
}

} // namespace

std::string composed_form(const std::string& utf8) { return normalized(utf8, kCFStringNormalizationFormC); }

std::string compatibility_form(const std::string& utf8) { return normalized(utf8, kCFStringNormalizationFormKC); }

char32_t lower_character(char32_t c) {
    if (c < 0x80) return c >= U'A' && c <= U'Z' ? c + 0x20 : c;
    if (c == 0x130) return c;  // the Turkish dotted I: its small letter is another language's rule
    return static_cast<char32_t>(towlower_l(static_cast<wint_t>(c), unicode_locale()));
}

char32_t upper_character(char32_t c) {
    if (c < 0x80) return c >= U'a' && c <= U'z' ? c - 0x20 : c;
    if (c == 0x131 || c == 0x17F) return c;  // the dotless i and the long s never become ASCII letters
    return static_cast<char32_t>(towupper_l(static_cast<wint_t>(c), unicode_locale()));
}

bool is_letter_or_digit(char32_t c) { return iswalnum_l(static_cast<wint_t>(c), unicode_locale()) != 0; }

bool decode_gbk_strict(std::string_view bytes, std::string* utf8) {
    return decode_cp936(bytes, true, utf8);
}

std::string decode_gbk(std::string_view bytes) {
    std::string out;
    decode_cp936(bytes, false, &out);
    return out;
}

bool decode_gb18030_strict(std::string_view bytes, std::string* utf8) {
    return decode_encoding(bytes, kCFStringEncodingGB_18030_2000, utf8);
}

bool decode_big5_strict(std::string_view bytes, std::string* utf8) {
    return decode_encoding(bytes, kCFStringEncodingDOSChineseTrad, utf8);
}

} // namespace platform
} // namespace zhiyi
