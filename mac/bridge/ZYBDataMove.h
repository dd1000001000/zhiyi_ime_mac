// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Moving the user data folder of the input method (mac/bridge/README.md; the Windows
// settings program's settings/editor_data_folder.cc and settings/data_move.cc, rewritten for the
// macOS process model: here the input method itself moves its data, asked over the control
// channel, because the settings program cannot stop the engine of another process).
//
// Layout. The data of a channel is in <home>/Library/Application Support/<name>/ (name: the
// ZhiyiAppSupportDir of the Info.plist, "ZhiyiDev" or "ZhiyiIME"), or, after a move, in
// <chosen folder>/<name>/. The choice is a preference of the channel (the pointer): key
// "UserDataFolder.<name>" in the preference domain of the input method's bundle identifier
// (platform::read_preference: a file under ZHIYI_HOME/Library/Preferences/ in tests), so the dev
// and the release builds never share data and never share the pointer. A process without a bundle
// identifier (the tests) uses platform::kPreferencesDomain; the key still names the channel.
//
// Only what is Zhiyi's (cxxime/data_files.h: the entries of the folder and of its local/) is
// measured, copied, replaced and deleted. Anything else in the old or the new folder is the user's
// own and stays where it is; the old folder itself goes only when nothing else is in it.
//
// The pointer is read by +[ZYBService defaultUserDataDirectoryNamed:] only: a pointed folder that
// is missing or cannot be written is logged and the default is used (typing never depends on it).
//
// Threads: everything here is safe from any thread; the status is behind a lock. The copy and the
// deletion run on the service's move queue (ZYBService.mm), never on the main thread.
#ifndef ZHIYI_BRIDGE_DATA_MOVE_H_
#define ZHIYI_BRIDGE_DATA_MOVE_H_

#include <atomic>
#include <cstdint>
#include <functional>
#include <map>
#include <string>
#include <vector>

namespace zyb {
namespace datamove {

// ---- The pointer ----

// The default data folder of `name`: <home>/Library/Application Support/<name>/ (home:
// ZHIYI_HOME, else $HOME, else the account's). Empty for an empty name or no home.
std::string default_dir(const std::string& name);
std::string pointer_domain();
std::string pointer_key(const std::string& name);
// The folder the pointer names (with a trailing '/'), empty when there is none.
std::string read_pointer(const std::string& name);
// Writes the pointer; an empty `dir` removes it. False when it could not be saved.
bool write_pointer(const std::string& name, const std::string& dir);

struct Resolved {
    std::string dir;      // the folder to use, with a trailing '/'
    std::string pointed;  // what the pointer names (empty: none)
    bool fell_back = false;  // a pointer exists but its folder cannot be used: `dir` is the default
};
// What +defaultUserDataDirectoryNamed: returns: the pointed folder when it is a folder that can
// be written, else the default (a fallback is logged).
Resolved resolve(const std::string& name);

// The service learns the name of the channel from the folder it is started with: a folder that
// resolve() gave for `name` (the pointed one or the default) is the data of that channel, and can
// be moved. Any other folder (the self-tests' scratch folders) cannot.
void remember(const std::string& dir, const std::string& name);
std::string name_for(const std::string& dir);

// ---- Paths ----

std::string with_slash(std::string path);
// realpath() of an existing path, with a trailing '/'; empty when it does not exist.
std::string real_dir(const std::string& path);
// `inner` is `outer` or inside it (both with a trailing '/'): case-insensitive, Unicode
// normalized (APFS and HFS+ volumes are normally both).
bool within(const std::string& inner, const std::string& outer);

// ---- Checking a target ----

enum class Mode { kNone, kCopy, kUseExisting, kReplace };
Mode mode_from(const std::string& text);  // "copy", "use_existing", "replace"; else kNone
const char* mode_name(Mode mode);

struct Context {
    std::string name;      // the channel's support folder name; empty: the data cannot be moved
    std::string current;   // the folder in use (trailing '/')
    std::string data_dir;  // the read-only data of the app (trailing '/')
    std::string bundle;    // the app bundle (trailing '/'), may be empty
};

// Errors (the "error" of the answers; DataFolder.swift maps them to texts):
//   not_movable        the service was not started on its channel's folder
//   not_a_folder       the chosen folder does not exist or is not a folder
//   inside_current     the target is inside the data in use
//   contains_current   the data in use is inside the target
//   inside_app         inside the app bundle or its data
//   inside_other_data  inside other Zhiyi data (the other channel's folder, wherever it is: a
//                      folder above the target holds Zhiyi data), or in ~/Library/Application
//                      Support/ other than the channel's own <name>/ there (other apps' folders)
//   system_folder      /System, /Library, /usr, /bin, /sbin, /private/etc, /private/var, /cores,
//                      /dev, /Applications
//   caches_folder      ~/Library/Caches
//   protected_folder   ~/Desktop, ~/Documents, ~/Downloads, iCloud Drive (~/Library/Mobile
//                      Documents), ~/Library/CloudStorage, ~/Library/Containers, ~/Library/Group
//                      Containers, ~/.Trash: the background input method would meet privacy
//                      prompts there (TCC) or the folder belongs to something else
//   temporary_folder   /private/tmp (emptied by the system)
//   removable_volume   a removable or ejectable volume (a USB disk, an SD card, a disk image)
//   network_volume     not a local file system
//   target_not_folder  <chosen>/<name> exists and is not a folder
//   target_not_empty   <chosen>/<name> holds a copy that did not finish, or something that is not
//                      Zhiyi's under a name the data needs (a file "skins"), or, when the data has a
//                      link "local", a file of the user's in its folder local/; other files of the
//                      user's there are no obstacle
//   linked_data        a link in the data leads into the target, or (use_existing) one in the data
//                      there leads into the folder in use: deleting one would take the other along
//   not_writable       a file cannot be made in <chosen>/<name>
//   no_space           the volume has less than the size of the data + 64 MB free
//   needs_mode         Zhiyi data is there already: say use_existing or replace (move only)
//   no_existing_data   use_existing, but there is no Zhiyi data there (move only)
//   busy               a move is under way
//   bad_request        the request is not understood
struct Check {
    bool ok = false;
    std::string error;
    std::string target;      // <chosen>/<name>/ (realpath of the chosen folder), when known
    bool same = false;       // the target is the folder in use
    bool existing = false;   // Zhiyi data is there already
    bool to_default = false;
    std::uint64_t size = 0;    // bytes of the data in use
    std::uint64_t free = 0;    // free bytes of the target's volume
    std::uint64_t needed = 0;  // size + 64 MB (0 for use_existing)
};
constexpr std::uint64_t kSpareBytes = 64ull * 1024 * 1024;

// `chosen` empty with `to_default`: the default folder of the channel. Writes nothing that stays
// (the write probe and a folder it had to make are removed again).
Check check(const Context& context, const std::string& chosen, bool to_default, Mode mode);

// Something the input method keeps in `dir` (default.json, the learning files, input_state.json,
// and since 1.9.0 the Traditional and 粵拼 dictionary files and profile_stats.json),
// and no ".zhiyi-incomplete" (a copy into it that did not finish).
bool has_zhiyi_data(const std::string& dir);
// Bytes of the regular files of the Zhiyi data in `dir` (links are not followed).
std::uint64_t data_size(const std::string& dir);

// ---- Moving ----

struct Plan {
    std::uint64_t id = 0;
    Mode mode = Mode::kCopy;
    std::string from;     // trailing '/'
    std::string to;       // trailing '/'
    bool to_default = false;
    std::string name;
};

struct CopiedFile {
    std::int64_t size = 0;
    std::int64_t changed = 0;  // modification time: seconds, and
    std::int64_t changed_ns = 0;
    bool operator==(const CopiedFile& other) const {
        return size == other.size && changed == other.changed && changed_ns == other.changed_ns;
    }
};
using CopiedFiles = std::map<std::string, CopiedFile>;  // by the path relative to the data folder

// What a copy did, so that it can be undone. Filled by copy_data. Relative paths are in plan.to.
struct Undo {
    bool made_to = false;              // plan.to was made
    std::string made_local;            // plan.to's local/, when it was made
    std::string marker;                // the ".zhiyi-incomplete" that was written
    std::vector<std::string> created;  // other paths made, in order
    std::string aside;                 // where replaced data was put, a folder next to plan.to
    std::vector<std::string> aside_folders;  // made in it, in order
    std::vector<std::string> moved;    // relative paths moved from plan.to into it, in order
    bool started = false;              // `kept` is known: the copy itself began
    std::vector<std::string> kept;     // Zhiyi's entries that were at plan.to and stayed (relative)
    CopiedFiles copied;                // every regular file copied, as it was
};

// Copies the Zhiyi data of plan.from into plan.to (kCopy, kReplace; kUseExisting copies nothing),
// every file written, flushed to the disk and compared by size. A ".zhiyi-incomplete" file is in
// plan.to from before the first file until the copy is complete (a process that ends in the middle
// leaves a folder that is not taken for Zhiyi data). kReplace first moves the Zhiyi data at plan.to
// aside (renames into a folder next to it); kCopy does that only with what is in the way of a file.
// On failure `*error` is set and undo_copy must be called.
// `cancel`: checked between files and blocks. `copied`: bytes so far.
bool copy_data(const Plan& plan, Undo* undo, std::string* error, const std::atomic<bool>* cancel,
               std::atomic<std::uint64_t>* copied);
// Removes what the copy made (and what an engine that did not start wrote there) and puts the
// replaced data back. The user's own files there are not touched.
void undo_copy(const Plan& plan, const Undo& undo);
// After the switch: the data that was replaced (if any) is deleted.
std::uint64_t drop_aside(const Undo& undo);
// Deletes `dir` and everything in it; how many files could not be deleted.
std::uint64_t remove_tree(const std::string& dir);

struct Removed {
    std::uint64_t left = 0;          // files of Zhiyi's that could not be or were not deleted
    std::vector<std::string> other;  // the folders (`dir`, its local/) that hold something not Zhiyi's
};
// Deletes the Zhiyi data in `dir`, first in its local/, and each of the two folders when nothing
// else is in it (Finder's .DS_Store and ._* files do not count). `copied`: only files that are as
// they were copied go; one written since stays and counts as left (logs/ goes in any case).
Removed remove_data(const std::string& dir, const CopiedFiles* copied = nullptr);

// ---- The status of the last move (process-wide: the service restarts its core) ----

struct Status {
    std::uint64_t id = 0;         // 0: no move in this process
    std::string state = "none";   // none scheduled stopping copying starting deleting_old done failed
    std::string mode;
    std::string from;
    std::string to;
    std::string error;
    std::uint64_t total_bytes = 0;
    std::uint64_t copied_bytes = 0;
    std::uint64_t left = 0;       // old files that could not be deleted
    std::vector<std::string> other;  // old folders where something not Zhiyi's stays (trailing '/')
};
Status status();
// A new move: its id, state "scheduled"; 0 when one is under way (busy).
std::uint64_t begin_status(const Plan& plan);
void update_status(const std::function<void(Status&)>& change);
bool move_active();

// ---- Tests only ----

struct TestHooks {
    // "local", "removable" or "network" for a folder (instead of asking the system).
    std::function<std::string(const std::string& folder)> volume_kind;
    // The free bytes of every volume (< 0: ask the system).
    std::int64_t free_bytes = -1;
    // /private/tmp is refused unless this is set (the tests' folders are there).
    bool allow_private_tmp = false;
    // The copy fails (EIO) before the file after this many (< 0: never).
    int fail_after_files = -1;
    // The pointer cannot be written (the switch fails).
    bool fail_pointer_write = false;
    // Called at each step of a move: "stopped" (main thread, the old core is down), "copy_file"
    // (move queue, before each file), "copied", "started" (main thread, the new core runs),
    // "deleted" (move queue).
    std::function<void(const char* step)> step;
};
void set_test_hooks(const TestHooks& hooks);
TestHooks test_hooks();

}  // namespace datamove
}  // namespace zyb

#endif  // ZHIYI_BRIDGE_DATA_MOVE_H_
