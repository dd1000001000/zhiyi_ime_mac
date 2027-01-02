// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The immutable value classes of ZhiyiBridge.h and the conversions into them from what
// mac/core/process_key_dispatch.h answers. Every string is copied; every preedit offset arrives
// here already in UTF-16 units (mac/core does the conversion and the checks).
#import "ZYBInternal.h"

#include <algorithm>
#include <vector>

#include <cxxime/ime_menu.h>

NSErrorDomain const ZYBErrorDomain = @"ZhiyiBridgeErrorDomain";
NSErrorUserInfoKey const ZYBStartStepErrorKey = @"ZYBStartStep";
NSErrorUserInfoKey const ZYBStartPathsErrorKey = @"ZYBStartPaths";
NSString* const ZYBInputStateChangedSuffix = @".inputStateChanged";
const NSUInteger ZYBTableCount = cxxime::kStatusTableCount;
const NSUInteger ZYBTableImported = cxxime::kStatusImportedTable;

NSUInteger ZYBMenuCommandTableNumber(ZYBMenuCommand command) {
    return cxxime::ime_menu_table_number(static_cast<cxxime::ImeMenuCommand>(command));
}

static_assert(static_cast<int>(ZYBMixedHintCorrecting) == static_cast<int>(cxxime::MixedView::Hint::kCorrecting) &&
                  static_cast<int>(ZYBMixedNoticeNotUsed) == static_cast<int>(cxxime::MixedView::Notice::kNotUsed) &&
                  static_cast<int>(ZYBMixedNoticeStarting) == static_cast<int>(cxxime::MixedView::Notice::kStarting),
              "ZYBMixedHint and ZYBMixedNotice follow mixed_view.h");

namespace {

// The UTF-16 offset of each byte of a valid UTF-8 text; -1 beyond its end (std::string::npos).
class TextOffsets {
public:
    explicit TextOffsets(const std::string& text) : units_(text.size() + 1, 0) {
        NSInteger units = 0;
        for (std::size_t i = 0; i < text.size(); ++i) {
            units_[i] = units;
            const auto byte = static_cast<unsigned char>(text[i]);
            if ((byte & 0xC0) != 0x80) units += byte >= 0xF0 ? 2 : 1;
        }
        units_[text.size()] = units;
    }
    NSInteger units(std::size_t bytes) const { return bytes < units_.size() ? units_[bytes] : -1; }
    NSRange range(const cxxime::MixedView::Span& span) const {
        return NSMakeRange(units(span.begin), units(span.end) - units(span.begin));
    }

private:
    std::vector<NSInteger> units_;
};

}  // namespace

// ---------------------------------------------------------------------------------------------
// The value classes
// ---------------------------------------------------------------------------------------------

@implementation ZYBImeStatus {
    cxxime::ImeStatus _status;
}

- (instancetype)initWithEngineStatus:(const cxxime::ImeStatus&)status {
    self = [super init];
    if (self) {
        _status = status;
        _chineseMode = status.chinese_mode();
        _capsLock = status.caps_lock();
        _fullShape = status.full_shape();
        _chinesePunct = status.chinese_punct();
        _englishWords = status.english_words();
        _inputMode = static_cast<ZYBInputMode>(status.input_mode);
        _pinyinStyle = static_cast<ZYBPinyinStyle>(status.pinyin_style());
        _shuangpinScheme = status.shuangpin_scheme();
        _traditional = status.traditional();
        _zhuyin = status.zhuyin();
        _jyutping = status.jyutping();
        _table = status.table();
        _mixedTyping = status.mixed_typing();
        _mixedEnglish = status.mixed_english();
        _mixedReady = status.mixed_ready();
        _revision = status.revision;
        _rawFlags = status.flags;
    }
    return self;
}

- (cxxime::ImeStatus)engineStatus {
    return _status;
}

@end

@implementation ZYBCandidate

- (instancetype)initWithItem:(const cxxime::CandidatePresentationItem&)item {
    self = [super init];
    if (self) {
        _text = zyb::ns_from_utf8(item.text);
        _comment = zyb::ns_from_utf8(item.hint);
        _recommended = item.recommended;
        _learned = item.learned;
        _gloss = zyb::ns_from_utf8(item.gloss);
    }
    return self;
}

- (instancetype)initWithCandidate:(const cxxime::Candidate&)candidate {
    self = [super init];
    if (self) {
        _text = zyb::ns_from_utf8(candidate.text);
        _comment = zyb::ns_from_utf8(candidate.comment);
        _recommended = candidate.recommended;
        _learned = candidate.learned;
        _gloss = zyb::ns_from_utf8(candidate.gloss);
    }
    return self;
}

@end

@implementation ZYBCandidatePage

- (instancetype)initWithPresentation:(const zhiyi::mac::DecodedPresentation&)presentation {
    self = [super init];
    if (self) {
        const cxxime::CandidatePresentationPage& page = presentation.candidates;
        NSMutableArray<ZYBCandidate*>* items =
            [NSMutableArray arrayWithCapacity:page.items.size()];
        for (const cxxime::CandidatePresentationItem& item : page.items) {
            [items addObject:[[ZYBCandidate alloc] initWithItem:item]];
        }
        _items = [items copy];
        _highlighted = page.items.empty() ? -1 : page.highlighted;
        _pageOffset = page.page_offset;
        _extentKnownCount = page.extent.known_count;
        _extentState = static_cast<ZYBCandidateExtentState>(page.extent.state);
        _extentComplete = page.extent.complete;
        _pageCurrent = std::max<std::uint32_t>(presentation.page_current, 1);
        _pageTotal = std::max<std::uint32_t>(presentation.page_total, 1);
        _letterLabels = presentation.letter_labels;
    }
    return self;
}

@end

@implementation ZYBPreedit

- (instancetype)initWithPreedit:(const zhiyi::mac::PreeditText&)preedit {
    self = [super init];
    if (self) {
        _text = zyb::ns_from_utf16(preedit.text);
        _cursor = preedit.cursor;
        _convertedPrefix = preedit.converted_prefix;
        _focusedStart = preedit.focused_start;
        _focusedEnd = preedit.focused_end;
        _auxSuffix = preedit.aux_suffix;
        NSMutableArray<NSValue*>* corrected = [NSMutableArray arrayWithCapacity:preedit.corrected.size()];
        for (const cxxime::KeyRange& range : preedit.corrected) {
            [corrected addObject:[NSValue valueWithRange:NSMakeRange(range.begin, range.end - range.begin)]];
        }
        _correctedRanges = [corrected copy];
        _correctedStart = preedit.corrected.empty() ? 0 : preedit.corrected.front().begin;
        _correctedEnd = preedit.corrected.empty() ? 0 : preedit.corrected.front().end;
    }
    return self;
}

@end

@implementation ZYBExpandedCell

- (instancetype)initWithCandidate:(const cxxime::Candidate&)candidate
                            place:(const cxxime::ExpandedCellPlace&)place {
    self = [super init];
    if (self) {
        _candidate = [[ZYBCandidate alloc] initWithCandidate:candidate];
        _row = place.row;
        _column = place.column;
        _span = place.span;
    }
    return self;
}

@end

@implementation ZYBExpandedPanel

- (instancetype)initWithView:(const cxxime::ExpandedCandidateView&)view {
    self = [super init];
    if (self) {
        _revision = view.revision;
        _candidateRevision = view.candidate_revision;
        _allowed = view.allowed;
        _expandable = view.expandable;
        _open = view.open;
        _columns = view.columns;
        _row0Offset = view.row0_offset;
        _row0Count = view.row0_count;
        _gridOffset = view.grid_offset;
        _highlighted = view.highlighted;
        _firstIndex = view.first_index;
        _scrollRow = view.scroll_row;
        _knownRows = view.known_rows;
        _hasMore = view.has_more;
        _highlightRow = cxxime::expanded_view_highlight_row(view);
        // mac/core checked that cells and places agree (decode_expanded_view).
        const std::size_t count = std::min(view.cells.size(), view.places.size());
        NSMutableArray<ZYBExpandedCell*>* cells = [NSMutableArray arrayWithCapacity:count];
        for (std::size_t i = 0; i < count; ++i) {
            [cells addObject:[[ZYBExpandedCell alloc] initWithCandidate:view.cells[i]
                                                                  place:view.places[i]]];
        }
        _cells = [cells copy];
    }
    return self;
}

@end

@implementation ZYBMixedView

- (instancetype)initWithView:(const cxxime::MixedView&)view {
    self = [super init];
    if (self) {
        const TextOffsets keys(view.keys), text(view.text);
        const auto ranges = [&text](const std::vector<cxxime::MixedView::Span>& spans) {
            NSMutableArray<NSValue*>* values = [NSMutableArray arrayWithCapacity:spans.size()];
            for (const cxxime::MixedView::Span& span : spans) [values addObject:[NSValue valueWithRange:text.range(span)]];
            return [values copy];
        };
        _candidateRevision = view.candidate_revision;
        _keys = zyb::ns_from_utf8(view.keys);
        _focusedKeys = keys.range(view.focused_keys);
        _keysCaret = keys.units(view.keys_caret);
        _text = zyb::ns_from_utf8(view.text);
        _caret = text.units(view.caret);
        _focus = text.range(view.focus);
        NSMutableArray<NSNumber*>* groups = [NSMutableArray arrayWithCapacity:view.groups.size()];
        for (const std::size_t begin : view.groups) [groups addObject:@(text.units(begin))];
        _groups = [groups copy];
        _unsure = ranges(view.unsure);
        _fixed = ranges(view.fixed);
        _changed = ranges(view.changed);
        _hint = static_cast<ZYBMixedHint>(view.hint);
        _notice = static_cast<ZYBMixedNotice>(view.notice);
        _trouble = zyb::ns_from_utf8(view.trouble);
    }
    return self;
}

@end

@implementation ZYBKeyResult

- (instancetype)initWithOutput:(const zhiyi::mac::KeyDispatchOutput&)output {
    self = [super init];
    if (self) {
        _status = zyb::zyb_status(output.status);
        _result = static_cast<ZYBProcessResult>(output.result);
        _eaten = output.eaten;
        _keyHandled = output.key_handled;
        _keyUpHandled = output.key_up_handled;
        _commitText = zyb::ns_from_utf8(output.commit_text);
        _composing = output.composing;
        _predicting = output.predicting;
        _displayPreedit = [[ZYBPreedit alloc] initWithPreedit:output.presentation.display_preedit];
        _logicalPreedit = [[ZYBPreedit alloc] initWithPreedit:output.presentation.logical_preedit];
        _hasSyllableBoundaries = output.presentation.has_syllable_boundaries;
        _auxError = output.presentation.aux_error;
        _compositionOnly = output.presentation.composition_only;
        _sentence = output.presentation.sentence;
        _page = [[ZYBCandidatePage alloc] initWithPresentation:output.presentation];
        _candidateRevision = output.candidate_revision;
        _imeStatus = zyb::ime_status_from(output.ime_status);
        _voiceState = static_cast<ZYBVoiceState>(output.voice_state);
        _caretShift = output.caret_shift;
        _expandedPanel = output.expanded ? [[ZYBExpandedPanel alloc] initWithView:*output.expanded]
                                         : nil;
        _mixedView = output.mixed ? [[ZYBMixedView alloc] initWithView:*output.mixed] : nil;
    }
    return self;
}

@end

@implementation ZYBStatusResult

- (instancetype)initWithOutput:(const zhiyi::mac::StatusOutput&)output {
    self = [super init];
    if (self) {
        _status = zyb::zyb_status(output.status);
        _imeStatus = zyb::ime_status_from(output.ime_status);
        _committed = output.committed ? zyb::key_result_from(*output.committed) : nil;
    }
    return self;
}

@end

@implementation ZYBMenuItem

- (instancetype)initWithCommand:(ZYBMenuCommand)command
                          title:(NSString*)title
                        checked:(BOOL)checked
                    startsGroup:(BOOL)startsGroup
                 isStateCommand:(BOOL)isStateCommand {
    self = [super init];
    if (self) {
        _command = command;
        _title = [title copy];
        _checked = checked;
        _startsGroup = startsGroup;
        _isStateCommand = isStateCommand;
    }
    return self;
}

@end

// ---------------------------------------------------------------------------------------------
// Conversions
// ---------------------------------------------------------------------------------------------

namespace zyb {

NSString* ns_from_utf8(const std::string& text) {
    if (text.empty()) return @"";
    NSString* converted = [[NSString alloc] initWithBytes:text.data()
                                                   length:text.size()
                                                 encoding:NSUTF8StringEncoding];
    return converted ?: @"";
}

NSString* ns_from_utf16(const std::u16string& text) {
    if (text.empty()) return @"";
    return [NSString stringWithCharacters:reinterpret_cast<const unichar*>(text.data())
                                   length:text.size()];
}

std::string utf8_from_ns(NSString* text) {
    if (text.length == 0) return {};
    // A string with an unpaired surrogate has no strict UTF-8: replace it, never fail.
    NSData* data = [text dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES];
    if (!data) return {};
    return std::string(static_cast<const char*>(data.bytes), data.length);
}

ZYBStatus zyb_status(cxxime::IPCStatus status) {
    switch (status) {
    case cxxime::IPCStatus::OK:
        return ZYBStatusOK;
    case cxxime::IPCStatus::ERR_INVALID_SESSION:
        return ZYBStatusInvalidSession;
    case cxxime::IPCStatus::ERR_ENGINE_NOT_INITIALIZED:
        return ZYBStatusEngineNotInitialized;
    case cxxime::IPCStatus::ERR_STALE_CANDIDATE:
        return ZYBStatusStaleCandidate;
    case cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED:
    case cxxime::IPCStatus::ERR_UNKNOWN_COMMAND:
    default:
        return ZYBStatusProcessFailed;
    }
}

ZYBImeStatus* ime_status_from(const cxxime::ImeStatus& status) {
    return [[ZYBImeStatus alloc] initWithEngineStatus:status];
}

cxxime::ImeStatus engine_status_from(ZYBImeStatus* status) {
    return status ? [status engineStatus] : cxxime::ImeStatus();
}

ZYBKeyResult* key_result_from(const zhiyi::mac::KeyDispatchOutput& output) {
    return [[ZYBKeyResult alloc] initWithOutput:output];
}

ZYBStatusResult* status_result_from(const zhiyi::mac::StatusOutput& output) {
    return [[ZYBStatusResult alloc] initWithOutput:output];
}

ZYBKeyResult* failed_key_result(ZYBStatus status) {
    zhiyi::mac::KeyDispatchOutput output;  // empty: not composing, eaten NO
    switch (status) {
    case ZYBStatusInvalidSession:
        output.status = cxxime::IPCStatus::ERR_INVALID_SESSION;
        break;
    case ZYBStatusEngineNotInitialized:
        output.status = cxxime::IPCStatus::ERR_ENGINE_NOT_INITIALIZED;
        break;
    case ZYBStatusStaleCandidate:
        output.status = cxxime::IPCStatus::ERR_STALE_CANDIDATE;
        break;
    case ZYBStatusOK:
    case ZYBStatusProcessFailed:
    default:
        output.status = cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED;
        break;
    }
    output.eaten = false;
    return key_result_from(output);
}

ZYBStatusResult* failed_status_result(ZYBStatus status) {
    zhiyi::mac::StatusOutput output;
    output.status = status == ZYBStatusInvalidSession
                        ? cxxime::IPCStatus::ERR_INVALID_SESSION
                        : status == ZYBStatusEngineNotInitialized
                              ? cxxime::IPCStatus::ERR_ENGINE_NOT_INITIALIZED
                              : cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED;
    return status_result_from(output);
}

}  // namespace zyb
