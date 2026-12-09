// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Between clip_regression_test.cc and clip_inprocess.cc, over pipes, so that neither sound nor
// recognized text is written anywhere. A request: u32 operation, u32 count, count float32; the
// answer: u32 ok, u32 bytes, the text. The program ends when its input does.
#ifndef ZHIYI_MAC_VOICE_TESTS_CLIP_PIPE_H_
#define ZHIYI_MAC_VOICE_TESTS_CLIP_PIPE_H_

#include <unistd.h>

#include <cerrno>
#include <cstddef>
#include <cstdint>
#include <string>

#include <cxxime/qwen_asr.h>
#include <zhiyi/unicode.h>

namespace clip {

constexpr std::uint32_t kWhole = 1;   // transcribe()
constexpr std::uint32_t kStream = 2;  // start(), partial() every kStep samples, finish()
constexpr std::uint32_t kPlain = 3;   // transcribe() with voice.itn off (SenseVoice)
constexpr std::size_t kStep = 8000;   // 0.5 s

inline bool read_exact(int fd, void* data, std::size_t size) {
    char* at = static_cast<char*>(data);
    while (size > 0) {
        const ssize_t got = read(fd, at, size);
        if (got <= 0) {
            if (got < 0 && errno == EINTR) continue;
            return false;
        }
        at += got;
        size -= static_cast<std::size_t>(got);
    }
    return true;
}

inline bool write_exact(int fd, const void* data, std::size_t size) {
    const char* at = static_cast<const char*>(data);
    while (size > 0) {
        const ssize_t written = write(fd, at, size);
        if (written < 0) {
            if (errno == EINTR) continue;
            return false;
        }
        at += written;
        size -= static_cast<std::size_t>(written);
    }
    return true;
}

inline std::wstring wide(const std::string& text) { return zhiyi::platform::utf8_to_wide(text); }

inline cxxime::voice::QwenFiles qwen_files(const std::string& dir) {
    return {wide(dir + "/qwen3-asr-encoder.onnx"), wide(dir + "/qwen3-asr-decoder.onnx"),
            wide(dir + "/qwen3-asr-tokens.txt"), wide(dir + "/qwen3-asr-mel.bin"), wide(dir + "/qwen3-asr.json")};
}

}  // namespace clip

#endif  // ZHIYI_MAC_VOICE_TESTS_CLIP_PIPE_H_
