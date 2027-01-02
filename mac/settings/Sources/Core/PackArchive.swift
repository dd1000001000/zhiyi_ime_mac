// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Offline packages (update/src/update_offline.cc, docs/offline-packages.md, issue #52): a zip with
// a release's signed manifest and the files it lists, or those files downloaded one by one into a
// folder. The signature is checked as for a download, then each file's size and SHA-256 as it is
// copied out. An entry's name is never used as a path: only the names the signed manifest lists are
// looked up, and the manifest allows plain names only.
//
// The zip reader knows what such a package needs: stored and deflated entries, zip64; no
// encryption, no spanned archives. (Windows reads it with miniz.)

import Compression
import Darwin
import Foundation

enum PackageKind: Equatable, Sendable {
    case translator
    case voice(VoiceModelKind)
    case ownVoice
    case glossary
    case uni(UniModelKind)

    static let all: [PackageKind] = [.translator, .voice(.senseVoice), .voice(.qwen), .ownVoice, .glossary,
                                     .uni(.small), .uni(.large)]

    var manifestName: String {
        switch self {
        case .translator: return "translator.json"
        case let .voice(kind): return kind.manifestName
        case .glossary: return "glossary.json"
        case .ownVoice: return SpeakerModel.manifestName
        case let .uni(kind): return kind.manifestName
        }
    }
}

struct OfflinePackage: Sendable {
    var kind: PackageKind
    /// The zip, or the folder that holds the files.
    var location: URL
    var isZip: Bool
    var translator: TranslatorManifest?
    var voice: VoiceManifest?
    var glossaries: [GlossaryPackInfo] = []  // those the package holds
    var uni: UniManifest?

    /// Opens a package: a .zip, a manifest file with its .sig and files beside it, or a folder with
    /// the manifest of one part. `.invalid`: not a package, a bad signature or a listed file that is
    /// missing or of another size (a glossary package may hold some of its packs); `.otherSystem`: the
    /// advanced model's package for Windows, known by its manifest's name; `.unreadable`:
    /// the chosen file cannot be read.
    static func open(_ url: URL, trust: PackTrust) throws -> OfflinePackage {
        var package = OfflinePackage(kind: .translator, location: url, isZip: false)
        var zip: ZipReader?
        var kind: PackageKind
        if PackFiles.isDirectory(url) {
            let found = PackageKind.all.filter { PackFiles.exists(url.appendingPathComponent($0.manifestName)) }
            guard found.count <= 1 else { throw PackError.ambiguous }
            guard let only = found.first else {
                let windows = UniManifest.windowsFileNames.contains { PackFiles.exists(url.appendingPathComponent($0)) }
                throw windows ? PackError.otherSystem : .invalid
            }
            kind = only
        } else {
            guard let descriptor = PackFiles.openRegular(url) else { throw PackError.unreadable }
            close(descriptor)
            if url.pathExtension.lowercased() == "zip" {
                let reader = try ZipReader(url)
                let found = PackageKind.all.filter { reader.entry($0.manifestName) != nil }
                if found.isEmpty, UniManifest.windowsFileNames.contains(where: { reader.entry($0) != nil }) { throw PackError.otherSystem }
                guard found.count == 1 else { throw PackError.invalid }  // one manifest a package
                kind = found[0]
                zip = reader
                package.isZip = true
            } else {
                let name = url.lastPathComponent.lowercased()
                guard let named = PackageKind.all.first(where: { $0.manifestName == name }) else {
                    throw UniManifest.windowsFileNames.contains(name) ? PackError.otherSystem : .invalid
                }
                kind = named
                package.location = url.deletingLastPathComponent()
            }
        }
        package.kind = kind

        func small(_ name: String, limit: Int) throws -> Data {
            if let zip { return try zip.readSmall(name, limit: limit) }
            // By their usual names, also beside a manifest that was chosen itself.
            guard let data = try PackFiles.readSmall(package.location.appendingPathComponent(name), limit: limit) else {
                throw PackError.invalid
            }
            return data
        }
        let manifest = try small(kind.manifestName, limit: PackDownloader.manifestLimit)
        let signature = try small(kind.manifestName + ".sig", limit: PackDownloader.signatureLimit)
        guard trust.verify(manifest, signature: signature) else { throw PackError.invalid }

        func has(_ file: PackFile) -> Bool {
            guard PackManifests.isSafeName(file.file) else { return false }
            if let zip { return zip.entry(file.file)?.size == file.size }
            return PackFiles.size(of: package.location.appendingPathComponent(file.file)) == file.size
        }
        switch kind {
        case .translator:
            // The runtime entry is the Windows program: neither needed nor read.
            guard let parsed = PackManifests.translator(manifest), has(parsed.model) else { throw PackError.invalid }
            package.translator = parsed
        case let .voice(model):
            guard let parsed = PackManifests.voice(manifest, kind: model), parsed.files.allSatisfy(has) else {
                throw PackError.invalid
            }
            package.voice = parsed
        case .ownVoice:
            guard let parsed = PackManifests.speaker(manifest), parsed.files.allSatisfy(has) else { throw PackError.invalid }
            package.voice = parsed
        case .glossary:
            guard let parsed = PackManifests.glossary(manifest) else { throw PackError.invalid }
            package.glossaries = parsed.filter { has($0.packFile) }
            if package.glossaries.isEmpty { throw PackError.invalid }
        case .uni:
            guard let parsed = PackManifests.uni(manifest),
                  ([parsed.base] + parsed.loras.map(\.file) + parsed.licenses).allSatisfy(has) else { throw PackError.invalid }
            package.uni = parsed
        }
        return package
    }

    /// Copies one of the package's files to `destination` (through <destination>.import, so that a
    /// partial download of the same file stays), checking its size and SHA-256.
    func extract(_ file: PackFile, to destination: URL, progress: PackProgressHandler? = nil,
                 freeBytes: (URL) -> UInt64? = { PackFiles.freeBytes(at: $0) }) throws {
        guard PackManifests.isSafeName(file.file) else { throw PackError.invalid }
        if let free = freeBytes(destination.deletingLastPathComponent()), free < file.size {
            throw PackError.disk(ENOSPC)
        }
        let temporary = URL(fileURLWithPath: destination.path + ".import")
        unlink(temporary.path)
        let output = Darwin.open(temporary.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        if output < 0 { throw PackError.disk(errno) }
        var renamed = false
        defer {
            close(output)
            if !renamed { unlink(temporary.path) }
        }
        var done: UInt64 = 0
        var lastReport = ContinuousClock.now
        func accept(_ chunk: UnsafeRawBufferPointer) throws {
            if Task.isCancelled { throw PackError.cancelled }
            if UInt64(chunk.count) > file.size - done { throw PackError.invalid }
            try PackFiles.writeAll(output, chunk)
            done += UInt64(chunk.count)
            let now = ContinuousClock.now
            if now - lastReport >= .milliseconds(100) {
                lastReport = now
                progress?(done, file.size)
            }
        }
        progress?(0, file.size)
        if isZip {
            let zip = try ZipReader(location)
            guard let entry = zip.entry(file.file), entry.size == file.size else { throw PackError.invalid }
            try zip.extract(entry, accept)
        } else {
            guard let input = PackFiles.openRegular(location.appendingPathComponent(file.file)) else { throw PackError.invalid }
            defer { close(input) }
            var buffer = [UInt8](repeating: 0, count: PackFiles.chunkSize)
            while true {
                let count = buffer.withUnsafeMutableBytes { read(input, $0.baseAddress, $0.count) }
                if count < 0 && errno == EINTR { continue }
                if count < 0 { throw PackError.unreadable }
                if count == 0 { break }
                try buffer.withUnsafeBytes { try accept(UnsafeRawBufferPointer(rebasing: $0[0..<count])) }
            }
        }
        progress?(done, file.size)
        guard done == file.size, try PackFiles.sha256(descriptor: output) == file.sha256 else { throw PackError.invalid }
        try PackFiles.flush(output)
        try PackFiles.rename(temporary, to: destination)
        renamed = true
    }
}

/// A zip file's central directory, and its entries' bytes.
final class ZipReader {
    struct Entry: Equatable {
        var method: UInt16
        var flags: UInt16
        var compressedSize: UInt64
        var size: UInt64
        var headerOffset: UInt64
    }

    private static let maxDirectory = 16 * 1024 * 1024

    private let descriptor: Int32
    private let length: UInt64
    private var entries: [[UInt8]: Entry] = [:]

    init(_ url: URL) throws {
        guard let opened = PackFiles.openRegular(url) else { throw PackError.unreadable }
        descriptor = opened
        var info = stat()
        length = fstat(opened, &info) == 0 ? UInt64(info.st_size) : 0
        try readDirectory()  // deinit closes the descriptor, also when this throws
    }

    deinit { close(descriptor) }

    func entry(_ name: String) -> Entry? { entries[Array(name.utf8)] }

    /// A small entry into memory.
    func readSmall(_ name: String, limit: Int) throws -> Data {
        guard let found = entry(name), found.size <= UInt64(limit) else { throw PackError.invalid }
        var data = Data()
        try extract(found) { chunk in
            if data.count + chunk.count > limit { throw PackError.invalid }
            data.append(contentsOf: chunk)
        }
        guard UInt64(data.count) == found.size else { throw PackError.invalid }
        return data
    }

    func extract(_ entry: Entry, _ write: (UnsafeRawBufferPointer) throws -> Void) throws {
        guard entry.flags & 1 == 0 else { throw PackError.invalid }  // encrypted
        let header = try bytes(at: entry.headerOffset, count: 30)
        guard le32(header, 0) == 0x0403_4B50 else { throw PackError.invalid }
        let start = entry.headerOffset + 30 + UInt64(le16(header, 26)) + UInt64(le16(header, 28))
        guard start <= length, entry.compressedSize <= length - start else { throw PackError.invalid }
        var offset = start
        var left = entry.compressedSize
        func next() throws -> [UInt8] {
            let part = try bytes(at: offset, count: Int(min(left, UInt64(PackFiles.chunkSize))))
            offset += UInt64(part.count)
            left -= UInt64(part.count)
            return part
        }
        switch entry.method {
        case 0:
            guard entry.compressedSize == entry.size else { throw PackError.invalid }
            while left > 0 { try next().withUnsafeBytes { try write($0) } }
        case 8:
            // The filter keeps its callback; it is gone before this returns.
            try withoutActuallyEscaping(write) { write in
                var produced: UInt64 = 0
                var failure: Error?
                do {
                    let filter = try OutputFilter(.decompress, using: .zlib) { (data: Data?) in
                        guard let data, failure == nil else { return }
                        produced += UInt64(data.count)
                        do {
                            if produced > entry.size { throw PackError.invalid }
                            try data.withUnsafeBytes { try write($0) }
                        } catch {
                            failure = error
                            throw error
                        }
                    }
                    while left > 0 { try filter.write(Data(try next())) }
                    try filter.finalize()
                } catch {
                    throw failure ?? (error as? PackError) ?? PackError.invalid
                }
                guard produced == entry.size else { throw PackError.invalid }
            }
        default:
            throw PackError.invalid
        }
    }

    private func bytes(at offset: UInt64, count: Int) throws -> [UInt8] {
        guard count >= 0, offset <= length, UInt64(count) <= length - offset else { throw PackError.invalid }
        var out = [UInt8](repeating: 0, count: count)
        var done = 0
        while done < count {
            let got = out.withUnsafeMutableBytes {
                pread(descriptor, $0.baseAddress! + done, count - done, off_t(offset) + off_t(done))
            }
            if got < 0 && errno == EINTR { continue }
            if got <= 0 { throw PackError.unreadable }
            done += got
        }
        return out
    }

    private func le16(_ b: [UInt8], _ at: Int) -> UInt16 { UInt16(b[at]) | UInt16(b[at + 1]) << 8 }
    private func le32(_ b: [UInt8], _ at: Int) -> UInt32 { UInt32(le16(b, at)) | UInt32(le16(b, at + 2)) << 16 }
    private func le64(_ b: [UInt8], _ at: Int) -> UInt64 { UInt64(le32(b, at)) | UInt64(le32(b, at + 4)) << 32 }

    private func readDirectory() throws {
        // The end record is at the end, before a comment of at most 65535 bytes.
        guard length >= 22 else { throw PackError.invalid }
        let tailCount = Int(min(length, 22 + 65535))
        let tail = try bytes(at: length - UInt64(tailCount), count: tailCount)
        var at = tailCount - 22
        while at >= 0 && !(le32(tail, at) == 0x0605_4B50 && Int(le16(tail, at + 20)) == tailCount - at - 22) { at -= 1 }
        guard at >= 0, le16(tail, at + 4) == 0, le16(tail, at + 6) == 0 else { throw PackError.invalid }
        var count = UInt64(le16(tail, at + 10))
        var size = UInt64(le32(tail, at + 12))
        var start = UInt64(le32(tail, at + 16))
        let end = length - UInt64(tailCount - at)
        if count == 0xFFFF || size == 0xFFFF_FFFF || start == 0xFFFF_FFFF {
            guard end >= 20 else { throw PackError.invalid }
            let locator = try bytes(at: end - 20, count: 20)
            guard le32(locator, 0) == 0x0706_4B50 else { throw PackError.invalid }
            let record = try bytes(at: le64(locator, 8), count: 56)
            guard le32(record, 0) == 0x0606_4B50 else { throw PackError.invalid }
            count = le64(record, 32)
            size = le64(record, 40)
            start = le64(record, 48)
        }
        guard size <= UInt64(Self.maxDirectory), count <= 65535 else { throw PackError.invalid }
        let directory = try bytes(at: start, count: Int(size))
        var offset = 0
        for _ in 0..<count {
            guard offset + 46 <= directory.count, le32(directory, offset) == 0x0201_4B50 else { throw PackError.invalid }
            let nameLength = Int(le16(directory, offset + 28))
            let extraLength = Int(le16(directory, offset + 30))
            let commentLength = Int(le16(directory, offset + 32))
            let next = offset + 46 + nameLength + extraLength + commentLength
            guard next <= directory.count else { throw PackError.invalid }
            var entry = Entry(method: le16(directory, offset + 10), flags: le16(directory, offset + 8),
                              compressedSize: UInt64(le32(directory, offset + 20)),
                              size: UInt64(le32(directory, offset + 24)),
                              headerOffset: UInt64(le32(directory, offset + 42)))
            let name = Array(directory[(offset + 46)..<(offset + 46 + nameLength)])
            // zip64: the values that did not fit, in this order, in the extra field 1.
            var extra = offset + 46 + nameLength
            let extraEnd = extra + extraLength
            while extra + 4 <= extraEnd {
                let id = le16(directory, extra)
                let fieldEnd = extra + 4 + Int(le16(directory, extra + 2))
                guard fieldEnd <= extraEnd else { throw PackError.invalid }
                if id == 1 {
                    var value = extra + 4
                    func take(_ current: inout UInt64) throws {
                        guard current == 0xFFFF_FFFF else { return }
                        guard value + 8 <= fieldEnd else { throw PackError.invalid }
                        current = le64(directory, value)
                        value += 8
                    }
                    try take(&entry.size)
                    try take(&entry.compressedSize)
                    try take(&entry.headerOffset)
                }
                extra = fieldEnd
            }
            // Two entries of one name: which one would be meant is a guess.
            guard entries[name] == nil else { throw PackError.invalid }
            entries[name] = entry
            offset = next
        }
    }
}
