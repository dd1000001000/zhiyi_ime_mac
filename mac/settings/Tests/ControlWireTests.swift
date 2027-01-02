// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The bytes and rules of the control channel without a socket: header layout, the reader's checks,
// payloads, the socket path, the channel, the backoff, the error mapping. The same bytes are
// compared with the C++ code itself in InteropTests.

import Foundation

@MainActor
func registerControlWireTests() {
    TestKit.test("wire: the header is the 28 bytes of control_protocol.h, little-endian") {
        let header = ControlHeader(messageType: 2, payloadSize: 3,
                                   generation: ControlGeneration(epoch: 0x0102_0304_0506_0708, revision: 0x1112_1314_1516_1718))
        TestKit.expectEqual(header.encoded(), [0x47, 0x46, 0x43, 0x43, 0x01, 0x00, 0x02, 0x00, 0x03, 0x00, 0x00, 0x00,
                                               0x08, 0x07, 0x06, 0x05, 0x04, 0x03, 0x02, 0x01,
                                               0x18, 0x17, 0x16, 0x15, 0x14, 0x13, 0x12, 0x11])
        TestKit.expectEqual(ControlWire.headerSize, 28)
        TestKit.expectEqual(ControlWire.maxPayload, 65536)
        let frame = ControlFrame(.patchUserConfig, payload: Array("{}".utf8)).encoded()!
        TestKit.expectEqual(frame, TestFrame.bytes(type: 4, payload: Array("{}".utf8)), "the test's own encoder agrees")
        // Windows 1.9.3 added kMcpRequest and kMcpResult (14, 15); the advanced model's notes are 16 and 17; 20 clears the languages kept per application (1.9.6; 18 and 19 are not used here); 100 to 109 are macOS only (106 and 107: the voice sample, 1.9.5; 108 and 109: the list tools, 1.9.6).
        TestKit.expectEqual(ControlMessageType.allCases.map { Int($0.rawValue) }, Array(1...17) + [20] + Array(100...109),
                            "message types are 1...17, 20 and 100...109, in order")
        TestKit.expectEqual([ControlMessageType.mcpRequest, .mcpResult].map(\.rawValue), [14, 15])
        TestKit.expectEqual([ControlRequestKind.ownVoice.requestType, ControlRequestKind.ownVoice.responseType], [.ownVoiceRequest, .ownVoiceResult])
        TestKit.expectEqual([ControlMessageType.ownVoiceRequest, .ownVoiceResult].map(\.rawValue), [106, 107])
        TestKit.expectEqual([ControlRequestKind.listTools.requestType, ControlRequestKind.listTools.responseType], [.listToolsRequest, .listToolsResult])
        TestKit.expectEqual([ControlRequestKind.clearAppLanguages.requestType, ControlRequestKind.clearAppLanguages.responseType], [.clearAppLanguages, .mutationResult])
        TestKit.expectEqual(ControlRequestKind.mcp.requestType, .mcpRequest)
        TestKit.expectEqual(ControlRequestKind.mcp.responseType, .mcpResult)
    }

    TestKit.test("wire: the reader checks magic, version and size before anything else") {
        func decode(_ bytes: [UInt8]) -> Result<ControlHeader, ControlWireError> { ControlHeader.decode(bytes) }
        TestKit.expectEqual(decode(TestFrame.bytes(type: 2, magic: 0x4343_4646)), .failure(.badMagic(0x4343_4646)))
        TestKit.expectEqual(ControlWireError.badMagic(0).errno, EILSEQ)
        TestKit.expectEqual(decode(TestFrame.bytes(type: 2, version: 0)), .failure(.badVersion(0)))
        TestKit.expectEqual(ControlWireError.badVersion(0).errno, EILSEQ)
        // parse_control_packet takes any version from the minimum on (a newer input method).
        TestKit.expect((try? decode(TestFrame.bytes(type: 2, version: 2)).get()) != nil, "version 2 is read")
        TestKit.expect((try? decode(TestFrame.bytes(type: 2, size: 65536)).get()) != nil, "64 KiB is the limit, included")
        TestKit.expectEqual(decode(TestFrame.bytes(type: 2, size: 65537)), .failure(.payloadTooLarge(65537)))
        TestKit.expectEqual(decode(TestFrame.bytes(type: 2, size: 0xffff_ffff)), .failure(.payloadTooLarge(0xffff_ffff)))
        TestKit.expectEqual(ControlWireError.payloadTooLarge(65537).errno, EOVERFLOW)
        TestKit.expectEqual(decode(Array(TestFrame.bytes(type: 2).prefix(27))), .failure(.badLength(27)))
        let read = try? decode(TestFrame.bytes(type: 9, epoch: 5, revision: 6, size: 7)).get()
        TestKit.expectEqual(read, ControlHeader(messageType: 9, payloadSize: 7, generation: ControlGeneration(epoch: 5, revision: 6)))
    }

    TestKit.test("wire: a packet is its header and exactly its payload") {
        let good = TestFrame.bytes(type: 2, epoch: 1, revision: 2, payload: [1, 2, 3])
        TestKit.expectEqual(try? ControlFrame.parse(good).get(),
                            ControlFrame(rawType: 2, generation: ControlGeneration(epoch: 1, revision: 2), payload: [1, 2, 3]))
        TestKit.expectEqual(ControlFrame.parse(good + [0]), .failure(.badLength(32)))
        TestKit.expectEqual(ControlFrame.parse(Array(good.dropLast())), .failure(.badLength(30)))
        let unknown = try? ControlFrame.parse(TestFrame.bytes(type: 99)).get()
        TestKit.expectEqual(unknown?.rawType, 99)
        TestKit.expect(unknown?.type == nil, "a type of a newer server is kept, not guessed")
        TestKit.expectEqual(ControlFrame(.ping).encoded()?.count, 28)
        TestKit.expectEqual(ControlFrame(.configSnapshot, payload: [UInt8](repeating: 0x20, count: 65536)).encoded()?.count, 65536 + 28)
        TestKit.expect(ControlFrame(.patchUserConfig, payload: [UInt8](repeating: 0x20, count: 65537)).encoded() == nil,
                       "build_control_packet refuses more than 64 KiB")
    }

    TestKit.test("wire: subscribe and mutation result payloads") {
        TestKit.expectEqual(ControlPayload.subscribe(processID: 0x0102_0304), [4, 3, 2, 1, 8, 0, 0, 0])
        TestKit.expectEqual(ControlPayload.subscribe(processID: 7, pointerSize: 4), [7, 0, 0, 0, 4, 0, 0, 0])
        TestKit.expectEqual(ControlMutationResult.decode([1, 0, 0, 0, 0x30, 0, 0, 0]), ControlMutationResult(succeeded: 1, errorCode: 48))
        TestKit.expectEqual(ControlMutationResult.decode([0, 0, 0, 0, 5, 0, 0, 0, 9, 9, 9, 9]), ControlMutationResult(succeeded: 0, errorCode: 5),
                            "a longer (newer) result is read by its first 8 bytes")
        TestKit.expect(ControlMutationResult.decode([1, 0, 0, 0, 0, 0, 0]) == nil, "shorter than the baseline")
        TestKit.expectEqual(ControlMutationResult(succeeded: 1, errorCode: 0x0102_0304).encoded(), [1, 0, 0, 0, 4, 3, 2, 1])
    }

    TestKit.test("wire: the socket path follows control_socket_path") {
        for good in ["dev", "release", "a-1", String(repeating: "x", count: 32), "0"] {
            TestKit.expect(ControlSocketPath.isValidChannel(good), good)
        }
        for bad in ["", String(repeating: "x", count: 33), "Dev", "d_v", "dé", "de v", "dev/", "..", "dev\u{0}"] {
            TestKit.expect(!ControlSocketPath.isValidChannel(bad), "channel \(bad.debugDescription)")
        }
        TestKit.expectEqual(ControlSocketPath.path(channel: "dev", temporaryDirectory: "/var/folders/x/T/"), "/var/folders/x/T/zhiyi-dev.sock")
        TestKit.expectEqual(ControlSocketPath.path(channel: "dev", temporaryDirectory: "/var/folders/x/T"), "/var/folders/x/T/zhiyi-dev.sock")
        TestKit.expect(ControlSocketPath.path(channel: "dev", temporaryDirectory: "var/T") == nil, "a relative folder")
        TestKit.expect(ControlSocketPath.path(channel: "Dev", temporaryDirectory: "/T") == nil)
        // sun_path is 104 bytes with the NUL: a 103-byte path fits, 104 does not.
        let name = "/zhiyi-dev.sock"
        let fits = "/" + String(repeating: "d", count: 103 - name.utf8.count - 1)
        TestKit.expectEqual(ControlSocketPath.path(channel: "dev", temporaryDirectory: fits)?.utf8.count, 103)
        TestKit.expect(ControlSocketPath.path(channel: "dev", temporaryDirectory: fits + "d") == nil, "104 bytes")
        TestKit.expectEqual(ControlSocketPath.split(fits + "d" + name).error, ENAMETOOLONG)
        TestKit.expect(ControlSocketPath.split("/a/b") == ("/a", "b", 0))
        TestKit.expect(ControlSocketPath.split("/b") == ("/", "b", 0))
        for bad in ["a/b", "/a/", "/a/.", "/a/..", "/a/b\u{1}", "/a/b\u{7f}", ""] {
            TestKit.expectEqual(ControlSocketPath.split(bad).error, EINVAL, bad.debugDescription)
        }
        let folder = ControlSocketPath.userTemporaryDirectory()
        TestKit.expect(folder?.hasPrefix("/") == true, "confstr(_CS_DARWIN_USER_TEMP_DIR) gives a folder")
        if let folder {
            TestKit.expectEqual(ControlSocketPath.path(channel: "dev"), ControlSocketPath.path(channel: "dev", temporaryDirectory: folder))
            TestKit.expect(ControlSocketPath.path(channel: "dev")?.hasSuffix("/zhiyi-dev.sock") == true)
        }
    }

    TestKit.test("wire: the channel comes from --control-socket, --channel or the Info.plist, never guessed") {
        let plist: [String: Any] = ["ZhiyiControlChannel": "release"]
        func path(_ arguments: [String], _ info: [String: Any]?) -> String? {
            ControlChannelConfig.socketPath(arguments: arguments, infoDictionary: info, temporaryDirectory: "/T")
        }
        TestKit.expectEqual(path([], plist), "/T/zhiyi-release.sock")
        TestKit.expectEqual(path(["--channel", "dev"], plist), "/T/zhiyi-dev.sock", "--channel wins over the Info.plist")
        TestKit.expectEqual(path(["--control-socket", "/x/y.sock", "--channel", "dev"], plist), "/x/y.sock", "--control-socket wins")
        TestKit.expect(path([], nil) == nil, "no Info.plist key: no channel")
        TestKit.expect(path([], ["ZhiyiControlChannel": "@CHANNEL@"]) == nil, "an unfilled template")
        TestKit.expect(path(["--channel"], plist) == nil, "--channel without a value")
        TestKit.expect(path(["--channel", "Bad"], plist) == nil)
        TestKit.expect(path(["--control-socket", "relative.sock"], plist) == nil)
        TestKit.expect(path(["--control-socket"], plist) == nil)
        TestKit.expectEqual(ControlChannelConfig.infoKey, "ZhiyiControlChannel")
    }

    TestKit.test("wire: Info.plist.template carries the channel under the key the app reads, and the build fills it") {
        let settings = TestKit.repositoryRoot + "/mac/settings/"
        guard let template = try? String(contentsOfFile: settings + "Info.plist.template", encoding: .utf8),
              let script = try? String(contentsOfFile: settings + "build_settings.sh", encoding: .utf8) else {
            return TestKit.fail("Info.plist.template or build_settings.sh not found under \(settings)")
        }
        TestKit.expect(template.contains("<key>\(ControlChannelConfig.infoKey)</key><string>@CHANNEL@</string>"),
                       "the template names the key ControlChannelConfig reads")
        TestKit.expect(script.contains("-e \"s|@CHANNEL@|$channel|\""), "build_settings.sh fills @CHANNEL@")
        TestKit.expect(script.contains("plutil -extract \(ControlChannelConfig.infoKey) raw"), "and checks the key it wrote")
    }

    // The Simplified mode the Caps Lock switch needs, and no other: Mac 1.9.2 (the user's decision)
    // has no input source under Traditional Chinese; Traditional is a language inside Zhiyi.
    TestKit.test("input method: its Info.plist declares the Simplified mode only, no Traditional one") {
        let template = readText(TestKit.repositoryRoot + "/mac/package/Info.plist.template")
        let filled = template.replacingOccurrences(of: "@@BUNDLE_ID@@", with: "x.inputmethod.y")
            .replacingOccurrences(of: "@@[A-Z_]+@@", with: "z", options: .regularExpression)
        let plist = try? PropertyListSerialization.propertyList(from: Data(filled.utf8), format: nil) as? [String: Any]
        let modes = plist?["ComponentInputModeDict"] as? [String: Any]
        let list = modes?["tsInputModeListKey"] as? [String: [String: Any]]
        TestKit.expectEqual(list.map { Set($0.keys) }, ["x.inputmethod.y.Hans"], "one mode, under the bundle identifier")
        TestKit.expectEqual(modes?["tsVisibleInputModeOrderedArrayKey"] as? [String], ["x.inputmethod.y.Hans"])
        let hans = list?["x.inputmethod.y.Hans"]
        TestKit.expectEqual(hans?["TISInputSourceID"] as? String, "x.inputmethod.y.Hans")
        TestKit.expectEqual(hans?["TISIntendedLanguage"] as? String, "zh-Hans")
        TestKit.expectEqual(hans?["tsInputModeScriptKey"] as? String, "smSimpChinese")
        TestKit.expectEqual(hans?["tsInputModeDefaultStateKey"] as? Bool, true, "Simplified: on when the input method is added")
        TestKit.expectEqual(plist?["TISIntendedLanguage"] as? String, "zh-Hans")
        TestKit.expectEqual(plist?["tsInputMethodCharacterRepertoireKey"] as? [String], ["Hans"])
        TestKit.expect(!template.contains(".Hant") && !template.contains("smTradChinese") && !template.contains("menu-hant"),
                       "nothing of a Traditional input mode is left")
    }

    TestKit.test("input method: its Info.plist lets Caps Lock switch to and from ABC") {
        let template = readText(TestKit.repositoryRoot + "/mac/package/Info.plist.template")
        TestKit.expect(firstMatch(#"<key>TICapsLockLanguageSwitchCapable</key>\s*<true/>"#, in: template) != nil,
                       "as Apple's Pinyin declares it: without it the key only locks capitals")
    }

    TestKit.test("wire: the reconnect pause doubles up to the maximum and starts again after a good connection") {
        var options = SocketBackendOptions()
        options.reconnectMin = 0.1
        options.reconnectMax = 2
        var pause = options.reconnectMin
        var waits: [TimeInterval] = []
        for _ in 0..<7 {
            let step = SocketBackend.backoff(current: pause, healthy: false, options: options)
            waits.append(step.wait)
            TestKit.expect(step.next <= options.reconnectMax, "the next pause \(step.next) is never over the maximum")
            pause = step.next
        }
        TestKit.expectEqual(waits.map { ($0 * 1000).rounded() }, [100, 200, 400, 800, 1600, 2000, 2000])
        let healthy = SocketBackend.backoff(current: 2, healthy: true, options: options)
        TestKit.expectEqual(healthy.wait, 0.1, accuracy: 1e-9, "a connection that brought a snapshot starts again")
        TestKit.expectEqual(healthy.next, 0.2, accuracy: 1e-9)
        options.reconnectMax = 0.01
        TestKit.expectEqual(SocketBackend.backoff(current: 5, healthy: false, options: options).wait, 0.1, accuracy: 1e-9,
                            "a maximum below the minimum is the minimum")
    }

    TestKit.test("wire: what a failed connection means to the window") {
        for code in [ENOENT, ECONNREFUSED, EAGAIN] {
            TestKit.expectEqual(SocketBackend.connectionError(code), .serverUnavailable, "errno \(code)")
        }
        TestKit.expectEqual(SocketBackend.connectionError(ETIMEDOUT), .timedOut)
        TestKit.expectEqual(SocketBackend.connectionError(EACCES), .errno(EACCES), "not the user's: the permission text")
        TestKit.expectEqual(ErrorMessages.message(for: SocketBackend.connectionError(EACCES)).key, "mac.error.permission_socket")
        TestKit.expectEqual(ErrorMessages.message(for: SocketBackend.connectionError(ECONNRESET)).key, "error.server_unavailable")
        for code in [EILSEQ, EOVERFLOW] {
            if case .malformedReply = SocketBackend.connectionError(code) {} else { TestKit.fail("errno \(code) is not a protocol error") }
        }
    }

    TestKit.test("errors: result codes of the input method map like the Windows settings program's") {
        func key(_ code: Int32) -> String { ErrorMessages.message(for: .serverError(code)).key }
        TestKit.expectEqual(key(EADDRINUSE), "error.hotkey_taken")
        for code in [ETIMEDOUT, EBUSY, EAGAIN] { TestKit.expectEqual(key(code), "error.save_timeout", "errno \(code)") }
        for code in [EILSEQ, EINVAL, EOVERFLOW] { TestKit.expectEqual(key(code), "error.save_rejected", "errno \(code)") }
        TestKit.expectEqual(key(ECANCELED), "error.server_unavailable")
        TestKit.expectEqual(key(ENOSPC), "mac.error.server")
        TestKit.expectEqual(ErrorMessages.message(for: .serverError(ENOSPC)).args, [String(cString: strerror(ENOSPC)), String(ENOSPC)])
        for language in ["zh-CN", "en-US"] {
            let strings = UIStrings.load(language: language, from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
            for code in Int32(0)...Int32(106) {
                let message = ErrorMessages.message(for: .serverError(code))
                TestKit.expect(strings.resolution(of: message.key).layer != nil, "no text for \(message.key) in \(language)")
                let text = ErrorMessages.text(for: SettingsError.serverError(code), strings: strings)
                TestKit.expect(!text.isEmpty && !text.contains("{"), "code \(code) \(language): \(text)")
            }
            TestKit.expect(ErrorMessages.text(for: SettingsError.serverError(ENOSPC), strings: strings).contains(String(ENOSPC)))
            for key in ["mac.not_running.title", "mac.not_running.detail"] {
                TestKit.expect(strings.resolution(of: key).layer != nil, "\(key) in \(language)")
            }
        }
    }

    TestKit.test("wire: a request result says whether it succeeded") {
        func check(_ text: String) -> SettingsError? {
            do {
                try SocketBackend.checkSucceeded(try JSONValue.parse(text))
                return nil
            } catch {
                return error as? SettingsError
            }
        }
        TestKit.expect(check(#"{"succeeded":true,"error_code":0}"#) == nil)
        TestKit.expectEqual(check(#"{"succeeded":false,"error_code":13}"#), .serverError(13))
        TestKit.expectEqual(check(#"{"succeeded":false,"error_code":0}"#), .rejected)
        if case .malformedReply = check(#"{"error_code":0}"#) {} else { TestKit.fail("no succeeded member") }
        if case .malformedReply = check(#"{"succeeded":1}"#) {} else { TestKit.fail("succeeded must be a boolean") }
    }

    TestKit.test("model: a configuration that arrives while nothing is loaded is the load") {
        let backend = FakeBackend(config: ConfigSchema.defaultDocument())
        await backend.failLoad(.serverUnavailable)
        let model = ConfigModel(backend: backend, scheduler: ManualScheduler())
        let arrived = ConfigSchema.defaultDocument().setting(["theme"], to: .string("moon_dark"))
        model.receive(external: arrived)
        TestKit.expectEqual(model.loadState, .ready, "before any load")
        TestKit.expectEqual(model.document, arrived)
        TestKit.expect(!model.hasUnsavedChanges)
        let failed = ConfigModel(backend: backend, scheduler: ManualScheduler())
        await failed.load()
        TestKit.expectEqual(failed.loadState, .failed(.serverUnavailable))
        failed.receive(external: arrived)
        TestKit.expectEqual(failed.loadState, .ready, "after a failed load")
        TestKit.expectEqual(failed.document, arrived)
        TestKit.expect(failed.set("theme", .string("moon_light")), "and it can be edited")
        TestKit.expectEqual(await backend.receivedPatches.count, 0, "receiving sends nothing back")
    }
}
