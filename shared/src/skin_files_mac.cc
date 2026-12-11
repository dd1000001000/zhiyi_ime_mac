// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include "skin_files_mac.h"

#include <dirent.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

#include <algorithm>
#include <cerrno>
#include <cstring>
#include <filesystem>

#include <zhiyi/file.h>
#include <zhiyi/safe_file.h>
#include <zhiyi/unicode.h>

namespace cxxime {
namespace skin_files {
namespace {

constexpr char kQuarantine[] = "com.apple.quarantine";

bool usable(const std::string& path) { return !path.empty() && path.find('\0') == std::string::npos; }

bool status_of(const std::wstring& path, bool follow, struct stat* status) {
    const std::string name = to_utf8(path);
    if (!usable(name)) return false;
    return (follow ? ::stat(name.c_str(), status) : ::lstat(name.c_str(), status)) == 0;
}

bool equals_ignoring_ascii_case(const std::string& left, const std::string& right) {
    return left.size() == right.size() && ::strcasecmp(left.c_str(), right.c_str()) == 0;
}

}  // namespace

std::wstring to_wide(const std::string& text) { return zhiyi::platform::utf8_to_wide(text); }
std::string to_utf8(const std::wstring& text) { return zhiyi::platform::wide_to_utf8(text); }

bool valid_utf8(const std::string& text) {
    std::wstring wide;
    return zhiyi::platform::utf8_to_wide_strict(text, &wide);
}

std::wstring full_path(const std::wstring& path) {
    const std::string given = to_utf8(path);
    if (!usable(given)) return {};
    std::error_code failure;
    const std::filesystem::path absolute = std::filesystem::absolute(std::filesystem::path(given), failure);
    if (failure) return {};
    std::wstring result = to_wide(absolute.lexically_normal().string());
    while (result.size() > 1 && result.back() == L'/') result.pop_back();
    return result;
}

std::wstring file_name(const std::wstring& path) { return path.substr(path.find_last_of(L'/') + 1); }

std::wstring parent_of(const std::wstring& path) {
    const std::size_t slash = path.find_last_of(L'/');
    return slash == std::wstring::npos ? std::wstring() : path.substr(0, slash);
}

bool exists(const std::wstring& path) {
    struct stat status {};
    return status_of(path, false, &status);
}

bool is_directory(const std::wstring& path) {
    struct stat status {};
    return status_of(path, true, &status) && S_ISDIR(status.st_mode);
}

bool is_file(const std::wstring& path) {
    struct stat status {};
    return status_of(path, true, &status) && S_ISREG(status.st_mode);
}

bool is_link(const std::wstring& path) {
    struct stat status {};
    return status_of(path, false, &status) && S_ISLNK(status.st_mode);
}

bool make_folders(const std::wstring& folder) {
    if (folder.empty()) return false;
    if (is_directory(folder)) return true;
    zhiyi::platform::create_directories(to_utf8(folder));
    return is_directory(folder);
}

bool make_new_folder(const std::wstring& folder) {
    const std::string name = to_utf8(folder);
    return usable(name) && ::mkdir(name.c_str(), 0700) == 0;
}

bool list(const std::wstring& folder, std::vector<Entry>* entries) {
    entries->clear();
    const std::string name = to_utf8(folder);
    if (!usable(name)) return false;
    DIR* directory = ::opendir(name.c_str());
    if (!directory) return false;
    while (const dirent* item = ::readdir(directory)) {
        if (std::strcmp(item->d_name, ".") == 0 || std::strcmp(item->d_name, "..") == 0) continue;
        struct stat status {};
        if (::fstatat(::dirfd(directory), item->d_name, &status, AT_SYMLINK_NOFOLLOW) != 0) continue;
        Entry entry;
        entry.name = to_wide(item->d_name);
        entry.directory = S_ISDIR(status.st_mode);
        entry.link = S_ISLNK(status.st_mode);
        entry.regular = S_ISREG(status.st_mode);
        entry.size = static_cast<std::uint64_t>(status.st_size);
        entry.born = std::max<std::int64_t>(status.st_birthtimespec.tv_sec, status.st_mtimespec.tv_sec);
        entries->push_back(std::move(entry));
    }
    ::closedir(directory);
    std::sort(entries->begin(), entries->end(),
              [](const Entry& left, const Entry& right) { return left.name < right.name; });
    return true;
}

std::wstring name_on_disk(const std::wstring& path) {
    if (!exists(path)) return {};
    const std::wstring wanted = file_name(path);
    std::vector<Entry> entries;
    std::wstring parent = parent_of(path);
    if (parent.empty()) parent = L"/";
    if (!list(parent, &entries)) return {};
    for (const Entry& entry : entries) {
        if (entry.name == wanted) return entry.name;
    }
    // The volume found it although no name is the same: it differs in case.
    for (const Entry& entry : entries) {
        if (equals_ignoring_ascii_case(to_utf8(entry.name), to_utf8(wanted))) return entry.name;
    }
    return {};
}

bool read_file(const std::wstring& path, std::uint64_t limit, std::string* bytes) {
    const std::string name = to_utf8(path);
    return usable(name) &&
           zhiyi::platform::read_regular_file(name, static_cast<std::size_t>(limit), bytes);
}

bool copy_file_beneath(const std::wstring& from_root, const std::wstring& to_root,
                       const std::wstring& relative, std::uint64_t limit, bool replace) {
    const std::string path = to_utf8(relative);
    if (!usable(path)) return false;
    const std::size_t slash = path.rfind('/');
    const std::string folders = slash == std::string::npos ? std::string() : path.substr(0, slash);
    const std::string name = slash == std::string::npos ? path : path.substr(slash + 1);

    const int source_root = zhiyi::platform::open_folder(to_utf8(from_root));
    if (source_root < 0) return false;
    // Refuses a link on the way and anything but a regular file; opening a pipe does not wait.
    const int source = zhiyi::platform::open_file_beneath(source_root, path);
    ::close(source_root);
    if (source < 0) return false;

    const int target_root = zhiyi::platform::open_folder(to_utf8(to_root));
    const int parent = target_root >= 0
                           ? zhiyi::platform::open_folder_beneath(target_root, folders, true)
                           : -1;
    if (target_root >= 0) ::close(target_root);
    const std::string written = replace ? name + ".tmp-" + std::to_string(::getpid()) : name;
    const int target =
        parent >= 0 ? ::openat(parent, written.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600)
                    : -1;
    bool ok = target >= 0;
    std::uint64_t copied = 0;
    char buffer[65536];
    while (ok) {
        const ssize_t got = ::read(source, buffer, sizeof(buffer));
        if (got < 0 && errno == EINTR) continue;
        if (got <= 0) {
            ok = got == 0;
            break;
        }
        copied += static_cast<std::uint64_t>(got);
        ok = copied <= limit;
        for (ssize_t done = 0; ok && done < got;) {
            const ssize_t put = ::write(target, buffer + done, static_cast<std::size_t>(got - done));
            if (put < 0 && errno == EINTR) continue;
            if (put <= 0) ok = false;
            else done += put;
        }
    }
    if (ok) {
        char mark[4096];
        const ssize_t size = ::fgetxattr(source, kQuarantine, mark, sizeof(mark), 0, 0);
        if (size > 0) ok = ::fsetxattr(target, kQuarantine, mark, static_cast<std::size_t>(size), 0, 0) == 0;
        else ok = size == 0 || errno == ENOATTR || errno == ENOTSUP;
    }
    ::close(source);
    if (target >= 0) {
        if (::close(target) != 0) ok = false;
        if (ok && replace) ok = ::renameat(parent, written.c_str(), parent, name.c_str()) == 0;
        if (!ok) ::unlinkat(parent, written.c_str(), 0);
    }
    if (parent >= 0) ::close(parent);
    return ok;
}

void remove_tree(const std::wstring& folder) {
    const int parent = zhiyi::platform::open_folder(to_utf8(parent_of(folder)));
    if (parent < 0) return;
    zhiyi::platform::remove_beneath(parent, to_utf8(file_name(folder)));
    ::close(parent);
}

bool remove_empty_folder(const std::wstring& folder) {
    const std::string name = to_utf8(folder);
    return usable(name) && ::rmdir(name.c_str()) == 0;
}

bool move_entry(const std::wstring& from, const std::wstring& to) {
    const std::string source = to_utf8(from), target = to_utf8(to);
    if (!usable(source) || !usable(target)) return false;
    if (::renamex_np(source.c_str(), target.c_str(), RENAME_EXCL) == 0) return true;
    // A volume without the exclusive rename: look first.
    if (errno != ENOTSUP && errno != EINVAL) return false;
    return !exists(to) && ::rename(source.c_str(), target.c_str()) == 0;
}

}  // namespace skin_files
}  // namespace cxxime
