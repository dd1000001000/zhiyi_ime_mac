// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// "Data location" of the General page (the Windows settings program's editor_data_folder.cc): where
// the input method keeps the user's data, and moving it to another folder. On macOS the input
// method moves its data itself (it has to stop its engine for it); this program asks it over the
// control socket with kDataFolderRequest (ControlWire.swift; the server side is
// mac/bridge/ZYBDataMove.mm, which documents the JSON):
//
//   query                         -> the folder in use, the default, the last move's status
//   check {target | default}      -> whether <target>/<name>/ can take the data, why not, and
//                                    whether Zhiyi data is there already (then a mode is needed)
//   move  {target | default, mode} -> accepted (the answer is written before the input method stops)
//
// During the move the input method is down (its socket is gone): `waitForMove` asks again until it
// answers and its last move is over. Then `SocketBackend` has reconnected by itself (a new epoch).
// The progress while it copies is counted in the folder the data goes to (DataFolderMeasure).
//
//  * DataFolderClient   typed requests over a DataFolderTransport (SocketBackend in the app)
//  * DataFolderFlow     the card's state: choose a folder, the check's verdict, the confirmation,
//                       the mode when data is there, the move and its result (DataFolderCard.swift
//                       draws it; Tests/DataFolderTests.swift drives it against a fake server)

import Combine
import Darwin
import Foundation

// MARK: The answers

enum DataFolderMode: String, Sendable, CaseIterable {
    case copy
    case useExisting = "use_existing"
    case replace
}

struct DataFolderMoveStatus: Equatable, Sendable {
    enum State: String, Sendable {
        case none, scheduled, stopping, copying, starting
        case deletingOld = "deleting_old"
        case done, failed
        case unknown
    }

    var id: UInt64 = 0
    var state: State = .none
    var mode = ""
    var from = ""
    var to = ""
    var error = ""
    var totalBytes: UInt64 = 0
    var copiedBytes: UInt64 = 0
    /// Old files that could not be deleted.
    var left: UInt64 = 0
    /// The old folders that still hold files that are not Zhiyi's: those are never moved.
    var other: [String] = []

    var isOver: Bool { state == .done || state == .failed || state == .none }
}

struct DataFolderInfo: Equatable, Sendable {
    var path = ""
    var defaultPath = ""
    var isDefault = false
    /// The input method was started on its channel's folder (else it cannot move it).
    var movable = false
    var pointedPath = ""
    /// A folder was chosen but cannot be used now (a disk that is not there): the default is used.
    var pointerUnavailable = false
    var sizeBytes: UInt64 = 0
    var lastMove = DataFolderMoveStatus()
}

struct DataFolderCheck: Equatable, Sendable {
    var ok = false
    /// Why not (ZYBDataMove.h): empty when ok.
    var error = ""
    /// <chosen>/<name>/: where the data would go.
    var target = ""
    /// The target is the folder in use.
    var same = false
    /// Zhiyi data is there already: use it or replace it.
    var existing = false
    var toDefault = false
    var sizeBytes: UInt64 = 0
    var freeBytes: UInt64 = 0
    var neededBytes: UInt64 = 0
}

struct DataFolderMoveAnswer: Equatable, Sendable {
    var accepted = false
    var error = ""
    var moveID: UInt64 = 0
    var target = ""
    /// The data was where it was to be: only the choice changed, nothing stopped.
    var switchedOnly = false
}

// MARK: The transport

/// One kDataFolderRequest and its kDataFolderResult payload.
protocol DataFolderTransport: Sendable {
    func dataFolderRequest(_ payload: [UInt8], timeout: TimeInterval) async throws -> [UInt8]
}

extension SocketBackend: DataFolderTransport {
    /// A one-request call on a connection of its own, as `request` makes them (that one takes the
    /// three request kinds of ControlRequestKind; this is the fourth, macOS only).
    func dataFolderRequest(_ payload: [UInt8], timeout: TimeInterval) async throws -> [UInt8] {
        guard let path = socketPath else { throw SettingsError.errno(EINVAL) }
        guard let packet = ControlFrame(.dataFolderRequest, payload: payload).encoded() else {
            throw SettingsError.serverError(EOVERFLOW)
        }
        let cancel = ControlWakeup()
        let options = self.options
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[UInt8], Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Self.dataFolderCall(path: path, packet: packet, options: options,
                                                                  answerTime: timeout, cancel: cancel))
                }
            }
        } onCancel: {
            cancel.signal()
        }
    }

    private static func dataFolderCall(path: String, packet: [UInt8], options: SocketBackendOptions,
                                       answerTime: TimeInterval, cancel: ControlWakeup) -> Result<[UInt8], Error> {
        func failure(_ code: Int32) -> Error { code == ECANCELED ? CancellationError() : connectionError(code) }
        let connectDeadline = ControlDeadline.after(options.connectTimeout)
        let connected = ControlSocketIO.connect(path: path, directoryUID: options.directoryUID, peerUID: options.peerUID,
                                                deadline: connectDeadline, stopFD: cancel.readFD, retry: true)
        if connected.error != 0 { return .failure(failure(connected.error)) }
        defer { close(connected.fd) }
        // The send has a time of its own: a connection made as the connect wait ended still carries it.
        let written = ControlSocketIO.writeAll(connected.fd, packet, stopFD: cancel.readFD, deadline: .after(options.ioTimeout))
        if written != 0 { return .failure(failure(written)) }
        let answer = ControlSocketIO.readFrame(connected.fd, stopFD: cancel.readFD, deadline: .after(answerTime))
        guard let frame = answer.frame else { return .failure(failure(answer.error)) }
        guard frame.rawType == ControlMessageType.dataFolderResult.rawValue else {
            return .failure(SettingsError.malformedReply("answer of type \(frame.rawType), expected \(ControlMessageType.dataFolderResult.rawValue)"))
        }
        return .success(frame.payload)
    }
}

// MARK: The client

struct DataFolderClient: Sendable {
    let transport: any DataFolderTransport
    /// How long one answer may take (a check measures the data: a big folder takes a while).
    var timeout: TimeInterval = 30

    func query() async throws -> DataFolderInfo {
        let answer = try await call(.object(["operation": .string("query")]))
        var info = DataFolderInfo()
        info.path = answer.value(at: ["path"])?.stringValue ?? ""
        info.defaultPath = answer.value(at: ["default_path"])?.stringValue ?? ""
        info.isDefault = answer.value(at: ["is_default"])?.boolValue ?? false
        info.movable = answer.value(at: ["movable"])?.boolValue ?? false
        info.pointedPath = answer.value(at: ["pointed_path"])?.stringValue ?? ""
        info.pointerUnavailable = answer.value(at: ["pointer_unavailable"])?.boolValue ?? false
        info.sizeBytes = Self.unsigned(answer.value(at: ["size_bytes"]))
        if let last = answer.value(at: ["last_move"]), last.isObject {
            var status = DataFolderMoveStatus()
            status.id = Self.unsigned(last.value(at: ["id"]))
            let state = last.value(at: ["state"])?.stringValue ?? "none"
            status.state = DataFolderMoveStatus.State(rawValue: state) ?? .unknown
            status.mode = last.value(at: ["mode"])?.stringValue ?? ""
            status.from = last.value(at: ["from"])?.stringValue ?? ""
            status.to = last.value(at: ["to"])?.stringValue ?? ""
            status.error = last.value(at: ["error"])?.stringValue ?? ""
            status.totalBytes = Self.unsigned(last.value(at: ["total_bytes"]))
            status.copiedBytes = Self.unsigned(last.value(at: ["copied_bytes"]))
            status.left = Self.unsigned(last.value(at: ["left"]))
            status.other = (last.value(at: ["other"])?.arrayValue ?? []).compactMap(\.stringValue)
            info.lastMove = status
        }
        return info
    }

    /// `folder` nil: the default folder.
    func check(folder: String?) async throws -> DataFolderCheck {
        let answer = try await call(Self.request("check", folder: folder, mode: nil))
        var check = DataFolderCheck()
        check.ok = answer.value(at: ["ok"])?.boolValue ?? false
        check.error = answer.value(at: ["error"])?.stringValue ?? ""
        check.target = answer.value(at: ["target"])?.stringValue ?? ""
        check.same = answer.value(at: ["same"])?.boolValue ?? false
        check.existing = answer.value(at: ["existing"])?.boolValue ?? false
        check.toDefault = answer.value(at: ["default"])?.boolValue ?? false
        check.sizeBytes = Self.unsigned(answer.value(at: ["size_bytes"]))
        check.freeBytes = Self.unsigned(answer.value(at: ["free_bytes"]))
        check.neededBytes = Self.unsigned(answer.value(at: ["needed_bytes"]))
        if !check.ok && check.error.isEmpty { throw SettingsError.malformedReply("a refusal without a reason") }
        return check
    }

    func move(folder: String?, mode: DataFolderMode) async throws -> DataFolderMoveAnswer {
        let answer = try await call(Self.request("move", folder: folder, mode: mode))
        var move = DataFolderMoveAnswer()
        move.accepted = answer.value(at: ["accepted"])?.boolValue ?? false
        move.error = answer.value(at: ["error"])?.stringValue ?? ""
        move.moveID = Self.unsigned(answer.value(at: ["move_id"]))
        move.target = answer.value(at: ["target"])?.stringValue ?? ""
        move.switchedOnly = answer.value(at: ["switched_only"])?.boolValue ?? false
        if move.accepted && !move.switchedOnly && move.moveID == 0 {
            throw SettingsError.malformedReply("an accepted move without an id")
        }
        if !move.accepted && move.error.isEmpty { throw SettingsError.malformedReply("a refusal without a reason") }
        return move
    }

    /// Asks again every `interval` until move `id` is over. The input method does not answer while
    /// it moves (it is stopped): an unavailable server or a timeout is waited through, until
    /// `deadline` seconds have passed (then `.timedOut`). `sleep` is the pause (tests shorten it).
    /// An answer about another move ends the wait as well: a newer one (another window started
    /// it), or an older one, which only a new process of the input method gives (its moves are
    /// counted from 0 again: it quit or was restarted in the middle). The caller compares the id.
    func waitForMove(id: UInt64, interval: TimeInterval = 0.25, deadline: TimeInterval = 900,
                     sleep: @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1e9)) },
                     progress: @Sendable (DataFolderMoveStatus?) async -> Void = { _ in }) async throws -> DataFolderInfo {
        let end = Date().addingTimeInterval(deadline)
        while true {
            try Task.checkCancellation()
            do {
                let info = try await query()
                if info.lastMove.id != id || info.lastMove.isOver { return info }
                await progress(info.lastMove)
            } catch let error as SettingsError {
                // The input method is moving its data: it comes back.
                if !Self.isAway(error) { throw error }
                await progress(nil)
            }
            if Date() >= end { throw SettingsError.timedOut }
            await sleep(interval)
        }
    }

    /// No answer, and one may come later: the input method is not there (it stops while it moves
    /// its data) or went away in the middle of the answer.
    static func isAway(_ error: SettingsError) -> Bool {
        switch error {
        case .serverUnavailable, .timedOut, .errno(ECONNRESET, _), .errno(EPIPE, _): return true
        default: return false
        }
    }

    private func call(_ request: JSONValue) async throws -> JSONValue {
        let answer = try await transport.dataFolderRequest(Array(request.serialized().utf8), timeout: timeout)
        let value: JSONValue
        do {
            value = try JSONValue.parse(Data(answer))
        } catch {
            throw SettingsError.malformedReply("the answer is not JSON")
        }
        guard value.isObject, let succeeded = value.value(at: ["succeeded"])?.boolValue else {
            throw SettingsError.malformedReply("no \"succeeded\" in the answer")
        }
        if !succeeded {
            throw SettingsError.malformedReply(value.value(at: ["error"])?.stringValue ?? "refused")
        }
        return value
    }

    static func request(_ operation: String, folder: String?, mode: DataFolderMode?) -> JSONValue {
        var members: [String: JSONValue] = ["operation": .string(operation)]
        if let folder { members["target"] = .string(folder) } else { members["default"] = .bool(true) }
        if let mode { members["mode"] = .string(mode.rawValue) }
        return .object(members)
    }

    static func unsigned(_ value: JSONValue?) -> UInt64 {
        switch value {
        case let .int(number)?: return number < 0 ? 0 : UInt64(number)
        case let .double(number)? where number >= 0 && number < 1.8e19: return UInt64(number)
        default: return 0
        }
    }
}

// MARK: The texts

/// The keys of the strings files for what the card says (a key and its `{0}` values, so that the
/// mapping is tested without a language).
enum DataFolderText {
    /// Megabytes as the Windows card shows them (rounded up).
    static func megabytes(_ bytes: UInt64) -> String {
        String((bytes + 1024 * 1024 - 1) / (1024 * 1024))
    }

    /// Why a folder cannot take the data (the `error` of a check or a refused move).
    static func refusal(_ error: String, check: DataFolderCheck) -> ErrorMessage {
        switch error {
        case "inside_current", "contains_current", "inside_app", "system_folder", "caches_folder":
            return ErrorMessage(key: "general.data_bad_folder")
        case "inside_other_data":
            return ErrorMessage(key: "mac.general.data_other_data")
        case "protected_folder":
            return ErrorMessage(key: "mac.general.data_protected")
        case "removable_volume", "network_volume":
            return ErrorMessage(key: "mac.general.data_removable")
        case "temporary_folder":
            return ErrorMessage(key: "mac.general.data_temporary")
        case "target_not_folder":
            return ErrorMessage(key: "mac.general.data_not_folder", args: [check.target])
        case "target_not_empty":
            // Other files there are no obstacle; an unfinished copy or a name the data needs is.
            return ErrorMessage(key: "mac.general.data_not_empty", args: [check.target])
        case "linked_data":
            return ErrorMessage(key: "mac.general.data_linked", args: [check.target])
        case "not_writable":
            return ErrorMessage(key: "general.data_not_writable")
        case "no_space":
            return ErrorMessage(key: "general.data_no_space", args: [megabytes(check.sizeBytes)])
        case "not_a_folder":
            return ErrorMessage(key: "mac.error.no_such_file", args: [check.target])
        case "busy":
            return ErrorMessage(key: "general.data_moving")
        case "not_movable":
            return ErrorMessage(key: "mac.general.data_not_movable")
        default:
            return ErrorMessage(key: "mac.error.unknown", args: [error])
        }
    }

    /// The end of a move that did not work (the `error` of its status).
    static func failure(_ error: String) -> ErrorMessage {
        // copy_failed, cancelled, switch_failed, start_failed, stopped (the input method quit in
        // the middle): in every case nothing was moved and the data stays where it was (the input
        // method made sure of it before it said "failed").
        ErrorMessage(key: "general.data_copy_failed")
    }

    /// The end of a move that worked (dictionary_page.cc): what could not be deleted, then where
    /// files that are not Zhiyi's stay. Empty when there is nothing to say.
    static func finished(_ status: DataFolderMoveStatus) -> [ErrorMessage] {
        let left = status.left > 0 ? ErrorMessage(key: "general.data_left", args: [String(status.left)]) : nil
        guard !status.other.isEmpty else { return left.map { [$0] } ?? [] }
        return [left ?? ErrorMessage(key: "general.data_moved"),
                ErrorMessage(key: "general.data_other", args: [status.other.joined(separator: "\n")])]
    }

    /// The line under a move: how far it is, as far as the input method says. `status` nil: it does
    /// not answer, which is how it is while it copies (its control socket is closed with its
    /// engine), so the bytes are shown only by an input method that answers then.
    static func progress(_ status: DataFolderMoveStatus?) -> ErrorMessage {
        guard let status else { return ErrorMessage(key: "general.data_moving") }
        switch status.state {
        case .copying where status.totalBytes > 0 && status.copiedBytes > 0:
            // Whole megabytes, as editor_data_folder.cc counts the progress (>> 20).
            return ErrorMessage(key: "general.data_progress",
                                args: [String(status.copiedBytes >> 20), String(status.totalBytes >> 20)])
        case .deletingOld:
            return ErrorMessage(key: "mac.general.data_deleting_old")
        default:
            return ErrorMessage(key: "general.data_moving")
        }
    }

    /// The question before a move.
    static func confirmation(_ check: DataFolderCheck, current: String, mode: DataFolderMode) -> ErrorMessage {
        let size = megabytes(check.sizeBytes)
        if mode == .useExisting {
            return ErrorMessage(key: "general.data_confirm_existing", args: [check.target, size, current])
        }
        return ErrorMessage(key: "general.data_confirm", args: [check.target, size, current])
    }
}

// MARK: How far a copy is

/// The input method does not answer while it copies, so the bytes that have arrived are counted
/// where they go: Windows copies in the settings program and shows its own count
/// (editor_data_folder.cc, every 200 ms).
enum DataFolderMeasure {
    /// What the input method keeps in a folder from before it copies into it until the copy is
    /// whole (kIncompleteMarker of mac/bridge/ZYBDataMove.mm).
    static let incompleteMarker = ".zhiyi-incomplete"

    /// The bytes of the files in `folder` while a copy into it is under way, else nil. Counted as
    /// data_size of ZYBDataMove.mm: regular files, no link followed, Finder's .DS_Store left out.
    /// `source`: the folder copied from; what `folder` has and it does not (other files that were
    /// there before) is not counted.
    static func copied(into folder: URL, from source: URL? = nil) -> UInt64? {
        var info = stat()
        guard lstat(folder.appendingPathComponent(incompleteMarker).path, &info) == 0 else { return nil }
        let names = source.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) }
        return size(of: folder.path, only: names.map(Set.init))
    }

    private static func size(of folder: String, only names: Set<String>? = nil) -> UInt64 {
        var total: UInt64 = 0
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        where name != ".DS_Store" && names?.contains(name) != false {
            let path = folder + "/" + name
            var info = stat()
            guard lstat(path, &info) == 0 else { continue }
            if info.st_mode & S_IFMT == S_IFDIR { total &+= size(of: path) }
            else if info.st_mode & S_IFMT == S_IFREG { total &+= UInt64(max(0, info.st_size)) }
        }
        return total
    }
}

// MARK: The flow of the card

@MainActor
final class DataFolderFlow: ObservableObject {
    enum Phase: Equatable {
        /// Nothing to ask; `info` says where the data is.
        case idle
        case checking
        /// The folder can take the data: confirm (the mode is copy, or the one chosen).
        case confirm(DataFolderCheck, DataFolderMode)
        /// Zhiyi data is there: use it or replace it.
        case chooseMode(DataFolderCheck)
        /// The input method is moving the data (it does not answer meanwhile).
        case moving(UInt64)
    }

    @Published private(set) var info: DataFolderInfo?
    @Published private(set) var phase: Phase = .idle
    /// What the card shows below the folder, a paragraph each: a refusal, a failure, the old files
    /// left behind, the folders that keep files that are not Zhiyi's.
    @Published private(set) var notices: [ErrorMessage] = []
    private(set) var notice: ErrorMessage? {
        get { notices.first }
        set { notices = newValue.map { [$0] } ?? [] }
    }
    /// False when the notice only tells how a move that worked went.
    var noticeIsProblem: Bool { notice.map { $0.key != "general.data_moved" } ?? false }
    /// The input method could not be asked (not running, an old version without the request).
    @Published private(set) var unavailable: SettingsError?
    /// How far the move under way is (shown while `isMoving`).
    @Published private(set) var progress = DataFolderText.progress(nil)

    /// A copy from `source` into `folder` of `total` bytes.
    private struct Copying: Sendable {
        var source: URL?
        var folder: URL
        var total: UInt64

        init?(mode: String, source: String, folder: String, total: UInt64) {
            // Using the data that is there copies nothing.
            guard mode == DataFolderMode.copy.rawValue || mode == DataFolderMode.replace.rawValue,
                  folder.hasPrefix("/"), total > 0 else { return nil }
            self.source = source.hasPrefix("/") ? URL(fileURLWithPath: source, isDirectory: true) : nil
            self.folder = URL(fileURLWithPath: folder, isDirectory: true)
            self.total = total
        }
    }

    /// The last count of the folder the data goes to.
    private var counted: ErrorMessage?
    /// Between two counts (the Windows program's 200 ms).
    private let measureInterval: TimeInterval

    private var client: DataFolderClient?
    private let pause: @Sendable (TimeInterval) async -> Void
    let pollInterval: TimeInterval
    /// `refresh` without an answer: the longest pause between two questions, and how long it asks
    /// (as long as a move is waited for).
    let retryPause: TimeInterval
    let retryDeadline: TimeInterval

    init(client: DataFolderClient? = nil, pollInterval: TimeInterval = 0.25, retryPause: TimeInterval = 2,
         retryDeadline: TimeInterval = 900,
         pause: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1e9)) },
         measureInterval: TimeInterval = 0.2) {
        self.measureInterval = measureInterval
        self.client = client
        self.pollInterval = pollInterval
        self.retryPause = retryPause
        self.retryDeadline = retryDeadline
        self.pause = pause
    }

    /// Where the folder dialog opens: the folder that holds the data folder in use. That is the
    /// folder the user chose, as the data is <chosen>/<name>/. Nil when none is known.
    static func panelStartFolder(current: String?) -> URL? {
        guard let current, !current.isEmpty else { return nil }
        return URL(fileURLWithPath: current, isDirectory: true).deletingLastPathComponent()
    }

    /// The backend of the window: the socket one can do it, the fake one cannot.
    func attach(_ backend: any SettingsBackend) {
        if client == nil, let transport = backend as? DataFolderTransport {
            client = DataFolderClient(transport: transport)
        }
    }

    var canChange: Bool {
        guard let info, info.movable, unavailable == nil else { return false }
        switch phase {
        case .idle: return true
        default: return false
        }
    }

    /// Default can be chosen: the data is elsewhere, or a folder was chosen, also one that is not
    /// there now (the default is used meanwhile; choosing Default forgets it). As Windows, where
    /// Default is enabled whenever a folder was chosen.
    var canChooseDefault: Bool {
        guard canChange, let info else { return false }
        return !info.isDefault || !info.pointedPath.isEmpty
    }

    var isMoving: Bool { if case .moving = phase { return true } else { return false } }

    /// Asks where the data is. Opened while a move runs (another window started it), it follows
    /// that move to its end before it returns. While there is no answer (the input method stops
    /// while it copies; `unavailable` says so meanwhile) it asks again, after `pollInterval` and
    /// then twice as long each time up to `retryPause`, until one comes, its task is cancelled
    /// (the card went away) or `retryDeadline` has passed.
    func refresh() async {
        guard let client else {
            unavailable = .serverUnavailable
            return
        }
        let end = Date().addingTimeInterval(retryDeadline)
        var wait = pollInterval
        var answer: DataFolderInfo?
        while answer == nil {
            do {
                answer = try await client.query()
            } catch is CancellationError {
                return
            } catch let error as SettingsError {
                unavailable = error
                guard DataFolderClient.isAway(error), Date() < end else { return }
                await pause(wait)
                if Task.isCancelled { return }
                wait = min(wait * 2, retryPause)
            } catch {
                unavailable = .malformedReply("\(error)")
                return
            }
        }
        guard let fresh = answer else { return }
        info = fresh
        unavailable = nil
        guard phase == .idle, !fresh.lastMove.isOver else { return }
        progress = DataFolderText.progress(fresh.lastMove)
        phase = .moving(fresh.lastMove.id)
        let move = fresh.lastMove
        await follow(move.id, Copying(mode: move.mode, source: move.from, folder: move.to, total: move.totalBytes))
    }

    /// The user picked `folder` (nil: the default).
    func choose(folder: String?) async {
        guard let client, canChange else { return }
        notice = nil
        phase = .checking
        do {
            let check = try await client.check(folder: folder)
            if !check.ok {
                notice = DataFolderText.refusal(check.error, check: check)
                phase = .idle
            } else if check.existing && !check.same {
                phase = .chooseMode(check)
            } else {
                phase = .confirm(check, .copy)
            }
        } catch {
            notice = ErrorMessages.message(for: error as? SettingsError ?? .malformedReply("\(error)"))
            phase = .idle
        }
    }

    /// The answer to "data is there": use it, or replace it (then the confirmation).
    func chooseMode(_ mode: DataFolderMode) {
        guard case let .chooseMode(check) = phase else { return }
        phase = .confirm(check, mode)
    }

    func cancel() {
        switch phase {
        case .confirm, .chooseMode, .checking: phase = .idle
        default: break
        }
    }

    /// A confirmation that was answered yes.
    struct Confirmed: Sendable {
        fileprivate let check: DataFolderCheck
        fileprivate let mode: DataFolderMode
    }

    /// The confirmation: the input method moves the data; this waits until it answers again.
    func confirm() async {
        guard let confirmed = takeConfirmation() else { return }
        await move(confirmed)
    }

    /// The first half of `confirm`, without waiting: the question is left (`.checking` until the
    /// input method answers). Nil when no confirmation is asked.
    func takeConfirmation() -> Confirmed? {
        guard client != nil, case let .confirm(check, mode) = phase else { return nil }
        phase = .checking
        return Confirmed(check: check, mode: mode)
    }

    /// The second half: asks for the move and follows it.
    func move(_ confirmed: Confirmed) async {
        guard let client else { return }
        let (check, mode) = (confirmed.check, confirmed.mode)
        let folder: String? = check.toDefault ? nil : (check.target as NSString).deletingLastPathComponent
        do {
            let answer = try await client.move(folder: folder, mode: mode)
            if !answer.accepted {
                notice = DataFolderText.refusal(answer.error, check: check)
                phase = .idle
                return
            }
            if answer.switchedOnly {
                phase = .idle
                await refresh()
                return
            }
            progress = DataFolderText.progress(nil)
            phase = .moving(answer.moveID)
            await follow(answer.moveID, Copying(mode: mode.rawValue, source: info?.path ?? "", folder: check.target,
                                                 total: check.sizeBytes))
        } catch {
            notice = ErrorMessages.message(for: error as? SettingsError ?? .malformedReply("\(error)"))
            phase = .idle
        }
    }

    /// Waits until move `id` is over (the input method answers again), then says how it ended.
    private func follow(_ id: UInt64, _ copying: Copying?) async {
        guard let client else { return }
        counted = nil
        let counting = copying.map(count)
        defer {
            counting?.cancel()
            counted = nil
        }
        do {
            let done = try await client.waitForMove(id: id, interval: pollInterval, sleep: pause,
                                                    progress: { [weak self] status in await self?.show(status) })
            info = done
            finish(done, id: id)
        } catch is CancellationError {
            phase = .idle  // the card went away
        } catch {
            notice = ErrorMessages.message(for: error as? SettingsError ?? .malformedReply("\(error)"))
            phase = .idle
        }
    }

    private func show(_ status: DataFolderMoveStatus?) {
        var next = DataFolderText.progress(status)
        // No answer, or no count of its own yet: what was counted in the folder stands.
        if let counted, status == nil || (status?.state == .copying && status?.copiedBytes == 0) { next = counted }
        if next != progress { progress = next }
    }

    /// Counts the copy until cancelled. Once the folder is whole the last count stays.
    private func count(_ copying: Copying) -> Task<Void, Never> {
        let interval = measureInterval
        return Task { [weak self] in
            while !Task.isCancelled {
                let (source, folder) = (copying.source, copying.folder)
                let bytes = await Task.detached(priority: .utility) { DataFolderMeasure.copied(into: folder, from: source) }.value
                if Task.isCancelled { return }
                if let self, let bytes, bytes > 0 {
                    var status = DataFolderMoveStatus()
                    status.state = .copying
                    status.copiedBytes = min(bytes, copying.total)
                    status.totalBytes = copying.total
                    let line = DataFolderText.progress(status)
                    self.counted = line
                    if line != self.progress { self.progress = line }
                }
                try? await Task.sleep(nanoseconds: UInt64(interval * 1e9))
            }
        }
    }

    private func finish(_ done: DataFolderInfo, id: UInt64) {
        phase = .idle
        let status = done.lastMove
        if status.id != id {
            // A newer move, or a new process of the input method: how this one ended is not
            // known. `info` says where the data is now.
            notice = nil
        } else if status.state == .failed {
            notice = DataFolderText.failure(status.error)
        } else {
            notices = DataFolderText.finished(status)
        }
    }
}
