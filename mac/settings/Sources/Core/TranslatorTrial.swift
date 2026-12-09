// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The trial of the translation model (settings/editor_translator.cc start_translator_test and
// time_pages): llama-server is started on the chosen device and asked for one word; on a device
// that is not the CPU a few pages are then timed there and on the CPU. The server is started and
// asked as the input method does it (engine/src/machine_translation.cc and
// machine_translation_posix.cc, the macOS parts): the same arguments, the key in the environment,
// nothing sent until the server itself is seen at the other end of the connection, the same
// warm-up, prompts and cleaning of the answers. Only fixed words are sent.

import Darwin
import Foundation

struct TranslatorTrial: Equatable, Sendable {
    var works = false
    /// The median time of a page in ms; 0: not timed, or a page failed.
    var deviceMs = 0
    var cpuMs = 0

    /// The waits of the input method (Runtime of machine_translation.h) and of LlamaServer::translate.
    struct Limits: Sendable {
        var start: Double = 60
        var warmup: Double = 30
        var page: Double = 10
    }

    /// 你好, the word Windows asks for.
    static let word = "你好"
    static let pages = [
        ["现在", "朋友", "天气", "学习", "发展", "电脑", "工作"],
        ["晚饭", "城市", "音乐", "医生", "周末", "问题", "照片"],
        ["火车", "公司", "新闻", "时间", "颜色", "超市", "作业"],
    ]

    /// `device`: "metal" or "cpu". `prompt`: the one the model's record names ("": Hy-MT2's own).
    static func run(server: URL, model: URL, prompt: String, device: String, limits: Limits = Limits()) -> TranslatorTrial {
        var result = TranslatorTrial()
        func started(_ device: String) -> TrialLlamaServer? {
            TrialLlamaServer(program: server, model: model, prompt: prompt, device: device, limits: limits)
        }
        if let running = started(device) {
            result.works = !(running.translate([word], timeout: limits.page).texts.first ?? "").isEmpty
            // An old card may run the model slower than the processor: time both.
            if result.works && device != "cpu" { result.deviceMs = timePages(running, limits: limits) }
            running.stop()
        }
        if result.deviceMs > 0, let cpu = started("cpu") {
            result.cpuMs = timePages(cpu, limits: limits)
            cpu.stop()
        }
        return result
    }

    private static func timePages(_ server: TrialLlamaServer, limits: Limits) -> Int {
        var times: [Int] = []
        for page in pages {
            let start = trialClock()
            guard !(server.translate(page, timeout: limits.page).texts.first ?? "").isEmpty else { return 0 }
            times.append(Int((trialClock() - start) * 1000))
        }
        times.sort()
        return max(1, times[times.count / 2])
    }

    /// clean_translation: the first line with something in it, without quotes around the whole of
    /// it, at most 120 bytes; "" when it says nothing but the word asked.
    static func clean(_ answer: String, source: String) -> String {
        var line = answer.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
            .lazy.map { part -> [UInt8] in
                var bytes = ArraySlice(part)
                let blank: Set<UInt8> = [32, 9, 13]
                while let first = bytes.first, blank.contains(first) { bytes = bytes.dropFirst() }
                while let last = bytes.last, blank.contains(last) { bytes = bytes.dropLast() }
                return Array(bytes)
            }.first { !$0.isEmpty } ?? []
        for (open, close) in [("\"", "\""), ("'", "'"), ("\u{201C}", "\u{201D}"), ("\u{300C}", "\u{300D}")] {
            let (before, after) = (Array(open.utf8), Array(close.utf8))
            if line.count >= before.count + after.count, line.starts(with: before),
               line.suffix(after.count).elementsEqual(after) {
                line = Array(line[before.count ..< line.count - after.count])
            }
        }
        line = line.map { $0 < 0x20 ? 32 : $0 }
        if line.count > 120 {
            var cut = 120
            while cut > 0 && line[cut] & 0xC0 == 0x80 { cut -= 1 }
            line = Array(line[0 ..< cut])
        }
        func lowered(_ bytes: [UInt8]) -> [UInt8] { bytes.map { (65...90).contains($0) ? $0 + 32 : $0 } }
        return lowered(line) == lowered(Array(source.utf8)) ? "" : String(decoding: line, as: UTF8.self)
    }
}

/// One llama-server for a trial (LlamaServer of the engine).
final class TrialLlamaServer: @unchecked Sendable {
    private static let parallel = 10
    /// The one prompt a model's record may name (ModelStore.knownPrompt).
    private let student: Bool
    private let cpu: Bool
    private let port: UInt16
    private let key: String
    private let child: TrialChild
    private let lock = NSLock()
    private var responses = 0
    private var foreign = false
    private var lastPage = ""

    /// Starts it and waits until it answers; nil when it does not.
    init?(program: URL, model: URL, prompt: String, device: String, limits: TranslatorTrial.Limits) {
        guard device == "cpu" || device == "metal" else { return nil }
        cpu = device == "cpu"
        student = prompt == ModelStore.knownPrompt
        port = Self.freePort()
        guard port != 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: 16)
        arc4random_buf(&bytes, bytes.count)
        key = bytes.map { String(format: "%02x", $0) }.joined()

        var arguments = ["-m", model.path, "--device", cpu ? "none" : "MTL0", "-ngl", cpu ? "0" : "99"]
        if cpu { arguments += ["-t", String(max(1, min(4, ProcessInfo.processInfo.processorCount / 2)))] }
        arguments += ["-np", String(Self.parallel), "-c", String(512 * Self.parallel), "--cache-ram", "0",
                      "--host", "127.0.0.1", "--port", String(port), "--no-webui", "--offline", "--log-disable"]
        // The key in the environment: other users can list a process's arguments.
        let environment = ["ZHIYI_PARENT_PID=\(getpid())", "LLAMA_API_KEY=\(key)"]
        guard let started = TrialChild(program: program.path, arguments: arguments, environment: environment) else {
            return nil
        }
        child = started
        started.lowerPriority()
        if !ready(limits) {
            stop()
            return nil
        }
    }

    func stop() { child.stop() }

    private func ready(_ limits: TranslatorTrial.Limits) -> Bool {
        let deadline = trialClock() + limits.start
        while true {
            if request("/health", body: nil, timeout: 1).status == 200 { break }
            if lock.withLock({ foreign }) || !child.isRunning || trialClock() > deadline { return false }
            usleep(100_000)
        }
        // The first requests of each batch size build the card's compute pipelines; the processor
        // needs one to page the model in.
        for count in [1, 3, 5, Self.parallel] {
            let answered = translate(Array(repeating: TranslatorTrial.word, count: count), timeout: limits.warmup).answered
            if !child.isRunning || !answered { return false }
            if cpu { break }
        }
        return true
    }

    /// The translations of Chinese words into English, "" where there is none; `answered`: the
    /// server said anything at all.
    func translate(_ words: [String], timeout: Double) -> (texts: [String], answered: Bool) {
        var texts = [String](repeating: "", count: words.count)
        guard child.isRunning else { return (texts, false) }
        let before = lock.withLock { responses }
        // The first page of a new context on the processor goes as one request with all its prompts
        // ("shared_prefix"); the context here is always empty and the languages are the same.
        if student && cpu && words.count > 1 {
            let page = String(repeating: "\u{1f}zh>en", count: words.count)
            let fresh = lock.withLock { () -> Bool in
                defer { lastPage = page }
                return page != lastPage
            }
            if fresh {
                var body = Self.completion
                body["prompt"] = .array(words.map { .string(Self.studentPrompt($0)) })
                body["shared_prefix"] = .bool(true)
                let reply = request("/completion", body: Data(JSONValue.object(body).serialized().utf8), timeout: timeout)
                if reply.status == 200, let answers = (try? JSONValue.parse(reply.body))?.arrayValue,
                   answers.count == words.count {
                    for (index, answer) in answers.enumerated() {
                        texts[index] = TranslatorTrial.clean(answer.objectValue?["content"]?.stringValue ?? "",
                                                             source: words[index])
                    }
                }
                return (texts, lock.withLock { responses } != before)
            }
        }
        let answers = TrialAnswers(count: words.count)
        let group = DispatchGroup()
        for (index, word) in words.enumerated() {
            group.enter()
            Thread.detachNewThread { [self] in
                answers.set(index, one(word, timeout: timeout))
                group.leave()
            }
        }
        group.wait()
        texts = answers.all
        return (texts, lock.withLock { responses } != before)
    }

    private func one(_ word: String, timeout: Double) -> String {
        var body: [String: JSONValue]
        if student {
            body = Self.completion
            body["prompt"] = .string(Self.studentPrompt(word))
        } else {
            let content = "将以下文本翻译为英语，注意只需要输出翻译后的结果，不要额外解释：\n\n" + word
            body = ["messages": .array([.object(["role": .string("user"), "content": .string(content)])]),
                    "max_tokens": .int(48), "temperature": .int(0), "top_k": .int(1),
                    "repetition_penalty": .double(1.05), "cache_prompt": .bool(true)]
        }
        let reply = request(student ? "/completion" : "/v1/chat/completions",
                            body: Data(JSONValue.object(body).serialized().utf8), timeout: timeout)
        guard reply.status == 200, let answer = (try? JSONValue.parse(reply.body))?.objectValue else { return "" }
        let content = student ? answer["content"]?.stringValue
            : answer["choices"]?.arrayValue?.first?.objectValue?["message"]?.objectValue?["content"]?.stringValue
        return TranslatorTrial.clean(content ?? "", source: word)
    }

    private static let completion: [String: JSONValue] = [
        "n_predict": .int(48), "temperature": .int(0), "top_k": .int(1), "repeat_penalty": .double(1.05),
        "stop": .array([.string("<|im_end|>")]), "pos": .bool(true),
    ]

    private static func studentPrompt(_ word: String) -> String {
        "<|im_start|>system\nTranslate the input method candidate into English. Use the context only to pick "
            + "the meaning. Output only the translation.<|im_end|>\n<|im_start|>user\nChinese: " + word
            + "<|im_end|>\n<|im_start|>assistant\n"
    }

    // MARK: The loopback connection (LoopbackHttp)

    private static func loopback(_ port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian
        address.sin_port = port.bigEndian
        return address
    }

    private static func makeSocket() -> Int32 {
        let descriptor = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        if descriptor >= 0 { _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC) }
        return descriptor
    }

    private static func localPort(_ descriptor: Int32) -> UInt16 {
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let found = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        return found == 0 ? UInt16(bigEndian: address.sin_port) : 0
    }

    private static func freePort() -> UInt16 {
        let descriptor = makeSocket()
        guard descriptor >= 0 else { return 0 }
        defer { close(descriptor) }
        var address = loopback(0)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return bound == 0 ? localPort(descriptor) : 0
    }

    /// status 0: no answer.
    private func request(_ path: String, body: Data?, timeout: Double) -> (status: Int, body: Data) {
        let nothing = (status: 0, body: Data())
        let deadline = trialClock() + timeout
        let descriptor = Self.makeSocket()
        guard descriptor >= 0 else { return nothing }
        defer { close(descriptor) }
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        var address = Self.loopback(port)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if connected != 0 {
            guard errno == EINPROGRESS || errno == EINTR, trialWait(descriptor, POLLOUT, deadline: deadline) else {
                return nothing
            }
            var failed: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &failed, &length) == 0, failed == 0 else { return nothing }
        }
        let clientPort = Self.localPort(descriptor)
        guard clientPort != 0, clientPort != port else { return nothing }  // TCP connected the port to itself

        // The server accepts at once; it is looked for until it has.
        var pause: useconds_t = 1000
        while true {
            let peer = child.peer(serverPort: port, clientPort: clientPort)
            if peer == .child { break }
            if peer == .foreign && child.isRunning {
                lock.withLock { foreign = true }
                return nothing
            }
            if !child.isRunning || trialClock() >= deadline { return nothing }
            usleep(pause)
            pause = min(pause * 2, 20_000)
        }

        var head = "\(body == nil ? "GET" : "POST") \(path) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n"
            + "Authorization: Bearer \(key)\r\nConnection: close\r\n"
        if let body { head += "Content-Type: application/json\r\nContent-Length: \(body.count)\r\n" }
        var message = Data((head + "\r\n").utf8)
        if let body { message.append(body) }
        var sent = 0
        while sent < message.count {
            let written = message.withUnsafeBytes { send(descriptor, $0.baseAddress! + sent, $0.count - sent, 0) }
            if written > 0 { sent += written; continue }
            guard written < 0, errno == EAGAIN || errno == EINTR,
                  trialWait(descriptor, POLLOUT, deadline: deadline) else { return nothing }
        }

        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while received.count <= 4 << 20 {
            let got = recv(descriptor, &buffer, buffer.count, 0)
            if got > 0 { received.append(contentsOf: buffer[0 ..< got]) }
            let closed = got == 0
            if got >= 0, let reply = Self.parse(received, closed: closed) {
                lock.withLock { responses += 1 }
                return reply
            }
            if closed { return nothing }
            if got < 0 {
                guard errno == EAGAIN || errno == EINTR, trialWait(descriptor, POLLIN, deadline: deadline) else {
                    return nothing
                }
            }
        }
        return nothing
    }

    /// A whole response, else nil (parse_response). `closed`: the server has closed the connection.
    private static func parse(_ data: Data, closed: Bool) -> (status: Int, body: Data)? {
        let bytes = [UInt8](data)
        guard bytes.starts(with: Array("HTTP/".utf8)), let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let headLength = data.distance(from: data.startIndex, to: end.lowerBound)
        let lines = String(decoding: bytes[0 ..< headLength], as: UTF8.self).lowercased().components(separatedBy: "\r\n")
        let words = lines[0].split(separator: " ")
        guard words.count >= 2, let status = Int(words[1]), (100...599).contains(status) else { return nil }
        func header(_ name: String) -> String? {
            lines.dropFirst().first { $0.hasPrefix(name + ":") }.map {
                String($0.dropFirst(name.count + 1)).trimmingCharacters(in: .whitespaces)
            }
        }
        var rest = Data(bytes[(headLength + 4)...])
        if header("transfer-encoding")?.contains("chunked") == true {
            guard let whole = unchunked(rest) else { return nil }
            rest = whole
        } else if let length = header("content-length").flatMap({ Int($0) }) {
            guard length >= 0, rest.count >= length else { return nil }
            rest = rest.prefix(length)
        } else if !closed {
            return nil
        }
        return (status, rest)
    }

    private static func unchunked(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        var out = Data()
        var at = 0
        while true {
            var line = at
            while line + 1 < bytes.count && !(bytes[line] == 13 && bytes[line + 1] == 10) { line += 1 }
            guard line + 1 < bytes.count else { return nil }
            let digits = String(decoding: bytes[at ..< line], as: UTF8.self).prefix { $0.isHexDigit }
            guard let size = Int(digits, radix: 16), size >= 0, size <= 4 << 20 else { return nil }
            at = line + 2
            if size == 0 { return out }
            guard bytes.count >= at + size + 2 else { return nil }
            out.append(contentsOf: bytes[at ..< at + size])
            at += size + 2
        }
    }
}

/// The answers of a page's requests, which come on threads of their own.
private final class TrialAnswers: @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String]

    init(count: Int) { texts = Array(repeating: "", count: count) }

    func set(_ index: Int, _ text: String) { lock.withLock { texts[index] = text } }
    var all: [String] { lock.withLock { texts } }
}
