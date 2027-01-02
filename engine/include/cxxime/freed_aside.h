// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// For objects that take long to free (a word list of half a million words: a third of a second) and are shared by the
// threads that answer keys: whoever lets go of one last hands it to a thread of the system's pool.
#ifndef CXXIME_FREED_ASIDE_H_
#define CXXIME_FREED_ASIDE_H_

#include <memory>

#ifdef _WIN32
#include <windows.h>
#else
#include <dispatch/dispatch.h>
#endif

namespace cxxime {

template <typename T>
std::shared_ptr<T> freed_aside(std::unique_ptr<T> object) {
    return std::shared_ptr<T>(object.release(), [](T* unused) {
#ifdef _WIN32
        const auto free = [](void* it) -> DWORD {
            delete static_cast<T*>(it);
            return 0;
        };
        if (!QueueUserWorkItem(free, unused, WT_EXECUTELONGFUNCTION)) delete unused;
#else
        // exit() does not wait for the queue: what is not freed by then goes with the process. T's destructor must
        // therefore use no object with a static destructor.
        if (!unused) return;
        dispatch_async_f(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), unused,
                         [](void* it) { delete static_cast<T*>(it); });
#endif
    });
}

}  // namespace cxxime

#endif  // CXXIME_FREED_ASIDE_H_
