// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// phrase-oracle <inputs> <outputs>: what engine/src/custom_phrases.cc, as it is, makes of each
// input, for Tests/PhraseOracleTests.swift to compare the Swift port with.
// Both files are records of a 32-bit little-endian length and that many bytes. For each input the
// outputs are: the decoded text, the Sogou reading, the Rime reading, serialize() of the Sogou
// reading, serialize_rime() of it and the count it left out.

#include <cxxime/custom_phrases.h>

#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

namespace {

bool read_record(std::FILE* in, std::string* out) {
    unsigned char head[4];
    if (std::fread(head, 1, 4, in) != 4) return false;
    const std::uint32_t size = head[0] | head[1] << 8 | head[2] << 16 |
                               static_cast<std::uint32_t>(head[3]) << 24;
    out->resize(size);
    return size == 0 || std::fread(&(*out)[0], 1, size, in) == size;
}

void write_number(std::FILE* out, std::uint32_t value) {
    for (int shift = 0; shift < 32; shift += 8) std::fputc((value >> shift) & 0xFF, out);
}

void write_record(std::FILE* out, const std::string& bytes) {
    write_number(out, static_cast<std::uint32_t>(bytes.size()));
    std::fwrite(bytes.data(), 1, bytes.size(), out);
}

void write_phrases(std::FILE* out, const std::vector<cxxime::CustomPhrase>& phrases) {
    write_number(out, static_cast<std::uint32_t>(phrases.size()));
    for (const auto& phrase : phrases) {
        write_record(out, phrase.code);
        write_number(out, static_cast<std::uint32_t>(phrase.position));
        write_record(out, phrase.text);
    }
}

}  // namespace

int main(int argc, char** argv) {
    if (argc != 3) return 2;
    std::FILE* in = std::fopen(argv[1], "rb");
    std::FILE* out = std::fopen(argv[2], "wb");
    if (!in || !out) return 2;
    std::string bytes;
    while (read_record(in, &bytes)) {
        write_record(out, cxxime::decode_phrase_file(bytes));
        const auto phrases = cxxime::parse_custom_phrases(bytes);
        write_phrases(out, phrases);
        write_phrases(out, cxxime::parse_rime_custom_phrases(bytes));
        write_record(out, cxxime::serialize_custom_phrases(phrases));
        std::size_t skipped = 0;
        write_record(out, cxxime::serialize_rime_custom_phrases(phrases, &skipped));
        write_number(out, static_cast<std::uint32_t>(skipped));
    }
    std::fclose(in);
    return std::fclose(out) == 0 ? 0 : 1;
}
