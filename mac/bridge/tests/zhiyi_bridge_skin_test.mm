// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A user skin through the whole input method side: zhiyi-skin's apply over the control socket,
// the engine's loader, the runtime JSON the shell reads ("skin_look"), and the crash guard of the
// candidate window. The real engine over the test dictionaries; everything is written to a new
// folder under TMPDIR (ZHIYI_HOME and HOME point there).
#import <Foundation/Foundation.h>

#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

#include <unistd.h>

#import "ZYBInternal.h"

#include <cxxime/control_server.h>

#include "control_socket_posix.h"
#include "skin_tool.h"

namespace {

int g_failures = 0;

#define CHECK(condition)                                                        \
    do {                                                                        \
        if (!(condition)) {                                                     \
            std::printf("%s:%d: CHECK failed: %s\n", __FILE__, __LINE__, #condition); \
            std::fflush(stdout);                                                \
            ++g_failures;                                                       \
        }                                                                       \
    } while (0)

NSString* g_root;

NSString* fresh_dir(NSString* name) {
    NSString* path = [g_root stringByAppendingPathComponent:name];
    [[NSFileManager defaultManager] createDirectoryAtPath:path
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    return [path stringByAppendingString:@"/"];
}

// A data folder: links to the bundle's files (the bundle is never written).
NSString* make_data_dir(NSString* bundle) {
    NSString* dir = fresh_dir(@"data");
    NSFileManager* manager = [NSFileManager defaultManager];
    for (NSString* name in [manager contentsOfDirectoryAtPath:bundle error:nil]) {
        if ([name hasPrefix:@"."]) continue;
        NSString* from = [bundle stringByAppendingPathComponent:name];
        NSString* to = [dir stringByAppendingString:name];
        if ([name isEqualToString:@"dictionary_manifest.json"] || [name isEqualToString:@"default.json"]) {
            [manager copyItemAtPath:from toPath:to error:nil];
        } else if (![name isEqualToString:@"themes.json"] && ![name isEqualToString:@"skins"]) {
            [manager createSymbolicLinkAtPath:to withDestinationPath:from error:nil];
        }
    }
    [manager copyItemAtPath:@ZHIYI_SOURCE_DATA "/themes.json"
                     toPath:[dir stringByAppendingString:@"themes.json"]
                      error:nil];
    return dir;
}

// The settings in force once `ready` holds, or the last ones after 10 s. The main run loop runs
// meanwhile (configDidChange).
NSDictionary* settings_when(ZYBService* service, BOOL (^ready)(NSDictionary*)) {
    NSDictionary* result = nil;
    for (int i = 0; i < 1000; ++i) {
        NSData* data = [service.runtimeConfigJSON dataUsingEncoding:NSUTF8StringEncoding];
        result = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (result && ready(result)) break;
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    return result;
}

int tool(const std::vector<std::string>& args, const std::string& socket) {
    cxxime::skin_tool::Environment environment;
    std::string output;
    environment.out = [&output](const std::string& text) { output += text; };
    environment.err = [&output](const std::string& text) { output += text; };
    // Never the Trash.
    environment.recycle = [](const std::wstring&) { return false; };
    environment.socket_path = socket;
    const int code = cxxime::skin_tool::run(args, environment);
    if (code != 0) std::printf("zhiyi-skin %s: %d\n%s", args.front().c_str(), code, output.c_str());
    return code;
}

ZYBService* start(NSString* data, NSString* user, const std::string& sockets,
                  BOOL (^light_mode)(void) = nil) {
    ZYBServiceConfiguration* config = [[ZYBServiceConfiguration alloc] init];
    config.dataDirectory = data;
    config.userDataDirectory = user;
    config.queryDeadlineMilliseconds = 0;
    config.runsBackgroundWorkers = YES;
    config.controlChannel = @"dev";
    config.controlSocketDirectoryForTesting = [NSString stringWithUTF8String:sockets.c_str()];
    config.lightModeForTesting = light_mode;
    ZYBService* service = [[ZYBService alloc] init];
    NSError* error = nil;
    if (![service startWithConfiguration:config error:&error]) {
        std::printf("start failed: %s\n", error.localizedDescription.UTF8String);
        ++g_failures;
        return nil;
    }
    return service;
}

void run(NSString* bundle, const std::string& sockets) {
    NSString* data = make_data_dir(bundle);
    NSString* user = fresh_dir(@"user");
    [@"{\"laya\":{\"rank\":false,\"compose\":false,\"next_words\":false},\"theme_follow_system\":true}"
        writeToFile:[user stringByAppendingString:@"default.json"]
         atomically:YES
           encoding:NSUTF8StringEncoding
              error:nil];
    const std::string socket = cxxime::control_socket_path(std::string("dev"), sockets);
    const std::string marker = std::string(user.UTF8String) + "local/skin_loading";

    ZYBService* service = start(data, user, sockets);
    if (!service) return;
    NSDictionary* settings = settings_when(service, ^BOOL(NSDictionary*) { return YES; });
    CHECK(settings[@"skin_look"] == nil);
    CHECK([settings[@"theme_follow_system"] isEqual:@YES]);
    // Issue #69: the expanded panel's cell width is always there; 0 without a skin (the window's own).
    CHECK([settings[@"layout"][@"expanded_cell_min_width"] isEqual:@0]);

    // A skin imported by the tool and chosen over the control socket.
    NSString* source = [g_root stringByAppendingPathComponent:@"source/fig"];
    [[NSFileManager defaultManager] createDirectoryAtPath:[source stringByDeletingLastPathComponent]
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    [[NSFileManager defaultManager] copyItemAtPath:@ZHIYI_SOURCE_DATA "/skins/templates/figure"
                                            toPath:source
                                             error:nil];
    CHECK(tool({"import", source.UTF8String}, socket) == 0);
    CHECK(tool({"apply", "fig"}, socket) == 0);
    settings = settings_when(service, ^BOOL(NSDictionary* json) { return json[@"skin_look"] != nil; });
    NSDictionary* look = settings[@"skin_look"];
    CHECK([settings[@"skin"] isEqual:@"fig"] && [settings[@"skin_applied"] isEqual:@YES]);
    CHECK([settings[@"theme"] isEqual:@"moon_light"]);
    // "#FFF6F4" as 0x00BBGGRR in the scheme of the theme.
    CHECK([settings[@"resolved_color_schemes"][@"moon_light"][@"back_color"] isEqual:@0xF4F6FF]);
    CHECK([look[@"id"] isEqual:@"fig"] && [look[@"images_disabled"] isEqual:@NO]);
    CHECK([look[@"decorations"] count] == 1);
    NSString* signature = look[@"image_signature"];
    CHECK(signature.length > 0);
    CHECK(access(marker.c_str(), F_OK) != 0);  // loaded and decoded: nothing left to guard

    // The candidate window's guard.
    [ZYBService beginSkinImageUse:signature];
    CHECK(access(marker.c_str(), F_OK) == 0);
    [ZYBService endSkinImageUse:signature];
    CHECK(access(marker.c_str(), F_OK) != 0);

    // Dying between the two: the next start draws without the pictures.
    [ZYBService beginSkinImageUse:signature];
    [service stop];
    service = start(data, user, sockets);
    if (!service) return;
    settings = settings_when(service, ^BOOL(NSDictionary* json) { return json[@"skin_look"] != nil; });
    look = settings[@"skin_look"];
    CHECK([look[@"images_disabled"] isEqual:@YES] && [look[@"decorations"] count] == 0);
    CHECK([look[@"image_signature"] isEqual:@""]);
    [ZYBService endSkinImageUse:signature];

    // A built-in look: no skin, and the system is no longer followed.
    CHECK(tool({"apply", "@dark"}, socket) == 0);
    settings = settings_when(service, ^BOOL(NSDictionary* json) { return json[@"skin_look"] == nil; });
    CHECK(settings[@"skin_look"] == nil && settings[@"skin_applied"] == nil);
    CHECK([settings[@"theme"] isEqual:@"moon_dark"]);
    CHECK(![settings[@"theme_follow_system"] isEqual:@YES]);
    [service stop];
}

// A skin template copied to `name` under the test's folder, its background `background` and, when
// `cell_min_width` > 0, the expanded panel's cell width of the horizontal layout.
NSString* skin_source(NSString* name, NSString* background, int cell_min_width) {
    NSString* source = [g_root stringByAppendingPathComponent:[@"source/" stringByAppendingString:name]];
    NSFileManager* manager = [NSFileManager defaultManager];
    [manager createDirectoryAtPath:[source stringByDeletingLastPathComponent]
       withIntermediateDirectories:YES
                        attributes:nil
                             error:nil];
    [manager copyItemAtPath:@ZHIYI_SOURCE_DATA "/skins/templates/basic" toPath:source error:nil];
    NSString* file = [source stringByAppendingPathComponent:@"skin.json"];
    NSMutableDictionary* skin = [[NSJSONSerialization
        JSONObjectWithData:[NSData dataWithContentsOfFile:file]
                   options:NSJSONReadingMutableContainers
                     error:nil] mutableCopy];
    skin[@"candidate"][@"colors"][@"background"] = background;
    if (cell_min_width > 0) {
        skin[@"candidate"][@"layouts"][@"horizontal"] =
            @{@"expanded" : @{@"cell_min_width" : @(cell_min_width)}};
    }
    [[NSJSONSerialization dataWithJSONObject:skin options:0 error:nil] writeToFile:file atomically:YES];
    return source;
}

// Windows 1.8.2 (WM_SETTINGCHANGE): following the system's light and dark mode with a skin for
// each (skin_light, skin_dark) and no skin of its own. The bridge reads the mode (here the test's
// block) and loads the other skin when it changes (systemAppearanceDidChange).
void run_follow_system(NSString* bundle, const std::string& sockets) {
    NSString* data = make_data_dir(bundle);
    NSString* user = fresh_dir(@"user-follow");
    [@"{\"laya\":{\"rank\":false,\"compose\":false,\"next_words\":false},\"theme_follow_system\":true,\"style\":{\"layout\":\"horizontal\"}}"
        writeToFile:[user stringByAppendingString:@"default.json"]
         atomically:YES
           encoding:NSUTF8StringEncoding
              error:nil];
    const std::string socket = cxxime::control_socket_path(std::string("dev"), sockets);
    __block BOOL light = YES;
    ZYBService* service = start(data, user, sockets, ^BOOL { return light; });
    if (!service) return;
    CHECK(tool({"import", skin_source(@"lite", @"#FFFFFF", 120).UTF8String}, socket) == 0);
    CHECK(tool({"import", skin_source(@"night", @"#000000", 0).UTF8String}, socket) == 0);
    CHECK([service enqueueConfigPatch:@"{\"skin_light\":\"lite\",\"skin_dark\":\"night\"}"]);
    NSDictionary* settings = settings_when(service, ^BOOL(NSDictionary* json) {
        return [json[@"skin_look"][@"id"] isEqual:@"lite"];
    });
    CHECK([settings[@"skin_look"][@"id"] isEqual:@"lite"]);
    CHECK([settings[@"layout"][@"expanded_cell_min_width"] isEqual:@120]);

    // The system turns dark: the dark skin, its own cell width (none: 0).
    light = NO;
    [service systemAppearanceDidChange];
    settings = settings_when(service, ^BOOL(NSDictionary* json) {
        return [json[@"skin_look"][@"id"] isEqual:@"night"];
    });
    CHECK([settings[@"skin_look"][@"id"] isEqual:@"night"]);
    CHECK([settings[@"layout"][@"expanded_cell_min_width"] isEqual:@0]);
    // The same mode again: nothing to load.
    NSString* before = service.runtimeConfigJSON;
    [service systemAppearanceDidChange];
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    CHECK([service.runtimeConfigJSON isEqualToString:before]);

    // A skin of its own: the mode does not choose any more.
    CHECK(tool({"apply", "lite"}, socket) == 0);
    settings = settings_when(service, ^BOOL(NSDictionary* json) {
        return [json[@"skin"] isEqual:@"lite"] && [json[@"skin_look"][@"id"] isEqual:@"lite"];
    });
    CHECK([settings[@"skin_look"][@"id"] isEqual:@"lite"]);
    light = YES;
    [service systemAppearanceDidChange];
    light = NO;
    [service systemAppearanceDidChange];
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    settings = settings_when(service, ^BOOL(NSDictionary*) { return YES; });
    CHECK([settings[@"skin_look"][@"id"] isEqual:@"lite"]);
    [service stop];
}

}  // namespace

int main() {
    @autoreleasepool {
        const char* bundle = std::getenv("ZHIYI_TEST_DATA_DIR");
        if (!bundle || !*bundle ||
            ![[NSFileManager defaultManager] fileExistsAtPath:[NSString stringWithUTF8String:bundle]]) {
            std::printf("ZHIYI_TEST_DATA_DIR is not set: skipped\n");
            return 77;
        }
        const char* parent = std::getenv("TMPDIR");
        std::string pattern = std::string(parent && *parent ? parent : "/tmp") + "/zhiyi-bridge-skin-XXXXXX";
        std::vector<char> buffer(pattern.begin(), pattern.end());
        buffer.push_back('\0');
        char sockets[] = "/private/tmp/zbs-XXXXXX";  // short enough for sun_path
        if (!mkdtemp(buffer.data()) || !mkdtemp(sockets)) {
            std::perror("mkdtemp");
            return 1;
        }
        g_root = [NSString stringWithUTF8String:buffer.data()];
        setenv("ZHIYI_HOME", buffer.data(), 1);
        setenv("HOME", buffer.data(), 1);
        run([NSString stringWithUTF8String:bundle], sockets);
        run_follow_system([NSString stringWithUTF8String:bundle], sockets);
        [[NSFileManager defaultManager] removeItemAtPath:g_root error:nil];
        [[NSFileManager defaultManager] removeItemAtPath:[NSString stringWithUTF8String:sockets] error:nil];
    }
    if (g_failures != 0) {
        std::printf("%d check(s) failed\n", g_failures);
        return 1;
    }
    std::printf("zhiyi_bridge_skin_test: ok\n");
    return 0;
}
