// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The bridge (ZhiyiBridge.h) over the real engine: what the Swift shell calls, in the order it
// calls it. Needs the dictionary bundle of mac/core (ZHIYI_TEST_DATA_DIR; exit 77 without it).
//
// Everything this program writes goes to a new folder under TMPDIR, which ZHIYI_HOME is set to
// before anything runs. The dictionaries are read through a folder of symbolic links to the bundle
// (the bundle is never written; only the copy of its manifest is touched, to start a reload).
//
// Not covered here: the Swift side, a real input method process, voice, Laya.
#import <Foundation/Foundation.h>

#import "ZYBInternal.h"
#import "ZhiyiBridge.h"

#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>

#include <atomic>
#include <chrono>
#include <cstdio>
#include <string>
#include <thread>
#include <vector>

#include <zhiyi/vk_codes.h>

#include <cxxime/aux_code.h>

namespace {

std::atomic<int> g_failures{0};

#define CHECK(condition)                                                                   \
    do {                                                                                   \
        if (!(condition)) {                                                                \
            std::printf("%s:%d: CHECK failed: %s\n", __FILE__, __LINE__, #condition);      \
            g_failures.fetch_add(1);                                                       \
        }                                                                                  \
    } while (0)

NSString* g_root;       // ZHIYI_HOME of this run
NSString* g_bundle;     // the dictionary bundle (read only)
int g_counter = 0;

NSString* fresh_dir(NSString* name) {
    NSString* path = [g_root stringByAppendingFormat:@"/%@-%d", name, ++g_counter];
    [[NSFileManager defaultManager] createDirectoryAtPath:path
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    return [path stringByAppendingString:@"/"];
}

NSString* read_text(NSString* path) {
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
}

BOOL file_exists(NSString* path) { return [[NSFileManager defaultManager] fileExistsAtPath:path]; }

// A data folder: links to the bundle's files, except the two files a test changes, which are
// copies (the bundle itself is never written).
NSString* make_data_dir(BOOL corruptDefault) {
    NSString* dir = fresh_dir(@"data");
    NSFileManager* manager = [NSFileManager defaultManager];
    for (NSString* name in [manager contentsOfDirectoryAtPath:g_bundle error:nil]) {
        if ([name hasPrefix:@"."]) continue;
        NSString* from = [g_bundle stringByAppendingPathComponent:name];
        NSString* to = [dir stringByAppendingString:name];
        if ([name isEqualToString:@"dictionary_manifest.json"] || [name isEqualToString:@"default.json"]) {
            [manager copyItemAtPath:from toPath:to error:nil];
        } else {
            [manager createSymbolicLinkAtPath:to withDestinationPath:from error:nil];
        }
    }
    if (corruptDefault) {
        [@"{ not json" writeToFile:[dir stringByAppendingString:@"default.json"]
                        atomically:NO
                          encoding:NSUTF8StringEncoding
                             error:nil];
    }
    return dir;
}

void write_text(NSString* path, NSString* text) {
    [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    [text writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil];
}

// Runs the main run loop (where the bridge's notifications are queued) until `condition` holds.
BOOL pump_until(BOOL (^condition)(void), double seconds) {
    NSDate* end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (!condition()) {
        if ([end timeIntervalSinceNow] < 0) return NO;
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, true);
        usleep(1000);
    }
    return YES;
}

void pump_for(double seconds) {
    NSDate* end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([end timeIntervalSinceNow] > 0) {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, true);
        usleep(1000);
    }
}

// A number of the runtime JSON, nil when it is not there: json_number(json, @"engine", @"page_size").
NSNumber* json_number(NSString* json, NSString* section, NSString* key) {
    id parsed = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding]
                                                options:0
                                                  error:nil];
    id value = [parsed isKindOfClass:[NSDictionary class]] ? parsed[section][key] : nil;
    return [value isKindOfClass:[NSNumber class]] ? value : nil;
}

ZYBServiceConfiguration* configuration(NSString* data, NSString* user) {
    ZYBServiceConfiguration* config = [[ZYBServiceConfiguration alloc] init];
    config.dataDirectory = data;
    config.userDataDirectory = user;
    config.queryDeadlineMilliseconds = 0;  // the candidates do not depend on the speed
    return config;
}

constexpr ZYBClientCapabilities kMacCapabilities =
    ZYBClientCapabilitySegmentedSelection | ZYBClientCapabilitySegmentedPreeditPresentation;

// The shell's side of one client: what it remembers between keys (as session_test.cc's Typist).
struct Typist {
    ZYBSession* session = nil;
    ZYBKeyResult* last = nil;
    NSMutableString* committed = [NSMutableString string];

    explicit Typist(ZYBSession* s) : session(s) {}

    ZYBKeyResult* send(uint32_t vk, uint32_t modifiers, BOOL up) {
        const BOOL visible = (last.composing || last.predicting) && last.page.items.count > 0;
        ZYBKeyResult* result = [session processKeyCode:vk
                                             modifiers:static_cast<ZYBKeyModifiers>(modifiers)
                                               isKeyUp:up
                                candidateWindowVisible:visible
                                 visibleCandidateCount:static_cast<uint32_t>(last.page.items.count)
                                          wasComposing:last.composing];
        [committed appendString:result.commitText];
        if (!up || result.commitText.length > 0 || result.composing != last.composing ||
            ![result.displayPreedit.text isEqualToString:last.displayPreedit.text]) {
            last = result;
        }
        return result;
    }
    ZYBKeyResult* key(uint32_t vk, uint32_t modifiers = 0) {
        ZYBKeyResult* down = send(vk, modifiers, NO);
        send(vk, modifiers, YES);
        return down;
    }
    void text(const char* letters) {
        for (const char* p = letters; *p; ++p) {
            key(*p == ' ' ? VK_SPACE : static_cast<uint32_t>(toupper(*p)));
        }
    }
    NSString* first() const { return last.page.items.count ? last.page.items[0].text : @""; }
    void apply(ZYBKeyResult* result) {
        [committed appendString:result.commitText];
        last = result;
    }
};

// ---------------------------------------------------------------------------------------------

void test_start_errors() {
    // The normal user data folder is under ZHIYI_HOME while the variable is set.
    CHECK([[ZYBService defaultUserDataDirectoryNamed:@"Example"]
        isEqualToString:[g_root stringByAppendingString:@"/Library/Application Support/Example/"]]);
    CHECK([[ZYBService defaultUserDataDirectoryNamed:@""] isEqualToString:@""]);

    ZYBService* service = [[ZYBService alloc] init];
    NSError* error = nil;

    CHECK(![service startWithConfiguration:[[ZYBServiceConfiguration alloc] init] error:&error]);
    CHECK(error && [error.domain isEqualToString:ZYBErrorDomain] && error.code == ZYBErrorDataMissing);

    error = nil;
    CHECK(![service startWithConfiguration:configuration(@"/nonexistent-zhiyi-data/", fresh_dir(@"user"))
                                     error:&error]);
    CHECK(error.code == ZYBErrorDataMissing);
    // No dictionaries: the engine's box, with the dictionary, the settings and the two folders.
    CHECK([error.userInfo[ZYBStartStepErrorKey] isEqual:@(ZYBStartStepEngine)]);
    NSArray<NSString*>* engine_paths = error.userInfo[ZYBStartPathsErrorKey];
    CHECK(engine_paths.count == 4 &&
          [engine_paths[0] isEqualToString:@"/nonexistent-zhiyi-data/pinyin.dict.bin"] &&
          [engine_paths[2] isEqualToString:@"/nonexistent-zhiyi-data/"]);

    // A package settings file that is not valid: ConfigInvalid, and the message has no path.
    NSString* bad_data = make_data_dir(YES);
    error = nil;
    CHECK(![service startWithConfiguration:configuration(bad_data, fresh_dir(@"user")) error:&error]);
    CHECK(error.code == ZYBErrorConfigInvalid);
    CHECK(error.localizedDescription.length > 0 &&
          [error.localizedDescription rangeOfString:g_root].location == NSNotFound);
    // What the Windows message box names: the step, and the three settings files in its order.
    CHECK([error.userInfo[ZYBStartStepErrorKey] isEqual:@(ZYBStartStepDefaultConfig)]);
    NSArray<NSString*>* paths = error.userInfo[ZYBStartPathsErrorKey];
    CHECK(paths.count == 3 && [paths[0] isEqualToString:[bad_data stringByAppendingString:@"default.json"]] &&
          [paths[2] isEqualToString:[bad_data stringByAppendingString:@"themes.json"]]);

    // The user's settings file is not valid.
    NSString* user = fresh_dir(@"user");
    write_text([user stringByAppendingString:@"default.json"], @"[1, 2");
    error = nil;
    CHECK(![service startWithConfiguration:configuration(make_data_dir(NO), user) error:&error]);
    CHECK(error.code == ZYBErrorConfigInvalid);
    CHECK([error.userInfo[ZYBStartStepErrorKey] isEqual:@(ZYBStartStepUserConfig)]);
    paths = error.userInfo[ZYBStartPathsErrorKey];
    CHECK(paths.count == 3 && [paths[1] isEqualToString:[user stringByAppendingString:@"default.json"]]);

    CHECK(!service.isRunning);
    CHECK([service.runtimeConfigJSON isEqualToString:@""]);
    CHECK([service createSessionWithCapabilities:kMacCapabilities] == nil);
    CHECK(![service enqueueConfigPatch:@"{\"engine\":{\"page_size\":5}}"]);
    [service stop];  // never started: nothing happens
}

// Typing, candidates, clicks, commits, the switches, settings, the menu, the end of a session and
// of the service.
void test_typing_and_lifecycle() {
    NSString* data = make_data_dir(NO);
    NSString* user = fresh_dir(@"user");
    // The package overlay of the Mac app turns the context model off: the same here.
    write_text([user stringByAppendingString:@"default.json"], @"{\"laya\":{\"rank\":false,\"compose\":false,\"next_words\":false}}");
    // A custom phrase with a character outside the Basic Multilingual Plane.
    write_text([user stringByAppendingString:@"phrases/phrases.ini"], @"zyemoji,1=\U0001F600\n");

    ZYBService* service = [[ZYBService alloc] init];
    NSError* error = nil;
    ZYBServiceConfiguration* config = configuration(data, user);
    CHECK([service startWithConfiguration:config error:&error]);
    CHECK(error == nil);
    CHECK(service.isRunning);

    // A second service in the process, and a second start of this one, are refused.
    ZYBService* other = [[ZYBService alloc] init];
    error = nil;
    CHECK(![other startWithConfiguration:configuration(data, fresh_dir(@"user")) error:&error]);
    CHECK(error.code == ZYBErrorAlreadyStarted);
    error = nil;
    CHECK(![service startWithConfiguration:config error:&error]);
    CHECK(error.code == ZYBErrorAlreadyStarted);
    CHECK(service.isRunning);

    // The settings as the runtime JSON.
    NSDictionary* runtime = [NSJSONSerialization
        JSONObjectWithData:[service.runtimeConfigJSON dataUsingEncoding:NSUTF8StringEncoding]
                   options:0
                     error:nil];
    CHECK([runtime isKindOfClass:[NSDictionary class]] && runtime[@"style"] != nil);
    // Issue #95: the three switches; the old laya.enable is no longer written.
    CHECK([runtime[@"laya"][@"rank"] isEqual:@NO] && [runtime[@"laya"][@"compose"] isEqual:@NO] &&
          [runtime[@"laya"][@"next_words"] isEqual:@NO] && runtime[@"laya"][@"enable"] == nil);
    CHECK([runtime[@"laya"][@"promote_position"] isEqual:@1]);

    __block NSMutableArray<NSString*>* changes = [NSMutableArray array];
    __block BOOL changed_on_main = YES;
    service.configDidChange = ^(NSString* json) {
        if (![NSThread isMainThread]) changed_on_main = NO;
        [changes addObject:json];
    };

    ZYBSession* session = [service createSessionWithCapabilities:kMacCapabilities];
    CHECK(session != nil && session.sessionID != 0 && !session.isEnded);
    Typist typist(session);
    typist.apply([session focusIn]);
    CHECK(typist.last.status == ZYBStatusOK && !typist.last.composing);
    CHECK(typist.last.imeStatus.chineseMode && typist.last.imeStatus.chinesePunct);

    // ---- type 'nihao' ----
    for (const char* p = "nihao"; *p; ++p) {
        ZYBKeyResult* down = typist.key(static_cast<uint32_t>(toupper(*p)));
        CHECK(down.status == ZYBStatusOK && down.composing && down.eaten);
        CHECK(down.commitText.length == 0);
    }
    CHECK(typist.last.composing);
    CHECK([typist.last.displayPreedit.text isEqualToString:@"ni'hao"]);
    CHECK([typist.last.logicalPreedit.text isEqualToString:@"nihao"]);
    CHECK(typist.last.hasSyllableBoundaries);
    CHECK(typist.last.displayPreedit.cursor == 6 && typist.last.displayPreedit.convertedPrefix == 0);
    CHECK(typist.last.displayPreedit.focusedStart <= typist.last.displayPreedit.focusedEnd &&
          typist.last.displayPreedit.focusedEnd <= typist.last.displayPreedit.text.length);
    ZYBCandidatePage* page = typist.last.page;
    CHECK(page.items.count >= 3 && page.items.count <= 9);
    CHECK(page.highlighted == 0 && page.pageOffset == 0 && page.pageCurrent == 1 && page.pageTotal >= 1);
    CHECK(page.items[0].text.length > 0);
    CHECK(typist.last.candidateRevision >= 1);
    NSString* first = typist.first();
    std::printf("'nihao': preedit %s, %lu candidates, first %s, page %lu of %lu\n",
                typist.last.displayPreedit.text.UTF8String, (unsigned long)page.items.count,
                first.UTF8String, (unsigned long)page.pageCurrent, (unsigned long)page.pageTotal);

    // ---- a click on the first candidate commits it ----
    ZYBKeyResult* clicked = [session selectCandidateAtIndex:0 revision:typist.last.candidateRevision];
    CHECK(clicked.status == ZYBStatusOK);
    CHECK([clicked.commitText isEqualToString:first]);
    CHECK(!clicked.composing || clicked.displayPreedit.text.length > 0);
    typist.apply(clicked);
    if (typist.last.composing) typist.key(VK_ESCAPE);
    CHECK(!typist.last.composing);

    // ---- a click on a page that is not the one shown: stale, nothing picked ----
    typist.text("ni");
    const uint64_t old_revision = typist.last.candidateRevision;
    typist.text("h");
    CHECK(typist.last.candidateRevision != old_revision);
    ZYBKeyResult* stale = [session selectCandidateAtIndex:0 revision:old_revision];
    CHECK(stale.status == ZYBStatusStaleCandidate);
    CHECK(stale.commitText.length == 0 && stale.composing);
    CHECK(stale.page.items.count > 0);
    typist.key(VK_ESCAPE);
    CHECK(!typist.last.composing);

    // ---- the space bar commits the first candidate ----
    [typist.committed setString:@""];
    typist.text("nihao");
    typist.key(VK_SPACE);
    CHECK([typist.committed isEqualToString:first]);

    // ---- the application ends the composition: commit as typed, or clear ----
    typist.text("nihao");
    ZYBKeyResult* ended = [session commitComposition];
    // (The engine commits what the window highlights, not the letters: see the report.)
    CHECK(ended.status == ZYBStatusOK && [ended.commitText isEqualToString:first] && !ended.composing);
    typist.apply(ended);
    typist.text("ni");
    ZYBKeyResult* cleared = [session clearComposition];
    CHECK(cleared.status == ZYBStatusOK && cleared.commitText.length == 0 && !cleared.composing);
    typist.apply(cleared);

    // ---- a character outside the BMP: the custom phrase, UTF-8 to UTF-16 ----
    [typist.committed setString:@""];
    typist.text("zyemoji");
    NSString* emoji = @"\U0001F600";
    BOOL found = NO;
    NSInteger emoji_index = 0;
    for (NSUInteger i = 0; i < typist.last.page.items.count; ++i) {
        if ([typist.last.page.items[i].text isEqualToString:emoji]) {
            found = YES;
            emoji_index = static_cast<NSInteger>(i);
        }
    }
    CHECK(found);
    if (found) {
        CHECK(typist.last.page.items[emoji_index].text.length == 2);  // a surrogate pair
        ZYBKeyResult* picked = [session selectCandidateAtIndex:emoji_index revision:typist.last.candidateRevision];
        CHECK([picked.commitText isEqualToString:emoji] && picked.commitText.length == 2);
        typist.apply(picked);
    }
    if (typist.last.composing) typist.key(VK_ESCAPE);

    // ---- a partly selected composition: offsets in UTF-16 units ----
    typist.text("nihao");
    NSInteger partial = -1;
    for (NSUInteger i = 0; i < typist.last.page.items.count; ++i) {
        if (typist.last.page.items[i].text.length == 1) {
            partial = static_cast<NSInteger>(i);
            break;
        }
    }
    if (partial >= 0) {
        ZYBKeyResult* half = [session selectCandidateAtIndex:partial revision:typist.last.candidateRevision];
        CHECK(half.status == ZYBStatusOK);
        if (half.composing) {
            // "你hao": the converted prefix is one unit, the cursor is at the end, no byte offsets.
            CHECK(half.displayPreedit.convertedPrefix >= 1);
            CHECK(half.displayPreedit.cursor <= half.displayPreedit.text.length);
            CHECK(half.displayPreedit.convertedPrefix <= half.displayPreedit.focusedStart);
            CHECK(half.displayPreedit.focusedEnd <= half.displayPreedit.text.length);
            CHECK(half.logicalPreedit.text.length <= half.displayPreedit.text.length);
            std::printf("partial pick: preedit %s, prefix %lu, focus %lu-%lu, cursor %lu\n",
                        half.displayPreedit.text.UTF8String, (unsigned long)half.displayPreedit.convertedPrefix,
                        (unsigned long)half.displayPreedit.focusedStart,
                        (unsigned long)half.displayPreedit.focusedEnd, (unsigned long)half.displayPreedit.cursor);
        }
        typist.apply(half);
    }
    if (typist.last.composing) typist.key(VK_ESCAPE);

    // ---- the switches ----
    ZYBStatusResult* english = [session toggleChinese];
    CHECK(english.status == ZYBStatusOK && !english.imeStatus.chineseMode);
    // English mode completes words (a letter opens a composition); letter by letter it does not.
    ZYBKeyResult* word = typist.key('B');
    CHECK(word.composing && word.eaten);
    typist.key(VK_ESCAPE);
    CHECK([session setEnglishWords:NO].imeStatus.englishWords == NO);
    ZYBKeyResult* plain = typist.key('B');
    CHECK(!plain.composing && !plain.eaten);  // the letter goes to the application
    CHECK([session setEnglishWords:YES].imeStatus.englishWords);
    ZYBStatusResult* chinese = [session toggleChinese];
    CHECK(chinese.status == ZYBStatusOK && chinese.imeStatus.chineseMode);
    ZYBStatusResult* shape = [session toggleFullShape];
    CHECK(shape.status == ZYBStatusOK && shape.imeStatus.fullShape);
    CHECK([session toggleFullShape].imeStatus.fullShape == NO);
    CHECK([session togglePunctuation].imeStatus.chinesePunct == NO);
    CHECK([session togglePunctuation].imeStatus.chinesePunct == YES);
    CHECK([session status].status == ZYBStatusOK);
    ZYBStatusResult* mode = [session switchInputMode:ZYBInputModeWubi];
    CHECK(mode.status == ZYBStatusOK && mode.imeStatus.inputMode == ZYBInputModeWubi);
    CHECK([session switchInputMode:ZYBInputModePinyin].imeStatus.inputMode == ZYBInputModePinyin);
    CHECK([session syncCapsLock:YES].imeStatus.capsLock);
    CHECK([session syncCapsLock:NO].imeStatus.capsLock == NO);
    // Caps Lock as a key: eaten, down and up.
    ZYBKeyResult* caps_down = typist.send(VK_CAPITAL, ZYBKeyModifierCapsLock, NO);
    CHECK(caps_down.eaten && caps_down.status == ZYBStatusOK);
    ZYBKeyResult* caps_up = typist.send(VK_CAPITAL, 0, YES);
    CHECK(caps_up.eaten && caps_up.keyUpHandled);
    CHECK([session syncCapsLock:NO].status == ZYBStatusOK);

    // ---- context, input target, privacy ----
    CHECK([session setContext:@"text" textRead:YES newInputBox:NO]);
    CHECK([session setContext:@"" textRead:NO newInputBox:YES]);
    CHECK([session setContext:@"" textRead:NO newInputBox:NO]);
    NSMutableString* long_context = [NSMutableString string];
    for (int i = 0; i < 600; ++i) [long_context appendString:@"\U0001F600"];
    CHECK([session setContext:long_context textRead:YES newInputBox:NO]);  // cut to 1024 units
    CHECK([session setInputTargetApp:@"com.example.app" windowTitle:@""]);
    // A password box and another box after it.
    CHECK([session setPrivateInput:YES]);
    CHECK([session setPrivateInput:NO]);

    // ---- settings: a style key and a patch both come back through configDidChange ----
    const NSUInteger before_changes = changes.count;
    ZYBStatusResult* shuangpin = [session setPinyinStyle:ZYBPinyinStyleShuangpin];
    CHECK(shuangpin.status == ZYBStatusOK && shuangpin.imeStatus.pinyinStyle == ZYBPinyinStyleShuangpin);
    // Initials, which Windows 1.8.3 removed (#79), is full pinyin.
    CHECK([[session setPinyinStyle:ZYBPinyinStyleInitials] imeStatus].pinyinStyle == ZYBPinyinStyleFull);
    CHECK(pump_until(^BOOL {
      return changes.count > before_changes;
    }, 20));
    CHECK(changed_on_main);
    CHECK([[session setPinyinStyle:ZYBPinyinStyleFull] status] == ZYBStatusOK);
    const NSUInteger before_page = changes.count;
    CHECK(![service enqueueConfigPatch:@"{\"engine\":"]);   // not JSON
    CHECK(![service enqueueConfigPatch:@"[1]"]);            // not an object
    CHECK(![service enqueueConfigPatch:@""]);
    CHECK([service enqueueConfigPatch:@"{\"engine\":{\"page_size\":5}}"]);
    CHECK(pump_until(^BOOL {
      return changes.count > before_page && [json_number(changes.lastObject, @"engine", @"page_size") isEqual:@5];
    }, 20));
    CHECK([json_number(service.runtimeConfigJSON, @"engine", @"page_size") isEqual:@5]);
    CHECK(changed_on_main);
    // The next key sees the new settings: five to a page.
    typist.key(VK_ESCAPE);
    typist.text("shi");
    CHECK(typist.last.composing && typist.last.page.items.count == 5);
    typist.key(VK_ESCAPE);
    CHECK(file_exists([user stringByAppendingString:@"default.json"]));
    CHECK([read_text([user stringByAppendingString:@"default.json"]) containsString:@"page_size"]);

    // ---- the menu ----
    ZYBImeStatus* status = [session status].imeStatus;
    NSArray<ZYBMenuItem*>* menu = [service menuItemsForStatus:status includeSettings:YES];
    CHECK(menu.count == 12);  // no Initials item since 1.8.3 (#79)
    CHECK(menu.firstObject.command == ZYBMenuCommandChinese && menu.firstObject.checked);
    CHECK(menu[1].command == ZYBMenuCommandEnglish && !menu[1].checked);
    NSUInteger state_commands = 0, groups = 0;
    BOOL has_settings = NO, has_exit = NO;
    for (ZYBMenuItem* item in menu) {
        CHECK(item.title.length > 0);
        if (item.isStateCommand) ++state_commands;
        if (item.startsGroup) ++groups;
        if (item.command == ZYBMenuCommandSettings) has_settings = YES;
        if (item.command == ZYBMenuCommandExit) has_exit = YES;
    }
    CHECK(has_settings && has_exit && state_commands == 9 && groups == 5);
    NSArray<ZYBMenuItem*>* menu_without = [service menuItemsForStatus:status includeSettings:NO];
    CHECK(menu_without.count == 11);
    CHECK(menu_without[menu_without.count - 2].command == ZYBMenuCommandAbout &&
          menu_without[menu_without.count - 2].startsGroup);
    NSString* summary = [service summaryForStatus:status];
    CHECK(summary.length > 0 && [summary containsString:@" · "]);
    std::printf("menu: %s | summary: %s (chinese ui %d)\n", menu.firstObject.title.UTF8String,
                summary.UTF8String, service.uiLanguageIsChinese);
    ZYBImeStatus* english_status = [session toggleChinese].imeStatus;
    CHECK([[service menuItemsForStatus:english_status includeSettings:YES][1] checked]);

    // ---- the engine's switch states are saved at stop ----
    CHECK([session toggleChinese].imeStatus.chineseMode);  // back to Chinese
    CHECK(![[session toggleChinese] imeStatus].chineseMode);  // English for the next start

    // ---- save tick, from another thread ----
    std::atomic<bool> saved{false};
    {
        std::thread saver([&] { saved = [service saveTick]; });
        saver.join();
    }
    CHECK(saved.load());

    // ---- end of a session ----
    ZYBSession* second = [service createSessionWithCapabilities:0];
    CHECK(second != nil && second.sessionID != session.sessionID);
    [second end];
    CHECK(second.isEnded);
    [second end];  // idempotent
    ZYBKeyResult* gone = [second processKeyCode:'A'
                                      modifiers:0
                                        isKeyUp:NO
                         candidateWindowVisible:NO
                          visibleCandidateCount:0
                                   wasComposing:NO];
    CHECK(gone.status == ZYBStatusInvalidSession && !gone.eaten && !gone.composing);
    CHECK([second status].status == ZYBStatusInvalidSession);
    CHECK(![second setContext:@"x" textRead:YES newInputBox:NO]);

    // ---- stop ----
    typist.text("ni");  // a composition is open when the service stops
    [service stop];
    CHECK(!service.isRunning);
    CHECK(session.isEnded);
    CHECK([session status].status == ZYBStatusInvalidSession);
    CHECK([session commitComposition].status == ZYBStatusInvalidSession);
    CHECK([service createSessionWithCapabilities:kMacCapabilities] == nil);
    CHECK(![service enqueueConfigPatch:@"{\"engine\":{\"page_size\":6}}"]);
    [service stop];  // idempotent
    [session end];   // after the stop: nothing happens
    // The saves of the exit sequence.
    NSString* input_state = read_text([user stringByAppendingString:@"input_state.json"]);
    CHECK(input_state != nil && [input_state containsString:@"\"chinese_mode\": false"]);

    // ---- the same user data started again keeps the switch state ----
    ZYBService* again = [[ZYBService alloc] init];
    error = nil;
    CHECK([again startWithConfiguration:configuration(data, user) error:&error]);
    ZYBSession* restarted = [again createSessionWithCapabilities:kMacCapabilities];
    CHECK(restarted != nil);
    CHECK([restarted status].imeStatus.chineseMode == NO);
    CHECK([json_number(again.runtimeConfigJSON, @"engine", @"page_size") isEqual:@5]);  // the written settings
    [again stop];
}

// The refresh notification: from a worker thread to the main queue, never inside a call.
void test_candidates_notification() {
    NSString* data = make_data_dir(NO);
    NSString* user = fresh_dir(@"user");
    ZYBService* service = [[ZYBService alloc] init];
    ZYBServiceConfiguration* config = configuration(data, user);
    config.backgroundRefresh = YES;
    config.nextWordsSourceForTesting = ^NSArray<NSString*>*(NSString* language) {
        return [language isEqualToString:@"zh"] ? @[ @"世界", @"朋友" ] : @[];
    };
    NSError* error = nil;
    CHECK([service startWithConfiguration:config error:&error]);

    // The shipped settings have the model on: 256 units of the text before the caret are read.
    CHECK(service.contextReadUnits == 256);
    CHECK(!service.voicePluginChosen);

    // The capabilities the engine keeps: voice is never there; refresh and next words are, with
    // backgroundRefresh.
    const ZYBClientCapabilities everything =
        kMacCapabilities | ZYBClientCapabilityCandidateRefresh | ZYBClientCapabilityVoiceInput |
        ZYBClientCapabilityVoiceKey | ZYBClientCapabilityNextWords | ZYBClientCapabilityAuxCode |
        ZYBClientCapabilityLongContext;
    const ZYBClientCapabilities without_refresh =
        kMacCapabilities | ZYBClientCapabilityAuxCode | ZYBClientCapabilityLongContext;
    ZYBSession* session = [service createSessionWithCapabilities:everything];
    CHECK(session != nil);
    const uint64_t kept = [session coreForTesting]->sessions().client_capabilities(session.sessionID);
    // The bridge adds the key of 混输, which it reads itself (1.9.6).
    CHECK(kept == (without_refresh | ZYBClientCapabilityCandidateRefresh | ZYBClientCapabilityNextWords |
                   ZYBClientCapabilityMixedShortcut));

    __block int notifications = 0;
    __block BOOL on_main = YES;
    __weak ZYBSession* weak_session = session;
    session.candidatesDidChange = ^{
      if (![NSThread isMainThread]) on_main = NO;
      ++notifications;
      (void)weak_session;
    };
    Typist typist(session);
    typist.apply([session focusIn]);
    typist.text("nihao");
    std::printf("laya on (not built): %lu candidates for 'nihao'\n", (unsigned long)typist.last.page.items.count);
    typist.key(VK_SPACE);
    CHECK(typist.committed.length > 0);
    CHECK(pump_until(^BOOL {
      return notifications > 0;
    }, 20));
    CHECK(on_main && notifications >= 1);
    ZYBKeyResult* words = [session refreshCandidates];
    CHECK(words.status == ZYBStatusOK && words.predicting && !words.composing);
    CHECK(words.page.items.count == 2 && [words.page.items[0].text isEqualToString:@"世界"]);
    // A digit types the word.
    ZYBKeyResult* digit = [session processKeyCode:'1'
                                        modifiers:0
                                          isKeyUp:NO
                           candidateWindowVisible:YES
                            visibleCandidateCount:2
                                     wasComposing:NO];
    CHECK([digit.commitText isEqualToString:@"世界"] && digit.eaten);

    // Without a handler nothing is delivered (the session is not shown).
    session.candidatesDidChange = nil;
    const int seen = notifications;
    typist.apply(digit);
    typist.text("nihao");
    typist.key(VK_SPACE);
    pump_for(0.5);
    CHECK(notifications == seen);

    // A service without backgroundRefresh drops the two capabilities.
    [service stop];
    ZYBService* plain = [[ZYBService alloc] init];
    CHECK([plain startWithConfiguration:configuration(data, fresh_dir(@"user")) error:&error]);
    ZYBSession* plain_session = [plain createSessionWithCapabilities:everything];
    CHECK(plain_session != nil);
    CHECK([plain_session coreForTesting]->sessions().client_capabilities(plain_session.sessionID) ==
          (without_refresh | ZYBClientCapabilityMixedShortcut));
    [plain stop];
    CHECK(plain.contextReadUnits == 0);
}

// Typing on the main thread while other threads change the settings, read them, save, and the
// dictionary monitor reloads: the case for the thread sanitizer.
void test_threads() {
    NSString* data = make_data_dir(NO);
    NSString* user = fresh_dir(@"user");
    write_text([user stringByAppendingString:@"default.json"], @"{\"laya\":{\"rank\":false,\"compose\":false,\"next_words\":false}}");
    ZYBService* service = [[ZYBService alloc] init];
    NSError* error = nil;
    CHECK([service startWithConfiguration:configuration(data, user) error:&error]);
    __block int changes = 0;
    service.configDidChange = ^(NSString*) {
      ++changes;
    };
    ZYBSession* session = [service createSessionWithCapabilities:kMacCapabilities];
    Typist typist(session);
    typist.apply([session focusIn]);

    std::atomic<bool> running{true};
    std::atomic<int> patches{0}, saves{0}, reads{0};
    std::thread settings([&] {
        for (int i = 0; running.load() && i < 6; ++i) {
            if ([service enqueueConfigPatch:(i % 2 ? @"{\"engine\":{\"page_size\":9}}"
                                                    : @"{\"engine\":{\"page_size\":6}}")]) {
                patches.fetch_add(1);
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(300));
        }
    });
    std::thread reader([&] {
        while (running.load()) {
            @autoreleasepool {
                if ([service runtimeConfigJSON].length > 0) reads.fetch_add(1);
                if ([service uiLanguageIsChinese] || true) {}
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(5));
        }
    });
    std::thread saver([&] {
        while (running.load()) {
            if ([service saveTick]) saves.fetch_add(1);
            std::this_thread::sleep_for(std::chrono::milliseconds(50));
        }
    });
    // The manifest copy is touched: the monitor reloads the dictionaries on its own thread.
    NSString* manifest = [data stringByAppendingString:@"dictionary_manifest.json"];
    utimes(manifest.fileSystemRepresentation, nullptr);

    double worst = 0;
    int typed = 0;
    const auto until = std::chrono::steady_clock::now() + std::chrono::seconds(5);
    while (std::chrono::steady_clock::now() < until) {
        @autoreleasepool {
            const auto begin = std::chrono::steady_clock::now();
            typist.text("nihao");
            const double ms =
                std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - begin).count() / 5;
            worst = std::max(worst, ms);
            if (typist.last.status != ZYBStatusOK) CHECK(typist.last.status == ZYBStatusOK);
            typist.key(VK_ESCAPE);
            ++typed;
            pump_for(0.001);  // lets the notifications of the writer through
        }
    }
    running = false;
    settings.join();
    reader.join();
    saver.join();
    CHECK(typed > 20);
    CHECK(patches.load() >= 4 && saves.load() > 3 && reads.load() > 3);
    pump_for(0.2);
    std::printf("threads: %d rounds of 'nihao', worst key %.1f ms (settings applied %d times, %d saves)\n",
                typed, worst, changes, saves.load());
    [service stop];
}

// A dictionary reload (the manifest of the data folder changes while the service runs) rebuilds the
// engine and keeps an open composition (read again from the letters typed); the shell is told
// all the same, because it must show the page of the new dictionaries (and remove its marked text
// when a composition could not be kept): the adapter answers candidatesDidChange with
// refreshCandidates.
void test_reload_notifies_sessions() {
    NSString* data = make_data_dir(NO);
    NSString* user = fresh_dir(@"user");
    ZYBService* service = [[ZYBService alloc] init];
    NSError* error = nil;
    CHECK([service startWithConfiguration:configuration(data, user) error:&error]);
    ZYBSession* typing = [service createSessionWithCapabilities:kMacCapabilities];
    ZYBSession* quiet = [service createSessionWithCapabilities:kMacCapabilities];  // no handler
    __block int notified = 0;
    __block BOOL on_main = YES;
    typing.candidatesDidChange = ^{
      if (![NSThread isMainThread]) on_main = NO;
      ++notified;
    };
    Typist typist(typing);
    typist.apply([typing focusIn]);
    typist.text("nihao");
    CHECK(typist.last.composing);
    // The user moved the highlight to the second candidate and has a page of at least two.
    typist.key(VK_DOWN);
    CHECK(typist.last.page.items.count >= 2 && typist.last.page.highlighted == 1);
    NSString* highlighted_text = typist.last.page.items[1].text;
    pump_for(0.3);
    CHECK(notified == 0);  // nothing reloaded yet

    NSString* manifest = [data stringByAppendingString:@"dictionary_manifest.json"];
    utimes(manifest.fileSystemRepresentation, nullptr);
    CHECK(pump_until(^BOOL {
      return notified > 0;
    }, 20));
    CHECK(on_main);
    // The shell's answer to the notice: what the engine holds now. Whether it kept the composition
    // or not, the answer is the truth the shell shows.
    ZYBKeyResult* now = [typing refreshCandidates];
    // The reload keeps the composition (the engine reads the letters again in the new
    // dictionaries), so the answer is OK with the same preedit. A composition that cannot be read
    // again (English words) would answer "failed" (nothing to show), which is what tells the shell
    // to remove its marked text; the adapter keeps that branch.
    CHECK(now.composing && now.status == ZYBStatusOK);
    CHECK([now.logicalPreedit.text isEqualToString:typist.last.logicalPreedit.text]);
    // ... with the highlight where the user left it (the page and the picks are covered by
    // mac/core/tests/session_test.cc): the key after the notice acts on what is shown.
    CHECK(now.page.highlighted == 1);
    CHECK(now.page.items.count >= 2 && [now.page.items[1].text isEqualToString:highlighted_text]);
    typist.apply(now);
    typist.committed = [NSMutableString string];
    typist.key(VK_SPACE);
    CHECK([typist.committed isEqualToString:highlighted_text]);
    std::printf("reload: %d notice(s); composition after the reload: %s\n", notified,
                now.composing ? "kept" : "dropped");
    CHECK(quiet != nil);
    [service stop];
}

// The service's own save worker (once a second) may write into the folder while it is removed:
// the removal then fails (not empty) or the folder is made again at once. Remove until it is gone.
void remove_folder_for_good(NSString* path) {
    for (int attempt = 0; attempt < 40 && file_exists(path); ++attempt) {
        [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
        if (file_exists(path)) usleep(50 * 1000);
    }
}

// The user data folder is made again when it is removed while the service runs, so that what the
// save worker and the exit sequence write is not lost.
void test_user_folder_is_made_again() {
    NSString* data = make_data_dir(NO);
    NSString* user = fresh_dir(@"user");
    ZYBService* service = [[ZYBService alloc] init];
    NSError* error = nil;
    CHECK([service startWithConfiguration:configuration(data, user) error:&error]);
    ZYBSession* session = [service createSessionWithCapabilities:kMacCapabilities];
    Typist typist(session);
    typist.apply([session focusIn]);
    typist.text("nihao");
    typist.key(VK_SPACE);
    CHECK(typist.committed.length > 0);

    remove_folder_for_good(user);
    CHECK(!file_exists(user));
    CHECK([service saveTick]);
    CHECK(file_exists([user stringByAppendingString:@"input_state.json"]));

    // And at the exit.
    remove_folder_for_good(user);
    [session toggleChinese];  // the state changed since the last save
    [service stop];
    CHECK(file_exists([user stringByAppendingString:@"input_state.json"]));
}

// Windows 1.8.2 for the shell: the expanded panel (#69), the text around the caret (#63,
// engine.auto_space) and the settings flags that say when to read it.
void test_panel_and_caret() {
    NSString* data = make_data_dir(NO);
    NSString* user = fresh_dir(@"user");
    write_text([user stringByAppendingString:@"default.json"],
               @"{\"laya\":{\"rank\":false,\"compose\":false,\"next_words\":false},\"style\":{\"layout\":\"horizontal\",\"expand_on_down\":true}}");
    ZYBService* service = [[ZYBService alloc] init];
    NSError* error = nil;
    CHECK([service startWithConfiguration:configuration(data, user) error:&error]);
    CHECK(!service.autoPairWanted);    // punctuation.auto_pair is off by default
    CHECK(service.caretBeforeWanted);  // engine.auto_space with "en": on by default

    // ---- the expanded panel ----
    ZYBSession* session =
        [service createSessionWithCapabilities:kMacCapabilities | ZYBClientCapabilityExpandedPanel];
    Typist typist(session);
    typist.apply([session focusIn]);
    const auto key = [&](uint32_t vk, uint32_t modifiers, ZYBCaretText caret, BOOL panel) {
        ZYBKeyResult* results[2];
        for (int up = 0; up < 2; ++up) {
            const BOOL visible = typist.last.composing && typist.last.page.items.count > 0;
            results[up] = [session processKeyCode:vk
                                        modifiers:static_cast<ZYBKeyModifiers>(modifiers)
                                          isKeyUp:up
                           candidateWindowVisible:visible
                            visibleCandidateCount:static_cast<uint32_t>(typist.last.page.items.count)
                                     wasComposing:typist.last.composing
                                        caretText:caret
                           expandedPanelSupported:panel
                                 typedMayBeLogged:NO];
            [typist.committed appendString:results[up].commitText];
            if (!up) typist.last = results[0];
        }
        return results[0];
    };
    for (const char* p = "shi"; *p; ++p) key(static_cast<uint32_t>(toupper(*p)), 0, ZYBCaretText{}, YES);
    CHECK(typist.last.composing && typist.last.expandedPanel != nil);
    CHECK(typist.last.expandedPanel.allowed && !typist.last.expandedPanel.open);
    ZYBKeyResult* down = key(VK_DOWN, 0, ZYBCaretText{}, YES);
    CHECK(down.status == ZYBStatusOK && down.expandedPanel.open);
    ZYBExpandedPanel* panel = down.expandedPanel;
    CHECK(panel.cells.count > typist.last.page.items.count);
    CHECK(panel.cells.count <= 50);
    CHECK(panel.highlightRow >= 0);
    for (ZYBExpandedCell* cell in panel.cells) {
        CHECK(cell.candidate.text.length > 0 && cell.span >= 1 && cell.column >= 0 && cell.row >= 0);
    }
    // The wheel steps, the button closes and opens it.
    ZYBKeyResult* step = [session expandedPanelAction:ZYBExpandedPanelActionStepNext
                         candidateWindowVisible:YES
                          visibleCandidateCount:static_cast<uint32_t>(typist.last.page.items.count)
                         expandedPanelSupported:YES];
    CHECK(step.status == ZYBStatusOK && step.expandedPanel.open);
    CHECK(step.expandedPanel.highlighted != panel.highlighted);
    typist.apply(step);
    ZYBKeyResult* closed = [session expandedPanelAction:ZYBExpandedPanelActionClose
                           candidateWindowVisible:YES
                            visibleCandidateCount:static_cast<uint32_t>(typist.last.page.items.count)
                           expandedPanelSupported:YES];
    CHECK(closed.status == ZYBStatusOK && closed.composing && !closed.expandedPanel.open);
    typist.apply(closed);
    ZYBKeyResult* opened = [session expandedPanelAction:ZYBExpandedPanelActionOpen
                           candidateWindowVisible:YES
                            visibleCandidateCount:static_cast<uint32_t>(typist.last.page.items.count)
                           expandedPanelSupported:YES];
    CHECK(opened.expandedPanel.open);
    typist.apply(opened);
    // A click on the last cell commits it.
    panel = typist.last.expandedPanel;
    ZYBExpandedCell* last_cell = panel.cells.lastObject;
    const NSInteger global = panel.firstIndex + static_cast<NSInteger>(panel.cells.count) - 1;
    [typist.committed setString:@""];
    ZYBKeyResult* picked = [session selectGlobalCandidateAtIndex:global revision:typist.last.candidateRevision];
    CHECK(picked.status == ZYBStatusOK && !picked.composing);
    CHECK([picked.commitText isEqualToString:last_cell.candidate.text]);
    typist.apply(picked);
    // Without a composition there is nothing to open.
    CHECK([session expandedPanelAction:ZYBExpandedPanelActionOpen
           candidateWindowVisible:NO
            visibleCandidateCount:0
           expandedPanelSupported:YES].status == ZYBStatusProcessFailed);
    // A window that does not draw it: no view, Down moves as before.
    for (const char* p = "shi"; *p; ++p) key(static_cast<uint32_t>(toupper(*p)), 0, ZYBCaretText{}, NO);
    CHECK(typist.last.composing && typist.last.expandedPanel == nil);
    key(VK_ESCAPE, 0, ZYBCaretText{}, NO);
    // The old selector is the same as no caret text and no panel.
    typist.text("shi");
    CHECK(typist.last.composing && typist.last.expandedPanel == nil && typist.last.caretShift == 0);
    typist.key(VK_ESCAPE);

    // ---- auto space: the character before the caret ----
    ZYBCaretText letter{ZYBCaretTextBeforeOnly, 'a', 0};
    [typist.committed setString:@""];
    key('X', 0, letter, NO);
    key('I', 0, ZYBCaretText{}, NO);
    key('E', 0, ZYBCaretText{}, NO);
    key(VK_SPACE, 0, ZYBCaretText{}, NO);
    CHECK([typist.committed hasPrefix:@" "] && typist.committed.length > 1);

    // ---- auto pair, once the settings turn it on ----
    CHECK([service enqueueConfigPatch:@"{\"punctuation\":{\"auto_pair\":true}}"]);
    CHECK(pump_until(^BOOL { return service.autoPairWanted; }, 5));
    ZYBCaretText around{ZYBCaretTextRead, 0, 0};
    ZYBKeyResult* pair = key('9', ZYBKeyModifierShift, around, NO);
    CHECK([pair.commitText isEqualToString:@"（）"] && pair.caretShift == -1);
    ZYBCaretText before_closer{ZYBCaretTextRead, 0xFF08, 0xFF09};
    ZYBKeyResult* over = key('0', ZYBKeyModifierShift, before_closer, NO);
    CHECK(over.eaten && over.commitText.length == 0 && over.caretShift == 1);
    // Both flags: "read" wins.
    ZYBCaretText both{ZYBCaretTextRead | ZYBCaretTextBeforeOnly, 0, 0};
    pair = key('9', ZYBKeyModifierShift, both, NO);
    CHECK(pair.caretShift == -1);
    // Nothing read: as before.
    pair = key('9', ZYBKeyModifierShift, ZYBCaretText{}, NO);
    CHECK([pair.commitText isEqualToString:@"（"] && pair.caretShift == 0);
    CHECK([service enqueueConfigPatch:@"{\"engine\":{\"auto_space\":false}}"]);
    CHECK(pump_until(^BOOL { return !service.caretBeforeWanted; }, 5));

    [session end];
    [service stop];
}

// Issue #62 / #76 / PR #88: the language requests, Traditional's methods and tables, the new
// status bits and the composition-only flag, through the bridge. The data folder has no
// Traditional dictionary (its link is removed): Traditional is not offered, and asking for it
// changes nothing.
void test_languages() {
    NSString* data = make_data_dir(NO);
    [[NSFileManager defaultManager] removeItemAtPath:[data stringByAppendingString:@"pinyin-hant.dict.bin"]
                                               error:nil];
    NSString* user = fresh_dir(@"user-languages");
    ZYBService* service = [[ZYBService alloc] init];
    NSError* error = nil;
    CHECK([service startWithConfiguration:configuration(data, user) error:&error]);
    ZYBSession* session =
        [service createSessionWithCapabilities:kMacCapabilities | ZYBClientCapabilityCompositionOnly];
    Typist typist(session);
    typist.apply([session focusIn]);
    ZYBImeStatus* status = [session status].imeStatus;
    CHECK(status.chineseMode && !status.traditional && !status.zhuyin && !status.jyutping && status.table == 0);

    // English commits what is typed, as the switch keys do.
    typist.text("ni");
    CHECK(typist.last.composing);
    ZYBKeyResult* english = [session setLanguage:ZYBLanguageEnglish];
    CHECK(english.status == ZYBStatusOK && [english.commitText isEqualToString:@"ni"] && !english.composing);
    CHECK(!english.imeStatus.chineseMode);
    // Traditional is not ticked (nor installed): nothing changes.
    ZYBKeyResult* traditional = [session setLanguage:ZYBLanguageTraditional];
    CHECK(traditional.status == ZYBStatusOK && !traditional.imeStatus.chineseMode &&
          !traditional.imeStatus.traditional);
    ZYBKeyResult* next = [session setLanguage:ZYBLanguageNext];
    CHECK(next.status == ZYBStatusOK && next.imeStatus.chineseMode && !next.imeStatus.traditional);
    // Only English ticked (a user who ticked Traditional and English, without its data here):
    // Simplified changes nothing until it is ticked again (languages.cycle, as the settings
    // program's Languages & input page writes it), then it switches.
    auto simplified_switches = ^BOOL {
        [session setLanguage:ZYBLanguageEnglish];
        return [session setLanguage:ZYBLanguageSimplified].imeStatus.chineseMode;
    };
    CHECK([service enqueueConfigPatch:@"{\"languages\":{\"cycle\":[\"en\"]}}"]);
    CHECK(pump_until(^BOOL { return !simplified_switches(); }, 5));
    ZYBKeyResult* simplified = [session setLanguage:ZYBLanguageSimplified];
    CHECK(simplified.status == ZYBStatusOK && !simplified.imeStatus.chineseMode);
    CHECK([service enqueueConfigPatch:@"{\"languages\":{\"cycle\":[\"zh_hans\",\"en\"]}}"]);
    CHECK(pump_until(simplified_switches, 5));
    {
        NSString* settings_path = [user stringByAppendingString:@"default.json"];
        NSDictionary* saved = [NSJSONSerialization
            JSONObjectWithData:[read_text(settings_path) dataUsingEncoding:NSUTF8StringEncoding]
                       options:0
                         error:nil];
        id cycle = [saved isKindOfClass:[NSDictionary class]] ? saved[@"languages"][@"cycle"] : nil;
        CHECK([cycle isKindOfClass:[NSArray class]] && [cycle containsObject:@"zh_hans"] &&
              [cycle containsObject:@"en"] && ![cycle containsObject:@"zh_hant"]);
    }
    simplified = [session setLanguage:ZYBLanguageSimplified];
    CHECK(simplified.status == ZYBStatusOK && simplified.imeStatus.chineseMode && !simplified.imeStatus.traditional);

    // A table this build does not know fails and changes nothing.
    ZYBStatusResult* table = [session setTraditionalTable:ZYBTableCount];
    CHECK(table.status != ZYBStatusOK);
    CHECK([session status].imeStatus.inputMode == ZYBInputModePinyin);
    // A Traditional method this build does not know fails and sends nothing: Wubi stays (an
    // empty SET_INPUT_STYLE would be full pinyin).
    CHECK([session switchInputMode:ZYBInputModeWubi].imeStatus.inputMode == ZYBInputModeWubi);
    for (NSInteger unknown : {0, 3, 99}) {
        ZYBStatusResult* method = [session setTraditionalMethod:static_cast<ZYBTraditionalMethod>(unknown)];
        CHECK(method.status == ZYBStatusProcessFailed);
        CHECK([session status].imeStatus.inputMode == ZYBInputModeWubi);
    }
    CHECK([session switchInputMode:ZYBInputModePinyin].imeStatus.inputMode == ZYBInputModePinyin);
    CHECK(ZYBMenuCommandTableNumber(ZYBMenuCommandWubi) == 0);
    CHECK(ZYBMenuCommandTableNumber(ZYBMenuCommandArray30) == 4);
    CHECK(ZYBMenuCommandTableNumber(ZYBMenuCommandCangjie5) == 1);

    // The menu: the ticked languages only, no Traditional method.
    NSArray<ZYBMenuItem*>* menu = [service menuItemsForStatus:[session status].imeStatus includeSettings:NO];
    BOOL has_traditional = NO, has_zhuyin = NO, has_english = NO;
    for (ZYBMenuItem* item in menu) {
        if (item.command == ZYBMenuCommandTraditional) has_traditional = YES;
        if (item.command == ZYBMenuCommandZhuyin || item.command == ZYBMenuCommandJyutping) has_zhuyin = YES;
        if (item.command == ZYBMenuCommandEnglish) has_english = YES;
    }
    CHECK(has_english && !has_traditional && !has_zhuyin);

    // Issue #120: Shift+letter begins English with words, the letters typed first.
    CHECK([session setEnglishWords:YES].imeStatus.englishWords);
    typist.key('H', ZYBKeyModifierShift);
    ZYBKeyResult* shifted = typist.key('E');
    CHECK(shifted.composing && !shifted.compositionOnly && shifted.page.items.count > 1);
    CHECK([shifted.page.items.firstObject.text isEqualToString:@"He"]);
    typist.key(VK_ESCAPE);
    // Letter by letter is a style of English as a language: Shift+letter offers words all the same (1.9.6).
    CHECK([session setEnglishWords:NO].imeStatus.englishWords == NO);
    shifted = typist.key('H', ZYBKeyModifierShift);
    CHECK(shifted.composing && !shifted.compositionOnly && shifted.page.items.count > 1);
    CHECK([shifted.page.items.firstObject.text isEqualToString:@"H"]);
    typist.key(VK_ESCAPE);
    typist.text("ni");
    CHECK(typist.last.composing && !typist.last.compositionOnly);
    typist.key(VK_ESCAPE);
    // Without the capability the flag never comes.
    ZYBSession* plain = [service createSessionWithCapabilities:kMacCapabilities];
    Typist other(plain);
    other.apply([plain focusIn]);
    CHECK(!other.key('H', ZYBKeyModifierShift).compositionOnly);
    other.key(VK_ESCAPE);
    [plain end];
    [session end];
    [service stop];
}

}  // namespace

// Simplified full pinyin and shuangpin with different aux-code schemes: each types with its own table,
// at the start and after a settings change, and a scheme no method uses is let go.
void test_aux_tables_of_two_methods() {
    NSString* data = make_data_dir(NO);
    NSString* user = fresh_dir(@"user-aux");
    // U+4F60: components "re", Wubi "wqiy".
    write_text([user stringByAppendingString:@"auxcode/aux_chars.v1.tsv"], @"你\tre\twqiy\tpsps\n");
    write_text([user stringByAppendingString:@"default.json"],
               @"{\"languages\":{\"zh_hans\":{\"methods\":[\"full\",\"shuangpin\"]}},"
               @"\"methods\":{\"zh_hans\":{\"full\":{\"aux_code\":true,\"aux_code_scheme\":\"components\"},"
               @"\"shuangpin\":{\"aux_code\":true,\"aux_code_scheme\":\"wubi\"}}},"
               @"\"laya\":{\"rank\":false,\"compose\":false,\"next_words\":false}}");
    ZYBService* service = [[ZYBService alloc] init];
    ZYBServiceConfiguration* config = configuration(data, user);
    config.runsBackgroundWorkers = YES;
    NSError* error = nil;
    CHECK([service startWithConfiguration:config error:&error]);
    const auto ready = [](const char* scheme) {
        const auto table = cxxime::AuxCodeTable::shared(scheme);
        return table && table->ready_for(scheme);
    };
    CHECK(pump_until(^BOOL { return ready("components") && ready("wubi"); }, 20));

    ZYBSession* session = [service createSessionWithCapabilities:kMacCapabilities | ZYBClientCapabilityAuxCode];
    Typist typist(session);
    typist.apply([session focusIn]);
    // "ni", the lead key and a letter; "ni" is n and i in every shuangpin scheme too.
    const auto matches = [&](uint32_t letter) {
        typist.text("ni");
        typist.key(VK_OEM_3);
        typist.key(letter);
        const BOOL found = typist.last.composing && !typist.last.auxError &&
                           [typist.first() isEqualToString:@"你"];
        typist.key(VK_ESCAPE);
        return found;
    };
    CHECK(matches('R') && !matches('W'));
    CHECK([session setPinyinStyle:ZYBPinyinStyleShuangpin].status == ZYBStatusOK);
    CHECK(matches('W') && !matches('R'));

    // Shuangpin takes strokes: Wubi's table goes, the other method's stays as it was.
    const auto components = cxxime::AuxCodeTable::shared("components");
    CHECK([service enqueueConfigPatch:
                       @"{\"methods\":{\"zh_hans\":{\"shuangpin\":{\"aux_code_scheme\":\"strokes\"}}}}"]);
    CHECK(pump_until(^BOOL { return ready("strokes") && !cxxime::AuxCodeTable::shared("wubi"); }, 20));
    CHECK(cxxime::AuxCodeTable::shared("components") == components);
    CHECK(pump_until(^BOOL { return matches('P') && !matches('W'); }, 5));
    CHECK([service enqueueConfigPatch:
                       @"{\"methods\":{\"zh_hans\":{\"shuangpin\":{\"aux_code\":false}}}}"]);
    CHECK(pump_until(^BOOL { return !cxxime::AuxCodeTable::shared("strokes"); }, 20));
    CHECK(cxxime::AuxCodeTable::shared("components") == components);
    [session end];
    [service stop];
    cxxime::AuxCodeTable::set_shared(nullptr);
}

// typedMayBeLogged through the bridge: the short call never lets the diagnostic log say the code.
void test_what_the_diagnostic_log_says() {
    NSString* user = fresh_dir(@"user-trace");
    write_text([user stringByAppendingString:@"default.json"], @"{\"diagnostics\":{\"trace_mode\":\"verbose\"}}");
    ZYBService* service = [[ZYBService alloc] init];
    NSError* error = nil;
    CHECK([service startWithConfiguration:configuration(make_data_dir(NO), user) error:&error]);
    ZYBSession* session = [service createSessionWithCapabilities:kMacCapabilities];
    [session focusIn];
    const auto type = [&](const char* letters, BOOL may_be_logged) {
        for (const char* p = letters; *p; ++p) {
            [session processKeyCode:static_cast<uint32_t>(toupper(*p))
                             modifiers:0
                               isKeyUp:NO
                candidateWindowVisible:NO
                 visibleCandidateCount:0
                          wasComposing:NO
                             caretText:ZYBCaretText{}
                expandedPanelSupported:NO
                      typedMayBeLogged:may_be_logged];
        }
        [session clearComposition];
    };
    Typist typist(session);
    typist.text("hao");
    [session clearComposition];
    type("shi", NO);
    CHECK([session setPrivateInput:YES]);
    type("zhong", YES);
    CHECK([session setPrivateInput:NO]);
    type("ni", YES);
    NSString* path = [user stringByAppendingString:@"logs/server-trace.jsonl"];
    CHECK(pump_until(^BOOL { return [read_text(path) containsString:@"\"input\":\"ni\""]; }, 20));
    NSString* log = read_text(path);
    for (NSString* code in @[ @"h", @"hao", @"s", @"shi", @"z", @"zhong" ]) {
        NSString* record = [NSString stringWithFormat:@"\"input\":\"%@\"", code];
        CHECK(![log containsString:record]);
    }
    CHECK([log containsString:@"\"private\":true"]);
    [session end];
    [service stop];
}

int main() {
    @autoreleasepool {
        const char* bundle = std::getenv("ZHIYI_TEST_DATA_DIR");
        if (!bundle || !*bundle || !file_exists([NSString stringWithUTF8String:bundle])) {
            std::printf("ZHIYI_TEST_DATA_DIR is not set: skipped\n");
            return 77;
        }
        g_bundle = [NSString stringWithUTF8String:bundle];
        // A folder of this run: user data, preferences, caches and logs all go below it.
        const char* parent = std::getenv("TMPDIR");
        std::string pattern = std::string(parent && *parent ? parent : "/tmp") + "/zhiyi-bridge-test-XXXXXX";
        std::vector<char> buffer(pattern.begin(), pattern.end());
        buffer.push_back('\0');
        if (!mkdtemp(buffer.data())) {
            std::perror("mkdtemp");
            return 1;
        }
        g_root = [NSString stringWithUTF8String:buffer.data()];
        setenv("ZHIYI_HOME", buffer.data(), 1);
        setenv("HOME", buffer.data(), 1);

        test_start_errors();
        test_typing_and_lifecycle();
        test_candidates_notification();
        test_threads();
        test_reload_notifies_sessions();
        test_user_folder_is_made_again();
        test_panel_and_caret();
        test_languages();
        test_aux_tables_of_two_methods();
        test_what_the_diagnostic_log_says();

        [[NSFileManager defaultManager] removeItemAtPath:g_root error:nil];
    }
    if (g_failures.load() != 0) {
        std::printf("%d check(s) failed\n", g_failures.load());
        return 1;
    }
    std::printf("zhiyi_bridge_test: ok\n");
    return 0;
}
