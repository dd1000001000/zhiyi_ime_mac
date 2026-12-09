// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What can go wrong between the settings window and the input method, and the words for it.
// The backend (the control socket) reports errors as these values; nothing in
// the window shows an errno number or an English string of the system on its own.

import Foundation

enum SettingsError: Error, Equatable, Sendable {
    /// A system call failed. `path` is the file or folder it was about, when there is one:
    /// without a path the call was about the connection to the input method.
    case errno(Int32, path: String? = nil)
    /// The input method did not answer in time (the settings may have been saved).
    case timedOut
    /// The input method is not running and could not be started.
    case serverUnavailable
    /// The input method got the patch and did not take it.
    case rejected
    /// The input method could not write the settings file.
    case fileWrite(path: String)
    /// The answer was not what the protocol says.
    case malformedReply(String)
    /// The input method answered that it could not do it. The code is an errno value of
    /// ipc/include/cxxime/control_error_codes.h (the error_code of a mutation or request result).
    case serverError(Int32)
    /// "Delete all records": the records that could be reached are deleted; this chosen data
    /// folder cannot be reached, so any records there are still in it.
    case recordsUnreachable(path: String)
    /// The system did not open the folder.
    case cannotOpen(path: String)
}

/// A text key of the strings files and the values for its `{0}`, `{1}` placeholders.
struct ErrorMessage: Equatable, Sendable {
    var key: String
    var args: [String] = []
}

enum ErrorMessages {
    /// The message for `error`, as a key and arguments (so the mapping is tested without any
    /// language). Keys of the Windows files are reused where their text is right for macOS
    /// (`error.save_timeout`, `error.server_unavailable`, `error.save_rejected`, `error.save_file`);
    /// the others are `mac.error.*` of the overlay files.
    static func message(for error: SettingsError) -> ErrorMessage {
        switch error {
        case .timedOut:
            return ErrorMessage(key: "error.save_timeout")
        case .serverUnavailable:
            return ErrorMessage(key: "error.server_unavailable")
        case .rejected:
            return ErrorMessage(key: "error.save_rejected")
        case let .fileWrite(path):
            return ErrorMessage(key: "error.save_file", args: [path])
        case let .malformedReply(detail):
            return ErrorMessage(key: "mac.error.protocol", args: [detail])
        case let .errno(code, path):
            return message(forErrno: code, path: path)
        case let .serverError(code):
            return message(forServerCode: code)
        case let .recordsUnreachable(path):
            return ErrorMessage(key: "mac.privacy.records_unreachable", args: [path])
        case let .cannotOpen(path):
            return ErrorMessage(key: "mac.error.cannot_open", args: [path])
        }
    }

    /// The error code of a result of the input method, mapped as the Windows settings program maps
    /// the Win32 codes (settings/editor_app.cc save_error_message; control_error_codes.h has the
    /// table): the hotkey is taken, busy, not taken, or the system's text and the number.
    static func message(forServerCode code: Int32) -> ErrorMessage {
        switch code {
        case EADDRINUSE:
            return ErrorMessage(key: "error.hotkey_taken")
        case ETIMEDOUT, EBUSY, EAGAIN:
            return ErrorMessage(key: "error.save_timeout")
        case EILSEQ, EINVAL, EOVERFLOW:
            return ErrorMessage(key: "error.save_rejected")
        case ECANCELED:  // dropped because the writer stopped: the input method is quitting
            return ErrorMessage(key: "error.server_unavailable")
        default:
            return ErrorMessage(key: "mac.error.server", args: [String(cString: strerror(code)), String(code)])
        }
    }

    static func message(forErrno code: Int32, path: String?) -> ErrorMessage {
        let location = path ?? ""
        switch code {
        case ETIMEDOUT, EAGAIN:  // EAGAIN: a receive timeout of the socket (SO_RCVTIMEO)
            return ErrorMessage(key: "error.save_timeout")
        case ECONNREFUSED, ECONNRESET, ECONNABORTED, ENOTCONN, EPIPE, ESHUTDOWN:
            return ErrorMessage(key: "error.server_unavailable")
        case ENOENT where path == nil:  // connect(2) to a socket that is not there
            return ErrorMessage(key: "error.server_unavailable")
        case ENOENT, ENOTDIR:
            return ErrorMessage(key: "mac.error.no_such_file", args: [location])
        case EACCES, EPERM:
            return ErrorMessage(key: path == nil ? "mac.error.permission_socket" : "mac.error.permission", args: [location])
        case ENOSPC, EDQUOT:
            return ErrorMessage(key: "mac.error.disk_full", args: [location])
        case EROFS:
            return ErrorMessage(key: "mac.error.read_only_volume", args: [location])
        case EBUSY, ETXTBSY:
            return ErrorMessage(key: "mac.error.busy", args: [location])
        case ENAMETOOLONG:
            return ErrorMessage(key: "mac.error.name_too_long", args: [location])
        case EIO, ENXIO, ENODEV:
            return ErrorMessage(key: "mac.error.io", args: [location])
        default:
            // Anything else: the system's own text and the number, for the log and the bug report.
            let text = String(cString: strerror(code))
            return ErrorMessage(key: "mac.error.errno", args: [text, String(code)])
        }
    }

    /// The text to show.
    static func text(for error: Error, strings: UIStrings) -> String {
        let message: ErrorMessage
        if let known = error as? SettingsError {
            message = self.message(for: known)
        } else if error is CancellationError {
            message = ErrorMessage(key: "error.save_timeout")
        } else {
            let ns = error as NSError
            if ns.domain == NSPOSIXErrorDomain {
                message = self.message(forErrno: Int32(truncatingIfNeeded: ns.code), path: nil)
            } else {
                message = ErrorMessage(key: "mac.error.unknown", args: [ns.localizedDescription])
            }
        }
        return strings.format(message.key, message.args)
    }
}
