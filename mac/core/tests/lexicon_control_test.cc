// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The control requests about what the user keeps (server/src), over a running SessionManager and
// the real dictionaries, each World with a user data folder of its own:
//
//  * handle_lexicon_control_request: add, query, replace, delete, save and import of the user
//    lexicon, the candidate order, and every refusal with its error code (an errno on macOS,
//    ipc/include/cxxime/control_error_codes.h: the test reads that table and holds the codes
//    against it);
//  * WordListService: word lists imported from files in UTF-8, UTF-16 (LE and BE, BOM), GBK, with
//    characters outside the BMP (a surrogate pair), then listed, reached by typing, and removed;
//    the refusals (a file that is not there, a name that is not a word list, the same file twice,
//    bytes that are no text);
//  * the custom phrases file (phrases/phrases.ini) as a user may leave it: UTF-8, UTF-16 LE, GBK.
//
// The reason for the encodings: wchar_t has 4 bytes on macOS, a file's UTF-16 is made of 16-bit
// units, and a lone surrogate must not reach the engine.
//
// Needs the dictionary bundle (ZHIYI_TEST_DATA_DIR, or ctest's fixture).

#include <atomic>
#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <functional>
#include <map>
#include <set>
#include <string>
#include <thread>
#include <vector>

#include <zhiyi/unicode.h>

#include <cxxime/custom_phrases.h>
#include <cxxime/lexicon_control.h>
#include <cxxime/word_list.h>
#include <cxxime/word_list_control.h>

#include "lexicon_control_handler.h"
#include "phrase_service.h"
#include "word_list_service.h"

#include "test_support.h"
#include "watchdog.h"
#include "world_support.h"

#ifndef ZHIYI_ERROR_CODES_H
#error "ZHIYI_ERROR_CODES_H: the path of ipc/include/cxxime/control_error_codes.h"
#endif

namespace {

using namespace world_support;
using namespace cxxime;

// ---- the table of control_error_codes.h ----

// Every errno the table names, with its value (the header names them; the values are the system's).
const std::map<std::string, int>& errno_names() {
    static const std::map<std::string, int> names = {
        {"ENOENT", ENOENT},       {"EILSEQ", EILSEQ},     {"EINVAL", EINVAL},
        {"EOVERFLOW", EOVERFLOW}, {"EFBIG", EFBIG},       {"ENOMEM", ENOMEM},
        {"EACCES", EACCES},       {"EROFS", EROFS},       {"ENOSPC", ENOSPC},
        {"EBUSY", EBUSY},         {"EAGAIN", EAGAIN},     {"ETIMEDOUT", ETIMEDOUT},
        {"EADDRINUSE", EADDRINUSE}, {"ENOTSUP", ENOTSUP}, {"ESTALE", ESTALE},
        {"ENODATA", ENODATA},     {"EBADF", EBADF},       {"ECANCELED", ECANCELED},
        {"EIO", EIO},
    };
    return names;
}

// The errno names in the rows of the table (the comment lines of the header, between "Win32 name"
// and the end of the table), as numbers.
const std::set<std::uint32_t>& table_codes() {
    static const std::set<std::uint32_t> codes = [] {
        std::set<std::uint32_t> out;
        const std::string text = read_file(ZHIYI_ERROR_CODES_H);
        const std::size_t begin = text.find("Win32 name");
        const std::size_t end = text.find("These are the values");
        CHECK(begin != std::string::npos && end != std::string::npos && begin < end);
        if (begin == std::string::npos || end == std::string::npos || begin >= end) return out;
        std::size_t line_start = begin;
        while (line_start < end) {
            std::size_t line_end = text.find('\n', line_start);
            if (line_end == std::string::npos || line_end > end) line_end = end;
            std::string line = text.substr(line_start, line_end - line_start);
            line_start = line_end + 1;
            // a row of the table: the first word that is the name of an errno (the Win32 names,
            // with ERROR_ in front, and the words of the meaning are never one)
            if (line.compare(0, 2, "//") != 0) continue;
            std::size_t position = 2;
            while (position < line.size()) {
                while (position < line.size() && line[position] == ' ') ++position;
                std::size_t word_end = position;
                while (word_end < line.size() && line[word_end] != ' ' && line[word_end] != ',') ++word_end;
                const auto found = errno_names().find(line.substr(position, word_end - position));
                if (found != errno_names().end()) {
                    out.insert(static_cast<std::uint32_t>(found->second));
                    break;
                }
                position = word_end + 1;
            }
        }
        return out;
    }();
    return codes;
}

bool in_table(std::uint32_t code) {
    return code == 0 || table_codes().count(code) != 0 ||
           (code >= kWordListErrorFormat && code <= kWordListErrorReadingKnown);
}

// Every code a test saw: checked against the table at the end.
std::set<std::uint32_t>& seen_codes() {
    static std::set<std::uint32_t> codes;
    return codes;
}

std::uint32_t seen(std::uint32_t code) {
    seen_codes().insert(code);
    return code;
}

// ---- requests ----

struct Reply {
    bool handled = false;
    LexiconControlResult result;
};

Reply call_payload(SessionManager& mgr, const std::string& payload) {
    Reply reply;
    std::string response;
    reply.handled = handle_lexicon_control_request(mgr, payload, &response);
    if (reply.handled) {
        CHECK(decode_lexicon_result(response, &reply.result));
        seen(reply.result.error_code);
    }
    return reply;
}

Reply call(SessionManager& mgr, const LexiconControlRequest& request) {
    std::string payload;
    CHECK(encode_lexicon_request(request, &payload));
    return call_payload(mgr, payload);
}

LexiconControlRequest request_of(LexiconOperation operation, UserDictKind kind = UserDictKind::PINYIN) {
    LexiconControlRequest request;
    request.operation = operation;
    request.kind = kind;
    return request;
}

Reply add(SessionManager& mgr, const std::string& text, const std::string& code,
          UserDictKind kind = UserDictKind::PINYIN) {
    LexiconControlRequest request = request_of(LexiconOperation::kAdd, kind);
    request.text = text;
    request.code = code;
    return call(mgr, request);
}

Reply query(SessionManager& mgr, const std::string& text, UserDictKind kind = UserDictKind::PINYIN,
            bool exact = true) {
    LexiconControlRequest request = request_of(LexiconOperation::kQuery, kind);
    request.query = text;
    request.exact_text = exact;
    request.limit = 50;
    return call(mgr, request);
}

bool has_entry(SessionManager& mgr, const std::string& text, UserDictKind kind = UserDictKind::PINYIN) {
    const Reply reply = query(mgr, text, kind);
    return reply.handled && reply.result.succeeded && !reply.result.query.entries.empty();
}

std::size_t entry_count(SessionManager& mgr, UserDictKind kind = UserDictKind::PINYIN) {
    LexiconControlRequest request = request_of(LexiconOperation::kQuery, kind);
    request.limit = 1;
    const Reply reply = call(mgr, request);
    CHECK(reply.handled && reply.result.succeeded);
    return reply.result.query.resource_total;
}

const char* const kPairText = "\xF0\xA0\xAE\xB7\xE9\x87\x8E\xE5\xAE\xB6";  // U+20BB7 + 野家
const char* const kEmojiText = "\xE5\xA5\xBD\xF0\x9F\x98\x80";               // 好 + U+1F600

bool valid_utf8(const std::string& text) {
    std::u16string ignored;
    return zhiyi::platform::utf8_to_utf16_strict(text, &ignored);
}

// ---- the user lexicon ----

void test_add_query_delete_and_persist() {
    World world;
    SessionManager& mgr = world.mgr();
    CHECK(entry_count(mgr) == 0);

    for (const char* text : {"\xE6\xB5\x8B\xE8\xAF\x95\xE8\xAF\x8D", kPairText, kEmojiText}) {
        const Reply reply = add(mgr, text, "ceshici");
        CHECK(reply.handled);
        CHECK(reply.result.succeeded);
        CHECK(seen(reply.result.error_code) == 0);
        CHECK(has_entry(mgr, text));
    }
    CHECK(entry_count(mgr) == 3);

    // The characters outside the BMP come back byte for byte, in the answer and in a new process
    // (the file is written and read again).
    {
        const Reply reply = query(mgr, kPairText);
        CHECK(reply.result.query.entries.size() == 1);
        if (!reply.result.query.entries.empty()) {
            CHECK(reply.result.query.entries[0].text == kPairText);
            CHECK(reply.result.query.entries[0].code == "ceshici");
        }
    }
    CHECK(call(mgr, request_of(LexiconOperation::kSave)).result.succeeded);
    world.restart();
    SessionManager& again = world.mgr();
    CHECK(entry_count(again) == 3);
    CHECK(has_entry(again, kPairText));
    CHECK(has_entry(again, kEmojiText));

    // Delete one; the others stay.
    LexiconControlRequest remove = request_of(LexiconOperation::kDelete);
    remove.entries.push_back({kPairText, "ceshici"});
    const Reply deleted = call(again, remove);
    CHECK(deleted.result.succeeded);
    CHECK(!has_entry(again, kPairText));
    CHECK(has_entry(again, kEmojiText));
    CHECK(entry_count(again) == 2);

    // Wubi has a lexicon of its own.
    CHECK(entry_count(again, UserDictKind::WUBI) == 0);
    CHECK(add(again, "\xE6\xB5\x8B\xE8\xAF\x95", "abcd", UserDictKind::WUBI).result.succeeded);
    CHECK(entry_count(again, UserDictKind::WUBI) == 1);
    CHECK(entry_count(again) == 2);
}

void test_replace() {
    World world;
    SessionManager& mgr = world.mgr();
    CHECK(add(mgr, "\xE6\x97\xA7\xE8\xAF\x8D", "jiuci").result.succeeded);
    LexiconControlRequest request = request_of(LexiconOperation::kReplace);
    request.old_text = "\xE6\x97\xA7\xE8\xAF\x8D";
    request.old_code = "jiuci";
    request.text = kPairText;
    request.code = "xinci";
    const Reply reply = call(mgr, request);
    CHECK(reply.result.succeeded);
    CHECK(!has_entry(mgr, "\xE6\x97\xA7\xE8\xAF\x8D"));
    CHECK(has_entry(mgr, kPairText));

    // A replacement that is not valid changes nothing.
    request.old_text = kPairText;
    request.old_code = "xinci";
    request.text = std::string("bad\x01text");
    request.code = "x";
    const Reply bad = call(mgr, request);
    CHECK(!bad.result.succeeded);
    CHECK(seen(bad.result.error_code) == EILSEQ);
    CHECK(has_entry(mgr, kPairText));
}

struct Refusal {
    const char* what;
    std::string text;
    std::string code;
    std::string syllables;
    std::uint32_t error;
};

void test_add_refusals() {
    World world;
    SessionManager& mgr = world.mgr();
    const std::string long_text(256, 'a');
    const std::string long_code(65, 'a');
    const std::vector<Refusal> cases = {
        {"empty text", "", "abc", "", EILSEQ},
        {"empty code", "\xE8\xAF\x8D", "", "", EILSEQ},
        {"a control character", std::string("a\tb"), "abc", "", EILSEQ},
        {"a newline", std::string("a\nb"), "abc", "", EILSEQ},
        {"DEL", std::string("a\x7f"), "abc", "", EILSEQ},
        {"NUL", std::string("a\0b", 3), "abc", "", EILSEQ},
        {"upper case code", "\xE8\xAF\x8D", "Abc", "", EILSEQ},
        {"digit in code", "\xE8\xAF\x8D", "ab1", "", EILSEQ},
        {"space in code", "\xE8\xAF\x8D", "ab c", "", EILSEQ},
        {"non-ASCII code", "\xE8\xAF\x8D", "\xE8\xAF\x8D", "", EILSEQ},
        {"text of 256 bytes", long_text, "abc", "", EOVERFLOW},
        {"code of 65 letters", "\xE8\xAF\x8D", long_code, "", EOVERFLOW},
        {"syllables with digits", "\xE8\xAF\x8D", "abc", "a1", EILSEQ},
        {"syllables ending with a colon", "\xE8\xAF\x8D", "abc", "ab:", EILSEQ},
        {"syllables starting with a colon", "\xE8\xAF\x8D", "abc", ":ab", EILSEQ},
    };
    for (const Refusal& item : cases) {
        LexiconControlRequest request = request_of(LexiconOperation::kAdd);
        request.text = item.text;
        request.code = item.code;
        request.syllables = item.syllables;
        const Reply reply = call(mgr, request);
        CHECK(reply.handled);
        if (reply.result.succeeded || reply.result.error_code != item.error) {
            std::printf("  %s: succeeded=%d error=%u, expected %u\n", item.what,
                        reply.result.succeeded, reply.result.error_code, item.error);
        }
        CHECK(!reply.result.succeeded);
        CHECK(seen(reply.result.error_code) == item.error);
    }
    CHECK(entry_count(mgr) == 0);  // nothing got in
}

// Text that is not valid UTF-8 cannot be JSON: the encoder refuses it, and a payload that carries
// it is not a request (the handler answers false and changes nothing).
void test_invalid_utf8_is_never_a_request() {
    World world;
    SessionManager& mgr = world.mgr();
    const std::vector<std::pair<const char*, std::string>> texts = {
        {"lone continuation byte", "\x80"},
        {"truncated sequence", "\xE8\xAF"},
        {"overlong form of /", "\xC0\xAF"},
        {"UTF-16 surrogate in UTF-8 (CESU)", "\xED\xA0\x80"},
        {"above U+10FFFF", "\xF4\x90\x80\x80"},
        {"a Latin-1 byte", "caf\xE9"},
        {"GBK bytes", "\xB2\xE2\xCA\xD4"},
    };
    for (const auto& [what, text] : texts) {
        LexiconControlRequest request = request_of(LexiconOperation::kAdd);
        request.text = text;
        request.code = "ceshi";
        std::string payload;
        if (encode_lexicon_request(request, &payload)) std::printf("  %s: was encoded\n", what);
        CHECK(!encode_lexicon_request(request, &payload));
        const std::string raw = "{\"operation\":\"add\",\"kind\":\"pinyin\",\"resource\":\"user_lexicon\","
                                "\"text\":\"" + text + "\",\"code\":\"ceshi\"}";
        std::string response;
        const bool handled = handle_lexicon_control_request(mgr, raw, &response);
        if (handled) std::printf("  %s: handled\n", what);
        CHECK(!handled);
        // the same bytes in the code, and in a delete
        const std::string raw_code = "{\"operation\":\"delete\",\"kind\":\"pinyin\",\"resource\":\"user_lexicon\","
                                     "\"entries\":[{\"text\":\"" + text + "\",\"code\":\"ceshi\"}]}";
        CHECK(!handle_lexicon_control_request(mgr, raw_code, &response));
    }
    CHECK(entry_count(mgr) == 0);
}

void test_wrong_resource_and_operation_refusals() {
    World world;
    SessionManager& mgr = world.mgr();
    struct Case {
        const char* what;
        LexiconOperation operation;
        LexiconResource resource;
        std::uint32_t error;
    };
    const std::vector<Case> cases = {
        {"add to preferences", LexiconOperation::kAdd, LexiconResource::kCandidatePreference, ENOTSUP},
        {"add to disabled", LexiconOperation::kAdd, LexiconResource::kDisabledSystemLexicon, ENOTSUP},
        {"replace in preferences", LexiconOperation::kReplace, LexiconResource::kCandidatePreference, ENOTSUP},
        {"delete from the order", LexiconOperation::kDelete, LexiconResource::kManualCandidateOrder, ENOTSUP},
        {"import into preferences", LexiconOperation::kImport, LexiconResource::kCandidatePreference, ENOTSUP},
        {"save the order", LexiconOperation::kSave, LexiconResource::kManualCandidateOrder, ENOTSUP},
        {"clear the user lexicon", LexiconOperation::kClear, LexiconResource::kUserLexicon, ENOTSUP},
        {"status of the user lexicon", LexiconOperation::kQuerySystemEntryStatus,
         LexiconResource::kUserLexicon, ENOTSUP},
    };
    for (const Case& item : cases) {
        LexiconControlRequest request = request_of(item.operation);
        request.resource = item.resource;
        request.text = "\xE8\xAF\x8D";
        request.code = "ci";
        request.old_text = "\xE8\xAF\x8D";
        request.old_code = "ci";
        request.source_path = "/nonexistent";
        request.entries.push_back({"\xE8\xAF\x8D", "ci"});
        request.texts.push_back("\xE8\xAF\x8D");
        const Reply reply = call(mgr, request);
        if (!reply.handled || reply.result.succeeded || reply.result.error_code != item.error) {
            std::printf("  %s: handled=%d succeeded=%d error=%u\n", item.what, reply.handled,
                        reply.result.succeeded, reply.result.error_code);
        }
        CHECK(reply.handled);
        CHECK(!reply.result.succeeded);
        CHECK(seen(reply.result.error_code) == item.error);
    }
    // Operations on the candidate order and on the disabled words need their own resource and a
    // valid code or text.
    {
        LexiconControlRequest request = request_of(LexiconOperation::kQueryCandidateOrder);
        request.resource = LexiconResource::kManualCandidateOrder;
        request.code = "Not-A-Code";
        const Reply reply = call(mgr, request);
        CHECK(!reply.result.succeeded);
        CHECK(seen(reply.result.error_code) == EILSEQ);
        request.resource = LexiconResource::kUserLexicon;
        request.code = "ni";
        CHECK(seen(call(mgr, request).result.error_code) == EILSEQ);
    }
    {
        LexiconControlRequest request = request_of(LexiconOperation::kDisableSystemEntry);
        request.resource = LexiconResource::kDisabledSystemLexicon;
        request.text = std::string("a\x01");
        CHECK(seen(call(mgr, request).result.error_code) == EILSEQ);
        request.operation = LexiconOperation::kRestoreSystemEntry;
        CHECK(seen(call(mgr, request).result.error_code) == EILSEQ);
        request.operation = LexiconOperation::kQuerySystemEntryStatus;
        request.texts = {"ok", std::string("bad\x01")};
        CHECK(seen(call(mgr, request).result.error_code) == EILSEQ);
    }
    {
        // A query for an exact text needs the user lexicon and a text that could be in it.
        LexiconControlRequest request = request_of(LexiconOperation::kQuery);
        request.exact_text = true;
        request.query = std::string("a\x01");
        CHECK(seen(call(mgr, request).result.error_code) == EILSEQ);
        request.query = "\xE8\xAF\x8D";
        request.resource = LexiconResource::kCandidatePreference;
        CHECK(seen(call(mgr, request).result.error_code) == EILSEQ);
    }
}

void test_delete_checks_every_entry_before_it_deletes_any() {
    World world;
    SessionManager& mgr = world.mgr();
    CHECK(add(mgr, "\xE8\xAF\x8D\xE4\xB8\x80", "ciyi").result.succeeded);
    LexiconControlRequest request = request_of(LexiconOperation::kDelete);
    request.entries.push_back({"\xE8\xAF\x8D\xE4\xB8\x80", "ciyi"});
    request.entries.push_back({std::string("bad\x01"), "x"});
    const Reply reply = call(mgr, request);
    CHECK(!reply.result.succeeded);
    CHECK(seen(reply.result.error_code) == EILSEQ);
    CHECK(has_entry(mgr, "\xE8\xAF\x8D\xE4\xB8\x80"));  // the valid one was not deleted
}

// What a client may send that is not a request: the handler says "not mine" (false) and writes
// no answer. Nothing may crash or change the lexicon.
void test_payloads_that_are_no_request() {
    World world;
    SessionManager& mgr = world.mgr();
    const std::vector<std::pair<const char*, std::string>> payloads = {
        {"empty", ""},
        {"not JSON", "hello"},
        {"a JSON array", "[1,2,3]"},
        {"truncated JSON", "{\"operation\":\"add\",\"text\":"},
        {"no operation", "{\"kind\":\"pinyin\",\"resource\":\"user_lexicon\",\"text\":\"a\"}"},
        {"no kind", "{\"operation\":\"save\",\"resource\":\"user_lexicon\"}"},
        {"no resource", "{\"operation\":\"save\",\"kind\":\"pinyin\"}"},
        {"unknown kind", "{\"operation\":\"save\",\"kind\":\"zhuyin\",\"resource\":\"user_lexicon\"}"},
        {"unknown resource", "{\"operation\":\"save\",\"kind\":\"pinyin\",\"resource\":\"x\"}"},
        {"query with no limit", "{\"operation\":\"query\",\"kind\":\"pinyin\",\"resource\":\"user_lexicon\",\"query\":\"\",\"offset\":0}"},
        {"query with limit 0", "{\"operation\":\"query\",\"kind\":\"pinyin\",\"resource\":\"user_lexicon\",\"query\":\"\",\"offset\":0,\"limit\":0}"},
        {"query with limit over the maximum", "{\"operation\":\"query\",\"kind\":\"pinyin\",\"resource\":\"user_lexicon\",\"query\":\"\",\"offset\":0,\"limit\":129}"},
        {"query with a negative offset", "{\"operation\":\"query\",\"kind\":\"pinyin\",\"resource\":\"user_lexicon\",\"query\":\"\",\"offset\":-1,\"limit\":5}"},
        {"delete with no entries", "{\"operation\":\"delete\",\"kind\":\"pinyin\",\"resource\":\"user_lexicon\",\"entries\":[]}"},
        {"import with an empty path", "{\"operation\":\"import\",\"kind\":\"pinyin\",\"resource\":\"user_lexicon\",\"source_path\":\"\"}"},
        {"unknown operation", "{\"operation\":\"explode\"}"},
        {"operation of the wrong type", "{\"operation\":7,\"kind\":\"pinyin\",\"resource\":\"user_lexicon\"}"},
        {"lone high surrogate escape", "{\"operation\":\"add\",\"kind\":\"pinyin\",\"resource\":\"user_lexicon\",\"text\":\"\\ud800\",\"code\":\"ci\"}"},
        {"lone low surrogate escape", "{\"operation\":\"add\",\"kind\":\"pinyin\",\"resource\":\"user_lexicon\",\"text\":\"\\udc00\",\"code\":\"ci\"}"},
        {"low surrogate first", "{\"operation\":\"add\",\"kind\":\"pinyin\",\"resource\":\"user_lexicon\",\"text\":\"\\udc00\\ud800\",\"code\":\"ci\"}"},
        {"high surrogate and a letter", "{\"operation\":\"add\",\"kind\":\"pinyin\",\"resource\":\"user_lexicon\",\"text\":\"\\ud83dx\",\"code\":\"ci\"}"},
        {"NUL escape", "{\"operation\":\"add\",\"kind\":\"pinyin\",\"resource\":\"user_lexicon\",\"text\":\"a\\u0000b\",\"code\":\"ci\"}"},
        {"a raw control character", std::string("{\"operation\":\"add\",\"kind\":\"pinyin\",\"resource\":\"user_lexicon\",\"text\":\"a\tb\",\"code\":\"ci\"}")},
    };
    for (const auto& [what, payload] : payloads) {
        std::string response;
        const bool handled = handle_lexicon_control_request(mgr, payload, &response);
        if (handled) {
            LexiconControlResult result;
            CHECK(decode_lexicon_result(response, &result));
            seen(result.error_code);
            // A handled payload must at least have been refused.
            if (result.succeeded) std::printf("  %s: succeeded\n", what);
            CHECK(!result.succeeded);
        }
    }
    CHECK(entry_count(mgr) == 0);

    // A valid pair written as two escapes is one character: the same entry as the raw bytes.
    const Reply pair = call_payload(
        mgr, "{\"operation\":\"add\",\"kind\":\"pinyin\",\"resource\":\"user_lexicon\","
             "\"text\":\"\\ud83d\\ude00\",\"code\":\"xiaolian\"}");
    CHECK(pair.handled);
    CHECK(pair.result.succeeded);
    CHECK(has_entry(mgr, "\xF0\x9F\x98\x80"));
    const Reply found = query(mgr, "\xF0\x9F\x98\x80");
    if (!found.result.query.entries.empty()) {
        CHECK(valid_utf8(found.result.query.entries[0].text));
    }

    // A field that is not known is ignored.
    const Reply extra = call_payload(
        mgr, "{\"operation\":\"query\",\"kind\":\"pinyin\",\"resource\":\"user_lexicon\",\"query\":\"\","
             "\"offset\":0,\"limit\":5,\"future_field\":{\"a\":[1,2]}}");
    CHECK(extra.handled);
    CHECK(extra.result.succeeded);
}

// An answer over CONTROL_MAX_PAYLOAD (64 kB) is EOVERFLOW with no entries, not a crash or a cut
// JSON. 128 entries of 255 bytes: a Chinese character and 252 quotation marks, which the JSON
// writes as two bytes each.
void test_an_answer_too_long_to_send() {
    World world;
    SessionManager& mgr = world.mgr();
    for (int i = 0; i < 128; ++i) {
        const std::string text = zhiyi::platform::wide_to_utf8(std::wstring(1, static_cast<wchar_t>(0x4E00 + i))) +
                                 std::string(252, '"');
        CHECK(text.size() == 255);
        const Reply reply = add(mgr, text, "ceshi");
        if (!reply.result.succeeded) std::printf("  add %d: error %u\n", i, reply.result.error_code);
        CHECK(reply.result.succeeded);
    }
    CHECK(entry_count(mgr) == 128);
    LexiconControlRequest request = request_of(LexiconOperation::kQuery);
    request.limit = LEXICON_CONTROL_MAX_LIMIT;
    const Reply reply = call(mgr, request);
    CHECK(reply.handled);
    CHECK(!reply.result.succeeded);
    CHECK(seen(reply.result.error_code) == EOVERFLOW);
    CHECK(reply.result.query.entries.empty());
    // A smaller page of the same entries is fine.
    request.limit = 10;
    const Reply small = call(mgr, request);
    CHECK(small.result.succeeded);
    CHECK(small.result.query.entries.size() == 10);
}

// ---- import of a file into the user lexicon (a TSV: text, code, frequency) ----

void test_import_tsv() {
    World world;
    SessionManager& mgr = world.mgr();
    const std::string dir = world.user_dir() + "/import";
    ::mkdir(dir.c_str(), 0700);

    const auto import_file = [&](const std::string& name, const std::string& bytes) {
        const std::string path = dir + "/" + name;
        CHECK(write_file(path, bytes));
        LexiconControlRequest request = request_of(LexiconOperation::kImport);
        request.source_path = path;
        return call(mgr, request);
    };

    // A good file, with a character outside the BMP.
    {
        const Reply reply = import_file("good.tsv", std::string(kPairText) + "\tjiyejia\t5\n" +
                                                        "\xE6\xB5\x8B\xE8\xAF\x95\tceshi\t3\n");
        CHECK(reply.result.succeeded);
        CHECK(has_entry(mgr, kPairText));
        CHECK(has_entry(mgr, "\xE6\xB5\x8B\xE8\xAF\x95"));
        CHECK(entry_count(mgr) == 2);
    }
    // One bad line refuses the whole file: the lexicon is as it was.
    {
        const Reply reply = import_file("bad-line.tsv", "\xE6\x96\xB0\xE8\xAF\x8D\txinci\t1\n"
                                                         "bad\x01line\tab\t1\n");
        CHECK(!reply.result.succeeded);
        CHECK(seen(reply.result.error_code) == EILSEQ);
        CHECK(entry_count(mgr) == 2);
        CHECK(!has_entry(mgr, "\xE6\x96\xB0\xE8\xAF\x8D"));
    }
    // A file in GBK (the lines are text, code, frequency): the bytes are not UTF-8, so it is
    // refused and nothing changes (the user lexicon takes UTF-8 only).
    {
        const Reply reply = import_file("gbk.tsv", "\xB2\xE2\xCA\xD4\tceshi\t1\n");
        CHECK(!reply.result.succeeded);
        CHECK(seen(reply.result.error_code) == EILSEQ);
        CHECK(entry_count(mgr) == 2);
    }
    // A file in UTF-16 LE with a BOM: the same.
    {
        const std::u16string text = zhiyi::platform::utf8_to_utf16("\xE6\xB5\x8B\xE8\xAF\x95\tceshi\t1\n");
        std::string bytes = "\xFF\xFE";
        for (const char16_t unit : text) {
            bytes += static_cast<char>(unit & 0xFF);
            bytes += static_cast<char>(unit >> 8);
        }
        const Reply reply = import_file("utf16.tsv", bytes);
        CHECK(!reply.result.succeeded);
        CHECK(seen(reply.result.error_code) == EILSEQ);
        CHECK(entry_count(mgr) == 2);
    }
    // A lone surrogate written as three bytes (CESU style): refused.
    {
        const Reply reply = import_file("cesu.tsv", "\xED\xA0\xBD\xED\xB8\x80\tceshi\t1\n");
        CHECK(!reply.result.succeeded);
        CHECK(entry_count(mgr) == 2);
    }
    // No such file, an empty path, a directory.
    {
        LexiconControlRequest request = request_of(LexiconOperation::kImport);
        request.source_path = dir + "/missing.tsv";
        const Reply missing = call(mgr, request);
        CHECK(!missing.result.succeeded);
        CHECK(missing.result.error_code != 0);
        request.source_path = dir;
        const Reply directory = call(mgr, request);
        CHECK(!directory.result.succeeded);
        request.source_path = "";
        // the decoder refuses an empty path: not a request at all
        std::string payload;
        CHECK(encode_lexicon_request(request, &payload));
        std::string response;
        CHECK(!handle_lexicon_control_request(mgr, payload, &response));
        CHECK(entry_count(mgr) == 2);
    }
    // An empty file is a file with no entry.
    {
        const Reply reply = import_file("empty.tsv", "");
        if (reply.result.succeeded) CHECK(entry_count(mgr) == 0);  // it replaces the lexicon
        else CHECK(entry_count(mgr) == 2);
    }
}

// ---- the candidate order ----

void test_candidate_order_version_conflict() {
    World world;
    SessionManager& mgr = world.mgr();
    const auto order_request = [](LexiconOperation operation) {
        LexiconControlRequest request = request_of(operation);
        request.resource = LexiconResource::kManualCandidateOrder;
        request.code = "ni";
        return request;
    };
    LexiconControlRequest ask = order_request(LexiconOperation::kQueryCandidateOrder);
    ask.limit = 10;
    const Reply before = call(mgr, ask);
    CHECK(before.result.succeeded);
    CHECK(before.result.candidate_order.entries.size() >= 2);
    if (before.result.candidate_order.entries.size() < 2) return;
    const auto& first = before.result.candidate_order.entries[0];
    const auto& second = before.result.candidate_order.entries[1];
    const std::uint64_t version = before.result.candidate_order.version;

    // The second candidate to the first place.
    LexiconControlRequest set = order_request(LexiconOperation::kSetCandidateOrder);
    set.candidate_order = {{second.text, second.code, second.syllables}, {first.text, first.code, first.syllables}};
    set.expected_version = version;
    const Reply done = call(mgr, set);
    if (!done.result.succeeded) std::printf("  set order: error %u\n", done.result.error_code);
    CHECK(done.result.succeeded);
    CHECK(done.result.candidate_order.version != version);
    CHECK(!done.result.candidate_order.entries.empty() &&
          done.result.candidate_order.entries[0].text == second.text);

    // The same request again carries the version of before: stale.
    const Reply stale = call(mgr, set);
    CHECK(!stale.result.succeeded);
    CHECK(seen(stale.result.error_code) == ESTALE);

    // The same for a clear, with a version that was never one.
    LexiconControlRequest clear = order_request(LexiconOperation::kClearCandidateOrder);
    clear.expected_version = version ^ 0x5555;
    const Reply clear_stale = call(mgr, clear);
    CHECK(!clear_stale.result.succeeded);
    CHECK(seen(clear_stale.result.error_code) == ESTALE);

    // With the current version it goes through; the order is the default again.
    clear.expected_version = done.result.candidate_order.version;
    const Reply cleared = call(mgr, clear);
    CHECK(cleared.result.succeeded);
    CHECK(!cleared.result.candidate_order.entries.empty() &&
          cleared.result.candidate_order.entries[0].text == first.text);

    // A candidate that is not one of the code's (it cannot be found) and entries that are not
    // valid are refused, and the order does not change.
    const std::uint64_t current = cleared.result.candidate_order.version;
    set.expected_version = current;
    set.candidate_order = {{"\xE6\x97\xA0\xE6\xAD\xA4\xE8\xAF\x8D", "ni", ""}};
    CHECK(seen(call(mgr, set).result.error_code) == EILSEQ);
    set.candidate_order = {{std::string("bad\x01"), "ni", ""}};
    CHECK(seen(call(mgr, set).result.error_code) == EILSEQ);
    set.candidate_order = {{"\xE4\xBD\xA0", "NI", ""}};
    CHECK(seen(call(mgr, set).result.error_code) == EILSEQ);
    set.candidate_order = {{"\xE4\xBD\xA0", "ni", "n1"}};
    CHECK(seen(call(mgr, set).result.error_code) == EILSEQ);
    const Reply after = call(mgr, ask);
    CHECK(after.result.candidate_order.version == current);
}

// ---- a manager that is not set up ----

void test_manager_that_is_not_initialized() {
    SessionManager mgr;  // initialize() never called
    const Reply added = add(mgr, "\xE8\xAF\x8D", "ci");
    CHECK(added.handled);
    CHECK(!added.result.succeeded);
    CHECK(seen(added.result.error_code) == EAGAIN);
    const Reply queried = query(mgr, "\xE8\xAF\x8D");
    CHECK(queried.handled);
    CHECK(queried.result.query.entries.empty());
    LexiconControlRequest request = request_of(LexiconOperation::kSave);
    CHECK(seen(call(mgr, request).result.error_code) == EAGAIN);
}

// ---- word lists ----

struct WordListReply {
    bool handled = false;
    WordListControlResult result;
};

WordListReply word_lists(WordListService& service, const WordListControlRequest& request) {
    WordListReply reply;
    std::string payload;
    CHECK(encode_word_list_request(request, &payload));
    std::string response;
    reply.handled = service.handle_request(payload, &response);
    if (reply.handled) {
        CHECK(decode_word_list_result(response, &reply.result));
        seen(reply.result.error_code);
    }
    return reply;
}

WordListReply import_list(WordListService& service, const std::string& path,
                          WordListOperation operation = WordListOperation::kImport) {
    WordListControlRequest request;
    request.operation = operation;
    request.path = path;
    return word_lists(service, request);
}

std::string utf16_file(const std::string& utf8, bool big_endian, bool bom) {
    std::string out;
    const auto put = [&](char16_t unit) {
        const char high = static_cast<char>(unit >> 8);
        const char low = static_cast<char>(unit & 0xFF);
        out += big_endian ? high : low;
        out += big_endian ? low : high;
    };
    if (bom) put(0xFEFF);
    for (const char16_t unit : zhiyi::platform::utf8_to_utf16(utf8)) put(unit);
    return out;
}

// Words that are not in the system dictionary (the first and the third have characters outside the
// BMP) with their readings, in the format of a word list of pinyin text.
const char* const kWordListText =
    "\xF0\xA0\xAE\xB7\xE9\x87\x8E\xE5\xAE\xB6\tqi ye jia\n"      // U+20BB7 野家
    "\xE6\x99\xBA\xE4\xBB\xA5\xE6\xB5\x8B\xE8\xAF\x95\xE8\xAF\x8D\tzhi yi ce shi ci\n"  // 智以测试词
    "\xE9\xAA\x9A\xF0\xA0\x80\x80\xE5\x9D\x80\tsao ci zhi\n";  // 骚 U+20000 址

void test_word_list_import_in_every_encoding() {
    World world;
    SessionManager& mgr = world.mgr();
    WordListService service(&mgr);
    const std::string dir = world.user_dir() + "/files";
    ::mkdir(dir.c_str(), 0700);
    CHECK(word_lists(service, [] {
                         WordListControlRequest request;
                         request.operation = WordListOperation::kList;
                         return request;
                     }()).result.lists.empty());

    const std::string gbk_text =
        "\xD6\xC7\xD2\xD4\xB2\xE2\xCA\xD4\xB4\xCA\tzhi yi ce shi ci\n"  // 智以测试词
        "\xD0\xC2\xB4\xCA\tzhi chuang\n";                             // 新词 (a reading that is not its own)
    struct Variant {
        const char* name;
        std::string bytes;
        bool expect_all;  // every word of kWordListText
    };
    const std::string utf8(kWordListText);
    const std::vector<Variant> variants = {
        {"utf8.txt", utf8, true},
        {"utf8-bom.txt", "\xEF\xBB\xBF" + utf8, true},
        {"utf16le-bom.txt", utf16_file(utf8, false, true), true},
        {"utf16be-bom.txt", utf16_file(utf8, true, true), true},
    };
    for (const Variant& variant : variants) {
        // Each variant in a world of its own would be cleaner, but the dictionary is the cost; the
        // same words in the next list are "existing" now, so remove the list again.
        const std::string path = dir + "/" + variant.name;
        CHECK(write_file(path, variant.bytes));
        const WordListReply preview = import_list(service, path, WordListOperation::kPreview);
        CHECK(preview.handled);
        if (!preview.result.succeeded) {
            std::printf("  %s: preview error %u\n", variant.name, preview.result.error_code);
        }
        CHECK(preview.result.succeeded);
        CHECK(preview.result.list.read == 3);
        CHECK(preview.result.list.added == 3);
        CHECK(preview.result.list.invalid == 0);
        CHECK(preview.result.list.format == "pinyin_text");
        // a preview keeps nothing
        WordListControlRequest list_request;
        list_request.operation = WordListOperation::kList;
        CHECK(word_lists(service, list_request).result.lists.empty());

        const WordListReply imported = import_list(service, path);
        CHECK(imported.result.succeeded);
        CHECK(imported.result.list.added == 3);
        const std::string id = imported.result.list.id;
        CHECK(!id.empty());
        if (!imported.result.succeeded) continue;

        // The words can be typed: the characters outside the BMP arrive as they are.
        mgr.wait_for_word_lists();  // since 1.9.5 they are applied by a thread of their own
        Typist typist(mgr);
        typist.text("qiyejia");
        bool found = false;
        for (const auto& item : typist.last().presentation.candidates.items) {
            CHECK(valid_utf8(item.text));
            if (item.text == "\xF0\xA0\xAE\xB7\xE9\x87\x8E\xE5\xAE\xB6") found = true;
        }
        if (!found) std::printf("  %s: the word with the pair is not a candidate\n", variant.name);
        CHECK(found);
        typist.end();

        WordListControlRequest remove;
        remove.operation = WordListOperation::kRemove;
        remove.id = id;
        CHECK(word_lists(service, remove).result.succeeded);
    }

    // GBK: the words are the same (the first line), the second is one more.
    {
        const std::string path = dir + "/gbk.txt";
        CHECK(write_file(path, gbk_text));
        const WordListReply preview = import_list(service, path, WordListOperation::kPreview);
        CHECK(preview.result.succeeded);
        CHECK(preview.result.list.read == 2);
        const WordListReply imported = import_list(service, path);
        CHECK(imported.result.succeeded);
        mgr.wait_for_word_lists();
        Typist typist(mgr);
        typist.text("zhiyiceshici");
        bool found = false;
        for (const auto& item : typist.last().presentation.candidates.items) {
            CHECK(valid_utf8(item.text));
            if (item.text == "\xE6\x99\xBA\xE4\xBB\xA5\xE6\xB5\x8B\xE8\xAF\x95\xE8\xAF\x8D") found = true;
        }
        CHECK(found);
        typist.end();
    }
}

void test_word_list_refusals() {
    World world;
    SessionManager& mgr = world.mgr();
    WordListService service(&mgr);
    const std::string dir = world.user_dir() + "/files";
    ::mkdir(dir.c_str(), 0700);

    const auto import_bytes = [&](const std::string& name, const std::string& bytes) {
        const std::string path = dir + "/" + name;
        CHECK(write_file(path, bytes));
        return import_list(service, path);
    };

    // No such file.
    {
        const WordListReply reply = import_list(service, dir + "/missing.txt");
        CHECK(reply.handled);
        CHECK(!reply.result.succeeded);
        CHECK(seen(reply.result.error_code) == ENOENT);
    }
    // A name that is not a word list's, checked before the file is read (it need not exist).
    {
        const WordListReply reply = import_list(service, dir + "/words.docx");
        CHECK(!reply.result.succeeded);
        CHECK(seen(reply.result.error_code) == kWordListErrorExtension);
    }
    // An empty file, bytes that are no text, a file of blank lines.
    {
        const WordListReply empty = import_bytes("empty.txt", "");
        CHECK(!empty.result.succeeded);
        CHECK(seen(empty.result.error_code) != 0);
        const WordListReply blank = import_bytes("blank.txt", "\n\n  \n\t\n");
        CHECK(!blank.result.succeeded);
        CHECK(seen(blank.result.error_code) == kWordListErrorNoWords);
        const WordListReply garbage = import_bytes("garbage.txt", std::string("\x00\x01\x02\xFF\xFE\x80\x81", 7));
        CHECK(!garbage.result.succeeded);
        CHECK(in_table(garbage.result.error_code));
        // Chinese words and no pinyin
        const WordListReply no_pinyin = import_bytes("nopinyin.txt", "\xE6\xB5\x8B\xE8\xAF\x95\n");
        CHECK(!no_pinyin.result.succeeded);
        CHECK(in_table(no_pinyin.result.error_code));
        // A UTF-16 file cut in the middle of a pair, then a lone surrogate.
        std::string cut = utf16_file(kWordListText, false, true);
        cut.resize(cut.size() - 3);  // the last unit is half there
        const WordListReply cut_reply = import_bytes("cut.txt", cut);
        if (cut_reply.result.succeeded) {
            // words were kept: they must read back as valid text
            WordListControlRequest list_request;
            list_request.operation = WordListOperation::kList;
            CHECK(word_lists(service, list_request).result.succeeded);
        }
        const std::string lone = std::string("\xFF\xFE") + std::string("\x00\xD8\x41\x00", 4) +
                                 std::string("\t\0q\0i\0\n\0", 8);
        (void)import_bytes("lone.txt", lone);
    }
    // A good one, then the same file again (by content, under another name), then a file whose
    // words the system dictionary has: they are kept as the user's own.
    {
        const WordListReply first = import_bytes("first.txt", kWordListText);
        CHECK(first.result.succeeded);
        const WordListReply same = import_bytes("second.txt", kWordListText);
        CHECK(!same.result.succeeded);
        CHECK(seen(same.result.error_code) == kWordListErrorDuplicate);
        CHECK(!same.result.existing_name.empty());
        // two words the system dictionary has with these readings
        const WordListReply known = import_bytes(
            "third.txt", "\xE4\xBD\xA0\xE5\xA5\xBD\tni hao\n\xE4\xB8\x96\xE7\x95\x8C\tshi jie\n");
        CHECK(known.result.succeeded);
        CHECK(known.result.list.added == 0 && known.result.list.existing == 2);
    }
    // A list that is not there.
    {
        WordListControlRequest request;
        request.operation = WordListOperation::kRemove;
        request.id = "no-such-list";
        const WordListReply removed = word_lists(service, request);
        CHECK(!removed.result.succeeded);
        CHECK(seen(removed.result.error_code) == ENODATA);
        request.operation = WordListOperation::kSetEnabled;
        CHECK(seen(word_lists(service, request).result.error_code) == ENODATA);
        request.operation = WordListOperation::kGuessed;
        CHECK(seen(word_lists(service, request).result.error_code) == ENODATA);
    }
    // The payloads that are no request.
    for (const std::string& payload :
         {std::string(), std::string("x"), std::string("{\"operation\":\"nope\"}"),
          std::string("{\"operation\":\"import\",\"path\":\"\xE8\xAF\"}")}) {
        std::string response;
        const bool handled = service.handle_request(payload, &response);
        if (handled) {
            WordListControlResult result;
            CHECK(decode_word_list_result(response, &result));
            CHECK(!result.succeeded);
        }
    }
}

WordListControlResult list_all(WordListService& service) {
    WordListControlRequest request;
    request.operation = WordListOperation::kList;
    const WordListReply reply = word_lists(service, request);
    CHECK(reply.handled && reply.result.succeeded);
    return reply.result;
}

std::size_t lists_of(WordListService& service, const char* language) {
    std::size_t count = 0;
    for (const auto& list : list_all(service).lists) count += list.language == language ? 1 : 0;
    return count;
}

// A word list file with one word no other has: Chinese ("智以测" and a character of its own,
// read "zhi yi ce shi") or English (letters of its own).
std::string own_list(bool english, std::size_t index) {
    if (english) {
        std::string word = "qzxv";
        word += static_cast<char>('a' + index / 26 % 26);
        word += static_cast<char>('a' + index % 26);
        word += static_cast<char>('a' + index / 676 % 26);
        return word + "\n";
    }
    char32_t own = static_cast<char32_t>(0x4E00 + 7 * index);
    std::string character;
    character += static_cast<char>(0xE0 | (own >> 12));
    character += static_cast<char>(0x80 | ((own >> 6) & 0x3F));
    character += static_cast<char>(0x80 | (own & 0x3F));
    return "\xE6\x99\xBA\xE4\xBB\xA5\xE6\xB5\x8B" + character + "\tzhi yi ce shi\n";
}

// At most 64 lists of a language (kMaxWordListsPerLanguage): the 65th is refused, at preview
// (before the file is resolved) and at import; the other language is not full; removing one
// makes room. Then the same at 63 with several imports at once: the check before the long part
// lets them all through, the one made again under the lock after it lets only one keep its list.
void test_word_list_too_many() {
    World world;
    SessionManager& mgr = world.mgr();
    WordListService service(&mgr);
    const std::string dir = world.user_dir() + "/many";
    ::mkdir(dir.c_str(), 0700);
    std::size_t next = 0;
    const auto file_of = [&](bool english) {
        const std::string path = dir + "/" + (english ? "en-" : "zh-") + std::to_string(next) + ".txt";
        CHECK(write_file(path, own_list(english, next)));
        ++next;
        return path;
    };
    for (const bool english : {false, true}) {
        const char* language = english ? "en" : "zh";
        std::string removable;
        for (std::size_t i = 0; i < kMaxWordListsPerLanguage; ++i) {
            const WordListReply reply = import_list(service, file_of(english));
            if (!reply.result.succeeded) {
                std::printf("  %s list %zu: error %u\n", language, i, reply.result.error_code);
            }
            CHECK(reply.result.succeeded);
            CHECK(reply.result.list.language == language);
            if (i == 10) removable = reply.result.list.id;
        }
        CHECK(lists_of(service, language) == kMaxWordListsPerLanguage);
        const std::string last = file_of(english);
        const WordListReply preview = import_list(service, last, WordListOperation::kPreview);
        if (preview.result.succeeded) std::printf("  %s: a 65th list was previewed\n", language);
        CHECK(!preview.result.succeeded);
        CHECK(seen(preview.result.error_code) == kWordListErrorTooMany);
        CHECK(preview.result.list.language == language);
        const WordListReply refused = import_list(service, last);
        CHECK(!refused.result.succeeded);
        CHECK(seen(refused.result.error_code) == kWordListErrorTooMany);
        CHECK(lists_of(service, language) == kMaxWordListsPerLanguage);
        WordListControlRequest remove;
        remove.operation = WordListOperation::kRemove;
        remove.id = removable;
        CHECK(word_lists(service, remove).result.succeeded);
        CHECK(import_list(service, last).result.succeeded);
        CHECK(lists_of(service, language) == kMaxWordListsPerLanguage);
    }
    // Several at once with room for one (63 Chinese lists): exactly one is kept.
    std::string id_to_remove;
    for (const auto& list : list_all(service).lists) {
        if (list.language == "zh") id_to_remove = list.id;
    }
    WordListControlRequest remove;
    remove.operation = WordListOperation::kRemove;
    remove.id = id_to_remove;
    CHECK(word_lists(service, remove).result.succeeded);
    CHECK(lists_of(service, "zh") == kMaxWordListsPerLanguage - 1);
    constexpr int kAtOnce = 6;
    std::vector<std::string> paths;
    for (int i = 0; i < kAtOnce; ++i) paths.push_back(file_of(false));
    std::atomic<int> ready{0};
    std::atomic<int> kept{0};
    std::atomic<int> too_many{0};
    std::vector<std::thread> threads;
    for (int i = 0; i < kAtOnce; ++i) {
        threads.emplace_back([&, i] {
            WordListControlRequest request;
            request.operation = WordListOperation::kImport;
            request.path = paths[static_cast<std::size_t>(i)];
            std::string payload;
            std::string response;
            if (!encode_word_list_request(request, &payload)) return;
            ++ready;
            while (ready.load() < kAtOnce) std::this_thread::yield();
            if (!service.handle_request(payload, &response)) return;
            WordListControlResult result;
            if (!decode_word_list_result(response, &result)) return;
            if (result.succeeded) ++kept;
            if (!result.succeeded && result.error_code == kWordListErrorTooMany) ++too_many;
        });
    }
    for (auto& thread : threads) thread.join();
    if (kept.load() != 1) std::printf("  %d imports at once with room for one: %d kept\n", kAtOnce, kept.load());
    CHECK(kept.load() == 1);
    CHECK(too_many.load() == kAtOnce - 1);
    CHECK(lists_of(service, "zh") == kMaxWordListsPerLanguage);
    seen(kWordListErrorTooMany);
}

// My words (the Add words box of the settings): preview, add, query, a new reading, remove, and
// each refusal (nothing new, too many lines, a reading that is not one or that is known, a word
// that is not there).
void test_my_words() {
    World world;
    SessionManager& mgr = world.mgr();
    WordListService service(&mgr);
    const auto call = [&](WordListControlRequest request) { return word_lists(service, request).result; };
    const auto words_request = [](WordListOperation operation, const std::string& text) {
        WordListControlRequest request;
        request.operation = operation;
        request.text = text;
        return request;
    };
    const auto query = [&](const std::string& text, std::size_t offset = 0, std::size_t limit = 50) {
        WordListControlRequest request;
        request.operation = WordListOperation::kQueryWords;
        request.query = text;
        request.offset = offset;
        request.limit = limit;
        return call(request);
    };
    const std::string own = "\xE6\x99\xBA\xE4\xBB\xA5\xE6\xB5\x8B\xE8\xAF\x95\xE8\xAF\x8D";  // 智以测试词
    const std::string box = own + " zhi yi ce shi ci\n"
                                  "\xE4\xBD\xA0\xE5\xA5\xBD\n"  // 你好: the system dictionary has it; kept as the user's own
                                  "qzxvword\n" +
                            own + " zhi yi ce shi ci\n"
                                  "# a comment\n"
                                  "B\xE7\xAB\x99\n";  // B站: Chinese with Latin letters

    // Preview: each line's status, nothing kept.
    const WordListControlResult preview = call(words_request(WordListOperation::kPreviewWords, box));
    CHECK(preview.succeeded);
    CHECK(preview.lines.size() == 5);
    if (preview.lines.size() == 5) {
        CHECK(preview.lines[0].line == 1 && preview.lines[0].status == "added" && preview.lines[0].language == "zh");
        CHECK(preview.lines[0].syllables == "zhi yi ce shi ci");
        CHECK(preview.lines[1].status == "added" && preview.lines[1].pinyin_known);
        CHECK(preview.lines[2].status == "added" && preview.lines[2].language == "en");
        CHECK(preview.lines[2].code == "qzxvword");
        CHECK(preview.lines[3].status == "repeated");
        CHECK(preview.lines[4].line == 6 && preview.lines[4].status == "invalid" && preview.lines[4].problem == "mixed");
    }
    CHECK(list_all(service).lists.empty());
    CHECK(query("").total == 0);

    // Add: the new words go into My words (Chinese first), and can be typed.
    const WordListControlResult added = call(words_request(WordListOperation::kAddWords, box));
    CHECK(added.succeeded);
    CHECK(added.lines.size() == 5);
    const auto lists = list_all(service).lists;
    CHECK(lists.size() == 2);
    if (lists.size() == 2) {
        CHECK(lists[0].id == kMyChineseWordListId && lists[0].format == "manual" && lists[0].added == 2);
        CHECK(lists[1].id == kMyEnglishWordListId && lists[1].added == 1);
    }
    {
        mgr.wait_for_word_lists();
        Typist typist(mgr);
        typist.text("zhiyiceshici");
        bool found = false;
        for (const auto& item : typist.last().presentation.candidates.items) found = found || item.text == own;
        CHECK(found);
        typist.end();
    }
    // The same again: nothing new.
    const WordListControlResult again = call(words_request(WordListOperation::kAddWords, box));
    CHECK(!again.succeeded);
    CHECK(seen(again.error_code) == kWordListErrorNothingNew);
    CHECK(again.lines.size() == 5 && again.lines[0].status == "in_list" && again.lines[1].status == "in_list" &&
          again.lines[2].status == "in_list");
    // More word lines than one Add takes.
    std::string long_box;
    for (std::size_t i = 0; i <= kMaxMyWordLines; ++i) long_box += "qzxvline" + std::string(1, static_cast<char>('a' + i % 26)) + "\n";
    const WordListControlResult too_long = call(words_request(WordListOperation::kAddWords, long_box));
    CHECK(!too_long.succeeded);
    CHECK(seen(too_long.error_code) == kWordListErrorTooManyLines);
    CHECK(query("").total == 3);

    // Query: Chinese before English, the newest first, by text, by pinyin, by letters, a page of it.
    const WordListControlResult all = query("");
    CHECK(all.succeeded && all.total == 3 && all.my_words.size() == 3);
    if (all.my_words.size() == 3) {
        CHECK(all.my_words[0].language == "zh" && all.my_words[0].text == "\xE4\xBD\xA0\xE5\xA5\xBD");
        CHECK(all.my_words[0].syllables == "ni hao");
        CHECK(all.my_words[1].language == "zh" && all.my_words[1].text == own);
        CHECK(all.my_words[1].syllables == "zhi yi ce shi ci");
        CHECK(all.my_words[2].language == "en" && all.my_words[2].text == "qzxvword");
    }
    CHECK(query("zhiyi").total == 1);
    CHECK(query("\xE6\xB5\x8B\xE8\xAF\x95").total == 1);  // 测试
    CHECK(query("qzxv").total == 1);
    CHECK(query("nothing-like-it").total == 0);
    const WordListControlResult second_page = query("", 2, 1);
    CHECK(second_page.total == 3 && second_page.my_words.size() == 1 &&
          second_page.my_words[0].text == "qzxvword");

    // A new reading.
    MyWordInfo word = all.my_words.size() < 2 ? MyWordInfo{} : all.my_words[1];
    const auto set_reading = [&](const MyWordInfo& which, const std::string& pinyin) {
        WordListControlRequest request;
        request.operation = WordListOperation::kSetReading;
        request.word = which;
        request.pinyin = pinyin;
        return call(request);
    };
    const WordListControlResult not_pinyin = set_reading(word, "xq vv zz kk jj");
    CHECK(!not_pinyin.succeeded);
    CHECK(seen(not_pinyin.error_code) == kWordListErrorReading);
    CHECK(not_pinyin.problem == "not_pinyin");
    const WordListControlResult count = set_reading(word, "zhi yi");
    CHECK(!count.succeeded);
    CHECK(seen(count.error_code) == kWordListErrorReading);
    CHECK(count.problem == "syllable_count");
    MyWordInfo missing = word;
    missing.text = "\xE6\x99\xBA\xE4\xBB\xA5";
    CHECK(seen(set_reading(missing, "zhi yi").error_code) == ENODATA);
    const WordListControlResult changed = set_reading(word, "zhi yi ce shi si");
    CHECK(changed.succeeded);
    const WordListControlResult after = query(own);
    CHECK(after.total == 1 && !after.my_words.empty() && after.my_words[0].syllables == "zhi yi ce shi si");
    // A second entry of the same word with the first reading: giving the changed one that reading
    // again is a reading My words has.
    CHECK(call(words_request(WordListOperation::kAddWords, own + " zhi yi ce shi ci\n")).succeeded);
    CHECK(query(own).total == 2);
    const WordListControlResult known = set_reading(after.my_words.empty() ? word : after.my_words[0],
                                                    "zhi yi ce shi ci");
    CHECK(!known.succeeded);
    CHECK(seen(known.error_code) == kWordListErrorReadingKnown);

    // Remove: by the words a query gave; a word that is not there (any more) is refused.
    const WordListControlResult before_remove = query(own);
    CHECK(before_remove.my_words.size() == 2);
    WordListControlRequest remove;
    remove.operation = WordListOperation::kRemoveWords;
    if (!before_remove.my_words.empty()) remove.words = {before_remove.my_words[0]};
    CHECK(call(remove).succeeded);
    CHECK(query(own).total == 1);
    const WordListControlResult gone = call(remove);
    if (gone.succeeded) std::printf("  a word that is not there was removed\n");
    CHECK(!gone.succeeded);
    CHECK(seen(gone.error_code) == ENODATA);
    MyWordInfo nobody;
    nobody.language = "en";
    nobody.text = "qzxvnobody";
    remove.words = {nobody};
    CHECK(seen(call(remove).error_code) == ENODATA);
    // The English word removed: My words in English is empty and leaves the lists.
    const WordListControlResult english = query("qzxv");
    CHECK(english.my_words.size() == 1);
    remove.words = english.my_words;
    CHECK(call(remove).succeeded);
    const auto left = list_all(service).lists;
    CHECK(left.size() == 1 && !left.empty() && left[0].id == kMyChineseWordListId);
    CHECK(query("").total == 2);
}

// ---- the custom phrases file ----

const char* const kPhraseFile =
    "zdy,1=\xF0\xA0\xAE\xB7\xE9\x87\x8E\xE5\xAE\xB6\n"       // a character outside the BMP; first, so a kept BOM spoils its code
    "; a comment\n"
    "wxy,2=\xE6\x88\x91\xE6\x98\xAF\xE6\xB5\x8B\xE8\xAF\x95\n";

std::string phrase_texts(const std::string& snapshot) {
    std::string out;
    for (const CustomPhrase& phrase : parse_custom_phrases(snapshot)) {
        out += phrase.code + "," + std::to_string(phrase.position) + "=" + phrase.text + ";";
    }
    return out;
}

std::string phrases_now() {
    cxxime::UserBackupProblems problems;
    return snapshot_custom_phrases(&problems);
}

void test_phrase_file_as_the_user_leaves_it() {
    World world;
    const std::string dir = world.user_dir() + "/phrases";
    ::mkdir(dir.c_str(), 0700);
    const std::string path = custom_phrases_path();
    CHECK(path == dir + "/phrases.ini");

    CHECK(phrases_now().empty());  // no file: no phrase

    // Each encoding gives the same phrases: what snapshot_custom_phrases reads back is UTF-8.
    const std::string expected = [] {
        std::string out;
        for (const CustomPhrase& phrase : parse_custom_phrases(kPhraseFile)) {
            out += phrase.code + "," + std::to_string(phrase.position) + "=" + phrase.text + ";";
        }
        return out;
    }();
    CHECK(!expected.empty());
    struct Variant {
        const char* name;
        std::string bytes;
    };
    const std::vector<Variant> variants = {
        {"UTF-8", kPhraseFile},
        {"UTF-8 with a BOM", std::string("\xEF\xBB\xBF") + kPhraseFile},
        {"UTF-16 LE with a BOM", utf16_file(kPhraseFile, false, true)},
    };
    for (const Variant& variant : variants) {
        CHECK(write_file(path, variant.bytes));
        const std::string snapshot = phrases_now();
        if (phrase_texts(snapshot) != expected) {
            std::printf("  %s: got [%s], expected [%s]\n", variant.name, phrase_texts(snapshot).c_str(),
                        expected.c_str());
        }
        CHECK(phrase_texts(snapshot) == expected);
        CHECK(valid_utf8(snapshot));
        load_custom_phrases();
    }
    // GBK: the same phrases without the character outside the BMP (GBK has none).
    {
        const std::string gbk = "wxy,2=\xCE\xD2\xCA\xC7\xB2\xE2\xCA\xD4\n";  // 我是测试
        CHECK(write_file(path, gbk));
        const std::string snapshot = phrases_now();
        CHECK(valid_utf8(snapshot));
        CHECK(phrase_texts(snapshot) == "wxy,2=\xE6\x88\x91\xE6\x98\xAF\xE6\xB5\x8B\xE8\xAF\x95;");
    }
    // Bytes that are no text at all: no phrase, and what comes back is valid UTF-8 whatever it is.
    for (const std::string& bytes :
         {std::string("\xFF\xFE\x00\xD8", 4), std::string("[a]\n1=\xE8\xAF\n"), std::string("\x80\x80\x80"),
          std::string("\xFE\xFF\xD8\x00\xD8\x00", 6)}) {
        CHECK(write_file(path, bytes));
        CHECK(valid_utf8(phrases_now()));
        load_custom_phrases();
    }
    CHECK(write_file(path, ""));
    CHECK(phrases_now().empty());
    load_custom_phrases();
}

void test_the_phrase_a_user_wrote_in_utf16_is_typed() {
    World world;
    const std::string dir = world.user_dir() + "/phrases";
    ::mkdir(dir.c_str(), 0700);
    CHECK(write_file(custom_phrases_path(), utf16_file(kPhraseFile, false, true)));
    load_custom_phrases();
    Typist typist(world.mgr());
    typist.text("zdy");
    bool found = false;
    for (const auto& item : typist.last().presentation.candidates.items) {
        CHECK(valid_utf8(item.text));
        if (item.text == "\xF0\xA0\xAE\xB7\xE9\x87\x8E\xE5\xAE\xB6") found = true;
    }
    if (!found) {
        std::printf("  candidates:");
        for (const auto& item : typist.last().presentation.candidates.items) std::printf(" [%s]", item.text.c_str());
        std::printf("\n");
    }
    CHECK(found);
    typist.end();
    // the shared table is process wide: leave it empty for the tests after this one
    CHECK(write_file(custom_phrases_path(), ""));
    load_custom_phrases();
}

// ---- the codes, against the table ----

void test_the_table_names_every_code_that_was_sent() {
    // The table was read from the header: it names the errno values the code uses.
    CHECK(!table_codes().empty());
    for (const int code : {ENOENT, EILSEQ, EINVAL, EOVERFLOW, EFBIG, ENOMEM, EACCES, EROFS, ENOSPC, EBUSY,
                           EAGAIN, ETIMEDOUT, EADDRINUSE, ENOTSUP, ESTALE, ENODATA, EBADF, ECANCELED, EIO}) {
        if (table_codes().count(static_cast<std::uint32_t>(code)) == 0) {
            std::printf("  the table does not name errno %d\n", code);
        }
        CHECK(table_codes().count(static_cast<std::uint32_t>(code)) != 0);
    }
    for (const std::uint32_t code : seen_codes()) {
        if (!in_table(code)) std::printf("  a code that is not in the table: %u\n", code);
        CHECK(in_table(code));
    }
    // Windows values must not be there: ERROR_ACCESS_DENIED is 5 (EIO here), 13 is EACCES.
    CHECK(seen_codes().count(EILSEQ) != 0);
    CHECK(seen_codes().count(ENOTSUP) != 0);
    CHECK(seen_codes().count(ESTALE) != 0);
    CHECK(seen_codes().count(EAGAIN) != 0);
    CHECK(seen_codes().count(ENOENT) != 0);
    CHECK(seen_codes().count(ENODATA) != 0);
    CHECK(seen_codes().count(kWordListErrorExtension) != 0);
    CHECK(seen_codes().count(kWordListErrorDuplicate) != 0);
}

}  // namespace

int main() {
    test_support::start_watchdog(900, "lexicon_control_test");
    if (init_world_tests("zhiyi-lexicon-test") != 0) return 77;
    const std::vector<std::pair<const char*, std::function<void()>>> tests = {
        {"lexicon: add, query, delete, persist", test_add_query_delete_and_persist},
        {"lexicon: replace", test_replace},
        {"lexicon: add refusals", test_add_refusals},
        {"lexicon: invalid UTF-8", test_invalid_utf8_is_never_a_request},
        {"lexicon: wrong resource", test_wrong_resource_and_operation_refusals},
        {"lexicon: delete is all or nothing", test_delete_checks_every_entry_before_it_deletes_any},
        {"lexicon: payloads that are no request", test_payloads_that_are_no_request},
        {"lexicon: an answer too long", test_an_answer_too_long_to_send},
        {"lexicon: import of a file", test_import_tsv},
        {"lexicon: candidate order version", test_candidate_order_version_conflict},
        {"lexicon: manager not initialized", test_manager_that_is_not_initialized},
        {"word lists: every encoding", test_word_list_import_in_every_encoding},
        {"word lists: refusals", test_word_list_refusals},
        {"word lists: too many", test_word_list_too_many},
        {"word lists: my words", test_my_words},
        {"phrases: file as the user leaves it", test_phrase_file_as_the_user_leaves_it},
        {"phrases: UTF-16 file is typed", test_the_phrase_a_user_wrote_in_utf16_is_typed},
        {"codes against control_error_codes.h", test_the_table_names_every_code_that_was_sent},
    };
    const char* only = std::getenv("ZHIYI_TEST_ONLY");
    for (const auto& [name, run] : tests) {
        if (only && *only && std::string(name).find(only) == std::string::npos) continue;
        const int before = test_support::failures().load();
        run();
        std::printf("%-40s %s\n", name, test_support::failures().load() == before ? "ok" : "FAILED");
    }
    if (test_support::failures().load() != 0) {
        std::printf("%d check(s) failed; files kept in %s\n", test_support::failures().load(),
                    root().c_str());
        return 1;
    }
    test_support::remove_tree(root());
    std::printf("all lexicon control checks passed\n");
    return 0;
}
