// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The input method's parts of VoiceService (server/src/voice_service.h), what
// server/src/voice_builtin.cc is to the Windows server: the bar (VoiceOverlay), the microphone with
// Silero VAD (VoiceRecorder), the built-in recognizer (SenseVoice or Qwen3-ASR) and "only my own
// voice" (OwnVoiceGate). Over the recognizer proxy (zy_voice_remote.h) the recognizers run in a
// child process; the speaker model runs in this one, as the speech detector does.

#include <chrono>
#include <memory>
#include <string>
#include <utility>
#include <vector>

#include <cxxime/logging.h>
#include <cxxime/own_voice.h>
#include <cxxime/qwen_asr.h>
#include <cxxime/voice_files.h>
#include <cxxime/voice_recognizer.h>

#include "voice_overlay_mac.h"
#include "voice_recorder.h"
#include "voice_service.h"
#ifdef ZHIYI_VOICE_REMOTE
#include "zy_voice_remote.h"
#endif
#include "zy_voice_vad.h"

namespace {

using Clock = std::chrono::steady_clock;

// The model leaves memory after this long unused.
constexpr auto kModelIdle = std::chrono::minutes(10);

cxxime::voice::VoiceModel model_kind(const cxxime::Config& config) {
    return cxxime::voice::parse_voice_model(config.voice_model);
}

// The microphone and Silero VAD.
class RecorderInput : public VoiceInput {
public:
    bool load_detector(const cxxime::Config& config, std::string* error) override {
        // A voice plugin records too, also when the chosen built-in model is not the one installed.
        const std::wstring vad = zhiyi::find_voice_vad(model_kind(config));
        if (vad.empty()) {
            if (error) *error = "model not installed";
            return false;
        }
        if (detector_.loaded() && detector_model_ == vad) return true;
        if (!detector_.load(vad, error)) return false;
        detector_model_ = vad;
        return true;
    }
    void start(int max_seconds, VoiceRecorder::Listener listener) override {
        recorder_.start(&detector_, max_seconds, std::move(listener));
    }
    std::vector<float> stop(bool* heard) override { return recorder_.stop(heard); }
    std::vector<float> snapshot() override { return recorder_.snapshot(); }
    bool recording() const override { return recorder_.recording(); }
    bool heard(const std::vector<float>& samples) override {
        constexpr std::size_t kWindow = cxxime::voice::kVadWindow;
        detector_.reset();
        for (std::size_t at = 0; at + kWindow <= samples.size() && !detector_.heard(); at += kWindow) {
            detector_.accept(samples.data() + at);
        }
        return detector_.heard();
    }
    void halt() override { recorder_.halt(); }
    bool stalled() const override { return recorder_.stalled(); }
    bool has_samples() override { return recorder_.has_samples(); }

private:
    // The recorder's thread uses the detector: declared first, so destroyed after the recorder.
    cxxime::voice::SpeechDetector detector_;
    std::wstring detector_model_;
    VoiceRecorder recorder_;
};

// SenseVoice or Qwen3-ASR, on the voice worker only.
class BuiltinBackend : public VoiceBackend {
public:
    std::optional<VoiceUi::Message> refuse(const cxxime::Config& config) override {
        if (!cxxime::voice::find_installed(model_kind(config), nullptr)) return VoiceUi::Message::kNoModel;
        return std::nullopt;
    }

    void start(const VoiceSession& session) override {
        std::string error;
        if (!ensure_recognizer(*session.config, &error)) CXXIME_LOG(L"voice: model failed to load: %S", error.c_str());
    }

    bool streams(const VoiceSession& session) override {
        return session.config && model_kind(*session.config) == cxxime::voice::VoiceModel::kQwen;
    }

    bool step(const VoiceSession& session, const std::vector<float>& samples, std::string* text) override {
        std::string error;
        if (!ensure_recognizer(*session.config, &error) || !qwen_) return false;
        if (streamed_generation_ != session.generation) {
            qwen_->start(cxxime::voice::parse_language(session.language.empty() ? "auto" : session.language));
            streamed_generation_ = session.generation;
        }
        const auto start = Clock::now();
        const bool ok = qwen_->partial(samples.data(), samples.size(), text, &error);
        last_used_ = Clock::now();
        if (!ok) {
            CXXIME_LOG(L"voice: text while speaking failed: %S", error.c_str());
            return false;
        }
        CXXIME_LOG(L"voice: %.1f s so far recognized in %lld ms", samples.size() / 16000.0,
                   static_cast<long long>(
                       std::chrono::duration_cast<std::chrono::milliseconds>(last_used_ - start).count()));
        return true;
    }

    void finish(const VoiceSession& session, std::vector<float> samples, VoiceDeadline,
                std::function<void(VoiceOutcome)> done) override {
        std::string error;
        std::string text;
        const auto start = Clock::now();
        const cxxime::voice::Language spoken =
            cxxime::voice::parse_language(session.language.empty() ? "auto" : session.language);
        // Qwen after text while speaking: what those steps computed is reused.
        const bool loaded = ensure_recognizer(*session.config, &error);
        const bool streamed = loaded && qwen_ && !session.gated && streamed_generation_ == session.generation;
        const auto recognizing = Clock::now();  // issue #78: the model's time, not its loading
        VoiceOutcome outcome;
        if (!loaded ||
            !(qwen_ ? (streamed ? qwen_->finish(samples.data(), samples.size(), &text, &error)
                                : qwen_->transcribe(samples.data(), samples.size(), spoken, &text, &error))
                    : recognizer_->transcribe(samples.data(), samples.size(), spoken, session.itn, &text, &error))) {
            CXXIME_LOG(L"voice: recognition failed: %S", error.c_str());
            outcome.message = VoiceUi::Message::kFailed;
            done(std::move(outcome));
            return;
        }
        last_used_ = Clock::now();
        CXXIME_LOG(L"voice: %.1f s recognized in %lld ms", samples.size() / 16000.0,
                   static_cast<long long>(
                       std::chrono::duration_cast<std::chrono::milliseconds>(last_used_ - start).count()));
        outcome.text = std::move(text);
        outcome.model_ms = static_cast<std::uint32_t>(
            std::chrono::duration_cast<std::chrono::milliseconds>(last_used_ - recognizing).count());
        done(std::move(outcome));
    }

    void idle(Clock::time_point now) override {
        if (!(recognizer_ || qwen_) || now - last_used_ <= kModelIdle) return;
        unload();
        CXXIME_LOG(L"%s", L"voice: model unloaded (unused)");
    }

    void forget_lost_recognizer() override {
#ifdef ZHIYI_VOICE_REMOTE
        // Only refused, not ended: the process and its model are still there.
        if (cxxime::voice::remote::has_worker()) return;
        unload();
#endif
    }

private:
    void unload() {
        recognizer_.reset();
        qwen_.reset();
        recognizer_model_.clear();
    }

    // The CPU only: macOS has no graphics card support (a settings file from Windows can name one in
    // voice.device).
    bool ensure_recognizer(const cxxime::Config& config, std::string* error) {
        const cxxime::voice::VoiceModel kind = model_kind(config);
        cxxime::voice::InstalledModel installed;
        if (!cxxime::voice::find_installed(kind, &installed)) {
            if (error) *error = "model not installed";
            return false;
        }
        last_used_ = Clock::now();
        if (kind == cxxime::voice::VoiceModel::kQwen) {
            if (qwen_ && recognizer_model_ == installed.model) return true;
            unload();
            auto qwen = std::make_unique<cxxime::voice::QwenRecognizer>();
            const auto start = Clock::now();
            if (!qwen->load({installed.model, installed.decoder, installed.tokens, installed.mel, installed.config},
                            cxxime::voice::cpu_threads(), error)) {
                return false;
            }
            CXXIME_LOG(L"voice: Qwen3-ASR loaded in %lld ms",
                       static_cast<long long>(
                           std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now() - start).count()));
            qwen_ = std::move(qwen);
            recognizer_model_ = installed.model;
            streamed_generation_ = 0;
            return true;
        }
        qwen_.reset();
        if (recognizer_ && recognizer_model_ == installed.model) return true;
        recognizer_.reset();
        auto recognizer = std::make_unique<cxxime::voice::SpeechRecognizer>();
        const auto start = Clock::now();
        if (!recognizer->load(installed.model, installed.tokens, -1, cxxime::voice::cpu_threads(), error)) {
            return false;
        }
        CXXIME_LOG(L"voice: model loaded in %lld ms",
                   static_cast<long long>(
                       std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now() - start).count()));
        recognizer_ = std::move(recognizer);
        recognizer_model_ = installed.model;
        return true;
    }

    std::unique_ptr<cxxime::voice::SpeechRecognizer> recognizer_;
    std::unique_ptr<cxxime::voice::QwenRecognizer> qwen_;
    std::wstring recognizer_model_;
    Clock::time_point last_used_{};
    std::uint64_t streamed_generation_ = 0;
};

// "Only my own voice" with the downloaded speaker model.
class OwnVoice : public VoiceGate {
public:
    bool prepare(const cxxime::Config& config) override {
        cxxime::voice::InstalledOwnVoice installed;
        if (!config.voice_own_voice || !cxxime::voice::find_own_voice_model(&installed) ||
            !cxxime::voice::read_own_voice_sample(&sample_)) {
            return false;
        }
        model_ = installed.model;
        options_.threshold = static_cast<float>(config.voice_own_voice_threshold);
        options_.margin_ms = config.voice_own_voice_margin_ms;
        options_.fade_ms = config.voice_own_voice_fade_ms;
        options_.lead_ms = config.voice_own_voice_lead_ms;
        return true;
    }

    void load() override {
        last_used_ = Clock::now();
        if (gate_.loaded() && loaded_model_ == model_) return;
        std::string error;
        if (!gate_.load(model_, cxxime::voice::cpu_threads(), &error)) {
            CXXIME_LOG(L"voice: speaker model failed to load: %S", error.c_str());
            return;
        }
        loaded_model_ = model_;
    }

    cxxime::voice::GateResult run(const std::vector<float>& samples, const std::function<bool()>& cancelled,
                                  std::vector<float>* gated) override {
        std::string error;
        const auto start = Clock::now();
        const auto result = gate_.run(sample_, samples, options_, cancelled, gated, &error);
        last_used_ = Clock::now();
        if (result == cxxime::voice::GateResult::kFailed) {
            CXXIME_LOG(L"voice: only the user's voice failed, the whole recording is recognized: %S", error.c_str());
        } else {
            CXXIME_LOG(L"voice: only the user's voice of %.1f s in %lld ms", samples.size() / 16000.0,
                       static_cast<long long>(
                           std::chrono::duration_cast<std::chrono::milliseconds>(last_used_ - start).count()));
        }
        return result;
    }

    void cancel() override { gate_.interrupt(); }

    void idle(Clock::time_point now) override {
        std::vector<float>().swap(sample_);  // read again for the next recording
        if (!gate_.loaded() || now - last_used_ <= kModelIdle) return;
        gate_.unload();
        CXXIME_LOG(L"%s", L"voice: speaker model unloaded (unused)");
    }

private:
    cxxime::voice::OwnVoiceGate gate_;
    cxxime::voice::GateOptions options_;
    std::vector<float> sample_;
    std::wstring model_, loaded_model_;
    Clock::time_point last_used_{};
};

}  // namespace

VoiceService::VoiceService()
    : VoiceService(std::make_unique<VoiceOverlay>(), std::make_unique<RecorderInput>(),
                   std::make_unique<BuiltinBackend>(), std::make_unique<OwnVoice>()) {}
