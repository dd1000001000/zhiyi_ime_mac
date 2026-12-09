// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The macOS half of DictionaryMonitor (shared/src/dictionary_monitor.cc) polls the watched files
// and calls the reload callback when one of them changed. The signature it compares is the size,
// the modification time and the identity of the file (device and inode). The identity is what
// this test is about: the way every writer must replace a mapped dictionary (write a temporary
// file, rename it over the path) can give the new file the SAME size and the SAME modification
// time as the old one (a build that rewrites a table in place of the same length, in the same
// second; a tool that restores the time), and only the inode then tells the monitor that the
// path is another file.
//
//  1. nothing changes: no callback.
//  2. a replacement with another size: one callback (the monitor works at all).
//  3. a replacement with the SAME size and the SAME modification time (checked on the files, not
//     assumed), by rename: one callback. This is the check that fails if the inode is left out of
//     the signature (mutation: remove the two comparisons in operator!= of FileSignature).
//  4. the callback that fails is retried, then reports the success once (the contract of the
//     monitor, unchanged).
//
// No dictionaries are needed. The poll is 20 ms here; every wait ends at the first callback.

#include <atomic>
#include <chrono>
#include <cstdio>
#include <string>
#include <thread>
#include <vector>

#include <cxxime/dictionary_monitor.h>
#include <zhiyi/file.h>

#include "test_support.h"

namespace {

namespace platform = zhiyi::platform;

// Waits until `count` reaches `wanted` (true), or the time is up (false).
bool wait_for_count(const std::atomic<int>& count, int wanted, int milliseconds) {
    const auto end = std::chrono::steady_clock::now() + std::chrono::milliseconds(milliseconds);
    while (std::chrono::steady_clock::now() < end) {
        if (count.load() >= wanted) return true;
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
    }
    return count.load() >= wanted;
}

void settle(int milliseconds) {
    std::this_thread::sleep_for(std::chrono::milliseconds(milliseconds));
}

// A new file next to `path` with `contents` and the modification time `modified_ns`, renamed over
// `path` (what write_file_atomically and every installer must do).
bool replace_by_rename(const std::string& path, const std::string& contents,
                       std::int64_t modified_ns) {
    const std::string temporary = path + ".new";
    return platform::write_file_atomically(temporary, contents) &&
           platform::set_modification_time(temporary, modified_ns) &&
           platform::atomic_replace(temporary, path);
}

} // namespace

int main() {
    const std::string root = test_support::make_temp_dir("zhiyi-monitor");
    const std::string manifest = root + "/dictionary_manifest.json";
    const std::string dictionary = root + "/pinyin.dict.bin";
    constexpr std::int64_t kTime = 1700000000123456789LL;

    CHECK(platform::write_file_atomically(manifest, std::string(100, 'a')));
    CHECK(platform::write_file_atomically(dictionary, std::string(4096, 'd')));
    CHECK(platform::set_modification_time(manifest, kTime));
    CHECK(platform::set_modification_time(dictionary, kTime));

    cxxime::DictionaryMonitorOptions options;
    options.poll_ms = 20;
    options.debounce_ms = 40;
    options.retry_ms = 20;
    options.max_retries = 3;

    std::atomic<int> calls{0};
    std::atomic<int> failures_to_give{0};
    cxxime::DictionaryMonitor monitor;
    CHECK(monitor.start({manifest, dictionary},
                        [&] {
                            calls.fetch_add(1);
                            if (failures_to_give.load() > 0) {
                                failures_to_give.fetch_sub(1);
                                return false;
                            }
                            return true;
                        },
                        options));

    // 1. nothing happens.
    settle(300);
    CHECK(calls.load() == 0);

    // 2. another size, replaced by rename.
    CHECK(replace_by_rename(manifest, std::string(120, 'b'), kTime + 1000000000LL));
    CHECK(wait_for_count(calls, 1, 3000));
    settle(300);
    CHECK(calls.load() == 1);

    // 3. the same size and the same modification time, another file. The facts are checked first:
    // if the file system or the helper had changed the size or the time, this would test nothing.
    platform::FileInfo before, after;
    CHECK(platform::get_file_info(manifest, &before));
    CHECK(replace_by_rename(manifest, std::string(before.size, 'c'), before.modified_ns));
    CHECK(platform::get_file_info(manifest, &after));
    CHECK(after.size == before.size);
    CHECK(after.modified_ns == before.modified_ns);
    CHECK(after.inode != before.inode || after.device != before.device);
    std::string bytes;
    CHECK(platform::read_file(manifest, 1000, &bytes) && bytes == std::string(before.size, 'c'));
    CHECK(wait_for_count(calls, 2, 3000));
    settle(300);
    CHECK(calls.load() == 2);

    // The same again on the other watched path (a dictionary file, not the manifest).
    CHECK(platform::get_file_info(dictionary, &before));
    CHECK(replace_by_rename(dictionary, std::string(before.size, 'e'), before.modified_ns));
    CHECK(platform::get_file_info(dictionary, &after));
    CHECK(after.size == before.size && after.modified_ns == before.modified_ns);
    CHECK(after.inode != before.inode || after.device != before.device);
    CHECK(wait_for_count(calls, 3, 3000));
    settle(300);
    CHECK(calls.load() == 3);

    // 4. a callback that fails is called again (the old resources stay), and a change that
    // arrives after the success is a new reload.
    failures_to_give = 1;
    CHECK(platform::get_file_info(manifest, &before));
    CHECK(replace_by_rename(manifest, std::string(before.size, 'f'), before.modified_ns));
    CHECK(wait_for_count(calls, 5, 3000)); // the failure and the retry
    settle(300);
    CHECK(calls.load() == 5);

    monitor.stop();
    CHECK(!monitor.running());
    // Stopped: a change is no longer seen.
    CHECK(platform::get_file_info(manifest, &before));
    CHECK(replace_by_rename(manifest, std::string(before.size, 'g'), before.modified_ns));
    settle(200);
    CHECK(calls.load() == 5);

    if (test_support::failures().load() != 0) {
        std::printf("%d check(s) failed; files kept in %s\n", test_support::failures().load(),
                    root.c_str());
        return 1;
    }
    test_support::remove_tree(root);
    std::printf("all dictionary monitor checks passed\n");
    return 0;
}
