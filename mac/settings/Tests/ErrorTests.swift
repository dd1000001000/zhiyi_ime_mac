// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

import Foundation

@MainActor
func registerErrorTests() {
    func strings(_ language: String) -> UIStrings {
        UIStrings.load(language: language, from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
    }
    func key(_ code: Int32, _ path: String? = nil) -> String {
        ErrorMessages.message(for: .errno(code, path: path)).key
    }

    TestKit.test("errors: errno to message key") {
        TestKit.expectEqual(key(ETIMEDOUT), "error.save_timeout")
        TestKit.expectEqual(key(EAGAIN), "error.save_timeout", "a receive timeout of the socket")
        for code in [ECONNREFUSED, ECONNRESET, ECONNABORTED, ENOTCONN, EPIPE, ESHUTDOWN] {
            TestKit.expectEqual(key(code), "error.server_unavailable", "errno \(code)")
        }
        TestKit.expectEqual(key(ENOENT), "error.server_unavailable", "connect(2) to a socket that is not there")
        TestKit.expectEqual(key(ENOENT, "/x/y"), "mac.error.no_such_file", "a file that is not there")
        TestKit.expectEqual(key(ENOTDIR, "/x/y"), "mac.error.no_such_file")
        TestKit.expectEqual(key(EACCES, "/x"), "mac.error.permission")
        TestKit.expectEqual(key(EPERM, "/x"), "mac.error.permission")
        TestKit.expectEqual(key(EACCES), "mac.error.permission_socket", "no path: the connection")
        TestKit.expectEqual(key(ENOSPC, "/x"), "mac.error.disk_full")
        TestKit.expectEqual(key(EDQUOT, "/x"), "mac.error.disk_full")
        TestKit.expectEqual(key(EROFS, "/x"), "mac.error.read_only_volume")
        TestKit.expectEqual(key(EBUSY, "/x"), "mac.error.busy")
        TestKit.expectEqual(key(ETXTBSY, "/x"), "mac.error.busy")
        TestKit.expectEqual(key(ENAMETOOLONG, "/x"), "mac.error.name_too_long")
        TestKit.expectEqual(key(EIO, "/x"), "mac.error.io")
        TestKit.expectEqual(key(ENXIO, "/x"), "mac.error.io")
        TestKit.expectEqual(key(EINVAL), "mac.error.errno", "anything else: the system's text and the number")
        TestKit.expectEqual(ErrorMessages.message(for: .errno(EINVAL)).args, [String(cString: strerror(EINVAL)), String(EINVAL)])
        TestKit.expectEqual(ErrorMessages.message(for: .errno(ENOSPC, path: "/Users/x/Data")).args, ["/Users/x/Data"])
    }

    TestKit.test("errors: the other errors") {
        TestKit.expectEqual(ErrorMessages.message(for: .timedOut), ErrorMessage(key: "error.save_timeout"))
        TestKit.expectEqual(ErrorMessages.message(for: .serverUnavailable), ErrorMessage(key: "error.server_unavailable"))
        TestKit.expectEqual(ErrorMessages.message(for: .rejected), ErrorMessage(key: "error.save_rejected"))
        TestKit.expectEqual(ErrorMessages.message(for: .fileWrite(path: "/a/b.json")), ErrorMessage(key: "error.save_file", args: ["/a/b.json"]))
        TestKit.expectEqual(ErrorMessages.message(for: .malformedReply("short")), ErrorMessage(key: "mac.error.protocol", args: ["short"]))
    }

    TestKit.test("errors: every errno gives a readable text in both languages") {
        for language in ["zh-CN", "en-US"] {
            let strings = strings(language)
            for code in Int32(1)...Int32(106) {
                for path in [nil, "/Users/test/Library/Application Support/Zhiyi"] as [String?] {
                    let text = ErrorMessages.text(for: SettingsError.errno(code, path: path), strings: strings)
                    TestKit.expect(!text.isEmpty, "errno \(code)")
                    TestKit.expect(!text.contains("{"), "errno \(code) \(language): unfilled placeholder in \(text)")
                    let message = ErrorMessages.message(for: .errno(code, path: path))
                    TestKit.expect(strings.resolution(of: message.key).layer != nil, "no text for \(message.key) in \(language)")
                    if let path, message.args.first == path {
                        TestKit.expect(text.contains(path), "the path is in the text of errno \(code)")
                    }
                }
            }
        }
    }

    TestKit.test("errors: texts for the error types") {
        let en = strings("en-US"), zh = strings("zh-CN")
        TestKit.expect(ErrorMessages.text(for: SettingsError.fileWrite(path: "/a/b.json"), strings: en).contains("/a/b.json"))
        TestKit.expect(ErrorMessages.text(for: SettingsError.errno(ENOSPC, path: "/Volumes/Data"), strings: zh).contains("磁盘已满"))
        TestKit.expect(ErrorMessages.text(for: SettingsError.errno(ENOSPC, path: "/Volumes/Data"), strings: en).contains("/Volumes/Data"))
        TestKit.expect(ErrorMessages.text(for: SettingsError.errno(EINVAL), strings: en).contains(String(cString: strerror(EINVAL))))
        TestKit.expect(ErrorMessages.text(for: SettingsError.errno(EINVAL), strings: en).contains("22"))
        TestKit.expectEqual(ErrorMessages.text(for: CancellationError(), strings: en), en("error.save_timeout"))
        let posix = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        TestKit.expectEqual(ErrorMessages.text(for: posix, strings: en), ErrorMessages.text(for: SettingsError.errno(ENOSPC), strings: en))
        struct Odd: Error, LocalizedError { var errorDescription: String? { "odd thing" } }
        TestKit.expect(ErrorMessages.text(for: Odd(), strings: en).contains("odd thing"))
        TestKit.expect(!ErrorMessages.text(for: SettingsError.timedOut, strings: zh).contains("error."), "not the key")
    }
}
