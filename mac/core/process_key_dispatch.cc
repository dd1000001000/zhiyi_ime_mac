// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include "process_key_dispatch.h"

#include <algorithm>
#include <utility>
#include <vector>

#include <zhiyi/sha256.h>
#include <zhiyi/unicode.h>
#include <zhiyi/vk_codes.h>

#include <cxxime/candidate.h>
#include <cxxime/correction_wire.h>
#include <cxxime/experience_log.h>
#include <cxxime/input_limits.h>

namespace zhiyi {
namespace mac {
namespace {

// The size of the fields of the pipe answer (cxxime::IPCResponse), which fill_process_response
// refuses to overrun: a text of that many bytes or more fails the whole answer there. Applied here
// too, so that the same answers fail on both systems.
constexpr std::size_t kCommitFieldSize = sizeof(cxxime::IPCResponse::commit_text);
constexpr std::size_t kPreeditFieldSize = sizeof(cxxime::IPCResponse::preedit);
static_assert(kCommitFieldSize == kPreeditFieldSize);

// A session with kClientCapabilityLongText reads a commit and a preedit of up to 1023 bytes (a line of 混输).
std::size_t text_field_size(const ProcessKeyResult& result) {
    return result.long_text ? sizeof(cxxime::IPCResponse::long_text) : kCommitFieldSize;
}

// Valid UTF-8 without a NUL: the check of ipc_response_builder.cc (is_valid_utf8_field), which on
// Windows is MultiByteToWideChar with MB_ERR_INVALID_CHARS.
bool valid_text(const std::string& value) {
    if (value.find('\0') != std::string::npos) {
        return false;
    }
    std::u16string converted;
    return value.empty() || platform::utf8_to_utf16_strict(value, &converted);
}

// engine_response.cpp: utf8_prefix_to_utf16. A byte offset inside a character, or a prefix that
// is not valid UTF-8, is not an offset.
bool prefix_units(const std::string& text, std::size_t bytes, std::size_t* units) {
    if (!units || bytes > text.size() ||
        (bytes < text.size() && (static_cast<unsigned char>(text[bytes]) & 0xc0) == 0x80)) {
        return false;
    }
    if (bytes == 0) {
        *units = 0;
        return true;
    }
    std::u16string converted;
    if (!platform::utf8_to_utf16_strict(std::string_view(text.data(), bytes), &converted) ||
        converted.empty()) {
        return false;
    }
    *units = converted.size();
    return true;
}

bool is_offset(const std::string& text, std::size_t bytes) {
    std::size_t ignored = 0;
    return prefix_units(text, bytes, &ignored);
}

// The presentation of a composing or predicting answer: ipc_response_builder.cc's checks
// (fill_process_response_fields), then engine_response.cpp's decode_engine_presentation.
bool decode_presentation(const ProcessKeyResult& result, DecodedPresentation* out) {
    std::string preedit = result.preedit;
    std::size_t focused_start = result.focused_preedit_start_bytes;
    std::size_t focused_end = result.focused_preedit_end_bytes;
    if (focused_start == 0 && focused_end == 0) {
        focused_start = result.converted_prefix_bytes;
        focused_end = preedit.size();
    }
    constexpr std::uint32_t kSyllableBoundaryFlag = cxxime::preedit_presentation_flag(
        cxxime::PreeditPresentationFlag::SyllableBoundaries);
    constexpr std::uint32_t kLetterLabelsFlag =
        cxxime::preedit_presentation_flag(cxxime::PreeditPresentationFlag::LetterLabels);
    constexpr std::uint32_t kAuxSuffixFlag =
        cxxime::preedit_presentation_flag(cxxime::PreeditPresentationFlag::AuxSuffix);
    constexpr std::uint32_t kAuxErrorFlag =
        cxxime::preedit_presentation_flag(cxxime::PreeditPresentationFlag::AuxError);
    constexpr std::uint32_t kNoHighlightFlag =
        cxxime::preedit_presentation_flag(cxxime::PreeditPresentationFlag::NoHighlight);
    constexpr std::uint32_t kCompositionOnlyFlag =
        cxxime::preedit_presentation_flag(cxxime::PreeditPresentationFlag::CompositionOnly);
    constexpr std::uint32_t kSentenceFlag =
        cxxime::preedit_presentation_flag(cxxime::PreeditPresentationFlag::Sentence);
    if (result.converted_prefix_bytes > result.preedit_cursor || focused_start > focused_end ||
        focused_start < result.converted_prefix_bytes || focused_end > preedit.size() ||
        !valid_text(preedit) || preedit.size() >= text_field_size(result) ||
        (result.preedit_presentation_flags &
         ~(kSyllableBoundaryFlag | kLetterLabelsFlag | kAuxSuffixFlag | kAuxErrorFlag |
           kNoHighlightFlag | kCompositionOnlyFlag | kSentenceFlag)) != 0) {
        return false;
    }
    // The aux suffix, as engine_response.cpp checks it: flag and length together (AuxError only
    // with them), after the converted prefix, starting at a character.
    const bool has_aux_suffix = (result.preedit_presentation_flags & kAuxSuffixFlag) != 0;
    const std::size_t aux_suffix_bytes = result.aux_suffix_bytes;
    if (has_aux_suffix != (aux_suffix_bytes != 0) ||
        ((result.preedit_presentation_flags & kAuxErrorFlag) != 0 && !has_aux_suffix) ||
        aux_suffix_bytes > preedit.size() - result.converted_prefix_bytes ||
        !is_offset(preedit, preedit.size() - aux_suffix_bytes)) {
        return false;
    }
    out->aux_error = (result.preedit_presentation_flags & kAuxErrorFlag) != 0;
    out->has_syllable_boundaries =
        (result.preedit_presentation_flags & kSyllableBoundaryFlag) != 0;
    out->letter_labels = (result.preedit_presentation_flags & kLetterLabelsFlag) != 0;
    out->composition_only = (result.preedit_presentation_flags & kCompositionOnlyFlag) != 0;
    out->sentence = (result.preedit_presentation_flags & kSentenceFlag) != 0;

    // The logical preedit: the display one without the boundary apostrophes after the converted
    // prefix (they are the engine's marks, not typed). `logical_offsets` maps a byte of the display
    // preedit to the same place in the logical one.
    std::string logical;
    logical.reserve(preedit.size());
    std::vector<std::size_t> logical_offsets(preedit.size() + 1, 0);
    for (std::size_t index = 0; index < preedit.size(); ++index) {
        logical_offsets[index] = logical.size();
        if (!out->has_syllable_boundaries || index < result.converted_prefix_bytes ||
            index >= preedit.size() - aux_suffix_bytes || preedit[index] != '\'') {
            logical.push_back(preedit[index]);
        } else if (result.ime_status.input_mode == cxxime::InputMode::WUBI) {
            // #152: the marker is shared with pinyin. Between groups of Wubi a space is shown; it is no
            // key and does not get into the logical text, and the byte offsets stay.
            preedit[index] = ' ';
        }
    }
    logical_offsets[preedit.size()] = logical.size();

    if (!is_offset(preedit, result.preedit_cursor) ||
        !is_offset(preedit, result.converted_prefix_bytes) ||
        !is_offset(preedit, focused_start) || !is_offset(preedit, focused_end)) {
        return false;
    }
    out->display_preedit.text = platform::utf8_to_utf16(preedit);
    out->logical_preedit.text = platform::utf8_to_utf16(logical);
    if (!prefix_units(logical, logical_offsets[result.preedit_cursor],
                      &out->logical_preedit.cursor) ||
        !prefix_units(logical, logical_offsets[result.converted_prefix_bytes],
                      &out->logical_preedit.converted_prefix) ||
        !prefix_units(logical, logical_offsets[focused_start],
                      &out->logical_preedit.focused_start) ||
        !prefix_units(logical, logical_offsets[focused_end], &out->logical_preedit.focused_end) ||
        !prefix_units(preedit, result.preedit_cursor, &out->display_preedit.cursor) ||
        !prefix_units(preedit, result.converted_prefix_bytes,
                      &out->display_preedit.converted_prefix) ||
        !prefix_units(preedit, focused_start, &out->display_preedit.focused_start) ||
        !prefix_units(preedit, focused_end, &out->display_preedit.focused_end)) {
        return false;
    }
    std::size_t aux_suffix_start = 0;
    if (!prefix_units(preedit, preedit.size() - aux_suffix_bytes, &aux_suffix_start)) {
        return false;
    }
    out->display_preedit.aux_suffix = out->display_preedit.text.size() - aux_suffix_start;
    out->logical_preedit.aux_suffix = out->display_preedit.aux_suffix;
    out->display_focused_start_bytes = focused_start;
    out->display_focused_end_bytes = focused_end;
    // Issue #64: the faded keys, in the active text before the aux suffix; only a look, so a range
    // that is not is dropped and the others stay (ipc_response_builder.cc).
    const cxxime::KeyRanges corrected = cxxime::key_ranges_within(
        result.corrected_keys, result.converted_prefix_bytes, preedit.size() - aux_suffix_bytes);
    for (const cxxime::KeyRange& range : corrected) {
        if (out->corrected_bytes.size() == 1 + cxxime::kMoreCorrectedKeys) break;  // as many as Windows draws
        if (!is_offset(preedit, range.begin) || !is_offset(preedit, range.end)) continue;
        cxxime::KeyRange display, typed;
        if (!prefix_units(preedit, range.begin, &display.begin) || !prefix_units(preedit, range.end, &display.end) ||
            !prefix_units(logical, logical_offsets[range.begin], &typed.begin) ||
            !prefix_units(logical, logical_offsets[range.end], &typed.end)) {
            return false;
        }
        out->corrected_bytes.push_back(range);
        out->display_preedit.corrected.push_back(display);
        out->logical_preedit.corrected.push_back(typed);
    }

    // The page, counted as the response of the server counts it, and read back as the text
    // service reads it.
    const cxxime::CandidatePresentationPage& source = result.presentation;
    const std::size_t count = (std::min)(source.items.size(), cxxime::kCandidateCapacity);
    const int returned_end = source.page_offset + static_cast<int>(count);
    const int known_count = (std::max)(source.extent.known_count, returned_end);
    const int total = (std::max)(cxxime::legacy_candidate_total(source.extent, returned_end), 0);
    out->page_current = static_cast<std::uint32_t>((std::max)(source.page_index + 1, 1));
    const int server_page_size = source.page_size > 0 ? source.page_size : 9;
    const std::uint32_t page_total =
        total > 0 ? static_cast<std::uint32_t>((total + server_page_size - 1) / server_page_size)
                  : 1;
    const std::uint32_t continuation_page_total =
        cxxime::candidate_extent_may_continue(source.extent, returned_end)
            ? out->page_current + 1
            : out->page_current;
    out->page_total = (std::max)(continuation_page_total, page_total);

    cxxime::CandidatePresentationPage page;
    page.page_index = static_cast<int>(out->page_current) - 1;
    page.page_offset = (std::max)(source.page_offset, 0);
    page.page_size = count > 0 ? static_cast<int>(count) : 9;
    page.extent.known_count = (std::max)(known_count, page.page_offset + static_cast<int>(count));
    page.extent.state = source.extent.state;
    page.extent.complete = source.extent.complete;
    const int highlighted = source.highlighted >= 0 ? source.highlighted : 0;
    // Aux codes matching nothing: no candidate is chosen (Space and the digits do nothing).
    // Issue #87: next words before an arrow key have no highlight (NoHighlight; engine_response.cpp
    // makes it -1 the same way).
    const bool no_highlight = (result.preedit_presentation_flags & kNoHighlightFlag) != 0;
    page.highlighted = count > 0 && !out->aux_error && !no_highlight ? highlighted : -1;
    page.items.reserve(count);
    for (std::size_t index = 0; index < count; ++index) {
        cxxime::CandidatePresentationItem item = source.items[index];
        // A candidate of 256 bytes or more (a long custom phrase) does not fit the pipe answer
        // and fails it on Windows; the engine does not commit one either (kCandidateTextCapacity).
        if (item.text.empty() || !cxxime::candidate_text_fits(item.text) ||
            !valid_text(item.text) || !valid_text(item.hint)) {
            return false;
        }
        // A translation that is not valid text is left out; the candidate stays.
        if (!valid_text(item.gloss)) {
            item.gloss.clear();
        }
        page.items.push_back(std::move(item));
    }
    if (page.highlighted >= static_cast<int>(page.items.size())) {
        return false;
    }
    out->candidates = std::move(page);
    return true;
}

// TextService::_apply_engine_response: which keys the application does not get.
bool decide_eaten(const KeyDispatchOutput& out, bool was_composing) {
    if (out.status == cxxime::IPCStatus::ERR_INVALID_SESSION) {
        return false;
    }
    if (!out.commit_text.empty()) {
        return true;  // text went in: the host may have changed, the key must not repeat
    }
    if (out.composing) {
        return true;
    }
    if (out.predicting) {
        return out.key_handled;  // next words: only a key that closed them
    }
    if (out.status == cxxime::IPCStatus::OK ||
        out.status == cxxime::IPCStatus::ERR_STALE_CANDIDATE) {
        return was_composing || out.key_handled;
    }
    return false;
}

// TextService's caret_shift_after_commit: only after a whole commit, a step over one closing
// symbol, or back into the text just committed.
int32_t checked_caret_shift(const ProcessKeyResult& result, const std::string& commit_text) {
    if (result.composing) {
        return 0;
    }
    const int shift = result.caret_shift;
    if (shift == 1) {
        return 1;
    }
    if (shift < 0) {
        const std::size_t units = platform::utf8_to_utf16(commit_text).size();
        if (static_cast<std::size_t>(-static_cast<long long>(shift)) <= units) {
            return shift;
        }
    }
    return 0;
}

// The server sends every answer's session panel to its window (server_app.cc); here it goes with
// the answer.
KeyDispatchOutput with_expanded(SessionManager& sessions, uint32_t session_id,
                                KeyDispatchOutput out) {
    cxxime::ExpandedCandidateView view;
    if (sessions.expanded_candidate_view(session_id, &view)) {
        out.expanded = decode_expanded_view(view);
    }
    cxxime::MixedView mixed;
    if (out.composing && sessions.mixed_view(session_id, &mixed)) {
        out.mixed = decode_mixed_view(mixed);
    }
    return out;
}

bool is_key_handled_result(const ProcessKeyResult& r) {
    return r.key_handled || r.result == cxxime::ProcessResult::SWITCH_INPUT_MODE ||
           r.result == cxxime::ProcessResult::INPUT_MODE_SHORTCUT_HANDLED ||
           r.result == cxxime::ProcessResult::TOGGLE_ENGLISH_STYLE ||
           r.result == cxxime::ProcessResult::CYCLE_INPUT_STYLE;
}

std::uint64_t switch_flags(bool private_box) {
    return private_box ? cxxime::kAppLanguagePrivate : 0;
}

StatusOutput status_output(const std::pair<cxxime::IPCStatus, cxxime::ImeStatus>& answer) {
    StatusOutput out;
    out.status = answer.first;
    if (answer.first == cxxime::IPCStatus::OK) {
        out.ime_status = answer.second;
        out.ascii_mode = !answer.second.chinese_mode();
    }
    return out;
}

// SWITCH_INPUT_MODE and SET_INPUT_STYLE: with what was being typed, when it goes in (server_app.cc).
StatusOutput method_output(SessionManager& sessions, uint32_t session_id,
                           const std::pair<cxxime::IPCStatus, cxxime::ImeStatus>& answer,
                           const ProcessKeyResult& committed) {
    StatusOutput out = status_output(answer);
    if (answer.first != cxxime::IPCStatus::OK || committed.commit_text.empty()) {
        return out;
    }
    KeyDispatchOutput decoded = decode_process_key_result(committed);
    if (decoded.commit_text.empty()) {
        out.status = decoded.status;  // no valid text
        return out;
    }
    decoded.ime_status = answer.second;
    out.committed = with_expanded(sessions, session_id, std::move(decoded));
    return out;
}

} // namespace

bool utf8_prefix_to_utf16_units(const std::string& text, std::size_t bytes, std::size_t* units) {
    return prefix_units(text, bytes, units);
}

std::string normalize_commit_newlines(const std::string& text) {
    std::string out;
    out.reserve(text.size());
    for (std::size_t i = 0; i < text.size(); ++i) {
        if (text[i] == '\r' && i + 1 < text.size() && text[i + 1] == '\n') {
            continue;  // the "\n" that follows is kept
        }
        out.push_back(text[i]);
    }
    return out;
}

std::optional<cxxime::ExpandedCandidateView> decode_expanded_view(
    const cxxime::ExpandedCandidateView& view) {
    if ((!view.open && !view.allowed) || view.cells.size() != view.places.size() ||
        view.cells.size() > cxxime::kExpandedCandidateCapacity) {
        return std::nullopt;
    }
    cxxime::ExpandedCandidateView out = view;
    for (cxxime::Candidate& cell : out.cells) {
        if (cell.text.empty() || !cxxime::candidate_text_fits(cell.text) || !valid_text(cell.text)) {
            return std::nullopt;
        }
        if (!valid_text(cell.comment)) {
            cell.comment.clear();
        }
        if (!valid_text(cell.gloss)) {
            cell.gloss.clear();
        }
    }
    return out;
}

std::optional<cxxime::MixedView> decode_mixed_view(const cxxime::MixedView& view) {
    if (!view.open || !valid_text(view.text) || !valid_text(view.keys) || !valid_text(view.trouble)) return std::nullopt;
    const auto in = [](const std::string& text, const cxxime::MixedView::Span& span) {
        return span.begin <= span.end && is_offset(text, span.begin) && is_offset(text, span.end);
    };
    const auto all_in_text = [&](const std::vector<cxxime::MixedView::Span>& spans) {
        return std::all_of(spans.begin(), spans.end(),
                           [&](const cxxime::MixedView::Span& span) { return in(view.text, span); });
    };
    if ((view.caret != std::string::npos && !is_offset(view.text, view.caret)) ||
        (view.keys_caret != std::string::npos && !is_offset(view.keys, view.keys_caret)) ||
        !in(view.keys, view.focused_keys) || !in(view.text, view.focus) || !all_in_text(view.unsure) ||
        !all_in_text(view.fixed) || !all_in_text(view.changed) ||
        !std::all_of(view.groups.begin(), view.groups.end(),
                     [&](std::size_t begin) { return is_offset(view.text, begin); })) {
        return std::nullopt;
    }
    return view;
}

std::optional<std::vector<TextChange>> decode_correction_edits(const std::string& encoded,
                                                               const std::string& text) {
    std::vector<cxxime::TextEdit> edits;
    std::u16string units;
    if (!cxxime::decode_text_edits(encoded, &edits) || !platform::utf8_to_utf16_strict(text, &units)) {
        return std::nullopt;
    }
    // Where each character begins, and the end.
    std::vector<std::size_t> starts;
    for (std::size_t at = 0; at < units.size(); ++at) {
        if (units[at] < 0xDC00 || units[at] > 0xDFFF) starts.push_back(at);
    }
    starts.push_back(units.size());
    std::vector<TextChange> changes;
    for (const cxxime::TextEdit& edit : edits) {
        const std::size_t end = std::size_t{edit.start} + edit.length;
        TextChange change;
        if (end >= starts.size() || !valid_text(edit.text)) return std::nullopt;
        change.start = starts[edit.start];
        change.length = starts[end] - change.start;
        change.text = platform::utf8_to_utf16(edit.text);
        changes.push_back(std::move(change));
    }
    return changes;
}

KeyDispatchOutput decode_process_key_result(const ProcessKeyResult& result, bool key_handled,
                                            bool was_composing) {
    KeyDispatchOutput out;
    out.status = result.status;
    out.result = result.result;
    out.key_handled = key_handled;
    out.composing = result.composing;
    out.candidate_revision = result.candidate_revision;
    out.ime_status = result.ime_status;
    out.voice_request = result.voice_request;

    const auto finish = [&]() {
        // fill_process_response counts a failed answer in the experience log (when it is on).
        if (out.status == cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED) {
            cxxime::ExperienceLog::instance().record_error();
        }
        out.eaten = decide_eaten(out, was_composing);
        out.key_up_handled =
            out.status == cxxime::IPCStatus::OK && (out.key_handled || out.eaten);
        return out;
    };

    if (!result.commit_text.empty()) {
        if (!valid_text(result.commit_text) || result.commit_text.size() >= text_field_size(result)) {
            out.status = cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED;
            return finish();
        }
        out.commit_text = normalize_commit_newlines(result.commit_text);
    }
    out.caret_shift = checked_caret_shift(result, out.commit_text);
    out.predicting = result.predicting && !result.composing;
    if (!result.composing && !out.predicting) {
        return finish();
    }
    if (!decode_presentation(result, &out.presentation)) {
        out.status = cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED;
        out.presentation = DecodedPresentation();
        return finish();
    }
    out.preedit = platform::utf16_to_utf8(out.presentation.display_preedit.text);  // with the spaces of Wubi
    out.preedit_cursor_bytes = result.preedit_cursor;
    out.converted_prefix_bytes = result.converted_prefix_bytes;
    return finish();
}

KeyDispatchOutput dispatch_process_key(SessionManager& sessions, const KeyDispatchInput& input,
                                       VoiceHooks* voice) {
    // Caps Lock (tsf/src/text_service_key.cpp): the text service never lets the application have
    // this key, up or down. The key up is not sent to the engine at all.
    if (input.event.keycode == VK_CAPITAL && input.event.is_key_up) {
        const StatusOutput status = status_output(sessions.get_ime_status(input.session_id));
        KeyDispatchOutput out;
        out.status = status.status;
        out.result = cxxime::ProcessResult::ACCEPTED;
        out.ime_status = status.ime_status;
        out.eaten = true;
        out.key_up_handled = true;
        // Like every other answer, it carries the panel view, so an open panel stays drawn.
        return with_expanded(sessions, input.session_id, std::move(out));
    }
    // The key of 混输 (issue #150). The system says which key down is a repeat, so the answer does not
    // depend on a key up, which InputMethodKit does not give for such a key.
    if (!input.event.is_key_up) {
        const auto mixed = sessions.try_legacy_mixed_key(input.session_id, input.event, input.is_repeat,
                                                         switch_flags(input.private_box) | cxxime::kLegacyShortcut);
        if (mixed) {
            KeyDispatchOutput out = decode_process_key_result(*mixed, mixed->key_handled, input.was_composing);
            // Not switched: the key is the application's, whatever stays open (the text service's rule).
            out.eaten = mixed->key_handled || !out.commit_text.empty();
            if (voice) out.voice_state = voice->state(input.session_id);
            return with_expanded(sessions, input.session_id, std::move(out));
        }
    }
    // The visible candidate count (the server's PROCESS_KEY, with the presenter of this process).
    cxxime::CandidateUiContext ui;
    ui.presenter = input.candidate_panel_visible ? cxxime::CandidateUiContext::Presenter::LOCAL
                                                 : cxxime::CandidateUiContext::Presenter::NONE;
    ui.local_visible_candidate_count = input.shell_visible_count;
    const std::uint32_t visible_candidate_count = cxxime::candidate_ui_visible_count(ui, 0);

    // Normal paging takes one candidate while the window is still being drawn. Next words must not
    // take that for a page of one word (server_app.cc).
    const bool estimated_visible_count = input.candidate_panel_visible && input.shell_visible_count == 0;
    // Issue #87: the arrow keys, Tab and Space work on next words only when the shell shows them (the
    // server's page_shown = presenter != NONE).
    const ProcessKeyResult r = sessions.process_key(input.session_id, input.event,
                                                    visible_candidate_count, input.caret,
                                                    input.expand_supported,
                                                    input.candidate_panel_visible,
                                                    input.typed_may_be_logged,
                                                    estimated_visible_count,
                                                    switch_flags(input.private_box));

    const bool key_handled = is_key_handled_result(r);
    // Voice (voice_service.h): the voice key starts or stops recording; Esc while recording drops
    // it. Without hooks the request is dropped.
    std::uint32_t voice_state = cxxime::kVoiceIdle;
    if (voice) {
        if (r.voice_request == cxxime::Engine::VoiceRequest::kToggle) {
            voice->toggle(input.session_id);
        } else if (r.voice_request == cxxime::Engine::VoiceRequest::kStop) {
            voice->finish(input.session_id);
        } else if (r.voice_request == cxxime::Engine::VoiceRequest::kCancel) {
            voice->cancel(input.session_id);
        }
        voice_state = voice->state(input.session_id);
    }

    // The server answers a key the engine rejected while a composition stays open with an error
    // status, though the composition is shown as it is (server_app.cc, PROCESS_KEY). The text
    // service takes that answer like any other: composing means eaten on key down; a key up is
    // not reported handled because the status is not OK.
    KeyDispatchOutput out = decode_process_key_result(r, key_handled, input.was_composing);
    if (out.status == cxxime::IPCStatus::OK && out.result == cxxime::ProcessResult::REJECTED &&
        out.composing) {
        out.status = cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED;  // not counted: set after the fill
        out.key_up_handled = false;
    }
    out.voice_state = voice_state;
    if (input.event.keycode == VK_CAPITAL) {
        out.eaten = true;  // key down: the engine sees it (the lock state), the application does not
    }
    return with_expanded(sessions, input.session_id, std::move(out));
}

std::string application_key(const std::string& bundle_identifier) {
    if (bundle_identifier.empty()) return {};
    // Launch Services does not tell capitals apart in an identifier.
    std::string name = bundle_identifier;
    for (char& c : name) {
        if (c >= 'A' && c <= 'Z') c = static_cast<char>(c - 'A' + 'a');
    }
    return platform::sha256_hex("bundle:" + name);
}

void bind_application(SessionManager& sessions, uint32_t session_id, const std::string& app_key) {
    if (session_id && sessions.app_memory_enabled()) sessions.bind_application(session_id, app_key);
}

SessionStart start_session(SessionManager& sessions, uint64_t client_capabilities,
                           const std::string& app_key) {
    SessionStart start;
    start.session_id = sessions.create_session(
        client_capabilities | cxxime::kClientCapabilityMixedShortcut, app_key);
    if (start.session_id == 0) {
        start.status = cxxime::IPCStatus::ERR_ENGINE_NOT_INITIALIZED;
        return start;
    }
    start.status = cxxime::IPCStatus::OK;
    start.candidate_revision =
        (client_capabilities & cxxime::kClientCapabilitySegmentedSelection) != 0 ? 1 : 0;
    return start;
}

void end_session(SessionManager& sessions, uint32_t session_id, VoiceHooks* voice) {
    if (voice) {
        voice->session_ended(session_id);
    }
    sessions.destroy_session(session_id);
}

KeyDispatchOutput dispatch_select_candidate(SessionManager& sessions, uint32_t session_id,
                                            int index, uint64_t candidate_revision) {
    return with_expanded(sessions, session_id,
                         decode_process_key_result(
                             sessions.select_candidate(session_id, index, candidate_revision)));
}

KeyDispatchOutput dispatch_select_global_candidate(SessionManager& sessions, uint32_t session_id,
                                                   int global_index, uint64_t candidate_revision) {
    return with_expanded(sessions, session_id,
                         decode_process_key_result(sessions.select_candidate(
                             session_id, global_index, candidate_revision, /*global=*/true)));
}

KeyDispatchOutput dispatch_expanded_panel(SessionManager& sessions, uint32_t session_id,
                                          cxxime::ExpandedPanelAction action,
                                          bool candidate_panel_visible,
                                          uint32_t shell_visible_count, bool expand_supported) {
    // The window's count when it shows this composition, else 0 (server_app.cc EXPANDED_PANEL).
    const std::uint32_t visible_count =
        candidate_panel_visible
            ? (std::min)(shell_visible_count, static_cast<std::uint32_t>(cxxime::kCandidateCapacity))
            : 0;
    return with_expanded(sessions, session_id,
                         decode_process_key_result(sessions.expanded_panel_action(
                             session_id, action, visible_count, expand_supported)));
}

KeyDispatchOutput dispatch_commit_composition(SessionManager& sessions, uint32_t session_id) {
    return with_expanded(sessions, session_id,
                         decode_process_key_result(sessions.commit_composition(session_id)));
}

KeyDispatchOutput dispatch_clear_composition(SessionManager& sessions, uint32_t session_id) {
    return with_expanded(sessions, session_id,
                         decode_process_key_result(sessions.clear_composition(session_id)));
}

KeyDispatchOutput dispatch_focus_in(SessionManager& sessions, uint32_t session_id,
                                    VoiceHooks* voice) {
    if (voice) {
        voice->focus_in(session_id);
    }
    return with_expanded(sessions, session_id,
                         decode_process_key_result(sessions.focus_in(session_id)));
}

KeyDispatchOutput dispatch_focus_out(SessionManager& sessions, uint32_t session_id,
                                     VoiceHooks* voice) {
    if (voice) {
        voice->focus_out(session_id);
    }
    return with_expanded(sessions, session_id,
                         decode_process_key_result(sessions.focus_out(session_id)));
}

KeyDispatchOutput dispatch_refresh_candidates(SessionManager& sessions, uint32_t session_id) {
    return with_expanded(sessions, session_id,
                         decode_process_key_result(sessions.refresh_candidates(session_id)));
}

KeyDispatchOutput dispatch_set_chinese_mode(SessionManager& sessions, uint32_t session_id,
                                            bool chinese_mode) {
    return with_expanded(sessions, session_id,
                         decode_process_key_result(sessions.set_chinese_mode(session_id, chinese_mode)));
}

KeyDispatchOutput dispatch_set_language(SessionManager& sessions, uint32_t session_id,
                                        cxxime::LanguageCommand language, bool private_box) {
    const ProcessKeyResult r = sessions.set_language(session_id, language, switch_flags(private_box));
    return with_expanded(sessions, session_id, decode_process_key_result(r, r.key_handled, false));
}

cxxime::IPCStatus dispatch_set_text_after_caret(SessionManager& sessions, uint32_t session_id,
                                                const std::string& text) {
    return sessions.set_text_after_caret(session_id, text) ? cxxime::IPCStatus::OK
                                                           : cxxime::IPCStatus::ERR_INVALID_SESSION;
}

StatusOutput dispatch_get_status(SessionManager& sessions, uint32_t session_id) {
    return status_output(sessions.get_ime_status(session_id));
}

StatusOutput dispatch_toggle_chinese(SessionManager& sessions, uint32_t session_id, bool private_box) {
    return status_output(sessions.toggle_chinese(session_id, switch_flags(private_box)));
}

StatusOutput dispatch_toggle_shape(SessionManager& sessions, uint32_t session_id, bool private_box) {
    return status_output(sessions.toggle_shape(session_id, switch_flags(private_box)));
}

StatusOutput dispatch_toggle_punct(SessionManager& sessions, uint32_t session_id, bool private_box) {
    return status_output(sessions.toggle_punct(session_id, switch_flags(private_box)));
}

StatusOutput dispatch_switch_input_mode(SessionManager& sessions, uint32_t session_id,
                                        cxxime::InputMode mode, bool private_box) {
    ProcessKeyResult committed;
    const auto answer = sessions.switch_input_mode(session_id, mode, &committed,
                                                   switch_flags(private_box));
    return method_output(sessions, session_id, answer, committed);
}

StatusOutput dispatch_set_input_style(SessionManager& sessions, uint32_t session_id,
                                      uint32_t bits, bool private_box) {
    const std::uint64_t flags = switch_flags(private_box);
    // server_app.cc SET_INPUT_STYLE, in its order. Bit 1 with bit 0 is English word completion;
    // without bit 0 it was the initials style, which Windows 1.8.3 removed (#79): full pinyin.
    const uint32_t table = bits >> 8;
    if ((bits & 32u) != 0 && table >= cxxime::kStatusTableCount) {
        StatusOutput out;  // a table this build does not know
        out.status = cxxime::IPCStatus::ERR_UNKNOWN_COMMAND;
        return out;
    }
    if ((bits & 1u) != 0) {
        return status_output(sessions.set_english_style(session_id, (bits & 2u) != 0, flags));
    }
    ProcessKeyResult committed;
    const auto answer =
        (bits & 32u) != 0
            ? sessions.set_traditional_method(session_id, cxxime::kStatusTableMethods[table], &committed, flags)
        : (bits & 8u) != 0  ? sessions.set_traditional_method(session_id, "zhuyin", &committed, flags)
        : (bits & 16u) != 0 ? sessions.set_traditional_method(session_id, "jyutping", &committed, flags)
                            : sessions.set_pinyin_style(session_id,
                                                        (bits & 4u) != 0 ? cxxime::PinyinStyle::kShuangpin
                                                                         : cxxime::PinyinStyle::kFull,
                                                        &committed, flags);
    return method_output(sessions, session_id, answer, committed);
}

StatusOutput dispatch_sync_caps_lock(SessionManager& sessions, uint32_t session_id,
                                     bool caps_lock) {
    return status_output(sessions.sync_caps_lock(session_id, caps_lock));
}

void dispatch_note_shortcut(SessionManager& sessions, uint32_t session_id) {
    sessions.note_shortcut(session_id);
}

cxxime::IPCStatus dispatch_set_input_target(SessionManager& sessions, uint32_t session_id,
                                            const std::string& app,
                                            const std::string& window_title) {
    return sessions.set_input_target(session_id, app, window_title)
               ? cxxime::IPCStatus::OK
               : cxxime::IPCStatus::ERR_INVALID_SESSION;
}

cxxime::IPCStatus dispatch_set_context(SessionManager& sessions, uint32_t session_id,
                                       const std::string& text, uint32_t flags) {
    return sessions.set_context(session_id, text, flags) ? cxxime::IPCStatus::OK
                                                         : cxxime::IPCStatus::ERR_INVALID_SESSION;
}

} // namespace mac
} // namespace zhiyi
