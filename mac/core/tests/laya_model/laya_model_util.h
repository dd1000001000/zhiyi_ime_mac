// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The small frame of the laya_model tests: CHECK (counted from any thread), the model's files from
// the environment (ZHIYI_LAYA_MODEL_DIR, ZHIYI_NGRAM_PATH: nothing of the model is in the
// repository), the skip code, temporary folders under TMPDIR (removed at exit), the wait for a
// model load (which ends at once when the engine logs that the load failed) and percentiles.
#ifndef ZHIYI_MAC_CORE_TESTS_LAYA_MODEL_UTIL_H_
#define ZHIYI_MAC_CORE_TESTS_LAYA_MODEL_UTIL_H_

#include <sys/stat.h>
#include <unistd.h>

#include <cerrno>
#include <cstring>
#include <filesystem>
#include <mutex>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <exception>
#include <functional>
#include <map>
#include <string>
#include <thread>
#include <vector>

#include <cxxime/laya_rerank.h>

namespace laya_model_test {

// ctest's SKIP_RETURN_CODE for these tests.
constexpr int kSkipped = 77;

// How long a test waits for the model to load (or for the background model's answer): about a
// second in a Release build, but minutes in a ThreadSanitizer build, which also builds the model's
// cache (laya.cache) in each test's own home. A load that never ends still fails, at this bound; a
// load that FAILS ends the wait at once (wait_for_model). LAYA_MODEL_TEST_LOAD_MS overrides the
// bound (load_ms()).
constexpr int kLoadMs = 600000;
constexpr int kBackgroundMs = 120000;

inline int load_ms() {
    const char* value = std::getenv("LAYA_MODEL_TEST_LOAD_MS");
    const int ms = value ? std::atoi(value) : 0;
    return ms > 0 ? ms : kLoadMs;
}

inline std::atomic<int>& failures() {
    static std::atomic<int> count{0};
    return count;
}

#define CHECK(condition)                                                                    \
    do {                                                                                    \
        if (!(condition)) {                                                                 \
            std::printf("%s:%d: CHECK failed: %s\n", __FILE__, __LINE__, #condition);       \
            std::fflush(stdout);                                                            \
            ::laya_model_test::failures().fetch_add(1);                                     \
        }                                                                                   \
    } while (0)

// One part of a test: an exception that escapes it is a failed check, not the end of the run.
template <class F>
void part(const char* name, F&& body) {
    std::printf("-- %s\n", name);
    std::fflush(stdout);
    try {
        body();
    } catch (const std::exception& e) {
        std::printf("%s: exception: %s\n", name, e.what());
        failures().fetch_add(1);
    } catch (...) {
        std::printf("%s: unknown exception\n", name);
        failures().fetch_add(1);
    }
}

// The end of a test: LayaRerank's loader thread is waited for before main returns, as the product
// does before it exits (laya_rerank.h finish_model_loads_for_exit; exit() under a load crashes).
// A load that does not end within kLoadMs ends the process at once, as a failure.
inline int finish(const char* name) {
    if (!cxxime::finish_model_loads_for_exit(std::chrono::milliseconds(kLoadMs))) {
        std::printf("%s: FAIL: a model load is still running at the end\n", name);
        std::fflush(stdout);
        std::fflush(stderr);
        _exit(1);
    }
    const int failed = failures().load();
    std::printf("%s: %s (%d failed checks)\n", name, failed == 0 ? "PASS" : "FAIL", failed);
    return failed == 0 ? 0 : 1;
}

inline bool is_regular_file(const std::string& path) {
    struct stat info;
    return ::stat(path.c_str(), &info) == 0 && S_ISREG(info.st_mode);
}

inline std::string env(const char* name) {
    const char* value = std::getenv(name);
    return value ? value : "";
}

// The model directory of the environment, or "" (after a line saying why) when it is not given or
// lacks a file the tests need.
inline std::string model_dir() {
    const std::string dir = env("ZHIYI_LAYA_MODEL_DIR");
    if (dir.empty()) {
        std::printf("ZHIYI_LAYA_MODEL_DIR is not set (the folder with laya.feather.onnx, tokenizer.json, "
                    "unified_vocab.json, next_rows.json); skipped\n");
        return "";
    }
    for (const char* name : {"laya.feather.onnx", "tokenizer.json", "unified_vocab.json", "next_rows.json"}) {
        if (!is_regular_file(dir + "/" + name)) {
            std::printf("ZHIYI_LAYA_MODEL_DIR has no %s; skipped\n", name);
            return "";
        }
    }
    return dir;
}

// The model directory of the environment when it has the files, else "" (quietly).
inline std::string model_dir_or_empty() {
    const std::string dir = env("ZHIYI_LAYA_MODEL_DIR");
    if (dir.empty()) return "";
    for (const char* name : {"laya.feather.onnx", "tokenizer.json", "unified_vocab.json", "next_rows.json"}) {
        if (!is_regular_file(dir + "/" + name)) return "";
    }
    return dir;
}

// The word n-gram of the environment, or "" when it is not given or missing.
inline std::string ngram_path() {
    const std::string path = env("ZHIYI_NGRAM_PATH");
    if (path.empty() || !is_regular_file(path)) {
        std::printf("ZHIYI_NGRAM_PATH is not set or not a file: the n-gram parts are skipped\n");
        return "";
    }
    return path;
}

// The temporary folders of this process, removed (with what is in them) when it exits normally.
// Leaked on purpose: it must outlive every static destructor that could still use a folder.
struct TempDirs {
    std::mutex mutex;
    std::vector<std::string> dirs;
};

inline void remove_temp_dirs();

inline TempDirs& temp_dirs() {
    static TempDirs* dirs = [] {
        auto* made = new TempDirs;
        std::atexit([] { remove_temp_dirs(); });
        return made;
    }();
    return *dirs;
}

// Removes them now (also the atexit handler; for a test that ends with _exit).
inline void remove_temp_dirs() {
    TempDirs& all = temp_dirs();
    std::lock_guard<std::mutex> lock(all.mutex);
    for (const std::string& dir : all.dirs) {
        std::error_code ec;
        std::filesystem::remove_all(dir, ec);
        if (ec) std::fprintf(stderr, "cannot remove %s: %s\n", dir.c_str(), ec.message().c_str());
    }
    all.dirs.clear();
}

// `dir` (a folder this test made, e.g. world_support's root()) is removed at exit, with what is in it
// (LAYA_MODEL_TEST_KEEP=1 keeps it).
inline void remove_at_exit(const std::string& dir) {
    if (env("LAYA_MODEL_TEST_KEEP") == "1" || dir.size() < 8) return;
    TempDirs& all = temp_dirs();
    std::lock_guard<std::mutex> lock(all.mutex);
    all.dirs.push_back(dir);
}

// A new folder <TMPDIR>/<name>-XXXXXX, removed at exit (LAYA_MODEL_TEST_KEEP=1 keeps them).
inline std::string make_temp_dir(const char* name) {
    const std::string pattern = (env("TMPDIR").empty() ? std::string("/tmp") : env("TMPDIR")) + "/" + name + "-XXXXXX";
    std::vector<char> buffer(pattern.begin(), pattern.end());
    buffer.push_back('\0');
    if (!mkdtemp(buffer.data())) {
        std::perror("mkdtemp");
        std::exit(1);
    }
    remove_at_exit(buffer.data());
    return buffer.data();
}

// ZHIYI_HOME at a new temporary folder (and the folder variables that would win over it unset), so
// that what the engine keeps (the model's cache under the local data) stays out of the real home.
// Before anything asks for a folder. Returns the folder.
inline std::string isolate_home(const char* name) {
    const std::string home = make_temp_dir(name);
    setenv("ZHIYI_HOME", home.c_str(), 1);
    for (const char* var : {"ZHIYI_USER_DATA_DIR", "ZHIYI_LOCAL_DATA_DIR", "ZHIYI_LOG_DIR", "ZHIYI_RESOURCE_DIR",
                            "ZHIYI_TEMP_DIR"}) {
        unsetenv(var);
    }
    return home;
}

inline bool wait_until(const std::function<bool()>& condition, int milliseconds) {
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(milliseconds);
    while (std::chrono::steady_clock::now() < deadline) {
        if (condition()) return true;
        std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
    return condition();
}

// The engine's laya log lines, seen as they are written. LayaRerank logs every end of a load
// ("[ZhiyiIME][laya] model loaded from <dir> ...", "... failed to load model from <dir>: ...",
// "... disabled: ...") through zhiyi::platform::debug_log, which mirrors to stderr with
// ZHIYI_LOG_STDERR set. stats() cannot tell a failed load of the configuration being waited for:
// it keeps the last finished load's model_failed across a configuration change (README, "Not
// proven"), so a test that saw a failure before would wait on. start() sets ZHIYI_LOG_STDERR,
// points stderr at a pipe and forwards everything to the real stderr, keeping the lines; at exit
// stderr is put back and the rest of the pipe forwarded. Call start() first thing in main.
class LogWatch {
public:
    static LogWatch& instance() {
        static LogWatch* watch = new LogWatch;  // leaked: used from atexit
        return *watch;
    }

    void start() {
        std::lock_guard<std::mutex> lock(mutex_);
        if (started_) return;
        started_ = true;
        setenv("ZHIYI_LOG_STDERR", "1", 1);
        std::fflush(stderr);
        int fds[2];
        if (::pipe(fds) != 0) {
            std::perror("pipe");
            std::exit(1);
        }
        saved_ = ::dup(2);
        if (saved_ < 0 || ::dup2(fds[1], 2) < 0) {
            std::perror("dup");
            std::exit(1);
        }
        ::close(fds[1]);
        reader_ = std::thread([this, in = fds[0]] { forward(in); });
        std::atexit([] { LogWatch::instance().stop(); });
    }

    // A mark for failure_since: the position after every line written to stderr before this call.
    // Those lines may still be in the pipe (the reader thread has not read them yet), so the count
    // of lines seen so far is not that position: a marker line is written through the pipe, after
    // them, and the mark is where the reader finds it (the marker itself is not forwarded). A line
    // of an earlier load can therefore never count as a failure of the load asked for after the mark.
    size_t mark() {
        unsigned long id;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (!started_ || reader_done_) return lines_.size();
            id = ++next_marker_;
        }
        std::fflush(stderr);
        const std::string marker = kMarker + std::to_string(id) + "\n";
        for (size_t done = 0; done < marker.size();) {
            const ssize_t w = ::write(2, marker.data() + done, marker.size() - done);
            if (w < 0 && errno == EINTR) continue;
            if (w <= 0) break;
            done += static_cast<size_t>(w);
        }
        std::unique_lock<std::mutex> lock(mutex_);
        // The reader is a thread of this process reading a pipe: a minute only bounds a reader that died.
        marker_seen_.wait_for(lock, std::chrono::seconds(60), [&] { return marks_.count(id) != 0 || reader_done_; });
        const auto found = marks_.find(id);
        return found != marks_.end() ? found->second : lines_.size();
    }

    // The first line after `mark` that says a model load failed or was disabled ("" when none).
    std::string failure_since(size_t mark) {
        std::lock_guard<std::mutex> lock(mutex_);
        for (size_t i = mark; i < lines_.size(); ++i) {
            const std::string& line = lines_[i];
            if (line.find("[laya] failed to load model from ") != std::string::npos ||
                line.find("[laya] disabled: ") != std::string::npos) {
                return line;
            }
        }
        return "";
    }

private:
    void write_saved(const std::string& text) {
        for (size_t done = 0; done < text.size();) {
            const ssize_t w = ::write(saved_, text.data() + done, text.size() - done);
            if (w < 0 && errno == EINTR) continue;
            if (w <= 0) break;
            done += static_cast<size_t>(w);
        }
    }

    // Forwards whole lines to the real stderr and keeps them; a marker line (mark()) is recorded
    // as a position instead. What is left without a newline at the end is forwarded as it is.
    void forward(int in) {
        std::string partial;
        char buffer[4096];
        for (;;) {
            const ssize_t n = ::read(in, buffer, sizeof(buffer));
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) break;
            partial.append(buffer, static_cast<size_t>(n));
            size_t newline;
            while ((newline = partial.find('\n')) != std::string::npos) {
                const std::string line = partial.substr(0, newline);
                partial.erase(0, newline + 1);
                if (line.compare(0, kMarker.size(), kMarker) == 0) {
                    std::lock_guard<std::mutex> lock(mutex_);
                    marks_[std::strtoul(line.c_str() + kMarker.size(), nullptr, 10)] = lines_.size();
                    marker_seen_.notify_all();
                    continue;
                }
                write_saved(line + "\n");
                std::lock_guard<std::mutex> lock(mutex_);
                lines_.push_back(line);
            }
        }
        write_saved(partial);
        ::close(in);
        std::lock_guard<std::mutex> lock(mutex_);
        reader_done_ = true;
        marker_seen_.notify_all();
    }

    void stop() {
        std::fflush(stderr);
        std::thread reader;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (!started_ || !reader_.joinable()) return;
            ::dup2(saved_, 2);  // the pipe's last write end is gone: the reader drains it and ends
            reader = std::move(reader_);
        }
        reader.join();
    }

    inline static const std::string kMarker = "[laya-model-test] mark ";
    std::mutex mutex_;
    std::condition_variable marker_seen_;
    bool started_ = false;
    bool reader_done_ = false;
    unsigned long next_marker_ = 0;
    std::map<unsigned long, size_t> marks_;
    int saved_ = -1;
    std::thread reader_;
    std::vector<std::string> lines_;
};

// Waits up to load_ms() for `ready` (call LayaRerank's preload or get_model in it, as the product's
// keys do), but returns false at once when the engine logs, after `mark` (LogWatch::mark() taken
// before the load was asked for), that a model load failed. The line is printed.
inline bool wait_for_model(const std::function<bool()>& ready, size_t mark) {
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(load_ms());
    for (;;) {
        if (ready()) return true;
        const std::string failure = LogWatch::instance().failure_since(mark);
        if (!failure.empty()) {
            std::printf("the model load failed: %s\n", failure.c_str());
            return false;
        }
        if (std::chrono::steady_clock::now() >= deadline) return ready();
        std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
}

// The p-th percentile (0..100) of `values`, nearest rank.
inline double percentile(std::vector<double> values, double p) {
    if (values.empty()) return 0.0;
    std::sort(values.begin(), values.end());
    size_t rank = static_cast<size_t>(p / 100.0 * static_cast<double>(values.size()) + 0.999999);
    rank = std::min(std::max<size_t>(rank, 1), values.size());
    return values[rank - 1];
}

}  // namespace laya_model_test

#endif  // ZHIYI_MAC_CORE_TESTS_LAYA_MODEL_UTIL_H_
