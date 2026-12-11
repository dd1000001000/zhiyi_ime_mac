// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// zhiyi-plugin-guard: the one process between the input method and a model plugin, one per plugin
// process (server/src/plugin_process_mac.cc starts it). It does two things:
//
//   1. Starts the plugin responsible for itself, so that none of the input method's privacy grants
//      (microphone, Accessibility, files) is the plugin's. The plugin is started suspended and runs
//      no instruction until the system answers that it is its own responsible process. There is no
//      path that runs it otherwise.
//   2. Ends the plugin and what it started when the input method goes, however it goes: Windows has
//      a job object for this, here the lifeline pipe closing is the sign.
//
// The guard itself keeps the input method's responsibility, so nothing a package says may shape it:
// it is started with no environment and no argument, and the plugin's program, arguments, folder
// and environment come over the lifeline as data.
//
//   fd 0, 1, 2  the plugin's pipes, handed on and closed here
//   fd 3        the lifeline (read): first the request below; a later byte says a graceful stop is
//               about to start (what the plugin has started is noted while it can still be told);
//               the end of the stream ends the plugin and everything of it
//   fd 4        the answer (write), a line each: "ok <pid> <start seconds> <start microseconds>", or
//               "error <stage> <errno>" with the stage request, disclaim, spawn or separation; later
//               "noted" for each of those bytes (the plugin may be told to stop from then on)
//
// The request: "ZPG1", u32 length of what follows, then in the machine's byte order the program, the
// folder, u32 count and the arguments (argv[0] first), u32 count and the "NAME=value" entries; each
// string is a u32 length and that many bytes without NUL.
//
// What survives: a descendant that left the plugin's process group, when the plugin crashes or
// exits without having been told to (once the plugin is gone, macOS names each of its descendants
// responsible for itself, so nothing tells them apart), and one that makes itself responsible for
// itself. Neither ever had a grant of the input method.
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <signal.h>
#include <spawn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <sys/proc_info.h>
#include <sys/wait.h>
#include <unistd.h>

enum { kLifeline = 3, kAnswer = 4 };
enum { kMaxRequest = 1024 * 1024, kMaxStrings = 1024, kMaxProcesses = 16384, kMaxTracked = 1024 };

typedef int (*SetDisclaim)(posix_spawnattr_t*, int);
typedef pid_t (*ResponsibleFor)(pid_t);

static ResponsibleFor responsible_for;

struct Tracked {
    pid_t pid;
    uint64_t seconds;
    uint64_t microseconds;
};
static struct Tracked tracked[kMaxTracked];
static int tracked_count;

static void answer(const char* text) {
    size_t size = strlen(text);
    size_t sent = 0;
    while (sent < size) {
        const ssize_t put = write(kAnswer, text + sent, size - sent);
        if (put < 0 && errno == EINTR) continue;
        if (put <= 0) return;  // nobody listens: the lifeline says the same
        sent += (size_t)put;
    }
}

static int fail(const char* stage, int code) {
    char text[96];
    snprintf(text, sizeof(text), "error %s %d\n", stage, code);
    answer(text);
    return 125;
}

static int read_exactly(void* into, size_t size) {
    size_t got = 0;
    while (got < size) {
        const ssize_t n = read(kLifeline, (char*)into + got, size - got);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return 0;
        got += (size_t)n;
    }
    return 1;
}

// The next string of the request, as a C string made in place (its length prefix leaves the room).
static char* next_string(char** at, const char* end) {
    uint32_t size;
    if ((size_t)(end - *at) < sizeof(size)) return NULL;
    memcpy(&size, *at, sizeof(size));
    char* text = *at + sizeof(size);
    if ((size_t)(end - text) < size || memchr(text, '\0', size) != NULL) return NULL;
    memmove(*at, text, size);
    (*at)[size] = '\0';
    char* result = *at;
    *at = text + size;
    return result;
}

static char** next_list(char** at, const char* end) {
    uint32_t count;
    if ((size_t)(end - *at) < sizeof(count)) return NULL;
    memcpy(&count, *at, sizeof(count));
    *at += sizeof(count);
    if (count > kMaxStrings) return NULL;
    char** list = calloc((size_t)count + 1, sizeof(char*));
    if (!list) return NULL;
    for (uint32_t i = 0; i < count; ++i) {
        list[i] = next_string(at, end);
        if (!list[i]) return NULL;
    }
    return list;
}

static int start_time(pid_t pid, uint64_t* seconds, uint64_t* microseconds) {
    struct proc_bsdinfo info;
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != (int)sizeof(info)) return 0;
    *seconds = info.pbi_start_tvsec;
    *microseconds = info.pbi_start_tvusec;
    return 1;
}

// Notes every process the plugin is responsible for that is not noted yet, and with `stop` stops it
// as it is found. How many were new.
static int note_descendants(pid_t plugin, int stop) {
    static pid_t pids[kMaxProcesses];
    const int count = proc_listallpids(pids, (int)sizeof(pids));
    const pid_t self = getpid();
    int found = 0;
    for (int i = 0; i < count && i < kMaxProcesses; ++i) {
        const pid_t pid = pids[i];
        if (pid <= 1 || pid == self || pid == plugin || responsible_for(pid) != plugin) continue;
        int known = 0;
        for (int t = 0; t < tracked_count && !known; ++t) known = tracked[t].pid == pid;
        if (known || tracked_count == kMaxTracked) continue;
        struct Tracked entry = {pid, 0, 0};
        if (!start_time(pid, &entry.seconds, &entry.microseconds)) continue;
        if (stop) kill(pid, SIGSTOP);
        tracked[tracked_count++] = entry;
        ++found;
    }
    return found;
}

// Only the process that was noted: a pid that was used again is left alone.
static void kill_tracked(void) {
    for (int t = 0; t < tracked_count; ++t) {
        uint64_t seconds, microseconds;
        if (start_time(tracked[t].pid, &seconds, &microseconds) && seconds == tracked[t].seconds &&
            microseconds == tracked[t].microseconds) {
            kill(tracked[t].pid, SIGKILL);
        }
    }
}

static int exit_status(pid_t plugin) {
    int status = 0;
    while (waitpid(plugin, &status, 0) < 0) {
        if (errno != EINTR) return 1;
    }
    if (WIFEXITED(status)) return WEXITSTATUS(status);
    return WIFSIGNALED(status) ? 128 + WTERMSIG(status) : 1;
}

// The input method is gone or wants the plugin gone: all of it, stopped first so that nothing of it
// starts more while it is looked for (a bounded number of passes, not until it gives up).
static int end_all(pid_t plugin) {
    kill(plugin, SIGSTOP);
    kill(-plugin, SIGSTOP);
    // Those noted earlier were running until now.
    for (int t = 0; t < tracked_count; ++t) {
        if (responsible_for(tracked[t].pid) == plugin) kill(tracked[t].pid, SIGSTOP);
    }
    for (int pass = 0; pass < 16 && note_descendants(plugin, 1) > 0; ++pass) {
    }
    kill_tracked();
    kill(-plugin, SIGKILL);
    kill(plugin, SIGKILL);
    return exit_status(plugin);
}

int main(void) {
    // The answer pipe closes with the input method: that must not end the guard before the plugin.
    // The three signals that ask a program to end are taken through the queue below.
    signal(SIGPIPE, SIG_IGN);
    signal(SIGTERM, SIG_IGN);
    signal(SIGINT, SIG_IGN);
    signal(SIGHUP, SIG_IGN);
    fcntl(kLifeline, F_SETFD, FD_CLOEXEC);
    fcntl(kAnswer, F_SETFD, FD_CLOEXEC);

    const int queue = kqueue();
    struct kevent change[4];
    EV_SET(&change[0], SIGTERM, EVFILT_SIGNAL, EV_ADD, 0, 0, NULL);
    EV_SET(&change[1], SIGINT, EVFILT_SIGNAL, EV_ADD, 0, 0, NULL);
    EV_SET(&change[2], SIGHUP, EVFILT_SIGNAL, EV_ADD, 0, 0, NULL);
    if (queue < 0 || kevent(queue, change, 3, NULL, 0, NULL) != 0) return fail("request", errno);

    char magic[4];
    uint32_t size = 0;
    if (!read_exactly(magic, sizeof(magic)) || memcmp(magic, "ZPG1", 4) != 0 ||
        !read_exactly(&size, sizeof(size)) || size == 0 || size > kMaxRequest) {
        return fail("request", EINVAL);
    }
    char* request = malloc((size_t)size + 1);
    if (!request || !read_exactly(request, size)) return fail("request", EINVAL);
    char* at = request;
    const char* end = request + size;
    const char* program = next_string(&at, end);
    const char* folder = program ? next_string(&at, end) : NULL;
    char** arguments = folder ? next_list(&at, end) : NULL;
    char** environment = arguments ? next_list(&at, end) : NULL;
    if (!environment || !arguments[0] || program[0] != '/' || folder[0] != '/') {
        return fail("request", EINVAL);
    }

    const SetDisclaim set_disclaim =
        (SetDisclaim)dlsym(RTLD_DEFAULT, "responsibility_spawnattrs_setdisclaim");
    responsible_for =
        (ResponsibleFor)dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid");
    if (!set_disclaim || !responsible_for) return fail("disclaim", ENOSYS);

    posix_spawnattr_t attributes;
    posix_spawn_file_actions_t actions;
    if (posix_spawnattr_init(&attributes) != 0 || posix_spawn_file_actions_init(&actions) != 0) {
        return fail("spawn", ENOMEM);
    }
    sigset_t every, none;
    sigfillset(&every);
    sigemptyset(&none);
    posix_spawnattr_setsigdefault(&attributes, &every);
    posix_spawnattr_setsigmask(&attributes, &none);
    posix_spawnattr_setpgroup(&attributes, 0);
    int code = posix_spawnattr_setflags(
        &attributes, POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF |
                         POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_START_SUSPENDED);
    for (int fd = 0; fd < 3 && code == 0; ++fd) {
        code = posix_spawn_file_actions_addinherit_np(&actions, fd);
    }
    if (code == 0) code = posix_spawn_file_actions_addchdir_np(&actions, folder);
    if (code != 0) return fail("spawn", code);
    code = set_disclaim(&attributes, 1);
    if (code != 0) return fail("disclaim", code);

    pid_t plugin = 0;
    code = posix_spawn(&plugin, program, &actions, &attributes, arguments, environment);
    if (code != 0) return fail("spawn", code);

    uint64_t seconds = 0, microseconds = 0;
    EV_SET(&change[0], plugin, EVFILT_PROC, EV_ADD, NOTE_EXIT, 0, NULL);
    EV_SET(&change[1], kLifeline, EVFILT_READ, EV_ADD, 0, 0, NULL);
    if (responsible_for(plugin) != plugin || !start_time(plugin, &seconds, &microseconds) ||
        kevent(queue, change, 2, NULL, 0, NULL) != 0) {
        kill(plugin, SIGKILL);  // still suspended: it never ran
        exit_status(plugin);
        return fail("separation", EPERM);
    }
    if (kill(plugin, SIGCONT) != 0) {
        const int failure = errno;
        kill(plugin, SIGKILL);
        exit_status(plugin);
        return fail("spawn", failure);
    }
    char text[96];
    snprintf(text, sizeof(text), "ok %d %llu %llu\n", (int)plugin, (unsigned long long)seconds,
             (unsigned long long)microseconds);
    answer(text);
    // The pipes are the plugin's: their ends must be seen when it closes them.
    const int null = open("/dev/null", O_RDWR);
    for (int fd = 0; fd < 3; ++fd) {
        if (null >= 0) {
            dup2(null, fd);
        } else {
            close(fd);
        }
    }
    if (null > 2) close(null);

    for (;;) {
        struct kevent got;
        const int n = kevent(queue, NULL, 0, &got, 1, NULL);
        if (n < 0 && errno == EINTR) continue;
        if (n < 1) return end_all(plugin);
        if (got.filter == EVFILT_PROC) {
            // Before it is reaped, so that the group's number cannot be another's yet.
            kill(-plugin, SIGKILL);
            const int status = exit_status(plugin);
            kill_tracked();
            return status;
        }
        if (got.filter == EVFILT_SIGNAL) return end_all(plugin);
        char bytes[64];
        const ssize_t read_now = read(kLifeline, bytes, sizeof(bytes));
        if (read_now < 0 && errno == EINTR) continue;
        if (read_now <= 0) return end_all(plugin);
        note_descendants(plugin, 0);
        answer("noted\n");
    }
}
