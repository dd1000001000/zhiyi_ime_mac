// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// 改错 between CorrectionService (server/src/correction_service.h) and the shell: CorrectionWindow is
// its CorrectionUi, which turns every view into immutable values and queues them to the main queue
// for the shell's ZYBCorrectionPanel. The service calls it from any thread with its lock held, so
// nothing here waits. wchar_t is a code point here, so the service's offsets are code points; the
// shell's are UTF-16 units.
#import "ZYBInternal.h"

#include <algorithm>
#include <cmath>
#include <utility>

#include <zhiyi/unicode.h>

#include "correction_layout.h"
#include "correction_panel_text.h"

static_assert(static_cast<int>(ZYBCorrectionNoticeBusy) == static_cast<int>(CorrectionView::Notice::kBusy) &&
                  static_cast<int>(ZYBCorrectionNoticeSomeFailed) ==
                      static_cast<int>(CorrectionView::Notice::kSomeFailed) &&
                  static_cast<int>(ZYBCorrectionNoticeLost) == static_cast<int>(CorrectionView::Notice::kLost) &&
                  static_cast<int>(ZYBCorrectionNoticeNotWritten) ==
                      static_cast<int>(CorrectionView::Notice::kNotWritten),
              "ZYBCorrectionNotice follows CorrectionView::Notice");
static_assert(static_cast<int>(ZYBCorrectionRunGrey) == static_cast<int>(CorrectionRun::Kind::kGrey) &&
                  static_cast<int>(ZYBCorrectionRunNumberOff) == static_cast<int>(CorrectionRun::Kind::kNumberOff) &&
                  static_cast<int>(ZYBCorrectionRunAdded) == static_cast<int>(CorrectionRun::Kind::kAdded),
              "ZYBCorrectionRunKind follows CorrectionRun::Kind");

namespace {

NSString* ns_from_wide(const std::wstring& text) {
    return zyb::ns_from_utf16(zhiyi::platform::wide_to_utf16(text));
}

}  // namespace

@implementation ZYBTextEdit
- (instancetype)initWithRange:(NSRange)range text:(NSString*)text {
    self = [super init];
    if (self) {
        _range = range;
        _text = [text copy];
    }
    return self;
}
@end

@implementation ZYBCorrectionPlace
- (instancetype)initWithRect:(NSRect)rect windowLevel:(NSInteger)level {
    self = [super init];
    if (self) {
        _textRect = rect;
        _windowLevel = level;
    }
    return self;
}
@end

@implementation ZYBCorrectionRun
- (instancetype)initWithRange:(NSRange)range kind:(ZYBCorrectionRunKind)kind change:(NSInteger)change {
    self = [super init];
    if (self) {
        _range = range;
        _kind = kind;
        _change = change;
    }
    return self;
}
@end

@implementation ZYBCorrectionLabels
- (instancetype)initWithText:(const CorrectionPanelText&)text language:(const std::string&)language {
    self = [super init];
    if (self) {
        _apply = ns_from_wide(text.apply);
        _cancel = ns_from_wide(text.cancel);
        _buttonCopy = ns_from_wide(text.copy);
        _skipOne = ns_from_wide(text.skip_one);
        _skipThis = ns_from_wide(text.skip_this);
        _restoreThis = ns_from_wide(text.restore_this);
        _select = ns_from_wide(text.select);
        _space = ns_from_wide(text.space);
        _language = zyb::ns_from_utf8(language);
    }
    return self;
}
@end

@implementation ZYBCorrectionView
- (instancetype)initWithView:(const CorrectionView&)view
                    language:(const std::string&)language
              messageSeconds:(NSTimeInterval)seconds {
    self = [super init];
    if (self) {
        const CorrectionText shown = correction_text(view);
        _shownText = ns_from_wide(shown.text);
        const std::vector<std::size_t> units = zyb::utf16_offsets(shown.text);
        NSMutableArray<ZYBCorrectionRun*>* runs = [NSMutableArray arrayWithCapacity:shown.runs.size()];
        for (const CorrectionRun& run : shown.runs) {
            const std::size_t from = units[run.start], to = units[run.start + run.length];
            [runs addObject:[[ZYBCorrectionRun alloc] initWithRange:NSMakeRange(from, to - from)
                                                               kind:static_cast<ZYBCorrectionRunKind>(run.kind)
                                                             change:run.change]];
        }
        _runs = [runs copy];
        NSMutableArray<NSNumber*>* on = [NSMutableArray arrayWithCapacity:view.changes.size()];
        for (const CorrectionView::Change& change : view.changes) [on addObject:@(change.on)];
        _changesOn = [on copy];
        _current = view.current;
        _revealCurrent = view.reveal;
        _notice = static_cast<ZYBCorrectionNotice>(view.notice);
        const CorrectionPanelText& words = correction_panel_text(language);
        _noticeText = view.notice == CorrectionView::Notice::kNone
                          ? @""
                          : ns_from_wide(correction_notice(words, view.notice, view.count));
        _canApply = view.can_apply;
        _canCopy = view.can_copy;
        _correctedText = ns_from_wide(corrected_text(view));
        _messageSeconds = seconds;
        _labels = [[ZYBCorrectionLabels alloc] initWithText:words language:language];
    }
    return self;
}
@end

namespace zyb {

std::vector<std::size_t> utf16_offsets(const std::wstring& text) {
    std::vector<std::size_t> units(text.size() + 1, 0);
    for (std::size_t i = 0; i < text.size(); ++i) {
        units[i + 1] = units[i] + (static_cast<std::uint32_t>(text[i]) > 0xFFFF ? 2 : 1);
    }
    return units;
}

cxxime::CorrectionStart correction_start(cxxime::CorrectionRead read, NSString* text, NSString* before,
                                         NSRect rect, NSInteger level) {
    cxxime::CorrectionStart start;
    start.read = read;
    if (read == cxxime::CorrectionRead::kText) {
        // Half a character in the program's text: the edits could not be placed.
        NSData* bytes = [text dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
        if (bytes) {
            start.text.assign(static_cast<const char*>(bytes.bytes), bytes.length);
            start.before = utf8_from_ns(before);
        } else {
            start.read = cxxime::CorrectionRead::kUnreadable;
        }
    }
    const auto whole = [](CGFloat value) {
        return static_cast<std::int32_t>(std::clamp<CGFloat>(value, INT32_MIN / 2, INT32_MAX / 2));
    };
    if (!NSIsEmptyRect(rect) || rect.origin.x != 0 || rect.origin.y != 0) {
        start.left = whole(std::floor(NSMinX(rect)));
        start.right = whole(std::ceil(NSMaxX(rect)));
        start.bottom = whole(std::floor(NSMinY(rect)));
        start.top = whole(std::ceil(NSMaxY(rect)));
    }
    start.window = static_cast<std::uint64_t>(static_cast<std::int64_t>(level));
    return start;
}

std::string ui_table_code(const std::string& ui_language) {
    std::string code = ui_language;
    if (code.rfind("zh", 0) != 0 && code.rfind("en", 0) != 0) {
        code = utf8_from_ns([NSLocale preferredLanguages].firstObject ?: @"");
    }
    if (code != "zh" && code.rfind("zh-", 0) != 0) return "en-US";
    for (const char* traditional : {"zh-TW", "zh-HK", "zh-MO", "zh-Hant"}) {
        if (code.rfind(traditional, 0) == 0) return "zh-TW";
    }
    return "zh-CN";
}

NSArray<ZYBTextEdit*>* text_edits(const std::string& encoded, const std::string& text) {
    const auto changes = zhiyi::mac::decode_correction_edits(encoded, text);
    if (!changes) return @[];
    NSMutableArray<ZYBTextEdit*>* result = [NSMutableArray arrayWithCapacity:changes->size()];
    for (const zhiyi::mac::TextChange& change : *changes) {
        [result addObject:[[ZYBTextEdit alloc] initWithRange:NSMakeRange(change.start, change.length)
                                                        text:ns_from_utf16(change.text)]];
    }
    return result;
}

// What the service owns: it goes with the service, the window behind it with the last block queued.
class CorrectionWindow::Ui : public CorrectionUi {
public:
    explicit Ui(std::shared_ptr<CorrectionWindow> window) : window_(std::move(window)) {}
    bool start(Events events) override {
        std::lock_guard<std::mutex> lock(window_->mutex_);
        window_->events_ = std::make_shared<Events>(std::move(events));
        return true;
    }
    void stop() override {
        std::lock_guard<std::mutex> lock(window_->mutex_);
        window_->events_.reset();
    }
    void update_config(const std::shared_ptr<const cxxime::Config>& config) override {
        std::lock_guard<std::mutex> lock(window_->mutex_);
        window_->config_ = config;
    }
    void open(const cxxime::CorrectionStart& place) override {
        const bool known = place.left != 0 || place.top != 0 || place.right != 0 || place.bottom != 0;
        const NSRect rect = known ? NSMakeRect(place.left, place.bottom, place.right - place.left,
                                               place.top - place.bottom)
                                  : NSZeroRect;
        ZYBCorrectionPlace* where =
            [[ZYBCorrectionPlace alloc] initWithRect:rect
                                         windowLevel:static_cast<NSInteger>(static_cast<std::int64_t>(place.window))];
        const std::uint64_t number = ++window_->opened_;
        window_->visible_ = true;
        const std::shared_ptr<CorrectionWindow> window = window_;
        dispatch_async(dispatch_get_main_queue(), ^{
          window->delivered_ = number;
          if (window->opened_ != number) return;
          window->shown_on_ = window->panel_();
          [window->shown_on_ openCorrectionAt:where];
        });
    }
    void show(const CorrectionView& view) override {
        std::shared_ptr<const cxxime::Config> config;
        {
            std::lock_guard<std::mutex> lock(window_->mutex_);
            config = window_->config_;
        }
        ZYBCorrectionView* shown = [[ZYBCorrectionView alloc]
              initWithView:view
                  language:ui_table_code(config ? config->ui_language : std::string("auto"))
            messageSeconds:config ? config->uni.correct.message_ms / 1000.0 : 3.0];
        const std::uint64_t number = window_->opened_;
        const std::shared_ptr<CorrectionWindow> window = window_;
        dispatch_async(dispatch_get_main_queue(), ^{
          if (window->opened_ == number && window->visible_) [window->shown_on_ showCorrection:shown];
        });
    }
    void hide() override {
        if (!window_->visible_.exchange(false)) return;
        const std::shared_ptr<CorrectionWindow> window = window_;
        dispatch_async(dispatch_get_main_queue(), ^{
          [window->shown_on_ hideCorrection];
        });
    }

private:
    std::shared_ptr<CorrectionWindow> window_;
};

CorrectionWindow::CorrectionWindow(std::function<id<ZYBCorrectionPanel>()> panel) : panel_(std::move(panel)) {}

std::unique_ptr<CorrectionUi> CorrectionWindow::make_ui() { return std::make_unique<Ui>(shared_from_this()); }

// The events of a window that shows the text of now; one from a text before it is late.
std::shared_ptr<CorrectionUi::Events> CorrectionWindow::events() {
    if (!visible_ || delivered_ != opened_) return nullptr;
    std::lock_guard<std::mutex> lock(mutex_);
    return events_;
}

void CorrectionWindow::toggled(std::size_t change) {
    if (const auto to = events()) to->toggled(change);
}
void CorrectionWindow::apply() {
    if (const auto to = events()) to->apply();
}
void CorrectionWindow::closed() {
    if (const auto to = events()) to->closed();
}

// ---- Core ----

void Core::start_correction(const StartParams& params, const std::shared_ptr<const cxxime::Config>& config) {
    CorrectionModel model = params.correction_model_for_testing ? *params.correction_model_for_testing
                                                                : CorrectionModel::of_server();
    if (!model.add_notes) {
        model.add_notes = [this](const std::string& piece, cxxime::uni::Prompt* prompt) {
            mgr_.add_notes_for_text(piece, prompt);
        };
    }
    if (!model.add_words) {
        model.add_words = [this](const std::string& piece, cxxime::uni::Prompt* prompt) {
            mgr_.add_words_for_text(piece, prompt);
        };
    }
    auto panel = correction_panel;
    correction_window_ = std::make_shared<CorrectionWindow>(
        [panel]() -> id<ZYBCorrectionPanel> { return panel ? panel() : nil; });
    correction_ = std::make_unique<CorrectionService>(correction_window_->make_ui(), std::move(model));
    CorrectionService::Sessions sessions;
    sessions.describe = [this](std::uint32_t id, bool* may_use_model, bool* traditional, std::string* after) {
        return mgr_.correction_session(id, may_use_model, traditional, after);
    };
    sessions.user_word = [this](const std::string& text) { return mgr_.is_user_word(text); };
    sessions.apply = [this](std::uint32_t id) {
        if (on_correction_apply) on_correction_apply(id);
    };
    correction_->start(std::move(sessions), config);
}

void Core::begin_correction(std::uint32_t session_id, const cxxime::CorrectionStart& start) {
    // Without a window the keys would be taken by something nobody sees.
    if (!running() || !correction_ || !correction_panel || !correction_panel()) return;
    correction_session_ = session_id;
    correction_->begin(session_id, start);
}

bool Core::correction_open(std::uint32_t session_id) const {
    return running() && correction_window_ && correction_session_ == session_id && correction_window_->visible();
}

}  // namespace zyb
