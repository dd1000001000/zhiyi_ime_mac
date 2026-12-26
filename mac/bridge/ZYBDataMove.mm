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
// What is moved is what is on the list of cxxime/data_files.h, as in settings/dictionary_page.cc
// (move_data_without_browser). Different from Windows: the files are flushed to the disk before the switch; "replace" moves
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

#include <algorithm>
#include <cerrno>
#include <cstdlib>
#include <map>
#include <mutex>
#include <set>
#include <vector>

#include <json.hpp>

#include <cxxime/data_files.h>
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

// The entries of `dir` other than Finder's .DS_Store. `*readable`: whether it could be read.
std::vector<std::string> entries_of(const std::string& dir, bool* readable = nullptr) {
    std::vector<std::string> names;
    DIR* handle = opendir(without_slash(dir).c_str());
    if (readable) *readable = handle != nullptr;
    if (!handle) return names;
    for (dirent* entry = nullptr; errno = 0, (entry = readdir(handle)) != nullptr;) {
        const std::string name = entry->d_name;
        if (name == "." || name == ".." || name == ".DS_Store") continue;
        names.push_back(name);
    }
    if (errno != 0 && readable) *readable = false;
    closedir(handle);
    return names;
}

// ---- What is Zhiyi's in a data folder (cxxime/data_files.h) ----

enum class Owner { kZhiyi, kLocal, kFinder, kUser };

// Whose an entry directly in a data folder (`top`) or in its local/ is. Links are never followed:
// one under a name of the list is Zhiyi's as the link it is (copied and deleted as a link), and so
// is a link "local", which a user makes to keep the models elsewhere.
Owner owner_of(const std::string& name, mode_t mode, bool top) {
    const bool local = top && cxxime::is_data_name(name, cxxime::kLocalDataFolder);
    if (S_ISLNK(mode)) {
        return local || cxxime::is_data_entry(name, true) || cxxime::is_data_entry(name, false) ? Owner::kZhiyi
                                                                                                : Owner::kUser;
    }
    if (S_ISDIR(mode)) {
        if (local) return Owner::kLocal;
        return cxxime::is_data_entry(name, true) ? Owner::kZhiyi : Owner::kUser;
    }
    if (!S_ISREG(mode)) return Owner::kUser;
    if (name == ".DS_Store" || name.compare(0, 2, "._") == 0) return Owner::kFinder;
    return cxxime::is_data_entry(name, false) ? Owner::kZhiyi : Owner::kUser;
}

struct DataEntries {
    std::vector<std::string> zhiyi;         // relative paths: "skins", "local/voice"
    std::string local;                      // the name of the real folder local/, empty without one
    std::vector<std::string> finder;        // Finder's files in the folder, and in local/
    std::vector<std::string> local_finder;
    bool other = false;                     // something else is in the folder, or in local/
    bool local_other = false;
    bool unreadable = false;                // one of the two folders could not be read
};

// The entries of `dir` with their kinds; false when it, or what one of them is, cannot be read.
bool list_folder(const std::string& dir, std::vector<std::pair<std::string, mode_t>>* entries) {
    DIR* handle = opendir(without_slash(dir).c_str());
    if (!handle) return false;
    bool readable = true;
    for (;;) {
        errno = 0;
        dirent* entry = readdir(handle);
        if (!entry) {
            if (errno != 0) readable = false;
            break;
        }
        const std::string name = entry->d_name;
        if (name == "." || name == "..") continue;
        struct stat info;
        if (lstat((with_slash(dir) + name).c_str(), &info) != 0) {
            if (errno != ENOENT) readable = false;  // (gone meanwhile: nothing to report)
            continue;
        }
        entries->push_back({name, info.st_mode});
    }
    closedir(handle);
    return readable;
}

DataEntries data_entries(const std::string& dir) {
    DataEntries found;
    std::vector<std::pair<std::string, mode_t>> entries;
    if (!list_folder(dir, &entries)) found.unreadable = true;
    for (const auto& [name, mode] : entries) {
        switch (owner_of(name, mode, true)) {
        case Owner::kZhiyi: found.zhiyi.push_back(name); break;
        case Owner::kFinder: found.finder.push_back(name); break;
        case Owner::kUser: found.other = true; break;
        case Owner::kLocal: {
            found.local = name;
            std::vector<std::pair<std::string, mode_t>> inner;
            if (!list_folder(with_slash(dir) + name, &inner)) found.unreadable = true;
            for (const auto& [inner_name, inner_mode] : inner) {
                const std::string relative = name + "/" + inner_name;
                switch (owner_of(inner_name, inner_mode, false)) {
                case Owner::kZhiyi: found.zhiyi.push_back(relative); break;
                case Owner::kFinder: found.local_finder.push_back(relative); break;
                default: found.local_other = true; break;
                }
            }
            break;
        }
        }
    }
    return found;
}

// The data of `source` has a link "local" where `target` has a real folder local/: the folder has to
// make way as a whole.
bool link_takes_local(const DataEntries& source, const DataEntries& target) {
    return !target.local.empty() &&
           std::any_of(source.zhiyi.begin(), source.zhiyi.end(), [](const std::string& relative) {
               return cxxime::is_data_name(relative, cxxime::kLocalDataFolder);
           });
}

// Something of the user's in `to` has a name that the data of `from` needs there.
bool blocked(const std::string& from, const std::string& to) {
    const DataEntries source = data_entries(from);
    const DataEntries target = data_entries(to);
    if (target.local_other && link_takes_local(source, target)) return true;
    std::vector<std::string> needed = source.zhiyi;
    if (!source.local.empty()) needed.push_back(source.local);
    for (const std::string& relative : needed) {
        struct stat info;
        if (lstat((with_slash(to) + relative).c_str(), &info) != 0) continue;
        if (owner_of(base_name(relative), info.st_mode, relative.find('/') == std::string::npos) == Owner::kUser) {
            return true;
        }
    }
    return false;
}

// Where the link `path` leads in the end, resolved; empty when nothing is there.
std::string resolved(const std::string& path) {
    char* real = realpath(path.c_str(), nullptr);
    if (!real) return std::string();
    const std::string found = real;
    free(real);
    return found;
}

// `path` is a link that leads into `folder`, or a folder with one somewhere in it.
bool leads_into(const std::string& path, const std::string& folder) {
    struct stat info;
    if (lstat(path.c_str(), &info) != 0) return false;
    if (S_ISLNK(info.st_mode)) {
        const std::string end = resolved(path);
        return !end.empty() && within(with_slash(end), folder);
    }
    if (!S_ISDIR(info.st_mode)) return false;
    for (const std::string& name : entries_of(path)) {
        if (leads_into(path + "/" + name, folder)) return true;
    }
    return false;
}

// A link in the data of `dir` leads into `other`. One of the two is deleted in a move, and the data
// would go with it.
bool data_leads_into(const std::string& dir, const std::string& other) {
    const std::string folder = real_dir(other).empty() ? with_slash(other) : real_dir(other);
    for (const std::string& relative : data_entries(dir).zhiyi) {
        if (leads_into(with_slash(dir) + relative, folder)) return true;
    }
    return false;
}

// What the copy in `to` of the link `relative` of `from` says, so that it leads to the same thing:
// one into the data that moves (`moved`) leads to the copy of it, and one to anything else to where
// that is now, also when it was written relative to the old folder.
std::string link_for_copy(const std::string& link, const std::string& relative, const std::string& from,
                          const std::string& to, const std::vector<std::string>& moved) {
    const std::string end = resolved(with_slash(from) + relative);
    if (end.empty()) return link;  // leads nowhere: as it is
    const bool absolute = link[0] == '/';
    const std::string root = real_dir(from);
    if (!root.empty() && end.compare(0, root.size(), root) == 0) {
        const std::string inside = end.substr(root.size());
        for (const std::string& entry : moved) {
            if (inside != entry && inside.compare(0, entry.size() + 1, entry + "/") != 0) continue;
            // A relative link that never leaves the folder is right in the copy too.
            long depth = std::count(relative.begin(), relative.end(), '/');
            bool leaves = absolute;
            for (std::size_t at = 0; at < link.size() && !leaves;) {
                const std::size_t slash = std::min(link.find('/', at), link.size());
                const std::string part = link.substr(at, slash - at);
                if (part == "..") {
                    leaves = --depth < 0;
                } else if (!part.empty() && part != ".") {
                    ++depth;
                }
                at = slash + 1;
            }
            return leaves ? with_slash(to) + inside : link;
        }
    }
    return absolute ? link : end;
}

// A file, a link or something that cannot be read is at `path` or below it (Finder's files and
// empty folders do not count).
bool holds_something(const std::string& path) {
    struct stat info;
    if (lstat(path.c_str(), &info) != 0) return errno != ENOENT;
    if (!S_ISDIR(info.st_mode)) return true;
    bool readable = false;
    for (const std::string& name : entries_of(path, &readable)) {
        if (name.compare(0, 2, "._") != 0 && holds_something(path + "/" + name)) return true;
    }
    return !readable;
}

bool has_marker(const std::string& dir) {
    struct stat info;
    return lstat((with_slash(dir) + kIncompleteMarker).c_str(), &info) == 0;
}

// Bytes of the regular files under `dir`, without Finder's .DS_Store (it is not copied).
std::uint64_t tree_size(const std::string& dir) {
    std::uint64_t total = 0;
    const std::string root = with_slash(dir);
    for (const std::string& name : entries_of(root)) {
        const std::string path = root + name;
        struct stat info;
        if (lstat(path.c_str(), &info) != 0) continue;
        if (S_ISDIR(info.st_mode)) {
            total += tree_size(path);
        } else if (S_ISREG(info.st_mode)) {
            total += static_cast<std::uint64_t>(info.st_size);
        }
    }
    return total;
}

// Removes `dir` when nothing but Finder's files is in it.
void remove_if_empty(const std::string& dir) {
    std::vector<std::pair<std::string, mode_t>> entries;
    if (!is_dir(dir) || !list_folder(dir, &entries)) return;
    for (const auto& [name, mode] : entries) {
        if (owner_of(name, mode, false) != Owner::kFinder) return;
    }
    for (const auto& entry : entries) unlink((with_slash(dir) + entry.first).c_str());
    rmdir(without_slash(dir).c_str());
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
            {"left", status.left},     {"other", status.other}};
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
    if (has_marker(dir)) return false;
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

// What a move to `dir` would replace, and a person may want to keep: settings, words, numbers, and
// whatever is in one of Zhiyi's folders. Not what the program makes by itself at a start or can make
// again. (Not asked of a parent folder: one with a folder "skins" is not Zhiyi data.)
bool has_replaceable_data(const std::string& dir) {
    if (has_marker(dir)) return false;
    for (const std::string& relative : data_entries(dir).zhiyi) {
        const std::string path = with_slash(dir) + relative;
        struct stat info;
        if (lstat(path.c_str(), &info) != 0) continue;
        const std::string name = base_name(relative);
        if (S_ISREG(info.st_mode)) {
            for (const wchar_t* start : {L"default.json", L"notes.json", L"profile_stats.json", L"user_",
                                         L"learning_", L"words_", L"disabled_", L"candidate_order_"}) {
                if (cxxime::ascii_starts_with(name, start)) return true;
            }
            continue;
        }
        bool made_again = false;
        for (const wchar_t* folder : {L"logs", L"updates", L".backup-staging", L"laya-cache", L"webview2"}) {
            made_again = made_again || cxxime::is_data_name(name, folder);
        }
        if (!made_again && holds_something(path)) return true;
    }
    return false;
}

std::uint64_t data_size(const std::string& dir) {
    std::uint64_t total = 0;
    for (const std::string& relative : data_entries(dir).zhiyi) {
        const std::string path = with_slash(dir) + relative;
        struct stat info;
        if (lstat(path.c_str(), &info) != 0) continue;
        if (S_ISDIR(info.st_mode)) {
            total += tree_size(path);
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

    // The same name, but for its case on a volume that tells the cases apart, is another folder.
    struct stat target_info;
    struct stat current_info;
    const bool target_there = stat(target.c_str(), &target_info) == 0;
    const bool current_there = stat(current.c_str(), &current_info) == 0;
    const bool one_folder = target_there == current_there &&
                            (!target_there || (target_info.st_dev == current_info.st_dev &&
                                               target_info.st_ino == current_info.st_ino));
    if (one_folder && within(target, current) && within(current, target)) {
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
        if (has_marker(target)) return refuse("target_not_empty");
        result.existing = has_replaceable_data(target);
        const bool replaces = mode == Mode::kCopy || mode == Mode::kReplace ||
                              (mode == Mode::kNone && !result.existing);
        if (replaces && blocked(current, target)) return refuse("target_not_empty");
        if ((replaces && data_leads_into(current, target)) ||
            (mode == Mode::kUseExisting && data_leads_into(target, current))) {
            return refuse("linked_data");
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
    const std::string to_root = with_slash(plan.to);
    auto fail = [&](const char* why) {
        *error = why;
        return false;
    };
    // Moves an entry of plan.to into the folder of replaced data, which is next to plan.to: a
    // rename on the same volume, so that a failed copy can put it back.
    auto put_aside = [&](const std::string& relative) {
        if (undo->aside.empty()) {
            const std::string stem = parent_of(plan.to) + "." + base_name(plan.to) + ".zhiyi-replaced";
            for (int n = 0; n < 1000 && undo->aside.empty(); ++n) {
                const std::string aside = stem + (n == 0 ? std::string() : "-" + std::to_string(n));
                if (mkdir(aside.c_str(), 0700) == 0) {
                    undo->aside = aside;
                } else if (errno != EEXIST) {
                    return false;
                }
            }
            if (undo->aside.empty()) return false;
        }
        for (std::size_t slash = relative.find('/'); slash != std::string::npos; slash = relative.find('/', slash + 1)) {
            const std::string folder = undo->aside + "/" + relative.substr(0, slash);
            if (mkdir(folder.c_str(), 0700) == 0) {
                undo->aside_folders.push_back(folder);
            } else if (errno != EEXIST) {
                return false;
            }
        }
        if (rename((to_root + relative).c_str(), (undo->aside + "/" + relative).c_str()) != 0) return false;
        undo->moved.push_back(relative);
        return true;
    };

    struct stat info;
    std::vector<std::string> replaced;
    if (lstat(to.c_str(), &info) == 0) {
        if (!S_ISDIR(info.st_mode)) return fail("target_not_folder");
        if (has_marker(plan.to) || blocked(plan.from, plan.to) ||
            (plan.mode == Mode::kCopy && has_replaceable_data(plan.to))) {
            return fail("target_not_empty");
        }
        if (data_leads_into(plan.from, plan.to)) return fail("linked_data");
        const DataEntries target = data_entries(plan.to);
        if (target.unreadable) return fail("not_writable");
        if (plan.mode == Mode::kReplace) replaced = target.zhiyi;
        if (link_takes_local(data_entries(plan.from), target)) {
            const std::string inside = target.local + "/";
            replaced.erase(std::remove_if(replaced.begin(), replaced.end(),
                                          [&](const std::string& relative) {
                                              return relative.compare(0, inside.size(), inside) == 0;
                                          }),
                           replaced.end());
            replaced.push_back(target.local);
        }
    } else {
        if (mkdir(to.c_str(), 0700) != 0) return fail("not_writable");
        undo->made_to = true;
    }
    // The marker first: until it is removed at the end, the folder is not Zhiyi data.
    {
        const std::string marker = to_root + kIncompleteMarker;
        const int fd = open(marker.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (fd < 0) return fail("not_writable");
        undo->marker = marker;
        const bool flushed = fsync(fd) == 0;
        close(fd);
        if (!flushed) return fail("copy_failed");
    }
    for (const std::string& relative : replaced) {
        if (!put_aside(relative)) return fail("not_writable");
    }
    const DataEntries source_data = data_entries(plan.from);
    if (source_data.unreadable) return fail("copy_failed");
    for (const std::string& relative : data_entries(plan.to).zhiyi) {
        if (relative != kIncompleteMarker) undo->kept.push_back(relative);
    }
    undo->started = true;

    // The folder local/ itself, unless all that is in the old one is the user's.
    std::string to_local;
    const bool local_is_users = source_data.local_other &&
        std::none_of(source_data.zhiyi.begin(), source_data.zhiyi.end(),
                     [](const std::string& relative) { return relative.find('/') != std::string::npos; });
    if (!source_data.local.empty() && !local_is_users) {
        to_local = to_root + source_data.local;
        if (lstat(to_local.c_str(), &info) == 0 && !S_ISDIR(info.st_mode) && !put_aside(source_data.local)) {
            return fail("not_writable");
        }
        if (lstat((with_slash(plan.from) + source_data.local).c_str(), &info) != 0) return fail("copy_failed");
        if (mkdir(to_local.c_str(), (info.st_mode & 0777) | S_IRWXU) == 0) {
            undo->made_local = to_local;
        } else if (errno != EEXIST) {
            return fail("copy_failed");
        }
    }
    int files = 0;
    std::uint64_t total = 0;
    // What this copy made. On a volume that tells the cases of names apart the data can have two
    // files that are one name in the target: the second must not take the place of the first.
    std::set<std::pair<dev_t, ino_t>> made;
    auto remember_made = [&](const std::string& path) {
        struct stat now;
        if (lstat(path.c_str(), &now) == 0) made.insert({now.st_dev, now.st_ino});
    };
    // Depth first, folders before their contents (so the undo removes them in reverse order).
    std::vector<std::string> pending(source_data.zhiyi.rbegin(), source_data.zhiyi.rend());
    while (!pending.empty()) {
        const std::string relative = pending.back();
        pending.pop_back();
        if (relative == kIncompleteMarker) continue;
        if (cancel && cancel->load(std::memory_order_acquire)) return fail("cancelled");
        const std::string source = with_slash(plan.from) + relative;
        const std::string destination = to_root + relative;
        struct stat entry;
        if (lstat(source.c_str(), &entry) != 0) return fail("copy_failed");
        const bool folder = S_ISDIR(entry.st_mode);
        if (!folder && !S_ISLNK(entry.st_mode) && !S_ISREG(entry.st_mode)) {
            continue;  // sockets, pipes, devices: not data; not copied
        }
        // Zhiyi's own leftovers there (kCopy): a folder is filled up, anything else is replaced.
        bool there = lstat(destination.c_str(), &info) == 0;
        if (there && !(folder && S_ISDIR(info.st_mode))) {
            if (made.count({info.st_dev, info.st_ino}) != 0) return fail("copy_failed");
            if (!put_aside(relative)) return fail("not_writable");
            there = false;
        }
        if (folder) {
            if (!there) {
                if (mkdir(destination.c_str(), (entry.st_mode & 0777) | S_IRWXU) != 0) return fail("copy_failed");
                undo->created.push_back(destination);
                remember_made(destination);
            }
            bool readable = false;
            for (const std::string& name : entries_of(source, &readable)) pending.push_back(relative + "/" + name);
            if (!readable) return fail("copy_failed");
        } else if (S_ISLNK(entry.st_mode)) {
            char link[PATH_MAX] = {};
            const ssize_t length = readlink(source.c_str(), link, sizeof(link) - 1);
            if (length <= 0 ||
                symlink(link_for_copy(std::string(link, static_cast<size_t>(length)), relative, plan.from, plan.to,
                                      source_data.zhiyi).c_str(),
                        destination.c_str()) != 0) {
                return fail("copy_failed");
            }
            undo->created.push_back(destination);
            remember_made(destination);
        } else {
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
            remember_made(destination);
            undo->copied[relative] = {entry.st_size, entry.st_mtimespec.tv_sec, entry.st_mtimespec.tv_nsec};
            ++files;
            total += size;
            if (copied) copied->store(total, std::memory_order_release);
        }
    }
    // Complete: the marker goes, and the folders' entries go to the disk (the files were flushed
    // one by one).
    if (unlink(undo->marker.c_str()) != 0) return fail("copy_failed");
    for (const std::string& folder : {to_local, to}) {
        const int fd = folder.empty() ? -1 : open(folder.c_str(), O_RDONLY | O_DIRECTORY | O_CLOEXEC);
        if (fd < 0) continue;
        fsync(fd);
        close(fd);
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
    const std::string to = with_slash(plan.to);
    if (undo.started) {
        // What an engine wrote that was started there and is gone again.
        for (const std::string& relative : data_entries(to).zhiyi) {
            if (relative == kIncompleteMarker) continue;
            if (std::find(undo.kept.begin(), undo.kept.end(), relative) == undo.kept.end()) remove_tree(to + relative);
        }
    }
    // Before the replaced data returns: it can hold a link "local".
    if (!undo.made_local.empty()) remove_if_empty(undo.made_local);
    for (auto it = undo.moved.rbegin(); it != undo.moved.rend(); ++it) {
        // Never over something that is there now: the data then stays in the folder it was put in.
        int code = 0;
        if (!zhiyi::platform::rename_exclusive(undo.aside + "/" + *it, to + *it, &code)) {
            log_error_code("the replaced data could not be put back", code);
        }
    }
    for (auto it = undo.aside_folders.rbegin(); it != undo.aside_folders.rend(); ++it) rmdir(it->c_str());
    if (!undo.aside.empty()) rmdir(undo.aside.c_str());
    // Last: until here the folder is not Zhiyi data.
    if (!undo.marker.empty()) unlink(undo.marker.c_str());
    if (undo.made_to) remove_if_empty(to);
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
    // A folder that could not be read or removed counts once, unless what is in it was counted.
    if (rmdir(root.c_str()) != 0 && left == 0) ++left;
    return left;
}

namespace {

// remove_tree for old data that was copied: a file that is new or has changed since stays, and
// counts as left. (Something wrote it while the copy ran; it is in no other place.)
std::uint64_t remove_copied(const std::string& root, const std::string& relative, const CopiedFiles& copied) {
    const std::string path = root + relative;
    struct stat info;
    if (lstat(path.c_str(), &info) != 0) return errno == ENOENT ? 0 : 1;
    if (S_ISREG(info.st_mode) && base_name(relative) != ".DS_Store") {
        const auto known = copied.find(relative);
        const CopiedFile now{info.st_size, info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec};
        if (known == copied.end() || !(known->second == now)) return 1;
    }
    if (!S_ISDIR(info.st_mode)) return unlink(path.c_str()) == 0 ? 0 : 1;
    std::uint64_t left = 0;
    for (const std::string& name : entries_of(path)) left += remove_copied(root, relative + "/" + name, copied);
    if (left == 0) unlink((path + "/.DS_Store").c_str());
    if (rmdir(path.c_str()) != 0 && left == 0) ++left;
    return left;
}

}  // namespace

Removed remove_data(const std::string& dir, const CopiedFiles* copied) {
    Removed removed;
    const std::string root = with_slash(dir);
    struct stat info;
    if (lstat(without_slash(dir).c_str(), &info) != 0) return removed;
    const DataEntries data = data_entries(root);
    if (data.unreadable) ++removed.left;
    // local/ first: it is in the other folder, which can only go when it is empty.
    for (const bool local : {true, false}) {
        for (const std::string& relative : data.zhiyi) {
            if ((relative.find('/') != std::string::npos) != local) continue;
            // The logs go in any case: a line may have been written after the copy.
            const bool compare = copied && !cxxime::is_data_name(relative, L"logs");
            removed.left += compare ? remove_copied(root, relative, *copied) : remove_tree(root + relative);
        }
        if (local && !data.local.empty()) remove_if_empty(root + data.local);
    }
    if (data.other) removed.other.push_back(root);
    if (data.local_other) removed.other.push_back(root + data.local + "/");
    remove_if_empty(root);  // (not a link to the folder)
    return removed;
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
//          size_bytes, last_move {id, state, mode, from, to, error, total_bytes, copied_bytes, left,
//          other}; other: the old folders (trailing '/') where something not Zhiyi's stays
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
