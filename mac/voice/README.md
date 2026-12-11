# Voice input on macOS

The recognizers, run in a child process, and the voice service of the input method over them. The
input method uses them through `mac/bridge/voice` ("For the shell"; behaviour:
`mac/ime/README.md`, "Voice input"). `docs/voice-input.md` describes the feature (Windows).

```
Input method process                                       child process
  VoiceHooksMac (voice_hooks_mac.cc)                         zhiyi-asr-worker
   VoiceService (server/src, shared with Windows)              SpeechRecognizer (SenseVoice)
    VoiceRecorder (voice_recorder_mac.cc) <- AudioSource       QwenRecognizer (Qwen3-ASR)
    SpeechDetector (Silero VAD, in process)
    VoiceOverlay  (voice_overlay_mac.cc)  -> overlay/
    SpeechRecognizer / QwenRecognizer = proxy  <-- pipes -->
```

The input method keeps the microphone (and its permission); the worker never opens audio. The
model's memory (several GB with Qwen3-ASR and a long recording) and any crash in recognition stay
out of the process the user types in.

## Build

`-DZHIYI_VOICE=ON -DZHIYI_LAYA=ON -DLAYA_ORT_DIR=<ONNX Runtime root>`. `ZHIYI_VOICE` needs
`ZHIYI_LAYA` (the headers and the engine's `load_onnx_runtime`). Without `ZHIYI_VOICE` nothing here
is built.

| Target | What |
|---|---|
| `zhiyi-voice-remote` | For the input method: `voice_files.cc`, `voice_recognizer.cc` with `ZHIYI_VOICE_REMOTE` (front end, speech detector), `remote_recognizer.cc` (the proxy). No Qwen or SenseVoice inference |
| `zhiyi-voice-service` | For the input method: `server/src/voice_service.cc`, the macOS recorder, overlay calls and hooks. No Apple framework; the `zy_voice_overlay_*` functions come from `overlay/` |
| `zhiyi-voice-system` | For the input method: the AVAudioEngine source, the microphone permission, secure input (`system/`, `include/zy_voice_system.h`) |
| `zhiyi-voice-recognizers` | The real classes, for the worker. Never linked together with `zhiyi-voice-remote` |
| `zhiyi-asr-worker` | `<build>/voice/Helpers/zhiyi-asr-worker`; the runtime is beside it in `<build>/voice/Frameworks`, as in the application's `Contents` |

The input method links them through `zhiyi-bridge-voice` and `zhiyi-bridge-voice-system`
(`mac/bridge/CMakeLists.txt`).

## Worker protocol

`asr_protocol.h`. Requests on the worker's stdin, replies on its stdout, one at a time. A frame is
16 bytes (`"ZYAW"`, u16 version 1, u16 type, u32 id, u32 body length), then the body. Machine byte
order.

| Type | Request body | |
|---|---|---|
| 1 load | u32 kind (0 SenseVoice, 1 Qwen), i32 threads, i32 gpu_device, u32 n, n strings | files: model, tokens / encoder, decoder, tokens, mel, config |
| 2 transcribe | u32 language, u32 itn, samples | |
| 3 start | u32 language | text while speaking (Qwen) |
| 4 partial | samples | the whole recording so far |
| 5 finish | samples | the whole recording |

A string is u32 length + UTF-8. Samples are u32 count + float32, 16 kHz mono. A reply has the
request's id, type `request | 0x8000`, and u8 ok, string text, string error. Limits: 64 MiB a
request, 1 MiB a reply.

The worker exits 0 as soon as stdin closes or its parent is gone, also in the middle of a request,
and 2 on anything that is not a frame. Its fd 1 is `/dev/null`: replies go to a private copy, so a
library that prints cannot break the stream. `--selftest` opens ONNX Runtime and exits 0 or 1.

## Recognizer proxy

`SpeechRecognizer` and `QwenRecognizer` have their usual headers and meaning. One worker per
object; destroying the object (the service's 10 minute idle unload) ends the process.
`include/zy_voice_remote.h` adds what the classes cannot say.

| Event | Result |
|---|---|
| `ok=false` reply (model error) | the call returns false with that error; same worker |
| Crash, broken or wrong reply | a new worker loads the model and the request is sent again, once per recording; then `"the recognizer process failed"`. When the second try succeeds no error is set |
| Time limit (load 60 s; other requests 20 s + 1 s per second of sound) | killed, `"the recognizer took too long"`; not sent again; the next request of the recording may start the one replacement |
| `load()` crashes or hangs | returns false; not retried by itself |
| Worker program missing | `"cannot start the recognizer process: ..."` |
| `abort_requests()` | waiting calls return false, `"cancelled"`, and so does every later load and request until `begin_recording()`; no worker is started meanwhile; idle workers keep their model |
| `shutdown()` | the same until `resume()`, and every worker ends |
| `resume()` | after `shutdown()`: recognizers made from now on work again (a data folder move starts voice input again) |
| `has_worker()` | whether a worker with its model is left: false once it was lost or ended, true after a request was only refused |

`loaded()` stays true after a worker is lost: the object still knows its model and starts another.

**The voice service must call `remote::begin_recording()` at the start of each recording**, before
it loads a model. `VoiceService::ensure_recognizer` makes a new object after a failed load, and
with Qwen the streaming steps call it again every 0.5 s; only `begin_recording()` limits those to
the one replacement. Without it each object counts for itself (a recording starts at `start()` and
at every `transcribe()`).

**Call `remote::shutdown()` before `VoiceService::stop()`**: `stop()` joins the thread that may be
waiting for a request for as long as its time limit.

## Audio source

`include/zy_voice_audio_source.h`: `AudioSource::start(Sink)` and `stop()`, 16 kHz mono float
chunks of any size, with the thread rules in the header. There is no default source: without
`set_audio_source_factory` a recording fails, so nothing opens the microphone by accident. The
input method sets `make_microphone_source`; the tests set made-up ones.

The microphone source (`system/audio_source_mac.mm`) asks for nothing (without the permission it
answers `kDenied` and does not touch the engine's input), taps the default input about every
100 ms, converts to 16 kHz mono (`system/pcm_converter.mm`: two channels averaged, of more the
first), and starts the engine again when the device or its format changes (watched from before the
first start, `system/config_watch.h`).

The recorder does not trust a source to say that it stopped: one that gives no samples for 5 s
(`VoiceRecorder::Listener::silence_limit`; silence is samples too) ends the recording as a failed
microphone. The recorder reports a failure as soon as it takes no more samples, before the source
is closed; the longest length after.

A recording the user ends before those 5 s is judged too: samples had come and then none for 1.5 s
(`Listener::stall_limit`; `VoiceRecorder::stalled()`) means the source stopped, so the service says
"microphone failed" and recognizes nothing, rather than hand out text with its end missing. The
device delivers every 0.1 to 0.4 s. A source that never delivered anything is not a stall (a slow
headset still waking up): that recording ends as "no speech".

## Voice service

`server/src/voice_service.{h,cc}` is the Windows file; what differs is behind `#ifndef _WIN32`.
The states, refusals, messages and times are the same (5 s for the client to take the text, the
model unloaded after 10 minutes). On macOS:

* **The microphone does not wait for the worker thread.** Every end of a recording (key, long
  press released, stop button, pause, longest length, Esc, focus loss, session end, exit) closes
  the source at once, also while the model is loading or recognizing (`VoiceRecorder::halt`). From
  the sound's own thread (pause) and while a slow device is still opening, the recorder's thread
  closes it right after. A recording given up before the source was opened never opens it
  (`Listener::wanted`).
* **"Listening" is shown only when it is true.** The bar says so when the first samples arrive
  (`Listener::capturing`), not at the key; until then it is hidden. `kVoiceListening` (the state
  and `take_status`) starts at the key, so the shell must not draw a "listening" sign of its own
  from it.
* **A new recording does not wait for an old one.** The microphone is opened by the worker thread,
  which may still be loading the model or recognizing for a recording that was given up (a load may
  take up to its time limit). `toggle` ends that with `remote::abort_requests()`. A worker ended
  while it was waited for takes the model with it, which is loaded again while the user speaks; a
  request that was only refused leaves worker and model as they are (`remote::has_worker()`).
  Nothing is ended when nothing new starts.
* **A lost microphone is said at once.** A device that does not open, fails or goes quiet ends the
  recording on the recorder's thread, also while the worker is loading or recognizing: its message,
  the keys freed, no text. The recorder reports it before closing the device, which may take long.
  Only when the user finished before that report is what was recorded recognized, and not when the
  source had already stalled ("Audio source" above).
* The bar is changed with the service's lock held, so a late result or message never hides or
  covers the next recording's bar.
* **Sessions are touched on the main thread only.** When the worker frees a session's keys it
  queues that on the main queue, and it is dropped if the session is recording again by then. The
  punctuation settings are read at the voice key and after each key (`state()`).
* **Permission and secure input** (`VoiceEnvironment`): "not determined" asks the system, shows
  "allow, then press again" and records nothing; "denied" points to System Settings. Disabled, old
  client and no model come first. **With nothing recording, a voice key pressed while secure input is on
  shows nothing**: the shell does not hand keys to the engine then, as Windows, which turns the IME off in password
  fields. Should one reach the service all the same (secure input came on just after the shell
  looked), it is refused with the secure input message. Secure input while recording or with text
  waiting drops it, with that message: looked for every 100 ms (the thread that does so sleeps when
  there is neither), at the voice key and in `take_status` before any text is handed out.
* The longest length finishes the recording directly (Windows calls `toggle`).
* `VoiceHooksMac::stop()` calls `remote::shutdown()` before `VoiceService::stop()`; the service
  calls `remote::begin_recording()` at each recording. Nothing else has to.

## For the shell

**Build** (with `ZHIYI_VOICE`): `mac/bridge/CMakeLists.txt` adds `zhiyi-bridge-voice` (the service
behind the bridge, any environment and microphone) and `zhiyi-bridge-voice-system` (the system's,
referred to by `ZYBSystemVoiceDevices` alone) and puts them and the three archives above into
`zhiyi-bridge-bundle`. The application's Swift build adds `overlay/Sources/*.swift`,
`-I mac/voice/overlay/include` and the frameworks AVFoundation, AVFAudio and Carbon ("Packaging").

**Start** (`mac/bridge/ZYBCore.mm`), on the main thread, after the `SessionManager` is initialized,
and only when the host passed devices (`ZYBServiceConfiguration.voiceDevices`):

```cpp
cxxime::voice::set_audio_source_factory(source);        // make_microphone_source
voice = std::make_unique<zhiyi::mac::VoiceHooksMac>(environment);
voice->start(zhiyi::mac::voice_sessions(session_manager),
             zhiyi::mac::VoiceKeyReader::service_config(config));
```

| When | Call |
|---|---|
| New settings applied | `voice->update_config(config)` (any thread) |
| Sessions are created | with `kClientCapabilityVoiceInput` and `VoiceKey` |
| Every key | `dispatch_process_key(sessions, input, voice)` |
| Focus in, focus out, session end | `dispatch_focus_in / dispatch_focus_out / end_session(..., voice)` |
| Before a key that may start a recording | `voice->set_anchor(caret x, y, width, height, client window level)` |
| The voice key | `kVoiceKeyPress`, `kVoiceKeyRelease`, `kVoiceKeyCancel` through `dispatch_process_key` |
| `out.voice_state` is not idle | a 100 ms main thread timer calling `voice->take_status(session, &text)` until it answers idle or done |
| `take_status` answers `kVoiceDone` | `text` as marked text (Backspace/Esc delete, Enter keeps, other keys commit first) |
| `take_status` answers `kVoiceDoneCommit` | insert `text` |
| The shell gives up outside a key (secure input, mode change, `commitComposition`) | `voice->cancel(session)` |
| Exit, and a data folder move | `voice->stop()`, right after the control server, before the session manager's exit calls |

* The text is dropped when nobody takes it within 5 s. The stop button ends a recording without any
  key, so the timer must already be running from the key that started it.
* `take_status` of a session that does not own the recording answers idle.
* While recording the engine takes every key but lone modifiers and the other switch keys. Command
  shortcuts keep passing by the engine.
* `start()` calls `remote::resume()`, so voice input can be started again after `stop()`.
* Without `NSMicrophoneUsageDescription` in the Info.plist ("Packaging") the environment answers
  "denied", so every press shows the denied message.

## Overlay

`overlay/include/zy_voice_overlay.h` (`overlay/README.md`). `VoiceOverlay::Message` is
`ZY_VOICE_MESSAGE_*` in the same order (the plugin messages among them), plus `MICROPHONE_ASK` and
`SECURE_INPUT`. With a voice plugin the bar shows its name while recording and, while it
recognizes, the seconds waited, its name and the text it had sent so far. `show_partial`
takes UTF-8 here. The shell gives the caret's place (`VoiceHooksMac::set_anchor`) before a voice key
is handled. `voice_overlay_mac.cc` keeps the settings given before the window exists and ignores
calls after it is gone. No window is made unless `zy_voice_overlay_enable_window()` was called
first (the running input method; never a test or a headless run).

## Bridge voice API

Behind it: `zhiyi::mac::VoiceHooksMac` (`include/zy_voice_hooks.h`) and
`KeyDispatchOutput::voice_state`. `take_status` and `cancel` are what the pipe's `VOICE_STATUS` and
`VOICE_CANCEL` do. In `mac/bridge/ZhiyiBridge.h`, all main thread:

```objc
typedef NS_ENUM(uint32_t, ZYBVoiceState) {  // cxxime::kVoice*
    ZYBVoiceStateIdle = 0,
    ZYBVoiceStateListening = 1,
    ZYBVoiceStateRecognizing = 2,
    ZYBVoiceStateDone = 3,        // the text is shown as marked text
    ZYBVoiceStateDoneCommit = 4,  // the text goes in at once
};
@interface ZYBVoiceStatus : NSObject
@property(nonatomic, readonly) ZYBVoiceState state;
@property(nonatomic, readonly, copy) NSString *text;  // @"" unless done
@end

// ZYBKeyResult
@property(nonatomic, readonly) ZYBVoiceState voiceState;

// ZYBSession
- (ZYBVoiceStatus *)takeVoiceStatus;  // every 100 ms while the state is not idle; the text once
- (void)cancelVoice;                  // secure input, Esc outside processKey, the shell giving up
- (void)setVoiceAnchor:(NSRect)caret clientWindowLevel:(NSInteger)level;
```

- `ZYBClientCapabilityVoiceInput` and `VoiceKey` are dropped unless the service has voice input
  (`ZYBCore.mm`). With only `VoiceInput` the engine reads the voice shortcut and a tapped modifier
  itself.
- With `VoiceKey` no further method is needed: the shell sends the key codes `0x97` press, `0x98`
  release, `0x99` cancel (`cxxime::kVoiceKey*`) through `processKeyCode:`.
- The microphone permission is checked by the macOS hooks before `toggle`; the source never asks.
- Beside the above: `ZYBServiceConfiguration.voiceDevices`, `ZYBSystemVoiceDevices()` and
  `ZYBVoiceKeys` (`ZhiyiBridge.h`).

## Packaging

`mac/package/build_app.sh` with `ZHIYI_VOICE=1` (and `LAYA_ORT_DIR`, also without the Laya model):

1. builds with `-DZHIYI_VOICE=ON -DZHIYI_LAYA=ON`, with the target `zhiyi-asr-worker`;
2. compiles `overlay/Sources/*.swift` into the application, with `-I mac/voice/overlay/include`
   and the frameworks AVFoundation and AVFAudio;
3. puts the worker in `Contents/Helpers/zhiyi-asr-worker` and ONNX Runtime in
   `Contents/Frameworks/libonnxruntime.dylib`, with its licences. The models are downloaded, not
   bundled;
4. adds `NSMicrophoneUsageDescription` to `Info.plist` and to the English and Simplified Chinese
   `InfoPlist.strings`;
5. signs the worker with an identifier of its own and checks it
   (`zhiyi-asr-worker --selftest`).

The app is signed with the hardened runtime (`mac/package/signing.sh`): the input method, which
records, has the entitlement `com.apple.security.device.audio-input`; it and the worker, which open
ONNX Runtime, have `com.apple.security.cs.disable-library-validation` when the signature names no
team.

## Differences from Windows in the shared sources

All behind `#ifndef _WIN32` or a definition only the macOS build sets.

- `voice_recognizer.cc`: ONNX Runtime opened with `load_onnx_runtime`; no DirectML;
  `ZHIYI_VOICE_REMOTE` leaves `SpeechRecognizer` to the proxy.
- `qwen_asr.cc`: `DisableCpuMemArena()`. The text is the same, and much less memory stays in use
  after a long recording.
- `voice_files.cc`: `/`, UTF-8 conversion and the file check without Win32.
- Sessions are opened with `std::filesystem::path(...).c_str()`, which is the same wide string on
  Windows.
- Error strings were kept, so a missing runtime still reads "onnxruntime.dll not found" in a log.
- `voice_service.{h,cc}`: "Voice service" above. For Windows only the order of a few statements
  changed (`toggle`, `finish`, `finish_after_pause` leave the lock before calling
  `close_microphone`, which does nothing there). The bar, the release of an expired text and
  `recording_failed` behave there as before ("Not changed for Windows"), and the recorder's
  `error` is still queued for the worker.
- `voice_recorder.h`, `voice_overlay.h`: macOS members; `windows.h` only on Windows.

## Not changed for Windows

`voice_service.cc` has these on Windows too; fixed here only behind `#ifndef _WIN32`:

- `run()`: after an expired text, `release_capture` frees the keys and queues `recorder_.stop` with
  the lock released. A voice key in between queues `begin_recording` first (the stop then ends the
  new recording), and `set_capture(false)` can free the new recording's keys. After a text there is
  no recording left to stop; the capture should be released only if the session is still idle.
- Calls of the bar after unlocking (`finish_recording`, `recording_failed`, `stream_step`,
  `cancel`) can hide or cover a recording started in between, or give it the previous one's text.
  Make them with the lock held if the bar's calls never wait for its thread there.
- `recording_failed` drops the generation's recording or text even after the user has finished it:
  return when the phase is done, or recognizing with samples recorded. Only together with the next
  point: judged when the worker gets to it, that return would hand out the part recorded before a
  device died as if it were all that was said.
- The recorder's `error` is queued for the worker, so while that loads or recognizes, the bar says
  "listening" with the device lost. Call `recording_failed` from the recorder's thread (the bar and
  the state under the lock; queue `recorder_.stop` under it too, since that thread cannot join
  itself).
- A new recording waits for the worker thread (in-process load or recognition) while the bar
  already says "listening".

## Tests

`ctest -R mac_voice`. None opens a microphone or a window, asks for the permission or looks for a
device.

| Test | What |
|---|---|
| `mac_voice_remote_test` | the proxy with the real worker loop over a made-up recognizer: values passed through, crash, hang, blocked write, nonsense replies, killed while idle, one replacement per recording, abort (also before and during a start), shutdown, whether a worker is left, unload, no orphan after the parent is killed, no leaked descriptor or child |
| `mac_voice_default_worker_path_test` | the worker is found in `../Helpers` |
| `mac_voice_files_test` | where installed models are looked for |
| `mac_voice_worker_test` | the real worker without models: runtime, errors, rpath |
| `mac_voice_link_check`, `..._contents_check` | the input method's library links, and holds no recognizer |
| `mac_voice_recorder_test` | the recorder over a made-up microphone: windows, levels, longest length, errors (told before a slow close), `halt()` and its races, first samples, a source gone quiet or stalled |
| `mac_voice_service_test` | the hooks and the service with made-up microphone, detector, recognizers, overlay, permission, secure input and sessions: every state, refusal and ending, and the thread rules |
| `mac_voice_service_race_test` | a late change of the bar against the next key, with class `VoiceOverlay` made up so that the call can be held |
| `mac_voice_service_proxy_test` | the same over the real proxy and the fake worker: a hanging load, exit while recognizing, one replacement per recording, a new recording after a cancelled one that hangs |
| `mac_voice_dispatch_test` | keys through `mac/core` and a real `SessionManager` (needs the `mac_core` dictionary fixture) |
| `mac_voice_audio_convert_test` | the conversion to 16 kHz and the sink's thread rules, on buffers made in the test; the device watch is in place before the start |
| `mac_voice_service_link_check` | the service and system libraries link; nothing of the system one is called |
| `mac_voice_service_clip_test` | a clip as the microphone through the service with the real detector and worker: the text equals the recognizer's own; skipped (77) without models and clips |
| `mac_voice_clip_test` | both models over recorded clips; skipped (77) without them |

For the last two set `ZHIYI_VOICE_MODEL_DIR` (with `sensevoice/` and `qwen3/`) and
`ZHIYI_VOICE_CLIPS_DIR` (recordings `NN.m4a` and `expected.md`, which has a line `N. text` for each
clip; text in full-width parentheses is not spoken, and a clip with nothing else is one without
speech). `mac_voice_service_clip_test` does not read `expected.md`: it expects `10.m4a` to be the
clip without speech and speech in every other one. The folders are your own; none is in the
repository. Both tests print clip numbers, lengths, error rates, times and memory only and write
neither sound nor text. The regression requires the worker's text to equal that of the same
recognizers in one process, and the mean character error rate to stay under the limits in
`tests/clip_regression_test.cc`.
