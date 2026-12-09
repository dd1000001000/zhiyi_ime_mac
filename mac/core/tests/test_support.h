// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The small test frame of mac/core/tests: CHECK, and a temporary directory.
#ifndef ZHIYI_MAC_CORE_TESTS_SUPPORT_H_
#define ZHIYI_MAC_CORE_TESTS_SUPPORT_H_

#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

#include <unistd.h>

namespace test_support {

// Counted from several threads in the thread tests.
inline std::atomic<int>& failures() {
    static std::atomic<int> count{0};
    return count;
}

#define CHECK(condition)                                                                          \
    do {                                                                                          \
        if (!(condition)) {                                                                       \
            std::printf("%s:%d: CHECK failed: %s\n", __FILE__, __LINE__, #condition);             \
            ::test_support::failures().fetch_add(1);                                                         \
        }                                                                                         \
    } while (0)

// A new directory under TMPDIR (removed by remove_tree).
inline std::string make_temp_dir(const char* name) {
    const char* temporary = std::getenv("TMPDIR");
    std::string pattern = std::string(temporary ? temporary : "/tmp") + "/" + name + "-XXXXXX";
    std::vector<char> buffer(pattern.begin(), pattern.end());
    buffer.push_back('\0');
    if (!mkdtemp(buffer.data())) {
        std::perror("mkdtemp");
        std::exit(1);
    }
    return buffer.data();
}

inline void remove_tree(const std::string& path) {
    if (path.size() < 8 || path.find("..") != std::string::npos) return;  // never a short path
    const std::string command = "/bin/rm -rf '" + path + "'";
    if (std::system(command.c_str()) != 0) std::printf("could not remove %s\n", path.c_str());
}

} // namespace test_support

#endif // ZHIYI_MAC_CORE_TESTS_SUPPORT_H_
