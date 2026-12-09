// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Links every object of the session libraries into one executable (CMake adds -force_load for each
// library): a symbol that a library needs and no library of the build defines stops the link, not
// a later run of the input method. Calls one function of each so that the link is real.
#include <cstdio>

#include "process_key_dispatch.h"
#include "session_manager.h"

int main() {
    SessionManager sessions;  // no dictionaries: only that the code is all there
    const zhiyi::mac::SessionStart start = zhiyi::mac::start_session(sessions, 0);
    std::printf("session libraries link; a manager without dictionaries makes no session (%u)\n",
                start.session_id);
    return start.session_id == 0 ? 0 : 1;
}
