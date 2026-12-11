// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include <zhiyi/safe_file.h>

#include <dirent.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include <cerrno>
#include <cstring>
#include <vector>

namespace zhiyi {
namespace platform {

namespace {

constexpr int kFolderFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC;

bool split(const std::string& relative, std::vector<std::string>* parts) {
    std::size_t start = 0;
    while (start < relative.size()) {
        std::size_t end = relative.find('/', start);
        if (end == std::string::npos) end = relative.size();
        const std::string part = relative.substr(start, end - start);
        if (part.empty() || part == "." || part == "..") return false;
        parts->push_back(part);
        start = end + 1;
    }
    return true;
}

int open_part_folder(int base, const std::string& name, bool create) {
    if (create && mkdirat(base, name.c_str(), 0700) != 0 && errno != EEXIST) return -1;
    return openat(base, name.c_str(), kFolderFlags);
}

}  // namespace

int open_folder_beneath(int base, const std::string& relative, bool create) {
    std::vector<std::string> parts;
    if (!split(relative, &parts)) {
        errno = EINVAL;
        return -1;
    }
    int folder = fcntl(base, F_DUPFD_CLOEXEC, 0);
    for (const std::string& part : parts) {
        if (folder < 0) break;
        const int next = open_part_folder(folder, part, create);
        const int failure = errno;
        close(folder);
        folder = next;
        errno = failure;
    }
    return folder;
}

int open_folder(const std::string& path) {
    std::string name = path;
    while (name.size() > 1 && name.back() == '/') name.pop_back();  // "x/" would follow a link x
    return open(name.c_str(), kFolderFlags);
}

int open_file_beneath(int base, const std::string& relative) {
    const std::size_t slash = relative.rfind('/');
    const std::string folders = slash == std::string::npos ? std::string() : relative.substr(0, slash);
    const std::string name = slash == std::string::npos ? relative : relative.substr(slash + 1);
    if (name.empty() || name == "." || name == "..") {
        errno = EINVAL;
        return -1;
    }
    const int folder = open_folder_beneath(base, folders, false);
    if (folder < 0) return -1;
    // O_NONBLOCK: opening a FIFO must not wait for a writer.
    int file = openat(folder, name.c_str(), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    int failure = errno;
    close(folder);
    struct stat status;
    if (file >= 0 && (fstat(file, &status) != 0 || !S_ISREG(status.st_mode))) {
        close(file);
        file = -1;
        failure = EINVAL;
    }
    errno = failure;
    return file;
}

bool read_regular_file(const std::string& path, std::size_t limit, std::string* contents) {
    contents->clear();
    const int file = open(path.c_str(), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (file < 0) return false;
    struct stat status;
    bool ok = fstat(file, &status) == 0 && S_ISREG(status.st_mode);
    char buffer[4096];
    while (ok) {
        const ssize_t got = read(file, buffer, sizeof(buffer));
        if (got < 0 && errno == EINTR) continue;
        if (got < 0) ok = false;
        if (got <= 0) break;
        contents->append(buffer, static_cast<std::size_t>(got));
        if (contents->size() > limit) ok = false;
    }
    close(file);
    if (!ok) contents->clear();
    return ok;
}

bool remove_beneath(int base, const std::string& name) {
    if (name.empty() || name == "." || name == ".." || name.find('/') != std::string::npos) return false;
    struct stat status;
    if (fstatat(base, name.c_str(), &status, AT_SYMLINK_NOFOLLOW) != 0) return errno == ENOENT;
    if (!S_ISDIR(status.st_mode)) return unlinkat(base, name.c_str(), 0) == 0 || errno == ENOENT;
    const int folder = openat(base, name.c_str(), kFolderFlags);
    if (folder < 0) return false;
    DIR* entries = fdopendir(folder);
    if (!entries) {
        close(folder);
        return false;
    }
    std::vector<std::string> names;
    while (const dirent* entry = readdir(entries)) {
        if (std::strcmp(entry->d_name, ".") != 0 && std::strcmp(entry->d_name, "..") != 0) {
            names.emplace_back(entry->d_name);
        }
    }
    bool ok = true;
    for (const std::string& child : names) ok = remove_beneath(dirfd(entries), child) && ok;
    closedir(entries);
    return ok && (unlinkat(base, name.c_str(), AT_REMOVEDIR) == 0 || errno == ENOENT);
}

}  // namespace platform
}  // namespace zhiyi
