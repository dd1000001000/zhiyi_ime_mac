// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// decode_process_key_result of process_key_dispatch.h on answers made by hand: no session, no
// dictionary. The offsets, the checks of the Windows server's response builder and the eaten
// decision of the Windows text service.

#include <string>

#include "process_key_dispatch.h"
#include "test_support.h"

namespace {

using zhiyi::mac::decode_process_key_result;
using zhiyi::mac::KeyDispatchOutput;

constexpr std::uint32_t kBoundaries =
    cxxime::preedit_presentation_flag(cxxime::PreeditPresentationFlag::SyllableBoundaries);
constexpr std::uint32_t kLetters =
    cxxime::preedit_presentation_flag(cxxime::PreeditPresentationFlag::LetterLabels);
constexpr std::uint32_t kAuxSuffix =
    cxxime::preedit_presentation_flag(cxxime::PreeditPresentationFlag::AuxSuffix);
constexpr std::uint32_t kAuxError =
    cxxime::preedit_presentation_flag(cxxime::PreeditPresentationFlag::AuxError);

cxxime::CandidatePresentationItem item(const std::string& text) {
    cxxime::CandidatePresentationItem candidate;
    candidate.text = text;
    return candidate;
}

// A composing answer with `preedit` and two candidates.
ProcessKeyResult composing_answer(const std::string& preedit) {
    ProcessKeyResult r;
    r.status = cxxime::IPCStatus::OK;
    r.result = cxxime::ProcessResult::ACCEPTED;
    r.composing = true;
    r.preedit = preedit;
    r.preedit_cursor = preedit.size();
    r.presentation.items = {item("\xE4\xBD\xA0\xE5\xA5\xBD"), item("\xE6\x8B\x9F")};  // 你好, 拟
    r.presentation.highlighted = 0;
    r.presentation.page_size = 7;
    r.presentation.extent = cxxime::make_candidate_extent(2, 2, false);
    return r;
}

void test_preedit_offsets() {
    // "ni'hao": the apostrophe is the engine's syllable boundary; the logical preedit has none.
    ProcessKeyResult r = composing_answer("ni'hao");
    r.preedit_presentation_flags = kBoundaries;
    r.preedit_cursor = 6;
    r.focused_preedit_start_bytes = 0;
    r.focused_preedit_end_bytes = 0;  // not given: the whole of it after the converted prefix
    KeyDispatchOutput out = decode_process_key_result(r);
    CHECK(out.status == cxxime::IPCStatus::OK);
    CHECK(out.composing);
    CHECK(out.presentation.display_preedit.text == u"ni'hao");
    CHECK(out.presentation.display_preedit.cursor == 6);
    CHECK(out.presentation.display_preedit.focused_start == 0);
    CHECK(out.presentation.display_preedit.focused_end == 6);
    CHECK(out.presentation.logical_preedit.text == u"nihao");
    CHECK(out.presentation.logical_preedit.cursor == 5);
    CHECK(out.presentation.logical_preedit.focused_end == 5);
    CHECK(out.presentation.has_syllable_boundaries);
    CHECK(!out.presentation.letter_labels);
    CHECK(out.preedit == "ni'hao");

    // A cursor before the second syllable: "ni'|hao".
    r.preedit_cursor = 3;
    r.focused_preedit_start_bytes = 0;
    r.focused_preedit_end_bytes = 2;
    out = decode_process_key_result(r);
    CHECK(out.status == cxxime::IPCStatus::OK);
    CHECK(out.presentation.display_preedit.cursor == 3);
    CHECK(out.presentation.logical_preedit.cursor == 2);
    CHECK(out.presentation.display_focused_start_bytes == 0);
    CHECK(out.presentation.display_focused_end_bytes == 2);

    // Without the flag nothing is removed, even an apostrophe the user typed.
    r = composing_answer("xi'an");
    out = decode_process_key_result(r);
    CHECK(out.presentation.logical_preedit.text == u"xi'an");
    CHECK(!out.presentation.has_syllable_boundaries);

    // Converted characters first (3 bytes each, 1 UTF-16 unit), then the rest; an emoji in the
    // middle is 4 bytes and 2 units. An apostrophe inside the converted prefix stays.
    r = composing_answer("\xE4\xBD\xA0\xF0\x9F\x98\x80'ma");  // 你 U+1F600 ' m a
    r.preedit_presentation_flags = kBoundaries | kLetters;
    r.converted_prefix_bytes = 3 + 4 + 1;                      // up to and with the apostrophe
    r.preedit_cursor = r.preedit.size();
    out = decode_process_key_result(r);
    CHECK(out.status == cxxime::IPCStatus::OK);
    CHECK(out.presentation.letter_labels);
    CHECK(out.presentation.display_preedit.text == u"你\U0001F600'ma");
    CHECK(out.presentation.display_preedit.converted_prefix == 4);
    CHECK(out.presentation.display_preedit.cursor == 6);
    CHECK(out.presentation.display_preedit.focused_start == 4);  // the default starts after it
    CHECK(out.presentation.logical_preedit.text == out.presentation.display_preedit.text);
    CHECK(out.converted_prefix_bytes == 8);
}

void test_invalid_answers() {
    const auto fails = [](ProcessKeyResult r) {
        const KeyDispatchOutput out = decode_process_key_result(r);
        // As the server answers: an error, no presentation, the composition flag as it was.
        return out.status == cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED &&
               out.presentation.display_preedit.text.empty() &&
               out.presentation.candidates.items.empty() && out.composing == r.composing;
    };
    ProcessKeyResult r = composing_answer("nihao");
    CHECK(!fails(r));
    r.preedit_cursor = 6;  // past the end
    CHECK(fails(r));

    r = composing_answer("\xE4\xBD\xA0");
    r.preedit_cursor = 1;  // inside a character
    CHECK(fails(r));

    r = composing_answer("nihao");
    r.converted_prefix_bytes = 3;
    r.preedit_cursor = 2;  // converted prefix after the cursor
    CHECK(fails(r));

    r = composing_answer("nihao");
    r.focused_preedit_start_bytes = 3;
    r.focused_preedit_end_bytes = 2;
    CHECK(fails(r));
    r.focused_preedit_start_bytes = 1;
    r.focused_preedit_end_bytes = 9;
    CHECK(fails(r));
    r.converted_prefix_bytes = 2;
    r.focused_preedit_start_bytes = 1;  // before the converted prefix
    r.focused_preedit_end_bytes = 5;
    CHECK(fails(r));

    r = composing_answer("ni\xFF");  // not UTF-8
    CHECK(fails(r));
    r = composing_answer(std::string("ni") + '\0' + "hao");  // NUL
    CHECK(fails(r));

    r = composing_answer("nihao");
    r.preedit_presentation_flags = 16;  // a flag nobody knows
    CHECK(fails(r));

    // The aux-code suffix: its flag and its length together, the error flag only with them.
    r = composing_answer("shi`q");
    r.preedit_presentation_flags = kAuxSuffix;  // no length
    CHECK(fails(r));
    r.preedit_presentation_flags = 0;
    r.aux_suffix_bytes = 2;  // a length without the flag
    CHECK(fails(r));
    r.preedit_presentation_flags = kAuxError;
    r.aux_suffix_bytes = 0;
    CHECK(fails(r));
    r.preedit_presentation_flags = kAuxSuffix;
    r.aux_suffix_bytes = 6;  // longer than the preedit
    CHECK(fails(r));
    r.aux_suffix_bytes = 2;
    r.converted_prefix_bytes = 4;  // longer than what follows the converted prefix
    CHECK(fails(r));
    r = composing_answer("\xE4\xBD\xA0");
    r.preedit_presentation_flags = kAuxSuffix;
    r.aux_suffix_bytes = 1;  // splits a character
    CHECK(fails(r));

    r = composing_answer("nihao");
    r.presentation.items[1].text = "\xC3";  // a candidate that is not UTF-8
    CHECK(fails(r));
    r = composing_answer("nihao");
    r.presentation.items[1].text.clear();
    CHECK(fails(r));
    r = composing_answer("nihao");
    r.presentation.items[0].hint = "\xFF";
    CHECK(fails(r));
    r = composing_answer("nihao");
    r.presentation.highlighted = 2;  // not a candidate of the page
    CHECK(fails(r));

    // An invalid translation is dropped and the candidate stays.
    r = composing_answer("nihao");
    r.presentation.items[0].gloss = "\xFF";
    KeyDispatchOutput out = decode_process_key_result(r);
    CHECK(out.status == cxxime::IPCStatus::OK);
    CHECK(out.presentation.candidates.items.size() == 2);
    CHECK(out.presentation.candidates.items[0].gloss.empty());

    // Commit text that is not UTF-8: an error and nothing committed.
    r = ProcessKeyResult();
    r.status = cxxime::IPCStatus::OK;
    r.result = cxxime::ProcessResult::COMMITTED;
    r.commit_text = "\xE4\xBD";
    out = decode_process_key_result(r);
    CHECK(out.status == cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED);
    CHECK(out.commit_text.empty());
}

void test_aux_suffix() {
    // "ni'hao`n": the suffix in UTF-16 units, in both texts.
    ProcessKeyResult r = composing_answer("ni'hao`n");
    r.preedit_presentation_flags = kBoundaries | kAuxSuffix;
    r.aux_suffix_bytes = 2;
    KeyDispatchOutput out = decode_process_key_result(r);
    CHECK(out.status == cxxime::IPCStatus::OK);
    CHECK(!out.presentation.aux_error);
    CHECK(out.presentation.display_preedit.aux_suffix == 2);
    CHECK(out.presentation.logical_preedit.aux_suffix == 2);
    CHECK(out.presentation.logical_preedit.text == u"nihao`n");
    CHECK(out.presentation.candidates.highlighted == 0);

    // An apostrophe inside the suffix is what was typed: it stays.
    r.preedit = "ni'hao`'";
    out = decode_process_key_result(r);
    CHECK(out.presentation.logical_preedit.text == u"nihao`'");

    // A suffix of three bytes (one unit), and the error state: nothing is highlighted.
    r = composing_answer("shi\xE4\xBD\xA0");
    r.preedit_presentation_flags = kAuxSuffix | kAuxError;
    r.aux_suffix_bytes = 3;
    out = decode_process_key_result(r);
    CHECK(out.status == cxxime::IPCStatus::OK);
    CHECK(out.presentation.aux_error);
    CHECK(out.presentation.display_preedit.aux_suffix == 1);
    CHECK(out.presentation.candidates.highlighted == -1);
    CHECK(out.presentation.candidates.items.size() == 2);
}

void test_commit_text() {
    ProcessKeyResult r;
    r.status = cxxime::IPCStatus::OK;
    r.result = cxxime::ProcessResult::COMMITTED;
    r.commit_text = "a\r\nb\r\n\r\nc\rd\n";
    const KeyDispatchOutput out = decode_process_key_result(r);
    CHECK(out.commit_text == "a\nb\n\nc\rd\n");  // only a pair CR LF becomes LF
    CHECK(zhiyi::mac::normalize_commit_newlines("\r\n") == "\n");
    CHECK(zhiyi::mac::normalize_commit_newlines("\r") == "\r");
    CHECK(zhiyi::mac::normalize_commit_newlines("").empty());
    // A commit and the next composition in one answer (a Wubi fifth key): both are in it.
    r = composing_answer("a");
    r.commit_text = "\xE4\xBD\xA0";
    const KeyDispatchOutput both = decode_process_key_result(r);
    CHECK(both.commit_text == "\xE4\xBD\xA0" && both.composing && both.presentation.candidates.items.size() == 2);
}

void test_page_counts() {
    // The server's page count: the known candidates over the page size; one more page while the
    // engine may still know more; the page is numbered from 1.
    ProcessKeyResult r = composing_answer("shi");
    r.presentation.page_index = 1;
    r.presentation.page_offset = 7;
    r.presentation.page_size = 7;
    r.presentation.items.assign(7, item("x"));
    r.presentation.extent = cxxime::make_candidate_extent(20, 14, false);  // 20 known, none after
    r.presentation.extent.state = cxxime::CandidateExtentState::kExhausted;
    KeyDispatchOutput out = decode_process_key_result(r);
    CHECK(out.status == cxxime::IPCStatus::OK);
    CHECK(out.presentation.page_current == 2);
    CHECK(out.presentation.page_total == 3);
    CHECK(out.presentation.candidates.page_index == 1);
    CHECK(out.presentation.candidates.page_offset == 7);
    CHECK(out.presentation.candidates.page_size == 7);
    CHECK(out.presentation.candidates.highlighted == 0);

    r.presentation.extent = cxxime::make_candidate_extent(14, 14, true);  // more may come
    out = decode_process_key_result(r);
    CHECK(out.presentation.page_total >= 3);  // never fewer than the next page
    CHECK(cxxime::candidate_extent_may_continue(out.presentation.candidates.extent, 14));

    // At most kCandidateCapacity candidates; none: highlighted -1 and page size 9.
    r = composing_answer("shi");
    r.presentation.items.assign(14, item("x"));
    out = decode_process_key_result(r);
    CHECK(out.presentation.candidates.items.size() == cxxime::kCandidateCapacity);
    r.presentation.items.clear();
    r.presentation.highlighted = -1;
    r.presentation.extent = cxxime::make_candidate_extent(0, 0, false);
    out = decode_process_key_result(r);
    CHECK(out.status == cxxime::IPCStatus::OK);
    CHECK(out.presentation.candidates.highlighted == -1);
    CHECK(out.presentation.candidates.page_size == 9);
    CHECK(out.presentation.page_current == 1 && out.presentation.page_total == 1);
}

// The eaten decision of TextService::_apply_engine_response.
void test_eaten() {
    ProcessKeyResult r;
    r.status = cxxime::IPCStatus::OK;
    r.result = cxxime::ProcessResult::ACCEPTED;

    // Nothing composing, nothing committed.
    CHECK(!decode_process_key_result(r, false, false).eaten);   // an ordinary key: to the app
    CHECK(decode_process_key_result(r, true, false).eaten);     // the engine used it up
    CHECK(decode_process_key_result(r, false, true).eaten);     // a composition just ended (Esc)
    r.status = cxxime::IPCStatus::ERR_STALE_CANDIDATE;
    CHECK(decode_process_key_result(r, false, true).eaten);
    r.status = cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED;
    CHECK(!decode_process_key_result(r, true, true).eaten);     // not a usable answer
    r.status = cxxime::IPCStatus::ERR_INVALID_SESSION;
    CHECK(!decode_process_key_result(r, true, true).eaten);

    // A commit: eaten whatever else.
    r = ProcessKeyResult();
    r.status = cxxime::IPCStatus::OK;
    r.result = cxxime::ProcessResult::COMMITTED;
    r.commit_text = "a";
    CHECK(decode_process_key_result(r, false, false).eaten);
    r.status = cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED;
    CHECK(decode_process_key_result(r, false, false).eaten);  // text went in: not repeated

    // A composition: eaten, even if the engine rejected the key (the Windows text service does).
    r = composing_answer("a");
    r.result = cxxime::ProcessResult::REJECTED;
    CHECK(decode_process_key_result(r, false, false).eaten);
    // An answer that does not decode still has a composition open: eaten, the shell clears it.
    r.preedit_cursor = 9;
    const KeyDispatchOutput broken = decode_process_key_result(r, false, false);
    CHECK(broken.status == cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED && broken.eaten);

    // Next words (no composition): only the key that closed them is eaten.
    r = composing_answer("a");
    r.composing = false;
    r.predicting = true;
    r.preedit.clear();
    r.preedit_cursor = 0;
    KeyDispatchOutput words = decode_process_key_result(r, false, false);
    CHECK(words.status == cxxime::IPCStatus::OK && words.predicting && !words.composing);
    CHECK(!words.eaten);
    CHECK(words.presentation.candidates.items.size() == 2);
    CHECK(decode_process_key_result(r, true, false).eaten);
    // predicting while composing is not next words.
    r.composing = true;
    CHECK(!decode_process_key_result(r, false, false).predicting);

    // Key up: handled when the status is OK and the key was handled or eaten.
    r = ProcessKeyResult();
    r.status = cxxime::IPCStatus::OK;
    CHECK(!decode_process_key_result(r, false, false).key_up_handled);
    CHECK(decode_process_key_result(r, true, false).key_up_handled);
    r.status = cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED;
    CHECK(!decode_process_key_result(r, true, true).key_up_handled);
}

void test_offset_helper() {
    const std::string text = "a\xE4\xB8\xAD\xF0\x9F\x98\x80z";  // a, U+4E2D, U+1F600, z
    std::size_t units = 99;
    CHECK(zhiyi::mac::utf8_prefix_to_utf16_units(text, 0, &units) && units == 0);
    CHECK(zhiyi::mac::utf8_prefix_to_utf16_units(text, 1, &units) && units == 1);
    CHECK(zhiyi::mac::utf8_prefix_to_utf16_units(text, 4, &units) && units == 2);
    CHECK(zhiyi::mac::utf8_prefix_to_utf16_units(text, 8, &units) && units == 4);
    CHECK(zhiyi::mac::utf8_prefix_to_utf16_units(text, 9, &units) && units == 5);
    CHECK(!zhiyi::mac::utf8_prefix_to_utf16_units(text, 2, &units));   // inside U+4E2D
    CHECK(!zhiyi::mac::utf8_prefix_to_utf16_units(text, 6, &units));   // inside U+1F600
    CHECK(!zhiyi::mac::utf8_prefix_to_utf16_units(text, 10, &units));  // past the end
    CHECK(!zhiyi::mac::utf8_prefix_to_utf16_units("a\xFF", 2, &units));
}

// The fields of the pipe answer are 256 bytes: a text of that size fails the answer on Windows
// (fill_process_response), and so here.
void test_field_sizes() {
    const std::string fits(255, 'a');
    const std::string too_long(256, 'a');
    // 85 characters of 3 bytes: 255 bytes fit, 86 do not (a long custom phrase).
    std::string phrase_fits, phrase_long;
    for (int i = 0; i < 85; ++i) phrase_fits += "\xE4\xBD\xA0";
    phrase_long = phrase_fits + "\xE5\xA5\xBD";

    ProcessKeyResult r = composing_answer("nihao");
    r.presentation.items = {item(phrase_fits), item("\xE6\x8B\x9F")};
    KeyDispatchOutput out = decode_process_key_result(r, true, false);
    CHECK(out.status == cxxime::IPCStatus::OK && out.composing);
    CHECK(out.presentation.candidates.items.size() == 2);

    r.presentation.items = {item("\xE6\x8B\x9F"), item(phrase_long)};
    out = decode_process_key_result(r, true, false);
    CHECK(out.status == cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED);
    CHECK(out.presentation.candidates.items.empty());
    CHECK(out.composing);  // as it was
    CHECK(out.eaten);      // composing: the key is not passed on

    r = composing_answer(fits);
    CHECK(decode_process_key_result(r).status == cxxime::IPCStatus::OK);
    r = composing_answer(too_long);
    CHECK(decode_process_key_result(r).status == cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED);

    r = ProcessKeyResult();
    r.status = cxxime::IPCStatus::OK;
    r.result = cxxime::ProcessResult::COMMITTED;
    r.commit_text = fits;
    CHECK(decode_process_key_result(r).status == cxxime::IPCStatus::OK);
    r.commit_text = too_long;
    out = decode_process_key_result(r);
    CHECK(out.status == cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED && out.commit_text.empty());
}

} // namespace

int main() {
    test_field_sizes();
    test_preedit_offsets();
    test_invalid_answers();
    test_aux_suffix();
    test_commit_text();
    test_page_counts();
    test_eaten();
    test_offset_helper();
    if (test_support::failures().load() != 0) {
        std::printf("%d check(s) failed\n", test_support::failures().load());
        return 1;
    }
    std::printf("all dispatch decode checks passed\n");
    return 0;
}
