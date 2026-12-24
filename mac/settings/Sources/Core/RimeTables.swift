// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The other dictionaries a Rime dictionary names (import_tables). Since Windows 1.9.3 a word list
// import reads them too, from the folder of the picked file (engine/src/word_list_read.cc
// read_rime_rows). The input method reads the staged copy (Core/StagingArea.swift), so the files
// beside the picked one are copied beside the copy; one that is not there, or that macOS does not
// let this program read, is then named as not found by the input method.
//
// The header is read as engine/src/table_source.cc read_rime_dict_header does; the paths are
// rime_table_path's.

import Foundation

enum RimeTables {
    /// word_list.h kMaxWordListBytes: a dictionary with all its tables.
    static let maxBytes = 64 * 1024 * 1024
    /// The header is looked for in this much of a file.
    static let headerBytes = 1 << 20

    /// The names under import_tables in the header of a .dict.yaml. `dashesNeeded`: a file of another
    /// name is a Rime dictionary only when it starts with "---" (word_list_read.cc parse_bytes).
    static func names(in bytes: [UInt8], dashesNeeded: Bool = false) -> [String] {
        let text = ImportText.decode(bytes).bytes
        let lines = text.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map { $0.last == cr ? $0.dropLast() : $0 }
        guard let first = lines.firstIndex(where: { !isBlank($0, commentAt: $0.first) }) else { return [] }
        let dashes = trim(lines[first]).elementsEqual("---".utf8)
        if dashesNeeded && !dashes { return [] }
        let start = dashes ? first + 1 : first
        let end = lines[start...].firstIndex { trim($0).elementsEqual("...".utf8) }
        // Without "..." a file that starts with "---" is all header, another one has none.
        guard let end = end ?? (dashes ? lines.count : nil) else { return [] }
        return list("import_tables", in: lines[start..<end])
    }

    /// Where the table `name` of the dictionary in `folder` is: beside it or in a sub-folder; nil for a
    /// name that leads elsewhere.
    static func path(_ name: String, in folder: String) -> String? {
        guard !name.isEmpty, !name.utf8.contains(0), !name.contains(".."), !name.contains(":"),
              !name.hasPrefix("/"), !name.hasPrefix("\\") else { return nil }
        return folder + "/" + name + ".dict.yaml"
    }

    /// Copies the tables that `source` names, and the ones those name, beside its staged copy. Throws
    /// WordListRefusal (too large) when they are more than a word list may have; a file that cannot be
    /// read is left out.
    static func stage(namedBy source: URL, beside item: StagingArea.Item) throws {
        let name = source.lastPathComponent.lowercased()
        if name.hasSuffix(".scel") { return }
        let yaml = name.hasSuffix(".yaml") || name.hasSuffix(".yml")
        var total = size(item.path) ?? 0
        func copyTables(of staged: String, dashesNeeded: Bool = false, from: String, to: String) throws {
            for name in names(in: header(of: staged), dashesNeeded: dashesNeeded) {
                guard let original = path(name, in: from), let target = path(name, in: to), let bytes = size(original) else { continue }
                var info = stat()
                if lstat(target, &info) == 0 { continue }  // copied already, or the picked file
                total += bytes
                if total > maxBytes { throw WordListRefusal(code: WordListOps.errorTooLarge) }
                let folder = (target as NSString).deletingLastPathComponent
                do {
                    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                            attributes: [.posixPermissions: 0o700])
                    try StagingArea.copyData(from: original, to: target)
                } catch {
                    continue
                }
                // (a table's own names are looked for beside it)
                try copyTables(of: target, from: (original as NSString).deletingLastPathComponent, to: folder)
            }
        }
        // As paths, not URLs: a name's bytes stay as they are.
        try copyTables(of: item.path, dashesNeeded: !yaml, from: source.deletingLastPathComponent().path,
                       to: (item.path as NSString).deletingLastPathComponent)
    }

    /// The size of a regular file (a link is followed); nil when it is none.
    private static func size(_ path: String) -> Int? {
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return Int(info.st_size)
    }

    /// The start of a file, up to a line's end.
    private static func header(of path: String) -> [UInt8] {
        guard let file = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? file.close() }
        let bytes = [UInt8]((try? file.read(upToCount: headerBytes)) ?? Data())
        guard bytes.count == headerBytes, let end = bytes.lastIndex(of: UInt8(ascii: "\n")) else { return bytes }
        return Array(bytes[...end])
    }

    // MARK: The header's YAML (table_source.cc yaml_list, yaml_value)

    private static let cr = UInt8(ascii: "\r")
    private static let hash = UInt8(ascii: "#")

    private static func trim(_ line: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        func space(_ byte: UInt8) -> Bool { byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") || byte == cr }
        guard let first = line.firstIndex(where: { !space($0) }), let last = line.lastIndex(where: { !space($0) }) else { return [] }
        return line[first...last]
    }

    /// Nothing, or a comment (which starts where `commentAt` was read).
    private static func isBlank(_ line: ArraySlice<UInt8>, commentAt first: UInt8?) -> Bool { first == hash || trim(line).isEmpty }

    private static func value(_ text: ArraySlice<UInt8>) -> [UInt8] {
        var text = trim(text)
        guard let quote = text.first else { return [] }
        if quote != UInt8(ascii: "\""), quote != UInt8(ascii: "'") {
            if let comment = text.indices.dropLast().first(where: { text[$0] == UInt8(ascii: " ") && text[$0 + 1] == hash }) {
                text = trim(text[..<comment])
            }
            return text.first == hash ? [] : Array(text)
        }
        var out: [UInt8] = []
        var i = text.startIndex + 1
        while i < text.endIndex {
            if text[i] == quote { return out }
            if quote == UInt8(ascii: "\""), text[i] == UInt8(ascii: "\\"), i + 1 < text.endIndex { i += 1 }
            out.append(text[i])
            i += 1
        }
        return Array(text)  // no closing quote: as written
    }

    private static func list(_ key: String, in lines: ArraySlice<ArraySlice<UInt8>>) -> [String] {
        var items: [[UInt8]] = []
        var inList = false
        let head = Array((key + ":").utf8)
        for line in lines where !isBlank(line, commentAt: trim(line).first) {
            guard line.first == UInt8(ascii: " ") || line.first == UInt8(ascii: "-") else {
                inList = false
                guard line.starts(with: head) else { continue }
                let scalar = value(line.dropFirst(head.count))
                guard scalar.first == UInt8(ascii: "[") else {
                    inList = scalar.isEmpty
                    continue
                }
                let inside = scalar.dropFirst().prefix { $0 != UInt8(ascii: "]") }
                items += inside.split(separator: UInt8(ascii: ",")).map { value($0) }.filter { !$0.isEmpty }
                continue
            }
            let text = trim(line)
            if inList, text.starts(with: "- ".utf8) { items.append(value(text.dropFirst(2))) }
        }
        return items.map { String(decoding: $0, as: UTF8.self) }
    }
}
