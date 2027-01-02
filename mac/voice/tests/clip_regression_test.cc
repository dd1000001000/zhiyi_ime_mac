// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Both real models over recorded clips, as the input method runs them: the speech detector in this
// process, recognition in zhiyi-asr-worker through the proxy. The text must be the same as the
// recognizers give in one process (clip_inprocess.cc), and the character error rate against the
// clips' script must stay under a limit.
//
//   ZHIYI_VOICE_MODEL_DIR  a folder with sensevoice/ (model.int8.onnx, tokens.txt,
//                          silero_vad.onnx) and qwen3/ (the qwen3-asr-* files)
//   ZHIYI_VOICE_CLIPS_DIR  NN.m4a (or any format AudioToolbox reads under that name) and
//                          expected.md: lines "N. text", UTF-8; text in full-width parentheses is
//                          not spoken, and a line with nothing else is a clip without speech text
//
// Exit 77 (skipped) without them. The recordings and what is recognized are somebody's own: the
// sound is decoded in memory only, and nothing of the text or the script is printed or written --
// only clip numbers, error rates, times and memory.

#include <AudioToolbox/AudioToolbox.h>
#include <CoreFoundation/CoreFoundation.h>

#include <libproc.h>
#include <signal.h>
#include <spawn.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/wait.h>

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <map>
#include <string>
#include <vector>

#include <cxxime/qwen_asr.h>
#include <cxxime/voice_recognizer.h>

#include "clip_pipe.h"
#include "zy_voice_remote.h"

extern char** environ;

namespace {

namespace voice = cxxime::voice;
namespace remote = cxxime::voice::remote;
using Clock = std::chrono::steady_clock;

// Limits of the mean error rate over the clips with a script, in percent (punctuation, spaces and
// case not counted; a number written as digits where the script spells it counts as errors, which
// is why SenseVoice is also run without that formatting).
constexpr double kSenseVoiceLimit = 15.0;       // voice.itn on, the default
constexpr double kSenseVoicePlainLimit = 10.0;  // voice.itn off
constexpr double kQwenLimit = 6.0;
constexpr double kCappedSeconds = 60.0;  // longer clips also cut here (voice.max_seconds' default is 120)

int g_failures = 0;

void fail(const std::string& what) {
    std::printf("FAILED: %s\n", what.c_str());
    ++g_failures;
}

double ms_since(Clock::time_point start) {
    return std::chrono::duration<double, std::milli>(Clock::now() - start).count();
}

bool is_file(const std::string& path) {
    struct stat info = {};
    return stat(path.c_str(), &info) == 0 && S_ISREG(info.st_mode);
}

// To 16 kHz float mono, in memory.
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

// The characters that count: compatibility forms joined, lower case, no punctuation, symbols,
// spaces or controls ('%' kept).
std::u32string normalized(const std::string& text) {
    std::u32string out;
    CFStringRef string = CFStringCreateWithBytes(nullptr, reinterpret_cast<const UInt8*>(text.data()),
                                                 static_cast<CFIndex>(text.size()), kCFStringEncodingUTF8, false);
    if (!string) return out;
    CFMutableStringRef folded = CFStringCreateMutableCopy(nullptr, 0, string);
    CFRelease(string);
    CFStringNormalize(folded, kCFStringNormalizationFormKC);
    CFStringLowercase(folded, nullptr);
    const CFRange all = CFRangeMake(0, CFStringGetLength(folded));
    std::vector<char32_t> points(static_cast<std::size_t>(all.length) + 1);
    CFIndex used = 0;
    CFStringGetBytes(folded, all, kCFStringEncodingUTF32LE, 0, false, reinterpret_cast<UInt8*>(points.data()),
                     static_cast<CFIndex>(points.size() * sizeof(char32_t)), &used);
    CFRelease(folded);
    const CFCharacterSetPredefinedSet skipped[] = {kCFCharacterSetPunctuation, kCFCharacterSetWhitespaceAndNewline,
                                                   kCFCharacterSetSymbol, kCFCharacterSetControl};
    for (std::size_t i = 0; i < static_cast<std::size_t>(used) / sizeof(char32_t); ++i) {
        const char32_t c = points[i];
        bool skip = false;
        for (const auto set : skipped) {
            skip = skip || CFCharacterSetIsLongCharacterMember(CFCharacterSetGetPredefined(set), c);
        }
        if (!skip || c == U'%') out.push_back(c);
    }
    return out;
}

// Character error rate in percent: edit distance over the reference's length.
double error_rate(const std::u32string& reference, const std::u32string& text) {
    std::vector<std::size_t> row(text.size() + 1);
    for (std::size_t j = 0; j <= text.size(); ++j) row[j] = j;
    for (std::size_t i = 1; i <= reference.size(); ++i) {
        std::size_t previous = row[0];
        row[0] = i;
        for (std::size_t j = 1; j <= text.size(); ++j) {
            const std::size_t above = row[j];
            row[j] = std::min({row[j] + 1, row[j - 1] + 1, previous + (reference[i - 1] != text[j - 1] ? 1u : 0u)});
            previous = above;
        }
    }
    return 100.0 * static_cast<double>(row[text.size()]) / static_cast<double>(reference.size());
}

// expected.md: clip number to the spoken part of its line.
std::map<int, std::string> read_script(const std::string& path) {
    std::map<int, std::string> out;
    std::ifstream in(path, std::ios::binary);
    std::string line;
    const std::string open = "\xEF\xBC\x88", close = "\xEF\xBC\x89";  // full-width parentheses
    while (std::getline(in, line)) {
        if (line.compare(0, 3, "\xEF\xBB\xBF") == 0) line.erase(0, 3);
        while (!line.empty() && (line.back() == '\r' || line.back() == ' ')) line.pop_back();
        char* after = nullptr;
        const long number = std::strtol(line.c_str(), &after, 10);
        if (number <= 0 || number > 99 || !after || *after != '.') continue;
        std::string text = after + 1;
        for (std::size_t at = text.find(open); at != std::string::npos; at = text.find(open, at)) {
            const std::size_t end = text.find(close, at);
            if (end == std::string::npos) break;
            text.erase(at, end + close.size() - at);
        }
        out[static_cast<int>(number)] = text;
    }
    return out;
}

// The most memory the process has had, in MB (0: unknown).
double peak_mb(int pid) {
    rusage_info_v4 usage{};
    if (proc_pid_rusage(pid, RUSAGE_INFO_V4, reinterpret_cast<rusage_info_t*>(&usage)) != 0) return 0;
    return static_cast<double>(usage.ri_lifetime_max_phys_footprint) / 1048576.0;
}

// clip_inprocess, started on the same model.
class Reference {
public:
    Reference(const std::string& kind, const std::string& dir) {
        int in[2], out[2];
        if (pipe(in) != 0 || pipe(out) != 0) return;
        posix_spawn_file_actions_t actions;
        posix_spawn_file_actions_init(&actions);
        posix_spawn_file_actions_adddup2(&actions, in[0], 0);
        posix_spawn_file_actions_adddup2(&actions, out[1], 1);
        for (int fd : {in[0], in[1], out[0], out[1]}) posix_spawn_file_actions_addclose(&actions, fd);
        std::string program = ZHIYI_CLIP_INPROCESS, a = kind, b = dir;
        char* argv[] = {&program[0], &a[0], &b[0], nullptr};
        if (posix_spawn(&pid_, program.c_str(), &actions, nullptr, argv, environ) != 0) pid_ = 0;
        posix_spawn_file_actions_destroy(&actions);
        close(in[0]);
        close(out[1]);
        to_ = in[1];
        from_ = out[0];
    }
    ~Reference() {
        if (to_ >= 0) close(to_);
        if (pid_ > 0) waitpid(pid_, nullptr, 0);
        if (from_ >= 0) close(from_);
    }
    bool run(std::uint32_t operation, const std::vector<float>& samples, std::string* text) {
        const std::uint32_t head[2] = {operation, static_cast<std::uint32_t>(samples.size())};
        std::uint32_t answer[2] = {0, 0};
        if (pid_ <= 0 || !clip::write_exact(to_, head, sizeof(head)) ||
            !clip::write_exact(to_, samples.data(), samples.size() * sizeof(float)) ||
            !clip::read_exact(from_, answer, sizeof(answer)) || answer[1] > (1u << 24)) {
            return false;
        }
        text->resize(answer[1]);
        return clip::read_exact(from_, &(*text)[0], answer[1]) && answer[0] == 1;
    }

private:
    pid_t pid_ = 0;
    int to_ = -1, from_ = -1;
};

struct Clip {
    int number = 0;
    std::vector<float> samples;
    std::u32string script;  // empty: nothing is meant to be said
};

struct Mean {
    double sum = 0;
    int count = 0;
    double value() const { return count ? sum / count : 0; }
};

std::string rate_text(const std::u32string& script, const std::u32string& text) {
    char buffer[64];
    if (script.empty()) {
        std::snprintf(buffer, sizeof(buffer), "CER      - (%zu chars)", text.size());
    } else {
        std::snprintf(buffer, sizeof(buffer), "CER %5.1f%%", error_rate(script, text));
    }
    return buffer;
}

void run_model(bool qwen, const std::string& dir, const std::vector<Clip>& clips, double limit) {
    const char* name = qwen ? "qwen3-asr" : "sensevoice";
    const int started = remote::workers_started();
    voice::SpeechRecognizer sense;
    voice::QwenRecognizer recognizer;
    std::string error;
    const auto start = Clock::now();
    const bool loaded =
        qwen ? recognizer.load(clip::qwen_files(dir), voice::cpu_threads(), &error)
             : sense.load(clip::wide(dir + "/model.int8.onnx"), clip::wide(dir + "/tokens.txt"), -1,
                          voice::cpu_threads(), &error);
    if (!loaded) {
        fail(std::string(name) + " did not load: " + error);
        return;
    }
    const int worker = remote::last_worker_pid();
    std::printf("%s: %d threads, loaded in %.0f ms, peak %.0f MB\n", name, voice::cpu_threads(), ms_since(start),
                peak_mb(worker));
    Reference reference(qwen ? "qwen3" : "sensevoice", dir);

    // One run of a clip: the product's call, timed, and the same in one process.
    const auto whole = [&](const char* label, const std::vector<float>& samples, const std::u32string& script,
                           Mean* mean, bool itn) {
        std::string text, same;
        const auto begin = Clock::now();
        const bool ok =
            qwen ? recognizer.transcribe(samples.data(), samples.size(), voice::Language::kAuto, &text, &error)
                 : sense.transcribe(samples.data(), samples.size(), voice::Language::kAuto, itn, &text, &error);
        const double took = ms_since(begin);
        if (!ok) {
            fail(std::string(name) + " clip " + label + ": " + error);
            return;
        }
        const std::u32string got = normalized(text);
        std::printf("  clip %-7s %s  time %6.0f ms  peak %5.0f MB\n", label, rate_text(script, got).c_str(), took,
                    peak_mb(worker));
        if (!script.empty() && mean) {
            mean->sum += error_rate(script, got);
            ++mean->count;
        }
        if (!reference.run(itn ? clip::kWhole : clip::kPlain, samples, &same)) {
            fail(std::string(name) + " clip " + label + ": no answer in one process");
        } else if (same != text) {
            fail(std::string(name) + " clip " + label + ": the worker's text differs from one process's");
        }
        std::fflush(stdout);
    };

    Mean mean;
    for (const Clip& c : clips) {
        char label[16];
        std::snprintf(label, sizeof(label), "%02d", c.number);
        whole(label, c.samples, c.script, &mean, true);
        const std::size_t cap = static_cast<std::size_t>(kCappedSeconds * voice::kSampleRate);
        if (c.samples.size() > cap) {
            // As voice input records it: stopped at the longest length. Against the whole script.
            const std::vector<float> capped(c.samples.begin(), c.samples.begin() + cap);
            std::snprintf(label, sizeof(label), "%02d@%.0fs", c.number, kCappedSeconds);
            whole(label, capped, c.script, nullptr, true);
        }
    }
    std::printf("  mean CER %.1f%% over %d clips (limit %.1f%%)\n", mean.value(), mean.count, limit);
    if (!mean.count || mean.value() > limit) fail(std::string(name) + ": the error rate is over its limit");

    if (!qwen) {
        std::printf("%s, numbers as words (voice.itn off)\n", name);
        Mean plain;
        for (const Clip& c : clips) {
            char label[16];
            std::snprintf(label, sizeof(label), "%02d", c.number);
            whole(label, c.samples, c.script, &plain, false);
        }
        std::printf("  mean CER %.1f%% over %d clips (limit %.1f%%)\n", plain.value(), plain.count,
                    kSenseVoicePlainLimit);
        if (!plain.count || plain.value() > kSenseVoicePlainLimit) {
            fail(std::string(name) + " without number formatting: over its limit");
        }
    }

    if (qwen) {
        std::printf("%s, text while speaking (a step every 0.5 s of sound)\n", name);
        Mean streamed;
        for (const Clip& c : clips) {
            std::string text, all, same;
            double worst = 0, last = 0;
            int steps = 0;
            bool ok = true;
            recognizer.start(voice::Language::kAuto);
            for (std::size_t end = clip::kStep; ok && end <= c.samples.size(); end += clip::kStep) {
                const auto begin = Clock::now();
                ok = recognizer.partial(c.samples.data(), end, &text, &error);
                worst = std::max(worst, ms_since(begin));
                all += text + "\n";
                ++steps;
            }
            const auto begin = Clock::now();
            ok = ok && recognizer.finish(c.samples.data(), c.samples.size(), &text, &error);
            last = ms_since(begin);
            if (!ok) {
                fail(std::string(name) + " stream " + std::to_string(c.number) + ": " + error);
                continue;
            }
            all += text;
            const std::u32string got = normalized(text);
            std::printf("  clip %02d      %s  time %6.0f ms (%d steps, longest %.0f ms)  peak %5.0f MB\n", c.number,
                        rate_text(c.script, got).c_str(), last, steps, worst, peak_mb(worker));
            if (!c.script.empty()) {
                streamed.sum += error_rate(c.script, got);
                ++streamed.count;
            }
            if (!reference.run(clip::kStream, c.samples, &same)) {
                fail(std::string(name) + " stream " + std::to_string(c.number) + ": no answer in one process");
            } else if (same != all) {
                fail(std::string(name) + " stream " + std::to_string(c.number) +
                     ": the worker's texts differ from one process's");
            }
            std::fflush(stdout);
        }
        std::printf("  mean CER %.1f%% over %d clips (limit %.1f%%)\n", streamed.value(), streamed.count, limit);
        if (!streamed.count || streamed.value() > limit) fail(std::string(name) + " stream: over its limit");
    }
    if (remote::workers_started() != started + 1) fail(std::string(name) + ": the worker was replaced");
}

}  // namespace

int main() {
    const char* models_env = std::getenv("ZHIYI_VOICE_MODEL_DIR");
    const char* clips_env = std::getenv("ZHIYI_VOICE_CLIPS_DIR");
    const std::string models = models_env ? models_env : "";
    const std::string clips_dir = clips_env ? clips_env : "";
    if (models.empty() || clips_dir.empty()) {
        std::printf("skipped: set ZHIYI_VOICE_MODEL_DIR and ZHIYI_VOICE_CLIPS_DIR\n");
        return 77;
    }
    for (const char* file : {"sensevoice/model.int8.onnx", "sensevoice/tokens.txt", "sensevoice/silero_vad.onnx",
                             "qwen3/qwen3-asr-encoder.onnx", "qwen3/qwen3-asr-decoder.onnx",
                             "qwen3/qwen3-asr-tokens.txt", "qwen3/qwen3-asr-mel.bin", "qwen3/qwen3-asr.json"}) {
        if (!is_file(models + "/" + file)) {
            std::printf("skipped: no %s in ZHIYI_VOICE_MODEL_DIR\n", file);
            return 77;
        }
    }
    const std::map<int, std::string> script = read_script(clips_dir + "/expected.md");
    if (script.empty()) {
        std::printf("skipped: no expected.md in ZHIYI_VOICE_CLIPS_DIR\n");
        return 77;
    }
    std::vector<Clip> clips;
    for (const auto& [number, text] : script) {
        char name[32];
        std::snprintf(name, sizeof(name), "/%02d.m4a", number);
        if (!is_file(clips_dir + name)) {
            std::printf("skipped: no %02d.m4a in ZHIYI_VOICE_CLIPS_DIR\n", number);
            return 77;
        }
        Clip c;
        c.number = number;
        c.script = normalized(text);
        if (!decode(clips_dir + name, &c.samples)) {
            std::printf("FAILED: clip %02d cannot be decoded\n", number);
            return 1;
        }
        clips.push_back(std::move(c));
    }
    signal(SIGPIPE, SIG_IGN);  // the reference program's pipes
    remote::Options options;
    options.worker_path = ZHIYI_ASR_WORKER;
    remote::set_options(options);

    // The speech detector, in this process as in the input method.
    {
        if (!voice::runtime_available()) {
            std::printf("FAILED: no ONNX Runtime\n");
            return 1;
        }
        voice::SpeechDetector detector;
        std::string error;
        if (!detector.load(clip::wide(models + "/sensevoice/silero_vad.onnx"), &error)) {
            std::printf("FAILED: speech detector: %s\n", error.c_str());
            return 1;
        }
        std::printf("speech detector\n");
        for (const Clip& c : clips) {
            detector.reset();
            const auto start = Clock::now();
            for (std::size_t at = 0; at + voice::kVadWindow <= c.samples.size(); at += voice::kVadWindow) {
                detector.accept(c.samples.data() + at);
            }
            std::printf("  clip %02d      %5.1f s of sound  speech %s  time %4.0f ms\n", c.number,
                        static_cast<double>(c.samples.size()) / voice::kSampleRate,
                        detector.heard() ? "yes" : "no ", ms_since(start));
            // A clip with something to say must reach the recognizer; one without must not.
            if (c.script.empty() == detector.heard()) {
                fail("the detector is wrong about clip " + std::to_string(c.number));
            }
        }
    }

    run_model(false, models + "/sensevoice", clips, kSenseVoiceLimit);
    run_model(true, models + "/qwen3", clips, kQwenLimit);
    std::printf("%d failure(s)\n", g_failures);
    return g_failures ? 1 : 0;
}
