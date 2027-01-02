// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Text conversions, standing in for MultiByteToWideChar / WideCharToMultiByte.
//
// wchar_t is 4 bytes here: a std::wstring holds one code point per element (UTF-32), not UTF-16.
// Code that reads UTF-16 (file bytes, .scel imports) or counts UTF-16 units (TSF offsets) must
// use std::u16string and the *utf16* functions, never wchar_t.
//
// "Lenient" functions replace each invalid sequence with U+FFFD (as MultiByteToWideChar without
// flags does); "_strict" ones return false and leave the output empty (MB_ERR_INVALID_CHARS).
#ifndef ZHIYI_UNICODE_H_
#define ZHIYI_UNICODE_H_

#include <cstddef>
#include <string>
#include <string_view>

namespace zhiyi {
namespace platform {

std::u16string utf8_to_utf16(std::string_view utf8);
bool utf8_to_utf16_strict(std::string_view utf8, std::u16string* utf16);
std::string utf16_to_utf8(std::u16string_view utf16);
bool utf16_to_utf8_strict(std::u16string_view utf16, std::string* utf8);

std::wstring utf8_to_wide(std::string_view utf8);
bool utf8_to_wide_strict(std::string_view utf8, std::wstring* wide);
// A surrogate or a value above U+10FFFF in `wide` is invalid (surrogate pairs are not joined).
std::string wide_to_utf8(std::wstring_view wide);

std::wstring utf16_to_wide(std::u16string_view utf16);
std::u16string wide_to_utf16(std::wstring_view wide);

// The code units of UTF-16 bytes without their BOM; an odd last byte is dropped. `data` needs no
// alignment.
std::u16string utf16_from_bytes(const char* data, std::size_t size, bool big_endian);

// Code page 936 (GBK), with its euro sign (0x80) and user-defined areas (U+E000..U+E765).
// Lenient: a pair that stands for no character, or a stray byte, becomes one '?'.
std::string decode_gbk(std::string_view bytes);
bool decode_gbk_strict(std::string_view bytes, std::string* utf8);
// Code page 54936 (GB18030).
bool decode_gb18030_strict(std::string_view bytes, std::string* utf8);
// Code page 950 (Big5).
bool decode_big5_strict(std::string_view bytes, std::string* utf8);

// Unicode's composed form (NFC) and compatibility composed form (NFKC), as NormalizeString makes them. A text that
// is not valid UTF-8 comes back as it is.
std::string composed_form(const std::string& utf8);
std::string compatibility_form(const std::string& utf8);

// One character's own lower case, whatever the user's language (LCMAP_LOWERCASE of the invariant locale).
char32_t lower_character(char32_t c);
// The same for its upper case (LCMAP_UPPERCASE): one character for one, so U+00DF stays.
char32_t upper_character(char32_t c);
// A letter or a digit of any script (iswalnum of the Windows C library).
bool is_letter_or_digit(char32_t c);

} // namespace platform
} // namespace zhiyi

#endif // ZHIYI_UNICODE_H_
