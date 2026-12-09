// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The trial of the SenseVoice model (voice::time_recognition, engine/src/voice_recognizer.cc, on
// the CPU): the model is loaded in zhiyi-asr-worker and recognizes a computed, voice-like sound
// four times; the median of the last three is the time, and a model that cannot do that does not
// run. Nothing is recorded and the microphone is not touched. The frames between the two are
// mac/voice/asr_protocol.h, the way of starting the worker and the waits those of
// mac/voice/remote_recognizer.cc.

import Darwin
import Foundation

enum SpeechTrial {
    struct Limits: Sendable {
        var load: Double = 60
        var request: Double = 20
        var perAudioSecond: Double = 1
    }

    private static let sampleRate = 16000
    private static let seconds = 5

    /// A buzz around 150 Hz whose loudness and pitch wander, with a little noise (the time depends
    /// on the length, not on what is said).
    static func sound() -> [Float] {
        var out = [Float](repeating: 0, count: seconds * sampleRate)
        var seed: UInt32 = 12345
        var phase = 0.0
        for i in out.indices {
            let t = Double(i) / Double(sampleRate)
            phase += 2.0 * Double.pi * (150.0 + 40.0 * sin(2.0 * Double.pi * 0.7 * t)) / Double(sampleRate)
            seed = seed &* 1664525 &+ 1013904223
            let noise = (Double(seed >> 8) / Double(1 << 24) - 0.5) * 0.02
            let loudness = 0.5 + 0.5 * sin(2.0 * Double.pi * 3.0 * t)
            out[i] = Float(0.2 * loudness * (sin(phase) + 0.5 * sin(2.0 * phase)) + noise)
        }
        return out
    }

    /// Milliseconds a recognition of `seconds` of it takes; 0: the model does not run.
    static func run(worker: URL, model: URL, tokens: URL, limits: Limits = Limits()) -> Double {
        guard let process = Worker(worker) else { return 0 }
        defer { process.end() }
        var load = Data()
        append(&load, UInt32(0))  // SenseVoice
        append(&load, UInt32(max(1, min(4, ProcessInfo.processInfo.processorCount / 2))))
        append(&load, UInt32(bitPattern: -1))  // the CPU
        append(&load, UInt32(2))
        for file in [model, tokens] {
            let path = Data(file.path.utf8)
            append(&load, UInt32(path.count))
            load.append(path)
        }
        guard process.call(type: 1, body: load, timeout: limits.load) else { return 0 }

        let sound = Self.sound()
        var times: [Double] = []
        for run in 0 ..< 4 {
            // Every recording has a length of its own, as speech would.
            let length = run == 0 ? sound.count * 3 / 5 : sound.count - (3 - run) * sampleRate * 2 / 5
            var body = Data()
            append(&body, UInt32(0))  // the language: found by itself
            append(&body, UInt32(1))  // numbers as digits
            append(&body, UInt32(length))
            sound.withUnsafeBytes { body.append(contentsOf: $0.prefix(length * MemoryLayout<Float>.size)) }
            let start = trialClock()
            let allowed = limits.request + limits.perAudioSecond * Double(length / sampleRate)
            guard process.call(type: 2, body: body, timeout: allowed) else { return 0 }
            if run > 0 { times.append((trialClock() - start) * 1000) }
        }
        times.sort()
        return max(0.1, times[times.count / 2])
    }

    private static func append(_ data: inout Data, _ value: UInt32) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    /// One worker and its two pipes.
    private final class Worker {
        private let child: TrialChild
        private var to: Int32
        private let from: Int32
        private var id: UInt32 = 0

        init?(_ program: URL) {
            /// A pipe whose ends are above the standard descriptors and are not inherited.
            func pipeEnds() -> (read: Int32, write: Int32)? {
                var ends: [Int32] = [-1, -1]
                guard pipe(&ends) == 0 else { return nil }
                let moved = ends.map { end -> Int32 in
                    defer { close(end) }
                    return fcntl(end, F_DUPFD_CLOEXEC, 3)
                }
                if moved[0] >= 0 && moved[1] >= 0 { return (moved[0], moved[1]) }
                moved.filter { $0 >= 0 }.forEach { close($0) }
                return nil
            }
            guard let input = pipeEnds() else { return nil }
            guard let output = pipeEnds() else {
                close(input.read)
                close(input.write)
                return nil
            }
            let started = TrialChild(program: program.path, input: input.read, output: output.write)
            close(input.read)
            close(output.write)
            guard let started else {
                close(input.write)
                close(output.read)
                return nil
            }
            child = started
            to = input.write
            from = output.read
            // A worker that died must not end this program with SIGPIPE: write() answers EPIPE.
            _ = fcntl(to, F_SETNOSIGPIPE, 1)
            _ = fcntl(to, F_SETFL, fcntl(to, F_GETFL) | O_NONBLOCK)
            _ = fcntl(from, F_SETFL, fcntl(from, F_GETFL) | O_NONBLOCK)
        }

        /// The worker exits when its stdin closes.
        func end() {
            close(to)
            child.stop(grace: 0.5)
            close(from)
        }

        /// One request; true when the reply says it was done.
        func call(type: UInt16, body: Data, timeout: Double) -> Bool {
            let deadline = trialClock() + timeout
            id &+= 1
            var frame = Data("ZYAW".utf8)
            withUnsafeBytes(of: UInt16(1).littleEndian) { frame.append(contentsOf: $0) }
            withUnsafeBytes(of: type.littleEndian) { frame.append(contentsOf: $0) }
            SpeechTrial.append(&frame, id)
            SpeechTrial.append(&frame, UInt32(body.count))
            frame.append(body)
            var sent = 0
            while sent < frame.count {
                let written = frame.withUnsafeBytes { write(to, $0.baseAddress! + sent, $0.count - sent) }
                if written > 0 { sent += written; continue }
                guard written < 0, errno == EAGAIN || errno == EINTR,
                      trialWait(to, POLLOUT, deadline: deadline) else { return false }
            }
            guard let header = read(16, deadline: deadline) else { return false }
            func number(_ bytes: [UInt8], _ at: Int, _ count: Int) -> UInt32 {
                (0 ..< count).reduce(0) { $0 | UInt32(bytes[at + $1]) << (8 * $1) }
            }
            let length = Int(number(header, 12, 4))
            guard header.starts(with: Array("ZYAW".utf8)), number(header, 4, 2) == 1,
                  number(header, 6, 2) == UInt32(type | 0x8000), number(header, 8, 4) == id, length <= 1 << 20,
                  let reply = read(length, deadline: deadline) else { return false }
            return reply.first == 1
        }

        private func read(_ count: Int, deadline: Double) -> [UInt8]? {
            var out = [UInt8](repeating: 0, count: count)
            var got = 0
            while got < count {
                let n = out.withUnsafeMutableBytes { Darwin.read(from, $0.baseAddress! + got, count - got) }
                if n > 0 { got += n; continue }
                guard n < 0, errno == EAGAIN || errno == EINTR,
                      trialWait(from, POLLIN, deadline: deadline) else { return nil }
            }
            return out
        }
    }
}
