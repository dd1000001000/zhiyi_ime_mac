// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include <zhiyi/trash.h>

#import <Foundation/Foundation.h>

#include <sys/stat.h>

#include <zhiyi/paths.h>

namespace zhiyi {
namespace platform {

bool move_to_trash(const std::string& path) {
    std::string target = path;
    while (target.size() > 1 && target.back() == '/') target.pop_back();
    // An empty or odd string must never name something else (the working folder, the home folder).
    if (target.size() < 2 || target.front() != '/' || target.find('\0') != std::string::npos ||
        target.find('/', 1) == std::string::npos) {
        return false;
    }
    std::string home = home_directory();
    while (home.size() > 1 && home.back() == '/') home.pop_back();
    if (target == home) return false;
    struct stat status {};
    if (lstat(target.c_str(), &status) != 0) return false;
    @autoreleasepool {
        NSString* text = [[NSString alloc] initWithBytes:target.data()
                                                  length:target.size()
                                                encoding:NSUTF8StringEncoding];
        if (text.length == 0) return false;
        return [NSFileManager.defaultManager trashItemAtURL:[NSURL fileURLWithPath:text]
                                           resultingItemURL:nil
                                                      error:nil] == YES;
    }
}

}  // namespace platform
}  // namespace zhiyi
