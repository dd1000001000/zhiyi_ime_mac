// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include <zhiyi/plugin.h>

#include <dlfcn.h>
#include <libproc.h>
#include <limits.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

#include <cstdint>
#include <cstdlib>

#include <zhiyi/paths.h>

// The kernel's code signing state of a process (<sys/codesign.h>, which the SDK does not ship).
extern "C" int csops(pid_t pid, unsigned int ops, void* useraddr, size_t usersize);

namespace zhiyi {
namespace platform {

namespace {

constexpr unsigned int kStatusOperation = 0;      // CS_OPS_STATUS
constexpr std::uint32_t kHardenedRuntime = 0x10000;  // CS_RUNTIME

PluginBarrier look() {
    // The guard asks for both again at every start, and verifies the result.
    if (!dlsym(RTLD_DEFAULT, "responsibility_spawnattrs_setdisclaim") ||
        !dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid")) {
        return PluginBarrier::kNoDisclaim;
    }
    std::uint32_t flags = 0;
    if (csops(getpid(), kStatusOperation, &flags, sizeof(flags)) != 0 || !(flags & kHardenedRuntime)) {
        return PluginBarrier::kNotHardened;
    }
    const std::string guard = plugin_guard_path();
    struct stat status = {};
    if (guard.empty() || lstat(guard.c_str(), &status) != 0 || !S_ISREG(status.st_mode) ||
        access(guard.c_str(), X_OK) != 0) {
        return PluginBarrier::kNoGuard;
    }
    return PluginBarrier::kNone;
}

pid_t parent_of(pid_t pid) {
    struct proc_bsdinfo info = {};
    const int size = static_cast<int>(sizeof(info));
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? static_cast<pid_t>(info.pbi_ppid) : 0;
}

// A child of this process that runs the guard, or one that descends from such a child.
bool below_our_guard(pid_t pid, const std::string& guard) {
    for (int depth = 0; pid > 1 && depth < 32; ++depth) {
        const pid_t parent = parent_of(pid);
        if (parent == getpid()) {
            char path[PROC_PIDPATHINFO_MAXSIZE] = {};
            return proc_pidpath(pid, path, sizeof(path)) > 0 && guard == path;
        }
        pid = parent;
    }
    return false;
}

}  // namespace

bool is_plugin_process(int pid) {
    if (pid <= 1 || pid == getpid()) return false;
    char resolved[PATH_MAX];
    const std::string guard = plugin_guard_path();
    if (guard.empty() || !realpath(guard.c_str(), resolved)) return false;
    if (below_our_guard(pid, resolved)) return true;
    using ResponsibleFor = pid_t (*)(pid_t);
    const auto responsible_for =
        reinterpret_cast<ResponsibleFor>(dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid"));
    return responsible_for && below_our_guard(responsible_for(pid), resolved);
}

std::string plugin_guard_path() {
    const std::string folder = executable_directory();
    return folder.empty() ? std::string() : folder + "../Helpers/zhiyi-plugin-guard";
}

PluginBarrier plugin_barrier() {
    static const PluginBarrier barrier = look();
    return barrier;
}

const char* plugin_barrier_name(PluginBarrier barrier) {
    switch (barrier) {
    case PluginBarrier::kNone:
        return "";
    case PluginBarrier::kNoDisclaim:
        return "disclaim_unavailable";
    case PluginBarrier::kNotHardened:
        return "not_hardened";
    case PluginBarrier::kNoGuard:
        return "guard_missing";
    }
    return "";
}

}  // namespace platform
}  // namespace zhiyi
