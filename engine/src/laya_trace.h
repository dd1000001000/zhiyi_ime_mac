// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// LAYA_TRACE: debug output of a translation to stderr ("[trace] ..."), turned on at run time by
// the environment variable of that name. It prints the typed pinyin and the candidates.
// macOS builds do not have it: it is compiled only with -DZHIYI_LAYA_TRACE=ON (development,
// cmake/ZhiyiMacos.cmake). Without that, the environment variable does nothing.
#ifndef CXXIME_LAYA_TRACE_H_
#define CXXIME_LAYA_TRACE_H_

#include <cstdlib>

namespace cxxime {

#if defined(__APPLE__) && !defined(ZHIYI_LAYA_TRACE)
// A constant: the compiler drops what it guards, the format strings included. Guard with
// `if (laya_trace_enabled()) { ... }`, not with an early return, so that this holds at -O0 too.
constexpr bool laya_trace_enabled() { return false; }
#else
inline bool laya_trace_enabled() { return std::getenv("LAYA_TRACE") != nullptr; }
#endif

}  // namespace cxxime

#endif  // CXXIME_LAYA_TRACE_H_
