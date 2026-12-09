// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A zip file of a few small entries held in memory (the diagnostics): deflated, or stored when that
// is not smaller, names in UTF-8. No zip64: far below its limits. ZipReader (PackArchive.swift) and
// unzip read it.

import Compression
import Foundation

enum ZipWriter {
    private static let crcTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 != 0 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
        return value
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data { crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }

    /// Raw deflate; nil when it does not make the data smaller.
    private static func deflate(_ data: Data) -> Data? {
        guard data.count > 64 else { return nil }
        var output = Data(count: data.count)
        let written = output.withUnsafeMutableBytes { out in
            data.withUnsafeBytes { input in
                compression_encode_buffer(out.bindMemory(to: UInt8.self).baseAddress!, data.count,
                                          input.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        return written > 0 && written < data.count ? output.prefix(written) : nil
    }

    private static func dosTime(_ date: Date, timeZone: TimeZone) -> (time: UInt16, date: UInt16) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = min(max((c.year ?? 1980) - 1980, 0), 127)
        return (UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2),
                UInt16(year << 9 | (c.month ?? 1) << 5 | (c.day ?? 1)))
    }

    /// nil when there are too many entries or too many bytes for a zip without zip64.
    static func archive(_ entries: [(name: String, data: Data)], date: Date, timeZone: TimeZone = .current) -> Data? {
        guard entries.count < 0xFFFF, entries.reduce(0, { $0 + $1.data.count }) < 0x7FFF_FFFF else { return nil }
        var output = Data()
        var directory = Data()
        let stamp = dosTime(date, timeZone: timeZone)
        func put16(_ value: UInt16, _ data: inout Data) { data.append(contentsOf: [UInt8(value & 0xFF), UInt8(value >> 8)]) }
        func put32(_ value: UInt32, _ data: inout Data) {
            put16(UInt16(value & 0xFFFF), &data)
            put16(UInt16(value >> 16), &data)
        }
        for entry in entries {
            let name = Data(entry.name.utf8)
            let compressed = deflate(entry.data)
            let payload = compressed ?? entry.data
            let crc = crc32(entry.data)
            let offset = UInt32(output.count)
            /// The fields a local header and the directory share.
            func common(_ data: inout Data) {
                put16(20, &data)            // version needed
                put16(0x0800, &data)        // names are UTF-8
                put16(compressed == nil ? 0 : 8, &data)
                put16(stamp.time, &data)
                put16(stamp.date, &data)
                put32(crc, &data)
                put32(UInt32(payload.count), &data)
                put32(UInt32(entry.data.count), &data)
                put16(UInt16(name.count), &data)
                put16(0, &data)             // extra field
            }
            put32(0x0403_4B50, &output)
            common(&output)
            output.append(name)
            output.append(payload)

            put32(0x0201_4B50, &directory)
            put16(0x031E, &directory)       // made by: Unix
            common(&directory)
            put16(0, &directory)            // comment
            put16(0, &directory)            // disk
            put16(0, &directory)            // internal attributes
            put32(0o100644 << 16, &directory)
            put32(offset, &directory)
            directory.append(name)
        }
        let start = UInt32(output.count)
        output.append(directory)
        put32(0x0605_4B50, &output)
        put16(0, &output)
        put16(0, &output)
        put16(UInt16(entries.count), &output)
        put16(UInt16(entries.count), &output)
        put32(UInt32(directory.count), &output)
        put32(start, &output)
        put16(0, &output)
        return output
    }
}
