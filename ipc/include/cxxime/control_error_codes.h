// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the `error_code` of a control result means on macOS. This file holds no code: it is the one
// place the table is written down, for the C++ handlers (server/src) and for the Swift side that
// shows the messages.
//
// The result structs (LexiconControlResult, UserBackupControlResult, WordListControlResult,
// ControlMutationResult, ConfigWriteResult) keep their field, type and wire layout. On Windows the
// field carries a Win32 error code (GetLastError() or a constant of winerror.h). On macOS, where
// nothing crosses a pipe and the result stays in the process, it carries an errno value (<cerrno>)
// at the places where Windows names a Win32 error. 0 is success on both. A binary is one or the
// other, so the two sets never meet; code that compares a code must be written against the table.
//
// Codes of the protocol itself are not Win32 and not errno: the kWordListError* values in
// word_list_control.h are 0x2000000N. They are far above any errno (below 200) and are the same
// on both systems; keep testing them against those names.
//
//   Win32 name (what settings/ compares)      macOS errno      Meaning
//   ERROR_SUCCESS                             0                done
//   ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND,
//   ERROR_OPEN_FAILED                         ENOENT           a file or folder is missing or cannot be
//                                                              opened (the backup to import, the file of a
//                                                              word list to import)
//   ERROR_INVALID_DATA,
//   ERROR_NO_UNICODE_TRANSLATION              EILSEQ           the data is not what it should be (a
//                                                              damaged or foreign backup, a request that
//                                                              cannot be encoded: bad UTF-8, wrong shape).
//                                                              Windows settings tells the two Win32 codes
//                                                              apart (the second is a general failure
//                                                              there); on macOS they are one number
//   ERROR_INVALID_PARAMETER                   EINVAL           an argument is not acceptable
//   ERROR_BUFFER_OVERFLOW                     EOVERFLOW        the request is over CONTROL_MAX_PAYLOAD
//                                                              (a response over it is also EOVERFLOW)
//   ERROR_FILE_TOO_LARGE                      EFBIG            a file over the limit that is read
//   ERROR_NOT_ENOUGH_MEMORY                   ENOMEM           allocation for a large read failed
//   ERROR_ACCESS_DENIED                       EACCES           no permission (macOS: also sandbox)
//   ERROR_WRITE_PROTECT                       EROFS            the folder is read only
//   ERROR_DISK_FULL, ERROR_HANDLE_DISK_FULL   ENOSPC           no room left
//   ERROR_SHARING_VIOLATION,
//   ERROR_LOCK_VIOLATION, ERROR_PIPE_BUSY     EBUSY            in use by another operation
//   ERROR_NOT_READY                           EAGAIN           the engine is not initialized yet: try later
//   ERROR_TIMEOUT, ERROR_SEM_TIMEOUT          ETIMEDOUT        waited too long (never raised in the
//                                                              process: there is no pipe to time out)
//   ERROR_HOTKEY_ALREADY_REGISTERED           EADDRINUSE       the hotkey is taken by another program
//                                                              (a proposal, no existing convention)
//   ERROR_NOT_SUPPORTED                       ENOTSUP          the operation is not available
//   ERROR_REVISION_MISMATCH                   ESTALE           the candidate order changed since the
//                                                              expected_version of the request
//   ERROR_NOT_FOUND                           ENODATA          no such word list, entry or word
//   ERROR_INVALID_HANDLE                      EBADF            the backup service is not set up
//   ERROR_OPERATION_ABORTED                   ECANCELED        a settings request dropped when the writer
//                                                              stopped
//   ERROR_WRITE_FAULT, ERROR_GEN_FAILURE,
//   ERROR_CANNOT_MAKE                         EIO              a write or another step failed and the
//                                                              errno of the failure is not at hand
//
// These are the values the code in server/src sends (the constexpr blocks under #ifndef _WIN32 at
// the top of word_list_service.cc, lexicon_control_handler.cc, user_backup_service.cc,
// config_write_coordinator.cc, config_store.cc): the code and this table must say the same; a
// change of one is a change of the other. ERROR_ACCESS_DENIED is 5 on Windows and EACCES (13) here,
// and 13 is ERROR_INVALID_DATA on Windows: the sets are never mixed.
//
// Rules for the C++ code that fills these fields on macOS:
//  * Prefer the errno the failing call left (platform::read_file and write_file_atomically set it)
//    over the row above; the table is for the places that name a Win32 constant today.
//  * Declare them in the .cc, under #ifndef _WIN32, as locals of the same name as the Win32
//    constants (`constexpr unsigned long ERROR_INVALID_DATA = EILSEQ;`, as shared/src/user_backup.cc
//    does), so the Windows lines stay as they are. Take the values from this table, not new ones.
//  * Never send a value that is not an errno of the table, a kWordListError* value or 0.
//
// The Swift side maps the same numbers to the same messages the Windows settings app picks for the
// Win32 ones (settings/editor_backup.cc, editor_app.cc; the word list panel has a message of its
// own for ERROR_OPEN_FAILED, which is ENOENT here): ENOENT -> missing, EILSEQ -> invalid,
// EADDRINUSE -> hotkey taken, EBUSY / ETIMEDOUT -> busy, EINVAL / EOVERFLOW / EACCES / EROFS /
// ENOSPC / EIO -> the "could not save" family. Values it does not know are shown as a generic
// failure with the number.
#ifndef ZHIYI_CONTROL_ERROR_CODES_H_
#define ZHIYI_CONTROL_ERROR_CODES_H_
#endif  // ZHIYI_CONTROL_ERROR_CODES_H_
