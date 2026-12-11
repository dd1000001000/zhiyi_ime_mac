// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Where the installed voice models are looked for on macOS (engine/src/voice_files.cc), over
// made-up files in a folder of its own (names that are not ASCII included).

#include <cxxime/voice_files.h>

#include <sys/stat.h>
#include <unistd.h>

#include <cstdio>

#include <cxxime/data_path.h>
#include <zhiyi/unicode.h>

#include "test_support.h"
#include "zy_voice_vad.h"

namespace {

namespace voice = cxxime::voice;

void write(const std::string& path, const std::string& text) {
    FILE* f = std::fopen(path.c_str(), "wb");
    CHECK(f);
    if (!f) return;
    std::fwrite(text.data(), 1, text.size(), f);
    std::fclose(f);
}

std::string utf8(const std::wstring& text) { return zhiyi::platform::wide_to_utf8(text); }

}  // namespace

int main() {
    const std::string temp = test_support::make_temp_dir("zhiyi-voice-files");
    const std::string user = temp + "/用户 资料/";
    mkdir(user.c_str(), 0700);
    cxxime::set_user_data_dir(user);
    const std::string local = cxxime::local_data_dir();
    CHECK(local == user + "local/");

    voice::InstalledModel found;
    CHECK(!voice::find_installed(voice::VoiceModel::kSenseVoice, &found));
    CHECK(!voice::find_installed(voice::VoiceModel::kQwen, nullptr));

    for (const bool qwen : {false, true}) {
        const voice::VoiceModel kind = qwen ? voice::VoiceModel::kQwen : voice::VoiceModel::kSenseVoice;
        const std::string root = local + (qwen ? "voice-qwen3-asr/" : "voice/");
        mkdir(root.c_str(), 0700);
        mkdir((root + "v7").c_str(), 0700);
        write(root + "voice.json", "{\"version\":7,\"dir\":\"v7\"}");
        const std::vector<std::string> files =
            qwen ? std::vector<std::string>{"silero_vad.onnx", "qwen3-asr-encoder.onnx", "qwen3-asr-decoder.onnx",
                                            "qwen3-asr-tokens.txt", "qwen3-asr-mel.bin", "qwen3-asr.json"}
                 : std::vector<std::string>{"silero_vad.onnx", "model.int8.onnx", "tokens.txt"};
        for (std::size_t i = 0; i < files.size(); ++i) {
            // Not found while any file is missing.
            CHECK(!voice::find_installed(kind, nullptr));
            write(root + "v7/" + files[i], "x");
        }
        CHECK(voice::find_installed(kind, &found));
        CHECK(found.kind == kind && found.version == 7);
        CHECK(utf8(found.dir) == root + "v7/");
        CHECK(utf8(found.vad) == root + "v7/silero_vad.onnx");
        CHECK(utf8(found.model) == root + "v7/" + files[1]);
        CHECK(utf8(found.tokens) == root + "v7/" + (qwen ? "qwen3-asr-tokens.txt" : "tokens.txt"));
        if (qwen) {
            CHECK(utf8(found.decoder) == root + "v7/qwen3-asr-decoder.onnx");
            CHECK(utf8(found.mel) == root + "v7/qwen3-asr-mel.bin");
            CHECK(utf8(found.config) == root + "v7/qwen3-asr.json");
        }
        // "version" is a whole number of 32 bits, or is not there (0); with anything else there is no
        // installed model. Every file is in place here, so only the record decides.
        for (const char* version : {"\"1\"", "null", "true", "{}", "[1]", "-1", "1.5", "4294967296"}) {
            write(root + "voice.json", std::string("{\"version\":") + version + ",\"dir\":\"v7\"}");
            CHECK(!voice::find_installed(kind, nullptr));
        }
        voice::InstalledModel record;
        record.version = 99;
        write(root + "voice.json", "{\"dir\":\"v7\"}");
        CHECK(voice::find_installed(kind, &record) && record.version == 0);
        write(root + "voice.json", "{\"version\":7,\"dir\":\"v7\"}");
        CHECK(voice::find_installed(kind, &record) && record.version == 7);
        // A folder in a file's place is not the file.
        const std::string tokens = utf8(found.tokens);
        CHECK(std::remove(tokens.c_str()) == 0 && mkdir(tokens.c_str(), 0700) == 0);
        CHECK(!voice::find_installed(kind, nullptr));
        // A folder name that leaves the model's own is refused.
        for (const char* state : {"{\"dir\":\"../v7\"}", "{\"dir\":\"v7/..\"}", "{\"dir\":\"\"}", "{\"dir\":7}",
                                  "{\"version\":7}", "not json"}) {
            write(root + "voice.json", state);
            CHECK(!voice::find_installed(kind, nullptr));
        }
    }

    // The speech detector of a recording: the chosen model's, else (a voice plugin) any installed
    // model's; none without a model.
    {
        const std::string sense = local + "voice/";
        const std::string qwen = local + "voice-qwen3-asr/";
        auto install = [&](const std::string& root, const std::vector<std::string>& files) {
            std::remove((root + "voice.json").c_str());
            for (const std::string& file : files) {
                rmdir((root + "v7/" + file).c_str());
                write(root + "v7/" + file, "x");
            }
        };
        install(sense, {"silero_vad.onnx", "model.int8.onnx", "tokens.txt"});
        install(qwen, {"silero_vad.onnx", "qwen3-asr-encoder.onnx", "qwen3-asr-decoder.onnx",
                       "qwen3-asr-tokens.txt", "qwen3-asr-mel.bin", "qwen3-asr.json"});
        CHECK(zhiyi::find_voice_vad(voice::VoiceModel::kSenseVoice).empty());
        CHECK(zhiyi::find_voice_vad(voice::VoiceModel::kQwen).empty());
        write(qwen + "voice.json", "{\"dir\":\"v7\"}");
        CHECK(utf8(zhiyi::find_voice_vad(voice::VoiceModel::kSenseVoice)) == qwen + "v7/silero_vad.onnx");
        write(sense + "voice.json", "{\"dir\":\"v7\"}");
        CHECK(utf8(zhiyi::find_voice_vad(voice::VoiceModel::kSenseVoice)) == sense + "v7/silero_vad.onnx");
        CHECK(utf8(zhiyi::find_voice_vad(voice::VoiceModel::kQwen)) == qwen + "v7/silero_vad.onnx");
        std::remove((qwen + "voice.json").c_str());
        CHECK(utf8(zhiyi::find_voice_vad(voice::VoiceModel::kQwen)) == sense + "v7/silero_vad.onnx");
    }

    test_support::remove_tree(temp);
    const int failures = test_support::failures().load();
    std::printf("voice_files_test: %d failure(s)\n", failures);
    return failures ? 1 : 0;
}
