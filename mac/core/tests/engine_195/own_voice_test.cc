// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// "Only my own voice" (cxxime/own_voice.h) without its model: who the user is among the speakers, what is
// muted, and the voice sample's file, which is written and deleted through macOS's own calls. A model that is
// not there is an error, not a crash.

#include <sys/stat.h>

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <string>
#include <vector>

#include <cxxime/data_path.h>
#include <cxxime/own_voice.h>

#include "test_support.h"

namespace voice = cxxime::voice;

namespace {

constexpr int kRate = 16000;

std::vector<float> tone(double seconds) {
    std::vector<float> sound(static_cast<std::size_t>(seconds * kRate));
    for (std::size_t i = 0; i < sound.size(); ++i) sound[i] = 0.5f * static_cast<float>(std::sin(i * 0.05));
    return sound;
}

void test_speaker() {
    std::vector<float> rows(20 * voice::kGateSpeakers, 0.0f);
    for (int i = 0; i < 20; ++i) rows[i * voice::kGateSpeakers + 3] = 0.9f;
    for (int i = 10; i < 20; ++i) rows[i * voice::kGateSpeakers + 1] = 1.0f;
    CHECK(voice::own_voice_speaker(rows, 10, 0.5f) == 3);
    CHECK(voice::own_voice_speaker(rows, 10, 0.95f) == -1);
    CHECK(voice::own_voice_speaker({}, 10, 0.5f) == -1);
}

void test_muted() {
    const std::vector<float> recording(kRate, 0.25f);  // 1 s
    std::vector<float> user(100, 0.0f), gated;
    CHECK(!voice::apply_own_voice(user, 0, recording, {}, &gated));
    for (int i = 50; i < 60; ++i) user[i] = 1.0f;  // speaks from 0.5 s to 0.6 s
    CHECK(voice::apply_own_voice(user, 0, recording, {}, &gated));
    CHECK(gated.size() == recording.size());
    CHECK(gated[kRate / 4] == 0.0f && gated[kRate * 9 / 10] == 0.0f);
    CHECK(gated[kRate * 55 / 100] == 0.25f);
    // Speech at the very start gets silence in front.
    std::vector<float> early(100, 0.0f);
    for (int i = 0; i < 10; ++i) early[i] = 1.0f;
    CHECK(voice::apply_own_voice(early, 0, recording, {}, &gated));
    CHECK(gated.size() == recording.size() + kRate * 3 / 10);
    CHECK(gated.front() == 0.0f && gated[kRate * 3 / 10 + 100] == 0.25f);
}

void test_sample_file() {
    std::vector<float> read;
    CHECK(!voice::read_own_voice_sample(&read));
    CHECK(voice::delete_own_voice_sample());  // there is none afterwards
    const std::vector<float> sample = tone(2);
    CHECK(voice::write_own_voice_sample(sample));
    CHECK(voice::read_own_voice_sample(&read));
    CHECK(read.size() == sample.size());
    for (std::size_t i = 0; i < read.size() && i < sample.size(); i += 97) CHECK(std::fabs(read[i] - sample[i]) < 1e-3);

    const std::wstring wide = voice::own_voice_sample_path();
    const std::string path(wide.begin(), wide.end());  // ASCII: TMPDIR and the file's name
    struct stat info;
    CHECK(::stat(path.c_str(), &info) == 0 && info.st_size == static_cast<off_t>(44 + sample.size() * 2));
    CHECK(path.find('\\') == std::string::npos);

    // Too short, too long: refused, and the old one stays.
    CHECK(!voice::write_own_voice_sample(tone(0.5)));
    CHECK(!voice::write_own_voice_sample(tone(31)));
    CHECK(voice::read_own_voice_sample(&read) && read.size() == sample.size());

    const std::string wav = voice::own_voice_sample_to_wav(sample);
    CHECK(voice::own_voice_sample_from_wav(wav, &read) && read.size() == sample.size());
    CHECK(!voice::own_voice_sample_from_wav(wav.substr(0, 40), &read));
    CHECK(!voice::own_voice_sample_from_wav("not a recording", &read));

    std::ofstream(path, std::ios::binary | std::ios::trunc) << "RIFF";
    CHECK(!voice::read_own_voice_sample(&read));
    CHECK(voice::delete_own_voice_sample());
    CHECK(::stat(path.c_str(), &info) != 0);
}

// Never in ~/Library/Caches, which the system may empty; in the folder the input method was given, where its
// local data is anyway.
void test_where_the_sample_is(const std::string& home) {
    const auto path = [] {
        const std::wstring wide = voice::own_voice_sample_path();
        return std::string(wide.begin(), wide.end());
    };
    CHECK(path() == home + "/Library/Application Support/ZhiyiIME/local/own-voice-sample.wav");
    CHECK(cxxime::local_data_dir().find("/Library/Caches/") != std::string::npos);  // what it is kept out of
    cxxime::set_user_data_dir(home + "/chosen/");
    CHECK(path() == home + "/chosen/local/own-voice-sample.wav");
    CHECK(path() == cxxime::local_data_path("own-voice-sample.wav"));
    CHECK(voice::write_own_voice_sample(tone(2)));
    std::vector<float> read;
    CHECK(voice::read_own_voice_sample(&read));
    CHECK(voice::delete_own_voice_sample());
    cxxime::set_user_data_dir("");
}

void test_no_model(const std::string& folder) {
    voice::OwnVoiceGate gate;
    std::string error;
    const std::string missing = folder + "/none.onnx";
    CHECK(!gate.load(std::wstring(missing.begin(), missing.end()), 1, &error));
    CHECK(!error.empty() && !gate.loaded());
    gate.interrupt();
    gate.unload();
}

}  // namespace

int main() {
    const std::string home = test_support::make_temp_dir("zhiyi-own-voice");
    setenv("ZHIYI_HOME", home.c_str(), 1);
    for (const char* name : {"ZHIYI_USER_DATA_DIR", "ZHIYI_LOCAL_DATA_DIR", "ZHIYI_LOG_DIR", "ZHIYI_RESOURCE_DIR", "ZHIYI_TEMP_DIR"}) {
        unsetenv(name);
    }
    test_speaker();
    test_muted();
    test_sample_file();
    test_where_the_sample_is(home);
    test_no_model(home);
    test_support::remove_tree(home);
    const int failures = test_support::failures().load();
    if (failures) std::printf("%d checks failed\n", failures);
    else std::printf("all checks passed\n");
    return failures ? 1 : 0;
}
