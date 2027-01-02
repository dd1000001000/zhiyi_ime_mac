// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Offline translation for the learning mode (docs/learning-mode.md): candidates on the page
// the language pack has no translation for are translated by the downloaded model in the
// background (machine_translation.h). The page shows at once; the translations are added when
// they arrive (the callback updates the candidate window) and remembered for the next pages.
// Only the latest page is translated; the model is loaded on the first request and unloaded
// after learning.translator_idle_seconds without one, so nothing is loaded while the
// translations or this option are off. A model updated in Settings is loaded on the next page
// that needs translating, and the old model's translations are forgotten.
//
// macOS: stop() and unload() end the model server at once, also while it is loading or does not
// answer. Of a page answered only in part, the candidates without an answer are not remembered,
// so they are asked again. A server that answers nothing of a page is asked a trial word: with an
// answer it stays, and a candidate that was alone on that page is not asked again for a while;
// without one (or with the server gone) it is ended and nothing of the page is remembered. The
// next page starts it again; when pages are lost one after another (it hangs or crashes every
// time), the device is not tried for a while, as after a failed start.
//
// F3 phase 1: a translate plugin chosen in Settings (plugins.translate) replaces the model (never both,
// no fallback): the page goes to the plugin host (plugin_host.h) after it has been the same for 150 ms,
// a newer page abandons the one with the plugin, the model's server is stopped at once. What a plugin
// answered is kept apart from the model's (the plugin's id and the host's epoch: a reload forgets it); a
// failed page is not kept (asked again next time) and a plugin's "no translation" only for 10 minutes.
//
// Issue #125, learning.translator_only: every word is asked, and the page comes with the language pack's
// translations of its words, for those left without an answer. While the model is not running the page is left
// to the pack at once (leave_to_pack) and the model loaded for the next ones.
#ifndef CXXIME_SERVER_MACHINE_TRANSLATOR_H_
#define CXXIME_SERVER_MACHINE_TRANSLATOR_H_

#include <condition_variable>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <unordered_map>
#include <utility>
#include <vector>

#include <cxxime/machine_translation.h>

namespace cxxime::plugin {
class Host;
}

#ifndef _WIN32
// MachineTranslator::Shown: clang takes no default argument of a class that is still being defined.
struct TranslationShown {
    std::uint32_t session = 0;
    std::uint64_t revision = 0;
};
#endif

class MachineTranslator {
public:
    // Who translates a page: the downloaded model on a graphics card, or a translate plugin.
    struct Provider {
        std::string device;     // the model: learning.translator_device
        int idle_seconds = 60;  // the model: unloaded after this long without a page
        std::string plugin;     // not empty: this plugin (plugins.translate), never the model
        int timeout_ms = 0;     // the plugin: 0 = its manifest's translate.timeout_ms
        bool profile = false;   // the model's or the plugin's time counts for the Profile page (issue #78; not a private box's)
    };

    // The candidates a page is asked for: the session and its candidate revision. The same words after another
    // text are another page, with other translations.
#ifdef _WIN32
    struct Shown {
        std::uint32_t session = 0;
        std::uint64_t revision = 0;
    };
#else
    using Shown = TranslationShown;
#endif

    // text -> translation, for the candidates of the page `shown`: just translated, or meanwhile for an earlier page.
    using Glosses = std::vector<std::pair<std::string, std::string>>;
    using Callback = std::function<void(const Glosses&, const Shown& shown)>;

    static MachineTranslator& instance();

    void set_callback(Callback callback);
    // The plugins (F3), set by the server before the first page; nullptr = none (pages for a plugin are
    // then not translated).
    void set_plugin_host(cxxime::plugin::Host* host);

    // The translation remembered for (target, context, text) as the candidate window shows it,
    // with `labels` of its parts of speech (cxxime::mt::labelled_translation); false when it was
    // never asked. The context (the text before the caret) picks the meaning and the part of
    // speech.
    // `plugin`: the translate plugin chosen, empty = the model (a provider's answers only count for it).
    // An empty translation: asked, and there is none.
    bool cached(const std::string& target, const std::string& context, const std::string& text,
                const cxxime::mt::PosLabels& labels, const std::string& plugin, std::string* translation);

    // Translates these candidates (the current page) with `provider`; replaces a page still waiting.
    // The callback gets them with `labels`. `packs` (learning.translator_only): the language pack's
    // translations of the items, which the callback gets for those without an answer, also when the page
    // fails; the failed ones are then not asked again for a while.
    void request(std::vector<cxxime::mt::Item> items, std::string context, Provider provider,
                 cxxime::mt::PosLabels labels, std::optional<Glosses> packs = std::nullopt, Shown shown = {});

    // Whether `provider` can answer now: the model runs on its device, or the plugin is usable.
    bool ready(const Provider& provider);
    // learning.translator_only, `provider` not ready: this page keeps the language pack's translations
    // (cached() says there is none until the next forget_expired()), and the model is loaded.
    void leave_to_pack(const std::vector<cxxime::mt::Item>& items, const std::string& context, Provider provider);
    // Before a new page's translations are looked up: what is to be asked again by now is forgotten. Not for a
    // page on display, which keeps what it shows (Ctrl+number types it).
    void forget_expired();

    void stop();  // at server exit

#ifdef _WIN32
private:
    MachineTranslator() = default;
    ~MachineTranslator();
#else
    // Ends the model server and forgets a page still waiting, the back-off and the translations;
    // unlike stop(), the next request() starts again. For the engine being stopped and started in one process (the
    // data folder is moved). Call from the same thread as stop().
    void unload();

    // Tests: a translator of their own, with their own program, folder and times. The input
    // method uses instance().
    explicit MachineTranslator(const cxxime::mt::Runtime& runtime) : runtime_(runtime) {}
    ~MachineTranslator();

private:
    MachineTranslator() = default;
    void end_thread(bool for_good);
#endif
    void run();

    struct Page {
        std::vector<cxxime::mt::Item> items;
        std::string context;
        Provider provider;
        std::string key;  // provider_key() when it was asked
        cxxime::mt::PosLabels labels;
        std::optional<Glosses> packs;  // learning.translator_only
        Shown shown;
        Glosses known;                 // of its words, translated since it was asked
        bool load_only = false;        // no items: the model is to be loaded (leave_to_pack)
    };
    // A remembered translation: the model's one, or a plugin's senses (none = it has none; a plugin's
    // "none" expires).
    struct Cached {
        std::vector<cxxime::mt::Translation> senses;
        long long expires_ms = 0;  // 0 = never
    };
    // "" for the model; "plugin:<id>:<epoch>" for a plugin. Under mutex_.
    std::string provider_key(const std::string& plugin) const;
    // Under mutex_: answers count for `key` from now on; another provider's are forgotten.
    void use_provider(const std::string& key);
    // Under mutex_: nothing for this word until `expires_ms` (0 = never expires).
    void remember(const cxxime::mt::Item& item, const std::string& context,
                  std::vector<cxxime::mt::Translation> senses, long long expires_ms);
    // F3: the page with the plugin; returns when it is answered, abandoned or the translator stops.
    void translate_with_plugin(Page& page);
    // Under mutex_: what the page shows for `item`, whose answer is `senses`; "" for nothing.
    static std::string shown_gloss(const Page& page, const cxxime::mt::Item& item,
                                   const std::vector<cxxime::mt::Translation>& senses);
    // The page got no answer: with learning.translator_only it shows the language pack's translations.
    void give_up(const Page& page);
    // How long the model is left alone after it failed.
    long long retry_after_failure_ms() const;
#ifndef _WIN32
    // Under mutex_: takes the page that came while the model failed on failed_device_, which must not try it
    // again at once; an empty page without one.
    Page take_failed_page();
#endif

    std::mutex mutex_;
    std::condition_variable wake_;
    std::thread thread_;
    bool stopping_ = false;
    bool have_page_ = false;
    Page page_;
    Callback callback_;
    std::unordered_map<std::string, Cached> cache_;  // target \x1F context \x1F text
    std::string cache_provider_;  // provider_key() of what cache_ holds
    long long next_expiry_ms_ = 0;  // the first of cache_ to expire, 0 = none does
    std::string ready_device_;    // where the model runs now, "" = it does not
    cxxime::plugin::Host* plugin_host_ = nullptr;
    cxxime::mt::Path model_;  // run() only: the .gguf the cached translations came from
    std::string failed_device_;  // the model could not start there; not tried again for a while
    long long failed_at_ms_ = 0;
#ifndef _WIN32
    cxxime::mt::Runtime runtime_;
    cxxime::mt::LlamaServer* active_ = nullptr;  // run()'s server, to cancel it
    bool shut_down_ = false;                     // stop() was called
#endif
};

#endif  // CXXIME_SERVER_MACHINE_TRANSLATOR_H_
