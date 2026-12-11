// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// macOS: the file operations the skin manager (skin_manage.cc) and zhiyi-skin do with Win32 calls
// on Windows, with the same wide-string paths so that their logic is one. A skin folder or zip is
// somebody else's: nothing here writes through a link, a copy never writes over anything and keeps
// the file's quarantine mark.
#ifndef CXXIME_SKIN_FILES_MAC_H_
#define CXXIME_SKIN_FILES_MAC_H_

#include <cstdint>
#include <string>
#include <vector>

namespace cxxime {
namespace skin_files {

std::wstring to_wide(const std::string& text);
std::string to_utf8(const std::wstring& text);
bool valid_utf8(const std::string& text);

// Absolute, "." and ".." taken out of the text, no trailing '/' (except "/"). Empty for "".
std::wstring full_path(const std::wstring& path);
std::wstring file_name(const std::wstring& path);
std::wstring parent_of(const std::wstring& path);

bool exists(const std::wstring& path);        // anything there, a dangling link too
bool is_directory(const std::wstring& path);  // through a link, as Windows sees a junction
bool is_file(const std::wstring& path);       // a regular file, through a link
bool is_link(const std::wstring& path);

// Creates `folder` and its missing parents.
bool make_folders(const std::wstring& folder);
// Creates `folder` itself (its parent is there): false when something is there already.
bool make_new_folder(const std::wstring& folder);

struct Entry {
    std::wstring name;
    bool directory = false;  // a link is neither
    bool link = false;
    bool regular = false;
    std::uint64_t size = 0;
    std::int64_t born = 0;  // seconds since 1970: the later of birth and last write
};
// The entries without "." and "..", sorted by name; links are not looked through. False when
// the folder cannot be read.
bool list(const std::wstring& folder, std::vector<Entry>* entries);

// The name `path` has in its folder, in the case it was written in (the volume usually does not
// tell cases apart); empty when it does not exist.
std::wstring name_on_disk(const std::wstring& path);

// The whole regular file (its last part not a link), at most `limit` bytes.
bool read_file(const std::wstring& path, std::uint64_t limit, std::string* bytes);

// Copies the regular file `relative` ('/' separated, no ".." parts) below the folder `from_root` to
// the same place below `to_root`, creating folders. No link on the way below either root, at most
// `limit` bytes; com.apple.quarantine goes with it. Without `replace` nothing may be at the target;
// with it the copy is written beside the target and renamed over it (a link there is replaced, not
// written through). A failed copy leaves the target as it was.
bool copy_file_beneath(const std::wstring& from_root, const std::wstring& to_root,
                       const std::wstring& relative, std::uint64_t limit, bool replace = false);

// A folder this code made itself (staging) with everything in it; links are removed, never
// followed.
void remove_tree(const std::wstring& folder);
// rmdir: only when empty.
bool remove_empty_folder(const std::wstring& folder);
// rename(2) that never replaces anything.
bool move_entry(const std::wstring& from, const std::wstring& to);

}  // namespace skin_files
}  // namespace cxxime

#endif  // CXXIME_SKIN_FILES_MAC_H_
