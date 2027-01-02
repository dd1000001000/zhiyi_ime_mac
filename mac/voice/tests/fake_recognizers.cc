// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// SpeechRecognizer, QwenRecognizer and the functions of zy_voice_remote.h that the voice
// service uses, made up, in place of remote_recognizer.cc: the tests hold a load or a
// recognition for as long as they like.

#include <condition_variable>
#include <memory>
#include <mutex>

#include <cxxime/qwen_asr.h>
#include <cxxime/voice_recognizer.h>

#include "fake_recognizers.h"
#include "zy_voice_remote.h"

namespace fake {
namespace {

std::mutex g_mutex;
std::condition_variable g_changed;
Recognizers g_state;
bool g_shut_down = false;

bool load(const char* kind, std::string* error) {
    std::unique_lock<std::mutex> lock(g_mutex);
    g_state.log.push_back(std::string("load ") + kind);
    const bool refused = g_shut_down || g_state.aborted;
    ++g_state.loading;
    g_changed.wait(lock, [] { return !g_state.hold_load || g_shut_down || g_state.aborted; });
    --g_state.loading;
    const bool cancelled = g_shut_down || g_state.aborted;
    if (cancelled || g_state.load_fails) {
        if (cancelled && !refused) g_state.worker = false;
        if (error) *error = cancelled ? "cancelled" : "made-up load error";
        return false;
    }
    g_state.worker = true;
    return true;
}

bool run(const std::string& what, std::string* text, std::string* error) {
    std::unique_lock<std::mutex> lock(g_mutex);
    g_state.log.push_back(what);
    g_changed.wait(lock, [] { return !g_state.hold_send || g_shut_down; });
    const bool refused = g_shut_down || g_state.aborted;
    ++g_state.running;
    g_changed.wait(lock, [] { return !g_state.hold_run || g_shut_down || g_state.aborted; });
    --g_state.running;
    text->clear();
    const bool cancelled = g_shut_down || g_state.aborted;
    if (cancelled || g_state.run_fails) {
        if (cancelled && !refused) g_state.worker = false;
        if (error) *error = cancelled ? "cancelled" : "made-up recognition error";
        return false;
    }
    *text = g_state.text;
    return true;
}

// Negative samples are other people's voices (fake_own_voice.cc).
std::string transcribe_entry(const float* samples, std::size_t count) {
    std::string entry = "transcribe " + std::to_string(count);
    for (std::size_t i = 0; i < count; ++i) {
        if (samples[i] < 0) return entry + " with others";
    }
    return entry;
}

void note(const std::string& what) {
    std::lock_guard<std::mutex> lock(g_mutex);
    g_state.log.push_back(what);
}

}  // namespace

Recognizers recognizers() {
    std::lock_guard<std::mutex> lock(g_mutex);
    return g_state;
}

void change_recognizers(void (*change)(Recognizers&, void*), void* context) {
    {
        std::lock_guard<std::mutex> lock(g_mutex);
        change(g_state, context);
    }
    g_changed.notify_all();
}

void reset_recognizers() {
    std::lock_guard<std::mutex> lock(g_mutex);
    g_state = Recognizers();
    g_shut_down = false;
}

int count(const Recognizers& state, const std::string& prefix) {
    int n = 0;
    for (const std::string& entry : state.log) {
        if (entry.compare(0, prefix.size(), prefix) == 0) ++n;
    }
    return n;
}

}  // namespace fake

namespace cxxime {
namespace voice {

namespace remote {

void begin_recording() {
    std::lock_guard<std::mutex> lock(fake::g_mutex);
    fake::g_state.log.push_back("begin_recording");
    fake::g_state.aborted = false;
}

void abort_requests() {
    {
        std::lock_guard<std::mutex> lock(fake::g_mutex);
        fake::g_state.aborted = true;
    }
    fake::g_changed.notify_all();
}

void shutdown() {
    {
        std::lock_guard<std::mutex> lock(fake::g_mutex);
        fake::g_state.log.push_back("shutdown");
        fake::g_shut_down = true;
    }
    fake::g_changed.notify_all();
}

void resume() {
    std::lock_guard<std::mutex> lock(fake::g_mutex);
    fake::g_shut_down = false;
}

bool has_worker() {
    std::lock_guard<std::mutex> lock(fake::g_mutex);
    return fake::g_state.worker;
}

}  // namespace remote

struct SpeechRecognizer::Impl {};

SpeechRecognizer::SpeechRecognizer() = default;
SpeechRecognizer::~SpeechRecognizer() = default;
bool SpeechRecognizer::loaded() const { return impl_ != nullptr; }

bool SpeechRecognizer::load(const std::wstring&, const std::wstring&, int, int, std::string* error) {
    if (!fake::load("sense", error)) return false;
    impl_ = std::make_unique<Impl>();
    return true;
}

bool SpeechRecognizer::transcribe(const float* samples, std::size_t count, Language, bool, std::string* text,
                                  std::string* error) {
    return fake::run(fake::transcribe_entry(samples, count), text, error);
}

struct QwenRecognizer::Impl {};

QwenRecognizer::QwenRecognizer() = default;
QwenRecognizer::~QwenRecognizer() = default;
bool QwenRecognizer::loaded() const { return impl_ != nullptr; }

bool QwenRecognizer::load(const QwenFiles&, int, std::string* error) {
    if (!fake::load("qwen", error)) return false;
    impl_ = std::make_unique<Impl>();
    return true;
}

bool QwenRecognizer::transcribe(const float* samples, std::size_t count, Language, std::string* text,
                                std::string* error) {
    return fake::run(fake::transcribe_entry(samples, count), text, error);
}

void QwenRecognizer::start(Language) { fake::note("start"); }

bool QwenRecognizer::partial(const float*, std::size_t count, std::string* text, std::string* error) {
    return fake::run("partial " + std::to_string(count), text, error);
}

bool QwenRecognizer::finish(const float*, std::size_t count, std::string* text, std::string* error) {
    return fake::run("finish " + std::to_string(count), text, error);
}

}  // namespace voice
}  // namespace cxxime
