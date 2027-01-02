// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#include "voice_feature.h"

#include <utility>

#include "voice_key.h"
#include "zy_voice_sample.h"

namespace zyb {

namespace {

class Keys final : public VoiceKeys {
public:
    void configure(const cxxime::Config& config) override { reader_.configure(config); }
    void set_candidates_to_pick(bool to_pick) override { reader_.set_candidates_to_pick(to_pick); }
    bool key_down(std::uint32_t virtual_key, std::uint32_t modifiers, bool repeat,
                  std::uint64_t now_ms, const Send& send) override {
        return reader_.key_down(virtual_key, modifiers, repeat, now_ms, send);
    }
    void modifier(std::uint32_t virtual_key, bool down, std::uint32_t modifiers, bool spoiled,
                  std::uint64_t now_ms, const Send& send) override {
        reader_.modifier(virtual_key, down, modifiers, spoiled, now_ms, send);
    }
    void other_key(std::uint64_t now_ms, const Send& send) override {
        reader_.other_key(now_ms, send);
    }
    void tick(std::uint64_t now_ms, const std::function<bool(std::uint32_t)>& held,
              const Send& send) override {
        reader_.tick(now_ms, held, send);
    }
    void focus_lost(const Send& send) override { reader_.focus_lost(send); }
    bool needs_ticks() const override { return reader_.needs_ticks(); }

private:
    zhiyi::mac::VoiceKeyReader reader_;
};

class Feature final : public VoiceFeature {
public:
    Feature(std::shared_ptr<zhiyi::mac::VoiceEnvironment> environment,
            cxxime::voice::AudioSourceFactory source)
        : source_(std::move(source)), hooks_(environment),
          sample_(std::move(environment), [this] { return hooks_.active_session() != 0; }) {}
    ~Feature() override { stop(); }

    void start(SessionManager& sessions, const std::shared_ptr<const cxxime::Config>& config,
               cxxime::plugin::Host* plugins) override {
        cxxime::voice::set_audio_source_factory(source_);
        started_ = true;
        sample_.update_config(config);
        hooks_.set_plugin_host(plugins);
        hooks_.start(zhiyi::mac::voice_sessions(sessions),
                     zhiyi::mac::VoiceKeyReader::service_config(config));
    }
    void stop() override {
        if (!started_) return;
        started_ = false;
        sample_.end();
        hooks_.stop();
        cxxime::voice::set_audio_source_factory({});
    }
    void update_config(const std::shared_ptr<const cxxime::Config>& config) override {
        sample_.update_config(config);
        hooks_.update_config(zhiyi::mac::VoiceKeyReader::service_config(config));
    }

    void toggle(std::uint32_t id) override {
        sample_.drop();  // one microphone, and the voice key comes first
        hooks_.toggle(id);
    }
    void finish(std::uint32_t id) override { hooks_.finish(id); }
    void cancel(std::uint32_t id) override { hooks_.cancel(id); }
    std::uint32_t state(std::uint32_t id) override { return hooks_.state(id); }
    void focus_in(std::uint32_t id) override { hooks_.focus_in(id); }
    void focus_out(std::uint32_t id) override { hooks_.focus_out(id); }
    void session_ended(std::uint32_t id) override { hooks_.session_ended(id); }

    std::uint32_t take_status(std::uint32_t id, std::string* text, VoiceRecognizer* recognizer,
                              bool text_in_box) override {
        VoiceService::Recognizer who;
        const std::uint32_t state = hooks_.take_status(id, text, &who, text_in_box);
        if (recognizer) {
            recognizer->plugin = who.plugin;
            recognizer->id = who.id;
            recognizer->name = who.name;
            recognizer->model_ms = who.model_ms;
        }
        return state;
    }
    void set_anchor(double x, double y, double width, double height,
                    std::int32_t window_level) override {
        hooks_.set_anchor(x, y, width, height, window_level);
    }
    std::unique_ptr<VoiceKeys> make_keys() override { return std::make_unique<Keys>(); }
    std::string own_voice(const std::string& request) override { return sample_.handle(request); }
    void end_requests() override { sample_.end(); }

private:
    const cxxime::voice::AudioSourceFactory source_;
    zhiyi::mac::VoiceHooksMac hooks_;
    zhiyi::mac::VoiceSampleRecording sample_;
    bool started_ = false;
};

}  // namespace

VoiceFactory make_voice_factory(
    std::function<std::shared_ptr<zhiyi::mac::VoiceEnvironment>()> environment,
    cxxime::voice::AudioSourceFactory source) {
    return [environment = std::move(environment), source = std::move(source)]() {
        return std::make_unique<Feature>(environment(), source);
    };
}

}  // namespace zyb
