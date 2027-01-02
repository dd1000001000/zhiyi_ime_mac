// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// 高级模型 through the bridge (ZhiyiBridge.h) over the real engine, with fakes for the model that the
// test answers for: 混输 (its view, a commit that comes with a refresh, lines over 255 bytes), the
// text after the caret, 改错 with its window, private boxes, 记忆 over the control requests, the speed
// test, a model that is installed or removed while the service runs, the exit sequence and a second
// start. Needs the dictionary bundle of mac/core (ZHIYI_TEST_DATA_DIR; exit 77 without it). Writes
// only to a new folder under TMPDIR, which HOME and ZHIYI_HOME point at.
//
//   zhiyi_bridge_uni_test            every test
//   zhiyi_bridge_uni_test NAME...    only these
#import <Foundation/Foundation.h>

#import "ZYBInternal.h"
#import "ZhiyiBridge.h"

#include <atomic>
#include <chrono>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <functional>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include <json.hpp>

#include <zhiyi/vk_codes.h>

#include "memory_store.h"
#include "uni_queue.h"

namespace {

namespace fs = std::filesystem;
namespace uni = cxxime::uni;
using cxxime::ControlMessageType;
using nlohmann::json;

std::atomic<int> g_failures{0};
#define CHECK(condition)                                                              \
    do {                                                                              \
        if (!(condition)) {                                                           \
            std::printf("%s:%d: CHECK failed: %s\n", __FILE__, __LINE__, #condition); \
            g_failures.fetch_add(1);                                                  \
        }                                                                             \
    } while (0)

std::string g_root, g_data;
int g_counter = 0;

NSString* ns(const std::string& text) { return [NSString stringWithUTF8String:text.c_str()]; }
std::string str(NSString* text) { return text ? std::string(text.UTF8String) : std::string(); }
bool same(NSRange range, NSUInteger from, NSUInteger length) { return range.location == from && range.length == length; }

void write_file(const std::string& path, const std::string& text) {
    fs::create_directories(fs::path(path).parent_path());
    std::ofstream(path, std::ios::binary | std::ios::trunc) << text;
}

bool pump_until(const std::function<bool()>& condition, double seconds = 10) {
    const auto end = std::chrono::steady_clock::now() + std::chrono::duration<double>(seconds);
    while (!condition()) {
        if (std::chrono::steady_clock::now() > end) return false;
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, true);
    }
    return true;
}
// Everything queued to the main queue so far.
void drain() {
    const auto done = std::make_shared<bool>(false);
    dispatch_async(dispatch_get_main_queue(), ^{
      *done = true;
    });
    pump_until([&] { return *done; });
}

uni::Written answer(const std::string& text) {
    uni::Written written;
    written.status = uni::Status::kOk;
    written.text = text;
    written.tokens = {{text, 0.9f}};
    written.ended = true;
    return written;
}

// The model behind 混输 and 改错: it keeps what it is asked, and the test answers.
struct FakeModel {
    struct Request {
        uni::Prompt prompt;
        std::function<void(uni::Written)> done;
        bool cancelled = false;
    };
    std::mutex mutex;
    std::vector<Request> requests;  // ticket = place + 1
    std::atomic<bool> installed{true}, loaded{true};

    UniQueue::Ticket add(uni::Prompt prompt, std::function<void(uni::Written)> done) {
        std::lock_guard<std::mutex> lock(mutex);
        requests.push_back({std::move(prompt), std::move(done)});
        return requests.size();
    }
    void cancel(UniQueue::Ticket ticket) {
        std::lock_guard<std::mutex> lock(mutex);
        requests.at(static_cast<std::size_t>(ticket) - 1).cancelled = true;
    }
    std::size_t count() {
        std::lock_guard<std::mutex> lock(mutex);
        return requests.size();
    }
    Request at(std::size_t index) {
        std::lock_guard<std::mutex> lock(mutex);
        if (index >= requests.size()) return {{}, [](uni::Written) {}, false};  // the test has failed already
        return requests[index];
    }
    // The place of the newest request with this tag that is not cancelled, or -1.
    int find(const std::string& tag) {
        std::lock_guard<std::mutex> lock(mutex);
        for (int i = static_cast<int>(requests.size()) - 1; i >= 0; --i) {
            if (requests[i].prompt.tag == tag && !requests[i].cancelled) return i;
        }
        return -1;
    }
    void give(int index, const std::string& text) { at(static_cast<std::size_t>(index)).done(answer(text)); }

    MixedModel mixed(bool only_asked) {
        return {[this](const cxxime::Config& config) { return config.uni.enable && installed; },
                [this] { return loaded.load(); },
                [this, only_asked](const UniQueue::Options&, UniQueue::Priority priority, uni::Lora, uni::Prompt prompt, int,
                                   int, std::function<void(uni::Written)> done) -> UniQueue::Ticket {
                    // Reading ahead has the same way in; the tests look at the questions only.
                    if (only_asked && priority != UniQueue::Priority::kAsked) {
                        std::thread([done = std::move(done)] { done({}); }).detach();
                        return 0;
                    }
                    return add(std::move(prompt), std::move(done));
                },
                [this](UniQueue::Ticket ticket) { cancel(ticket); }};
    }
    CorrectionModel correction() {
        CorrectionModel model;
        model.usable = [this](const cxxime::Config& config, UniQueue::Options*) {
            return config.uni.enable && config.uni.correct.enable && installed;
        };
        model.loaded = [this] { return loaded.load(); };
        model.write = [this](const UniQueue::Options&, uni::Prompt prompt, int, int, std::function<void(uni::Written)> done) {
            return add(std::move(prompt), std::move(done));
        };
        model.cancel = [this](UniQueue::Ticket ticket) { cancel(ticket); };
        return model;
    }
};

const char* const kSettings =
    R"({"laya":{"rank":false,"compose":false,"next_words":false},"languages":{"cycle":["zh_hans","en","mixed"]},)"
    R"("ui":{"language":"en-US"},)"
    R"("playground":{"uni":{"enable":true,"device":"cpu","correct":{"enable":true},"memory":{"enable":true}}}})";

constexpr ZYBClientCapabilities kCapabilities =
    ZYBClientCapabilitySegmentedSelection | ZYBClientCapabilitySegmentedPreeditPresentation |
    ZYBClientCapabilityCandidateRefresh | ZYBClientCapabilityLongText | ZYBClientCapabilityCorrection;

}  // namespace

// What the shell's window is told, in order.
@interface FakePanel : NSObject <ZYBCorrectionPanel>
@property (nonatomic) NSMutableArray<NSString*>* calls;
@property (nonatomic) ZYBCorrectionPlace* place;
@property (nonatomic) ZYBCorrectionView* view;
@property (nonatomic) BOOL shown;
@property (nonatomic) BOOL offMain;
@property (nonatomic) BOOL insideCall;  // set by the test while it is in a call of the bridge
@property (nonatomic) BOOL calledInside;
@end
@implementation FakePanel
- (instancetype)init {
    self = [super init];
    if (self) _calls = [NSMutableArray array];
    return self;
}
- (void)note:(NSString*)call {
    if (![NSThread isMainThread]) self.offMain = YES;
    if (self.insideCall) self.calledInside = YES;
    [self.calls addObject:call];
}
- (void)openCorrectionAt:(ZYBCorrectionPlace*)place {
    [self note:@"open"];
    self.place = place;
    self.view = nil;
}
- (void)showCorrection:(ZYBCorrectionView*)view {
    [self note:@"show"];
    self.view = view;
    self.shown = YES;
}
- (void)hideCorrection {
    [self note:@"hide"];
    self.shown = NO;
}
@end

namespace {

struct World {
    std::string dir;
    FakeModel mixed, correct;
    std::vector<std::string> steps;
    std::function<int(const std::string&, const std::atomic<bool>&)> measure;
    std::atomic<int> measured_context{-1};  // what the last measure() got
    ZYBService* service = nil;
    FakePanel* panel = [[FakePanel alloc] init];
    bool real_mixed = false;

    explicit World(const std::string& settings = kSettings) {
        dir = g_root + "/user-" + std::to_string(++g_counter) + "/";
        write_file(dir + "default.json", settings);
    }
    ~World() { stop(); }
    void start() {
        ZYBServiceConfiguration* config = [[ZYBServiceConfiguration alloc] init];
        config.dataDirectory = ns(g_data);
        config.userDataDirectory = ns(dir);
        config.queryDeadlineMilliseconds = 0;
        config.backgroundRefresh = YES;
        World* world = this;
        config.exitStepHookForTesting = ^(const char* step) {
          world->steps.push_back(step);
        };
        config.startParamsHookForTesting = ^(zyb::StartParams* params) {
          if (!world->real_mixed) params->mixed_model_for_testing = world->mixed.mixed(true);
          params->correction_model_for_testing = world->correct.correction();
          if (world->measure) {
              params->uni_measure_for_testing = [world](const uni::InstalledModel&, const std::string& device, int, int tokens,
                                                        const std::atomic<bool>& cancel) {
                  world->measured_context = tokens;
                  return world->measure(device, cancel);
              };
          }
        };
        service = [[ZYBService alloc] init];
        service.correctionPanel = panel;
        NSError* error = nil;
        const bool started = [service startWithConfiguration:config error:&error];
        if (!started) std::printf("start failed: %s\n", error.localizedDescription.UTF8String);
        CHECK(started);
    }
    void stop() {
        if (service) [service stop];
        service = nil;
        drain();
    }
    json ask(ControlMessageType type, ControlMessageType result, const json& request) {
        ControlMessageType answered = ControlMessageType::kPong;
        std::string payload;
        std::shared_ptr<zyb::Core> core = [service coreForTesting];
        CHECK(core->handle_control_request_for_testing(type, request.dump(), &answered, &payload));
        CHECK(answered == result);
        return json::parse(payload, nullptr, false);
    }
    json memory(const json& request) {
        return ask(ControlMessageType::kMemoryRequest, ControlMessageType::kMemoryResult, request);
    }
    json trial(const json& request) {
        return ask(ControlMessageType::kUniRequest, ControlMessageType::kUniResult, request);
    }
};

struct Typist {
    ZYBSession* session = nil;
    ZYBKeyResult* last = nil;
    std::string committed;
    int told = 0;
    int applies = 0;

    explicit Typist(World& world, bool mixed = false) {
        session = [world.service createSessionWithCapabilities:kCapabilities];
        CHECK(session != nil);
        Typist* typist = this;
        session.candidatesDidChange = ^{
          ++typist->told;
        };
        session.correctionApplyRequested = ^{
          ++typist->applies;
        };
        last = [session focusIn];
        CHECK([session setContext:@"" textRead:YES newInputBox:YES]);
        if (mixed) take([session setLanguage:ZYBLanguageMixedTyping]);
    }
    void take(ZYBKeyResult* result) {
        committed += str(result.commitText);
        last = result;
    }
    void key(uint32_t vk) {
        take([session processKeyCode:vk
                           modifiers:0
                             isKeyUp:NO
              candidateWindowVisible:last.composing
               visibleCandidateCount:static_cast<uint32_t>(last.page.items.count)
                        wasComposing:last.composing]);
    }
    void text(const std::string& letters) {
        for (const char c : letters) key(c == ' ' ? VK_SPACE : static_cast<uint32_t>(toupper(c)));
    }
};

// ---------------------------------------------------------------------------------------------

void test_mixed() {
    World world;
    world.start();
    Typist typist(world, true);
    ZYBImeStatus* status = typist.last.imeStatus;
    CHECK(status.mixedTyping && status.mixedReady && !status.mixedEnglish && status.chineseMode);
    bool listed = false;
    for (ZYBMenuItem* item in [world.service menuItemsForStatus:status includeSettings:NO]) {
        if (item.command == ZYBMenuCommandMixedTyping) listed = item.checked;
    }
    CHECK(listed);
    CHECK(typist.last.mixedView == nil);

    // The letters.
    typist.text("nihao");
    ZYBMixedView* view = typist.last.mixedView;
    CHECK(typist.last.composing && view != nil);
    CHECK(str(view.text) == "nihao" && view.caret == 5 && view.keys.length == 0 && view.keysCaret == -1);
    CHECK(view.hint == ZYBMixedHintConvert && view.candidateRevision == typist.last.candidateRevision);

    // Converted: the engine's sentence at once, then the model's with a refresh.
    typist.key(VK_TAB);
    CHECK(pump_until([&] { return world.mixed.find(uni::kTagPinyin) >= 0; }));
    const int told = typist.told;
    world.mixed.give(world.mixed.find(uni::kTagPinyin), "你好");
    CHECK(pump_until([&] { return typist.told > told; }));
    typist.take([typist.session refreshCandidates]);
    view = typist.last.mixedView;
    CHECK(str(view.text) == "你好" && view.caret == 2 && view.focus.length == 0);  // behind the sentence
    CHECK(str(view.keys) == "nihao" || str(view.keys) == "ni hao");
    CHECK(view.groups.count > 0 && view.groups[0].integerValue == 0 && view.hint == ZYBMixedHintConverted);
    CHECK(typist.last.commitText.length == 0);
    typist.key(VK_HOME);
    view = typist.last.mixedView;
    CHECK(view.caret == -1 && view.focus.location == 0 && view.focus.length > 0);
    typist.key(VK_RETURN);
    CHECK(typist.committed == "你好" && !typist.last.composing && typist.last.mixedView == nil);

    // Enter before the model has answered: the commit comes with the refresh.
    typist.committed.clear();
    typist.text("shijie");
    const std::size_t before = world.mixed.count();
    typist.key(VK_TAB);
    CHECK(pump_until([&] { return world.mixed.count() > before; }));
    typist.key(VK_RETURN);
    CHECK(typist.committed.empty() && typist.last.composing);
    const int waiting = typist.told;
    world.mixed.give(world.mixed.find(uni::kTagPinyin), "世界");
    CHECK(pump_until([&] { return typist.told > waiting; }));
    typist.take([typist.session refreshCandidates]);
    CHECK(typist.committed == "世界" && !typist.last.composing);

    // A terminal: no plugins there, but 高级模型 runs on this Mac.
    [typist.session setPluginsAllowed:NO];
    const std::size_t asked = world.mixed.count();
    typist.text("nihao");
    typist.key(VK_TAB);
    CHECK(pump_until([&] { return world.mixed.count() > asked; }));
}

// More than the 255 bytes that an answer without LongText has room for: the marked text and the commit.
void test_long_lines() {
    World world;
    world.start();
    Typist typist(world, true);
    std::string letters, sentence;
    for (int i = 0; i < 48; ++i) {
        for (const uint32_t vk : {uint32_t('N'), uint32_t('I'), uint32_t(VK_OEM_COMMA)}) typist.key(vk);
        letters += "ni,";
        sentence += "你，";
    }
    CHECK(typist.last.status == ZYBStatusOK && str(typist.last.mixedView.text) == letters);
    typist.key(VK_TAB);
    CHECK(pump_until([&] { return world.mixed.find(uni::kTagPinyin) >= 0; }));
    const int told = typist.told;
    world.mixed.give(world.mixed.find(uni::kTagPinyin), sentence);
    CHECK(pump_until([&] { return typist.told > told; }));
    typist.take([typist.session refreshCandidates]);
    CHECK(typist.last.status == ZYBStatusOK && str(typist.last.mixedView.text) == sentence);
    CHECK(str(typist.last.logicalPreedit.text) == sentence && sentence.size() == 288);
    typist.key(VK_RETURN);
    CHECK(typist.last.status == ZYBStatusOK && typist.committed == sentence);
}

// The text after the caret reaches the model, cut on a character, and never from a private box.
void test_text_after_caret() {
    World world;
    world.start();
    Typist typist(world, true);
    CHECK([world.service textAfterCaretUnitsWithMixedTyping:YES] >= 128);
    CHECK([world.service contextReadUnitsWithMixedTyping:YES] >= 512);
    CHECK([world.service textAfterCaretUnitsWithMixedTyping:NO] <=
          [world.service textAfterCaretUnitsWithMixedTyping:YES]);
    CHECK([typist.session setContext:@"昨天" textRead:YES newInputBox:NO]);
    CHECK([typist.session setTextAfterCaret:@"😀明天见"]);
    typist.text("nihao");
    typist.key(VK_TAB);
    CHECK(pump_until([&] { return world.mixed.find(uni::kTagPinyin) >= 0; }));
    uni::Prompt prompt = world.mixed.at(world.mixed.find(uni::kTagPinyin)).prompt;
    CHECK(prompt.before == "昨天" && prompt.after == "😀明天见");
    typist.take([typist.session clearComposition]);

    // Three bytes a character: 510 is on one; four bytes: it is not.
    NSMutableString* faces = [NSMutableString string];
    for (int i = 0; i < 200; ++i) [faces appendString:@"😀"];
    CHECK([typist.session setTextAfterCaret:faces]);
    std::string after;
    bool may = false, traditional = false;
    CHECK([world.service coreForTesting]->sessions().correction_session(typist.session.sessionID, &may, &traditional, &after));
    CHECK(may && after.size() == 508);

    CHECK([typist.session setPrivateInput:YES]);
    [typist.session setTextAfterCaret:@"密码后面"];
    CHECK([world.service coreForTesting]->sessions().correction_session(typist.session.sessionID, &may, &traditional, &after));
    CHECK(!may && after.empty());
    const std::size_t asked = world.mixed.count();
    typist.text("nihao");
    typist.key(VK_TAB);
    CHECK(world.mixed.count() == asked);
    typist.take([typist.session clearComposition]);
}

// The two questions about the only piece, answered: 整理 changes nothing.
void answer_correction(World& world, const std::string& piece, const std::string& corrected) {
    CHECK(pump_until([&] {
        return world.correct.find(uni::kTagCorrectHans) >= 0 && world.correct.find(uni::kTagTidyHans) >= 0;
    }));
    const int correct = world.correct.find(uni::kTagCorrectHans), tidy = world.correct.find(uni::kTagTidyHans);
    CHECK(world.correct.at(correct).prompt.input == piece);
    world.correct.give(tidy, piece);
    world.correct.give(correct, corrected);
    drain();
}

// Issue #103: Up on the first candidate marks a word of the sentence, for a shell that can show it.
void test_word_editing() {
    World world;
    world.start();
    for (const bool able : {false, true}) {
        ZYBSession* session =
            [world.service createSessionWithCapabilities:kCapabilities | (able ? ZYBClientCapabilityWordEditing : 0)];
        CHECK(session != nil);
        ZYBKeyResult* last = [session focusIn];
        CHECK([session setContext:@"" textRead:YES newInputBox:YES]);
        const auto key = [&](uint32_t vk) {
            for (const BOOL up : {NO, YES}) {
                ZYBKeyResult* result = [session processKeyCode:vk
                                                     modifiers:0
                                                       isKeyUp:up
                                        candidateWindowVisible:last.composing
                                         visibleCandidateCount:static_cast<uint32_t>(last.page.items.count)
                                                  wasComposing:last.composing];
                if (!up) last = result;
            }
        };
        for (const char c : std::string("nihaoshijie")) key(static_cast<uint32_t>(toupper(c)));
        CHECK(last.composing && !last.sentence && last.mixedView == nil);
        key(VK_UP);
        CHECK(last.composing && last.sentence == able && (last.mixedView != nil) == able);
        if (able) {
            CHECK(last.mixedView.focus.length > 0 && [last.logicalPreedit.text isEqualToString:last.mixedView.text]);
            CHECK(last.mixedView.trouble.length == 0);
        }
        [session clearComposition];
        [session end];
    }
}

// Issue #115: the answer to another method has what was typed, for a shell that puts it in. Issue #98: a tapped
// Shift picks the second candidate, unless the shell ran a shortcut meanwhile.
void test_method_commit_and_select_keys() {
    World world;
    world.start();
    static_assert(ZYBClientCapabilityMethodCommit == cxxime::kClientCapabilityMethodCommit, "");
    CHECK([world.service enqueueConfigPatch:
        @"{\"languages\":{\"zh_hans\":{\"methods\":[\"full\",\"shuangpin\",\"wubi\"]}},"
         "\"shortcuts\":{\"select_second_third\":\"shift\"},\"voice\":{\"text_in_box\":true}}"]);
    CHECK(pump_until([&] { return [world.service currentCore]->config()->select_second_third == "shift"; }));
    // The shell reads both from the runtime settings.
    const json runtime = json::parse(str(world.service.runtimeConfigJSON));
    CHECK(runtime["shortcuts"]["select_second_third"] == "shift" && runtime["voice"]["text_in_box"] == true);
    for (const bool able : {false, true}) {
        ZYBSession* session =
            [world.service createSessionWithCapabilities:kCapabilities | (able ? ZYBClientCapabilityMethodCommit : 0)];
        ZYBKeyResult* last = [session focusIn];
        CHECK([session setContext:@"" textRead:YES newInputBox:YES]);
        const auto send = [&](uint32_t vk, ZYBKeyModifiers modifiers, BOOL up) {
            return [session processKeyCode:vk
                                 modifiers:modifiers
                                   isKeyUp:up
                    candidateWindowVisible:last.composing
                     visibleCandidateCount:static_cast<uint32_t>(last.page.items.count)
                              wasComposing:last.composing];
        };
        const auto type = [&](const std::string& letters) {
            for (const char c : letters) {
                last = send(static_cast<uint32_t>(toupper(c)), 0, NO);
                send(static_cast<uint32_t>(toupper(c)), 0, YES);
            }
        };
        const auto answered = [&](ZYBStatusResult* result, NSString* text) {
            CHECK(result.status == ZYBStatusOK);
            CHECK((result.committed != nil) == able);
            if (!able) return;
            CHECK([result.committed.commitText isEqualToString:text] && !result.committed.composing);
            CHECK(result.committed.page.items.count == 0 && result.committed.voiceState == ZYBVoiceStateIdle);
        };
        type("nihao");
        CHECK([session setPinyinStyle:ZYBPinyinStyleFull].committed == nil);  // the one in use
        answered([session setPinyinStyle:ZYBPinyinStyleShuangpin], @"nihao");
        [session clearComposition];
        CHECK([session setPinyinStyle:ZYBPinyinStyleFull].committed == nil);  // nothing typed
        type("nihao");
        answered([session switchInputMode:ZYBInputModeWubi], @"nihao");
        [session clearComposition];
        type("gg");
        answered([session switchInputMode:ZYBInputModePinyin], @"gg");
        [session clearComposition];
        CHECK([session toggleFullShape].committed == nil && [session toggleFullShape].committed == nil);

        type("nihao");
        NSString* second = last.page.items[1].text;
        send(VK_LSHIFT, ZYBKeyModifierShift, NO);
        [session noteShortcut];
        ZYBKeyResult* up = send(VK_LSHIFT, 0, YES);
        CHECK(up.commitText.length == 0 && up.composing);
        send(VK_LSHIFT, ZYBKeyModifierShift, NO);
        up = send(VK_LSHIFT, 0, YES);
        CHECK(up.eaten && !up.composing && [up.commitText isEqualToString:second]);
        [session end];
        [session noteShortcut];  // over: nothing happens
    }
}

void begin(ZYBSession* session, NSString* text, ZYBCorrectionRead read = ZYBCorrectionReadText) {
    [session beginCorrectionWithRead:read
                                text:text
                          textBefore:@"前面。"
                            textRect:NSMakeRect(100.5, 200, 50, 18)
                   clientWindowLevel:3];
}

void test_correction() {
    World world;
    world.start();
    Typist typist(world);
    const ZYBCorrectionLimits limits = world.service.correctionLimits;
    CHECK(limits.enabled && limits.maxChars == 1000 && limits.sentenceChars == 256 && limits.beforeChars == 128 &&
          limits.afterChars == 64);
    CHECK([ZYBSession startOfLastSentence:@"😀好。我来"] == 4);
    CHECK([ZYBSession startOfLastSentence:@"好。\n"] == 3);

    // Offsets are UTF-16 units: two for each face.
    NSString* text = @"😀😀我们去公圆散步。";
    world.panel.insideCall = YES;
    begin(typist.session, text);
    world.panel.insideCall = NO;
    CHECK(typist.session.correctionOpen);
    drain();
    CHECK([world.panel.calls isEqualToArray:(@[ @"open", @"show" ])]);
    CHECK(NSEqualRects(world.panel.place.textRect, NSMakeRect(100, 200, 51, 18)) && world.panel.place.windowLevel == 3);
    ZYBCorrectionView* view = world.panel.view;
    CHECK([view.shownText isEqualToString:text] && view.notice == ZYBCorrectionNoticeWorking && view.noticeText.length > 0);
    CHECK(view.runs.count == 1 && view.runs[0].kind == ZYBCorrectionRunGrey && !view.canApply && view.changesOn.count == 0);
    // Known bug of Windows: while the text is looked at, these keys are not the program's.
    CHECK([typist.session correctionKey:VK_SPACE] == ZYBCorrectionAnswerEaten);
    CHECK([typist.session correctionKey:'1'] == ZYBCorrectionAnswerEaten);
    CHECK([typist.session correctionKey:VK_LEFT] == ZYBCorrectionAnswerEaten);
    CHECK(typist.session.correctionOpen);

    CHECK(pump_until([&] { return world.correct.find(uni::kTagCorrectHans) >= 0; }));
    CHECK(world.correct.at(world.correct.find(uni::kTagCorrectHans)).prompt.before == "前面。");
    answer_correction(world, str(text), "😀😀我们去公园散步。");
    view = world.panel.view;
    CHECK(view.changesOn.count == 1 && view.changesOn[0].boolValue && view.canApply && view.notice == ZYBCorrectionNoticeNone);
    CHECK([view.shownText isEqualToString:@"😀😀我们去公¹圆园散步。"]);
    CHECK([view.correctedText isEqualToString:@"😀😀我们去公园散步。"]);
    CHECK(view.runs.count == 5);
    if (view.runs.count == 5) {
        CHECK(view.runs[0].kind == ZYBCorrectionRunPlain && same(view.runs[0].range, 0, 8) && view.runs[0].change == -1);
        CHECK(view.runs[1].kind == ZYBCorrectionRunNumber && same(view.runs[1].range, 8, 1) && view.runs[1].change == 0);
        CHECK(view.runs[2].kind == ZYBCorrectionRunRemoved && same(view.runs[2].range, 9, 1));
        CHECK(view.runs[3].kind == ZYBCorrectionRunAdded && same(view.runs[3].range, 10, 1));
        CHECK(view.runs[4].kind == ZYBCorrectionRunPlain && same(view.runs[4].range, 11, 3));
    }
    CHECK([view.labels.language isEqualToString:@"en-US"] && [view.labels.apply isEqualToString:@"Replace"]);
    CHECK(view.labels.cancel.length && view.labels.buttonCopy.length && view.labels.skipOne.length && view.labels.space.length);
    CHECK(view.messageSeconds == 2.0);

    // Off and on again: by its number, by the window, by the arrow and space.
    CHECK([typist.session correctionKey:'1'] == ZYBCorrectionAnswerEaten);
    drain();
    CHECK(!world.panel.view.changesOn[0].boolValue && !world.panel.view.canApply);
    CHECK(typist.session.correctionEdits.count == 0);
    [world.service correctionPanelToggledChange:0];
    drain();
    CHECK(world.panel.view.changesOn[0].boolValue);
    CHECK([typist.session correctionKey:VK_RIGHT] == ZYBCorrectionAnswerEaten);
    drain();
    CHECK(world.panel.view.current == 0 && world.panel.view.revealCurrent);

    // Replace, by the button and by Enter.
    [world.service correctionPanelApply];
    CHECK(typist.applies == 0);  // not from inside the call
    drain();
    CHECK(typist.applies == 1);
    CHECK([typist.session correctionKey:VK_RETURN] == ZYBCorrectionAnswerTake);
    NSArray<ZYBTextEdit*>* edits = typist.session.correctionEdits;
    CHECK(edits.count == 1 && same(edits[0].range, 8, 1) && [edits[0].text isEqualToString:@"园"]);
    [typist.session correctionWritten:ZYBCorrectionWriteDone];
    CHECK(!typist.session.correctionOpen);
    drain();
    CHECK(!world.panel.shown && [world.panel.calls.lastObject isEqualToString:@"hide"]);
    CHECK([typist.session correctionKey:VK_RETURN] == ZYBCorrectionAnswerNone && ![typist.session closeCorrection]);
    CHECK(!world.panel.offMain && !world.panel.calledInside);

    // Half a character: the edits could not be placed.
    const unichar half[] = {0x6211, 0xD83D};
    begin(typist.session, [NSString stringWithCharacters:half length:2]);
    drain();
    CHECK(world.panel.view.notice == ZYBCorrectionNoticeUnreadable);
}

// Writing that did not work: another message for each reason, and the text can be copied.
void test_correction_not_written() {
    World world;
    world.start();
    Typist typist(world);
    NSString* shown[2] = {nil, nil};
    int index = 0;
    for (const ZYBCorrectionWrite result : {ZYBCorrectionWriteChanged, ZYBCorrectionWriteFailed}) {
        begin(typist.session, @"我们去公圆散步。");
        answer_correction(world, "我们去公圆散步。", "我们去公园散步。");
        CHECK([typist.session correctionKey:VK_RETURN] == ZYBCorrectionAnswerTake);
        [typist.session correctionWritten:result];
        drain();
        CHECK(world.panel.view.notice ==
              (result == ZYBCorrectionWriteChanged ? ZYBCorrectionNoticeLost : ZYBCorrectionNoticeNotWritten));
        CHECK(world.panel.view.canCopy && !world.panel.view.canApply);
        shown[index++] = world.panel.view.noticeText;
        [world.service correctionPanelClosed];
        CHECK(!typist.session.correctionOpen);
        drain();
        CHECK(!world.panel.shown);
        const int asked = world.correct.find(uni::kTagCorrectHans);
        if (asked >= 0) world.correct.cancel(static_cast<UniQueue::Ticket>(asked) + 1);
        const int tidy = world.correct.find(uni::kTagTidyHans);
        if (tidy >= 0) world.correct.cancel(static_cast<UniQueue::Ticket>(tidy) + 1);
    }
    CHECK(shown[0].length && shown[1].length && ![shown[0] isEqualToString:shown[1]]);
}

void test_correction_messages() {
    World world;
    world.start();
    Typist typist(world);
    const struct {
        ZYBCorrectionRead read;
        ZYBCorrectionNotice notice;
    } kCases[] = {{ZYBCorrectionReadPrivate, ZYBCorrectionNoticePrivate},
                  {ZYBCorrectionReadUnreadable, ZYBCorrectionNoticeUnreadable},
                  {ZYBCorrectionReadTooLong, ZYBCorrectionNoticeTooLong},
                  {ZYBCorrectionReadNothing, ZYBCorrectionNoticeNothing},
                  {ZYBCorrectionReadBusy, ZYBCorrectionNoticeBusy}};
    for (const auto& one : kCases) {
        begin(typist.session, @"", one.read);
        CHECK(typist.session.correctionOpen);
        drain();
        CHECK(world.panel.view.notice == one.notice && world.panel.view.noticeText.length > 0);
        CHECK(world.panel.view.shownText.length == 0 && !world.panel.view.canCopy);
    }
    CHECK([typist.session correctionKey:VK_ESCAPE] == ZYBCorrectionAnswerClosed);
    CHECK(!typist.session.correctionOpen);

    // No model; then a private box, whatever the shell read.
    world.correct.installed = false;
    begin(typist.session, @"我们去公圆散步。");
    drain();
    CHECK(world.panel.view.notice == ZYBCorrectionNoticeNoModel);
    world.correct.installed = true;
    CHECK([typist.session setPrivateInput:YES]);
    begin(typist.session, @"我们去公圆散步。");
    drain();
    CHECK(world.panel.view.notice == ZYBCorrectionNoticePrivate);
    CHECK(world.correct.count() == 0);
    // A session whose box was never reported counts as private too.
    ZYBSession* unknown = [world.service createSessionWithCapabilities:kCapabilities];
    [unknown focusIn];
    begin(unknown, @"我们去公圆散步。");
    drain();
    CHECK(world.panel.view.notice == ZYBCorrectionNoticePrivate && world.correct.count() == 0);
    [unknown end];

    // Without a window nothing takes the keys.
    CHECK([typist.session setPrivateInput:NO]);
    world.service.correctionPanel = nil;
    begin(typist.session, @"我们去公圆散步。");
    CHECK(!typist.session.correctionOpen && world.correct.count() == 0);
}

void test_correction_closes() {
    World world;
    world.start();
    Typist first(world), second(world);
    const auto open = [&](ZYBSession* session) {
        begin(session, @"我们去公圆散步。");
        CHECK(session.correctionOpen);
        drain();
        CHECK(world.panel.shown);
    };
    open(first.session);
    [first.session focusOut];
    CHECK(!first.session.correctionOpen);
    drain();
    CHECK(!world.panel.shown);

    // Another session's text takes its place; the first one's keys are its own again.
    open(first.session);
    open(second.session);
    CHECK(!first.session.correctionOpen && [first.session correctionKey:VK_RETURN] == ZYBCorrectionAnswerNone);
    CHECK(![first.session closeCorrection] && second.session.correctionOpen);
    [first.session focusOut];
    CHECK(second.session.correctionOpen);
    [second.session end];
    drain();
    CHECK(!world.panel.shown);

    // An event of the window for a text before the one it has not been told about yet.
    open(first.session);
    begin(first.session, @"他在公圆等我。");
    [world.service correctionPanelClosed];
    CHECK(first.session.correctionOpen);
    drain();
    CHECK(world.panel.shown && [world.panel.view.shownText isEqualToString:@"他在公圆等我。"]);

    // Switched off in the settings.
    CHECK([world.service enqueueConfigPatch:@"{\"playground\":{\"uni\":{\"correct\":{\"enable\":false}}}}"]);
    CHECK(pump_until([&] { return !world.panel.shown; }));
    CHECK(!first.session.correctionOpen && !world.service.correctionLimits.enabled);
    CHECK([world.service enqueueConfigPatch:@"{\"playground\":{\"uni\":{\"correct\":{\"enable\":true}}}}"]);
    CHECK(pump_until([&] { return static_cast<bool>(world.service.correctionLimits.enabled); }));

    // The service stops with the window open: it goes from the screen.
    open(first.session);
    world.stop();
    CHECK(!world.panel.shown && !first.session.correctionOpen);
    const std::size_t calls = world.panel.calls.count;
    begin(first.session, @"我们去公圆散步。");
    drain();
    CHECK(world.panel.calls.count == calls);
}

// 记忆: Settings' requests, the notes in a prompt, and a second start on another folder.
void test_memory() {
    World world;
    world.start();
    json list = world.memory({{"operation", "list"}, {"from", 0}});
    CHECK(list.value("ok", false) && list["total"] == 0);
    CHECK(world.memory({{"operation", "add"}, {"text", "我住在杭州"}, {"global", true}}).value("ok", false));
    CHECK(world.memory({{"operation", "list"}, {"from", 0}})["notes"][0]["text"] == "我住在杭州");
    CHECK(fs::exists(world.dir + "notes.json"));
    CHECK(!world.memory({{"operation", "nothing"}}).value("ok", true));

    Typist typist(world);
    begin(typist.session, @"我们去公圆散步。");
    CHECK(pump_until([&] { return world.correct.find(uni::kTagCorrectHans) >= 0; }));
    const uni::Prompt prompt = world.correct.at(world.correct.find(uni::kTagCorrectHans)).prompt;
    CHECK(prompt.pinned == std::vector<std::string>{"我住在杭州"});
    const std::string old_dir = world.dir;
    world.stop();

    // Another folder without notes: those of the first one are not there, and are not written there.
    world.dir = g_root + "/user-" + std::to_string(++g_counter) + "/";
    write_file(world.dir + "default.json", kSettings);
    world.start();
    CHECK(world.memory({{"operation", "list"}, {"from", 0}})["total"] == 0);
    CHECK(world.memory({{"operation", "add"}, {"text", "我用五笔"}, {"global", false}}).value("ok", false));
    world.stop();
    // The first folder again: its own notes, and the store's thread and the queue work as before.
    world.dir = old_dir;
    world.start();
    list = world.memory({{"operation", "list"}, {"from", 0}});
    CHECK(list["total"] == 1 && list["notes"][0]["text"] == "我住在杭州");
    world.stop();
    // A damaged file is put aside.
    write_file(old_dir + "notes.json", "{ damaged");
    world.start();
    list = world.memory({{"operation", "list"}, {"from", 0}});
    CHECK(list["total"] == 0 && list["broken"].get<std::string>().find("notes.broken.json") != std::string::npos);
    CHECK(fs::exists(old_dir + "notes.broken.json"));
}

// The files of uni_files.h with nothing in them.
void install_model(const std::string& uni_dir) {
    write_file(uni_dir + "v1/base.gguf", "x");
    write_file(uni_dir + "v1/compose.gguf", "x");
    write_file(uni_dir + "uni.json",
               R"({"version":3,"dir":"v1","base":{"version":"1","file":"base.gguf"},)"
               R"("loras":[{"id":"compose","base":"1","file":"compose.gguf"}]})");
}

void test_speed_test() {
    World world;
    std::atomic<bool> hold{false}, entered{false};
    std::atomic<int> metal{120};
    std::vector<std::string> measured;
    world.measure = [&](const std::string& device, const std::atomic<bool>& cancel) {
        measured.push_back(device);
        entered = true;
        while (hold && !cancel) std::this_thread::sleep_for(std::chrono::milliseconds(2));
        return device == "metal" ? metal.load() : 300;
    };
    uni::set_places_for_testing(world.dir + "uni/", "/usr/bin/true", world.dir + "uni-large/");
    world.start();
    json status = world.trial({{"op", "status"}});
    CHECK(status["ok"] == true && status["installed"] == false && status["test"] == "none" && status["loaded"] == false);
    CHECK(world.trial({{"op", "test"}, {"device", "metal"}, {"threads", 4}})["error"] == "not_installed");
    install_model(world.dir + "uni/");
    CHECK(world.trial({{"op", "test"}, {"device", "cuda"}})["error"] == "invalid");
    CHECK(world.trial({{"op", "nothing"}})["error"] == "invalid" && world.trial(json::array())["error"] == "invalid");

    const auto finish = [&] {
        CHECK(pump_until([&] {
            status = world.trial({{"op", "status"}});
            return status["test"] != "running";
        }));
    };
    CHECK(world.trial({{"op", "test"}, {"device", "metal"}, {"threads", 4}})["ok"] == true);
    finish();
    CHECK(status["installed"] == true && status["version"] == 3 && status["device"] == "metal");
    CHECK(status["test"] == "done" && status["device_ms"] == 120 && status["cpu_ms"] == 300);
    CHECK((measured == std::vector<std::string>{"metal", "cpu"}));

    measured.clear();
    world.trial({{"op", "test"}, {"device", "cpu"}, {"threads", 2}});
    finish();
    CHECK(status["test"] == "done" && status["device_ms"] == 0 && status["cpu_ms"] == 300);
    CHECK((measured == std::vector<std::string>{"cpu"}));
    CHECK(world.measured_context == 0);  // by its slots

    // The 1.7B is another installation, with a context of its own.
    CHECK(world.trial({{"op", "status"}, {"large", "yes"}})["error"] == "invalid");
    CHECK(world.trial({{"op", "status"}, {"large", true}})["installed"] == false);
    CHECK(world.trial({{"op", "test"}, {"device", "cpu"}, {"large", true}})["error"] == "not_installed");
    install_model(world.dir + "uni-large/");
    CHECK(world.trial({{"op", "status"}, {"large", true}})["installed"] == true);
    CHECK(world.trial({{"op", "test"}, {"device", "cpu"}, {"large", true}, {"context_tokens", "x"}})["error"] == "invalid");
    CHECK(world.trial({{"op", "test"}, {"device", "cpu"}, {"large", true}, {"context_tokens", 8192}})["ok"] == true);
    finish();
    CHECK(status["test"] == "done" && world.measured_context == 8192);
    world.trial({{"op", "test"}, {"device", "cpu"}, {"large", true}});
    finish();
    CHECK(world.measured_context == cxxime::Config().uni.large.context_tokens);

    // It does not work there: said without timing the processor.
    measured.clear();
    metal = 0;
    world.trial({{"op", "test"}, {"device", "metal"}});
    finish();
    CHECK(status["test"] == "failed" && measured.size() == 1);

    hold = true;
    entered = false;
    world.trial({{"op", "test"}, {"device", "metal"}});
    CHECK(pump_until([&] { return entered.load(); }));
    CHECK(world.trial({{"op", "test"}, {"device", "cpu"}})["error"] == "busy");
    world.trial({{"op", "cancel"}});
    finish();
    CHECK(status["test"] == "cancelled");
    CHECK(world.trial({{"op", "unload"}})["loaded"] == false);
    // -stop ends a test that runs.
    entered = false;
    world.trial({{"op", "test"}, {"device", "metal"}});
    CHECK(pump_until([&] { return entered.load(); }));
    world.stop();
    uni::set_places_for_testing("", "");
}

// Settings installs or removes the model while the service runs: the next focus sees it.
void test_installed_changes() {
    World world;
    world.real_mixed = true;
    uni::set_places_for_testing(world.dir + "uni/", "/usr/bin/false");
    world.start();
    Typist typist(world);
    CHECK(!typist.last.imeStatus.mixedReady);
    install_model(world.dir + "uni/");
    // The files are read on a worker: the answers after the focus' own have it.
    typist.take([typist.session focusIn]);
    CHECK(pump_until([&] { return static_cast<bool>([typist.session status].imeStatus.mixedReady); }));
    typist.take([typist.session setLanguage:ZYBLanguageMixedTyping]);
    CHECK(typist.last.imeStatus.mixedTyping);
    fs::remove_all(world.dir + "uni");
    typist.take([typist.session focusIn]);
    CHECK(pump_until([&] { return ![typist.session status].imeStatus.mixedReady; }));
    typist.take([typist.session focusIn]);
    CHECK(!typist.last.imeStatus.mixedTyping);
    world.stop();
    uni::set_places_for_testing("", "");
}

void test_exit_order() {
    World world;
    world.start();
    Typist typist(world);
    world.stop();
    const auto place = [&](const char* name) {
        return std::find(world.steps.begin(), world.steps.end(), name) - world.steps.begin();
    };
    const long count = static_cast<long>(world.steps.size());
    CHECK(place("control") < place("correction") && place("plugins") < place("correction"));
    CHECK(place("correction") + 1 == place("memory") && place("memory") + 1 == place("translator"));
    CHECK(place("translator") + 1 == place("uni") && place("uni") + 1 == place("continuation") && place("writer") < count);
    // Stopped for good, as at the end of the process; a new start takes requests again.
    CHECK(UniQueue::instance().write({}, UniQueue::Priority::kAsked, uni::Lora::kCorrect, {}, 1, 10, [](uni::Written) {}) == 0);
    uni::set_places_for_testing(world.dir + "none/", "/usr/bin/false");
    world.start();
    std::atomic<int> answers{0};
    std::atomic<uni::Status> status{uni::Status::kOk};
    CHECK(UniQueue::instance().write({"cpu", 1, 1}, UniQueue::Priority::kAsked, uni::Lora::kCorrect, {}, 1, 2000,
                                     [&](uni::Written written) {
                                         status = written.status;
                                         ++answers;
                                     }) != 0);
    CHECK(pump_until([&] { return answers == 1; }));
    CHECK(status == uni::Status::kUnavailable);
    world.stop();
    uni::set_places_for_testing("", "");
}

struct Case {
    const char* name;
    void (*run)();
};
constexpr Case kCases[] = {{"mixed", test_mixed},
                            {"word_editing", test_word_editing},
                            {"methods_and_select_keys", test_method_commit_and_select_keys},
                           {"long", test_long_lines},
                           {"after", test_text_after_caret},
                           {"correction", test_correction},
                           {"written", test_correction_not_written},
                           {"messages", test_correction_messages},
                           {"closes", test_correction_closes},
                           {"memory", test_memory},
                           {"speed", test_speed_test},
                           {"installed", test_installed_changes},
                           {"exit", test_exit_order}};

}  // namespace

int main(int argc, char** argv) {
    std::setvbuf(stdout, nullptr, _IOLBF, 0);
    const char* bundle = std::getenv("ZHIYI_TEST_DATA_DIR");
    if (!bundle || !*bundle || !fs::exists(bundle)) {
        std::printf("ZHIYI_TEST_DATA_DIR is not set: skipped\n");
        return 77;
    }
    g_data = std::string(bundle) + "/";
    const char* parent = std::getenv("TMPDIR");
    std::string pattern = std::string(parent && *parent ? parent : "/tmp") + "/zhiyi-bridge-uni-XXXXXX";
    if (!mkdtemp(pattern.data())) {
        std::perror("mkdtemp");
        return 1;
    }
    g_root = pattern;
    setenv("ZHIYI_HOME", g_root.c_str(), 1);
    setenv("HOME", g_root.c_str(), 1);
    for (const Case& one : kCases) {
        bool wanted = argc < 2;
        for (int i = 1; i < argc; ++i) wanted = wanted || std::string(argv[i]) == one.name;
        if (!wanted) continue;
        const int before = g_failures;
        @autoreleasepool {
            one.run();
        }
        std::printf("%s: %s\n", one.name, g_failures == before ? "ok" : "FAILED");
    }
    std::error_code ignored;
    fs::remove_all(g_root, ignored);
    if (g_failures != 0) {
        std::printf("%d check(s) failed\n", g_failures.load());
        return 1;
    }
    std::printf("zhiyi_bridge_uni_test: ok\n");
    return 0;
}
