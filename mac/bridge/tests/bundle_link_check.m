// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Links the merged archive libzhiyi-bridge-bundle.a the way the Swift app does (a plain link of the
// archive, the system C++ library and Foundation; no CMake target closure): a library that the
// bridge needs but the archive lacks (cxxime-control-socket for ZYBControl.mm, say) fails the build
// with undefined symbols. Run, it starts a service with a control channel and nothing in the data
// folder: the start must be refused (DataMissing) without anything having been made.
#import <Foundation/Foundation.h>

#import "ZhiyiBridge.h"

int main(void) {
    @autoreleasepool {
        ZYBServiceConfiguration* configuration = [[ZYBServiceConfiguration alloc] init];
        configuration.controlChannel = @"dev";
        configuration.dataDirectory = @"";
        configuration.userDataDirectory = @"";
        ZYBService* service = [[ZYBService alloc] init];
        NSError* error = nil;
        if ([service startWithConfiguration:configuration error:&error] ||
            error.code != ZYBErrorDataMissing) {
            printf("bundle_link_check: unexpected start result\n");
            return 1;
        }
        printf("bundle_link_check: ok\n");
    }
    return 0;
}
