// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The two download sources of the language packs and models, GitHub and its ModelScope mirror
// (update/src/update_source.cc of the Windows build): which one a file is asked of first, and what
// is done with an answer. PackDownloader.swift makes the requests; PackTrust.swift has the
// addresses.
//
// The mirror is only another place the same bytes are kept. Its addresses are not signed, so
// nothing is believed because of where it came from: a manifest needs the signature of the built-in
// key from either source, and a file the size and SHA-256 that manifest says.
//
// As on Windows there is no setting. A manifest is asked of both at once and the first valid answer
// wins; its files come from that source first (or from the source of the last finished download),
// and from the other when it fails, lacks the file, answers with something else or is much too slow.

import Foundation

enum PackSource: Sendable, Hashable {
    case gitHub
    case modelScope
}

/// The limits (detail::Tuning of update_source.h; the tests shorten them).
struct PackTuning: Sendable {
    /// For the whole question to both sources for a manifest.
    var probeDeadline: Duration = .seconds(25)
    /// No data for this long ends a request of that question.
    var probeIdleTimeout: TimeInterval = 10
    /// And one of a file, while there is another source to go to.
    var switchIdleTimeout: TimeInterval = 15
    /// A source is too slow when, after `warmup` of its own time, its speed over the last
    /// `slowWindow` is below `slowBytesPerSecond` and the rest would take more than
    /// `slowMinRemaining` at that speed: the download goes to the other source (once).
    var warmup: Duration = .seconds(5)
    var slowWindow: Duration = .seconds(10)
    var slowBytesPerSecond: UInt64 = 256 * 1024
    var slowMinRemaining: Duration = .seconds(30)
    /// Requests again to one source for one file before the other takes over.
    var maxReconnects = 20
}

/// The source of the last download that finished here (session_first of update_source.cc), shared
/// by the copies of one downloader.
final class PackSourceMemory: @unchecked Sendable {
    private let lock = NSLock()
    private var source: PackSource?

    var last: PackSource? { lock.withLock { source } }
    func remember(_ source: PackSource) { lock.withLock { self.source = source } }
}

/// Content-Range: "bytes <first>-<last>/<total>", or "bytes */<total>" (not satisfiable).
struct PackContentRange: Equatable, Sendable {
    var unsatisfied = false
    var first: UInt64 = 0
    var last: UInt64 = 0
    var total: UInt64 = 0

    private static func number(_ text: Substring) -> UInt64? {
        guard !text.isEmpty, text.utf8.count <= 19, text.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
        return UInt64(text)
    }

    static func parse(_ header: String) -> PackContentRange? {
        let text = header.trimmingCharacters(in: .whitespaces)
        guard text.lowercased().hasPrefix("bytes ") else { return nil }
        let rest = text.dropFirst(6).drop { $0 == " " }
        guard let slash = rest.firstIndex(of: "/"), let total = number(rest[rest.index(after: slash)...]) else { return nil }
        let spec = rest[..<slash]
        if spec == "*" { return PackContentRange(unsatisfied: true, total: total) }
        guard let dash = spec.firstIndex(of: "-"), let first = number(spec[..<dash]),
              let last = number(spec[spec.index(after: dash)...]), first <= last, last < total else { return nil }
        return PackContentRange(first: first, last: last, total: total)
    }
}

/// What a download does with the answer to its request from byte `done` of a file of `size` bytes
/// (classify_response).
enum PackReply: Equatable, Sendable {
    case resume         // write the body at `done`
    case restart        // the body is the file from byte 0
    case againFromZero  // a range that does not go on where the part ends
    case complete       // the part is already whole
    case wrongFile      // this source's file is not the signed one (another size)
    case missing        // 404: the source does not have it (yet)
    case busy           // 5xx or 429: it may answer later
    case badSource      // a web page, another status, a malformed range

    static func classify(status: Int, range: PackContentRange?, length: UInt64?, html: Bool,
                         done: UInt64, size: UInt64) -> PackReply {
        if status == 404 { return .missing }
        if (500...599).contains(status) || status == 429 { return .busy }
        if html { return .badSource }  // e.g. a firewall's challenge page served with 200
        if status == 416 {
            if let range, range.unsatisfied, range.total == size, done == size { return .complete }
            return done == 0 ? .badSource : .againFromZero
        }
        // 206, or 200 with a Content-Range (ModelScope answers a range request for a small file so).
        if status == 206 || (status == 200 && range != nil) {
            guard let range, !range.unsatisfied else { return .badSource }
            if range.total != size { return .wrongFile }
            if let length, length != range.last - range.first + 1 { return .badSource }
            if range.first != done { return range.first == 0 ? .restart : .againFromZero }
            return .resume
        }
        if status == 200 {  // the whole file
            if let length, length != size { return .wrongFile }
            return .restart
        }
        return .badSource
    }
}

/// One source of one file in one download.
final class PackCandidate: @unchecked Sendable {
    let source: PackSource
    let url: URL
    var usable = true
    var wrongFile = false
    /// It gave a part of the file at least once in this download.
    var connected = false
    /// It wrote bytes into the part.
    var supplied = false
    var stalls = 0       // failed requests in a row that brought nothing new
    var furthest: UInt64 = 0  // the most of the file a dropped request of this source left
    var reconnects = 0   // requests again after a failure
    /// Its speed over its own time: requests and the waits between them, added up across
    /// reconnections (a source that drops every connection after a few KB is slow too).
    var time: Duration = .zero
    var bytes: UInt64 = 0
    private var samples: [(time: Duration, bytes: UInt64)] = []

    init(source: PackSource, url: URL) {
        self.source = source
        self.url = url
    }

    func sample(window: Duration) {
        samples.append((time, bytes))
        while samples.count > 2 && samples[1].time <= time - window { samples.removeFirst() }
    }

    func tooSlow(remaining: UInt64, _ tuning: PackTuning) -> Bool {
        guard time >= tuning.warmup + tuning.slowWindow, let first = samples.first else { return false }
        let elapsed = Self.seconds(time - first.time)
        guard elapsed > 0 else { return false }
        let speed = Double(bytes - first.bytes) / elapsed
        if speed >= Double(tuning.slowBytesPerSecond) { return false }
        return speed <= 0 || Double(remaining) / speed > Self.seconds(tuning.slowMinRemaining)
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    /// A file's sources in the order they are asked (download_order): the source of the last finished
    /// download, else the one its manifest came from, else GitHub; then the other.
    static func order(gitHub: URL, mirror: URL?, last: PackSource?, checkedFrom: PackSource?) -> [PackCandidate] {
        let first = PackCandidate(source: .gitHub, url: gitHub)
        guard let mirror else { return [first] }
        let second = PackCandidate(source: .modelScope, url: mirror)
        return (last ?? checkedFrom ?? .gitHub) == .gitHub ? [first, second] : [second, first]
    }
}
