// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Where the application's own releases are and how they are fetched (check_latest and
// download_installer of update/src/update_http.cc).
//
// Two values of the application, which packaging fills from mac/package/product.env: the address,
// Info.plist ZhiyiUpdateBaseURL, and the public key the manifest is signed with,
// ZhiyiUpdatePublicKey. Either empty or missing (or unusable, PackTrust.releases): this build has no
// updates, and nothing is ever requested. Under the address, which on GitHub is
// <repository>/releases/download/ (a release tagged T has its files under T/):
//   mac/latest-mac.json       the manifest (UpdateManifest.swift), in the release tagged "mac"
//   mac/latest-mac.json.sig   its signature
//   mac-v<version>/<product>-v<version>.pkg
// The key is that of the macOS updates, never the built-in one of the language packs and models.
// The names differ from Windows' latest.json, so a Windows program never reads a macOS release and
// the other way round. They are on GitHub only: the ModelScope mirror (PackSources.swift) has the
// language packs and models, and no macOS manifest.

import Foundation

/// The releases a window can ask. The tests' windows have one of their own.
protocol UpdateFeed: Sendable {
    /// The name the application's packages have (mac/package/product.env PRODUCT_NAME).
    var product: String { get }
    /// The server's name, for the texts that name it.
    var host: String { get }
    /// The web page of a release; nil when the address says nothing about one.
    func page(for release: UpdateRelease) -> URL?
    /// The release the signed manifest names. Throws PackError.
    func latest() async throws -> UpdateRelease
    /// Puts the release's package at `destination`, checked against its size and SHA-256; a partial
    /// download stays at <destination>.part and is resumed. Throws PackError.
    func download(_ release: UpdateRelease, to destination: URL, progress: @escaping PackProgressHandler) async throws
}

struct SignedUpdateFeed: UpdateFeed {
    static let infoKey = "ZhiyiUpdateBaseURL"
    static let publicKeyInfoKey = "ZhiyiUpdatePublicKey"
    static let manifestPath = "mac/latest-mac.json"
    /// CFBundleName of the settings program is <PRODUCT_NAME>Settings (build_settings.sh, build_app.sh).
    static let bundleNameSuffix = "Settings"

    var downloader: PackDownloader
    var product: String

    init(downloader: PackDownloader, product: String) {
        self.downloader = downloader
        self.downloader.acceptLanguage = "*"  // the page says nothing is sent: not the system's languages either
        self.product = product
    }

    /// The feed of a built application; nil when it has no usable address, key, name or version.
    init?(infoDictionary: [String: Any]?) {
        guard let address = infoDictionary?[Self.infoKey] as? String,
              let key = infoDictionary?[Self.publicKeyInfoKey] as? String,
              let trust = PackTrust.releases(at: address, publicKey: key),
              let name = infoDictionary?["CFBundleName"] as? String, name.hasSuffix(Self.bundleNameSuffix),
              let version = infoDictionary?["CFBundleShortVersionString"] as? String,
              ReleaseVersion.isRelease(version) else { return nil }
        let product = String(name.dropLast(Self.bundleNameSuffix.count))
        guard PackManifests.isSafeName(product) else { return nil }
        self.init(downloader: PackDownloader(trust: trust, appVersion: version), product: product)
    }

    private var base: String { downloader.trust.downloadPrefix }

    var host: String {
        let name = URL(string: base)?.host ?? ""
        return name == "github.com" ? "GitHub" : name
    }

    /// GitHub's releases only: <repository>/releases/download/ has <repository>/releases/tag/<tag>.
    func page(for release: UpdateRelease) -> URL? {
        let suffix = "/releases/download/"
        guard base.hasPrefix("https://github.com/"), base.hasSuffix(suffix) else { return nil }
        return URL(string: base.dropLast(suffix.count) + "/releases/tag/" + release.tag)
    }

    func latest() async throws -> UpdateRelease {
        let data = try await downloader.signedManifest(Self.manifestPath)
        guard let release = UpdateRelease.parse(data, base: base, product: product) else { throw PackError.invalid }
        return release
    }

    func download(_ release: UpdateRelease, to destination: URL, progress: @escaping PackProgressHandler) async throws {
        try await downloader.download(release.path, release.packFile, to: destination, progress: progress)
    }
}
