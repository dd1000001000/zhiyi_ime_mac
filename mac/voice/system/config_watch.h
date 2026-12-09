// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The order in which the microphone source starts: the watch for changes of the device first, then
// the engine. Registered after the start, a change in between would be missed and the stopped
// engine would stay. Objective-C++ only; no device is used here.
#ifndef ZHIYI_MAC_VOICE_CONFIG_WATCH_H_
#define ZHIYI_MAC_VOICE_CONFIG_WATCH_H_

#import <Foundation/Foundation.h>

#include <functional>

#include "zy_voice_audio_source.h"

namespace cxxime {
namespace voice {

// Calls `changed` on `queue` for every `name` posted by `object`, from before `run` is called (its
// result is returned). *observer is for the caller to remove, whatever the result.
inline AudioSource::Status start_watched(NSNotificationName name, id object, dispatch_queue_t queue,
                                         std::function<void()> changed, __strong id* observer,
                                         const std::function<AudioSource::Status()>& run) {
    const std::function<void()> call = std::move(changed);
    *observer = [[NSNotificationCenter defaultCenter] addObserverForName:name
                                                                  object:object
                                                                   queue:nil
                                                              usingBlock:^(NSNotification*) {
                                                                  dispatch_async(queue, ^{
                                                                      call();
                                                                  });
                                                              }];
    return run();
}

}  // namespace voice
}  // namespace cxxime

#endif  // ZHIYI_MAC_VOICE_CONFIG_WATCH_H_
