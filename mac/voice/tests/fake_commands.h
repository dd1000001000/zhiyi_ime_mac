// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// How the tests tell fake_asr_worker.cc what to do.
#ifndef ZHIYI_MAC_VOICE_TESTS_FAKE_COMMANDS_H_
#define ZHIYI_MAC_VOICE_TESTS_FAKE_COMMANDS_H_

namespace fake {

// The first file of a load.
constexpr char kLoadCrash[] = "load-crash";
constexpr char kLoadHang[] = "load-hang";
constexpr char kLoadFail[] = "load-fail";
constexpr char kLoadCrashOnce[] = "load-crash-once";
// Or a file of this name in the first file's folder.
constexpr char kFolderLoadHang[] = "fake-load-hang";
constexpr char kFolderLoadCrash[] = "fake-load-crash";

// Commands, carried by the first sample. Add kOnce: only the first time (per mark folder).
enum Command {
    kNone = 0,
    kCrash = 1,
    kHang = 2,
    kError = 3,        // ok=false: the model failed, the process is fine
    kGarbage = 4,      // bytes that are no frame
    kHugeLength = 5,   // a header announcing 4 GB
    kTruncated = 6,    // half a reply, then exit
    kWrongId = 7,      // a reply to another request
    kStdoutNoise = 8,  // prints to stdout, then answers
    kBadBody = 9,      // a frame whose body is not a reply
    kOnce = 100,
};

constexpr float kBase = 1000.0f;
inline float sample_for(int command) { return kBase + static_cast<float>(command); }
inline int command_of(float first) { return first >= kBase ? static_cast<int>(first - kBase) : kNone; }

}  // namespace fake

#endif  // ZHIYI_MAC_VOICE_TESTS_FAKE_COMMANDS_H_
