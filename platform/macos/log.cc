// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include <zhiyi/log.h>

#include <os/log.h>

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cwchar>
#include <vector>

#include <zhiyi/unicode.h>

namespace zhiyi {
namespace platform {

namespace {

// snprintf with one conversion taken from the caller's format.
template <typename T>
void append_formatted(std::string& out, const std::string& spec, T value) {
    const int length = std::snprintf(nullptr, 0, spec.c_str(), value);
    if (length <= 0) return;
    std::vector<char> buffer(static_cast<std::size_t>(length) + 1);
    std::snprintf(buffer.data(), buffer.size(), spec.c_str(), value);
    out.append(buffer.data(), static_cast<std::size_t>(length));
}

bool is_one_of(wchar_t c, const wchar_t* set) { return c != L'\0' && std::wcschr(set, c); }

} // namespace

std::string format_log_message(const wchar_t* format, std::va_list arguments) {
    std::va_list args;
    va_copy(args, arguments);
    std::string out;
    const wchar_t* p = format;
    while (*p) {
        const wchar_t* percent = std::wcschr(p, L'%');
        if (!percent) {
            out += wide_to_utf8(p);
            break;
        }
        out += wide_to_utf8(std::wstring_view(p, static_cast<std::size_t>(percent - p)));
        p = percent + 1;
        if (*p == L'%') {
            out += '%';
            ++p;
            continue;
        }

        std::string spec = "%";
        while (is_one_of(*p, L"-+ #0"))
            spec += static_cast<char>(*p++);
        if (*p == L'*') {
            spec += std::to_string(va_arg(args, int));
            ++p;
        } else {
            while (*p >= L'0' && *p <= L'9')
                spec += static_cast<char>(*p++);
        }
        int precision = -1;
        if (*p == L'.') {
            ++p;
            if (*p == L'*') {
                precision = va_arg(args, int);
                ++p;
            } else {
                precision = 0;
                while (*p >= L'0' && *p <= L'9')
                    precision = precision * 10 + (*p++ - L'0');
            }
            if (precision >= 0) spec += "." + std::to_string(precision);
        }

        // Length: the MSVC I64 / I32 / I and the C ones.
        std::string length;
        if (*p == L'I') {
            ++p;
            if (p[0] == L'6' && p[1] == L'4') {
                length = "ll";
                p += 2;
            } else if (p[0] == L'3' && p[1] == L'2') {
                p += 2;
            } else {
                length = "z";
            }
        } else {
            while (is_one_of(*p, L"hljztLw"))
                length += static_cast<char>(*p++);
        }

        const wchar_t conversion = *p;
        if (!conversion) break;
        ++p;

        if (is_one_of(conversion, L"diuoxX")) {
            const bool is_signed = conversion == L'd' || conversion == L'i';
            spec += length;
            spec += static_cast<char>(conversion);
            if (length == "ll" || length == "j") {
                append_formatted(out, spec, va_arg(args, unsigned long long));
            } else if (length == "l") {
                append_formatted(out, spec, va_arg(args, unsigned long));
            } else if (length == "z" || length == "t") {
                append_formatted(out, spec, va_arg(args, std::size_t));
            } else if (is_signed) {
                append_formatted(out, spec, va_arg(args, int));
            } else {
                append_formatted(out, spec, va_arg(args, unsigned int));
            }
        } else if (is_one_of(conversion, L"fFeEgGaA")) {
            if (length == "L") {
                spec += 'L';
                spec += static_cast<char>(conversion);
                append_formatted(out, spec, va_arg(args, long double));
            } else {
                spec += static_cast<char>(conversion);
                append_formatted(out, spec, va_arg(args, double));
            }
        } else if (conversion == L'p') {
            spec += 'p';
            append_formatted(out, spec, va_arg(args, void*));
        } else if (conversion == L'c' || conversion == L'C') {
            const int value = va_arg(args, int);
            const bool narrow = length == "h" || (conversion == L'C' && length.empty());
            if (narrow) {
                out += static_cast<char>(value);
            } else {
                const wchar_t c = static_cast<wchar_t>(value);
                out += wide_to_utf8(std::wstring_view(&c, 1));
            }
        } else if (conversion == L's' || conversion == L'S') {
            const bool narrow =
                length == "h" || (conversion == L'S' && length != "l" && length != "w");
            std::string text = "(null)";
            if (narrow) {
                if (const char* value = va_arg(args, const char*)) {
                    text = precision < 0 ? std::string(value)
                                         : std::string(value, strnlen(value, precision));
                }
            } else if (const wchar_t* value = va_arg(args, const wchar_t*)) {
                const std::size_t count =
                    precision < 0 ? std::wcslen(value) : wcsnlen(value, precision);
                text = wide_to_utf8(std::wstring_view(value, count));
            }
            // Precision was applied above, in the argument's own units.
            const std::size_t dot = spec.find('.');
            if (dot != std::string::npos) spec.erase(dot);
            spec += 's';
            append_formatted(out, spec, text.c_str());
        } else {
            // Unknown: stop reading arguments, keep the rest of the format as it is.
            out += '%';
            out += wide_to_utf8(percent + 1);
            break;
        }
    }
    va_end(args);
    return out;
}

std::string format_log(const wchar_t* format, ...) {
    std::va_list arguments;
    va_start(arguments, format);
    std::string out = format_log_message(format, arguments);
    va_end(arguments);
    return out;
}

void debug_log(const wchar_t* format, ...) {
    std::va_list arguments;
    va_start(arguments, format);
    const std::string message = format_log_message(format, arguments);
    va_end(arguments);

    static const os_log_t log = os_log_create("zhiyi.ime", "debug");
    os_log_debug(log, "%{public}s", message.c_str());
    static const bool mirror = std::getenv("ZHIYI_LOG_STDERR") != nullptr;
    if (mirror) std::fprintf(stderr, "%s\n", message.c_str());
}

} // namespace platform
} // namespace zhiyi
