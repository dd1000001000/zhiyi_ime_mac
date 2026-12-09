// Zhiyi IME patch for llama.cpp (scripts/llama_server_pos). MIT License, as llama.cpp.

#pragma once

// Zhiyi IME, macOS only (included by main.cpp under __APPLE__): the server ends with the input
// method that started it. Windows does this with a job object in the input method; macOS has no
// such thing, so the input method passes its own pid in ZHIYI_PARENT_PID and a thread here waits
// for that process to exit (kqueue, EVFILT_PROC NOTE_EXIT), however it dies, SIGKILL included.
// Without the variable the server runs as it always did.

#include <sys/event.h>
#include <sys/types.h>
#include <unistd.h>

#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <thread>

// Call first in main(), before the model is loaded: a parent that dies during the load ends the
// server too. Ends the process at once when the parent is already gone (status 0) or cannot be
// watched, a value that is no pid included (status 1): a server nothing would end is worse.
inline void zhiyi_watch_parent() {
    const char * value = std::getenv("ZHIYI_PARENT_PID");
    if (!value || !*value) {
        return;
    }

    char * end = nullptr;
    errno = 0;
    const long long number = std::strtoll(value, &end, 10);
    const pid_t pid = static_cast<pid_t>(number);
    if (errno != 0 || end == value || *end != '\0' || number <= 0 || static_cast<long long>(pid) != number) {
        std::fprintf(stderr, "zhiyi: ZHIYI_PARENT_PID is not a process id: %s\n", value);
        _exit(1);
    }

    const int queue = kqueue();
    if (queue < 0) {
        std::fprintf(stderr, "zhiyi: cannot watch the parent: kqueue: %s\n", std::strerror(errno));
        _exit(1);
    }

    struct kevent change;
    EV_SET(&change, pid, EVFILT_PROC, EV_ADD | EV_ENABLE, NOTE_EXIT, 0, nullptr);
    if (kevent(queue, &change, 1, nullptr, 0, nullptr) < 0) {
        if (errno == ESRCH) {
            std::fprintf(stderr, "zhiyi: the parent (pid %lld) is already gone\n", number);
            _exit(0);
        }
        std::fprintf(stderr, "zhiyi: cannot watch the parent (pid %lld): %s\n", number, std::strerror(errno));
        _exit(1);
    }

    std::thread([queue, number] {
        struct kevent event;
        int n;
        do {
            n = kevent(queue, nullptr, 0, &event, 1, nullptr);
        } while ((n < 0 && errno == EINTR) || n == 0);
        // _exit, not exit: other threads are still computing, and the kernel frees everything the
        // process holds (the model's memory, the Metal objects, the port).
        std::fprintf(stderr, "zhiyi: the parent (pid %lld) exited, stopping\n", number);
        _exit(n < 0 ? 1 : 0);
    }).detach();
}
