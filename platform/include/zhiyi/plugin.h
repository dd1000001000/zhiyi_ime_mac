// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Whether this process may run model plugins (server/src/plugin_host.h). A plugin must not inherit
// the input method's privacy grants (microphone, Accessibility, files), so it is started by
// zhiyi-plugin-guard (mac/plugin_guard) which makes it responsible for itself (a private libSystem
// function, found by name), and this process must have the hardened runtime: without it a plugin
// could start the input method itself with a library of its own inside (DYLD_INSERT_LIBRARIES)
// and so run with its grants. Without all of it plugins stay off; nothing runs them another way.
#ifndef ZHIYI_PLUGIN_H_
#define ZHIYI_PLUGIN_H_

#include <string>

namespace zhiyi {
namespace platform {

enum class PluginBarrier {
    kNone,         // plugins can run
    kNoDisclaim,   // this macOS has no responsibility_spawnattrs_setdisclaim (or its companion)
    kNotHardened,  // this process was not signed with the hardened runtime
    kNoGuard,      // no zhiyi-plugin-guard where it belongs
};

// <executable directory>../Helpers/zhiyi-plugin-guard (it need not be there).
std::string plugin_guard_path();
// The first thing missing, looked up once for the life of the process.
PluginBarrier plugin_barrier();
// "" for kNone, else "disclaim_unavailable", "not_hardened", "guard_missing".
const char* plugin_barrier_name(PluginBarrier barrier);

// Whether `pid` is, or answers to, a process started below a zhiyi-plugin-guard of this process:
// a model plugin or something it started. Used to turn plugins away from the control channel; a
// speed bump, not a boundary (a process that gets launchd to start another one passes).
bool is_plugin_process(int pid);

}  // namespace platform
}  // namespace zhiyi

#endif  // ZHIYI_PLUGIN_H_
