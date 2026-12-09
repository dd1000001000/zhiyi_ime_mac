// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The backend of CXXIME_LOG (cxxime/logging.h) outside Windows. The format strings in the shared
// code are MSVC wide printf formats, where %s takes a wchar_t string and %S a char (UTF-8)
// string; std::vswprintf reads them the other way round, so they are formatted here.
//
// Messages go to the unified log (subsystem "zhiyi.ime", debug level; they can hold typed text,
// which is why CXXIME_LOG is compiled out of release builds), and also to stderr when
// ZHIYI_LOG_STDERR is set.
#ifndef ZHIYI_LOG_H_
#define ZHIYI_LOG_H_

#include <cstdarg>
#include <string>

namespace zhiyi {
namespace platform {

// The message as UTF-8. Positional arguments ("%1$s") are not supported.
std::string format_log_message(const wchar_t* format, std::va_list arguments);
std::string format_log(const wchar_t* format, ...);
void debug_log(const wchar_t* format, ...);

} // namespace platform
} // namespace zhiyi

#endif // ZHIYI_LOG_H_
