// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The trial runs of the Windows settings program: an installed translation model is started and
// asked for a word (settings/editor_translator.cc start_translator_test; TranslatorTrial.swift),
// an installed SenseVoice model recognizes a made-up sound (settings/editor_voice_panel.cc
// start_voice_test; SpeechTrial.swift). As there, the settings program runs the model itself,
// with the programs of the input method around it. Neither touches the microphone: the sound is
// computed, and zhiyi-asr-worker only reads the model files it is given.
//
// Here: what the pages' controllers are given, and how a trial starts one of those programs.

import Darwin
import Foundation

/// What a controller tries a model with. A nil member: nothing is tried (a build directory or the
/// fake backend, which have no programs to run).
struct ModelTrials: Sendable {
    var translator: (@Sendable (_ model: URL, _ prompt: String, _ device: String) async -> TranslatorTrial)?
    /// Milliseconds a recognition takes; 0: the model does not run.
    var speech: (@Sendable (_ model: URL, _ tokens: URL) async -> Double)?

    static let none = ModelTrials()

    /// Over the programs of `application`, where it has them.
    static func programs(of application: PackApplication) -> ModelTrials {
        var trials = ModelTrials()
        if application.translatorServerAvailable, let server = application.translatorServer {
            trials.translator = { model, prompt, device in
                await trialThread {
                    TranslatorTrial.run(server: server, model: model, prompt: prompt, device: device)
                }
            }
        }
        if application.voiceAvailable, let worker = application.voiceWorker {
            trials.speech = { model, tokens in
                await trialThread { SpeechTrial.run(worker: worker, model: model, tokens: tokens) }
            }
        }
        return trials
    }
}

/// A trial waits on another process for up to minutes: on a thread of its own.
func trialThread<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        Thread.detachNewThread { continuation.resume(returning: work()) }
    }
}

/// Seconds of the monotonic clock.
func trialClock() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }

/// Waits until `descriptor` is ready for `events`; false at the deadline or on an error.
func trialWait(_ descriptor: Int32, _ events: Int32, deadline: Double) -> Bool {
    while true {
        let left = deadline - trialClock()
        if left <= 0 { return false }
        var entry = pollfd(fd: descriptor, events: Int16(events), revents: 0)
        let ready = poll(&entry, 1, Int32(min(1000, (left * 1000).rounded(.up))))
        if ready > 0 { return true }  // an error or hang-up shows in the next call on it
        if ready < 0 && errno != EINTR { return false }
    }
}

/// A program of the input method, started the way the input method starts it
/// (engine/src/machine_translation_posix.cc, mac/voice/remote_recognizer.cc): a small environment
/// of its own, default signals, and no descriptor but the three standard ones.
final class TrialChild: @unchecked Sendable {
    private let lock = NSLock()
    private var pid: pid_t = 0

    /// `input` and `output` become its stdin and stdout; nil: /dev/null, as its stderr always is.
    /// nil when it cannot be started.
    init?(program: String, arguments: [String] = [], environment extra: [String] = [], input: Int32? = nil,
          output: Int32? = nil) {
        var variables = ["PATH=/usr/bin:/bin:/usr/sbin:/sbin"]
        for name in ["HOME", "TMPDIR", "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE"] {
            if let value = getenv(name), value.pointee != 0 { variables.append(name + "=" + String(cString: value)) }
        }
        variables += extra

        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attributes) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attributes) }
        if let input { posix_spawn_file_actions_adddup2(&actions, input, STDIN_FILENO) }
        else { posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) }
        if let output { posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO) }
        else { posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0) }
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        var all = sigset_t()
        var none = sigset_t()
        sigfillset(&all)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setflags(&attributes,
                                 Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))

        let argv: [UnsafeMutablePointer<CChar>?] = ([program] + arguments).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = variables.map { strdup($0) } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var started: pid_t = 0
        guard posix_spawn(&started, program, &actions, &attributes, argv, envp) == 0 else { return nil }
        pid = started
    }

    deinit { stop() }

    /// Below the priority of what the user does (BELOW_NORMAL_PRIORITY_CLASS of the Windows build).
    func lowerPriority() {
        lock.withLock { if pid > 0 { _ = setpriority(PRIO_PROCESS, id_t(pid), 5) } }
    }

    private func reapLocked() {
        guard pid > 0 else { return }
        var result: pid_t
        repeat { result = waitpid(pid, nil, WNOHANG) } while result < 0 && errno == EINTR
        // ECHILD: somebody else reaped it; it is gone either way.
        if result == pid || (result < 0 && errno == ECHILD) { pid = 0 }
    }

    var isRunning: Bool {
        lock.withLock {
            reapLocked()
            return pid > 0
        }
    }

    /// Waits `grace` seconds for it to end by itself, then kills it, and reaps it.
    func stop(grace: Double = 0) {
        let began = trialClock()
        var killed = false
        while true {
            let gone = lock.withLock { () -> Bool in
                reapLocked()
                if pid <= 0 { return true }
                if !killed && trialClock() - began >= grace {
                    kill(pid, SIGKILL)  // not reaped yet: the number is still its own
                    killed = true
                }
                return false
            }
            if gone || trialClock() - began >= grace + 5 { return }
            usleep(1000)
        }
    }

    /// Who has the other end of a connection from `clientPort` to `serverPort` on 127.0.0.1
    /// (ChildProcess::peer_of): this program, somebody else, or nobody yet.
    enum Peer { case child, foreign, notYet }

    func peer(serverPort: UInt16, clientPort: UInt16) -> Peer {
        lock.lock()  // not reaped meanwhile: the number stays this child's
        defer { lock.unlock() }
        reapLocked()
        guard pid > 0 else { return .notYet }
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return .notYet }
        let size = MemoryLayout<proc_fdinfo>.stride
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / size + 32)
        let got = descriptors.withUnsafeMutableBytes {
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
        }
        guard got > 0 else { return .notYet }
        var listens = false
        let socketInfoSize = Int32(MemoryLayout<socket_fdinfo>.size)
        for descriptor in descriptors.prefix(Int(got) / size) where descriptor.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &info, socketInfoSize) == socketInfoSize,
                  info.psi.soi_kind == Int32(SOCKINFO_TCP) else { continue }
            let tcp = info.psi.soi_proto.pri_tcp
            guard UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport).bigEndian == serverPort else { continue }
            if tcp.tcpsi_state == Int32(TSI_S_LISTEN) {
                listens = true
            } else if UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_fport).bigEndian == clientPort,
                      tcp.tcpsi_ini.insi_faddr.ina_46.i46a_addr4.s_addr == UInt32(0x7f00_0001).bigEndian {
                return .child
            }
        }
        return listens ? .notYet : .foreign
    }
}
