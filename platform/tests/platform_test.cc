// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The platform helpers. Everything is written under a new directory in TMPDIR, which ZHIYI_HOME
// points at before anything runs.

#include <fcntl.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#include <algorithm>
#include <cerrno>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

#include <zhiyi/calendar.h>
#include <zhiyi/file.h>
#include <zhiyi/log.h>
#include <zhiyi/paths.h>
#include <zhiyi/sha256.h>
#include <zhiyi/system.h>
#include <zhiyi/unicode.h>
#include <zhiyi/vk_codes.h>

namespace {

int g_failures = 0;

#define CHECK(condition)                                                                           \
    do {                                                                                           \
        if (!(condition)) {                                                                        \
            std::printf("%s:%d: CHECK failed: %s\n", __FILE__, __LINE__, #condition);              \
            ++g_failures;                                                                          \
        }                                                                                          \
    } while (0)

namespace platform = zhiyi::platform;

void test_unicode() {
    const std::string text = "a\xE4\xB8\xAD\xF0\x9F\x98\x80"; // a, U+4E2D, U+1F600
    CHECK(platform::utf8_to_utf16(text) == u"a中\U0001F600");
    CHECK(platform::utf8_to_utf16(text).size() == 4);
    CHECK(platform::utf8_to_wide(text) == L"a中\U0001F600");
    CHECK(platform::utf8_to_wide(text).size() == 3);
    CHECK(platform::utf16_to_utf8(u"a中\U0001F600") == text);
    CHECK(platform::wide_to_utf8(L"a中\U0001F600") == text);
    CHECK(platform::wide_to_utf16(platform::utf16_to_wide(u"\U0001F600")) == u"\U0001F600");

    std::wstring wide;
    CHECK(!platform::utf8_to_wide_strict("\xC0\xAF", &wide) && wide.empty()); // overlong
    CHECK(!platform::utf8_to_wide_strict("\xED\xA0\x80", &wide));             // surrogate
    CHECK(!platform::utf8_to_wide_strict("\xE4\xB8", &wide));                 // cut short
    CHECK(platform::utf8_to_wide_strict("", &wide) && wide.empty());
    CHECK(platform::utf8_to_wide("a\xE4\xB8z") == L"a�z");
    const char16_t lone[] = {0xD800, u'x', 0};
    std::string utf8;
    CHECK(!platform::utf16_to_utf8_strict(lone, &utf8));
    CHECK(platform::utf16_to_utf8(lone) == "\xEF\xBF\xBDx");

    const char little[] = {0x2D, 0x4E, 0x61};
    CHECK(platform::utf16_from_bytes(little, 3, false) == u"中");
    CHECK(platform::utf16_from_bytes(little, 2, true) == u"ⵎ");

    // 中文 in GBK; U+1F600 in GB18030 is 94 39 FC 36.
    CHECK(platform::decode_gbk("\xD6\xD0\xCE\xC4") == "\xE4\xB8\xAD\xE6\x96\x87");
    CHECK(platform::decode_gbk("a\xD6\xD0\xFF") == "a\xE4\xB8\xAD?");
    // What code page 936 has beyond CoreFoundation's table: the euro sign and the ends of the
    // three user-defined areas.
    CHECK(platform::decode_gbk("\x80") == platform::utf16_to_utf8(u"\u20AC"));
    CHECK(platform::decode_gbk("\xAA\xA1\xAF\xFE\xF8\xA1\xFE\xFE") ==
          platform::utf16_to_utf8(u"\uE000\uE233\uE234\uE4C5"));
    CHECK(platform::decode_gbk("\xA1\x40\xA1\x80\xA3\xA0\xA7\xA0") ==
          platform::utf16_to_utf8(u"\uE4C6\uE505\uE5E5\uE765"));
    CHECK(platform::decode_gbk_strict("\xD6\xD0\x80\xAA\xA1z", &utf8) &&
          utf8 == platform::utf16_to_utf8(u"\u4E2D\u20AC\uE000z"));
    // A well-formed pair that stands for nothing is one '?'; a lead without a trail leaves the
    // next byte alone.
    CHECK(platform::decode_gbk("\xFE\x50|\xD6\xD0") == "?|\xE4\xB8\xAD");
    CHECK(platform::decode_gbk("\x81 x\xD6") == "? x?");
    CHECK(!platform::decode_gbk_strict("\xFE\x50", &utf8) && utf8.empty());
    CHECK(!platform::decode_gbk_strict("\x80\xD6", &utf8) && utf8.empty());
    CHECK(!platform::decode_gbk_strict("\xD6", &utf8));
    CHECK(platform::decode_gb18030_strict("\x94\x39\xFC\x36", &utf8) && utf8 == "\xF0\x9F\x98\x80");
    CHECK(!platform::decode_gb18030_strict("\x81", &utf8));
    // Big5: 中文, and a lead byte alone.
    CHECK(platform::decode_big5_strict("\xA4\xA4\xA4\xE5", &utf8) &&
          utf8 == "\xE4\xB8\xAD\xE6\x96\x87");
    CHECK(!platform::decode_big5_strict("\xA4", &utf8));
}

void test_files(const std::string& root) {
    const std::string directory = root + "/\xE4\xB8\xAD\xE6\x96\x87 dir";
    CHECK(platform::create_directories(directory + "/a/b"));
    CHECK(platform::directory_exists(directory + "/a/b"));
    const std::string path = directory + "/\xE6\x96\x87.txt";
    std::string contents;
    int error = 0;
    CHECK(!platform::read_file(path, 100, &contents, &error) && error == ENOENT);
    CHECK(platform::write_file_atomically(path, "one", &error) && error == 0);
    CHECK(platform::write_file_atomically(path, "second"));
    CHECK(platform::read_file(path, 100, &contents) && contents == "second");
    CHECK(!platform::read_file(path, 3, &contents, &error) && error == EFBIG);
    // A read-only file is not replaced, and the temporary file does not stay.
    const std::string read_only = directory + "/read-only";
    CHECK(platform::write_file_atomically(read_only, "kept"));
    CHECK(chmod(read_only.c_str(), 0400) == 0);
    CHECK(!platform::write_file_atomically(read_only, "other", &error) && error == EACCES);
    CHECK(platform::read_file(read_only, 100, &contents) && contents == "kept");
    CHECK(!platform::atomic_replace(path, read_only, &error) && error == EACCES);
    std::vector<platform::DirectoryEntry> left;
    CHECK(platform::list_directory(directory, &left) && left.size() == 3); // a, the two files
    CHECK(unlink(read_only.c_str()) == 0);
    CHECK(platform::append_file(path, "+x"));
    platform::FileInfo info;
    CHECK(platform::get_file_info(path, &info) && info.size == 8 && info.is_regular);
    CHECK(info.modified_ns > platform::unix_time_ns() - 60LL * 1000000000);
    CHECK(platform::set_modification_time(path, 1000000000123456789LL));
    CHECK(platform::get_file_info(path, &info) && info.modified_ns / 1000000000 == 1000000000);

    std::vector<platform::DirectoryEntry> entries;
    CHECK(platform::list_directory(directory, &entries) && entries.size() == 2);
    CHECK(entries.size() == 2 && entries[0].name == "a" && entries[0].info.is_directory);

    platform::MappedRegion region;
    CHECK(platform::map_file_read_only(path, &region) && region.size == 8);
    // Replaced while mapped: the mapping keeps the old contents.
    CHECK(platform::write_file_atomically(path, "new"));
    CHECK(std::string(static_cast<const char*>(region.data), region.size) == "second+x");
    platform::unmap_file(&region);
    CHECK(region.data == nullptr);
    CHECK(platform::write_file_atomically(directory + "/empty", ""));
    CHECK(!platform::map_file_read_only(directory + "/empty", &region));

    platform::FileLock first, second;
    CHECK(first.try_lock(directory + "/lock"));
    CHECK(!second.try_lock(directory + "/lock", &error) && error == EWOULDBLOCK);
    CHECK(!second.lock(directory + "/lock", 30));
    first.unlock();
    CHECK(second.lock(directory + "/lock", 30));

    std::string hex;
    CHECK(platform::sha256_hex("abc") ==
          "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
    CHECK(platform::write_file_atomically(path, "abc"));
    CHECK(platform::sha256_file_hex(path, &hex) && hex == platform::sha256_hex("abc"));
    CHECK(!platform::sha256_file_hex(directory + "/missing", &hex));
}

// rename_exclusive never replaces anything at the target: a file, an empty folder, or a name that
// differs only in case (the test folder's volume ignores case, as the startup volume does by
// default). The same on a volume without the exclusive rename (exFAT, SMB), simulated.
void test_rename_exclusive(const std::string& root) {
    for (const bool unsupported : {false, true}) {
        platform::set_rename_exclusive_unsupported_for_testing(unsupported);
        const std::string directory = root + (unsupported ? "/rename-fallback" : "/rename");
        CHECK(platform::create_directories(directory));
        int error = -1;
        CHECK(platform::write_file_atomically(directory + "/from", "moved"));
        CHECK(platform::rename_exclusive(directory + "/from", directory + "/to", &error) && error == 0);
        std::string contents;
        CHECK(platform::read_file(directory + "/to", 100, &contents) && contents == "moved");
        CHECK(!platform::file_exists(directory + "/from"));
        // A file there: not replaced.
        CHECK(platform::write_file_atomically(directory + "/from", "other"));
        CHECK(!platform::rename_exclusive(directory + "/from", directory + "/to", &error) &&
              error == EEXIST);
        CHECK(platform::read_file(directory + "/to", 100, &contents) && contents == "moved");
        CHECK(platform::read_file(directory + "/from", 100, &contents) && contents == "other");
        // An empty folder there: rename() alone would replace it.
        CHECK(platform::create_directories(directory + "/folder/inside"));
        CHECK(platform::create_directory(directory + "/empty"));
        CHECK(!platform::rename_exclusive(directory + "/folder", directory + "/empty", &error) &&
              error == EEXIST);
        CHECK(platform::directory_exists(directory + "/folder/inside"));
        CHECK(!platform::directory_exists(directory + "/empty/inside"));
        // A link there (even one to nothing) is something too.
        CHECK(symlink("nowhere", (directory + "/link").c_str()) == 0);
        CHECK(!platform::rename_exclusive(directory + "/from", directory + "/link", &error) &&
              error == EEXIST);
        // The same name in other case, on a volume that ignores case.
        struct stat upper = {};
        if (lstat((directory + "/TO").c_str(), &upper) == 0) {
            CHECK(!platform::rename_exclusive(directory + "/from", directory + "/TO", &error) &&
                  error == EEXIST);
            CHECK(platform::read_file(directory + "/to", 100, &contents) && contents == "moved");
        }
        // Nothing to move.
        CHECK(!platform::rename_exclusive(directory + "/missing", directory + "/new", &error) &&
              error == ENOENT);
        // A folder to a free name.
        CHECK(platform::rename_exclusive(directory + "/folder", directory + "/moved", &error));
        CHECK(platform::directory_exists(directory + "/moved/inside"));
    }
    platform::set_rename_exclusive_unsupported_for_testing(false);
}

// A dictionary is mapped for as long as the input method runs. How the file is replaced decides
// whether the process survives (platform/include/zhiyi/file.h): a replacement by a new inode
// (write_file_atomically, atomic_replace, unlink then create) leaves the mapping alone; shortening
// the mapped inode in place makes the next read of a page past the new end raise SIGBUS. The
// second half is the negative control: it shows that the test can fail, in a child process.
std::string mapped_sum(const platform::MappedRegion& region) {
    const volatile unsigned char* bytes = static_cast<const volatile unsigned char*>(region.data);
    unsigned long sum = 0;
    for (std::size_t i = 0; i < region.size; ++i) sum = sum * 31 + bytes[i];
    return std::to_string(sum);
}

std::string mapped_text(const platform::MappedRegion& region, std::size_t count) {
    return std::string(static_cast<const char*>(region.data), std::min(count, region.size));
}

void test_mapped_replacement(const std::string& root) {
    const std::string directory = root + "/mapped";
    CHECK(platform::create_directories(directory));
    const std::string big(64 * 1024, 'a');
    const std::string path = directory + "/dict.bin";
    auto map_fresh = [&](platform::MappedRegion* region) {
        CHECK(platform::write_file_atomically(path, big));
        CHECK(platform::map_file_read_only(path, region) && region->size == big.size());
    };

    platform::FileInfo before, after;
    CHECK(platform::write_file_atomically(path, big) && platform::get_file_info(path, &before));
    CHECK(before.inode != 0);

    // 1. replaced by a rename of a shorter file with other contents: the mapped contents are the
    // old ones, and the path holds the new ones (read, and mapped again).
    platform::MappedRegion region;
    map_fresh(&region);
    const std::string expected = mapped_sum(region);
    CHECK(platform::get_file_info(path, &before));
    CHECK(platform::write_file_atomically(path, "short"));
    CHECK(platform::get_file_info(path, &after) && after.size == 5);
    CHECK(after.inode != before.inode);
    CHECK(mapped_sum(region) == expected);
    CHECK(mapped_text(region, 4) == "aaaa");
    std::string now;
    CHECK(platform::read_file(path, 100, &now) && now == "short");
    platform::MappedRegion again;
    CHECK(platform::map_file_read_only(path, &again) && again.size == 5);
    CHECK(mapped_text(again, 5) == "short");
    platform::unmap_file(&again);
    platform::unmap_file(&region);

    // 1b. the same length and other bytes, by atomic_replace: the same, with a new inode.
    map_fresh(&region);
    CHECK(platform::get_file_info(path, &before));
    CHECK(platform::write_file_atomically(directory + "/same-length", std::string(big.size(), 'b')));
    CHECK(platform::atomic_replace(directory + "/same-length", path));
    CHECK(platform::get_file_info(path, &after));
    CHECK(after.size == before.size && after.inode != before.inode);
    CHECK(mapped_sum(region) == expected);
    CHECK(mapped_text(region, 4) == "aaaa");
    CHECK(platform::map_file_read_only(path, &again) && again.size == big.size());
    CHECK(mapped_text(again, 4) == "bbbb");
    CHECK(mapped_sum(again) != expected);
    platform::unmap_file(&again);
    platform::unmap_file(&region);

    // 2. atomic_replace from another file.
    map_fresh(&region);
    CHECK(platform::write_file_atomically(directory + "/next", "tiny"));
    CHECK(platform::atomic_replace(directory + "/next", path));
    CHECK(mapped_sum(region) == expected);
    platform::unmap_file(&region);

    // 3. unlink, then create: a new inode as well.
    map_fresh(&region);
    CHECK(unlink(path.c_str()) == 0);
    CHECK(mapped_sum(region) == expected);
    CHECK(platform::write_file_atomically(path, "tiny"));
    CHECK(mapped_sum(region) == expected);
    CHECK(mapped_text(region, 4) == "aaaa");
    CHECK(platform::map_file_read_only(path, &again) && mapped_text(again, 4) == "tiny");
    platform::unmap_file(&again);
    platform::unmap_file(&region);

    // The signature of a path changes when it is replaced even if size and time stay the same
    // (the dictionary monitor looks at it).
    CHECK(platform::write_file_atomically(path, "same size"));
    CHECK(platform::get_file_info(path, &before));
    CHECK(platform::write_file_atomically(path, "same size"));
    CHECK(platform::set_modification_time(path, before.modified_ns));
    CHECK(platform::get_file_info(path, &after));
    CHECK(after.size == before.size && after.modified_ns == before.modified_ns);
    CHECK(after.inode != before.inode || after.device != before.device);

    // 4. negative control: the same inode shortened in place. The child must die by SIGBUS.
    map_fresh(&region);
    const pid_t child = fork();
    CHECK(child >= 0);
    if (child == 0) {
        signal(SIGBUS, SIG_DFL);
        const int descriptor = open(path.c_str(), O_WRONLY | O_TRUNC);
        if (descriptor < 0 || write(descriptor, "short", 5) != 5) _exit(20);
        close(descriptor);
        mapped_sum(region); // reads pages that no longer exist
        _exit(21);          // survived: the control did not reproduce the failure
    }
    int status = 0;
    CHECK(child > 0 && waitpid(child, &status, 0) == child);
    CHECK(WIFSIGNALED(status) && WTERMSIG(status) == SIGBUS);
    platform::unmap_file(&region);
}

void test_paths(const std::string& root) {
    using platform::Directory;
    CHECK(platform::home_directory() == root + "/");
    CHECK(platform::directory(Directory::kUserData) ==
          root + "/Library/Application Support/ZhiyiIME/");
    CHECK(platform::directory(Directory::kLocalData) == root + "/Library/Caches/ZhiyiIME/");
    CHECK(platform::directory(Directory::kLogs) == root + "/Library/Logs/ZhiyiIME/");
    CHECK(platform::directory_exists(root + "/Library/Logs/ZhiyiIME"));
    CHECK(platform::directory(Directory::kResources) == platform::executable_directory());
    setenv("ZHIYI_LOG_DIR", (root + "/env-logs").c_str(), 1);
    CHECK(platform::directory(Directory::kLogs) == root + "/env-logs/");
    platform::set_directory_override(Directory::kLogs, root + "/set-logs");
    CHECK(platform::directory(Directory::kLogs) == root + "/set-logs/");
    platform::set_directory_override(Directory::kLogs, "");
    unsetenv("ZHIYI_LOG_DIR");
    CHECK(platform::process_name() == "zhiyi_platform_test");

    // A directory that cannot be made: there is still a location.
    CHECK(platform::write_file_atomically(root + "/blocker", "x"));
    platform::set_directory_override(Directory::kLogs, root + "/blocker/logs");
    CHECK(platform::directory(Directory::kLogs).empty());
    CHECK(platform::directory_location(Directory::kLogs) == root + "/blocker/logs/");
    platform::set_directory_override(Directory::kLogs, "");

    std::string value;
    const char* domain = platform::kPreferencesDomain;
    CHECK(!platform::read_preference(domain, "DataDirectory", &value));
    CHECK(platform::write_preference(domain, "DataDirectory", root + "/data"));
    CHECK(platform::read_preference(domain, "DataDirectory", &value) && value == root + "/data");
    CHECK(platform::write_preference(domain, "DataDirectory", ""));
    CHECK(!platform::read_preference(domain, "DataDirectory", &value));
}

void test_system() {
    unsigned char bytes[32] = {};
    platform::random_bytes(bytes, sizeof(bytes));
    int zeros = 0;
    for (unsigned char byte : bytes)
        zeros += byte == 0 ? 1 : 0;
    CHECK(zeros < 16);
    CHECK(platform::process_id() == static_cast<std::uint32_t>(getpid()));
    CHECK(platform::thread_id() != 0);
    CHECK(platform::process_running(platform::process_id()));
    const std::uint64_t before = platform::monotonic_us();
    usleep(2000);
    CHECK(platform::monotonic_us() >= before + 2000);
    CHECK(platform::utc_time(0).tm_year == 70);
    CHECK(!platform::os_version().empty());
    CHECK(platform::physical_memory_bytes() > (1ULL << 30));
    CHECK(VK_SPACE == 0x20 && VK_OEM_PERIOD == 0xBE);
}

void test_log() {
    CHECK(platform::format_log(L"path=%S n=%u z=%zu %%", "a/\xE4\xB8\xAD", 7u, std::size_t{9}) ==
          "path=a/\xE4\xB8\xAD n=7 z=9 %");
    CHECK(platform::format_log(L"%s|%ls|%hs|%c%c", L"中", L"w", "n", L'x', 'y') ==
          "\xE4\xB8\xAD|w|n|xy");
    CHECK(platform::format_log(L"%d %lld %.2f %04X %-3d|", -1, -2LL, 1.5, 255, 5) ==
          "-1 -2 1.50 00FF 5  |");
    CHECK(platform::format_log(L"%.*S|%.2s|%S", 2, "abc", L"wxyz",
                               static_cast<const char*>(nullptr)) == "ab|wx|(null)");
    platform::debug_log(L"platform test %d", 1);
}

void test_calendar() {
    platform::ChineseDate date;
    // Chinese New Year 2024 was on 10 February.
    CHECK(platform::chinese_calendar_date(2024, 2, 10, &date));
    CHECK(date.year == 2024 && date.month == 1 && date.day == 1 && !date.leap_month);
    CHECK(platform::chinese_calendar_date(2024, 2, 9, &date));
    CHECK(date.year == 2023 && date.month == 12 && date.day == 30);
    // 2023 had a leap second month, from 22 March to 19 April.
    CHECK(platform::chinese_calendar_date(2023, 3, 21, &date));
    CHECK(date.month == 2 && !date.leap_month);
    CHECK(platform::chinese_calendar_date(2023, 3, 22, &date));
    CHECK(date.year == 2023 && date.month == 2 && date.day == 1 && date.leap_month);
    CHECK(platform::chinese_calendar_date(2023, 4, 20, &date));
    CHECK(date.month == 3 && date.day == 1 && !date.leap_month);
    // Ordinary months that follow a day the system numbers 0: not leap months.
    CHECK(platform::chinese_calendar_date(2057, 10, 5, &date));
    CHECK(date.year == 2057 && date.month == 9 && !date.leap_month);
    CHECK(platform::chinese_calendar_date(2097, 8, 10, &date));
    CHECK(date.year == 2097 && date.month == 7 && !date.leap_month);
}

} // namespace

int main() {
    const char* temporary = std::getenv("TMPDIR");
    std::string pattern = std::string(temporary ? temporary : "/tmp") + "/zhiyi-platform-XXXXXX";
    std::vector<char> buffer(pattern.begin(), pattern.end());
    buffer.push_back('\0');
    if (!mkdtemp(buffer.data())) {
        std::perror("mkdtemp");
        return 1;
    }
    const std::string root = buffer.data();
    setenv("ZHIYI_HOME", root.c_str(), 1);
    for (const char* name : {"ZHIYI_USER_DATA_DIR", "ZHIYI_LOCAL_DATA_DIR", "ZHIYI_LOG_DIR",
                             "ZHIYI_RESOURCE_DIR", "ZHIYI_TEMP_DIR"}) {
        unsetenv(name);
    }

    test_unicode();
    test_files(root);
    test_rename_exclusive(root);
    test_mapped_replacement(root);
    test_paths(root);
    test_system();
    test_log();
    test_calendar();

    if (g_failures) {
        std::printf("%d check(s) failed; files kept in %s\n", g_failures, root.c_str());
        return 1;
    }
    const std::string remove = "/bin/rm -rf '" + root + "'";
    if (std::system(remove.c_str()) != 0) std::printf("could not remove %s\n", root.c_str());
    std::printf("all platform checks passed\n");
    return 0;
}
