// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include <zhiyi/file.h>

#include <dirent.h>
#include <stdio.h>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <chrono>
#include <cstring>
#include <limits>
#include <thread>

namespace zhiyi {
namespace platform {

namespace {

void set_error(int* error, int value) {
    if (error) *error = value;
}

FileInfo to_info(const struct stat& status) {
    FileInfo info;
    info.size = static_cast<std::uint64_t>(status.st_size);
    info.modified_ns = static_cast<std::int64_t>(status.st_mtimespec.tv_sec) * 1000000000 +
                       status.st_mtimespec.tv_nsec;
    info.is_directory = S_ISDIR(status.st_mode);
    info.is_regular = S_ISREG(status.st_mode);
    info.device = static_cast<std::uint64_t>(status.st_dev);
    info.inode = static_cast<std::uint64_t>(status.st_ino);
    return info;
}

int open_retry(const char* path, int flags, mode_t mode = 0) {
    int descriptor;
    do {
        descriptor = ::open(path, flags | O_CLOEXEC, mode);
    } while (descriptor < 0 && errno == EINTR);
    return descriptor;
}

bool write_all(int descriptor, std::string_view contents) {
    std::size_t offset = 0;
    while (offset < contents.size()) {
        // write() rejects counts above INT_MAX.
        const std::size_t chunk = std::min<std::size_t>(contents.size() - offset, 1u << 30);
        const ssize_t written = ::write(descriptor, contents.data() + offset, chunk);
        if (written < 0) {
            if (errno == EINTR) continue;
            return false;
        }
        offset += static_cast<std::size_t>(written);
    }
    return true;
}

// fsync() alone leaves the data in the drive's cache, which may write it later and out of order;
// F_FULLFSYNC empties that cache (FlushFileBuffers). Where it is refused (some network and
// external file systems), fsync() is what there is.
bool flush_to_disk(int descriptor) {
    int result;
    do {
        result = ::fcntl(descriptor, F_FULLFSYNC);
    } while (result < 0 && errno == EINTR);
    return result == 0 || ::fsync(descriptor) == 0;
}

void sync_parent_directory(const std::string& path) {
    const std::size_t slash = path.find_last_of('/');
    const std::string parent = slash == std::string::npos ? "."
                               : slash == 0               ? "/"
                                                          : path.substr(0, slash);
    const int descriptor = open_retry(parent.c_str(), O_RDONLY);
    if (descriptor >= 0) {
        flush_to_disk(descriptor); // best effort: some file systems refuse it on directories
        ::close(descriptor);
    }
}

} // namespace

bool get_file_info(const std::string& path, FileInfo* info, int* error) {
    struct stat status = {};
    if (::stat(path.c_str(), &status) != 0) {
        set_error(error, errno);
        return false;
    }
    set_error(error, 0);
    if (info) *info = to_info(status);
    return true;
}

bool file_exists(const std::string& path) {
    FileInfo info;
    return get_file_info(path, &info) && info.is_regular;
}

bool directory_exists(const std::string& path) {
    FileInfo info;
    return get_file_info(path, &info) && info.is_directory;
}

bool create_directory(const std::string& path) {
    if (::mkdir(path.c_str(), 0700) == 0) return true;
    return errno == EEXIST && directory_exists(path);
}

bool create_directories(const std::string& path) {
    if (path.empty()) return false;
    for (std::size_t slash = path.find('/', 1); slash != std::string::npos;
         slash = path.find('/', slash + 1)) {
        const std::string parent = path.substr(0, slash);
        if (!directory_exists(parent) && !create_directory(parent)) return false;
    }
    return directory_exists(path) || create_directory(path);
}

std::FILE* open_file(const std::string& path, const char* mode) {
    return std::fopen(path.c_str(), mode);
}

bool read_file(const std::string& path, std::uint64_t max_size, std::string* contents, int* error) {
    contents->clear();
    // O_NONBLOCK: opening a FIFO must not wait for a writer.
    const int descriptor = open_retry(path.c_str(), O_RDONLY | O_NONBLOCK);
    if (descriptor < 0) {
        set_error(error, errno);
        return false;
    }
    struct stat status = {};
    int failure = 0;
    if (::fstat(descriptor, &status) != 0) {
        failure = errno;
    } else if (!S_ISREG(status.st_mode)) {
        failure = S_ISDIR(status.st_mode) ? EISDIR : EINVAL;
    } else if (static_cast<std::uint64_t>(status.st_size) > max_size ||
               static_cast<std::uint64_t>(status.st_size) >
                   std::numeric_limits<std::size_t>::max()) {
        failure = EFBIG;
    }
    if (!failure) {
        contents->resize(static_cast<std::size_t>(status.st_size));
        std::size_t offset = 0;
        while (offset < contents->size()) {
            const std::size_t chunk = std::min<std::size_t>(contents->size() - offset, 1u << 30);
            const ssize_t count = ::read(descriptor, &(*contents)[offset], chunk);
            if (count < 0 && errno == EINTR) continue;
            if (count <= 0) {
                failure = count < 0 ? errno : EIO; // shorter than it was
                break;
            }
            offset += static_cast<std::size_t>(count);
        }
    }
    ::close(descriptor);
    if (failure) contents->clear();
    set_error(error, failure);
    return failure == 0;
}

bool write_file_atomically(const std::string& path, std::string_view contents, int* error) {
    static std::atomic<std::uint32_t> sequence{0};
    struct stat existing = {};
    const mode_t mode = ::stat(path.c_str(), &existing) == 0 ? existing.st_mode & 0777 : 0600;
    // The temporary is made here and nowhere else: never written into a file or a link that is there
    // already under that name (some folders are writable by other programs).
    std::string temporary;
    int descriptor = -1;
    for (int attempt = 0; attempt < 100; ++attempt) {
        temporary = path + ".tmp." + std::to_string(::getpid()) + "." + std::to_string(sequence.fetch_add(1));
        descriptor = open_retry(temporary.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
        if (descriptor >= 0 || errno != EEXIST) break;
    }
    if (descriptor < 0) {
        set_error(error, errno);
        return false;
    }
    int failure = 0;
    if (::fchmod(descriptor, mode) != 0 || !write_all(descriptor, contents) ||
        !flush_to_disk(descriptor)) {
        failure = errno;
    }
    if (::close(descriptor) != 0 && !failure) failure = errno;
    if (!failure) atomic_replace(temporary, path, &failure);
    if (failure) ::unlink(temporary.c_str());
    set_error(error, failure);
    return failure == 0;
}

bool atomic_replace(const std::string& from, const std::string& to, int* error) {
    // rename() replaces a file whatever its permissions are; MoveFileExW refuses to replace a
    // read-only one, so a file made read-only stays as it is here too.
    if (::access(to.c_str(), W_OK) != 0 && errno != ENOENT) {
        set_error(error, errno);
        return false;
    }
    if (::rename(from.c_str(), to.c_str()) != 0) {
        set_error(error, errno);
        return false;
    }
    sync_parent_directory(to);
    set_error(error, 0);
    return true;
}

namespace {
std::atomic<bool> rename_exclusive_unsupported{false};
}  // namespace

void set_rename_exclusive_unsupported_for_testing(bool unsupported) {
    rename_exclusive_unsupported = unsupported;
}

bool rename_exclusive(const std::string& from, const std::string& to, int* error) {
    int result = -1;
    if (rename_exclusive_unsupported) {
        errno = ENOTSUP;
    } else {
        result = ::renamex_np(from.c_str(), to.c_str(), RENAME_EXCL);
    }
    if (result != 0 && (errno == ENOTSUP || errno == EINVAL)) {
        // The volume has no exclusive rename: look first.
        struct stat status = {};
        if (::lstat(to.c_str(), &status) == 0) {
            errno = EEXIST;
        } else if (errno == ENOENT) {
            result = ::rename(from.c_str(), to.c_str());
        }
    }
    set_error(error, result == 0 ? 0 : errno);
    return result == 0;
}

bool append_file(const std::string& path, std::string_view contents, int* error) {
    const int descriptor = open_retry(path.c_str(), O_WRONLY | O_APPEND | O_CREAT, 0600);
    if (descriptor < 0) {
        set_error(error, errno);
        return false;
    }
    int failure = write_all(descriptor, contents) ? 0 : errno;
    if (::close(descriptor) != 0 && !failure) failure = errno;
    set_error(error, failure);
    return failure == 0;
}

bool set_modification_time(const std::string& path, std::int64_t modified_ns) {
    struct timespec times[2];
    times[0].tv_sec = 0;
    times[0].tv_nsec = UTIME_OMIT; // the access time stays
    times[1].tv_sec = static_cast<time_t>(modified_ns / 1000000000);
    times[1].tv_nsec = static_cast<long>(modified_ns % 1000000000);
    if (times[1].tv_nsec < 0) {
        --times[1].tv_sec;
        times[1].tv_nsec += 1000000000;
    }
    return ::utimensat(AT_FDCWD, path.c_str(), times, 0) == 0;
}

bool list_directory(const std::string& path, std::vector<DirectoryEntry>* entries, int* error) {
    entries->clear();
    DIR* directory = ::opendir(path.c_str());
    if (!directory) {
        set_error(error, errno);
        return false;
    }
    int failure = 0;
    while (true) {
        errno = 0;
        const dirent* item = ::readdir(directory);
        if (!item) {
            failure = errno;
            break;
        }
        if (std::strcmp(item->d_name, ".") == 0 || std::strcmp(item->d_name, "..") == 0) continue;
        // A broken link, or removed since: listed as neither file nor directory.
        struct stat status = {};
        DirectoryEntry entry;
        entry.name = item->d_name;
        if (::fstatat(::dirfd(directory), item->d_name, &status, 0) == 0) {
            entry.info = to_info(status);
        }
        entries->push_back(std::move(entry));
    }
    ::closedir(directory);
    std::sort(entries->begin(), entries->end(),
              [](const DirectoryEntry& a, const DirectoryEntry& b) { return a.name < b.name; });
    if (failure) entries->clear();
    set_error(error, failure);
    return failure == 0;
}

std::string error_text(int error_number) {
    char buffer[256] = {};
    if (::strerror_r(error_number, buffer, sizeof(buffer)) != 0 && buffer[0] == '\0') {
        std::strcpy(buffer, "Error");
    }
    return std::string(buffer) + " (" + std::to_string(error_number) + ")";
}

bool FileLock::try_lock(const std::string& path, int* error) {
    unlock();
    const int descriptor = open_retry(path.c_str(), O_RDWR | O_CREAT, 0600);
    if (descriptor < 0) {
        set_error(error, errno);
        return false;
    }
    if (::flock(descriptor, LOCK_EX | LOCK_NB) != 0) {
        set_error(error, errno);
        ::close(descriptor);
        return false;
    }
    descriptor_ = descriptor;
    set_error(error, 0);
    return true;
}

bool FileLock::lock(const std::string& path, std::uint32_t timeout_ms, int* error) {
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(timeout_ms);
    while (true) {
        int failure = 0;
        if (try_lock(path, &failure)) {
            set_error(error, 0);
            return true;
        }
        if (failure != EWOULDBLOCK || std::chrono::steady_clock::now() >= deadline) {
            set_error(error, failure);
            return false;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
    }
}

void FileLock::unlock() {
    if (descriptor_ >= 0) {
        ::close(descriptor_); // releases the lock
        descriptor_ = -1;
    }
}

bool map_file_read_only(const std::string& path, MappedRegion* region) {
    *region = MappedRegion{};
    const int descriptor = open_retry(path.c_str(), O_RDONLY | O_NONBLOCK);
    if (descriptor < 0) return false;
    struct stat status = {};
    if (::fstat(descriptor, &status) != 0 || !S_ISREG(status.st_mode) || status.st_size <= 0 ||
        static_cast<std::uint64_t>(status.st_size) > std::numeric_limits<std::size_t>::max()) {
        ::close(descriptor);
        return false;
    }
    const auto size = static_cast<std::size_t>(status.st_size);
    void* data = ::mmap(nullptr, size, PROT_READ, MAP_SHARED, descriptor, 0);
    ::close(descriptor); // the mapping keeps the file
    if (data == MAP_FAILED) return false;
    ::madvise(data, size, MADV_WILLNEED); // best effort
    region->data = data;
    region->size = size;
    return true;
}

void unmap_file(MappedRegion* region) {
    if (region->data) ::munmap(const_cast<void*>(region->data), region->size);
    *region = MappedRegion{};
}

} // namespace platform
} // namespace zhiyi
