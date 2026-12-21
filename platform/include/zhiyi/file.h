// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Files by UTF-8 path. Failures that a caller may want to tell apart are reported as an errno
// value in `*error` (0 on success); error_text() turns it into a message.
#ifndef ZHIYI_FILE_H_
#define ZHIYI_FILE_H_

#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <string>
#include <string_view>
#include <vector>

namespace zhiyi {
namespace platform {

struct FileInfo {
    std::uint64_t size = 0;
    std::int64_t modified_ns = 0; // since the Unix epoch (unix_time_ns() in system.h)
    bool is_directory = false;
    bool is_regular = false;
    // Which file it is, not what it holds: a rename-replace gives the path a new inode even when
    // the size and the modification time are the same. 0 when unknown.
    std::uint64_t device = 0;
    std::uint64_t inode = 0;
};

// Follows symbolic links. False when there is nothing at `path`.
bool get_file_info(const std::string& path, FileInfo* info, int* error = nullptr);
bool file_exists(const std::string& path); // a regular file
bool directory_exists(const std::string& path);

// True when the directory is there afterwards. New directories are private (0700).
bool create_directory(const std::string& path);
bool create_directories(const std::string& path); // with the missing parents

// std::fopen; nullptr on failure.
std::FILE* open_file(const std::string& path, const char* mode);

// The whole file. EFBIG when it is larger than `max_size`; ENOENT / ENOTDIR when it is missing.
bool read_file(const std::string& path, std::uint64_t max_size, std::string* contents,
               int* error = nullptr);

// Writes a temporary file beside `path`, flushes it to the disk (F_FULLFSYNC) and renames it over
// `path` (atomic_replace): a reader sees the old or the new contents, never a part. A replaced file
// keeps its permissions; a new one is private (0600).
bool write_file_atomically(const std::string& path, std::string_view contents,
                           int* error = nullptr);

// MoveFileExW(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH): rename over `to` (same volume)
// and flush the directory. Both files may be open or mapped. As on Windows, a read-only `to` is not
// replaced (EACCES).
bool atomic_replace(const std::string& from, const std::string& to, int* error = nullptr);

// rename() that never replaces what is at `to`, not even an empty folder or a name that differs
// only in case on a volume that ignores case (renamex_np RENAME_EXCL; EEXIST). A volume without
// the exclusive rename (exFAT, SMB and other network volumes answer ENOTSUP or EINVAL) gets a look
// first (lstat) and a plain rename when nothing is there: another program could still put
// something there between the two.
bool rename_exclusive(const std::string& from, const std::string& to, int* error = nullptr);

// Tests only: rename_exclusive takes the volume for one without the exclusive rename.
void set_rename_exclusive_unsupported_for_testing(bool unsupported);

// Appends with one write (O_APPEND), creating the file.
bool append_file(const std::string& path, std::string_view contents, int* error = nullptr);

bool set_modification_time(const std::string& path, std::int64_t modified_ns);

struct DirectoryEntry {
    std::string name; // no directory part
    FileInfo info;
};

// The entries of a directory without "." and "..", sorted by name bytes.
bool list_directory(const std::string& path, std::vector<DirectoryEntry>* entries,
                    int* error = nullptr);

// "Permission denied (13)".
std::string error_text(int error_number);

// An exclusive lock on a lock file (flock), for what a named mutex or an exclusively opened file
// does on Windows. Held by one FileLock at a time, across processes and within one; not
// recursive. Released by unlock(), the destructor, or the end of the process.
class FileLock {
public:
    FileLock() = default;
    ~FileLock() { unlock(); }
    FileLock(const FileLock&) = delete;
    FileLock& operator=(const FileLock&) = delete;

    // False with EWOULDBLOCK in *error when someone else holds it.
    bool try_lock(const std::string& path, int* error = nullptr);
    // Retries for up to `timeout_ms`.
    bool lock(const std::string& path, std::uint32_t timeout_ms, int* error = nullptr);
    void unlock();
    bool locked() const { return descriptor_ >= 0; }

private:
    int descriptor_ = -1;
};

// A read-only mapping of a whole file. The file may be renamed or replaced while mapped; it must
// not be truncated or rewritten in place. The mapping holds the inode (the descriptor is closed
// after mmap): a rename over the path, or an unlink, leaves the mapped contents alone; shortening
// that same inode makes the next read of a page past the new end raise SIGBUS. So EVERY writer of
// a file that a process may have mapped (dictionaries, indexes, data bundles; an installer, an
// updater, a tool) must write a temporary file and rename it over the path (write_file_atomically,
// atomic_replace), and never open the existing file with O_TRUNC or copy over it (cp does).
struct MappedRegion {
    const void* data = nullptr;
    std::size_t size = 0;
};

// Maps the file and asks the system to read its pages in. False (and no mapping) on any failure,
// an empty file included.
bool map_file_read_only(const std::string& path, MappedRegion* region);
void unmap_file(MappedRegion* region); // no-op when nothing is mapped

} // namespace platform
} // namespace zhiyi

#endif // ZHIYI_FILE_H_
