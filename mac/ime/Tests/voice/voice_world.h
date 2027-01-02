// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The made-up system of the headless voice runs (build_and_check.sh), as Swift sees it. Behind it:
// the microphone, permission, secure input, speech detector, recognizers and voice bar of
// mac/voice/tests. Nothing here can open a microphone or show a window.
#import <Foundation/Foundation.h>

#import "ZhiyiBridge.h"

NS_ASSUME_NONNULL_BEGIN

NS_SWIFT_UI_ACTOR
@interface ZYTVoiceWorld : NSObject
// zyb::make_voice_factory over the made-up system, for ServiceHost.voiceDevices.
+ (ZYBVoiceDevices *)devices;
// The made-up 高级模型 of 混输 and 改错: it is installed and knows a few answers (voice_world.mm).
+ (void)prepare:(ZYBServiceConfiguration *)configuration;
// Made-up installed models in the user data folder of the running engine.
+ (void)installModels;
// One step of a case (names are lower case):
//   speak                 waits for the "microphone" to open (5 s), then gives it 1 s of speech
//   quiet:MS              silence for MS milliseconds in real time, while it is open
//   hears:TEXT            what the recognizer hears from now on, also while speaking (Qwen3-ASR)
//   open                  waits for the "microphone" to open
//   permission:granted | permission:ask | permission:denied
//   secure:on | secure:off
//   click-stop            the voice bar's stop button
//   mic-fail              the microphone goes away
// NO: unknown, or it did not happen.
+ (BOOL)command:(NSString *)name;
// Returns when no made-up model is about to answer: an answer must not reach an engine that is gone.
+ (void)waitForAnswers;
// recordings (microphones opened), mic_open, bar, messages (shown on the bar, in order).
+ (NSDictionary<NSString *, id> *)report;
@end

NS_ASSUME_NONNULL_END
