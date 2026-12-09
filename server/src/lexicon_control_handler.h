// Copyright (c) 2026 CxxIME Contributors. Apache License 2.0.

#ifndef CXXIME_LEXICON_CONTROL_HANDLER_H_
#define CXXIME_LEXICON_CONTROL_HANDLER_H_

#include <string>

class SessionManager;

// A kLexiconRequest payload -> the kLexiconResult payload (false: not a request this handles).
//
// Threads (macOS, where this runs in the input method's process): call it from a worker thread of
// the shell, never the main thread. Queries and edits of the user lexicon take seconds on a big
// dictionary (import_user_dict reads a whole file; add, replace, delete, save and clear flush
// files with F_FULLFSYNC), and no time limit cuts a request short any more. One call at a time is
// enough; calls from several threads are safe as far as SessionManager's own locks are. Nothing
// here holds a lock of its own.
//
// The error_code of the result is an errno value outside Windows: the table is in
// lexicon_control_handler.cc.
bool handle_lexicon_control_request(SessionManager& session_manager,
                                      const std::string& request_payload,
                                      std::string* response_payload);

#endif // CXXIME_LEXICON_CONTROL_HANDLER_H_
