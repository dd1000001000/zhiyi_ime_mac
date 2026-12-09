// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include <zhiyi/sha256.h>

#include <CommonCrypto/CommonDigest.h>

#include <algorithm>
#include <cerrno>
#include <cstdio>
#include <vector>

#include <zhiyi/file.h>

namespace zhiyi {
namespace platform {

static_assert(sizeof(Sha256Digest) == CC_SHA256_DIGEST_LENGTH, "digest size");

struct Sha256::State {
    CC_SHA256_CTX context;
};

Sha256::Sha256()
    : state_(new State) {
    CC_SHA256_Init(&state_->context);
}

Sha256::~Sha256() = default;

void Sha256::update(const void* data, std::size_t size) {
    const auto* bytes = static_cast<const unsigned char*>(data);
    while (size > 0) {
        const auto chunk = static_cast<CC_LONG>(std::min<std::size_t>(size, 1u << 30));
        CC_SHA256_Update(&state_->context, bytes, chunk);
        bytes += chunk;
        size -= chunk;
    }
}

Sha256Digest Sha256::finish() {
    Sha256Digest digest = {};
    CC_SHA256_Final(digest.data(), &state_->context);
    CC_SHA256_Init(&state_->context);
    return digest;
}

std::string sha256_hex(const Sha256Digest& digest) {
    static const char kHex[] = "0123456789abcdef";
    std::string out;
    out.reserve(digest.size() * 2);
    for (const std::uint8_t byte : digest) {
        out += kHex[byte >> 4];
        out += kHex[byte & 0x0F];
    }
    return out;
}

std::string sha256_hex(std::string_view contents) {
    Sha256 hash;
    hash.update(contents.data(), contents.size());
    return sha256_hex(hash.finish());
}

bool sha256_file_hex(const std::string& path, std::string* hex, std::string* error) {
    hex->clear();
    std::FILE* file = open_file(path, "rb");
    if (!file) {
        if (error) *error = "open file failed: " + path + ": " + error_text(errno);
        return false;
    }
    Sha256 hash;
    std::vector<char> buffer(1 << 20);
    std::size_t count = 0;
    while ((count = std::fread(buffer.data(), 1, buffer.size(), file)) > 0) {
        hash.update(buffer.data(), count);
    }
    const bool failed = std::ferror(file) != 0;
    std::fclose(file);
    if (failed) {
        if (error) *error = "read file failed: " + path;
        return false;
    }
    *hex = sha256_hex(hash.finish());
    return true;
}

} // namespace platform
} // namespace zhiyi
