// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Process, clocks, random bytes and the few facts about the computer the core asks for.
#ifndef ZHIYI_SYSTEM_H_
#define ZHIYI_SYSTEM_H_

#include <cstddef>
#include <cstdint>
#include <ctime>
#include <string>

namespace zhiyi {
namespace platform {

// Cryptographically secure (BCryptGenRandom).
void random_bytes(void* data, std::size_t size);

std::uint32_t process_id();
std::uint64_t thread_id(); // unique among the threads of the system while it runs
bool process_running(std::uint32_t pid);

// Never goes back and keeps counting during sleep (GetTickCount64 / QueryPerformanceCounter).
std::uint64_t monotonic_ms();
std::uint64_t monotonic_us();
std::int64_t unix_time_ns(); // wall clock, since 1970-01-01 UTC

// localtime_s / gmtime_s.
std::tm local_time(std::time_t time);
std::tm utc_time(std::time_t time);

std::string os_version(); // "15.2.0"
std::uint64_t physical_memory_bytes();
// The first of the user's preferred languages is Chinese.
bool user_interface_is_chinese();
// The first of the user's languages ("zh-Hans-CN", "en-US"); "en-US" when unknown.
std::string user_interface_language();

} // namespace platform
} // namespace zhiyi

#endif // ZHIYI_SYSTEM_H_
