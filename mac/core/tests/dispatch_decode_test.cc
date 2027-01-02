// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// decode_process_key_result of process_key_dispatch.h on answers made by hand: no session, no
// dictionary. The offsets, the checks of the Windows server's response builder and the eaten
// decision of the Windows text service.

#include <optional>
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

    // Wubi (Windows 1.9.6): the same marks between the codes are drawn as spaces and are no keys.
    ProcessKeyResult wubi = composing_answer("wq'vb'gg");
    wubi.preedit_presentation_flags = kBoundaries;
    wubi.ime_status.input_mode = cxxime::InputMode::WUBI;
    wubi.preedit_cursor = 5;
    out = decode_process_key_result(wubi);
    CHECK(out.status == cxxime::IPCStatus::OK);
    CHECK(out.presentation.display_preedit.text == u"wq vb gg" && out.preedit == "wq vb gg");
    CHECK(out.presentation.display_preedit.cursor == 5 && out.preedit_cursor_bytes == 5);
    CHECK(out.presentation.logical_preedit.text == u"wqvbgg" && out.presentation.logical_preedit.cursor == 4);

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
    // A flag nobody knows (1 << 4 is NoHighlight, #87; 1 << 5 CompositionOnly, PR #88; 1 << 6 Sentence, #103).
    r.preedit_presentation_flags = 1u << 7;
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
    CHECK(words.presentation.candidates.highlighted == 0);
    // Issue #87: next words before an arrow key have no highlight (NoHighlight).
    r.preedit_presentation_flags = cxxime::preedit_presentation_flag(cxxime::PreeditPresentationFlag::NoHighlight);
    r.presentation.highlighted = -1;
    words = decode_process_key_result(r, false, false);
    CHECK(words.status == cxxime::IPCStatus::OK && words.predicting);
    CHECK(words.presentation.candidates.highlighted == -1);
    r.preedit_presentation_flags = 0;
    r.presentation.highlighted = 0;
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

// A session with kClientCapabilityLongText (a line of 混输): 1023 bytes, of a commit and of a preedit, both in one answer.
void test_long_text() {
    ProcessKeyResult r = composing_answer(std::string(1023, 'a'));
    r.commit_text = std::string(1023, 'b');
    CHECK(decode_process_key_result(r).status == cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED);
    r.long_text = true;
    const KeyDispatchOutput out = decode_process_key_result(r);
    CHECK(out.status == cxxime::IPCStatus::OK && out.composing);
    CHECK(out.commit_text.size() == 1023 && out.preedit.size() == 1023);
    r.preedit += 'a';
    r.preedit_cursor = r.preedit.size();
    CHECK(decode_process_key_result(r).status == cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED);
    r = composing_answer("a");
    r.long_text = true;
    r.commit_text = std::string(1024, 'b');
    CHECK(decode_process_key_result(r).commit_text.empty());
}

// The line of 混输: every offset is on a character of its text, or the window gets none.
// Issue #103: a sentence whose words are edited. The flag alone, with the marked word as the focus.
void test_sentence_flag() {
    ProcessKeyResult r = composing_answer("今天中國");
    CHECK(!decode_process_key_result(r).presentation.sentence);
    r.converted_prefix_bytes = 0;
    r.focused_preedit_start_bytes = 6;
    r.focused_preedit_end_bytes = 12;
    r.preedit_presentation_flags = cxxime::preedit_presentation_flag(cxxime::PreeditPresentationFlag::Sentence);
    const KeyDispatchOutput out = decode_process_key_result(r);
    CHECK(out.status == cxxime::IPCStatus::OK && out.presentation.sentence);
    CHECK(!out.presentation.composition_only && !out.presentation.letter_labels);
    CHECK(out.presentation.display_preedit.focused_start == 2 && out.presentation.display_preedit.focused_end == 4);
    CHECK(out.presentation.logical_preedit.text == u"今天中國");
}

void test_mixed_view() {
    using cxxime::MixedView;
    MixedView view;
    CHECK(!zhiyi::mac::decode_mixed_view(view));  // none open
    view.open = true;
    view.keys = "ni hao";
    view.text = "\xE4\xBD\xA0\xF0\x9F\x98\x80";  // 你😀
    view.caret = std::string::npos;
    view.focus = {0, 3};
    view.focused_keys = {0, 2};
    view.groups = {0, 3};
    view.unsure = {{3, 7}};
    const auto decoded = zhiyi::mac::decode_mixed_view(view);
    CHECK(decoded && *decoded == view);
    const auto refused = [&view](void (*spoil)(MixedView&)) {
        MixedView bad = view;
        spoil(bad);
        return !zhiyi::mac::decode_mixed_view(bad);
    };
    CHECK(refused([](MixedView& bad) { bad.trouble = "\xFF"; }));
    CHECK(refused([](MixedView& bad) { bad.caret = 4; }));
    CHECK(refused([](MixedView& bad) { bad.caret = 8; }));
    CHECK(refused([](MixedView& bad) { bad.keys_caret = 7; }));
    CHECK(refused([](MixedView& bad) { bad.focus = {3, 0}; }));
    CHECK(refused([](MixedView& bad) { bad.focus = {0, 1}; }));
    CHECK(refused([](MixedView& bad) { bad.focused_keys = {0, 9}; }));
    CHECK(refused([](MixedView& bad) { bad.groups = {0, 2}; }));
    CHECK(refused([](MixedView& bad) { bad.unsure = {{3, 5}}; }));
    CHECK(refused([](MixedView& bad) { bad.fixed = {{3, 5}}; }));
    CHECK(refused([](MixedView& bad) { bad.changed = {{3, 5}}; }));
    CHECK(refused([](MixedView& bad) { bad.text += "\xE4"; }));
}

// Issue #64: the corrected keys in both preedits (the logical one through the boundaries that are
// left out), one or several; a range that is not inside the active text before the aux suffix, or not on a
// character, is dropped and the answer stays OK (ipc_response_builder.cc, engine_response.cpp).
void test_corrected_range() {
    using Ranges = cxxime::KeyRanges;
    // "wo'men'shi": "men" is read as other letters.
    ProcessKeyResult r = composing_answer("wo'men'shi");
    r.preedit_presentation_flags = kBoundaries;
    r.corrected_keys = {{3, 6}};
    KeyDispatchOutput out = decode_process_key_result(r);
    CHECK(out.status == cxxime::IPCStatus::OK);
    CHECK((out.presentation.corrected_bytes == Ranges{{3, 6}}));
    CHECK((out.presentation.display_preedit.corrected == Ranges{{3, 6}}));
    CHECK(out.presentation.logical_preedit.text == u"womenshi");
    CHECK((out.presentation.logical_preedit.corrected == Ranges{{2, 5}}));

    // After a converted prefix of two characters (six bytes, two units).
    r = composing_answer("\xE6\x88\x91\xE4\xBB\xAC" "shi'jie");
    r.preedit_presentation_flags = kBoundaries;
    r.converted_prefix_bytes = 6;
    r.corrected_keys = {{10, 13}};
    out = decode_process_key_result(r);
    CHECK(out.status == cxxime::IPCStatus::OK);
    CHECK((out.presentation.display_preedit.corrected == Ranges{{6, 9}}));
    CHECK((out.presentation.logical_preedit.corrected == Ranges{{5, 8}}));

    // Dropped: in the converted prefix, empty, reversed, past the text, inside the aux suffix,
    // inside a character.
    const auto dropped = [](const ProcessKeyResult& answer) {
        const KeyDispatchOutput decoded = decode_process_key_result(answer);
        return decoded.status == cxxime::IPCStatus::OK && decoded.composing &&
               decoded.presentation.corrected_bytes.empty() &&
               decoded.presentation.display_preedit.corrected.empty() &&
               decoded.presentation.logical_preedit.corrected.empty() &&
               decoded.presentation.candidates.items.size() == 2;
    };
    ProcessKeyResult bad = r;
    bad.corrected_keys = {{3, 9}};
    CHECK(dropped(bad));
    bad.corrected_keys = {{8, 8}};
    CHECK(dropped(bad));
    bad.corrected_keys = {{10, 8}};
    CHECK(dropped(bad));
    bad.corrected_keys = {{10, 40}};
    CHECK(dropped(bad));
    bad = composing_answer("ni'hao`n");
    bad.preedit_presentation_flags = kBoundaries | kAuxSuffix;
    bad.aux_suffix_bytes = 2;
    bad.corrected_keys = {{3, 7}};
    CHECK(dropped(bad));
    bad.corrected_keys = {{3, 6}};  // up to the suffix: kept
    out = decode_process_key_result(bad);
    CHECK((out.presentation.display_preedit.corrected == Ranges{{3, 6}}));
    bad = composing_answer("\xE6\x88\x91" "men");
    bad.corrected_keys = {{1, 6}};
    CHECK(dropped(bad));

    // Several: the bad one goes, the others stay in order; no more than the Windows answer holds.
    r = composing_answer("wo'men'shi");
    r.preedit_presentation_flags = kBoundaries;
    r.corrected_keys = {{0, 2}, {5, 5}, {3, 6}, {8, 40}, {9, 10}};
    out = decode_process_key_result(r);
    CHECK((out.presentation.corrected_bytes == Ranges{{0, 2}, {3, 6}, {9, 10}}));
    CHECK((out.presentation.display_preedit.corrected == Ranges{{0, 2}, {3, 6}, {9, 10}}));
    CHECK((out.presentation.logical_preedit.corrected == Ranges{{0, 2}, {2, 5}, {7, 8}}));
    r = composing_answer("abcdefghijklmnopqrst");
    for (std::size_t at = 0; at < 20; at += 2) r.corrected_keys.push_back({at, at + 1});
    CHECK(decode_process_key_result(r).presentation.corrected_bytes.size() == 8);
}

// Issue #63: the caret shift as the text service takes it (caret_shift_after_commit): only after a
// whole commit; 1, or back into the commit text (UTF-16 units, after the line ends are made "\n").
void test_caret_shift() {
    ProcessKeyResult r;
    r.status = cxxime::IPCStatus::OK;
    r.result = cxxime::ProcessResult::COMMITTED;
    r.commit_text = "\xEF\xBC\x88\xEF\xBC\x89";  // （）
    r.caret_shift = -1;
    CHECK(decode_process_key_result(r).caret_shift == -1);
    r.caret_shift = -2;
    CHECK(decode_process_key_result(r).caret_shift == -2);
    r.caret_shift = -3;  // more than the two units committed
    CHECK(decode_process_key_result(r).caret_shift == 0);
    r.caret_shift = -5;
    CHECK(decode_process_key_result(r).caret_shift == 0);
    r.caret_shift = 2;
    CHECK(decode_process_key_result(r).caret_shift == 0);
    r.caret_shift = 1;
    CHECK(decode_process_key_result(r).caret_shift == 1);
    // A surrogate pair is two units.
    r.commit_text = "\xF0\x9F\x98\x80";  // U+1F600
    r.caret_shift = -2;
    CHECK(decode_process_key_result(r).caret_shift == -2);
    // "\r\n" counts as the one unit inserted.
    r.commit_text = "a\r\n";
    r.caret_shift = -3;
    CHECK(decode_process_key_result(r).caret_shift == 0);
    r.caret_shift = -2;
    CHECK(decode_process_key_result(r).caret_shift == -2);
    // Stepping over a closing symbol: no commit text, the key handled.
    r = ProcessKeyResult();
    r.status = cxxime::IPCStatus::OK;
    r.result = cxxime::ProcessResult::ACCEPTED;
    r.key_handled = true;
    r.caret_shift = 1;
    KeyDispatchOutput out = decode_process_key_result(r, true, false);
    CHECK(out.caret_shift == 1 && out.eaten && out.commit_text.empty());
    r.caret_shift = -1;  // nothing committed to go back into
    CHECK(decode_process_key_result(r).caret_shift == 0);
    // While composing: never.
    r = composing_answer("a");
    r.commit_text = "\xEF\xBC\x88\xEF\xBC\x89";
    r.caret_shift = -1;
    CHECK(decode_process_key_result(r).caret_shift == 0);
    // A commit that fails the checks moves nothing.
    r = ProcessKeyResult();
    r.status = cxxime::IPCStatus::OK;
    r.commit_text = "\xFF";
    r.caret_shift = 1;
    out = decode_process_key_result(r);
    CHECK(out.status == cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED && out.caret_shift == 0);
}

cxxime::ExpandedCandidateView sample_view() {
    cxxime::ExpandedCandidateView view;
    view.revision = 4;
    view.allowed = true;
    view.open = true;
    view.columns = 5;
    view.row0_count = 5;
    view.grid_offset = 5;
    view.highlighted = 6;
    for (int i = 0; i < 7; ++i) {
        cxxime::Candidate cell;
        cell.text = "\xE5\xAD\x97" + std::to_string(i);  // 字0 ...
        view.cells.push_back(cell);
        view.places.push_back({i / 5, i % 5, 1});
    }
    return view;
}

// Issue #69: what goes to the window of the expanded panel.
void test_expanded_view() {
    using zhiyi::mac::decode_expanded_view;
    cxxime::ExpandedCandidateView view = sample_view();
    std::optional<cxxime::ExpandedCandidateView> out = decode_expanded_view(view);
    CHECK(out && out->cells.size() == 7 && out->places.size() == 7 && out->highlighted == 6);
    CHECK(out && cxxime::expanded_view_highlight_row(*out) == 1);

    // The panel off: no view kept (the window draws the plain bar).
    view.open = false;
    view.allowed = false;
    CHECK(!decode_expanded_view(view));
    // Allowed and closed: the bar keeps the button's room.
    view.allowed = true;
    CHECK(decode_expanded_view(view).has_value());

    // Not sound: dropped.
    view = sample_view();
    view.places.pop_back();
    CHECK(!decode_expanded_view(view));
    view = sample_view();
    view.cells[3].text.clear();
    CHECK(!decode_expanded_view(view));
    view = sample_view();
    view.cells[3].text = "\xC3";
    CHECK(!decode_expanded_view(view));
    view = sample_view();
    view.cells[3].text = std::string(cxxime::kCandidateTextCapacity, 'a');
    CHECK(!decode_expanded_view(view));
    view = sample_view();
    while (view.cells.size() <= cxxime::kExpandedCandidateCapacity) {
        view.cells.push_back(view.cells.front());
        view.places.push_back(view.places.front());
    }
    CHECK(!decode_expanded_view(view));

    // A comment or a gloss that is not text is cleared; the cell stays.
    view = sample_view();
    view.cells[2].comment = "\xC3";
    view.cells[2].gloss = "\xC3";
    view.cells[1].comment = "hao";
    out = decode_expanded_view(view);
    CHECK(out && out->cells[2].comment.empty() && out->cells[2].gloss.empty() &&
          out->cells[1].comment == "hao" && out->cells[2].text == view.cells[2].text);

    // A decoded answer has no view of its own: the dispatch functions add the session's.
    CHECK(!decode_process_key_result(composing_answer("a")).expanded);
}

// PR #88: CompositionOnly is a known flag (nothing to offer but the text typed); it is decoded
// and does not change anything else of the answer.
void test_composition_only() {
    ProcessKeyResult r = composing_answer("Hello");
    r.presentation.items.clear();
    r.presentation.highlighted = -1;
    r.presentation.extent = cxxime::make_candidate_extent(0, 0, false);
    r.preedit_presentation_flags =
        cxxime::preedit_presentation_flag(cxxime::PreeditPresentationFlag::CompositionOnly);
    KeyDispatchOutput out = decode_process_key_result(r, true, false);
    CHECK(out.status == cxxime::IPCStatus::OK && out.composing);
    CHECK(out.presentation.composition_only);
    CHECK(out.presentation.candidates.items.empty() && out.presentation.candidates.highlighted == -1);
    CHECK(out.preedit == "Hello" && out.eaten);
    // Zhuyin with its window shut: candidates in the answer, still composition only; the cursor
    // inside the text stays where the engine put it.
    r = composing_answer("今天");
    r.preedit_cursor = 3;  // after 今
    r.preedit_presentation_flags =
        cxxime::preedit_presentation_flag(cxxime::PreeditPresentationFlag::CompositionOnly);
    out = decode_process_key_result(r);
    CHECK(out.status == cxxime::IPCStatus::OK && out.presentation.composition_only);
    CHECK(out.presentation.candidates.items.size() == 2);
    CHECK(out.presentation.display_preedit.cursor == 1 && out.presentation.logical_preedit.cursor == 1);
    // Without the flag: not composition only.
    r.preedit_presentation_flags = 0;
    CHECK(!decode_process_key_result(r).presentation.composition_only);
    // With an unknown flag next to it, the answer still fails.
    r.preedit_presentation_flags =
        cxxime::preedit_presentation_flag(cxxime::PreeditPresentationFlag::CompositionOnly) | (1u << 7);
    out = decode_process_key_result(r);
    CHECK(out.status == cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED &&
          out.presentation.candidates.items.empty() && !out.presentation.composition_only);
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
    test_corrected_range();
    test_caret_shift();
    test_expanded_view();
    test_composition_only();
    test_long_text();
    test_sentence_flag();
    test_mixed_view();
    if (test_support::failures().load() != 0) {
        std::printf("%d check(s) failed\n", test_support::failures().load());
        return 1;
    }
    std::printf("all dispatch decode checks passed\n");
    return 0;
}
