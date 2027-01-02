// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// "Only my own voice" (cxxime/own_voice.h) with the real speaker model, which macOS's ONNX Runtime
// has to load with its weights in the second file: two voices of the system's speech synthesis
// (`say` to a file; nothing is played and nobody is recorded) take turns, and only the one of the
// sample may be left. Then the time and the memory of long recordings, and a cancelled one.
//
//   ZHIYI_OWN_VOICE_MODEL_DIR  a folder with model_quantized.onnx and model_quantized.onnx_data
//   ZHIYI_VOICE_MODEL_DIR      optional, as clip_regression_test.cc: SenseVoice then has to write
//                              what the user said, and nothing the other one said
//
// Exit 77 (skipped) without the first, or when the system has not both voices.
//
// The two are voices the model tells apart. It does not always: of 21 pairs of the system's voices, in 6 it
// took both for one speaker and kept nearly all of the other ("Samantha" with "Karen" or "Fred", "Kathy" with
// "Ralph", "Reed" with "Sandy" in English, "Tingting" and "Meijia" both ways). With these two it happened too, after
// 27 s, when each said one sentence over and over; the long recordings here go through several. So this test tells
// that the model runs and is used as it should be, not how well it does with people.

#include <mach/mach.h>
#include <signal.h>
#include <spawn.h>
#include <sys/stat.h>
#include <sys/wait.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iterator>
#include <string>
#include <thread>
#include <vector>

#include <cxxime/own_voice.h>
#include <cxxime/voice_recognizer.h>
#include <zhiyi/unicode.h>

#include "test_support.h"
#include "watchdog.h"
#include "zy_voice_remote.h"

extern char** environ;

namespace {

namespace voice = cxxime::voice;
using Clock = std::chrono::steady_clock;
using Sound = std::vector<float>;

constexpr int kRate = voice::kSampleRate;

std::string g_folder;

double ms_since(Clock::time_point start) {
    return std::chrono::duration<double, std::milli>(Clock::now() - start).count();
}

double footprint_mb() {
    task_vm_info_data_t info = {};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&info), &count) != KERN_SUCCESS) return 0;
    return static_cast<double>(info.phys_footprint) / (1024 * 1024);
}

// `text` in the system's voice `name`; empty when there is no such voice.
Sound speak(const char* name, const char* text) {
    static int files = 0;
    const std::string path = g_folder + "/" + std::to_string(++files) + ".wav";
    std::vector<std::string> words = {"/usr/bin/say", "-v", name, "-o", path, "--file-format=WAVE",
                                      "--data-format=LEI16@16000", text};
    std::vector<char*> arguments;
    for (std::string& word : words) arguments.push_back(word.data());
    arguments.push_back(nullptr);
    pid_t pid = 0;
    int status = 0;
    if (posix_spawn(&pid, arguments[0], nullptr, nullptr, arguments.data(), environ) != 0) return {};
    // The system's speech service can leave `say` waiting for ever.
    const auto start = Clock::now();
    pid_t ended = 0;
    while ((ended = waitpid(pid, &status, WNOHANG)) == 0) {
        if (ms_since(start) > 30000) {
            kill(pid, SIGKILL);
            waitpid(pid, &status, 0);
            std::printf("`say` did not end\n");
            return {};
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
    if (ended != pid || status != 0) return {};
    std::ifstream file(path, std::ios::binary);
    const std::string bytes((std::istreambuf_iterator<char>(file)), std::istreambuf_iterator<char>());
    // The chunks of the file up to "data".
    for (std::size_t at = 12; at + 8 <= bytes.size();) {
        std::uint32_t size = 0;
        std::memcpy(&size, bytes.data() + at + 4, 4);
        if (bytes.compare(at, 4, "data") == 0) {
            std::vector<std::int16_t> pcm((std::min<std::size_t>)(size, bytes.size() - at - 8) / 2);
            std::memcpy(pcm.data(), bytes.data() + at + 8, pcm.size() * 2);
            Sound out(pcm.size());
            std::transform(pcm.begin(), pcm.end(), out.begin(), [](std::int16_t value) { return value / 32768.0f; });
            return out;
        }
        at += 8 + size + (size & 1);
    }
    return {};
}

double energy(const Sound& sound, std::size_t first, std::size_t last) {
    double sum = 0;
    for (std::size_t i = first; i < last && i < sound.size(); ++i) sum += static_cast<double>(sound[i]) * sound[i];
    return sum;
}

struct Part {
    std::size_t first, last;
    bool users;
};

// The parts one after the other, 0.6 s apart.
Sound taking_turns(const std::vector<std::pair<const Sound*, bool>>& turns, std::vector<Part>* parts) {
    Sound out(kRate / 2, 0.0f);
    parts->clear();
    for (const auto& [sound, users] : turns) {
        parts->push_back({out.size(), out.size() + sound->size(), users});
        out.insert(out.end(), sound->begin(), sound->end());
        out.resize(out.size() + kRate * 6 / 10, 0.0f);
    }
    return out;
}

// How much of the energy of the user's parts, and of the other's, is left.
void check_kept(const char* what, const Sound& recording, const Sound& gated, const std::vector<Part>& parts) {
    CHECK(gated.size() >= recording.size());
    const std::size_t shift = gated.size() - (std::min)(gated.size(), recording.size());
    double had[2] = {}, left[2] = {};
    for (const Part& part : parts) {
        had[part.users] += energy(recording, part.first, part.last);
        left[part.users] += energy(gated, part.first + shift, part.last + shift);
    }
    const double user = had[1] > 0 ? 100 * left[1] / had[1] : 100, other = had[0] > 0 ? 100 * left[0] / had[0] : 0;
    std::printf("  %s: %.1f%% of the user's voice left, %.1f%% of the other's\n", what, user, other);
    CHECK(user > 90);
    CHECK(other < 5);
}

}  // namespace

int main() {
    const char* models = std::getenv("ZHIYI_OWN_VOICE_MODEL_DIR");
    if (!models || !*models) {
        std::printf("ZHIYI_OWN_VOICE_MODEL_DIR is not set; skipped\n");
        return 77;
    }
    test_support::start_watchdog(550, "mac_voice_own_voice_model_test");
    g_folder = test_support::make_temp_dir("zhiyi-own-voice-model");
    const auto done = [](int code) {
        test_support::remove_tree(g_folder);
        return code;
    };
    constexpr char kSample[] =
        "The weather is nice today. I want to finish my work first, then go for a walk in the afternoon, "
        "buy some fruit, and call home in the evening.";
    constexpr char kMine[] = "Please send the report to the office before Friday morning.";
    constexpr char kMore[] = "Then book a table for dinner.";
    constexpr char kTheirs[] = "The elephant is standing next to a purple umbrella.";
    constexpr const char* kVoices[] = {"Samantha", "Daniel"};
    Sound sample[2], mine[2], more[2], theirs[2];
    for (int i = 0; i < 2; ++i) {
        sample[i] = speak(kVoices[i], kSample);
        mine[i] = speak(kVoices[i], kMine);
        more[i] = speak(kVoices[i], kMore);
        theirs[i] = speak(kVoices[i], kTheirs);
        if (sample[i].empty() || mine[i].empty() || more[i].empty() || theirs[i].empty()) {
            std::printf("no voice %s on this Mac; skipped\n", kVoices[i]);
            return done(77);
        }
    }

    voice::OwnVoiceGate gate;
    std::string error;
    const double before = footprint_mb();
    auto start = Clock::now();
    const std::string model = std::string(models) + "/" + voice::kOwnVoiceModelFile;
    const bool loaded = gate.load(zhiyi::platform::utf8_to_wide(model), voice::cpu_threads(), &error);
    if (!loaded) std::printf("%s\n", error.c_str());
    CHECK(loaded);
    if (!loaded) return done(1);
    std::printf("loaded in %.0f ms with %d threads, %.0f MB more\n", ms_since(start), voice::cpu_threads(),
                footprint_mb() - before);

    voice::SpeechRecognizer recognizer;
    const char* recognizers = std::getenv("ZHIYI_VOICE_MODEL_DIR");
    if (recognizers && *recognizers) {
        voice::remote::Options options;
        options.worker_path = ZHIYI_ASR_WORKER;
        voice::remote::set_options(options);
        const std::wstring dir = zhiyi::platform::utf8_to_wide(std::string(recognizers) + "/sensevoice/");
        CHECK(recognizer.load(dir + L"model.int8.onnx", dir + L"tokens.txt", -1, voice::cpu_threads(), &error));
    }

    // Each of the two is the user once.
    for (int user = 0; user < 2; ++user) {
        const int other = 1 - user;
        std::printf("the user is %s\n", kVoices[user]);
        std::vector<Part> parts;
        Sound gated;
        const Sound turns = taking_turns({{&theirs[other], false}, {&mine[user], true}, {&more[other], false}, {&more[user], true}}, &parts);
        CHECK(gate.run(sample[user], turns, {}, {}, &gated, &error) == voice::GateResult::kOk);
        check_kept("taking turns", turns, gated, parts);
        if (recognizer.loaded()) {
            std::string all, kept;
            CHECK(recognizer.transcribe(turns.data(), turns.size(), voice::Language::kEnglish, false, &all, &error));
            CHECK(recognizer.transcribe(gated.data(), gated.size(), voice::Language::kEnglish, false, &kept, &error));
            std::printf("  recognized before: %s\n  and after: %s\n", all.c_str(), kept.c_str());
            CHECK(all.find("elephant") != std::string::npos && all.find("umbrella") != std::string::npos);
            CHECK(kept.find("report") != std::string::npos && kept.find("dinner") != std::string::npos);
            CHECK(kept.find("elephant") == std::string::npos && kept.find("umbrella") == std::string::npos);
        }
        const Sound alone = taking_turns({{&mine[user], true}}, &parts);
        CHECK(gate.run(sample[user], alone, {}, {}, &gated, &error) == voice::GateResult::kOk);
        check_kept("the user alone", alone, gated, parts);
        const Sound none = taking_turns({{&theirs[other], false}, {&more[other], false}}, &parts);
        const voice::GateResult result = gate.run(sample[user], none, {}, {}, &gated, &error);
        std::printf("  the other alone: %s\n", result == voice::GateResult::kNotFound ? "nobody found" : "NOT muted");
        CHECK(result == voice::GateResult::kNotFound);
    }
    Sound unused;
    CHECK(gate.run(Sound(5 * kRate, 0.0f), mine[0], {}, {}, &unused, &error) == voice::GateResult::kFailed);  // a silent sample

    // Lengths: the model reads 27.2 s at a time.
    const char* const kLines[] = {
        kMine,        kTheirs,
        "We should meet at the station around seven.", "My brother has bought a new bicycle for his daughter.",
        "The museum is closed on Mondays and public holidays.", "Could you turn down the music a little bit?",
        "The train was late because of heavy snow.", "I forgot my keys on the kitchen table."};
    std::vector<Sound> lines;
    for (std::size_t i = 0; i < std::size(kLines); ++i) lines.push_back(speak(kVoices[i % 2], kLines[i]));
    for (const Sound& line : lines) CHECK(!line.empty());
    if (std::any_of(lines.begin(), lines.end(), [](const Sound& line) { return line.empty(); })) return done(1);
    for (const int seconds : {5, 15, 60, 120}) {
        std::vector<Part> parts;
        Sound gated;
        std::vector<std::pair<const Sound*, bool>> turns;
        std::size_t length = 0;
        while (length < static_cast<std::size_t>(seconds) * kRate) {
            const std::size_t turn = turns.size();
            turns.emplace_back(&lines[turn % lines.size()], turn % 2 == 0);
            length += turns.back().first->size() + kRate * 6 / 10;
        }
        const Sound recording = taking_turns(turns, &parts);
        start = Clock::now();
        CHECK(gate.run(sample[0], recording, {}, {}, &gated, &error) == voice::GateResult::kOk);
        const double took = ms_since(start);
        std::printf("%.1f s of recording in %.0f ms, %.0f MB more than at the start\n",
                    static_cast<double>(recording.size()) / kRate, took, footprint_mb() - before);
        check_kept("long", recording, gated, parts);
        if (seconds == 120) {
            std::atomic<bool> cancelled{false};
            std::thread canceller([&] {
                std::this_thread::sleep_for(std::chrono::milliseconds(100));
                cancelled = true;
                gate.interrupt();
            });
            start = Clock::now();
            CHECK(gate.run(sample[0], recording, {}, [&] { return cancelled.load(); }, &gated, &error) ==
                  voice::GateResult::kCancelled);
            std::printf("cancelled after %.0f ms\n", ms_since(start));
            canceller.join();
        }
    }
    gate.unload();
    std::printf("unloaded: %.0f MB more than at the start\n", footprint_mb() - before);
    if (recognizer.loaded()) voice::remote::shutdown();

    const int failures = test_support::failures().load();
    if (failures) std::printf("%d checks failed\n", failures);
    else std::printf("all checks passed\n");
    return done(failures ? 1 : 0);
}
