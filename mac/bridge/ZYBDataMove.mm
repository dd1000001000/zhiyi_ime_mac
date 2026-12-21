// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Moving the user data folder (ZYBDataMove.h): the pointer, the checks of a target, the copy and
// its undo, the deletion of the old folder, the status of the last move, and the control
// request kDataFolderRequest of zyb::Core. The order of a move (stop, copy, switch, start,
// delete) is ZYBService.mm's (-runDataMove:...), because only the service can stop and start
// its core.
//
// Written after settings/data_move.cc and settings/editor_data_folder.cc of the Windows
// settings program (copy and compare sizes, switch, delete counting what is left; remove a partial
// copy on failure; refuse a target inside the data, the data inside the target, the program, the
// system; a write probe; data already there: use it or replace it; free space >= size + 64 MB).
// Different from Windows: the files are flushed to the disk before the switch; "replace" moves
// the data that was there aside first (and back on failure) instead of copying over it; the
// new folder is started before the old one is deleted (a folder that does not start is switched
// back); privacy-protected, removable, network and temporary places are refused.
#import "ZYBInternal.h"

#import <Foundation/Foundation.h>

#include <dirent.h>
#include <fcntl.h>
#include <sys/mount.h>
#include <sys/param.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

#include <cerrno>
#include <cstdlib>
#include <map>
#include <mutex>
#include <vector>

#include <json.hpp>

#include <zhiyi/file.h>
#include <zhiyi/paths.h>

namespace zyb {
namespace datamove {

namespace {

// In a target while a copy into it runs: a copy that never finished (the process ended in the
// middle) is not Zhiyi data (has_zhiyi_data), so it is never used as such.
constexpr char kIncompleteMarker[] = ".zhiyi-incomplete";

std::mutex g_mutex;  // everything below
Status g_status;
std::uint64_t g_last_id = 0;
std::map<std::string, std::string> g_names;  // folder -> channel name
TestHooks g_hooks;

std::string without_slash(std::string path) {
    while (path.size() > 1 && path.back() == '/') path.pop_back();
    return path;
}

std::string parent_of(const std::string& dir) {
    const std::string path = without_slash(dir);
    const std::size_t slash = path.find_last_of('/');
    if (slash == std::string::npos) return std::string();
    return slash == 0 ? std::string("/") : path.substr(0, slash + 1);
}

std::string base_name(const std::string& dir) {
    const std::string path = without_slash(dir);
    const std::size_t slash = path.find_last_of('/');
    return slash == std::string::npos ? path : path.substr(slash + 1);
}

// Case and Unicode normalization of a path for comparing (APFS and HFS+ are case-insensitive and
// normalization-insensitive by default).
std::string folded(const std::string& path) {
    NSString* text = [NSString stringWithUTF8String:path.c_str()];
    if (!text) return path;
    text = [[text precomposedStringWithCanonicalMapping] lowercaseString];
    return text.UTF8String ?: path;
}

bool is_dir(const std::string& path) {
    struct stat info;
    return lstat(without_slash(path).c_str(), &info) == 0 && S_ISDIR(info.st_mode);
}

bool is_active(const std::string& state) {
    return state == "scheduled" || state == "stopping" || state == "copying" ||
           state == "starting" || state == "deleting_old";
}

// The system's word on the volume of `folder`: "network" (not MNT_LOCAL), "removable" (removable,
// ejectable or not internal: a USB or Thunderbolt disk, an SD card, a disk image) or "local".
std::string system_volume_kind(const std::string& folder) {
    struct statfs info;
    if (statfs(without_slash(folder).c_str(), &info) == 0 && (info.f_flags & MNT_LOCAL) == 0) {
        return "network";
    }
    NSURL* url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:folder.c_str()] isDirectory:YES];
    NSNumber* removable = nil;
    NSNumber* ejectable = nil;
    NSNumber* internal = nil;
    [url getResourceValue:&removable forKey:NSURLVolumeIsRemovableKey error:nil];
    [url getResourceValue:&ejectable forKey:NSURLVolumeIsEjectableKey error:nil];
    [url getResourceValue:&internal forKey:NSURLVolumeIsInternalKey error:nil];
    if (removable.boolValue || ejectable.boolValue || (internal && !internal.boolValue)) {
        return "removable";
    }
    return "local";
}

std::uint64_t free_bytes_of(const std::string& folder) {
    {
        std::lock_guard<std::mutex> lock(g_mutex);
        if (g_hooks.free_bytes >= 0) return static_cast<std::uint64_t>(g_hooks.free_bytes);
    }
    struct statfs info;
    if (statfs(without_slash(folder).c_str(), &info) != 0) return 0;
    return static_cast<std::uint64_t>(info.f_bavail) * static_cast<std::uint64_t>(info.f_bsize);
}

void step_hook(const char* step) {
    std::function<void(const char*)> hook;
    {
        std::lock_guard<std::mutex> lock(g_mutex);
        hook = g_hooks.step;
    }
    if (hook) hook(step);
}

// The entries of `dir` other than Finder's .DS_Store.
std::vector<std::string> entries_of(const std::string& dir) {
    std::vector<std::string> names;
    DIR* handle = opendir(without_slash(dir).c_str());
    if (!handle) return names;
    while (dirent* entry = readdir(handle)) {
        const std::string name = entry->d_name;
        if (name == "." || name == ".." || name == ".DS_Store") continue;
        names.push_back(name);
    }
    closedir(handle);
    return names;
}

// Copies one regular file: written, flushed to the disk, compared by size. `*created`: the
// destination exists (it was made by this call).
bool copy_file(const std::string& from, const std::string& to, mode_t mode, std::uint64_t* size,
               bool* created, const std::atomic<bool>* cancel) {
    *created = false;
    const int in = open(from.c_str(), O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (in < 0) return false;
    struct stat source;
    if (fstat(in, &source) != 0 || !S_ISREG(source.st_mode)) {
        close(in);
        return false;
    }
    const int out = open(to.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                         (mode & 0777) | S_IRUSR | S_IWUSR);
    if (out < 0) {
        close(in);
        return false;
    }
    *created = true;
    std::vector<char> buffer(1 << 20);
    std::uint64_t written = 0;
    bool ok = true;
    for (;;) {
        if (cancel && cancel->load(std::memory_order_acquire)) {
            ok = false;
            break;
        }
        const ssize_t got = read(in, buffer.data(), buffer.size());
        if (got < 0 && errno == EINTR) continue;
        if (got < 0) {
            ok = false;
            break;
        }
        if (got == 0) break;
        ssize_t done = 0;
        while (done < got) {
            const ssize_t put = write(out, buffer.data() + done, static_cast<size_t>(got - done));
            if (put < 0 && errno == EINTR) continue;
            if (put <= 0) {
                ok = false;
                break;
            }
            done += put;
        }
        if (!ok) break;
        written += static_cast<std::uint64_t>(got);
    }
    // The mark of a download stays with its file: without it a plugin program that macOS would
    // check before running would pass for one made here (server/src/plugin_program_mac.cc).
    char quarantine[4096];
    const ssize_t marked = ok ? fgetxattr(in, "com.apple.quarantine", quarantine, sizeof(quarantine), 0, 0) : 0;
    if (marked > 0 && fsetxattr(out, "com.apple.quarantine", quarantine, static_cast<size_t>(marked), 0, 0) != 0) {
        ok = false;
    }
    struct stat copied;
    ok = ok && fsync(out) == 0 && fstat(out, &copied) == 0 &&
         static_cast<std::uint64_t>(copied.st_size) == written &&
         written == static_cast<std::uint64_t>(source.st_size);
    if (close(out) != 0) ok = false;
    close(in);
    *size = written;
    return ok;
}

nlohmann::json status_json(const Status& status) {
    return {{"id", status.id},         {"state", status.state},
            {"mode", status.mode},     {"from", status.from},
            {"to", status.to},         {"error", status.error},
            {"total_bytes", status.total_bytes}, {"copied_bytes", status.copied_bytes},
            {"left", status.left}};
}

}  // namespace

// ---- The pointer ----

std::string with_slash(std::string path) {
    if (!path.empty() && path.back() != '/') path += '/';
    return path;
}

std::string default_dir(const std::string& name) {
    if (name.empty() || name.find('/') != std::string::npos) return std::string();
    const std::string home = zhiyi::platform::home_directory();
    if (home.empty() || home == "/") return std::string();
    return home + "Library/Application Support/" + name + "/";
}

std::string pointer_domain() {
    NSString* identifier = [[NSBundle mainBundle] bundleIdentifier];
    if (identifier.length > 0) return identifier.UTF8String;
    return zhiyi::platform::kPreferencesDomain;
}

std::string pointer_key(const std::string& name) { return "UserDataFolder." + name; }

std::string read_pointer(const std::string& name) {
    if (name.empty()) return std::string();
    std::string value;
    if (!zhiyi::platform::read_preference(pointer_domain(), pointer_key(name), &value)) {
        return std::string();
    }
    return value.empty() || value[0] != '/' ? std::string() : with_slash(value);
}

bool write_pointer(const std::string& name, const std::string& dir) {
    if (name.empty()) return false;
    {
        std::lock_guard<std::mutex> lock(g_mutex);
        if (g_hooks.fail_pointer_write) return false;
    }
    return zhiyi::platform::write_preference(pointer_domain(), pointer_key(name),
                                             dir.empty() ? std::string() : with_slash(dir));
}

Resolved resolve(const std::string& name) {
    Resolved resolved;
    const std::string fallback = default_dir(name);
    resolved.dir = fallback;
    resolved.pointed = read_pointer(name);
    if (!resolved.pointed.empty()) {
        if (is_dir(resolved.pointed) && access(without_slash(resolved.pointed).c_str(), W_OK | X_OK) == 0) {
            resolved.dir = resolved.pointed;
        } else {
            // A removed disk, a folder deleted by hand: typing goes on with the default folder.
            resolved.fell_back = true;
            log_error("the chosen user data folder is missing or cannot be written; the default is used");
        }
    }
    if (!resolved.dir.empty()) remember(resolved.dir, name);
    return resolved;
}

void remember(const std::string& dir, const std::string& name) {
    std::lock_guard<std::mutex> lock(g_mutex);
    g_names[with_slash(dir)] = name;
}

std::string name_for(const std::string& dir) {
    std::lock_guard<std::mutex> lock(g_mutex);
    const auto found = g_names.find(with_slash(dir));
    return found == g_names.end() ? std::string() : found->second;
}

// ---- Paths ----

std::string real_dir(const std::string& path) {
    if (path.empty()) return std::string();
    char resolved[PATH_MAX] = {};
    if (!realpath(without_slash(path).c_str(), resolved)) return std::string();
    return with_slash(resolved);
}

bool within(const std::string& inner, const std::string& outer) {
    if (inner.empty() || outer.empty()) return false;
    const std::string a = folded(with_slash(inner));
    const std::string b = folded(with_slash(outer));
    return a.size() >= b.size() && a.compare(0, b.size(), b) == 0;
}

// ---- Checks ----

Mode mode_from(const std::string& text) {
    if (text == "copy") return Mode::kCopy;
    if (text == "use_existing") return Mode::kUseExisting;
    if (text == "replace") return Mode::kReplace;
    return Mode::kNone;
}

const char* mode_name(Mode mode) {
    switch (mode) {
    case Mode::kCopy: return "copy";
    case Mode::kUseExisting: return "use_existing";
    case Mode::kReplace: return "replace";
    case Mode::kNone: default: return "";
    }
}

bool has_zhiyi_data(const std::string& dir) {
    struct stat marker;
    if (lstat((with_slash(dir) + kIncompleteMarker).c_str(), &marker) == 0) return false;
    // 1.9.0 adds Traditional's and 粵拼's dictionaries (the user's words and what was learned)
    // and the profile's numbers (profile_stats.json): a folder with only those is data too.
    for (const char* name : {"default.json", "learning_pinyin.tsv", "user_pinyin.tsv",
                             "learning_english.json", "input_state.json", "user_pinyin_hant.tsv",
                             "learning_pinyin_hant.tsv", "user_jyutping.tsv", "learning_jyutping.tsv",
                             "user_wubi_hant.tsv", "learning_wubi_hant.tsv", "profile_stats.json"}) {
        struct stat info;
        if (lstat((with_slash(dir) + name).c_str(), &info) == 0) return true;
    }
    return false;
}

std::uint64_t data_size(const std::string& dir) {
    std::uint64_t total = 0;
    const std::string root = with_slash(dir);
    for (const std::string& name : entries_of(root)) {
        const std::string path = root + name;
        struct stat info;
        if (lstat(path.c_str(), &info) != 0) continue;
        if (S_ISDIR(info.st_mode)) {
            total += data_size(path);
        } else if (S_ISREG(info.st_mode)) {
            total += static_cast<std::uint64_t>(info.st_size);
        }
    }
    return total;
}

Check check(const Context& context, const std::string& chosen, bool to_default, Mode mode) {
    Check result;
    auto refuse = [&](const char* error) {
        result.ok = false;
        result.error = error;
        return result;
    };
    if (context.name.empty()) return refuse("not_movable");
    if (move_active()) return refuse("busy");
    const std::string current = real_dir(context.current).empty() ? with_slash(context.current)
                                                                   : real_dir(context.current);
    result.size = data_size(current);

    std::string folder;  // the folder that holds the target, resolved
    if (to_default) {
        const std::string fallback = default_dir(context.name);
        if (fallback.empty()) return refuse("not_a_folder");
        const std::string parent = parent_of(fallback);
        zhiyi::platform::create_directories(without_slash(parent));
        folder = real_dir(parent);
        result.to_default = true;
    } else {
        if (chosen.empty() || chosen[0] != '/') return refuse("bad_request");
        folder = real_dir(chosen);
        if (folder.empty() || !is_dir(folder)) return refuse("not_a_folder");
    }
    if (folder.empty()) return refuse("not_a_folder");
    const std::string target = folder + context.name + "/";
    result.target = target;

    if (within(target, current) && within(current, target)) {
        // The data is there already: only the pointer may change.
        result.same = true;
        result.ok = true;
        return result;
    }
    if (within(target, current)) return refuse("inside_current");
    if (within(current, target)) return refuse("contains_current");

    // The app: its bundle and the folder of its read-only data (inside the bundle in the app).
    if (!context.bundle.empty() && within(target, real_dir(context.bundle))) return refuse("inside_app");
    if (!context.data_dir.empty()) {
        std::string data = real_dir(context.data_dir);
        if (data.empty()) data = with_slash(context.data_dir);
        // <app>.app/Contents/Resources/data/ -> the whole <app>.app.
        const std::size_t app = folded(data).find(".app/");
        if (app != std::string::npos) data = data.substr(0, app + 5);
        if (within(target, data)) return refuse("inside_app");
    }
    // Inside other Zhiyi data (the other channel's, the dev build's in the release build's or the
    // reverse, wherever it was moved): a move or an uninstall of that one would take this along.
    for (std::string up = parent_of(target); !up.empty(); up = up == "/" ? std::string() : parent_of(up)) {
        if (has_zhiyi_data(up)) return refuse("inside_other_data");
    }
    if (folder == "/") return refuse("system_folder");
    for (const char* system : {"/System/", "/Library/", "/usr/", "/bin/", "/sbin/", "/private/etc/",
                               "/private/var/", "/cores/", "/dev/", "/Applications/"}) {
        if (within(target, system)) return refuse("system_folder");
    }
    const std::string home = real_dir(zhiyi::platform::home_directory());
    if (!home.empty()) {
        if (within(target, home + "Library/Caches/")) return refuse("caches_folder");
        for (const char* place : {"Desktop/", "Documents/", "Downloads/", "Library/Mobile Documents/",
                                  "Library/CloudStorage/", "Library/Containers/",
                                  "Library/Group Containers/", ".Trash/"}) {
            if (within(target, home + place)) return refuse("protected_folder");
        }
        // ~/Library/Application Support/ is the folders of the apps (the other channel's default
        // data among them): only its own <name>/ there, the default.
        const std::string support = home + "Library/Application Support/";
        if (within(target, support) && !(within(folder, support) && within(support, folder))) {
            return refuse("inside_other_data");
        }
    }
    TestHooks hooks = test_hooks();
    // The system empties the temporary folder. /tmp is a link to it: ask where it really is.
    if (!hooks.allow_private_tmp && within(target, real_dir("/tmp"))) return refuse("temporary_folder");
    const std::string kind = hooks.volume_kind ? hooks.volume_kind(folder) : system_volume_kind(folder);
    if (kind == "network") return refuse("network_volume");
    if (kind == "removable") return refuse("removable_volume");

    // What is at <chosen>/<name> now.
    struct stat info;
    bool made = false;
    if (lstat(without_slash(target).c_str(), &info) == 0) {
        if (!S_ISDIR(info.st_mode)) return refuse("target_not_folder");
        if (has_zhiyi_data(target)) {
            result.existing = true;
        } else if (!entries_of(target).empty()) {
            return refuse("target_not_empty");
        }
    } else {
        if (mkdir(without_slash(target).c_str(), 0700) != 0) return refuse("not_writable");
        made = true;
    }
    // Writable? A probe file, removed again (with the folder when this made it).
    const std::string probe = target + ".zhiyi-write-test-" + std::to_string(getpid());
    const int fd = open(probe.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    bool writable = fd >= 0;
    if (fd >= 0) {
        writable = write(fd, "z", 1) == 1;
        close(fd);
        unlink(probe.c_str());
    }
    if (made) rmdir(without_slash(target).c_str());
    if (!writable) return refuse("not_writable");

    result.free = free_bytes_of(folder);
    const bool copies = mode == Mode::kCopy || mode == Mode::kReplace ||
                        (mode == Mode::kNone && !result.existing);
    result.needed = mode == Mode::kUseExisting ? 0 : result.size + kSpareBytes;
    if (copies && result.free < result.size + kSpareBytes) return refuse("no_space");
    if (mode == Mode::kUseExisting && !result.existing) return refuse("no_existing_data");
    if ((mode == Mode::kCopy) && result.existing) return refuse("needs_mode");
    result.ok = true;
    return result;
}

// ---- Moving ----

bool copy_data(const Plan& plan, Undo* undo, std::string* error, const std::atomic<bool>* cancel,
               std::atomic<std::uint64_t>* copied) {
    *undo = Undo();
    if (plan.mode == Mode::kUseExisting) return true;
    const std::string to = without_slash(plan.to);
    auto fail = [&](const char* why) {
        *error = why;
        return false;
    };
    struct stat info;
    if (lstat(to.c_str(), &info) == 0) {
        if (!S_ISDIR(info.st_mode)) return fail("target_not_folder");
        if (plan.mode == Mode::kReplace && has_zhiyi_data(plan.to)) {
            // The data that is there goes aside (a rename in the same folder: same volume), so
            // that a failed copy can put it back and the new copy starts from an empty folder.
            const std::string parent = parent_of(plan.to);
            std::string aside;
            for (int n = 0; n < 1000; ++n) {
                aside = parent + "." + base_name(plan.to) + ".zhiyi-replaced" +
                        (n == 0 ? std::string() : "-" + std::to_string(n));
                struct stat taken;
                if (lstat(aside.c_str(), &taken) != 0) break;
            }
            if (rename(to.c_str(), aside.c_str()) != 0) return fail("not_writable");
            undo->aside = aside;
        } else {
            if (!entries_of(plan.to).empty()) return fail("target_not_empty");
            undo->to_existed = true;
        }
    }
    if (!undo->to_existed) {
        if (mkdir(to.c_str(), 0700) != 0) return fail("not_writable");
        undo->created.push_back(to);
    }
    // The marker first: until it is removed at the end, the folder is not Zhiyi data.
    const std::string marker = with_slash(plan.to) + kIncompleteMarker;
    {
        const int fd = open(marker.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (fd < 0) return fail("not_writable");
        undo->created.push_back(marker);
        const bool flushed = fsync(fd) == 0;
        close(fd);
        if (!flushed) return fail("copy_failed");
    }
    int files = 0;
    std::uint64_t total = 0;
    // Depth first, folders before their contents (so the undo removes them in reverse order).
    std::vector<std::string> pending = {""};
    while (!pending.empty()) {
        const std::string relative = pending.back();
        pending.pop_back();
        const std::string from_dir = with_slash(plan.from) + relative;
        for (const std::string& name : entries_of(from_dir)) {
            if (cancel && cancel->load(std::memory_order_acquire)) return fail("cancelled");
            const std::string source = from_dir + name;
            const std::string destination = with_slash(plan.to) + relative + name;
            struct stat entry;
            if (lstat(source.c_str(), &entry) != 0) return fail("copy_failed");
            if (S_ISDIR(entry.st_mode)) {
                if (mkdir(destination.c_str(), (entry.st_mode & 0777) | S_IRWXU) != 0) {
                    return fail("copy_failed");
                }
                undo->created.push_back(destination);
                pending.push_back(relative + name + "/");
            } else if (S_ISLNK(entry.st_mode)) {
                char link[PATH_MAX] = {};
                const ssize_t length = readlink(source.c_str(), link, sizeof(link) - 1);
                if (length < 0 || symlink(std::string(link, static_cast<size_t>(length)).c_str(),
                                          destination.c_str()) != 0) {
                    return fail("copy_failed");
                }
                undo->created.push_back(destination);
            } else if (S_ISREG(entry.st_mode)) {
                step_hook("copy_file");
                {
                    std::lock_guard<std::mutex> lock(g_mutex);
                    if (g_hooks.fail_after_files >= 0 && files >= g_hooks.fail_after_files) {
                        *error = "copy_failed";
                        return false;
                    }
                }
                std::uint64_t size = 0;
                bool created = false;
                const bool ok = copy_file(source, destination, entry.st_mode, &size, &created, cancel);
                if (created) undo->created.push_back(destination);
                if (!ok) {
                    return fail(cancel && cancel->load(std::memory_order_acquire) ? "cancelled"
                                                                                  : "copy_failed");
                }
                ++files;
                total += size;
                if (copied) copied->store(total, std::memory_order_release);
            }
            // Sockets, pipes, devices: not data; not copied.
        }
    }
    // Complete: the marker goes, and the folders' entries go to the disk (the files were flushed
    // one by one).
    if (unlink(marker.c_str()) != 0) return fail("copy_failed");
    const int dir_fd = open(to.c_str(), O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (dir_fd >= 0) {
        fsync(dir_fd);
        close(dir_fd);
    }
    return true;
}

void undo_copy(const Plan& plan, const Undo& undo) {
    for (auto it = undo.created.rbegin(); it != undo.created.rend(); ++it) {
        struct stat info;
        if (lstat(it->c_str(), &info) != 0) continue;
        if (S_ISDIR(info.st_mode)) {
            if (rmdir(it->c_str()) != 0) remove_tree(*it);  // something else was put in it
        } else {
            unlink(it->c_str());
        }
    }
    if (!undo.aside.empty()) {
        if (rename(undo.aside.c_str(), without_slash(plan.to).c_str()) != 0) {
            log_error_code("the replaced data could not be put back", errno);
        }
    }
}

std::uint64_t drop_aside(const Undo& undo) {
    return undo.aside.empty() ? 0 : remove_tree(undo.aside);
}

std::uint64_t remove_tree(const std::string& dir) {
    const std::string root = without_slash(dir);
    struct stat info;
    if (lstat(root.c_str(), &info) != 0) return 0;
    if (!S_ISDIR(info.st_mode)) return unlink(root.c_str()) == 0 ? 0 : 1;
    std::uint64_t left = 0;
    DIR* handle = opendir(root.c_str());
    if (handle) {
        std::vector<std::string> names;
        while (dirent* entry = readdir(handle)) {
            const std::string name = entry->d_name;
            if (name != "." && name != "..") names.push_back(name);
        }
        closedir(handle);
        for (const std::string& name : names) {
            const std::string path = root + "/" + name;
            struct stat entry;
            if (lstat(path.c_str(), &entry) != 0) continue;
            if (S_ISDIR(entry.st_mode)) {
                left += remove_tree(path);
            } else if (unlink(path.c_str()) != 0) {
                ++left;
            }
        }
    }
    rmdir(root.c_str());
    return left;
}

// ---- Status ----

Status status() {
    std::lock_guard<std::mutex> lock(g_mutex);
    return g_status;
}

std::uint64_t begin_status(const Plan& plan) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (is_active(g_status.state)) return 0;
    g_status = Status();
    g_status.id = ++g_last_id;
    g_status.state = "scheduled";
    g_status.mode = mode_name(plan.mode);
    g_status.from = plan.from;
    g_status.to = plan.to;
    return g_status.id;
}

void update_status(const std::function<void(Status&)>& change) {
    std::lock_guard<std::mutex> lock(g_mutex);
    change(g_status);
}

bool move_active() {
    std::lock_guard<std::mutex> lock(g_mutex);
    return is_active(g_status.state);
}

void set_test_hooks(const TestHooks& hooks) {
    std::lock_guard<std::mutex> lock(g_mutex);
    g_hooks = hooks;
}

TestHooks test_hooks() {
    std::lock_guard<std::mutex> lock(g_mutex);
    return g_hooks;
}

}  // namespace datamove

// ---- The control request (zyb::Core) ----
//
// Request (JSON): {"operation": "query"}
//                 {"operation": "check", "target": "/chosen/folder"} or {..., "default": true}
//                 {"operation": "move", "target": ..., "default": ..., "mode": "copy" |
//                  "use_existing" | "replace"}
// Answers: {"succeeded": true, ...} for every request that was understood (a refusal is "ok" /
// "accepted" false with "error", ZYBDataMove.h), {"succeeded": false, "error": "bad_request"}
// otherwise.
//   query: path, default_path, is_default, movable, pointed_path, pointer_unavailable,
//          size_bytes, last_move {id, state, mode, from, to, error, total_bytes, copied_bytes, left}
//   check: ok, error, target, same, existing, default, size_bytes, free_bytes, needed_bytes
//   move:  accepted, error, move_id, target, switched_only (the target was the folder in use:
//          only the pointer changed, nothing stopped)
bool Core::handle_data_folder_request(const std::string& payload, std::string* response_payload) {
    using datamove::Mode;
    nlohmann::json answer;
    const nlohmann::json request = nlohmann::json::parse(payload, nullptr, false);
    const std::string operation =
        request.is_object() && request.contains("operation") && request["operation"].is_string()
            ? request["operation"].get<std::string>()
            : std::string();
    auto text = [&](const char* key) {
        return request.is_object() && request.contains(key) && request[key].is_string()
                   ? request[key].get<std::string>()
                   : std::string();
    };
    const bool to_default = request.is_object() && request.contains("default") &&
                            request["default"].is_boolean() && request["default"].get<bool>();
    datamove::Context context;
    context.name = data_folder_name_;
    context.current = user_dir_;
    context.data_dir = data_dir_;
    context.bundle = bundle_dir_;

    if (operation == "query") {
        const std::string fallback = datamove::default_dir(data_folder_name_);
        const std::string pointed = datamove::read_pointer(data_folder_name_);
        const std::string current = datamove::real_dir(user_dir_);
        const datamove::Status last = datamove::status();
        answer = {{"succeeded", true},
                  {"path", user_dir_},
                  {"default_path", fallback},
                  {"is_default", !fallback.empty() && datamove::within(user_dir_, fallback) &&
                                     datamove::within(fallback, user_dir_)},
                  {"movable", !data_folder_name_.empty()},
                  {"pointed_path", pointed},
                  {"pointer_unavailable",
                   !pointed.empty() && datamove::real_dir(pointed) != current},
                  {"size_bytes", datamove::data_size(user_dir_)},
                  {"last_move", datamove::status_json(last)}};
    } else if (operation == "check" || operation == "move") {
        const Mode mode = datamove::mode_from(text("mode"));
        const std::string target = text("target");
        if ((!to_default && target.empty()) || (operation == "move" && mode == Mode::kNone)) {
            answer = {{"succeeded", false}, {"error", "bad_request"}};
        } else {
            const datamove::Check result = datamove::check(context, target, to_default, mode);
            if (operation == "check") {
                answer = {{"succeeded", true},       {"ok", result.ok},
                          {"error", result.error},   {"target", result.target},
                          {"same", result.same},     {"existing", result.existing},
                          {"default", result.to_default}, {"size_bytes", result.size},
                          {"free_bytes", result.free},    {"needed_bytes", result.needed}};
            } else if (!result.ok) {
                answer = {{"succeeded", true}, {"accepted", false}, {"error", result.error},
                          {"target", result.target}};
            } else if (result.same) {
                // The data is where it is to be: the pointer only (a pointer to a folder that
                // could not be used is dropped when the default is chosen again).
                const bool written =
                    datamove::write_pointer(data_folder_name_, to_default ? std::string() : result.target);
                answer = {{"succeeded", true},
                          {"accepted", written},
                          {"error", written ? "" : "not_writable"},
                          {"target", result.target},
                          {"switched_only", true},
                          {"move_id", 0}};
            } else {
                datamove::Plan plan;
                plan.mode = mode;
                plan.from = datamove::with_slash(user_dir_);
                plan.to = result.target;
                plan.to_default = to_default;
                plan.name = data_folder_name_;
                plan.id = datamove::begin_status(plan);
                if (plan.id == 0) {
                    answer = {{"succeeded", true}, {"accepted", false}, {"error", "busy"}};
                } else {
                    datamove::update_status([&](datamove::Status& status) {
                        status.total_bytes = result.size;
                    });
                    if (on_data_move) {
                        on_data_move(plan);
                        answer = {{"succeeded", true},       {"accepted", true},
                                  {"move_id", plan.id},      {"target", result.target},
                                  {"switched_only", false}};
                    } else {
                        datamove::update_status([](datamove::Status& status) {
                            status.state = "failed";
                            status.error = "not_movable";
                        });
                        answer = {{"succeeded", true}, {"accepted", false}, {"error", "not_movable"}};
                    }
                }
            }
        }
    } else {
        answer = {{"succeeded", false}, {"error", "bad_request"}};
    }
    *response_payload = answer.dump();
    return true;
}

}  // namespace zyb
