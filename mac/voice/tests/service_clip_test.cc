// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The whole path of a recording with the real models: a recorded clip as the microphone's sound,
// the voice service and recorder, the real speech detector in this process, the real
// zhiyi-asr-worker through the proxy. The service's text must be what the proxy gives for the same
// samples, the clip without speech (10.m4a) must end as such, every other one must give text, and
// one longer than voice.max_seconds (kMaxSeconds here) must end by itself. The overlay, permission and sessions are
// made up; no device is opened.
//
// ZHIYI_VOICE_MODEL_DIR and ZHIYI_VOICE_CLIPS_DIR as clip_regression_test.cc; exit 77 without
// them. The recordings are somebody's own: decoded in memory only, and neither sound nor text is
// printed or written -- only clip numbers, lengths and times.

#include <AudioToolbox/AudioToolbox.h>
#include <CoreFoundation/CoreFoundation.h>

#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <cstdio>
#include <string>
#include <vector>

#include <cxxime/qwen_asr.h>
#include <cxxime/voice_recognizer.h>
#include <zhiyi/unicode.h>

#include "service_world.h"
#include "watchdog.h"
#include "zy_voice_remote.h"

namespace {

using namespace voice_test;
namespace voice = cxxime::voice;
namespace remote = cxxime::voice::remote;

constexpr std::uint32_t kA = 1;
constexpr int kMaxSeconds = 60;  // this test's voice.max_seconds (its default is 120): long clips reach it

// To 16 kHz float mono, in memory (as clip_regression_test.cc).
bool decode(const std::string& path, std::vector<float>* out) {
    out->clear();
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(
        nullptr, reinterpret_cast<const UInt8*>(path.data()), static_cast<CFIndex>(path.size()), false);
    if (!url) return false;
    ExtAudioFileRef file = nullptr;
    const OSStatus opened = ExtAudioFileOpenURL(url, &file);
    CFRelease(url);
    if (opened != noErr) return false;
    AudioStreamBasicDescription format{};
    format.mSampleRate = voice::kSampleRate;
    format.mFormatID = kAudioFormatLinearPCM;
    format.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian;
    format.mChannelsPerFrame = 1;
    format.mBitsPerChannel = 32;
    format.mFramesPerPacket = 1;
    format.mBytesPerFrame = 4;
    format.mBytesPerPacket = 4;
    OSStatus status = ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat, sizeof(format), &format);
    std::vector<float> block(4096);
    while (status == noErr) {
        AudioBufferList list;
        list.mNumberBuffers = 1;
        list.mBuffers[0].mNumberChannels = 1;
        list.mBuffers[0].mDataByteSize = static_cast<UInt32>(block.size() * sizeof(float));
        list.mBuffers[0].mData = block.data();
        UInt32 frames = static_cast<UInt32>(block.size());
        status = ExtAudioFileRead(file, &frames, &list);
        if (status != noErr || frames == 0) break;
        out->insert(out->end(), block.begin(), block.begin() + frames);
    }
    ExtAudioFileDispose(file);
    return status == noErr && !out->empty();
}

// An installed model in the data folder: links to the files in `from`.
void link_model(const std::string& root, const std::string& from, const std::vector<const char*>& files) {
    mkdir(root.c_str(), 0700);
    mkdir((root + "/v1").c_str(), 0700);
    write_file(root + "/voice.json", "{\"version\": 1, \"dir\": \"v1\"}");
    for (const char* name : files) CHECK(symlink((from + "/" + name).c_str(), (root + "/v1/" + name).c_str()) == 0);
}

void run_model(bool qwen, const std::string& model_dir, const std::vector<std::pair<int, std::vector<float>>>& clips) {
    const char* name = qwen ? "qwen3-asr" : "sensevoice";
    remote::reset_for_test();
    remote::Options options;
    options.worker_path = ZHIYI_ASR_WORKER;
    remote::set_options(options);
    fake::reset_overlay();
    auto env = std::make_shared<Environment>();
    fake::Microphone mic;
    voice::set_audio_source_factory(mic.factory());
    auto config = voice_config();
    config->voice_model = voice::voice_model_name(qwen ? voice::VoiceModel::kQwen : voice::VoiceModel::kSenseVoice);
    config->voice_max_seconds = kMaxSeconds;
    VoiceHooksMac hooks(env);
    ::VoiceService::Sessions sessions;
    sessions.set_capture = [](std::uint32_t, bool) { return true; };
    sessions.capabilities = [](std::uint32_t) { return cxxime::kClientCapabilityVoiceInput; };
    hooks.start(std::move(sessions), config);

    // The same recognizer called directly, in a worker of its own.
    voice::SpeechRecognizer sense;
    voice::QwenRecognizer direct;
    std::string error;
    const std::wstring dir = zhiyi::platform::utf8_to_wide(model_dir + "/");
    const bool loaded =
        qwen ? direct.load({dir + L"qwen3-asr-encoder.onnx", dir + L"qwen3-asr-decoder.onnx",
                            dir + L"qwen3-asr-tokens.txt", dir + L"qwen3-asr-mel.bin", dir + L"qwen3-asr.json"},
                           voice::cpu_threads(), &error)
             : sense.load(dir + L"model.int8.onnx", dir + L"tokens.txt", -1, voice::cpu_threads(), &error);
    CHECK(loaded);
    if (!loaded) return;

    bool partial_seen = false;
    for (const auto& [number, samples] : clips) {
        const std::size_t cap = static_cast<std::size_t>(kMaxSeconds) * voice::kSampleRate;
        const bool capped = samples.size() > cap;
        const std::size_t recorded = (std::min)(samples.size(), cap);
        const int opened = mic.opened;
        const std::size_t partials = fake::overlay().partials.size();
        hooks.toggle(kA);
        CHECK(wait_for([&] { return mic.opened == opened + 1; }, env.get()));
        // As fast as it goes, but with room for a step of the text while speaking in short clips.
        const std::size_t block = voice::kSampleRate / 2;
        for (std::size_t at = 0; at < samples.size(); at += block) {
            const std::size_t end = (std::min)(samples.size(), at + block);
            if (!mic.push(std::vector<float>(samples.begin() + at, samples.begin() + end))) break;
            if (qwen && samples.size() < 12u * voice::kSampleRate) usleep(300000);
        }
        if (qwen && fake::overlay().partials.size() > partials) partial_seen = true;
        const auto before = Clock::now();
        if (capped) {
            CHECK(wait_for([&] { return !mic.is_open(); }, env.get()));
        } else {
            hooks.toggle(kA);
            CHECK(!mic.is_open());
        }
        CHECK(wait_for(
            [&] {
                const std::uint32_t state = hooks.state(kA);
                return state != cxxime::kVoiceListening && state != cxxime::kVoiceRecognizing;
            },
            env.get(), 120000));
        const double took = ms_since(before);
        std::string text;
        const std::uint32_t state = hooks.take_status(kA, &text);
        std::string same;
        const bool ok = qwen ? direct.transcribe(samples.data(), recorded, voice::Language::kAuto, &same, &error)
                             : sense.transcribe(samples.data(), recorded, voice::Language::kAuto, true, &same, &error);
        CHECK(ok);
        if (state != cxxime::kVoiceDone) {
            // No speech: the detector of the service heard none.
            CHECK(fake::overlay().message == ZY_VOICE_MESSAGE_NO_SPEECH);
            std::printf("  clip %02d  %5.1f s  no speech\n", number, samples.size() / 16000.0);
            CHECK(number == 10);
            continue;
        }
        CHECK(number != 10);
        // The service cuts a text that has no room in the answer (kVoiceTextCapacity).
        const bool equal = !text.empty() && same.compare(0, text.size(), text) == 0 &&
                           (text.size() == same.size() || same.size() >= cxxime::kVoiceTextCapacity);
        CHECK(equal);
        std::printf("  clip %02d  %5.1f s%s  %4zu bytes of text, as the recognizer alone: %s, %6.0f ms\n", number,
                    samples.size() / 16000.0, capped ? " (stopped at the longest length)" : "", text.size(),
                    equal ? "yes" : "NO", took);
        std::fflush(stdout);
    }
    if (qwen) CHECK(partial_seen);
    hooks.stop();
    voice::set_audio_source_factory({});
    std::printf("%s done\n", name);
}

}  // namespace

int main() {
    const char* models = std::getenv("ZHIYI_VOICE_MODEL_DIR");
    const char* clips_dir = std::getenv("ZHIYI_VOICE_CLIPS_DIR");
    if (!models || !*models || !clips_dir || !*clips_dir) {
        std::printf("ZHIYI_VOICE_MODEL_DIR and ZHIYI_VOICE_CLIPS_DIR are not set; skipped\n");
        return 77;
    }
    test_support::start_watchdog(800, "mac_voice_service_clip_test");
    std::vector<std::pair<int, std::vector<float>>> clips;
    for (int number = 1; number <= 99; ++number) {
        char name[16];
        std::snprintf(name, sizeof(name), "%02d.m4a", number);
        std::vector<float> samples;
        if (decode(std::string(clips_dir) + "/" + name, &samples)) clips.emplace_back(number, std::move(samples));
    }
    CHECK(!clips.empty());

    const std::string root = test_support::make_temp_dir("zhiyi-voice-clips");
    const std::string local = root + "/local";
    setenv("ZHIYI_HOME", root.c_str(), 1);
    setenv("ZHIYI_LOCAL_DATA_DIR", local.c_str(), 1);
    mkdir(local.c_str(), 0700);
    const std::string sense_dir = std::string(models) + "/sensevoice";
    const std::string qwen_dir = std::string(models) + "/qwen3";
    link_model(local + "/" + voice::kVoiceDir, sense_dir,
               {voice::kVoiceModelFile, voice::kVoiceTokensFile, voice::kVoiceVadFile});
    link_model(local + "/" + voice::kQwenVoiceDir, qwen_dir,
               {voice::kQwenEncoderFile, voice::kQwenDecoderFile, voice::kQwenTokensFile, voice::kQwenMelFile,
                voice::kQwenConfigFile, voice::kVoiceVadFile});

    run_model(false, sense_dir, clips);
    run_model(true, qwen_dir, clips);
    // The links only: remove_tree does not follow them.
    test_support::remove_tree(root);
    const int failures = test_support::failures();
    std::printf("%s: %d failures\n", failures ? "FAILED" : "ok", failures);
    return failures ? 1 : 0;
}
