# Voice input on macOS

The microphone, the voice bar and the voice service of the input method, and the recognizers, which run in
a child process. [docs/voice-input.md](../../docs/voice-input.md) describes the feature. What the shell does
is in [mac/ime/README.md](../ime/README.md), "Voice input".

```
Input method process                                       child process
  VoiceHooksMac (voice_hooks_mac.cc)                         zhiyi-asr-worker
   VoiceService (server/src, shared with Windows)              SpeechRecognizer (SenseVoice)
    VoiceRecorder (voice_recorder_mac.cc) <- AudioSource       QwenRecognizer (Qwen3-ASR)
    SpeechDetector (Silero VAD, in process)
    OwnVoiceGate  (the speaker model, in process)
    VoiceOverlay  (voice_overlay_mac.cc)  -> overlay/
    SpeechRecognizer / QwenRecognizer = proxy  <-- pipes -->
```

The input method keeps the microphone and its permission; the worker never opens audio. The model's memory
(several GB with Qwen3-ASR and a long recording) and any crash in recognition stay out of the process the
user types in. With a voice plugin the recording goes to the plugin instead
(`server/src/voice_plugin_backend.cc`).

## Build

`-DZHIYI_VOICE=ON -DZHIYI_LAYA=ON -DLAYA_ORT_DIR=<ONNX Runtime root>`. `ZHIYI_VOICE` needs `ZHIYI_LAYA` for
the ONNX Runtime headers and the code that opens it. Without `ZHIYI_VOICE` nothing here is built.

| Target | What |
|---|---|
| `zhiyi-voice-remote` | the recognizer proxy, the front end and the speech detector. No recognition |
| `zhiyi-voice-service` | the voice service, recorder, bar calls and hooks. No Apple framework |
| `zhiyi-voice-system` | the real microphone, its permission and secure input (`system/`) |
| `zhiyi-voice-recognizers` | the real recognizers, for the worker. Never linked together with `zhiyi-voice-remote` |
| `zhiyi-asr-worker` | `<build>/voice/Helpers/zhiyi-asr-worker`, with the runtime in `<build>/voice/Frameworks` beside it |

The app links them through `zhiyi-bridge-voice` and `zhiyi-bridge-voice-system` (`mac/bridge/CMakeLists.txt`).
Packaging is `ZHIYI_VOICE=1` of `mac/package/build_app.sh`: it compiles the bar, puts the worker in
`Contents/Helpers` and ONNX Runtime in `Contents/Frameworks`, and adds the microphone text to `Info.plist`.
Without that text the system refuses the microphone. The voice models are downloaded by the user, not bundled.

## Worker protocol

`asr_protocol.h`. Requests on the worker's stdin, replies on its stdout, one at a time. A frame is 16 bytes
(`"ZYAW"`, u16 version 1, u16 type, u32 id, u32 body length), then the body, in machine byte order.

| Type | Request body | |
|---|---|---|
| 1 load | u32 kind (0 SenseVoice, 1 Qwen), i32 threads, i32 gpu_device, u32 n, n strings | files: model, tokens / encoder, decoder, tokens, mel, config |
| 2 transcribe | u32 language, u32 itn, samples | |
| 3 start | u32 language | text while speaking (Qwen) |
| 4 partial | samples | the whole recording so far |
| 5 finish | samples | the whole recording |

A string is u32 length + UTF-8. Samples are u32 count + float32, 16 kHz mono. A reply has the request's id,
type `request | 0x8000`, and u8 ok, string text, string error. Limits: 64 MiB a request, 1 MiB a reply. The
longest recording (`voice.max_seconds` of 300) is 19 MB, the usual limit of 120 s is 8 MB.

The worker exits 0 as soon as stdin closes or its parent is gone, also in the middle of a request, and 2 on
anything that is not a frame. Its fd 1 is `/dev/null` and replies go to a private copy, so a library that
prints cannot break the stream. `--selftest` opens ONNX Runtime and exits 0 or 1.

## Recognizer proxy

`SpeechRecognizer` and `QwenRecognizer` keep their usual headers and meaning. One worker per object;
destroying the object (the service does so after 10 minutes without use) ends the process.
`include/zy_voice_remote.h` adds what the classes cannot say.

| Event | Result |
|---|---|
| `ok=false` reply (model error) | the call returns false with that error; same worker |
| Crash, broken or wrong reply | a new worker loads the model and the request is sent again, once per recording; then `"the recognizer process failed"` |
| Time limit (load 60 s; other requests 20 s + 1 s per second of sound) | killed, `"the recognizer took too long"`, not sent again |
| `load()` crashes or hangs | returns false; not retried by itself |
| Worker program missing | `"cannot start the recognizer process: ..."` |
| `abort_requests()` | waiting calls return false, `"cancelled"`, and so does every later one until `begin_recording()`; idle workers keep their model |
| `shutdown()` | the same until `resume()`, and every worker ends |
| `has_worker()` | whether a worker with its model is left |

`loaded()` stays true after a worker is lost: the object still knows its model and starts another.

Two calls are needed for this to hold:

* **`remote::begin_recording()` at the start of each recording**, before a model is loaded. The service makes
  a new object after a failed load, and with Qwen asks again every 0.5 s; only this call limits all of them to
  one replacement.
* **`remote::shutdown()` before `VoiceService::stop()`**, which joins the thread that may be waiting for a
  request. `VoiceHooksMac::stop()` does it, and `start()` calls `resume()`.

## Audio source

`include/zy_voice_audio_source.h`: `start(Sink)` and `stop()`, 16 kHz mono float chunks of any size. **There is
no default source**: without `set_audio_source_factory` a recording fails, so nothing opens the microphone by
accident. The input method sets `make_microphone_source`, the tests set made-up ones.

The microphone source never asks for permission. It taps the default input about every 100 ms, converts to
16 kHz mono, and starts again when the device or its format changes.

The recorder does not trust a source to say that it stopped:

* no samples for 5 s (silence is samples too) ends the recording as a failed microphone;
* a recording the user ends when samples had come and then stopped for 1.5 s is a failure as well, rather than
  text with its end missing;
* a source that never delivered anything is not a failure (a headset may still be waking up): that recording
  ends as "no speech".

## Voice service

`server/src/voice_service.{h,cc}` is shared with Windows; the Mac's parts are behind `#ifndef _WIN32`:

* **The microphone closes at once** at every end of a recording, also while a model is loading or recognizing.
* **"Listening" is shown only when it is true**: when the first samples arrive, not at the key. The state
  `kVoiceListening` starts at the key, so the shell must not draw a sign of its own from it.
* **A new recording does not wait for an old one.** A load or recognition for a recording that was given up is
  ended with `remote::abort_requests()`.
* **A plugin that does not work** is named with the reason in the place of the message. The plugin host is asked
  before the service's lock is taken.
* **A text that was cut** (8000 bytes) is typed as far as it goes, and the bar says so.
* **"Only my own voice"** (`voice.own_voice`): once a recording has ended, `VoiceGate` mutes what others said,
  on the service's thread, before the recognizer or a plugin gets the sound. The speaker model stays loaded for
  10 minutes. Without the model or the sample, or when it fails, the whole recording is recognized.
* **The stop button only ends the recording the bar shows** (`VoiceOverlay` notes its session); it never starts one.
* **A lost microphone is said at once**, and no text is given.
* **The bar is changed with the service's lock held**, so a late result never covers the next recording's bar.
  The bar's functions only note the change and queue it for the main thread; they must never call the service
  back or wait for the main thread.
* **The last ten seconds** before the longest length (`voice.max_seconds`, 120 s unless set) are counted on the
  bar, by the sound recorded and not by the clock.
* **Text while speaking** (Qwen3-ASR and `stream` plugins) is on the bar, or in the input box when the shell asks
  for it with every poll (`take_status(..., text_in_box)`). The shell may change that at any poll while recording.
* **Sessions are touched on the main thread only.**
* **Permission**: not decided yet asks the system, says "allow, then press again" and records nothing; denied
  points to System Settings.
* **Secure input** while recording, or with text waiting, drops it with a message. It is looked for every
  100 ms, at the voice key and before any text is handed out. With nothing recording, a voice key in a password
  field shows nothing: the shell does not hand keys to the engine then.

## The voice sample

`VoiceSampleRecording` (`include/zy_voice_sample.h`) records the sample of "only my own voice" for the settings
program, which asks over the control channel ([mac/bridge/README.md](../bridge/README.md), "The voice sample").
It has no thread: the requests do the work. The recording ends by itself at the longest length, when the
microphone fails, when the voice key is pressed, when a password field gets the keyboard and when nobody asks
about it for 5 s. The file, `own-voice-sample.wav`, is in the user data folder's `local/`, never in
`~/Library/Caches`: the system may empty that, and other people's voices would be typed again without a word.

## For the shell

The bridge starts it (`ZYBCore.mm`), and only when the host passed devices
(`ZYBServiceConfiguration.voiceDevices`, from `ZYBSystemVoiceDevices()`). The Objective-C API is in
`mac/bridge/ZhiyiBridge.h`: `ZYBKeyResult.voiceState`, `-takeVoiceStatusWithTextInBox:`, `-cancelVoice`,
`-setVoiceAnchor:clientWindowLevel:`, `ZYBVoiceKeys`.

| When | Call |
|---|---|
| Before a key that may start a recording | `-setVoiceAnchor:clientWindowLevel:` |
| The voice key | key codes `0x97` press, `0x98` release, `0x99` cancel through `processKeyCode:` |
| `voiceState` is not idle | a 100 ms main thread timer calling `-takeVoiceStatusWithTextInBox:` until it answers idle or done |
| It answers `Done` | the text as marked text (Backspace and Esc delete it, Enter keeps it, other keys commit it first) |
| It answers `DoneCommit` | insert the text |
| The shell gives up outside a key | `-cancelVoice` |

* The text is dropped when nobody takes it within 5 s. The bar's stop button ends a recording without any key,
  so the timer must run from the key that started it.
* While recording the engine takes every key but lone modifiers and the other switch keys. Command shortcuts
  keep passing by the engine.
* The bar makes no window unless `zy_voice_overlay_enable_window()` was called
  ([overlay/README.md](overlay/README.md)).

## Traps in the shared sources

* `voice_recognizer.cc` and `qwen_asr.cc` open ONNX Runtime with `load_onnx_runtime`; a missing runtime still
  reads "onnxruntime.dll not found" in a log.
* `qwen_asr.cc` turns the CPU memory arena off on macOS: the text is the same, and much less memory stays in use
  after a long recording.
* `ZHIYI_VOICE_REMOTE` leaves the recognizer classes to the proxy. A library with it and one without must not
  meet in one program.

## Tests

`ctest --test-dir <build> -R mac_voice`. None opens a microphone or a window, asks for the permission or looks
for a device.

| Test | What |
|---|---|
| `mac_voice_remote_test` | the proxy with the real worker loop over a made-up recognizer: crash, hang, nonsense, abort, shutdown, no orphan, no leaked descriptor |
| `mac_voice_default_worker_path_test`, `mac_voice_files_test` | where the worker and installed models are looked for |
| `mac_voice_worker_test` | the real worker without models |
| `mac_voice_recorder_test` | the recorder over a made-up microphone |
| `mac_voice_service_test`, `..._race_test`, `..._proxy_test` | every state, refusal and ending of the service, a late bar change, the real proxy |
| `mac_voice_service_plugin_test` | a voice plugin that does not work or sends text while speaking, with the real plugin host and a made-up plugin: what the bar says and what the client is given |
| `mac_voice_sample_test` | the voice sample: every request, refusal and ending |
| `mac_voice_own_voice_model_test` | the real speaker model over two voices of the system's speech synthesis (`say` to a file); skipped without it |
| `mac_voice_dispatch_test`, `mac_voice_key_test` | the voice key through the dispatch code |
| `mac_voice_audio_convert_test` | the conversion to 16 kHz and the sink's thread rules |
| `mac_voice_link_check`, `..._contents_check`, `mac_voice_service_link_check` | the libraries link, and the input method's hold no recognizer |
| `mac_voice_clip_test`, `mac_voice_service_clip_test` | both models over recordings of your own; skipped (77) without them |

For the last two set `ZHIYI_VOICE_MODEL_DIR` (with `sensevoice/` and `qwen3/`) and `ZHIYI_VOICE_CLIPS_DIR`:
recordings `NN.m4a`, and `expected.md` with a line `N. text` for each. Text in full-width parentheses is not
spoken. `mac_voice_service_clip_test` expects `10.m4a`, and no other, to be without speech. Both print clip
numbers, error rates, times and memory only, never text. The own voice test needs `ZHIYI_OWN_VOICE_MODEL_DIR`,
a folder with the model's two files; with `ZHIYI_VOICE_MODEL_DIR` too, SenseVoice has to write what is left.
