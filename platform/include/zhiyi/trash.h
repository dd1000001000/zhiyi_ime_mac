// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Moving a file or folder to the user's Trash (what the Recycle Bin is on Windows). Never deletes
// anything for good: where the system cannot put it into a Trash, nothing happens.
#ifndef ZHIYI_TRASH_H_
#define ZHIYI_TRASH_H_

#include <string>

namespace zhiyi {
namespace platform {

// `path` (UTF-8) is an existing file or folder named by an absolute path; "/", a folder at the top
// of the file system and the home folder are refused. A link is moved itself, not what it points
// at. False when nothing was moved.
bool move_to_trash(const std::string& path);

}  // namespace platform
}  // namespace zhiyi

#endif  // ZHIYI_TRASH_H_
