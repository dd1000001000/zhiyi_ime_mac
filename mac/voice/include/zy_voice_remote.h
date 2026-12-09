// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the input method may ask of the recognizer proxy (remote_recognizer.cc) beyond the class
// interfaces it implements (cxxime/voice_recognizer.h SpeechRecognizer, cxxime/qwen_asr.h
// QwenRecognizer): the recordings' boundaries and the ends of the worker processes. README.md,
// "Recognizer proxy".
//
// The proxy classes are used from one thread at a time each (VoiceService's worker), as the real
// ones. The functions here may be called from any thread.
#ifndef ZHIYI_VOICE_REMOTE_H_
#define ZHIYI_VOICE_REMOTE_H_

#include <string>

namespace cxxime {
namespace voice {
namespace remote {

// A recording starts. Within one recording, once a worker was lost (it crashed, answered
// nonsense, or was killed for taking too long) at most one more is started; the next call allows
// one again. VoiceService calls it at the start of every recording, before it loads a model.
// Until the first call, each proxy object counts for itself: a recording then starts at
// QwenRecognizer::start() and at every transcribe(), and load() is not limited across objects.
void begin_recording();

// Ends the workers that are running a request, so that the calls waiting for them return false
// at once (error "cancelled"). Idle workers keep their model. Not counted as a lost worker.
// It holds until the next begin_recording(): every load and request made meanwhile, also one that
// was about to be sent, returns false with "cancelled" and starts no worker.
void abort_requests();

// Whether a worker is left that has its model: false once it was lost, or ended by
// abort_requests() or shutdown(); true after a request was only refused. VoiceService, which has
// one recognizer object at a time, asks before it throws one away.
bool has_worker();

// The process is about to end: every worker is ended and none is started any more. Call it before
// joining the thread that may be waiting for a request (VoiceService::stop).
void shutdown();

// The voice service starts again in the same process (the input method restarts its engine after a
// data folder move): workers may be started again. VoiceHooksMac::start calls it.
void resume();

// ---- Tests ----

struct Options {
    // Empty: <the executable's directory>/../Helpers/zhiyi-asr-worker.
    std::string worker_path;
    // How long a load, and any other request, may take. A request with sound gets
    // per_audio_second_ms more for each second of it.
    int load_timeout_ms = 60000;
    int request_timeout_ms = 20000;
    int per_audio_second_ms = 1000;
};
void set_options(const Options& options);
// The default options, no recording begun, not shut down. Call with no proxy object alive.
void reset_for_test();
// Workers started so far (never goes down), and the last one's process id (0: none yet).
int workers_started();
int last_worker_pid();

}  // namespace remote
}  // namespace voice
}  // namespace cxxime

#endif  // ZHIYI_VOICE_REMOTE_H_
