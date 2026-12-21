// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A release of the application itself: the signed manifest latest-mac.json. The format is that of
// the Windows latest.json (update/include/cxxime/update.h, parse_manifest of
// update/src/update_manifest.cc), signed the same way but with the macOS updates' own key:
//   {"version", "file", "url", "size", "sha256", "published", "notes": {lang}}
// with the macOS installer package as the file: <product>-v<version>.pkg, the name
// mac/package/make_pkg.sh gives it, under <base>mac-v<version>/, the release the tag mac-v<version>
// makes (.github/workflows/macos-release.yml). A Windows manifest names a zhiyi-v<version>-setup.exe
// and the other channel's names another product, so neither is read. A manifest with anything unsafe
// or missing is refused as a whole. mac/release/make_update_manifest.py writes one.

import Foundation

struct UpdateRelease: Equatable, Sendable {
    var version: String
    var file: String
    var size: UInt64
    var sha256: String
    /// "YYYY-MM-DD", or "".
    var published: String
    /// UI language -> release notes.
    var notes: [String: String]

    /// The release of a version is tagged with this and the version.
    static let tagPrefix = "mac-v"

    var packFile: PackFile { PackFile(file: file, size: size, sha256: sha256) }
    var tag: String { Self.tagPrefix + version }
    /// Under the base address.
    var path: String { "\(tag)/\(file)" }

    static func fileName(product: String, version: String) -> String { "\(product)-v\(version).pkg" }

    /// The notes in `language` (other Chinese, as zh-TW: zh-CN), else English, else any
    /// (web_api_basic.cc notes_for).
    func notes(for language: String) -> String {
        let chinese = language.hasPrefix("zh") ? "zh-CN" : language
        for key in [language, chinese, "en-US", "en"] {
            if let text = notes[key], !text.isEmpty { return text }
        }
        for key in notes.keys.sorted() {
            if let text = notes[key], !text.isEmpty { return text }
        }
        return ""
    }

    /// `base` is the address the releases are under (it ends in '/'), `product` the name this
    /// application's packages have.
    static func parse(_ data: Data, base: String, product: String) -> UpdateRelease? {
        guard let members = (try? JSONValue.parse(data))?.objectValue,
              let version = members["version"]?.stringValue, let file = members["file"]?.stringValue,
              let url = members["url"]?.stringValue, let sha = members["sha256"]?.stringValue,
              case let .int(size)? = members["size"], size > 0 else { return nil }
        guard ReleaseVersion.isRelease(version), PackManifests.isSafeName(product),
              file == fileName(product: product, version: version), PackManifests.isSafeName(file),
              sha.utf8.count == 64, sha.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }),
              // Byte for byte: String's == would take canonically equivalent spellings as one.
              url.utf8.elementsEqual("\(base)\(tagPrefix)\(version)/\(file)".utf8) else { return nil }
        var notes: [String: String] = [:]
        for (language, value) in members["notes"]?.objectValue ?? [:] {
            if let text = value.stringValue { notes[language] = text }
        }
        return UpdateRelease(version: version, file: file, size: UInt64(size), sha256: sha,
                             published: members["published"]?.stringValue ?? "", notes: notes)
    }
}
