// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// phrase-oracle <inputs> <outputs>: what engine/src/custom_phrases.cc, as it is, makes of each
// input, for Tests/PhraseOracleTests.swift to compare the Swift port with.
// Both files are records of a 32-bit little-endian length and that many bytes. For each input the
// outputs are: the decoded text (decode_import_text, engine/src/import_text.cc), the reading as the
// user's own file, the reading as another program's file, the Rime reading (each with the four counts
// of what it skipped), serialize() of the first reading, serialize_rime() of it and the count it left
// out. An input that begins with "decode-only:" gives the decoded text of the rest and nothing else.
// "expand:<year> <month> <day> <hour> <minute> <second> <weekday>\n<phrase>" gives what the phrase types
// then (expand_custom_phrase) and whether a variable was filled.

#include <cxxime/custom_phrases.h>
#include <cxxime/import_text.h>

#include <cstdint>
#include <cstdio>
#include <ctime>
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

void write_phrases(std::FILE* out, const std::vector<cxxime::CustomPhrase>& phrases, const cxxime::PhraseSkips& skips) {
    for (const std::size_t count : {skips.bad_row, skips.bad_code, skips.bad_text, skips.over_limit}) {
        write_number(out, static_cast<std::uint32_t>(count));
    }
    write_number(out, static_cast<std::uint32_t>(phrases.size()));
    for (const auto& phrase : phrases) {
        write_record(out, phrase.code);
        write_number(out, static_cast<std::uint32_t>(phrase.position));
        write_record(out, phrase.text);
        write_number(out, static_cast<std::uint32_t>(phrase.outputs.size()));
        for (const auto& output : phrase.outputs) write_record(out, output);
    }
}

}  // namespace

int main(int argc, char** argv) {
    if (argc != 3) return 2;
    std::FILE* in = std::fopen(argv[1], "rb");
    std::FILE* out = std::fopen(argv[2], "wb");
    if (!in || !out) return 2;
    std::string bytes;
    const std::string decode_only = "decode-only:";
    while (read_record(in, &bytes)) {
        if (bytes.compare(0, decode_only.size(), decode_only) == 0) {
            write_record(out, cxxime::decode_import_text(bytes.substr(decode_only.size())));
            continue;
        }
        if (bytes.compare(0, 7, "expand:") == 0) {
            std::tm t{};
            const std::size_t line = bytes.find('\n');
            if (line == std::string::npos ||
                std::sscanf(bytes.c_str() + 7, "%d %d %d %d %d %d %d", &t.tm_year, &t.tm_mon, &t.tm_mday, &t.tm_hour,
                            &t.tm_min, &t.tm_sec, &t.tm_wday) != 7) {
                return 2;
            }
            t.tm_year -= 1900;
            t.tm_mon -= 1;
            bool filled = false;
            write_record(out, cxxime::expand_custom_phrase(bytes.substr(line + 1), t, &filled));
            write_number(out, filled ? 1 : 0);
            continue;
        }
        write_record(out, cxxime::decode_import_text(bytes));
        cxxime::PhraseSkips skips;
        const auto phrases = cxxime::parse_custom_phrases(bytes, &skips);
        write_phrases(out, phrases, skips);
        const auto imported = cxxime::parse_custom_phrases(bytes, &skips, true);
        write_phrases(out, imported, skips);
        const auto rime = cxxime::parse_rime_custom_phrases(bytes, &skips);
        write_phrases(out, rime, skips);
        write_record(out, cxxime::serialize_custom_phrases(phrases));
        std::size_t skipped = 0;
        write_record(out, cxxime::serialize_rime_custom_phrases(phrases, &skipped));
        write_number(out, static_cast<std::uint32_t>(skipped));
    }
    std::fclose(in);
    return std::fclose(out) == 0 ? 0 : 1;
}
