// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The voice values of ZhiyiBridge.h and ZYBVoiceKeys, over the interfaces of zyb_voice.h: nothing of
// mac/voice is referred to here, so a program that never asks for devices links none of it.
#import "ZYBInternal.h"

#include <exception>
#include <utility>

#ifndef ZYB_VOICE_BUILT
#define ZYB_VOICE_BUILT 0
#endif

static_assert(ZYBVoiceStateIdle == cxxime::kVoiceIdle &&
                  ZYBVoiceStateListening == cxxime::kVoiceListening &&
                  ZYBVoiceStateRecognizing == cxxime::kVoiceRecognizing &&
                  ZYBVoiceStateDone == cxxime::kVoiceDone &&
                  ZYBVoiceStateDoneCommit == cxxime::kVoiceDoneCommit,
              "ZYBVoiceState is cxxime::kVoice*");

@implementation ZYBVoiceDevices {
    zyb::VoiceFactory _factory;
}

- (instancetype)initWithFactory:(zyb::VoiceFactory)factory {
    self = [super init];
    if (self) _factory = std::move(factory);
    return self;
}

- (zyb::VoiceFactory)factory {
    return _factory;
}

@end

#if !ZYB_VOICE_BUILT
// With voice input this is voice/system_devices.mm, in a library of its own.
ZYBVoiceDevices* ZYBSystemVoiceDevices(void) { return nil; }
#endif

@implementation ZYBVoiceStatus

- (instancetype)initWithState:(uint32_t)state text:(NSString*)text {
    self = [super init];
    if (self) {
        _state = static_cast<ZYBVoiceState>(state);
        _text = [text copy] ?: @"";
    }
    return self;
}

@end

@implementation ZYBVoiceKeys {
    __weak ZYBService* _service;
    // The reader of the engine run that _core is (a data folder move starts another run).
    std::weak_ptr<zyb::Core> _core;
    std::unique_ptr<zyb::VoiceKeys> _keys;
}

- (instancetype)initWithService:(ZYBService*)service {
    self = [super init];
    if (self) _service = service;
    return self;
}

// The reader with the settings in force; nullptr without voice input.
- (zyb::VoiceKeys*)reader {
    ZYBService* service = _service;
    std::shared_ptr<zyb::Core> core = service ? [service currentCore] : nullptr;
    zyb::VoiceFeature* voice = core ? core->voice() : nullptr;
    if (!voice) {
        _keys.reset();
        _core.reset();
        return nullptr;
    }
    if (!_keys || _core.lock() != core) {
        _keys = voice->make_keys();
        _core = core;
    }
    if (std::shared_ptr<const cxxime::Config> config = core->config()) {
        if (_keys) _keys->configure(*config);  // presses stay while its settings do
    }
    if (_keys) _keys->set_candidates_to_pick(_candidatesToPick == YES);
    return _keys.get();
}

// The block as the reader calls it, for the length of the call that was given it: not retained.
static zyb::VoiceKeys::Send sender(NS_NOESCAPE ZYBVoiceKeySender send) {
    __unsafe_unretained ZYBVoiceKeySender block = send;
    return [block](uint32_t code) { return static_cast<uint32_t>(block(code)); };
}

static uint64_t milliseconds(NSTimeInterval time) {
    return time > 0 ? static_cast<uint64_t>(time * 1000.0 + 0.5) : 0;
}

- (BOOL)keyDown:(uint32_t)keyCode
      modifiers:(ZYBKeyModifiers)modifiers
       isRepeat:(BOOL)isRepeat
           time:(NSTimeInterval)time
           send:(NS_NOESCAPE ZYBVoiceKeySender)send {
    zyb::VoiceKeys* keys = [self reader];
    if (!keys) return NO;
    return keys->key_down(keyCode, static_cast<uint32_t>(modifiers), isRepeat, milliseconds(time),
                          sender(send));
}

- (void)modifierKey:(uint32_t)keyCode
             isDown:(BOOL)isDown
          modifiers:(ZYBKeyModifiers)modifiers
            spoiled:(BOOL)spoiled
               time:(NSTimeInterval)time
               send:(NS_NOESCAPE ZYBVoiceKeySender)send {
    if (zyb::VoiceKeys* keys = [self reader]) {
        keys->modifier(keyCode, isDown, static_cast<uint32_t>(modifiers), spoiled,
                       milliseconds(time), sender(send));
    }
}

- (void)otherKeyAtTime:(NSTimeInterval)time send:(NS_NOESCAPE ZYBVoiceKeySender)send {
    if (zyb::VoiceKeys* keys = [self reader]) keys->other_key(milliseconds(time), sender(send));
}

- (void)tickAtTime:(NSTimeInterval)time
              held:(NS_NOESCAPE BOOL (^)(uint32_t))held
              send:(NS_NOESCAPE ZYBVoiceKeySender)send {
    if (zyb::VoiceKeys* keys = [self reader]) {
        keys->tick(milliseconds(time), [&held](uint32_t key) { return held(key) == YES; },
                   sender(send));
    }
}

- (void)focusLost {
    // Nothing is sent for it (the recording's end is the engine's focus-out or -cancelVoice).
    if (_keys) _keys->focus_lost([](uint32_t) { return static_cast<uint32_t>(cxxime::kVoiceIdle); });
}

- (BOOL)needsTicks {
    return _keys && _keys->needs_ticks();
}

@end
