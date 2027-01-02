// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include <zhiyi/system.h>

#include <CoreFoundation/CoreFoundation.h>
#include <pthread.h>
#include <signal.h>
#include <stdlib.h>
#include <sys/sysctl.h>
#include <time.h>
#include <unistd.h>

#include <cerrno>

namespace zhiyi {
namespace platform {

void random_bytes(void* data, std::size_t size) { arc4random_buf(data, size); }

std::uint32_t process_id() { return static_cast<std::uint32_t>(getpid()); }

std::uint64_t thread_id() {
    std::uint64_t id = 0;
    pthread_threadid_np(nullptr, &id);
    return id;
}

bool process_running(std::uint32_t pid) {
    const auto id = static_cast<pid_t>(pid);
    return id > 0 && (kill(id, 0) == 0 || errno == EPERM);
}

// CLOCK_MONOTONIC counts the time asleep, as GetTickCount64 does (CLOCK_UPTIME_RAW does not).
std::uint64_t monotonic_us() { return clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1000; }

std::uint64_t monotonic_ms() { return monotonic_us() / 1000; }

std::int64_t unix_time_ns() {
    return static_cast<std::int64_t>(clock_gettime_nsec_np(CLOCK_REALTIME));
}

std::tm local_time(std::time_t time) {
    std::tm out = {};
    localtime_r(&time, &out);
    return out;
}

std::tm utc_time(std::time_t time) {
    std::tm out = {};
    gmtime_r(&time, &out);
    return out;
}

std::string os_version() {
    char version[64] = {};
    size_t size = sizeof(version);
    if (sysctlbyname("kern.osproductversion", version, &size, nullptr, 0) != 0) return {};
    return version;
}

std::uint64_t physical_memory_bytes() {
    std::uint64_t memory = 0;
    size_t size = sizeof(memory);
    return sysctlbyname("hw.memsize", &memory, &size, nullptr, 0) == 0 ? memory : 0;
}

bool user_interface_is_chinese() {
    CFArrayRef languages = CFLocaleCopyPreferredLanguages();
    if (!languages) return false;
    bool chinese = false;
    if (CFArrayGetCount(languages) > 0) {
        const auto first = static_cast<CFStringRef>(CFArrayGetValueAtIndex(languages, 0));
        chinese = CFStringHasPrefix(first, CFSTR("zh"));
    }
    CFRelease(languages);
    return chinese;
}

std::string user_interface_language() {
    CFArrayRef languages = CFLocaleCopyPreferredLanguages();
    if (!languages) return "en-US";
    char name[128] = {};
    if (CFArrayGetCount(languages) > 0) {
        const auto first = static_cast<CFStringRef>(CFArrayGetValueAtIndex(languages, 0));
        if (!CFStringGetCString(first, name, sizeof(name), kCFStringEncodingUTF8)) name[0] = '\0';
    }
    CFRelease(languages);
    return name[0] ? name : "en-US";
}

} // namespace platform
} // namespace zhiyi
