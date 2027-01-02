// Copyright (c) 2026 CxxIME Contributors. Apache License 2.0.

#ifndef CXXIME_CONTROL_PROTOCOL_H_
#define CXXIME_CONTROL_PROTOCOL_H_

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace cxxime {

constexpr std::uint32_t CONTROL_MAGIC = 0x43434647; // CCFG
constexpr std::uint16_t CONTROL_PROTOCOL_MIN_COMPATIBLE_VERSION = 1;
constexpr std::uint16_t CONTROL_PROTOCOL_VERSION = 1;
constexpr std::size_t CONTROL_MAX_PAYLOAD = 64 * 1024;
constexpr std::size_t CONTROL_SUBSCRIBE_BASELINE_SIZE = 8;
constexpr std::size_t CONTROL_MUTATION_RESULT_BASELINE_SIZE = 8;

// Control payload prefixes are frozen at the framed 0.4.0 baseline and are append-only.

enum class ControlMessageType : std::uint16_t {
    kSubscribe = 1,
    kConfigSnapshot = 2,
    kReplaceUserConfig = 3,
    kPatchUserConfig = 4,
    kMutationResult = 5,
    kPing = 6,
    kPong = 7,
    kLexiconRequest = 8,
    kLexiconResult = 9,
    kUserBackupRequest = 10,
    kUserBackupResult = 11,
    kWordListRequest = 12,
    kWordListResult = 13,
    kMcpRequest = 14,
    kMcpResult = 15,
    kMemoryRequest = 16,
    kMemoryResult = 17,
    // From here to 19 the Windows program's own (its text service draws the skin itself): reserved on the Mac.
    kSkinRequest = 18,
    kSkinPart = 19,
    kClearAppLanguages = 20,  // empty request, kMutationResult. Leaves the selected scope unchanged.
#ifndef _WIN32
    // Numbers from 100 on are the Mac's own: those below are the Windows program's, which adds to
    // them. The settings program has the same numbers (mac/settings/Sources/Core/ControlWire.swift).
    //
    // The user data folder of the macOS input method: where it is, whether a folder can take it,
    // and moving it there (JSON both ways; mac/bridge/ZYBDataMove.h). The Windows server does
    // not handle it (its settings program moves the data itself, settings/data_move.cc).
    kDataFolderRequest = 100,
    kDataFolderResult = 101,
    // The model plugins of the macOS input method: what is installed, import, confirm, delete
    // (JSON both ways; server/src/plugin_admin.h). The Windows server does not handle it (its
    // settings program does this on the files itself).
    kPluginRequest = 102,
    kPluginResult = 103,
    // 高级模型 in the macOS input method: whether its server runs, ending it, and the speed test (JSON
    // both ways; mac/bridge/ZYBUni.mm). The Windows settings program does this itself.
    kUniRequest = 104,
    kUniResult = 105,
    // The voice sample of "only my own voice" (own_voice.h) in the macOS input method, which records it: the
    // microphone's permission is its own (JSON both ways; mac/voice/include/zy_voice_sample.h). The Windows settings
    // program does this itself.
    kOwnVoiceRequest = 106,
    kOwnVoiceResult = 107,
    // Import of a word list with alternatives in it, and the preview of a phrase template, which need the
    // engine's own readers (JSON both ways; mac/core/list_tools.h). The Windows settings program has them itself.
    kListToolsRequest = 108,
    kListToolsResult = 109,
#endif
};

enum class UserConfigMutationKind : std::uint8_t {
    kReplace = 1,
    kMergePatch = 2,
};

struct ConfigGeneration {
    std::uint64_t server_epoch = 0;
    std::uint64_t revision = 0;
};

inline bool operator==(const ConfigGeneration& left, const ConfigGeneration& right) {
    return left.server_epoch == right.server_epoch && left.revision == right.revision;
}

inline bool operator!=(const ConfigGeneration& left, const ConfigGeneration& right) {
    return !(left == right);
}

#pragma pack(push, 1)
struct ControlHeader {
    std::uint32_t magic = CONTROL_MAGIC;
    std::uint16_t protocol_version = CONTROL_PROTOCOL_VERSION;
    ControlMessageType message_type = ControlMessageType::kPing;
    std::uint32_t payload_size = 0;
    std::uint64_t server_epoch = 0;
    std::uint64_t revision = 0;
};

struct ControlSubscribe {
    std::uint32_t process_id = 0;
    std::uint16_t pointer_size = 0;
    std::uint16_t reserved = 0;
};

struct ControlMutationResult {
    std::uint32_t succeeded = 0;
    // A Win32 error code on Windows, an errno value on macOS (control_error_codes.h).
    std::uint32_t error_code = 0;
};
#pragma pack(pop)

static_assert(sizeof(ControlHeader) == 28, "Unexpected control header size");
static_assert(sizeof(ControlSubscribe) >= CONTROL_SUBSCRIBE_BASELINE_SIZE,
              "ControlSubscribe is smaller than the 0.4.0 baseline");
static_assert(sizeof(ControlMutationResult) >= CONTROL_MUTATION_RESULT_BASELINE_SIZE,
              "ControlMutationResult is smaller than the 0.4.0 baseline");

struct ControlMessage {
    ControlMessageType type = ControlMessageType::kPing;
    ConfigGeneration generation;
    std::string payload;
};

bool build_control_packet(ControlMessageType type, ConfigGeneration generation, const void* payload,
                          std::size_t payload_size, std::vector<std::uint8_t>* packet);

bool parse_control_packet(const void* data, std::size_t size, ControlMessage* message);

bool decode_control_subscribe(const std::string& payload, ControlSubscribe* subscribe);

bool decode_control_mutation_result(const std::string& payload, ControlMutationResult* result);

} // namespace cxxime

#endif // CXXIME_CONTROL_PROTOCOL_H_
