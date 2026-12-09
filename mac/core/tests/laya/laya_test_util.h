// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The small frame of the laya tests: CHECK, a temporary folder (under TMPDIR, so that a run
// leaves nothing outside the folder the caller chose), and file helpers on UTF-8 paths.
#ifndef ZHIYI_MAC_CORE_TESTS_LAYA_TEST_UTIL_H_
#define ZHIYI_MAC_CORE_TESTS_LAYA_TEST_UTIL_H_

#include <fcntl.h>
#include <unistd.h>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <exception>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include <zhiyi/file.h>

namespace laya_test {

inline std::atomic<int>& failures() {
    static std::atomic<int> count{0};
    return count;
}

#define CHECK(condition)                                                                    \
    do {                                                                                    \
        if (!(condition)) {                                                                 \
            std::printf("%s:%d: CHECK failed: %s\n", __FILE__, __LINE__, #condition);       \
            ::laya_test::failures().fetch_add(1);                                           \
        }                                                                                   \
    } while (0)

// Runs one part of a test; an exception that escapes it is a failed check (with its message), not
// the end of the process.
template <class F>
void guarded(const char* name, F&& part) {
    try {
        part();
    } catch (const std::exception& e) {
        std::printf("%s: exception: %s\n", name, e.what());
        failures().fetch_add(1);
    } catch (...) {
        std::printf("%s: unknown exception\n", name);
        failures().fetch_add(1);
    }
}

// The test ends with `return laya_test::finish();`.
inline int finish(const char* name) {
    const int failed = failures().load();
    std::printf("%s: %s (%d failed checks)\n", name, failed == 0 ? "PASS" : "FAIL", failed);
    return failed == 0 ? 0 : 1;
}

// A part that must end: when it has not ended after `seconds`, the process ends with a message and
// exit code 3 (a loop that never ends fails here, at once, rather than at ctest's own timeout, which
// says nothing about where). Scoped: the watch stops when the object goes.
class Watchdog {
public:
    Watchdog(const char* what, int seconds) : what_(what), thread_([this, seconds] {
        std::unique_lock<std::mutex> lock(mutex_);
        if (!ended_.wait_for(lock, std::chrono::seconds(seconds), [this] { return done_; })) {
            std::printf("WATCHDOG: %s did not end in %d s\n", what_, seconds);
            std::fflush(stdout);
            std::_Exit(3);
        }
    }) {}
    ~Watchdog() {
        {
            std::lock_guard<std::mutex> lock(mutex_);
            done_ = true;
        }
        ended_.notify_all();
        thread_.join();
    }
    Watchdog(const Watchdog&) = delete;
    Watchdog& operator=(const Watchdog&) = delete;

private:
    const char* what_;
    std::mutex mutex_;
    std::condition_variable ended_;
    bool done_ = false;
    std::thread thread_;  // last: it starts once the members above exist
};

// A new folder under TMPDIR whose name has non-ASCII characters, a space and an apostrophe: every
// path the tests use goes through such a name, so that a path that is not handled as UTF-8 bytes
// fails here.
class TempDir {
public:
    explicit TempDir(const char* name) {
        const char* temporary = std::getenv("TMPDIR");
        std::string pattern = std::string(temporary ? temporary : "/tmp") + "/" + name + "-XXXXXX";
        std::vector<char> buffer(pattern.begin(), pattern.end());
        buffer.push_back('\0');
        if (!mkdtemp(buffer.data())) {
            std::perror("mkdtemp");
            std::exit(1);
        }
        root_ = buffer.data();
        path_ = root_ + "/\xE8\xAF\x8D\xE8\xA1\xA8 \xC3\xBC's \xE7\x9B\xAE\xE5\xBD\x95";  // 词表 ü's 目录
        if (!zhiyi::platform::create_directories(path_)) {
            std::printf("cannot create %s\n", path_.c_str());
            std::exit(1);
        }
    }
    ~TempDir() {
        if (root_.size() >= 8 && root_.find("..") == std::string::npos) {
            const std::string command = "/bin/rm -rf '" + root_ + "'";
            if (std::system(command.c_str()) != 0) std::printf("could not remove %s\n", root_.c_str());
        }
    }
    TempDir(const TempDir&) = delete;
    TempDir& operator=(const TempDir&) = delete;

    const std::string& path() const { return path_; }
    std::string file(const std::string& name) const { return path_ + "/" + name; }

private:
    std::string root_;
    std::string path_;
};

inline bool write_file(const std::string& path, const std::string& contents) {
    return zhiyi::platform::write_file_atomically(path, contents);
}

inline std::string read_file(const std::string& path) {
    std::string contents;
    zhiyi::platform::read_file(path, std::uint64_t{1} << 31, &contents);
    return contents;
}

// A file of `size` bytes that takes no disk (a hole): too big to read, cheap to make.
inline bool make_sparse_file(const std::string& path, std::uint64_t size) {
    const int descriptor = ::open(path.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (descriptor < 0) return false;
    const bool ok = ::ftruncate(descriptor, static_cast<off_t>(size)) == 0;
    ::close(descriptor);
    return ok;
}

}  // namespace laya_test

#endif  // ZHIYI_MAC_CORE_TESTS_LAYA_TEST_UTIL_H_
