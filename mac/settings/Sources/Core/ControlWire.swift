// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The bytes of the control channel, as ipc/include/cxxime/control_protocol.h and
// ipc/src/control_protocol.cc define them (the input method side is that C++ code; this file is
// the settings program's copy of it, byte for byte). A frame is the 28-byte ControlHeader followed
// by the payload; every integer is little-endian (the C++ structs are #pragma pack(1) and both ends
// are arm64 or x86_64 Macs):
//
//   offset  size  field
//        0     4  magic             0x43434647 ("CCFG" read as a little-endian number)
//        4     2  protocol_version  1 (a reader takes any version >= 1, as parse_control_packet does)
//        6     2  message_type      ControlMessageType
//        8     4  payload_size      at most CONTROL_MAX_PAYLOAD (64 KiB)
//       12     8  server_epoch
//       20     8  revision
//
// Payloads: ControlSubscribe (u32 process_id, u16 pointer_size, u16 reserved: 8 bytes, the baseline),
// ControlMutationResult (u32 succeeded, u32 error_code: 8 bytes; longer ones are read by their
// first 8 bytes, the prefixes are append-only), and JSON text for everything else.
//
// Tests: ControlWireTests (the layout, every check of the reader), InteropTests (the bytes the C++
// build_control_packet makes are the bytes this file makes, and the two readers accept and refuse
// the same packets).

import Foundation

enum ControlWire {
    static let magic: UInt32 = 0x4343_4647
    static let protocolVersion: UInt16 = 1
    static let minCompatibleVersion: UInt16 = 1
    static let headerSize = 28
    static let maxPayload = 64 * 1024
    static let subscribeBaselineSize = 8
    static let mutationResultBaselineSize = 8
}

enum ControlMessageType: UInt16, Sendable, CaseIterable {
    case subscribe = 1
    case configSnapshot = 2
    case replaceUserConfig = 3
    case patchUserConfig = 4
    case mutationResult = 5
    case ping = 6
    case pong = 7
    case lexiconRequest = 8
    case lexiconResult = 9
    case userBackupRequest = 10
    case userBackupResult = 11
    case wordListRequest = 12
    case wordListResult = 13
    /// The settings an AI app sees and changes: one JSON request per operation
    /// (ipc/include/cxxime/mcp_control.h).
    case mcpRequest = 14
    case mcpResult = 15
    /// The user's notes of 高级模型 (记忆): one JSON request per operation
    /// (ipc/include/cxxime/memory_control.h).
    case memoryRequest = 16
    case memoryResult = 17
    /// Forget the input state of every application ("languages.memory_scope": "app"). No payload; the
    /// answer is a mutationResult. 18 and 19 are the Windows program's reload of its files.
    case clearAppLanguages = 20
    // Numbers from 100 on are the Mac's own; those below are the Windows program's
    // (ipc/include/cxxime/control_protocol.h).
    /// The user data folder of the input method (macOS only): query, check, move. JSON both ways
    /// (mac/bridge/ZYBDataMove.mm; the client is DataFolder.swift).
    case dataFolderRequest = 100
    case dataFolderResult = 101
    /// Model plugins (macOS only): one JSON request per operation (mac/bridge/README.md "Model
    /// plugins"; the client is PluginClient.swift).
    case pluginRequest = 102
    case pluginResult = 103
    /// 高级模型 (macOS only): ending its server and the speed test (mac/bridge/ZYBUni.mm; the client
    /// is UniService.swift).
    case uniRequest = 104
    case uniResult = 105
    /// The voice sample of "only my own voice" (macOS only): the input method records it
    /// (mac/voice/voice_sample_mac.cc; the client is OwnVoice.swift).
    case ownVoiceRequest = 106
    case ownVoiceResult = 107
    /// Word lists that mix words and alternatives, and phrase templates (macOS only): what the Windows
    /// settings program does with the engine's own code in its process (mac/core/list_tools.h; the client is
    /// ListTools.swift).
    case listToolsRequest = 108
    case listToolsResult = 109
}

struct ControlGeneration: Equatable, Hashable, Sendable, CustomStringConvertible {
    var epoch: UInt64
    var revision: UInt64
    static let zero = ControlGeneration(epoch: 0, revision: 0)
    var description: String { "\(epoch)/\(revision)" }
}

/// Why bytes are not a control frame. `errno` is the value the C++ reader reports for the same
/// bytes (control_socket_posix.h): EILSEQ for what is not a control frame, EOVERFLOW for a size
/// over the limit.
enum ControlWireError: Error, Equatable, Sendable {
    case badMagic(UInt32)
    case badVersion(UInt16)
    case payloadTooLarge(UInt32)
    /// Fewer than 28 bytes, or a packet whose length is not header + payload_size.
    case badLength(Int)

    var errno: Int32 {
        switch self {
        case .payloadTooLarge: return EOVERFLOW
        default: return EILSEQ
        }
    }
}

// MARK: Little-endian helpers

extension Array where Element == UInt8 {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}

extension Collection where Element == UInt8 {
    /// The little-endian integer at `offset` (from the start of the collection). The caller has
    /// checked the length.
    func littleEndian<T: FixedWidthInteger>(at offset: Int, as: T.Type = T.self) -> T {
        var value: T = 0
        var start = index(startIndex, offsetBy: offset)
        for shift in 0..<MemoryLayout<T>.size {
            value |= T(self[start]) << (8 * shift)
            start = index(after: start)
        }
        return value
    }
}

struct ControlHeader: Equatable, Sendable {
    var magic: UInt32 = ControlWire.magic
    var protocolVersion: UInt16 = ControlWire.protocolVersion
    var messageType: UInt16
    var payloadSize: UInt32
    var generation: ControlGeneration

    func encoded() -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(ControlWire.headerSize)
        bytes.appendLittleEndian(magic)
        bytes.appendLittleEndian(protocolVersion)
        bytes.appendLittleEndian(messageType)
        bytes.appendLittleEndian(payloadSize)
        bytes.appendLittleEndian(generation.epoch)
        bytes.appendLittleEndian(generation.revision)
        return bytes
    }

    /// The header at the start of `bytes` (at least 28 of them), checked as the C++ reader checks it
    /// before it waits for or allocates the payload: magic, version >= 1, payload size <= 64 KiB.
    static func decode<C: Collection>(_ bytes: C) -> Result<ControlHeader, ControlWireError> where C.Element == UInt8 {
        guard bytes.count >= ControlWire.headerSize else { return .failure(.badLength(bytes.count)) }
        let header = ControlHeader(magic: bytes.littleEndian(at: 0),
                                   protocolVersion: bytes.littleEndian(at: 4),
                                   messageType: bytes.littleEndian(at: 6),
                                   payloadSize: bytes.littleEndian(at: 8),
                                   generation: ControlGeneration(epoch: bytes.littleEndian(at: 12),
                                                                 revision: bytes.littleEndian(at: 20)))
        if header.magic != ControlWire.magic { return .failure(.badMagic(header.magic)) }
        if header.protocolVersion < ControlWire.minCompatibleVersion { return .failure(.badVersion(header.protocolVersion)) }
        if header.payloadSize > UInt32(ControlWire.maxPayload) { return .failure(.payloadTooLarge(header.payloadSize)) }
        return .success(header)
    }
}

struct ControlFrame: Equatable, Sendable {
    /// The message type as sent (a type this program does not know is kept, and ignored).
    var rawType: UInt16
    var generation: ControlGeneration
    var payload: [UInt8]

    init(_ type: ControlMessageType, generation: ControlGeneration = .zero, payload: [UInt8] = []) {
        self.init(rawType: type.rawValue, generation: generation, payload: payload)
    }

    init(rawType: UInt16, generation: ControlGeneration, payload: [UInt8]) {
        self.rawType = rawType
        self.generation = generation
        self.payload = payload
    }

    var type: ControlMessageType? { ControlMessageType(rawValue: rawType) }

    /// build_control_packet: nil for a payload over the limit (nothing is sent).
    func encoded() -> [UInt8]? {
        guard payload.count <= ControlWire.maxPayload else { return nil }
        var bytes = ControlHeader(messageType: rawType, payloadSize: UInt32(payload.count), generation: generation).encoded()
        bytes.append(contentsOf: payload)
        return bytes
    }

    /// parse_control_packet: a whole packet (header and payload, nothing more, nothing less).
    static func parse(_ packet: [UInt8]) -> Result<ControlFrame, ControlWireError> {
        switch ControlHeader.decode(packet) {
        case let .failure(error):
            return .failure(error)
        case let .success(header):
            guard packet.count == ControlWire.headerSize + Int(header.payloadSize) else {
                return .failure(.badLength(packet.count))
            }
            return .success(ControlFrame(rawType: header.messageType, generation: header.generation,
                                         payload: Array(packet[ControlWire.headerSize...])))
        }
    }
}

enum ControlPayload {
    /// ControlSubscribe: what the server requires (process_id != 0, pointer size 4 or 8, reserved 0).
    static func subscribe(processID: UInt32, pointerSize: UInt16 = UInt16(MemoryLayout<UnsafeRawPointer>.size)) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.appendLittleEndian(processID)
        bytes.appendLittleEndian(pointerSize)
        bytes.appendLittleEndian(UInt16(0))
        return bytes
    }
}

/// ControlMutationResult.
struct ControlMutationResult: Equatable, Sendable {
    var succeeded: UInt32
    /// An errno value on macOS (ipc/include/cxxime/control_error_codes.h), 0 on success.
    var errorCode: UInt32

    /// decode_control_mutation_result: the first 8 bytes of a payload of at least 8 bytes.
    static func decode(_ payload: [UInt8]) -> ControlMutationResult? {
        guard payload.count >= ControlWire.mutationResultBaselineSize else { return nil }
        return ControlMutationResult(succeeded: payload.littleEndian(at: 0), errorCode: payload.littleEndian(at: 4))
    }

    func encoded() -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.appendLittleEndian(succeeded)
        bytes.appendLittleEndian(errorCode)
        return bytes
    }
}
