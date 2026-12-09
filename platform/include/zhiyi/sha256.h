// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// SHA-256 (CommonCrypto here, BCrypt on Windows). Hex digests are 64 lowercase characters.
#ifndef ZHIYI_SHA256_H_
#define ZHIYI_SHA256_H_

#include <array>
#include <cstddef>
#include <cstdint>
#include <memory>
#include <string>
#include <string_view>

namespace zhiyi {
namespace platform {

using Sha256Digest = std::array<std::uint8_t, 32>;

class Sha256 {
public:
    Sha256();
    ~Sha256();
    Sha256(const Sha256&) = delete;
    Sha256& operator=(const Sha256&) = delete;

    void update(const void* data, std::size_t size);
    Sha256Digest finish(); // also starts over

private:
    struct State;
    std::unique_ptr<State> state_;
};

std::string sha256_hex(const Sha256Digest& digest);
std::string sha256_hex(std::string_view contents);
// False, with a message in *error, when the file cannot be read.
bool sha256_file_hex(const std::string& path, std::string* hex, std::string* error = nullptr);

} // namespace platform
} // namespace zhiyi

#endif // ZHIYI_SHA256_H_
