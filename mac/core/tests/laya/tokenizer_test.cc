// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// engine/src/laya/tokenizer.h on a made-up tokenizer.json (BPE and Unigram, a few dozen tokens:
// the expected ids are worked out by hand from the merge ranks and the scores, see the comments),
// with every file in a folder whose name is not ASCII.
//
//  1. BPE: merge ranks decide (not the position), equal ranks go left first, byte fallback,
//     fuse_unk when a character has no byte tokens, Metaspace (the leading "▁", runs of spaces).
//  2. Added tokens: longest match, lstrip / rstrip, no normalizing around them.
//  3. Unigram: the best path by the scores, the left-most piece set on a tie, unknown characters
//     fused and spelled in bytes.
//  4. encode_no_prepend, token_id and the special ids.
//  5. tokenizer.bin: written beside the JSON (parents created), mapped, used without the JSON,
//     rebuilt when truncated or foreign, in memory when it cannot be written; written atomically
//     (a reader never sees a part of it); the old file stays valid for a process that maps it.
//     5b. The header of tokenizer.bin, one field changed at a time (section offsets not aligned
//     or past the end, the <mask> and added tokens outside the blob, sums that wrap, a Unigram
//     image without scores or <unk>): refused and rebuilt; the values just inside every edge kept.
//  6. Bad files (missing, directory, too big, not JSON, wrong type) throw; so does a file without
//     one of <bos> <eos> <mask> <pad>. The unknown token is the one the model names (Unigram's
//     unk_id, BPE's unk_token), "<unk>" only when it names none; an added token does not take
//     the id of a vocabulary entry of the same text; an added token "" does not stop encode
//     (a watchdog ends the test if it loops).
//  7. Many threads encoding the same tokenizer (the piece cache is shared, and is cleared when it
//     passes 50000 pieces): the same ids as a tokenizer used by one thread. The clearing itself
//     is seen in the heap: after 200000 distinct pieces it holds about 50000 pieces' worth.

#include <malloc/malloc.h>
#include <sys/stat.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <initializer_list>
#include <map>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

#include <json.hpp>
#include <laya/tokenizer.h>
#include <zhiyi/file.h>

#include "laya_test_util.h"

namespace {

namespace platform = zhiyi::platform;
using Ids = std::vector<int64_t>;

const std::string kMeta = "\xE2\x96\x81";  // ▁

struct Spec {
    bool unigram = false;
    bool bytes = true;         // the 256 <0xHH> tokens
    int missing_byte = -1;     // one of them left out
    bool bos = true;           // the <bos> token
    bool string_merges = false;  // "a b" instead of ["a", "b"]
    const char* type = nullptr;  // overrides the model type
    int extra_tokens = 0;        // more vocabulary: the image gets bigger
    bool eos = true, pad = true, mask = true;  // the other special tokens
    // The unknown token: unk_name names a token "<unknown>" added to the vocabulary, which is then
    // the model's unknown (Unigram: unk_id; BPE: unk_token), while "<unk>" stays a plain token.
    const char* unk_name = nullptr;
    bool unk = true;               // the token "<unk>"
    bool filler_first = false;     // a token "<s0>" before "<unk>", so that "<unk>" is not id 0
    bool unk_id_missing = false;   // Unigram: no "unk_id" at all
    bool unk_id_null = false;      // Unigram: "unk_id": null
    bool empty_added = false;      // an added token whose content is ""
    bool dup_added = false;        // an added token "ab" with a new id although "ab" is in the vocab
    bool one_byte_added = false;   // an added token "#" of a single byte
};

struct Built {
    std::string json;
    std::map<std::string, int64_t> ids;  // every token of the file by name
};

std::string byte_name(int b) {
    char name[8];
    std::snprintf(name, sizeof(name), "<0x%02X>", b);
    return name;
}

Built build(const Spec& spec) {
    Built out;
    std::vector<std::pair<std::string, double>> vocab;  // in id order
    auto add = [&](const std::string& token, double score = 0.0) {
        out.ids.emplace(token, static_cast<int64_t>(vocab.size()));
        vocab.emplace_back(token, score);
    };
    if (spec.filler_first) add("<s0>");
    if (spec.unk) add("<unk>");
    if (spec.bos) add("<bos>");
    if (spec.eos) add("<eos>");
    if (spec.pad) add("<pad>");
    if (spec.mask) add("<mask>");
    if (spec.unk_name) add(spec.unk_name);
    if (spec.bytes)
        for (int b = 0; b < 256; ++b)
            if (b != spec.missing_byte) add(byte_name(b));

    nlohmann::json merges = nlohmann::json::array();
    if (!spec.unigram) {
        for (const char* t : {"\xE2\x96\x81", "h", "e", "l", "o", "w", "r", "d", "a", "b", "c", "t", "x",
                              "\xE4\xB8\xAD", "\xE6\x96\x87", "ll", "he", "hell", "hello", "\xE2\x96\x81hello",
                              "\xE2\x96\x81w", "or", "\xE2\x96\x81wor", "ld", "\xE2\x96\x81world", "ab", "bc", "aa",
                              "\xE2\x96\x81" "a", "\xE2\x96\x81" "b"})
            add(t);
        // The rank is the position in the list.
        const char* pairs[][2] = {{"l", "l"},          {"h", "e"},   {"he", "ll"},  {"hell", "o"},
                                  {"\xE2\x96\x81", "hello"}, {"\xE2\x96\x81", "w"}, {"o", "r"},
                                  {"\xE2\x96\x81w", "or"}, {"l", "d"},   {"\xE2\x96\x81wor", "ld"},
                                  {"a", "b"},          {"b", "c"},   {"a", "a"},    {"\xE2\x96\x81", "a"},
                                  {"\xE2\x96\x81", "b"}};
        for (const auto& p : pairs) {
            if (spec.string_merges)
                merges.push_back(std::string(p[0]) + " " + p[1]);
            else
                merges.push_back({p[0], p[1]});
        }
    } else {
        add("\xE2\x96\x81", -3);
        add("a", -3);
        add("b", -3);
        add("c", -3);
        add("ab", -4);
        add("bc", -4.5);
        add("abc", -9);
        add("\xE2\x96\x81" "a", -4);
        add("\xE2\x96\x81" "ab", -5);
        add("x", -3);
        add("y", -3);
        add("xy", -6);
        add("\xE4\xB8\xAD", -5);
        add("\xE6\x96\x87", -5);
    }
    for (int i = 0; i < spec.extra_tokens; ++i) add("w" + std::to_string(i) + "\xE2\x96\x81" "z", -5);

    nlohmann::json model;
    model["type"] = spec.type ? spec.type : (spec.unigram ? "Unigram" : "BPE");
    if (spec.unigram) {
        if (spec.unk_id_null)
            model["unk_id"] = nullptr;
        else if (!spec.unk_id_missing)
            model["unk_id"] = out.ids.at(spec.unk_name ? spec.unk_name : "<unk>");
        model["byte_fallback"] = true;
        nlohmann::json v = nlohmann::json::array();
        for (const auto& [token, score] : vocab) v.push_back({token, score});
        model["vocab"] = v;
    } else {
        model["unk_token"] = spec.unk_name ? spec.unk_name : "<unk>";
        model["byte_fallback"] = true;
        nlohmann::json v = nlohmann::json::object();
        for (const auto& [token, score] : vocab) v[token] = out.ids.at(token);
        model["vocab"] = v;
        model["merges"] = merges;
    }
    // Added tokens: the special ones as in the real files (<mask> eats the space before it),
    // two that are only added tokens (not in the vocabulary): a prefix of <mask>, and one that
    // eats the spaces after it.
    nlohmann::json added = nlohmann::json::array();
    const int64_t next = static_cast<int64_t>(vocab.size());
    added.push_back({{"id", next}, {"content", "<ma"}, {"special", true}});  // before <mask>: the first match is the wrong one
    for (const char* t : {"<unk>", "<bos>", "<eos>", "<pad>"})
        if (out.ids.count(t)) added.push_back({{"id", out.ids.at(t)}, {"content", t}, {"special", true}});
    if (spec.mask)
        added.push_back({{"id", out.ids.at("<mask>")}, {"content", "<mask>"}, {"special", true}, {"lstrip", true}});
    added.push_back({{"id", next + 1}, {"content", "[R]"}, {"special", true}, {"rstrip", true}});
    out.ids["<ma"] = next;
    out.ids["[R]"] = next + 1;
    if (spec.empty_added) added.push_back({{"id", next + 2}, {"content", ""}, {"special", true}});
    // The vocabulary's "ab" keeps its id in the vocabulary; the added token's id is what a match
    // of the added token gives.
    if (spec.dup_added) added.push_back({{"id", next + 3}, {"content", "ab"}, {"special", false}});
    if (spec.one_byte_added) {
        added.push_back({{"id", next + 4}, {"content", "#"}, {"special", true}});
        out.ids["#"] = next + 4;
    }

    nlohmann::json root;
    root["model"] = model;
    root["added_tokens"] = added;
    out.json = root.dump();
    return out;
}

Ids want(const Built& b, std::initializer_list<const char*> names) {
    Ids ids;
    for (const char* n : names) ids.push_back(b.ids.at(n));
    return ids;
}

std::string show(const Ids& ids) {
    std::string s = "[";
    for (int64_t id : ids) s += std::to_string(id) + " ";
    return s + "]";
}

#define CHECK_IDS(got_expr, want_expr)                                                          \
    do {                                                                                        \
        const Ids got_ = (got_expr);                                                            \
        const Ids want_ = (want_expr);                                                          \
        if (got_ != want_) std::printf("  got %s, want %s\n", show(got_).c_str(), show(want_).c_str()); \
        CHECK(got_ == want_);                                                                   \
    } while (0)

struct Files {
    laya_test::TempDir dir{"laya-tok"};
    std::string json_path = dir.file("tokenizer.json");
    Built built;
    explicit Files(const Spec& spec) : built(build(spec)) {
        CHECK(laya_test::write_file(json_path, built.json));
    }
};

// ---------------------------------------------------------------- 1. BPE

void bpe_merges() {
    Files f{Spec{}};
    laya::BpeTokenizer t(f.json_path);
    const Built& b = f.built;
    CHECK(!t.mapped());

    // ▁hello▁world: "▁hello" is r0 l+l, r1 h+e, r2 he+ll, r3 hell+o, r4 ▁+hello; "▁world" is
    // r5 ▁+w, r6 o+r, r7 ▁w+or, r8 l+d, r9 ▁wor+ld.
    CHECK_IDS(t.encode("hello world"), want(b, {"▁hello", "▁world"}));
    CHECK_IDS(t.encode(" hello world"), want(b, {"▁hello", "▁world"}));  // no second "▁"
    CHECK_IDS(t.encode("中文"), want(b, {"▁", "中", "文"}));

    // The lowest rank first, wherever it is: "▁abc" has ▁+a (r13), a+b (r10), b+c (r11): a+b
    // goes first and takes the a, so ▁ stays alone. (The highest rank first would give ▁a bc.)
    CHECK_IDS(t.encode("abc"), want(b, {"▁", "ab", "c"}));
    // The same rank twice: the left one first. a+a (r12) at two places in a,a,a.
    CHECK_IDS(t.encode_no_prepend("aaa"), want(b, {"aa", "a"}));
    CHECK_IDS(t.encode("aaa"), want(b, {"▁", "aa", "a"}));

    // Metaspace: every space is a "▁", a piece ends before the next one.
    CHECK_IDS(t.encode("a  b"), want(b, {"▁a", "▁", "▁b"}));
    CHECK_IDS(t.encode("a "), want(b, {"▁a", "▁"}));
    CHECK_IDS(t.encode(" "), want(b, {"▁"}));
    CHECK_IDS(t.encode("   "), want(b, {"▁", "▁", "▁"}));
    CHECK_IDS(t.encode(""), Ids{});

    // Byte fallback: the bytes of a character that is not in the vocabulary, also of an
    // invalid sequence (one byte each).
    CHECK_IDS(t.encode("é"), want(b, {"▁", "<0xC3>", "<0xA9>"}));
    CHECK_IDS(t.encode("a\n"), want(b, {"▁a", "<0x0A>"}));
    CHECK_IDS(t.encode("a\xE4\xB8"), want(b, {"▁a", "<0xE4>", "<0xB8>"}));
    CHECK_IDS(t.encode("a\xE4z"), want(b, {"▁a", "<0xE4>", "<0x7A>"}));  // z is no token either
}

void bpe_old_merge_format() {
    Spec spec;
    spec.string_merges = true;  // "a b" strings, as the older files have
    Files f{spec};
    laya::BpeTokenizer t(f.json_path);
    CHECK_IDS(t.encode("hello world"), want(f.built, {"▁hello", "▁world"}));
    CHECK_IDS(t.encode("abc"), want(f.built, {"▁", "ab", "c"}));
}

void bpe_unknown_characters() {
    // No byte tokens: a character that is not in the vocabulary is <unk>, neighbours fused.
    Spec spec;
    spec.bytes = false;
    Files f{spec};
    laya::BpeTokenizer t(f.json_path);
    const Built& b = f.built;
    CHECK_IDS(t.encode("é"), want(b, {"▁", "<unk>"}));
    CHECK_IDS(t.encode("éé"), want(b, {"▁", "<unk>"}));                 // fuse_unk
    CHECK_IDS(t.encode("a\xC3\xA9\xC3\xA9" "b"), want(b, {"▁a", "<unk>", "b"}));
    CHECK_IDS(t.encode("é a é"), want(b, {"▁", "<unk>", "▁a", "▁", "<unk>"}));  // each piece alone
    CHECK_IDS(t.encode("a\xE4\xB8"), want(b, {"▁a", "<unk>"}));

    // One byte of the character missing: the character is <unk> although the other byte exists.
    Spec partial;
    partial.missing_byte = 0xA9;
    Files g{partial};
    laya::BpeTokenizer u(g.json_path);
    CHECK_IDS(u.encode("é"), want(g.built, {"▁", "<unk>"}));
    CHECK_IDS(u.encode("\xC3z"), want(g.built, {"▁", "<0xC3>", "<0x7A>"}));  // a lone byte that exists
}

// ---------------------------------------------------------------- 2. added tokens

void added_tokens() {
    Files f{Spec{}};
    laya::BpeTokenizer t(f.json_path);
    const Built& b = f.built;
    // <mask> has lstrip: the space before it goes; the text after it is a new segment (" b").
    CHECK_IDS(t.encode("a <mask> b"), want(b, {"▁a", "<mask>", "▁b"}));
    CHECK_IDS(t.encode("a<mask>b"), want(b, {"▁a", "<mask>", "▁b"}));
    CHECK_IDS(t.encode("a  <mask>"), want(b, {"▁a", "<mask>"}));         // all the spaces before it
    CHECK_IDS(t.encode("<mask><mask>"), want(b, {"<mask>", "<mask>"}));
    CHECK_IDS(t.encode("<mask>"), want(b, {"<mask>"}));
    // The longest added token that matches: <mask> and not its prefix <ma; the prefix alone is a token.
    CHECK_IDS(t.encode("<mask>"), Ids{b.ids.at("<mask>")});
    CHECK_IDS(t.encode("<mat"), want(b, {"<ma", "▁", "t"}));
    // rstrip: the spaces after [R] go; no lstrip, so a space before it stays (as "▁").
    CHECK_IDS(t.encode("[R]  x"), want(b, {"[R]", "▁", "x"}));
    CHECK_IDS(t.encode("a [R]"), want(b, {"▁a", "▁", "[R]"}));
    CHECK_IDS(t.encode("<bos>a<eos>"), want(b, {"<bos>", "▁a", "<eos>"}));
    // Not normalized around them: no "▁" in front of the first segment when it is an added token.
    CHECK_IDS(t.encode("<pad> "), want(b, {"<pad>", "▁"}));
    // The same with the next-word decoder's entry point.
    CHECK_IDS(t.encode_no_prepend("<mask>a"), want(b, {"<mask>", "a"}));
}

// ---------------------------------------------------------------- 3. Unigram

void unigram() {
    Spec spec;
    spec.unigram = true;
    Files f{spec};
    laya::BpeTokenizer t(f.json_path);
    const Built& b = f.built;
    // ▁abc: ▁ab+c = -8 beats ▁a+bc (-8.5), ▁a+b+c (-10), ▁+ab+c (-10), ▁+abc (-12).
    CHECK_IDS(t.encode("abc"), want(b, {"▁ab", "c"}));
    // ▁xy: ▁+xy and ▁+x+y both score -9: the longer piece, which starts first, keeps it
    // (a later candidate has to be strictly better).
    CHECK_IDS(t.encode("xy"), want(b, {"▁", "xy"}));
    CHECK_IDS(t.encode("a b"), want(b, {"▁a", "▁", "b"}));
    CHECK_IDS(t.encode("中文"), want(b, {"▁", "中", "文"}));
    CHECK_IDS(t.encode(""), Ids{});
    // Unknown characters: spelled in bytes, neighbours fused into one span.
    CHECK_IDS(t.encode("z"), want(b, {"▁", "<0x7A>"}));
    CHECK_IDS(t.encode("zz"), want(b, {"▁", "<0x7A>", "<0x7A>"}));
    CHECK_IDS(t.encode("é"), want(b, {"▁", "<0xC3>", "<0xA9>"}));
    CHECK_IDS(t.encode("aéb"), want(b, {"▁a", "<0xC3>", "<0xA9>", "b"}));
    CHECK_IDS(t.encode("a\xE4\xB8"), want(b, {"▁a", "<0xE4>", "<0xB8>"}));  // a cut character is one unknown
    CHECK_IDS(t.encode("a <mask> b"), want(b, {"▁a", "<mask>", "▁", "b"}));
    CHECK_IDS(t.encode_no_prepend("abc"), want(b, {"ab", "c"}));  // abc = -9, ab+c = -7

    Spec nobytes = spec;
    nobytes.bytes = false;
    Files g{nobytes};
    laya::BpeTokenizer u(g.json_path);
    CHECK_IDS(u.encode("z"), want(g.built, {"▁", "<unk>"}));
    CHECK_IDS(u.encode("zz"), want(g.built, {"▁", "<unk>"}));
    CHECK_IDS(u.encode("aéb"), want(g.built, {"▁a", "<unk>", "b"}));
}

// ---------------------------------------------------------------- 4. the rest of the interface

void ids_and_no_prepend() {
    Files f{Spec{}};
    laya::BpeTokenizer t(f.json_path);
    const Built& b = f.built;
    CHECK(t.token_id("▁hello") == b.ids.at("▁hello"));
    CHECK(t.token_id("hello") == b.ids.at("hello"));
    CHECK(t.token_id("<0x41>") == b.ids.at("<0x41>"));
    CHECK(t.token_id("no such token") == -1);
    CHECK(t.token_id("") == -1);
    CHECK(t.token_id("▁hell") == -1);  // a prefix of a token is not a token
    CHECK(t.cls_id() == b.ids.at("<bos>"));
    CHECK(t.sep_id() == b.ids.at("<eos>"));
    CHECK(t.mask_id() == b.ids.at("<mask>"));
    CHECK(t.pad_id() == b.ids.at("<pad>"));
    CHECK(t.unk_id() == b.ids.at("<unk>"));
    CHECK(t.mask_token() == "<mask>");

    // No "▁" put in front: the text continues other text.
    CHECK_IDS(t.encode_no_prepend("hello"), want(b, {"hello"}));
    CHECK_IDS(t.encode_no_prepend("world"), want(b, {"w", "or", "ld"}));
    CHECK_IDS(t.encode_no_prepend(" hello"), want(b, {"▁hello"}));  // an own space is a "▁"
    CHECK_IDS(t.encode_no_prepend("hello world"), want(b, {"hello", "▁world"}));
    CHECK_IDS(t.encode_no_prepend(""), Ids{});
}

// ---------------------------------------------------------------- 5. tokenizer.bin

const char* const kSamples[] = {"hello world", "abc", "aaa", "中文 é", "a <mask> b", "[R]  x", "\n", "", "zzz"};

void same_ids(const laya::BpeTokenizer& a, const laya::BpeTokenizer& b) {
    for (const char* s : kSamples) {
        CHECK(a.encode(s) == b.encode(s));
        CHECK(a.encode_no_prepend(s) == b.encode_no_prepend(s));
    }
}

bool list_names(const std::string& dir, std::vector<std::string>* names) {
    std::vector<platform::DirectoryEntry> entries;
    if (!platform::list_directory(dir, &entries)) return false;
    names->clear();
    for (const auto& e : entries) names->push_back(e.name);
    return true;
}

// `bytes` written as the bin: refused when mapped, so the tokenizer is built from the JSON (the same
// ids as `plain`) and the bin is written again (`image`, byte for byte). A cache that was accepted
// instead keeps the bad bytes on the disk.
void expect_rebuilt(const std::string& json_path, const laya::BpeTokenizer& plain, const std::string& bin,
                    const std::string& image, const char* what, const std::string& bytes) {
    CHECK(laya_test::write_file(bin, bytes));
    laya::BpeTokenizer t(json_path, bin);
    if (!t.mapped()) std::printf("  %s: not mapped\n", what);
    CHECK(t.mapped());
    same_ids(plain, t);
    const bool rewritten = laya_test::read_file(bin) == image;
    if (!rewritten) std::printf("  %s: the bad cache was accepted (not rewritten)\n", what);
    CHECK(rewritten);
}

void cache_file() {
    Files f{Spec{}};
    const laya::BpeTokenizer plain(f.json_path);
    const std::string bin_dir = f.dir.file("cache \xE7\xBC\x93\xE5\xAD\x98/sub");  // 缓存, not there yet
    const std::string bin = bin_dir + "/tokenizer.bin";
    {
        laya::BpeTokenizer t(f.json_path, bin);
        CHECK(t.mapped());                       // written, then mapped
        CHECK(platform::file_exists(bin));
        same_ids(plain, t);
        std::vector<std::string> names;
        CHECK(list_names(bin_dir, &names));
        CHECK((names == std::vector<std::string>{"tokenizer.bin"}));  // no temporary file left
    }
    std::string image = laya_test::read_file(bin);
    CHECK(image.size() > 2000 && image.compare(0, 8, "ZYTOK002") == 0);
    // Used without the JSON (and the JSON path is not even read).
    {
        laya::BpeTokenizer t(f.dir.file("gone.json"), bin);
        CHECK(t.mapped());
        same_ids(plain, t);
        CHECK(t.token_id("▁hello") == f.built.ids.at("▁hello"));
        CHECK(t.mask_token() == "<mask>");
    }
    // No bin and no JSON: an error, not an empty tokenizer.
    {
        bool threw = false;
        try {
            laya::BpeTokenizer t(f.dir.file("gone.json"), f.dir.file("none.bin"));
        } catch (const std::runtime_error&) {
            threw = true;
        }
        CHECK(threw);
        CHECK(!platform::file_exists(f.dir.file("none.bin")));
    }

    // A file that is not a valid image is rebuilt from the JSON and the bin is made good again.
    const auto broken = [&](const char* what, const std::string& bytes) {
        expect_rebuilt(f.json_path, plain, bin, image, what, bytes);
    };
    broken("truncated in the header", image.substr(0, 100));
    broken("truncated in the sections", image.substr(0, image.size() / 2));
    broken("one byte short", image.substr(0, image.size() - 1));
    broken("empty", "");
    broken("foreign", std::string(image.size(), 'x'));
    broken("magic only", image.substr(0, 8) + std::string(image.size() - 8, '\xFF'));
    broken("magic and zeros", image.substr(0, 8) + std::string(image.size() - 8, '\0'));
    {   // The magic of another version.
        std::string other = image;
        other[7] = '1';
        broken("old version", other);
    }

    // Cannot be written (its folder is a file): the tokenizer works from memory.
    CHECK(laya_test::write_file(f.dir.file("a file"), "x"));
    {
        laya::BpeTokenizer t(f.json_path, f.dir.file("a file") + "/tokenizer.bin");
        CHECK(!t.mapped());
        same_ids(plain, t);
    }
    // A bin that is a folder: not mapped, not replaced, but the tokenizer works.
    CHECK(platform::create_directories(f.dir.file("a folder.bin")));
    {
        laya::BpeTokenizer t(f.json_path, f.dir.file("a folder.bin"));
        CHECK(!t.mapped());
        same_ids(plain, t);
    }
    CHECK(platform::directory_exists(f.dir.file("a folder.bin")));
}

void cache_unigram() {
    Spec spec;
    spec.unigram = true;
    Files f{spec};
    const laya::BpeTokenizer plain(f.json_path);
    const std::string bin = f.dir.file("u.bin");
    {
        laya::BpeTokenizer t(f.json_path, bin);
        CHECK(t.mapped());
        same_ids(plain, t);
    }
    laya::BpeTokenizer t(f.dir.file("gone.json"), bin);
    CHECK(t.mapped());
    same_ids(plain, t);
    CHECK_IDS(t.encode("xy"), want(f.built, {"▁", "xy"}));
}

// A process that has the old bin mapped goes on reading the old image when another one replaces
// the file (the bin is replaced by a rename, never written in place).
void cache_replaced_while_mapped() {
    Files f{Spec{}};
    const std::string bin = f.dir.file("m.bin");
    laya::BpeTokenizer a(f.json_path, bin);
    CHECK(a.mapped());
    const Ids before = a.encode("hello world");
    // Another file at the path, then a tokenizer of a different vocabulary writes its own image.
    CHECK(laya_test::write_file(bin, "not an image"));
    Spec other;
    other.unigram = true;
    Files g{other};
    laya::BpeTokenizer b(g.json_path, bin);
    CHECK(b.mapped());
    CHECK_IDS(b.encode("xy"), want(g.built, {"▁", "xy"}));
    CHECK(a.encode("hello world") == before);
    CHECK_IDS(a.encode("hello world"), want(f.built, {"▁hello", "▁world"}));
    // And the new bin is the other one's.
    laya::BpeTokenizer c(f.dir.file("gone.json"), bin);
    CHECK_IDS(c.encode("xy"), want(g.built, {"▁", "xy"}));
}

// While a tokenizer builds and writes its bin, a reader that looks at the path every moment sees no
// file or the whole file, never a part (a temporary file beside it, renamed over the path). The
// bin is about 1 MB and removed before every build, 25 builds.
void cache_written_atomically() {
    Spec spec;
    spec.extra_tokens = 60000;
    Files f{spec};
    const std::string bin = f.dir.file("atomic.bin");
    uint64_t full = 0;
    {
        laya::BpeTokenizer t(f.json_path, bin);
        platform::FileInfo info;
        CHECK(platform::get_file_info(bin, &info));
        full = info.size;
        std::printf("  image of %llu bytes\n", static_cast<unsigned long long>(full));
        CHECK(full > 1000000);
    }
    std::atomic<bool> stop{false};
    std::atomic<int> partial{0}, seen_whole{0}, looks{0};
    std::thread reader([&] {
        while (!stop.load()) {
            platform::FileInfo info;
            if (platform::get_file_info(bin, &info)) {
                if (info.size != full) partial.fetch_add(1);
                else seen_whole.fetch_add(1);
            }
            looks.fetch_add(1);
        }
    });
    for (int round = 0; round < 25; ++round) {
        ::unlink(bin.c_str());
        laya::BpeTokenizer t(f.json_path, bin);
        CHECK(t.mapped());
        std::this_thread::sleep_for(std::chrono::milliseconds(3));  // the whole file is there for the reader to see
    }
    stop.store(true);
    reader.join();
    std::printf("  atomic write: %d looks, %d whole, %d partial\n", looks.load(), seen_whole.load(), partial.load());
    CHECK(partial.load() == 0);
    CHECK(seen_whole.load() > 0);  // the reader did see the file
    std::vector<std::string> names;
    CHECK(list_names(f.dir.path(), &names));
    for (const auto& n : names) CHECK(n.find(".tmp") == std::string::npos);
}

// ---------------------------------------------------------------- 6. bad files

template <class F>
bool throws_runtime_error(F&& f, std::string* what = nullptr) {
    try {
        f();
    } catch (const std::runtime_error& e) {
        if (what) *what = e.what();
        return true;
    } catch (...) {
    }
    return false;
}

template <class F>
bool throws_anything(F&& f) {
    try {
        f();
    } catch (...) {
        return true;
    }
    return false;
}

void bad_files() {
    laya_test::TempDir dir("laya-tokbad");
    std::string what;
    // Missing: names the path.
    CHECK(throws_runtime_error([&] { laya::BpeTokenizer t(dir.file("none.json")); }, &what));
    CHECK(what.find("cannot open tokenizer") != std::string::npos && what.find(dir.file("none.json")) != std::string::npos);
    // A folder.
    CHECK(platform::create_directories(dir.file("folder.json")));
    CHECK(throws_runtime_error([&] { laya::BpeTokenizer t(dir.file("folder.json")); }));
    // Too big to be a tokenizer (a sparse file: nothing is read for it).
    CHECK(laya_test::make_sparse_file(dir.file("big.json"), uint64_t{300} << 20));
    const auto start = std::chrono::steady_clock::now();
    CHECK(throws_runtime_error([&] { laya::BpeTokenizer t(dir.file("big.json")); }, &what));
    CHECK(what.find("cannot open tokenizer") != std::string::npos);
    CHECK(std::chrono::steady_clock::now() - start < std::chrono::seconds(5));
    // Not JSON, empty, truncated JSON.
    CHECK(laya_test::write_file(dir.file("text.json"), "not json"));
    CHECK(throws_anything([&] { laya::BpeTokenizer t(dir.file("text.json")); }));
    CHECK(laya_test::write_file(dir.file("empty.json"), ""));
    CHECK(throws_anything([&] { laya::BpeTokenizer t(dir.file("empty.json")); }));
    const Built ok = build(Spec{});
    CHECK(laya_test::write_file(dir.file("cut.json"), ok.json.substr(0, ok.json.size() / 2)));
    CHECK(throws_anything([&] { laya::BpeTokenizer t(dir.file("cut.json")); }));
    CHECK(laya_test::write_file(dir.file("array.json"), "[1,2]"));
    CHECK(throws_anything([&] { laya::BpeTokenizer t(dir.file("array.json")); }));
    // Another model type.
    Spec wordpiece;
    wordpiece.type = "WordPiece";
    CHECK(laya_test::write_file(dir.file("wp.json"), build(wordpiece).json));
    CHECK(throws_runtime_error([&] { laya::BpeTokenizer t(dir.file("wp.json")); }, &what));
    CHECK(what.find("only BPE and Unigram") != std::string::npos);
    // No <bos>.
    Spec nobos;
    nobos.bos = false;
    CHECK(laya_test::write_file(dir.file("nobos.json"), build(nobos).json));
    CHECK(throws_runtime_error([&] { laya::BpeTokenizer t(dir.file("nobos.json")); }, &what));
    CHECK(what.find("<bos>") != std::string::npos);
    // A good file in the same folder still loads.
    CHECK(laya_test::write_file(dir.file("ok.json"), ok.json));
    laya::BpeTokenizer t(dir.file("ok.json"));
    CHECK_IDS(t.encode("hello"), want(ok, {"▁hello"}));
}

// ---------------------------------------------------------------- 5b. the header of tokenizer.bin
//
// One field of a good image changed at a time: attach() must refuse it (the image is rebuilt from
// the JSON and written again). The offsets are those of BpeTokenizer::Header (tokenizer.h); the
// test checks them against the image first, so a change of the layout fails here, loudly.

namespace hdr {
constexpr size_t kNAdded = 16, kBlobSize = 20, kUnk = 24, kMaskOff = 2112, kMaskLen = 2116,
                 kVocabOff = 2120, kMergeKey = 2136, kAdded = 2152, kBlob = 2160, kUnigram = 2168,
                 kNScores = 2172, kScores = 2176, kSize = 2200;
constexpr size_t kAddedRecord = 16;  // Added: off, len, id, lstrip, rstrip, pad[2]
}  // namespace hdr

uint32_t get_u32(const std::string& s, size_t at) {
    uint32_t v = 0;
    std::memcpy(&v, s.data() + at, 4);
    return v;
}
uint64_t get_u64(const std::string& s, size_t at) {
    uint64_t v = 0;
    std::memcpy(&v, s.data() + at, 8);
    return v;
}
std::string with_u32(std::string s, size_t at, uint32_t v) {
    std::memcpy(&s[at], &v, 4);
    return s;
}
std::string with_u64(std::string s, size_t at, uint64_t v) {
    std::memcpy(&s[at], &v, 8);
    return s;
}

// The layout the patches below rely on, read back from a good image.
bool header_as_expected(const std::string& image, size_t n_added, bool unigram) {
    bool ok = image.size() > hdr::kSize && image.compare(0, 8, "ZYTOK002") == 0;
    ok = ok && get_u64(image, hdr::kVocabOff) == hdr::kSize;  // the first section: right after the header
    ok = ok && get_u32(image, hdr::kNAdded) == n_added;
    ok = ok && get_u32(image, hdr::kUnigram) == (unigram ? 1u : 0u);
    ok = ok && get_u32(image, hdr::kMaskLen) == 6;
    const uint64_t blob = get_u64(image, hdr::kBlob);
    const uint32_t blob_size = get_u32(image, hdr::kBlobSize);
    ok = ok && blob + blob_size == image.size();  // the blob is the last section
    ok = ok && image.compare(blob + get_u32(image, hdr::kMaskOff), 6, "<mask>") == 0;
    const uint64_t added = get_u64(image, hdr::kAdded);
    ok = ok && image.compare(blob + get_u32(image, added), get_u32(image, added + 4), "<ma") == 0;  // the first added token
    if (!ok) std::printf("  the header of tokenizer.bin is not laid out as this test expects\n");
    return ok;
}

void cache_header_fields() {
    Files f{Spec{}};
    const laya::BpeTokenizer plain(f.json_path);
    const std::string bin = f.dir.file("h.bin");
    { laya::BpeTokenizer t(f.json_path, bin); CHECK(t.mapped()); }
    const std::string image = laya_test::read_file(bin);
    if (!header_as_expected(image, 7, false)) {
        CHECK(false);
        return;
    }
    const uint32_t blob_size = get_u32(image, hdr::kBlobSize);
    const uint64_t size = image.size();
    const auto refused = [&](const char* what, const std::string& bytes) {
        expect_rebuilt(f.json_path, plain, bin, image, what, bytes);
    };
    // Section offsets: a section must start 8-byte aligned and inside the file, also when it is
    // empty (a BPE image has no scores: n_scores = 0).
    CHECK(get_u32(image, hdr::kNScores) == 0);
    refused("empty section not aligned", with_u64(image, hdr::kScores, hdr::kSize + 1));
    refused("empty section at an odd offset in the file", with_u64(image, hdr::kScores, (size & ~uint64_t{7}) - 4));
    refused("merge keys not aligned", with_u64(image, hdr::kMergeKey, get_u64(image, hdr::kMergeKey) + 4));
    refused("empty section past the end", with_u64(image, hdr::kScores, (size + 15) & ~uint64_t{7}));
    refused("empty section far past the end", with_u64(image, hdr::kScores, uint64_t{1} << 40));
    refused("section past the end", with_u64(image, hdr::kMergeKey, (size + 15) & ~uint64_t{7}));
    // The <mask> token inside the blob: its offset, its length, and the two whose uint32 sum wraps.
    refused("mask past the blob", with_u32(image, hdr::kMaskOff, blob_size - 3));
    refused("mask just past the blob", with_u32(image, hdr::kMaskOff, blob_size - 5));
    refused("mask too long", with_u32(image, hdr::kMaskLen, 7 + get_u32(image, hdr::kBlobSize)));
    refused("mask offset wraps", with_u32(image, hdr::kMaskOff, 0xFFFFFFFCu));
    refused("mask length wraps", with_u32(image, hdr::kMaskLen, 0xFFFFFFFFu));
    // An added token inside the blob.
    const uint64_t added = get_u64(image, hdr::kAdded);
    refused("added token past the blob", with_u32(image, added, blob_size));
    refused("added token runs past the blob", with_u32(image, added + 4, blob_size));
    refused("last added token past the blob", with_u32(image, added + 6 * hdr::kAddedRecord, blob_size - 1));
    refused("added token length wraps", with_u32(image, added + 4, 0xFFFFFFFFu));
    refused("added count too big for its section", with_u32(image, hdr::kNAdded, 1u << 30));
    // A BPE image marked Unigram has no scores.
    refused("BPE image marked unigram", with_u32(image, hdr::kUnigram, 1));
    // Just inside every edge: still accepted (the checks are not one off).
    {
        // The mask token as the last 7 bytes of the blob: ends exactly at its end.
        const std::string edge = with_u32(with_u32(image, hdr::kMaskOff, blob_size - 7), hdr::kMaskLen, 7);
        CHECK(laya_test::write_file(bin, edge));
        laya::BpeTokenizer t(f.json_path, bin);
        CHECK(t.mapped() && laya_test::read_file(bin) == edge);
        CHECK(t.mask_token() == image.substr(get_u64(image, hdr::kBlob) + blob_size - 7, 7));
    }
    {
        const std::string edge = with_u64(image, hdr::kScores, size & ~uint64_t{7});  // an empty section at the end
        CHECK(laya_test::write_file(bin, edge));
        laya::BpeTokenizer t(f.json_path, bin);
        CHECK(t.mapped() && laya_test::read_file(bin) == edge);
        same_ids(plain, t);
    }
}

void cache_header_unigram() {
    Spec spec;
    spec.unigram = true;
    Files f{spec};
    const laya::BpeTokenizer plain(f.json_path);
    const std::string bin = f.dir.file("hu.bin");
    { laya::BpeTokenizer t(f.json_path, bin); CHECK(t.mapped()); }
    const std::string image = laya_test::read_file(bin);
    if (!header_as_expected(image, 7, true)) {
        CHECK(false);
        return;
    }
    CHECK(get_u32(image, hdr::kNScores) == f.built.ids.size() - 2);  // every vocab piece; <ma and [R] are added only
    CHECK(static_cast<int64_t>(get_u64(image, hdr::kUnk)) == f.built.ids.at("<unk>"));
    const auto refused = [&](const char* what, const std::string& bytes) {
        expect_rebuilt(f.json_path, plain, bin, image, what, bytes);
    };
    refused("unigram without scores", with_u32(image, hdr::kNScores, 0));
    refused("unigram without <unk>", with_u64(image, hdr::kUnk, static_cast<uint64_t>(int64_t{-1})));
    refused("unigram scores past the end", with_u32(image, hdr::kNScores, 1u << 28));
}

// ---------------------------------------------------------------- 6b. the special and unknown ids

void special_tokens_required() {
    laya_test::TempDir dir("laya-tokspecial");
    struct Case {
        const char* name;
        Spec spec;
    };
    Spec no_eos, no_pad, no_mask, no_bos;
    no_eos.eos = false;
    no_pad.pad = false;
    no_mask.mask = false;
    no_bos.bos = false;
    Spec uni_no_pad = no_pad;
    uni_no_pad.unigram = true;
    for (const Case& c : {Case{"no <eos>", no_eos}, Case{"no <pad>", no_pad}, Case{"no <mask>", no_mask},
                          Case{"no <bos>", no_bos}, Case{"unigram, no <pad>", uni_no_pad}}) {
        const std::string path = dir.file("special.json");
        CHECK(laya_test::write_file(path, build(c.spec).json));
        std::string what;
        const bool threw = throws_runtime_error([&] { laya::BpeTokenizer t(path); }, &what);
        if (!threw) std::printf("  %s: accepted\n", c.name);
        CHECK(threw);
        CHECK(what.find("<bos>/<eos>/<mask>/<pad>") != std::string::npos);
        // ...and nothing is cached for it.
        const std::string bin = dir.file("special.bin");
        CHECK(throws_runtime_error([&] { laya::BpeTokenizer t(path, bin); }));
        CHECK(!platform::file_exists(bin));
    }
}

// The unknown token is the one the model names (Unigram's unk_id, BPE's unk_token), not whatever
// "<unk>" is; "<unk>" is the fallback when the model names none.
void unknown_token_named_by_the_model() {
    {   // Unigram, unk_id = the id of "<unknown>" (not that of "<unk>").
        Spec spec;
        spec.unigram = true;
        spec.bytes = false;
        spec.unk_name = "<unknown>";
        Files f{spec};
        const Built& b = f.built;
        CHECK(b.ids.at("<unknown>") != b.ids.at("<unk>"));
        laya::BpeTokenizer t(f.json_path);
        CHECK(t.unk_id() == b.ids.at("<unknown>"));
        CHECK_IDS(t.encode("z"), want(b, {"▁", "<unknown>"}));
        CHECK_IDS(t.encode("aéb"), want(b, {"▁a", "<unknown>", "b"}));
        CHECK_IDS(t.encode("zz"), want(b, {"▁", "<unknown>"}));  // fused under the model's unknown
        CHECK(t.token_id("<unk>") == b.ids.at("<unk>"));        // "<unk>" is a plain token here
        // The same from the cache.
        const std::string bin = f.dir.file("unk.bin");
        { laya::BpeTokenizer w(f.json_path, bin); CHECK(w.mapped()); }
        laya::BpeTokenizer m(f.dir.file("gone.json"), bin);
        CHECK(m.mapped() && m.unk_id() == b.ids.at("<unknown>"));
        CHECK_IDS(m.encode("z"), want(b, {"▁", "<unknown>"}));
    }
    for (const bool null_id : {false, true}) {  // Unigram without a usable unk_id: "<unk>", wherever it is
        Spec spec;
        spec.unigram = true;
        spec.bytes = false;
        spec.filler_first = true;
        spec.unk_id_missing = !null_id;
        spec.unk_id_null = null_id;
        Files f{spec};
        CHECK(f.built.ids.at("<unk>") == 1);
        laya::BpeTokenizer t(f.json_path);
        CHECK(t.unk_id() == 1);
        CHECK_IDS(t.encode("z"), want(f.built, {"▁", "<unk>"}));
    }
    {   // Unigram with neither: refused (an unknown character would have no id).
        Spec spec;
        spec.unigram = true;
        spec.unk = false;
        spec.unk_id_missing = true;
        Files f{spec};
        std::string what;
        CHECK(throws_runtime_error([&] { laya::BpeTokenizer t(f.json_path); }, &what));
        CHECK(what.find("unigram without scores or <unk>") != std::string::npos);
    }
    {   // BPE, unk_token "<unknown>".
        Spec spec;
        spec.bytes = false;
        spec.unk_name = "<unknown>";
        Files f{spec};
        laya::BpeTokenizer t(f.json_path);
        CHECK(t.unk_id() == f.built.ids.at("<unknown>"));
        CHECK_IDS(t.encode("é"), want(f.built, {"▁", "<unknown>"}));
        CHECK_IDS(t.encode("a\xC3\xA9\xC3\xA9" "b"), want(f.built, {"▁a", "<unknown>", "b"}));
    }
}

// An added token whose content the vocabulary already has with another id: the vocabulary's id
// stays the token's id (the first definition wins), as token_id() answers it.
void added_token_first_definition_wins() {
    Spec spec;
    spec.dup_added = true;
    Files f{spec};
    const int64_t vocab_ab = f.built.ids.at("ab");
    for (const bool cached : {false, true}) {
        const std::string bin = cached ? f.dir.file("dup.bin") : std::string();
        laya::BpeTokenizer t(f.json_path, bin);
        CHECK(t.mapped() == cached);
        CHECK(t.token_id("ab") == vocab_ab);
        CHECK(t.token_id("ab") != static_cast<int64_t>(f.built.ids.size()) + 1);  // not the added token's (next + 3)
        CHECK(t.token_id("\xE2\x96\x81hello") == f.built.ids.at("\xE2\x96\x81hello"));
    }
}

// An added token whose content is "": it matches nothing (an empty match would not move on in the
// text: encode would never end). The watchdog ends the process if it does not.
void empty_added_token() {
    for (const bool unigram : {false, true}) {
        Spec spec;
        spec.unigram = unigram;
        spec.empty_added = true;
        Files f{spec};
        Spec plain_spec;
        plain_spec.unigram = unigram;
        Files g{plain_spec};
        const laya::BpeTokenizer plain(g.json_path);
        laya_test::Watchdog watch(unigram ? "encode with an empty added token (unigram)" : "encode with an empty added token", 30);
        for (const bool cached : {false, true}) {
            laya::BpeTokenizer t(f.json_path, cached ? f.dir.file("empty.bin") : std::string());
            CHECK(t.mapped() == cached);
            for (const char* text : {"aa", "a <mask> b", "", "hello world", "x", "[R]  x"}) {
                CHECK(t.encode(text) == plain.encode(text));
                CHECK(t.encode_no_prepend(text) == plain.encode_no_prepend(text));
            }
            if (!unigram) CHECK_IDS(t.encode("aa"), want(f.built, {"▁", "aa"}));
        }
    }
}

// An added token of a single byte is matched like any other (only "" is skipped): "#" here, which
// the vocabulary does not have (as plain text it would be the byte <0x23>).
void one_byte_added_token() {
    for (const bool unigram : {false, true}) {
        Spec spec;
        spec.unigram = unigram;
        spec.one_byte_added = true;
        Files f{spec};
        const Built& b = f.built;
        for (const bool cached : {false, true}) {
            laya::BpeTokenizer t(f.json_path, cached ? f.dir.file("one byte.bin") : std::string());
            CHECK(t.mapped() == cached);
            CHECK_IDS(t.encode("#"), want(b, {"#"}));
            CHECK_IDS(t.encode("##"), want(b, {"#", "#"}));
            CHECK_IDS(t.encode_no_prepend("a#"), want(b, {"a", "#"}));
            if (unigram)
                CHECK_IDS(t.encode("a#b"), want(b, {"▁a", "#", "▁", "b"}));
            else
                CHECK_IDS(t.encode("a#b"), want(b, {"▁a", "#", "▁b"}));
        }
    }
}

// ---------------------------------------------------------------- 7. threads

void threads() {
    Files f{Spec{}};
    laya::BpeTokenizer shared(f.json_path);
    const laya::BpeTokenizer reference(f.json_path);
    constexpr int kThreads = 4;
    constexpr int kPerThread = 16000;  // 64000 distinct pieces: the piece cache (50000) is cleared
    auto word = [](int thread, int i) {
        // Unknown letters: bytes, one piece each. The common words are mixed in.
        if (i % 50 == 0) return std::string(i % 100 == 0 ? "hello world" : "abc aaa");
        return "q" + std::to_string(i * kThreads + thread) + (i % 3 == 0 ? " \xC3\xA9" : "");
    };
    std::vector<std::vector<Ids>> got(kThreads);
    std::vector<std::thread> pool;
    for (int th = 0; th < kThreads; ++th) {
        pool.emplace_back([&, th] {
            got[th].reserve(kPerThread);
            for (int i = 0; i < kPerThread; ++i) got[th].push_back(shared.encode(word(th, i)));
        });
    }
    for (auto& t : pool) t.join();
    int different = 0;
    for (int th = 0; th < kThreads; ++th)
        for (int i = 0; i < kPerThread; ++i)
            if (got[th][i] != reference.encode(word(th, i))) ++different;
    CHECK(different == 0);
    CHECK_IDS(shared.encode("hello world"), want(f.built, {"▁hello", "▁world"}));
}

// The piece cache is bounded: past 50000 pieces it is emptied (bpe_piece and unigram_piece). That
// can only be seen in the memory the process holds, so this measures the heap: the cost of a
// cached piece over the first 40000 (no clearing yet), then the heap after 200000 distinct pieces.
// Emptied, it holds at most 50001 pieces; never emptied, 200000. Under a sanitizer the allocator
// is not the system's and the heap is not measured (the test says so).
#if defined(__has_feature)
#if __has_feature(address_sanitizer) || __has_feature(thread_sanitizer)
#define LAYA_TEST_FOREIGN_ALLOCATOR 1
#endif
#endif

#ifndef LAYA_TEST_FOREIGN_ALLOCATOR
size_t heap_in_use() {
    malloc_statistics_t stats{};
    malloc_zone_statistics(nullptr, &stats);
    return stats.size_in_use;
}
#endif

void piece_cache_bound() {
#ifdef LAYA_TEST_FOREIGN_ALLOCATOR
    std::printf("  piece cache bound: not measured under a sanitizer's allocator\n");
#else
    for (const bool unigram : {false, true}) {
        Spec spec;
        spec.unigram = unigram;
        Files f{spec};
        laya::BpeTokenizer t(f.json_path);
        const auto piece = [](int i) { return "q" + std::to_string(i); };  // one piece each: ▁q<i>, in bytes
        CHECK(t.encode(piece(7)).size() == 3);                            // ▁, <0x71>, <0x37>
        const size_t start = heap_in_use();
        constexpr int kFirst = 40000, kAll = 200000;
        for (int i = 1000000; i < 1000000 + kFirst; ++i) t.encode(piece(i));
        const size_t after_first = heap_in_use();
        const double per_piece = (static_cast<double>(after_first) - static_cast<double>(start)) / kFirst;
        // The rest, the heap read every kStep pieces: where the cache is emptied and how much it
        // ever holds. Emptied when it holds more than 50000 pieces, i.e. at about 50000 pieces
        // here (one piece was cached before), 100000 and 150000.
        constexpr int kStep = 500;
        auto held_now = [&] { return (static_cast<double>(heap_in_use()) - static_cast<double>(start)) / per_piece; };
        double peak = static_cast<double>(kFirst), previous = static_cast<double>(kFirst);
        int first_drop = -1;  // pieces encoded when the heap first fell by 10000 pieces' worth or more
        for (int done = kFirst; done < kAll; done += kStep) {
            for (int i = 1000000 + done; i < 1000000 + done + kStep; ++i) t.encode(piece(i));
            const double h = held_now();
            peak = (std::max)(peak, h);
            if (first_drop < 0 && h < previous - 10000) first_drop = done + kStep;
            previous = h;
        }
        const double held = held_now();
        std::printf("  piece cache (%s): %.0f bytes a piece; at most about %.0f pieces' worth held, first emptied "
                    "after %d pieces; after %d pieces about %.0f pieces' worth held\n",
                    unigram ? "unigram" : "bpe", per_piece, peak, first_drop, kAll, held);
        CHECK(per_piece >= 32);  // a cached piece is a map node and a vector: measurable
        // The bound is 50000: never more than about that, first emptied between 49500 and 51000
        // pieces (a bound of 40000 or 60000 would be seen), and about 50000 left at the end (the
        // product's value is about 49500; never emptied: about 200000).
        CHECK(peak > 45000 && peak < 52000);
        CHECK(first_drop > 49500 && first_drop <= 51000);
        CHECK(held > 40000 && held < 60000);
        // And still right after it was emptied.
        CHECK(t.encode(piece(1000000)) == t.encode(piece(1000000)));
        CHECK(t.encode(piece(1000000)).size() == 9);
    }
#endif
}

}  // namespace

int main() {
    laya_test::guarded("bpe_merges", bpe_merges);
    laya_test::guarded("bpe_old_merge_format", bpe_old_merge_format);
    laya_test::guarded("bpe_unknown_characters", bpe_unknown_characters);
    laya_test::guarded("added_tokens", added_tokens);
    laya_test::guarded("unigram", unigram);
    laya_test::guarded("ids_and_no_prepend", ids_and_no_prepend);
    laya_test::guarded("cache_file", cache_file);
    laya_test::guarded("cache_unigram", cache_unigram);
    laya_test::guarded("cache_replaced_while_mapped", cache_replaced_while_mapped);
    laya_test::guarded("cache_written_atomically", cache_written_atomically);
    laya_test::guarded("cache_header_fields", cache_header_fields);
    laya_test::guarded("cache_header_unigram", cache_header_unigram);
    laya_test::guarded("bad_files", bad_files);
    laya_test::guarded("special_tokens_required", special_tokens_required);
    laya_test::guarded("unknown_token_named_by_the_model", unknown_token_named_by_the_model);
    laya_test::guarded("added_token_first_definition_wins", added_token_first_definition_wins);
    laya_test::guarded("empty_added_token", empty_added_token);
    laya_test::guarded("one_byte_added_token", one_byte_added_token);
    laya_test::guarded("threads", threads);
    laya_test::guarded("piece_cache_bound", piece_cache_bound);
    return laya_test::finish("laya_tokenizer_test");
}
