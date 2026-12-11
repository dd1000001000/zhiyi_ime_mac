// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Whose manifests are installed and where they come from (update/src/update_crypto.cc,
// update/include/cxxime/update.h of the Windows build): the built-in public key and the releases of
// the Windows repository on GitHub, which also serve the macOS build's language packs and models, and
// the ModelScope mirror of those releases (PackSources.swift). The application's own updates have no
// mirror.
//
// The product has one trust for packs, `PackTrust.product`, and `releases(at:publicKey:)` for the
// application's own updates, with a key of their own that the application was built with: neither
// key does the other's work, and there is no fallback from one to the other. The initializer is
// private, and nothing at run time (no argument, no variable of the environment) gives packs another
// key or address. The tests
// compile the sources with -D ZHIYI_PACK_TEST_TRUST (build_settings.sh, the test program only),
// which adds `PackTrust.testing`: a key of the test and a server on 127.0.0.1, nothing else.

import CryptoKit
import Foundation

struct PackTrust: Sendable {
    /// update/src/update_public_key.inc: ECDSA P-256, X || Y, base64 (a test compares the two).
    static let builtinPublicKey = "EXGlrrap6S2ZfM+12KKnDA4IvYLW0QdbiryYCuyCAbhVvhLjHtk6wkdS1c0Iz0QKBVL/qVkKIDyF6lGkapzKeQ=="
    /// kDownloadPrefix of update.h; the releases tagged "glossary", "translator" and "voice".
    static let releaseDownloads = "https://github.com/dd1000001000/zhiyi_ime/releases/download/"
    /// kOfflinePackagesUrl of update.h: where the offline packages are, for the page's link.
    static let offlinePackagesPage = "https://www.modelscope.cn/models/dd1000001000/zhiyi_packages/files"
    /// kMirrorBase + kMirrorReleasesPath of update.h: the same releases on ModelScope. A manifest is
    /// at the same path as on GitHub; a model's files are in a folder of their manifest's version.
    static let mirrorDownloads = "https://www.modelscope.cn/models/dd1000001000/zhiyi_packages/resolve/master/releases/"

    let publicKey: String
    /// Ends in '/'.
    let downloadPrefix: String
    /// The second source (ends in '/'); nil: there is none.
    let mirrorPrefix: String?
    /// Set only by `testing`: requests go to these ports of 127.0.0.1 and nowhere else.
    let loopbackPort: Int?
    let mirrorLoopbackPort: Int?

    static let product = PackTrust(publicKey: builtinPublicKey, downloadPrefix: releaseDownloads,
                                   mirrorPrefix: mirrorDownloads)

    private init(publicKey: String, downloadPrefix: String, mirrorPrefix: String? = nil, loopbackPort: Int? = nil,
                 mirrorLoopbackPort: Int? = nil) {
        self.publicKey = publicKey
        self.downloadPrefix = downloadPrefix
        self.mirrorPrefix = mirrorPrefix
        self.loopbackPort = loopbackPort
        self.mirrorLoopbackPort = mirrorLoopbackPort
    }

    /// The application's own releases (UpdateFeed.swift): the address and the public key the
    /// application was built with (Info.plist ZhiyiUpdateBaseURL, ZhiyiUpdatePublicKey). nil unless the
    /// address is a plain https address ending in '/' and the key is a P-256 public key that is not the
    /// packs' one; without them there are no updates.
    static func releases(at address: String, publicKey: String) -> PackTrust? {
        guard let point = Data(base64Encoded: publicKey), point.count == 64,
              point != Data(base64Encoded: builtinPublicKey),
              // The x9.63 form (0x04, X, Y): CryptoKit checks there that it is a point of the curve,
              // which it does not for the raw form.
              (try? P256.Signing.PublicKey(x963Representation: Data([4]) + point)) != nil else { return nil }
        guard address.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F }), address.hasPrefix("https://"), address.hasSuffix("/"),
              let parts = URLComponents(string: address), !(parts.host ?? "").isEmpty, parts.user == nil,
              parts.password == nil, parts.query == nil, parts.fragment == nil, URL(string: address) != nil else { return nil }
        return PackTrust(publicKey: publicKey, downloadPrefix: address)
    }

#if ZHIYI_PACK_TEST_TRUST
    static func testing(publicKey: String, port: Int, mirrorPort: Int? = nil) -> PackTrust {
        PackTrust(publicKey: publicKey, downloadPrefix: "http://127.0.0.1:\(port)/",
                  mirrorPrefix: mirrorPort.map { "http://127.0.0.1:\($0)/releases/" }, loopbackPort: port,
                  mirrorLoopbackPort: mirrorPort)
    }
#endif

    /// The address of a release's file, e.g. "glossary/glossary.json".
    func url(_ path: String) -> URL? { URL(string: downloadPrefix + path) }
    /// The same on the mirror; nil without one.
    func mirrorURL(_ path: String) -> URL? { mirrorPrefix.flatMap { URL(string: $0 + path) } }

    /// Whether a request (the first one or a redirect, as GitHub's to its file servers) may go
    /// there: https only; the tests' trust, its own servers only.
    func allows(_ url: URL) -> Bool {
        if let loopbackPort {
            return url.scheme == "http" && url.host == "127.0.0.1"
                && (url.port == loopbackPort || (mirrorLoopbackPort != nil && url.port == mirrorLoopbackPort))
        }
        return url.scheme == "https" && !(url.host ?? "").isEmpty && url.user == nil && url.password == nil
    }

    /// The .sig file's text (base64 of r || s) is a signature of exactly these bytes by the key.
    func verify(_ manifest: Data, signature: Data) -> Bool {
        let space: Set<UInt8> = [0x20, 0x09, 0x0A, 0x0B, 0x0C, 0x0D]
        var text = signature[...]
        while let first = text.first, space.contains(first) { text = text.dropFirst() }
        while let last = text.last, space.contains(last) { text = text.dropLast() }
        guard let raw = Data(base64Encoded: Data(text)), raw.count == 64,
              let point = Data(base64Encoded: publicKey), point.count == 64,
              let key = try? P256.Signing.PublicKey(rawRepresentation: point),
              let parsed = try? P256.Signing.ECDSASignature(rawRepresentation: raw) else { return false }
        return key.isValidSignature(parsed, for: manifest)
    }
}
