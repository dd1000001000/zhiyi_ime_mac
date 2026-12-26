// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The application's own updates: the manifest, where it comes from, the check on opening and by
// hand, skipping a version, downloading and handing the package to the installer. The releases are
// on a server on 127.0.0.1, signed with a key made for the run (PackTestSupport.swift); nothing is
// ever opened (the installer is a closure of the test).

import Combine
import Darwin
import Foundation

private let product = "ZhiyiTest"
private let current = "1.7.4"
private let manifestPath = "mac/latest-mac.json"
/// A key the application was built with: made for the run, as the one the server signs with.
private let updateKey = TestSigner().publicKey

private func updateManifest(version: String, base: String, data: Data, product name: String = product,
                            file: String? = nil, url: String? = nil, size: Int? = nil, sha: String? = nil,
                            notes: String = #"{"zh-CN":"中文说明","en-US":"English notes"}"#) -> Data {
    let named = file ?? "\(name)-v\(version).pkg"
    return Data(#"""
    {"version": "\#(version)", "file": "\#(named)", "url": "\#(url ?? "\(base)mac-v\(version)/\(named)")",
     "size": \#(size ?? data.count), "sha256": "\#(sha ?? sha256Hex(data))", "published": "2026-12-08", "notes": \#(notes)}

    """#.utf8)
}

/// Runs a release helper of mac/release with `input` as what is typed. HOME and TMPDIR are the test's
/// folder, and product.env the test's own.
private func runHelper(_ program: String, _ arguments: [String], input: String, folder: URL,
                       productEnv: URL) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: program)
    process.arguments = arguments
    process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": folder.path, "TMPDIR": folder.path,
                           "ZHIYI_PRODUCT_ENV": productEnv.path]
    let typed = Pipe(), said = Pipe()
    process.standardInput = typed
    process.standardOutput = said
    process.standardError = said
    do { try process.run() } catch { return (-1, "\(error)") }
    typed.fileHandleForWriting.write(Data(input.utf8))
    try? typed.fileHandleForWriting.close()
    let output = said.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: output, as: UTF8.self))
}

/// What the installer was asked to open, and what the state file said at that moment.
@MainActor
private final class Installer {
    var opened: [URL] = []
    var contents: [Data] = []
    var pendingWhenAsked: [String] = []
    var succeeds = true
    var folders: UpdateFolders?

    func open(_ package: URL) async -> Bool {
        opened.append(package)
        contents.append(readData(package) ?? Data())
        pendingWhenAsked.append(folders?.readState().pendingVersion ?? "?")
        return succeeds
    }
}

private func makeFolders(_ root: URL = makeTemporaryDirectory("update")) -> UpdateFolders {
    UpdateFolders(stateFile: root.appendingPathComponent("support/update-state.json"),
                  downloads: root.appendingPathComponent("caches/updates", isDirectory: true))
}

/// A server with the releases of the application on it, and a window's controller on it.
@MainActor
private struct Bench {
    let release = TestRelease()
    let root = makeTemporaryDirectory("update")
    let folders: UpdateFolders
    let installer = Installer()
    var base: String { release.trust.downloadPrefix }
    var feed: SignedUpdateFeed { SignedUpdateFeed(downloader: release.downloader(), product: product) }

    init() {
        folders = makeFolders(root)
        installer.folders = folders
    }

    func controller(current version: String = current, feed other: (any UpdateFeed)? = nil) -> UpdateController {
        let installer = installer
        return UpdateController(feed: other ?? feed, currentVersion: version, folders: folders,
                                openInstaller: { await installer.open($0) })
    }

    @discardableResult
    func publish(_ version: String, data: Data = testBytes(200_000, seed: 9),
                 notes: String = #"{"zh-CN":"中文说明","en-US":"English notes"}"#) -> Data {
        release.publish(updateManifest(version: version, base: base, data: data, notes: notes), at: manifestPath)
        release.server.put("mac-v\(version)/\(product)-v\(version).pkg", data)
        return data
    }

    func package(_ version: String) -> URL { folders.downloads.appendingPathComponent("\(product)-v\(version).pkg") }
    func paths() -> [String] { release.server.requests.map(\.path) }
}

/// A feed that answers from here, for what a server cannot do.
private struct ScriptedFeed: UpdateFeed {
    var product = "ZhiyiTest"
    var host = "GitHub"
    var latestAnswer: Result<UpdateRelease, PackError>
    /// Writes the destination; it may take its time.
    var write: @Sendable (URL) async throws -> Void = { _ in }

    func page(for release: UpdateRelease) -> URL? { nil }
    func latest() async throws -> UpdateRelease { try latestAnswer.get() }
    func download(_ release: UpdateRelease, to destination: URL, progress: @escaping PackProgressHandler) async throws {
        try await write(destination)
    }
}

private func release(_ version: String, data: Data) -> UpdateRelease {
    UpdateRelease(version: version, file: "\(product)-v\(version).pkg", size: UInt64(data.count), sha256: sha256Hex(data),
                  published: "", notes: [:])
}

@MainActor
private func loadedModel(notify: Bool) async -> ConfigModel {
    let fake = FakeBackend(config: ConfigSchema.defaultDocument().setting(["update", "notify"], to: .bool(notify)))
    let model = ConfigModel(backend: fake)
    await model.load()
    return model
}

@MainActor
private func idle(_ controller: UpdateController) async {
    let ended = await eventually { controller.activity == .idle }
    TestKit.expect(ended, "still \(controller.activity)")
}

@MainActor
func registerUpdateTests() {
    let base = "https://example.org/zhiyi/releases/download/"

    TestKit.test("update manifest: the Windows format with the macOS package") {
        let data = testBytes(1000)
        let good = UpdateRelease.parse(updateManifest(version: "1.8.0", base: base, data: data), base: base, product: product)
        TestKit.expectEqual(good, UpdateRelease(version: "1.8.0", file: "ZhiyiTest-v1.8.0.pkg", size: 1000, sha256: sha256Hex(data),
                                                published: "2026-12-08", notes: ["zh-CN": "中文说明", "en-US": "English notes"]))
        TestKit.expectEqual(good?.path, "mac-v1.8.0/ZhiyiTest-v1.8.0.pkg")
        // Unknown members are ignored; "published" and "notes" are optional; a note that is no text is left out.
        let spare = Data(#"{"version":"1.8.0","file":"ZhiyiTest-v1.8.0.pkg","url":"\#(base)mac-v1.8.0/ZhiyiTest-v1.8.0.pkg","size":5,"sha256":"\#(sha256Hex(data))","extra":1,"notes":{"en-US":7}}"#.utf8)
        TestKit.expectEqual(UpdateRelease.parse(spare, base: base, product: product)?.notes, [:])
        TestKit.expectEqual(UpdateRelease.parse(spare, base: base, product: product)?.published, "")
    }

    TestKit.test("update manifest: anything else is refused") {
        let data = testBytes(10)
        func parse(_ manifest: Data) -> UpdateRelease? { UpdateRelease.parse(manifest, base: base, product: product) }
        func make(version: String = "1.8.0", file: String? = nil, url: String? = nil, size: Int? = nil, sha: String? = nil) -> Data {
            updateManifest(version: version, base: base, data: data, file: file, url: url, size: size, sha: sha)
        }
        TestKit.expect(parse(make()) != nil)
        let bad: [(String, Data)] = [
            ("the Windows installer", make(file: "zhiyi-v1.8.0-setup.exe")),
            ("another product's package", make(file: "ZhiyiIME-v1.8.0.pkg")),
            ("another version's package", make(file: "ZhiyiTest-v1.7.0.pkg")),
            ("not a package", make(file: "ZhiyiTest-v1.8.0.dmg")),
            ("another server", make(url: "https://evil.example/mac-v1.8.0/ZhiyiTest-v1.8.0.pkg")),
            ("another folder", make(url: base + "mac-v1.7.0/ZhiyiTest-v1.8.0.pkg")),
            ("the tag of a Windows release", make(url: base + "v1.8.0/ZhiyiTest-v1.8.0.pkg")),
            ("http", make(url: "http://example.org/zhiyi/releases/download/mac-v1.8.0/ZhiyiTest-v1.8.0.pkg")),
            ("more after the url", make(url: base + "mac-v1.8.0/ZhiyiTest-v1.8.0.pkg?x=1")),
            ("not a version", make(version: "1.8")),
            ("a path in the version", make(version: "1.8.0/../..")),
            ("size 0", make(size: 0)),
            ("a negative size", make(size: -4)),
            ("an upper case hash", make(sha: sha256Hex(data).uppercased())),
            ("a short hash", make(sha: "abcd")),
            ("a size with a point", Data(String(decoding: make(), as: UTF8.self).replacingOccurrences(of: "\"size\": 10", with: "\"size\": 10.0").utf8)),
            ("a size as text", Data(String(decoding: make(), as: UTF8.self).replacingOccurrences(of: "\"size\": 10", with: "\"size\": \"10\"").utf8)),
            ("a list", Data("[1]".utf8)),
            ("not JSON", Data("<html>".utf8)),
        ]
        for (what, manifest) in bad { TestKit.expect(parse(manifest) == nil, what) }
        for member in ["version", "file", "url", "size", "sha256"] {
            let text = String(decoding: make(), as: UTF8.self).replacingOccurrences(of: "\"\(member)\"", with: "\"_\(member)\"")
            TestKit.expect(parse(Data(text.utf8)) == nil, "without \(member)")
        }
        TestKit.expect(UpdateRelease.parse(updateManifest(version: "1.8.0", base: base, data: data, product: "a/b"), base: base,
                                           product: "a/b") == nil, "a product name that is a path")
    }

    TestKit.test("update manifest: notes in the window's language, else English, else any") {
        var item = release("1.8.0", data: Data([1]))
        item.notes = ["zh-CN": "中", "en-US": "en", "fr-FR": "fr"]
        TestKit.expectEqual(item.notes(for: "zh-CN"), "中")
        TestKit.expectEqual(item.notes(for: "ja-JP"), "en")
        item.notes = ["zh-CN": "", "en-US": "en"]
        TestKit.expectEqual(item.notes(for: "zh-CN"), "en", "an empty note is none")
        item.notes = ["fr-FR": "fr", "de-DE": "de"]
        TestKit.expectEqual(item.notes(for: "zh-CN"), "de", "the first by language code, as std::map")
        item.notes = [:]
        TestKit.expectEqual(item.notes(for: "zh-CN"), "")
        // Traditional Chinese: its own notes, else the Simplified ones before English (Windows 1.9.0).
        item.notes = ["zh-CN": "中", "en-US": "en", "zh-TW": "繁"]
        TestKit.expectEqual(item.notes(for: "zh-TW"), "繁")
        item.notes = ["zh-CN": "中", "en-US": "en"]
        TestKit.expectEqual(item.notes(for: "zh-TW"), "中")
        TestKit.expectEqual(item.notes(for: "en-US"), "en")
        item.notes = ["en": "plain", "fr-FR": "fr"]
        TestKit.expectEqual(item.notes(for: "zh-TW"), "plain", "\"en\" as the Windows program reads it")
    }

    TestKit.test("update requests: the program's version and nothing else of this computer, also after a redirect") {
        let bench = Bench()
        let data = bench.publish("1.8.0")
        // GitHub answers with a redirect to its file servers.
        let server = bench.release.server
        let package = "mac-v1.8.0/ZhiyiTest-v1.8.0.pkg"
        server.put("moved", data)
        server.put(package, ServedFile(body: Data(), redirect: bench.base + "moved"))
        let controller = bench.controller()
        await controller.check()?.value
        controller.download()
        await idle(controller)
        TestKit.expectEqual(bench.installer.contents, [data])
        TestKit.expectEqual(bench.paths(), ["/" + manifestPath, "/" + manifestPath + ".sig", "/" + package, "/moved"])
        let allowed: Set<String> = ["host", "user-agent", "accept", "accept-encoding", "accept-language", "cache-control",
                                    "connection", "pragma", "priority"]
        for request in server.requests {
            TestKit.expectEqual(request.headers["accept-language"], "*", request.path)
            TestKit.expectEqual(request.headers["user-agent"], "ZhiyiIME-Update/1.7.4", request.path)
            let extra = Set(request.headers.keys).subtracting(allowed).sorted()
            TestKit.expectEqual(extra, [], request.path)
        }
    }

    TestKit.test("update address: only a plain https address from the Info.plist, with the updates' own key") {
        let trust = PackTrust.releases(at: base, publicKey: updateKey)
        TestKit.expectEqual(trust?.publicKey, updateKey)
        TestKit.expectEqual(trust?.downloadPrefix, base)
        TestKit.expect(trust?.loopbackPort == nil)
        TestKit.expect(trust?.allows(URL(string: "http://127.0.0.1/x")!) == false)
        for bad in ["", "https://", "https:///x/", "http://example.org/", "HTTPS://example.org/", "https://example.org/releases",
                    "https://user@example.org/", "https://example.org/?a=1/", "https://example.org/#a/", "https://example .org/",
                    " https://example.org/", "file:///tmp/", "example.org/", "https://例子.example/"] {
            TestKit.expect(PackTrust.releases(at: bad, publicKey: updateKey) == nil, "accepted \(bad.debugDescription)")
        }
        // No key, an unusable one or the packs' one: no updates. There is no other key to fall back on.
        let packs = PackTrust.builtinPublicKey
        let badKeys: [(String, String)] = [
            ("none", ""), ("not base64", "not a key"), ("too short", Data(repeating: 1, count: 32).base64EncodedString()),
            ("too long", Data(repeating: 1, count: 65).base64EncodedString()),
            ("not a point of the curve", Data(repeating: 0, count: 64).base64EncodedString()),
            ("the key of the packs and models", packs), ("a space before it", " " + updateKey),
        ]
        for (what, key) in badKeys { TestKit.expect(PackTrust.releases(at: base, publicKey: key) == nil, what) }
        TestKit.expectEqual(PackTrust.product.publicKey, packs, "the packs keep trusting their own key")
        func feed(_ change: [String: Any]) -> SignedUpdateFeed? {
            var info: [String: Any] = ["ZhiyiUpdateBaseURL": base, "ZhiyiUpdatePublicKey": updateKey,
                                       "CFBundleName": "ZhiyiDevSettings", "CFBundleShortVersionString": "1.7.4"]
            for (key, value) in change { info[key] = value }
            return SignedUpdateFeed(infoDictionary: info)
        }
        TestKit.expectEqual(feed([:])?.product, "ZhiyiDev")
        TestKit.expectEqual(feed([:])?.downloader.trust.downloadPrefix, base)
        TestKit.expectEqual(feed([:])?.downloader.userAgent, "ZhiyiIME-Update/1.7.4")
        TestKit.expectEqual(feed([:])?.downloader.trust.publicKey, updateKey)
        TestKit.expect(feed(["ZhiyiUpdateBaseURL": ""]) == nil, "no address, no updates")
        TestKit.expect(feed(["ZhiyiUpdatePublicKey": ""]) == nil, "no key, no updates")
        TestKit.expect(feed(["ZhiyiUpdatePublicKey": 5]) == nil)
        TestKit.expect(feed(["ZhiyiUpdatePublicKey": PackTrust.builtinPublicKey]) == nil, "not the packs' key")
        TestKit.expect(SignedUpdateFeed(infoDictionary: ["ZhiyiUpdateBaseURL": base, "CFBundleName": "ZhiyiDevSettings",
                                                         "CFBundleShortVersionString": "1.7.4"]) == nil, "a key that is missing")
        TestKit.expect(feed(["ZhiyiUpdateBaseURL": 5]) == nil)
        TestKit.expect(feed(["ZhiyiUpdateBaseURL": "http://example.org/"]) == nil)
        TestKit.expect(feed(["CFBundleName": "ZhiyiDev"]) == nil, "no product name to expect")
        TestKit.expect(feed(["CFBundleName": "Settings"]) == nil)
        TestKit.expect(feed(["CFBundleShortVersionString": ""]) == nil)
        TestKit.expect(SignedUpdateFeed(infoDictionary: nil) == nil)
        TestKit.expect(SignedUpdateFeed(infoDictionary: [:]) == nil)

        // The names a web page is given: GitHub's releases only.
        let item = release("1.8.0", data: Data([1]))
        let github = feed(["ZhiyiUpdateBaseURL": "https://github.com/someone/project/releases/download/"])
        TestKit.expectEqual(github?.host, "GitHub")
        TestKit.expectEqual(github?.page(for: item)?.absoluteString, "https://github.com/someone/project/releases/tag/mac-v1.8.0")
        TestKit.expectEqual(feed([:])?.host, "example.org")
        TestKit.expect(feed([:])?.page(for: item) == nil, "no page is guessed")
        TestKit.expect(feed(["ZhiyiUpdateBaseURL": "https://github.com.evil.example/a/b/releases/download/"])?.page(for: item) == nil)
    }

    TestKit.test("update build: the address and key are values of the application, and the names are the packaging's") {
        let root = TestKit.repositoryRoot
        let template = readText(root + "/mac/settings/Info.plist.template")
        // Empty in the template, and no placeholder: build_app.sh refuses a placeholder it does not fill.
        TestKit.expect(template.contains("<key>ZhiyiUpdateBaseURL</key><string></string>"))
        TestKit.expect(template.contains("<key>ZhiyiUpdatePublicKey</key><string></string>"))
        TestKit.expect(!template.contains("LSFileQuarantineEnabled"),
                       "a quarantined package would be stopped by Gatekeeper (the signature and hash are what is checked)")
        let script = readText(root + "/mac/settings/build_settings.sh")
        TestKit.expect(script.contains("plutil -replace ZhiyiUpdateBaseURL") && script.contains("get UPDATE_BASE_URL"))
        TestKit.expect(script.contains("plutil -replace ZhiyiUpdatePublicKey") && script.contains("get UPDATE_PUBLIC_KEY"))
        // One rule for what may be built in, asked by both builds.
        for builder in [script, readText(root + "/mac/package/build_app.sh")] {
            for value in ["UPDATE_BASE_URL", "UPDATE_PUBLIC_KEY"] {
                TestKit.expect(builder.range(of: "(product_env.sh\"|\\$product_env\") check \(value) ", options: .regularExpression) != nil,
                               "a build does not ask product_env.sh about \(value)")
            }
        }
        // The releases: tagged as the workflow's tags, in the repository product.env names; the manifest
        // in the release tagged "mac".
        let workflow = readText(root + "/.github/workflows/macos-release.yml")
        TestKit.expectEqual(UpdateRelease.tagPrefix, "mac-v")
        TestKit.expect(workflow.contains("      - \"mac-v*\""), "the workflow's tags")
        let product = readText(root + "/mac/package/product.env").split(separator: "\n").map(String.init)
        TestKit.expect(product.contains("release.UPDATE_BASE_URL=https://github.com/dd1000001000/zhiyi_ime_mac/releases/download/"))
        TestKit.expect(product.contains("release.SOURCE_URL=https://github.com/dd1000001000/zhiyi_ime_mac"))
        TestKit.expect(product.contains("CHANNEL=dev") && !product.contains { $0.hasPrefix("dev.UPDATE") },
                       "a developer build asks for no update")
        TestKit.expect(script.contains(#"@NAME@|${product}Settings|"#), "CFBundleName is <product>Settings")
        TestKit.expect(readText(root + "/mac/package/build_app.sh").contains(#"@NAME@|${PRODUCT_NAME}Settings|"#))
        // Only a test build, which has no llama-server, gets another name (-test).
        let packer = readText(root + "/mac/package/make_pkg.sh").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        TestKit.expect(packer.contains(#"OUT_PKG="$OUT_DIR/$PRODUCT_NAME-v$VERSION$test_suffix.pkg""#),
                       "the package has another name than the manifest may list")
        TestKit.expectEqual(packer.filter { $0.contains("test_suffix=") },
                            ["test_suffix=", #"[ "$CHANNEL" != release ] || test_suffix=-test"#])
        TestKit.expectEqual(UpdateRelease.fileName(product: "P", version: "1.2.3"), "P-v1.2.3.pkg")
        // Never Windows' manifest.
        TestKit.expectEqual(SignedUpdateFeed.manifestPath, "mac/latest-mac.json")
        TestKit.expect(readText(root + "/update/src/update_http.cc").contains("base + \"latest.json\""))
    }

    TestKit.test("update release helpers: a manifest they sign is the one this application accepts") {
        let release = TestKit.repositoryRoot + "/mac/release/"
        let folder = makeTemporaryDirectory("update-helpers")
        let keys = folder.appendingPathComponent("keys")
        let productEnv = folder.appendingPathComponent("product.env")
        writeData(Data("CHANNEL=dev\n".utf8), to: productEnv)
        let password = "test-only-\(UUID().uuidString)"
        let made = runHelper("/bin/bash", [release + "make_update_key.sh", keys.path],
                             input: "\(password)\n\(password)\n", folder: folder, productEnv: productEnv)
        TestKit.expectEqual(made.status, 0, made.output)
        TestKit.expect(!made.output.contains(password), "the password is shown")
        let publicKey = readText(keys.path + "/zhiyi-mac-update.pub").trimmingCharacters(in: .newlines)
        TestKit.expect(readText(keys.path + "/zhiyi-mac-update.key.pem").contains("BEGIN ENCRYPTED PRIVATE KEY"))
        guard let trust = PackTrust.releases(at: base, publicKey: publicKey) else {
            TestKit.expect(false, "the application does not take the key: \(publicKey)")
            return
        }
        writeData(Data("""
        CHANNEL=dev
        release.PRODUCT_NAME=\(product)
        release.UPDATE_BASE_URL=\(base)
        release.UPDATE_PUBLIC_KEY=\(publicKey)

        """.utf8), to: productEnv)
        let package = folder.appendingPathComponent("\(product)-v1.8.0.pkg")
        let data = testBytes(300_000, seed: 21)
        writeData(data, to: package)
        let notes = folder.appendingPathComponent("notes.txt")
        writeData(Data("第一行 \"quoted\"\r\nsecond\n".utf8), to: notes)
        let out = folder.appendingPathComponent("signed")
        let arguments = ["-I", release + "make_update_manifest.py", "--pkg", package.path,
                         "--key", keys.path + "/zhiyi-mac-update.key.pem", "--out", out.path,
                         "--notes-zh", notes.path, "--published", "2026-12-08"]
        let signed = runHelper("/usr/bin/python3", arguments, input: password + "\n", folder: folder, productEnv: productEnv)
        TestKit.expectEqual(signed.status, 0, signed.output)
        TestKit.expect(!signed.output.contains(password), "the password is shown")
        let manifest = readData(out.appendingPathComponent("latest-mac.json")) ?? Data()
        let signature = readData(out.appendingPathComponent("latest-mac.json.sig")) ?? Data()
        TestKit.expect(trust.verify(manifest, signature: signature), "the application refuses the signature")
        TestKit.expect(!PackTrust.product.verify(manifest, signature: signature), "the packs' key accepts it")
        TestKit.expect(!trust.verify(manifest + Data([0x20]), signature: signature))
        TestKit.expectEqual(UpdateRelease.parse(manifest, base: base, product: product),
                            UpdateRelease(version: "1.8.0", file: "\(product)-v1.8.0.pkg", size: UInt64(data.count),
                                          sha256: sha256Hex(data), published: "2026-12-08",
                                          notes: ["zh-CN": "第一行 \"quoted\"\nsecond"]))
        // A wrong password signs nothing.
        PackFiles.remove(out)
        let refused = runHelper("/usr/bin/python3", arguments, input: "not the password\n", folder: folder,
                                productEnv: productEnv)
        TestKit.expect(refused.status != 0 && !PackFiles.exists(out), refused.output)
    }

    TestKit.test("update sources: the installer is only opened, and nothing else can redirect the check") {
        let sources = TestKit.repositoryRoot + "/mac/settings/Sources/"
        let files = PackFiles.names(in: URL(fileURLWithPath: sources + "Core/")).filter { $0.hasPrefix("Update") }
        TestKit.expect(files.count >= 4, "\(files)")
        for file in files {
            let source = readText(sources + "Core/" + file)
            for word in ["ProcessInfo", "getenv", "UserDefaults", "Process(", "posix_spawn", "NSAppleScript", "osascript",
                         "AuthorizationExecute", "NSWorkspace", "removexattr"] {
                TestKit.expect(!source.contains(word), "\(file) has \(word)")
            }
        }
        let app = readText(sources + "App/SettingsApp.swift")
        TestKit.expect(app.contains("/System/Library/CoreServices/Installer.app"))
        TestKit.expect(app.contains("NSWorkspace.shared.open([package], withApplicationAt: application"))
        for word in ["Process(", "/usr/sbin/installer", "osascript", "AuthorizationExecute"] {
            TestKit.expect(!app.contains(word), "the app has \(word)")
        }
        // The window's controller: none with the fake backend, and its address from the Info.plist.
        TestKit.expect(app.contains("feed: fake != nil ? nil : SignedUpdateFeed(infoDictionary: infoDictionary)"))
        TestKit.expect(app.contains("folders: fake != nil ? nil : UpdateFolders.standard("))
        TestKit.expect(app.contains("context.files.updates.open(context.model, router: context.router)"))
        let told = app.range(of: "files.updates.opened(arguments: arguments)")
        let asks = app.range(of: "context.files.updates.open(context.model, router: context.router)")
        TestKit.expect(told != nil && asks != nil && told!.lowerBound < asks!.lowerBound,
                       "the controller learns how the window was opened before it opens")
        TestKit.expect(readText(sources + "App/RootView.swift").contains("case .failed where router.selection == .update: pageView(.update)"))
    }

    TestKit.test("update: a build without an address requests, reads and writes nothing") {
        let bench = Bench()
        writeData(Data(#"{"pending_version":"1.7.4"}"#.utf8), to: bench.folders.stateFile)
        writeData(Data([1]), to: bench.package("1.0.0"))
        let before = packTree(bench.root)
        let feed = SignedUpdateFeed(infoDictionary: ["ZhiyiUpdateBaseURL": "", "CFBundleName": "ZhiyiTestSettings",
                                                     "CFBundleShortVersionString": current])
        TestKit.expect(feed == nil)
        // An address without a key of the updates is no feed either.
        TestKit.expect(SignedUpdateFeed(infoDictionary: ["ZhiyiUpdateBaseURL": "https://example.org/d/", "ZhiyiUpdatePublicKey": "",
                                                         "CFBundleName": "ZhiyiTestSettings",
                                                         "CFBundleShortVersionString": current]) == nil)
        let controller = UpdateController(feed: feed, currentVersion: current, folders: bench.folders, openInstaller: { _ in true })
        let model = await loadedModel(notify: true)
        let router = Router()
        controller.open(model, router: router)
        TestKit.expect(!controller.isAvailable)
        TestKit.expect(controller.check() == nil)
        TestKit.expect(controller.check(automatic: true) == nil)
        TestKit.expect(controller.download() == nil)
        TestKit.expectEqual(controller.activity, .idle)
        TestKit.expect(controller.status == nil && controller.release == nil && controller.prompt == nil)
        TestKit.expectEqual(router.selection, .input, "the first page, unchanged")
        TestKit.expectEqual(packTree(bench.root), before)
        // A window that was given no controller has none either.
        let files = UserFiles(requester: FakeBackend(), staging: StagingArea(root: nil), folders: InMemoryFolderMemory(), model: model)
        TestKit.expect(!files.updates.isAvailable)
    }

    TestKit.test("update: the window the installer opens asks for no version; every other start does") {
        let bench = Bench()
        defer { bench.release.server.stop() }
        bench.publish("1.8.0")
        for arguments in [["app", "--guide"], ["app", "--page", "update", "--guide"]] {
            bench.release.server.forgetRequests()
            let controller = bench.controller()
            controller.opened(arguments: arguments)
            controller.open(await loadedModel(notify: true), router: Router())
            // As long as a check that is made takes here, and then some.
            try? await Task.sleep(nanoseconds: 300_000_000)
            TestKit.expectEqual(bench.paths(), [], "\(arguments)")
            TestKit.expect(controller.release == nil && controller.prompt == nil && controller.activity == .idle, "\(arguments)")
            // What the user asks for by hand is still done.
            await controller.check()?.value
            TestKit.expectEqual(bench.paths(), ["/mac/latest-mac.json", "/mac/latest-mac.json.sig"], "\(arguments)")
        }
        for arguments in [["app"], ["app", "--page", "update"]] {
            bench.release.server.forgetRequests()
            let controller = bench.controller()
            controller.opened(arguments: arguments)
            controller.open(await loadedModel(notify: true), router: Router())
            let checked = await eventually { controller.release != nil }
            TestKit.expect(checked, "\(arguments)")
            TestKit.expectEqual(bench.paths(), ["/mac/latest-mac.json", "/mac/latest-mac.json.sig"], "\(arguments)")
        }
    }

    TestKit.test("update check: by hand, a newer release with its notes; only the macOS manifest is asked for") {
        let bench = Bench()
        defer { bench.release.server.stop() }
        bench.publish("1.8.0")
        let controller = bench.controller()
        let work = controller.check()
        TestKit.expectEqual(controller.activity, .checking)
        TestKit.expectEqual(controller.status?.key, "update.checking")
        TestKit.expect(controller.check() == nil, "one at a time")
        await work?.value
        TestKit.expectEqual(controller.activity, .idle)
        TestKit.expectEqual(controller.release?.version, "1.8.0")
        TestKit.expectEqual(controller.status, .key("update.available_status", args: ["1.8.0"]))
        TestKit.expect(controller.prompt == nil, "no reminder for a check by hand")
        TestKit.expectEqual(bench.paths(), ["/mac/latest-mac.json", "/mac/latest-mac.json.sig"])
        for request in bench.release.server.requests {
            TestKit.expectEqual(request.headers["user-agent"], "ZhiyiIME-Update/1.7.4")
            TestKit.expect(request.headers["cookie"] == nil && request.headers["referer"] == nil
                           && request.headers["authorization"] == nil, "\(request.headers)")
        }
    }

    TestKit.test("update check: what a check by hand says, and the automatic one does not") {
        let bench = Bench()
        defer { bench.release.server.stop() }
        @MainActor func result(_ prepare: () -> Void, automatic: Bool) async -> UpdateController {
            prepare()
            let controller = bench.controller()
            await controller.check(automatic: automatic)?.value
            return controller
        }
        let cases: [(String, () -> Void, LocalText)] = [
            ("the same version", { bench.publish(current) }, .key("update.latest")),
            ("an older version", { bench.publish("1.7.0") }, .key("update.latest")),
            ("a pre-release", { bench.publish("1.9.0-beta.1") }, .key("update.latest")),
            ("no release", { bench.release.server.put(manifestPath, ServedFile(body: Data(), status: 404)) },
             .key("mac.update.not_found_host", args: ["127.0.0.1"])),
            ("a server error", { bench.release.server.put(manifestPath, ServedFile(body: Data(), status: 500)) },
             .key("mac.update.network_failed_host", args: ["127.0.0.1"])),
            ("another key", {
                let data = updateManifest(version: "1.8.0", base: bench.base, data: Data([1]))
                bench.release.server.put(manifestPath, data)
                bench.release.server.put(manifestPath + ".sig", TestSigner().signature(data))
            }, .key("update.invalid")),
            ("changed after signing", {
                bench.publish("1.8.0")
                bench.release.server.put(manifestPath, updateManifest(version: "1.9.0", base: bench.base, data: Data([1])))
            }, .key("update.invalid")),
            ("signed, but a Windows manifest", {
                bench.release.publish(updateManifest(version: "1.8.0", base: bench.base, data: Data([1]),
                                                     file: "zhiyi-v1.8.0-setup.exe"), at: manifestPath)
            }, .key("update.invalid")),
            ("signed, but a package elsewhere", {
                bench.release.publish(updateManifest(version: "1.8.0", base: bench.base, data: Data([1]),
                                                     url: "https://example.org/mac-v1.8.0/ZhiyiTest-v1.8.0.pkg"), at: manifestPath)
            }, .key("update.invalid")),
            ("a huge manifest", {
                bench.release.publish(Data(repeating: 0x20, count: 300_000), at: manifestPath)
            }, .key("update.invalid")),
            ("a redirect elsewhere", {
                bench.release.server.put(manifestPath, ServedFile(body: Data(), redirect: "http://127.0.0.1:1/x"))
            }, .key("mac.update.network_failed_host", args: ["127.0.0.1"])),
        ]
        for (what, prepare, expected) in cases {
            let byHand = await result(prepare, automatic: false)
            TestKit.expectEqual(byHand.status, expected, what)
            TestKit.expect(byHand.release == nil && byHand.prompt == nil, what)
            let quiet = await result(prepare, automatic: true)
            TestKit.expect(quiet.status == nil && quiet.release == nil && quiet.prompt == nil, "\(what): \(String(describing: quiet.status))")
        }
        // The texts that name GitHub are used for GitHub.
        for (error, key) in [(PackError.notFound, "update.not_found"), (.network, "update.network_failed")] {
            let controller = bench.controller(feed: ScriptedFeed(latestAnswer: .failure(error)))
            await controller.check()?.value
            TestKit.expectEqual(controller.status, .key(key))
            TestKit.expectEqual(controller.notifyHint, .key("update.notify_hint"))
        }
        TestKit.expectEqual(bench.controller().notifyHint, .key("mac.update.notify_hint_host", args: ["127.0.0.1"]))
        // A release taken back is no longer offered.
        let controller = bench.controller()
        bench.publish("1.8.0")
        await controller.check()?.value
        TestKit.expect(controller.release != nil)
        bench.publish(current)
        await controller.check()?.value
        TestKit.expect(controller.release == nil)
    }

    TestKit.test("update on opening: only when update.notify says so, once, and only after the configuration came") {
        let bench = Bench()
        defer { bench.release.server.stop() }
        bench.publish("1.8.0")

        let off = bench.controller()
        off.follow(await loadedModel(notify: false))
        try? await Task.sleep(nanoseconds: 50_000_000)
        TestKit.expectEqual(bench.paths(), [], "turned off: nothing is requested")
        TestKit.expect(off.release == nil && off.activity == .idle)

        // The window follows the model before the load, as SettingsApp does.
        let fake = FakeBackend()
        await fake.failLoad(.serverUnavailable)
        let model = ConfigModel(backend: fake)
        let controller = bench.controller()
        let router = Router()
        controller.open(model, router: router)
        await model.load()
        try? await Task.sleep(nanoseconds: 50_000_000)
        TestKit.expectEqual(bench.paths(), [], "without the configuration nothing is requested")
        model.receive(external: ConfigSchema.defaultDocument())
        let offered = await eventually { controller.prompt != nil }
        TestKit.expect(offered, "the default is on")
        TestKit.expectEqual(controller.release?.version, "1.8.0")
        TestKit.expectEqual(controller.prompt?.version, "1.8.0")
        TestKit.expectEqual(bench.paths().count, 2)
        TestKit.expectEqual(router.selection, .input, "a new version does not change the page")
        // Not again: neither for another configuration nor another opening of the window.
        controller.later()
        await fake.failLoad(nil)
        await model.load()
        controller.open(model, router: router)
        try? await Task.sleep(nanoseconds: 50_000_000)
        TestKit.expectEqual(bench.paths().count, 2)
        TestKit.expect(controller.prompt == nil)
    }

    TestKit.test("update reminder: later, skip this version, a newer one, once per start") {
        let bench = Bench()
        defer { bench.release.server.stop() }
        bench.publish("1.8.0")
        @MainActor func opened() async -> UpdateController {
            let controller = bench.controller()
            controller.follow(await loadedModel(notify: true))
            let checked = await eventually { controller.release != nil }
            TestKit.expect(checked)
            return controller
        }
        let first = await opened()
        TestKit.expect(first.prompt != nil)
        first.later()
        TestKit.expect(first.prompt == nil)
        TestKit.expectEqual(bench.folders.readState(), UpdateState(), "later keeps nothing")
        // Only one reminder per start, also when a check finds it again.
        await first.check(automatic: true)?.value
        TestKit.expect(first.prompt == nil)

        let second = await opened()
        second.skip()
        TestKit.expect(second.prompt == nil)
        TestKit.expectEqual(bench.folders.readState(), UpdateState(skippedVersion: "1.8.0"))
        TestKit.expectEqual(readText(bench.folders.stateFile.path), #"{"skipped_version":"1.8.0"}"#)

        let third = await opened()
        TestKit.expect(third.prompt == nil, "the skipped version is not announced")
        TestKit.expectEqual(third.release?.version, "1.8.0", "but the page shows it")
        await third.check()?.value
        TestKit.expectEqual(third.status, .key("update.available_status", args: ["1.8.0"]))

        bench.publish("1.8.1")
        let fourth = await opened()
        TestKit.expectEqual(fourth.prompt?.version, "1.8.1", "a newer one is announced")
    }

    TestKit.test("update download: progress, the checked package goes to the installer, remembered before") {
        let bench = Bench()
        defer { bench.release.server.stop() }
        let data = bench.publish("1.8.0")
        // Older downloads and what is not this program's.
        writeData(Data([1]), to: bench.package("1.7.9"))
        writeData(Data([2]), to: bench.folders.downloads.appendingPathComponent("Other-v1.0.0.pkg"))
        writeData(Data([3]), to: bench.package("1.8.0"))  // a wrong file under the right name
        let controller = bench.controller()
        await controller.check()?.value
        var statuses: [String] = []
        let watching = controller.$status.sink { statuses.append($0?.key ?? "") }
        let work = controller.download()
        TestKit.expectEqual(controller.activity, .downloading)
        TestKit.expect(controller.download() == nil && controller.check() == nil, "busy")
        await work?.value
        watching.cancel()
        TestKit.expectEqual(controller.activity, .idle)
        TestKit.expectEqual(controller.status, .key("mac.update.installer_opened"))
        TestKit.expect(statuses.contains("update.downloading") && statuses.contains("update.starting"), "\(statuses)")
        TestKit.expectEqual(bench.installer.opened, [bench.package("1.8.0")])
        TestKit.expect(bench.installer.contents.first == data, "what was opened is the release's package")
        TestKit.expectEqual(bench.installer.pendingWhenAsked, ["1.8.0"])
        TestKit.expectEqual(controller.done, UInt64(data.count))
        TestKit.expectEqual(packTree(bench.folders.downloads), ["Other-v1.0.0.pkg", "ZhiyiTest-v1.8.0.pkg"])
        TestKit.expectEqual(getxattr(bench.package("1.8.0").path, "com.apple.quarantine", nil, 0, 0, 0), -1, "not quarantined")
        // Again (the user closed the installer): the same file, nothing fetched.
        bench.release.server.forgetRequests()
        await controller.download()?.value
        TestKit.expectEqual(bench.paths(), [])
        TestKit.expectEqual(bench.installer.opened.count, 2)
    }

    TestKit.test("update download: an installer that cannot be opened") {
        let bench = Bench()
        defer { bench.release.server.stop() }
        bench.publish("1.8.0")
        bench.installer.succeeds = false
        let controller = bench.controller()
        await controller.check()?.value
        await controller.download()?.value
        TestKit.expectEqual(controller.status, .key("update.launch_failed"))
        TestKit.expectEqual(bench.folders.readState().pendingVersion, "", "nothing is being installed")
        TestKit.expectEqual(controller.activity, .idle)
    }

    TestKit.test("update download: cancel keeps what is here and goes on from there") {
        let bench = Bench()
        defer { bench.release.server.stop() }
        let data = bench.publish("1.8.0")
        bench.release.server.put("mac-v1.8.0/ZhiyiTest-v1.8.0.pkg", ServedFile(body: data, stallAfter: 70_000))
        let controller = bench.controller()
        await controller.check()?.value
        let work = controller.download()
        let arrived = await eventually(timeout: 10) { PackFiles.size(of: URL(fileURLWithPath: bench.package("1.8.0").path + ".part")) == 70_000 }
        TestKit.expect(arrived)
        controller.press()  // the button says Cancel now
        let stopped = await eventually(timeout: 10) { controller.activity == .idle }
        TestKit.expect(stopped, "the button did not cancel")
        guard stopped else {
            work?.cancel()
            return
        }
        TestKit.expectEqual(controller.status, .key("update.cancelled"))
        TestKit.expectEqual(controller.activity, .idle)
        TestKit.expectEqual(bench.installer.opened, [])
        TestKit.expectEqual(bench.folders.readState().pendingVersion, "")
        TestKit.expectEqual(PackFiles.size(of: URL(fileURLWithPath: bench.package("1.8.0").path + ".part")), 70_000)
        bench.release.server.put("mac-v1.8.0/ZhiyiTest-v1.8.0.pkg", data)
        bench.release.server.forgetRequests()
        await controller.download()?.value
        TestKit.expectEqual(bench.release.server.requests.first?.headers["range"], "bytes=70000-")
        TestKit.expect(bench.installer.contents.first == data)
    }

    TestKit.test("update download: what does not match is deleted and never opened") {
        let bench = Bench()
        defer { bench.release.server.stop() }
        let data = bench.publish("1.8.0")
        let path = "mac-v1.8.0/ZhiyiTest-v1.8.0.pkg"
        @MainActor func run(_ served: ServedFile?) async -> UpdateController {
            if let served { bench.release.server.put(path, served) }
            PackFiles.remove(bench.folders.downloads)
            let controller = bench.controller()
            await controller.check()?.value
            await controller.download()?.value
            return controller
        }
        let wrong = await run(ServedFile(body: testBytes(data.count, seed: 5)))
        TestKit.expectEqual(wrong.status, .key("update.verify_failed"))
        TestKit.expectEqual(wrong.done, 0)
        TestKit.expectEqual(packTree(bench.folders.downloads), [])
        let longer = await run(ServedFile(body: data + Data([0])))
        TestKit.expectEqual(longer.status, .key("update.verify_failed"))
        TestKit.expect(PackFiles.size(of: bench.package("1.8.0")) == nil)
        let gone = await run(ServedFile(body: Data(), status: 404))
        TestKit.expectEqual(gone.status, .key("update.download_failed"))
        TestKit.expectEqual(bench.installer.opened, [])
        TestKit.expectEqual(bench.folders.readState().pendingVersion, "")
    }

    TestKit.test("update download: checked again before the installer, whatever the download said") {
        let bench = Bench()
        let data = testBytes(1000)
        let elsewhere = bench.root.appendingPathComponent("elsewhere.pkg")
        writeData(data, to: elsewhere)
        let writes: [(String, @Sendable (URL) async throws -> Void)] = [
            ("other bytes", { writeData(testBytes(1000, seed: 3), to: $0) }),
            ("shorter", { writeData(data.dropLast(), to: $0) }),
            ("nothing", { _ in }),
            ("a link to a good file", { try FileManager.default.createSymbolicLink(at: $0, withDestinationURL: elsewhere) }),
        ]
        for (what, write) in writes {
            let controller = bench.controller(feed: ScriptedFeed(latestAnswer: .success(release("1.8.0", data: data)), write: write))
            await controller.check()?.value
            await controller.download()?.value
            TestKit.expectEqual(controller.status, .key("update.verify_failed"), what)
            TestKit.expect(!PackFiles.exists(bench.package("1.8.0")), what)
        }
        TestKit.expectEqual(bench.installer.opened, [])
        TestKit.expect(readData(elsewhere) == data, "what a link led to stays")

        // Cancel after the last byte: nothing is opened.
        let late = bench.controller(feed: ScriptedFeed(latestAnswer: .success(release("1.8.0", data: data)), write: { url in
            writeData(data, to: url)
            let deadline = Date().addingTimeInterval(10)  // a cancel that does nothing fails, not hangs
            while !Task.isCancelled && Date() < deadline { try? await Task.sleep(nanoseconds: 1_000_000) }
        }))
        await late.check()?.value
        let work = late.download()
        let there = await eventually { PackFiles.size(of: bench.package("1.8.0")) == 1000 }
        TestKit.expect(there)
        late.cancel()
        await work?.value
        TestKit.expectEqual(late.status, .key("update.cancelled"))
        TestKit.expectEqual(bench.installer.opened, [])
    }

    TestKit.test("update download: links are not written through, and a folder that cannot be made is a disk error") {
        let bench = Bench()
        defer { bench.release.server.stop() }
        let data = bench.publish("1.8.0")
        let victim = bench.root.appendingPathComponent("victim")
        writeData(Data("keep".utf8), to: victim)
        try? FileManager.default.createDirectory(at: bench.folders.downloads, withIntermediateDirectories: true)
        try? FileManager.default.createSymbolicLink(at: bench.package("1.8.0"), withDestinationURL: victim)
        try? FileManager.default.createSymbolicLink(atPath: bench.package("1.8.0").path + ".part", withDestinationPath: victim.path)
        let controller = bench.controller()
        await controller.check()?.value
        await controller.download()?.value
        TestKit.expectEqual(readText(victim.path), "keep")
        TestKit.expect(bench.installer.contents.first == data)

        PackFiles.remove(bench.folders.downloads)
        writeData(Data([1]), to: bench.folders.downloads)  // a file where the folder goes
        await controller.download()?.value
        TestKit.expectEqual(controller.status, .key("update.disk_failed"))
        TestKit.expectEqual(bench.installer.opened.count, 1)
    }

    TestKit.test("update after installing: the next start says so, shows the page and removes the packages") {
        let bench = Bench()
        @MainActor func files() {
            for version in ["1.7.4", "1.8.0", "1.9.0"] { writeData(Data([1]), to: bench.package(version)) }
            writeData(Data([1]), to: URL(fileURLWithPath: bench.package("1.7.0").path + ".part"))
            writeData(Data([1]), to: bench.folders.downloads.appendingPathComponent("Other-v1.0.0.pkg"))
            writeData(Data([1]), to: bench.folders.downloads.appendingPathComponent("ZhiyiTest-vnext.pkg"))
        }
        // The version being installed is this one.
        files()
        bench.folders.writeState(UpdateState(skippedVersion: "1.7.9", pendingVersion: "1.8.0"))
        let updated = bench.controller(current: "1.8.0")
        let router = Router()
        updated.open(await loadedModel(notify: false), router: router)
        TestKit.expectEqual(updated.status, .key("update.updated", args: ["1.8.0"]))
        TestKit.expectEqual(router.selection, .update)
        TestKit.expectEqual(bench.folders.readState(), UpdateState(skippedVersion: "1.7.9"))
        TestKit.expectEqual(packTree(bench.folders.downloads), ["Other-v1.0.0.pkg"])
        // A newer one is still on its way: kept, with its package.
        PackFiles.remove(bench.folders.downloads)
        files()
        bench.folders.writeState(UpdateState(pendingVersion: "1.9.0"))
        let waiting = bench.controller()
        TestKit.expect(!waiting.start())
        TestKit.expect(waiting.status == nil)
        TestKit.expectEqual(bench.folders.readState().pendingVersion, "1.9.0")
        TestKit.expectEqual(packTree(bench.folders.downloads),
                            ["Other-v1.0.0.pkg", "ZhiyiTest-v1.8.0.pkg", "ZhiyiTest-v1.9.0.pkg", "ZhiyiTest-vnext.pkg"])
        // Another one that did not come is forgotten.
        bench.folders.writeState(UpdateState(pendingVersion: "1.7.0"))
        let other = bench.controller()
        TestKit.expect(!other.start())
        TestKit.expectEqual(bench.folders.readState(), UpdateState())
        TestKit.expect(other.status == nil)
        // A state file that says nothing readable.
        writeData(Data("[".utf8), to: bench.folders.stateFile)
        TestKit.expectEqual(bench.folders.readState(), UpdateState())
        // The product's folders are the program's own, apart for each build.
        let standard = UpdateFolders.standard(bundleIdentifier: "io.example.zhiyidev.settings")
        TestKit.expect(standard?.stateFile.path.hasSuffix("/Library/Application Support/io.example.zhiyidev.settings/update-state.json") == true)
        TestKit.expect(standard?.downloads.path.hasSuffix("/Library/Caches/io.example.zhiyidev.settings/updates") == true)
        TestKit.expect(UpdateFolders.standard(bundleIdentifier: nil) == nil)
        TestKit.expect(UpdateFolders.standard(bundleIdentifier: "../x") == nil)
    }
}
