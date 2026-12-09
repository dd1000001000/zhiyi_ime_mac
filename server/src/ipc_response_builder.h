// Copyright (c) 2026 CxxIME Contributors. Apache License 2.0.

#ifndef CXXIME_SERVER_IPC_RESPONSE_BUILDER_H_
#define CXXIME_SERVER_IPC_RESPONSE_BUILDER_H_

#include <cxxime/ipc_protocol.h>

#include "session_manager.h"

// Pure function of its arguments, no lock, no shared state (except ExperienceLog::record_error on
// a failed response, which takes its own lock): callable from any thread. On macOS the input method
// process does not need the 256-byte IPCResponse; the key path decodes ProcessKeyResult itself
// (mac/core) on the main thread, and this builder is kept for the protocol size checks.
void fill_process_response(const ProcessKeyResult& result, cxxime::IPCResponse* response);

#endif // CXXIME_SERVER_IPC_RESPONSE_BUILDER_H_
