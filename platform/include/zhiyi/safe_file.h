// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Files in folders that another program may write to (a model plugin's folders): no symbolic link
// is followed on the way or at the end, and nothing waits on a pipe put where a file is expected.
// By UTF-8 path; folders held open are file descriptors.
#ifndef ZHIYI_SAFE_FILE_H_
#define ZHIYI_SAFE_FILE_H_

#include <cstddef>
#include <string>

namespace zhiyi {
namespace platform {

// The folder `relative` ('/' between the parts, no "." or "..") below the open folder `base`, one
// part at a time without following a link; with `create`, missing parts are made (0700). An empty
// `relative` is `base` again. -1 (errno) on failure; the caller closes.
int open_folder_beneath(int base, const std::string& relative, bool create);
// `path` itself must be a folder and not a link (links above it are followed). -1 on failure.
int open_folder(const std::string& path);
// A regular file below `base` (parts as above), for reading. -1 on failure (errno EINVAL for
// anything that is not a regular file).
int open_file_beneath(int base, const std::string& relative);
// The whole regular file at `path` (its last part not a link), at most `limit` bytes.
bool read_regular_file(const std::string& path, std::size_t limit, std::string* contents);
// Removes `name` in the open folder `base`: a file or link itself, a folder with all in it. Links
// are removed, never followed. True when nothing is left of it (also when there was nothing).
bool remove_beneath(int base, const std::string& name);

}  // namespace platform
}  // namespace zhiyi

#endif  // ZHIYI_SAFE_FILE_H_
