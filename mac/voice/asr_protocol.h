// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The frames between the recognizer proxy (remote_recognizer.cc, in the input method) and
// zhiyi-asr-worker, over the worker's stdin (requests) and stdout (replies). README.md, "Worker
// protocol". Both ends are programs of one build on one machine: numbers are in the machine's
// byte order (little-endian on every Mac).
//
// A frame is a 16 byte header and `body` bytes. One request, then its reply: the proxy never
// sends a second request before the first is answered.
#ifndef ZHIYI_MAC_VOICE_ASR_PROTOCOL_H_
#define ZHIYI_MAC_VOICE_ASR_PROTOCOL_H_

#include <cstddef>
#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

namespace zhiyi {
namespace asr {

constexpr char kMagic[4] = {'Z', 'Y', 'A', 'W'};
constexpr std::uint16_t kVersion = 1;

// A reply's type is its request's with kReply set.
enum Type : std::uint16_t {
    kLoad = 1,        // u32 kind, i32 threads, i32 gpu_device, u32 n, n strings (the files)
    kTranscribe = 2,  // u32 language, u32 itn, samples
    kStart = 3,       // u32 language
    kPartial = 4,     // samples
    kFinish = 5,      // samples
    kReply = 0x8000,  // u8 ok, string text, string error
};

// kLoad's kind, and the files of each, in order.
constexpr std::uint32_t kSenseVoice = 0;  // model, tokens
constexpr std::uint32_t kQwen = 1;        // encoder, decoder, tokens, mel, config

// samples: u32 count, count float32 (16 kHz mono, [-1, 1]); string: u32 bytes, UTF-8.
constexpr std::size_t kMaxRequestBody = 64u << 20;  // over 1000 s of sound
constexpr std::size_t kMaxReplyBody = 1u << 20;
constexpr std::size_t kMaxFiles = 8;
constexpr std::size_t kMaxPath = 4096;

struct Header {
    char magic[4];
    std::uint16_t version;
    std::uint16_t type;
    std::uint32_t id;  // the request's, echoed by its reply
    std::uint32_t body;
};
static_assert(sizeof(Header) == 16, "the frame header is 16 bytes");

inline Header make_header(std::uint16_t type, std::uint32_t id, std::size_t body) {
    Header header{};
    std::memcpy(header.magic, kMagic, sizeof(kMagic));
    header.version = kVersion;
    header.type = type;
    header.id = id;
    header.body = static_cast<std::uint32_t>(body);
    return header;
}

// Magic, version and a body no longer than `max_body`.
inline bool valid_header(const Header& header, std::size_t max_body) {
    return std::memcmp(header.magic, kMagic, sizeof(kMagic)) == 0 && header.version == kVersion &&
           header.body <= max_body;
}

struct Writer {
    std::vector<char> data;

    void bytes(const void* from, std::size_t size) {
        const char* p = static_cast<const char*>(from);
        data.insert(data.end(), p, p + size);
    }
    void u8(std::uint8_t value) { bytes(&value, sizeof(value)); }
    void u32(std::uint32_t value) { bytes(&value, sizeof(value)); }
    void i32(std::int32_t value) { bytes(&value, sizeof(value)); }
    void string(const std::string& value) {
        u32(static_cast<std::uint32_t>(value.size()));
        bytes(value.data(), value.size());
    }
    void samples(const float* from, std::size_t count) {
        u32(static_cast<std::uint32_t>(count));
        if (count) bytes(from, count * sizeof(float));
    }
};

// Every read checks what is left; after the first that fails, ok() is false for good.
class Reader {
public:
    Reader(const char* data, std::size_t size) : at_(data), left_(size) {}

    std::uint8_t u8() { return number<std::uint8_t>(); }
    std::uint32_t u32() { return number<std::uint32_t>(); }
    std::int32_t i32() { return number<std::int32_t>(); }
    std::string string(std::size_t max) {
        const std::uint32_t size = u32();
        if (!ok_ || size > max || size > left_) return fail<std::string>();
        std::string out(at_, size);
        skip(size);
        return out;
    }
    std::vector<float> samples() {
        const std::uint32_t count = u32();
        if (!ok_ || count > left_ / sizeof(float)) return fail<std::vector<float>>();
        std::vector<float> out(count);
        if (count) std::memcpy(out.data(), at_, count * sizeof(float));
        skip(count * sizeof(float));
        return out;
    }
    bool ok() const { return ok_; }
    // Everything was read and nothing was missing.
    bool done() const { return ok_ && left_ == 0; }

private:
    template <typename T>
    T number() {
        T value{};
        if (!ok_ || left_ < sizeof(T)) return fail<T>();
        std::memcpy(&value, at_, sizeof(T));
        skip(sizeof(T));
        return value;
    }
    template <typename T>
    T fail() {
        ok_ = false;
        return T();
    }
    void skip(std::size_t size) {
        at_ += size;
        left_ -= size;
    }

    const char* at_;
    std::size_t left_;
    bool ok_ = true;
};

}  // namespace asr
}  // namespace zhiyi

#endif  // ZHIYI_MAC_VOICE_ASR_PROTOCOL_H_
