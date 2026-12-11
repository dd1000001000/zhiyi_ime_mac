// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The model plugins as the settings program sees them (kPluginRequest, server/src/plugin_admin.h):
// what the admin needs of this process: the settings and their writer, the Trash, and a question put
// on screen by the input method itself (ZYBService.pluginQuestionHandler).
#import "ZYBInternal.h"

#include <utility>

#include <zhiyi/plugin.h>

namespace zyb {

namespace {

bool move_to_trash(const std::string& path) {
    @autoreleasepool {
        NSString* text = ns_from_utf8(path);
        if (text.length == 0) return false;
        NSError* error = nil;
        const BOOL moved = [NSFileManager.defaultManager trashItemAtURL:[NSURL fileURLWithPath:text]
                                                      resultingItemURL:nil
                                                                 error:&error];
        if (!moved) log_error_code("a plugin folder could not be moved to the Trash", static_cast<long>(error.code));
        return moved == YES;
    }
}

}  // namespace

void Core::start_plugin_admin() {
    cxxime::plugin::AdminOptions options;
    options.paths = cxxime::plugin::HostOptions::for_user();
    options.ui_dir = data_dir_;
    while (options.ui_dir.size() > 1 && options.ui_dir.back() == '/') options.ui_dir.pop_back();
    options.available = cxxime::kPluginHostAvailable;
    options.unavailable_reason = zhiyi::platform::plugin_barrier_name(zhiyi::platform::plugin_barrier());

    cxxime::plugin::AdminHooks hooks;
    hooks.settings = [this] { return config(); };
    hooks.patch = [this](const std::string& merge_patch) {
        std::string applied;
        unsigned long error_code = 0;
        return writer_.submit(cxxime::UserConfigMutationKind::kMergePatch, merge_patch, &applied, &error_code);
    };
    hooks.trash = trash_ ? trash_ : std::function<bool(const std::string&)>(move_to_trash);
    hooks.ask = [this](const cxxime::plugin::Question& question, std::function<void(bool)> answer) {
        return on_plugin_question && on_plugin_question(question, std::move(answer));
    };
    hooks.withdraw = [this] {
        if (on_plugin_question_withdrawn) on_plugin_question_withdrawn();
    };
    admin_ = std::make_unique<cxxime::plugin::Admin>(std::move(options), std::move(hooks), plugins_.get());
}

}  // namespace zyb

@implementation ZYBPluginQuestion {
    BOOL _voice;
    BOOL _chinese;
    NSString* _pluginID;
    NSString* _title;
    NSString* _message;
    NSString* _program;
    NSString* _signatureState;
    NSString* _signer;
    NSString* _team;
    BOOL _quarantined;
}

@synthesize voice = _voice;
@synthesize chinese = _chinese;
@synthesize pluginID = _pluginID;
@synthesize title = _title;
@synthesize message = _message;
@synthesize program = _program;
@synthesize signatureState = _signatureState;
@synthesize signer = _signer;
@synthesize team = _team;
@synthesize quarantined = _quarantined;

- (instancetype)initWithQuestion:(const cxxime::plugin::Question&)question {
    self = [super init];
    if (self) {
        _voice = question.voice ? YES : NO;
        _chinese = question.chinese ? YES : NO;
        _pluginID = zyb::ns_from_utf8(question.id);
        _title = zyb::ns_from_utf8(question.title);
        _message = zyb::ns_from_utf8(question.message);
        _program = zyb::ns_from_utf8(question.program);
        _signatureState = question.program.empty() ? @"" : zyb::ns_from_utf8(question.signature.state);
        _signer = zyb::ns_from_utf8(question.signature.signer);
        _team = zyb::ns_from_utf8(question.signature.team);
        _quarantined = question.signature.quarantined ? YES : NO;
    }
    return self;
}

@end
