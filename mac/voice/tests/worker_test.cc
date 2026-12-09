// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The real zhiyi-asr-worker without any model: it opens the ONNX Runtime beside it as in the
// application, reports files it cannot use, and says so when it has no runtime. The recognition
// itself is clip_regression_test.cc.

#include <cxxime/qwen_asr.h>
#include <cxxime/voice_recognizer.h>

#include <sys/stat.h>
#include <sys/wait.h>

#include <cstdio>
#include <string>

#include <zhiyi/unicode.h>

#include "test_support.h"
#include "watchdog.h"
#include "zy_voice_remote.h"

namespace {

namespace voice = cxxime::voice;
namespace remote = cxxime::voice::remote;

bool has(const std::string& text, const std::string& part) { return text.find(part) != std::string::npos; }

int run(const std::string& command) {
    const int status = std::system((command + " >/dev/null 2>&1").c_str());
    return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}

void use(const std::string& worker) {
    remote::reset_for_test();
    remote::Options options;
    options.worker_path = worker;
    remote::set_options(options);
}

}  // namespace

int main() {
    test_support::start_watchdog(120, "worker_test");
    const std::string temp = test_support::make_temp_dir("zhiyi-voice-worker");
    const std::string worker = ZHIYI_ASR_WORKER;

    CHECK(run("'" + worker + "' --selftest") == 0);
    CHECK(run("'" + worker + "' --nonsense") == 64);
    CHECK(run("'" + worker + "' </dev/null") == 0);

    const std::wstring missing = zhiyi::platform::utf8_to_wide(temp + "/没有.onnx");
    std::string error;
    use(worker);
    {
        voice::SpeechRecognizer sense;
        CHECK(!sense.load(missing, missing, -1, 2, &error));
        CHECK(error == "cannot read tokens.txt");
        const std::string tokens = temp + "/tokens.txt";
        FILE* f = std::fopen(tokens.c_str(), "wb");
        CHECK(f);
        if (f) {
            std::fputs("a 1\n", f);
            std::fclose(f);
        }
        const std::wstring wide_tokens = zhiyi::platform::utf8_to_wide(tokens);
        CHECK(!sense.load(missing, wide_tokens, -1, 2, &error));
        CHECK(has(error, "onnxruntime: "));  // ONNX Runtime was opened and refused the file
        // No graphics card on macOS: the voice service then loads for the CPU.
        CHECK(!sense.load(missing, wide_tokens, 0, 2, &error));
        CHECK(error == "no graphics card support on this system");
        voice::QwenRecognizer qwen;
        CHECK(!qwen.load({missing, missing, missing, missing, missing}, 2, &error));
        CHECK(error == "cannot read the tokens");
        CHECK(!qwen.loaded() && !sense.loaded());
    }

    // The same program with no runtime beside it.
    const std::string alone = temp + "/zhiyi-asr-worker";
    CHECK(run("/bin/cp '" + worker + "' '" + alone + "'") == 0);
    CHECK(run("'" + alone + "' --selftest") == 1);
    use(alone);
    {
        voice::SpeechRecognizer sense;
        CHECK(!sense.load(missing, missing, -1, 2, &error));
        CHECK(has(error, "onnxruntime") && has(error, "not found"));
    }
    // The only run path of the product is the application's own.
    CHECK(run("test \"$(/usr/bin/otool -l '" + worker +
              "' | /usr/bin/awk '/LC_RPATH/{getline;getline;print $2}')\" = '@executable_path/../Frameworks'") == 0);

    test_support::remove_tree(temp);
    const int failures = test_support::failures().load();
    std::printf("worker_test: %d failure(s)\n", failures);
    return failures ? 1 : 0;
}
