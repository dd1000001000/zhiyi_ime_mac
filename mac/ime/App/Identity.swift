// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Who this build is: read from the Info.plist of the running bundle, which build_app.sh writes from
// mac/package/product.env. Nothing in the Swift sources spells the bundle identifier, the display
// name or the support folder of a channel (developer build, release): switching channel is a
// change of product.env only.

import Foundation

struct ProductIdentity: Sendable {
    /// CFBundleIdentifier.
    var bundleIdentifier: String
    /// InputMethodConnectionName (the Mach service name of the IMKServer).
    var connectionName: String
    /// ZhiyiAppSupportDir: the folder under ~/Library/Application Support.
    var appSupportDirectory: String
    /// ZhiyiDataSubdir: the folder of the dictionaries under Contents/Resources.
    var dataSubdirectory: String
    /// The display name in the current language (CFBundleDisplayName), for messages.
    var displayName: String
    /// ZhiyiControlChannel: the channel of the control socket the settings program talks to
    /// (mac/control, the CHANNEL of product.env). nil when the key is missing: no control server.
    var controlChannel: String? = nil

    /// The identity of `bundle`, or the name of the Info.plist key that is missing.
    static func load(from bundle: Bundle = .main) -> Result<ProductIdentity, IdentityError> {
        func string(_ key: String) -> String? {
            guard let value = bundle.object(forInfoDictionaryKey: key) as? String, !value.isEmpty else {
                return nil
            }
            return value
        }
        guard let bundleIdentifier = bundle.bundleIdentifier, !bundleIdentifier.isEmpty else {
            return .failure(IdentityError(missingKey: "CFBundleIdentifier"))
        }
        guard let connection = string("InputMethodConnectionName") else {
            return .failure(IdentityError(missingKey: "InputMethodConnectionName"))
        }
        guard let support = string("ZhiyiAppSupportDir") else {
            return .failure(IdentityError(missingKey: "ZhiyiAppSupportDir"))
        }
        guard let data = string("ZhiyiDataSubdir") else {
            return .failure(IdentityError(missingKey: "ZhiyiDataSubdir"))
        }
        let name = string("CFBundleDisplayName") ?? string("CFBundleName") ?? bundleIdentifier
        return .success(ProductIdentity(bundleIdentifier: bundleIdentifier, connectionName: connection,
                                        appSupportDirectory: support, dataSubdirectory: data,
                                        displayName: name, controlChannel: string("ZhiyiControlChannel")))
    }

    /// <app>/Contents/Resources/<ZhiyiDataSubdir>.
    func bundledDataDirectory(of bundle: Bundle = .main) -> URL {
        (bundle.resourceURL ?? bundle.bundleURL).appendingPathComponent(dataSubdirectory, isDirectory: true)
    }
}

struct IdentityError: Error, CustomStringConvertible {
    var missingKey: String
    var description: String { "Info.plist key \(missingKey) is missing" }
}

/// Whether the first preferred language is Chinese: the language of the messages the shell shows
/// itself when the engine (which knows the setting ui.language) is not running.
func systemPrefersChinese() -> Bool {
    Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") ?? false
}
