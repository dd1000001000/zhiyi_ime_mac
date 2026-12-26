// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include "machine_translator.h"

#include <chrono>

#ifdef _WIN32
#include <windows.h>
#endif

#include <cxxime/logging.h>
#include <cxxime/profile_stats.h>

#include "plugin_host.h"
#include "plugin_translation.h"

namespace {

constexpr size_t kMaxCached = 20000;
#ifdef _WIN32
constexpr long long kRetryAfterFailureMs = 5 * 60 * 1000;
#else
// Pages lost one after another (the server gone, or nothing from it, not even for a trial word)
// before the device gets the back-off of a failed start. The first loss is tried again on the next
// page; a server that keeps hanging or crashing would otherwise load the model again for every
// page.
constexpr int kLostPagesBeforeBackOff = 2;
// In the executable exactly when it has the translator (mac/package/build_app.sh TRANSLATION_MARKER).
__attribute__((used)) const char* const kTranslationMarker = "zhiyi-feature:offline-translation";
#endif
// F3 (5.1, 5.3): a page goes to a plugin once it has been the same this long (not at every key), and a
// plugin's "no translation" is believed this long (a temporary failure answered as null by mistake).
constexpr auto kPluginSettle = std::chrono::milliseconds(150);
constexpr long long kPluginNoneMs = 10 * 60 * 1000;

// F4: the context as a 64-bit hash with its length, not a copy of the text before the caret (cxxime::mt::cache_key;
// up to kMaxCached keys, and the context may now be 256 characters).
std::string cache_key(const std::string& target, const std::string& context, const std::string& text) {
    return cxxime::mt::cache_key(target, context, text);
}

long long now_ms() {
    return std::chrono::duration_cast<std::chrono::milliseconds>(
               std::chrono::steady_clock::now().time_since_epoch())
        .count();
}

}  // namespace

MachineTranslator& MachineTranslator::instance() {
    static MachineTranslator translator;
    return translator;
}

MachineTranslator::~MachineTranslator() { stop(); }

void MachineTranslator::set_callback(Callback callback) {
    std::lock_guard<std::mutex> lock(mutex_);
    callback_ = std::move(callback);
}

void MachineTranslator::set_plugin_host(cxxime::plugin::Host* host) {
    std::lock_guard<std::mutex> lock(mutex_);
    plugin_host_ = host;
}

std::string MachineTranslator::provider_key(const std::string& plugin) const {
    if (plugin.empty()) return {};
    return "plugin:" + plugin + ":" + std::to_string(plugin_host_ ? plugin_host_->epoch() : 0);
}

bool MachineTranslator::cached(const std::string& target, const std::string& context,
                               const std::string& text, const cxxime::mt::PosLabels& labels,
                               const std::string& plugin, std::string* translation) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (provider_key(plugin) != cache_provider_) return false;  // another provider's
    const auto found = cache_.find(cache_key(target, context, text));
    if (found == cache_.end()) return false;
    if (found->second.expires_ms != 0 && now_ms() >= found->second.expires_ms) {
        cache_.erase(found);  // asked again
        return false;
    }
    const std::vector<cxxime::mt::Translation>& senses = found->second.senses;
    *translation = senses.size() == 1 ? cxxime::mt::labelled_translation(senses.front(), labels)
                                      : cxxime::plugin::joined_gloss(senses, labels);
    return true;
}

void MachineTranslator::request(std::vector<cxxime::mt::Item> items, std::string context,
                                Provider provider, cxxime::mt::PosLabels labels) {
    if (items.empty() || (provider.device.empty() && provider.plugin.empty())) return;
    std::lock_guard<std::mutex> lock(mutex_);
    if (stopping_) return;
#ifdef _WIN32
    const long long retry_after_ms = kRetryAfterFailureMs;
#else
    const long long retry_after_ms = runtime_.retry_after_failure_ms;
#endif
    if (provider.plugin.empty() && provider.device == failed_device_ &&
        now_ms() - failed_at_ms_ < retry_after_ms) {
        return;
    }
    // Another provider (or a reload): what the last one answered no longer counts.
    std::string key = provider_key(provider.plugin);
    if (key != cache_provider_) {
        cache_.clear();
        cache_provider_ = key;
    }
    page_ = Page{std::move(items), std::move(context), std::move(provider), std::move(key), labels};
    have_page_ = true;
    if (!thread_.joinable()) thread_ = std::thread([this] { run(); });
    wake_.notify_one();
}

#ifdef _WIN32
void MachineTranslator::stop() {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        stopping_ = true;
    }
    wake_.notify_one();
    if (thread_.joinable()) thread_.join();
}
#else
void MachineTranslator::stop() { end_thread(true); }

void MachineTranslator::unload() { end_thread(false); }

void MachineTranslator::end_thread(bool for_good) {
    std::thread thread;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        stopping_ = true;  // request() takes nothing while the thread ends
        if (for_good) shut_down_ = true;
        // The thread may be waiting for the model to load or to answer: not joined before that
        // is cut short.
        if (active_) active_->cancel();
        thread = std::move(thread_);
    }
    wake_.notify_one();
    if (thread.joinable()) thread.join();
    std::lock_guard<std::mutex> lock(mutex_);
    have_page_ = false;
    page_ = Page();
    failed_device_.clear();
    // As a new process: the translations hold typed words, and the next start may be on another
    // data folder, with another model or none.
    cache_.clear();
    cache_provider_.clear();
    model_.clear();
    if (!shut_down_) stopping_ = false;
}
#endif

void MachineTranslator::run() {
#ifdef _WIN32
    cxxime::mt::LlamaServer server;
#else
    cxxime::mt::LlamaServer server(runtime_);
    // end_thread() cancels it through active_; cleared before the server is destroyed.
    struct Active {
        MachineTranslator& translator;
        Active(MachineTranslator& owner, cxxime::mt::LlamaServer* running) : translator(owner) {
            std::lock_guard<std::mutex> lock(translator.mutex_);
            translator.active_ = running;
        }
        ~Active() {
            std::lock_guard<std::mutex> lock(translator.mutex_);
            translator.active_ = nullptr;
        }
    } active(*this, &server);
#endif
    int idle_seconds = 60;
#ifndef _WIN32
    int lost_pages = 0;  // in a row, on lost_device
    std::string lost_device;
    // device \x1F cache key -> when: asked alone, no answer, although the server answers. Not asked
    // again for as long as the back-off, so it neither holds up other pages nor gets remembered.
    std::unordered_map<std::string, long long> unanswerable;
#endif
    for (;;) {
        Page page;
        {
            std::unique_lock<std::mutex> lock(mutex_);
            const bool woken = wake_.wait_for(lock, std::chrono::seconds(idle_seconds),
                                              [this] { return stopping_ || have_page_; });
            if (stopping_) break;
            if (!woken) {  // nothing to translate for a while: free the graphics card
#ifndef _WIN32
                // Ending the server can take seconds, and cached() and request(), called for a
                // key, must not wait for it.
                lock.unlock();
#endif
                if (server.running()) {
                    CXXIME_LOG(L"%s", L"MachineTranslator: idle, model unloaded");
                    server.stop();
                }
                continue;
            }
            page = std::move(page_);
            have_page_ = false;
            if (page.key != cache_provider_) continue;  // asked of a provider no longer used
            // Translated meanwhile (an earlier page with the same words).
            std::vector<cxxime::mt::Item> left;
            for (auto& item : page.items) {
                const std::string key = cache_key(item.target, page.context, item.text);
#ifndef _WIN32
                const auto aside = unanswerable.find(page.provider.device + '\x1F' + key);
                if (page.provider.plugin.empty() && aside != unanswerable.end() &&
                    now_ms() - aside->second < runtime_.retry_after_failure_ms) {
                    continue;
                }
#endif
                if (cache_.find(key) == cache_.end()) {
                    left.push_back(std::move(item));
                }
            }
            page.items = std::move(left);
        }
        if (page.items.empty()) continue;
        if (!page.provider.plugin.empty()) {
            // F3: a plugin replaces the model, which is not kept loaded meanwhile.
            if (server.running()) {
                CXXIME_LOG(L"%s", L"MachineTranslator: a translate plugin is chosen, model unloaded");
                server.stop();
            }
            translate_with_plugin(page);
            continue;
        }
        idle_seconds = page.provider.idle_seconds;
        // Settings > Learning may have installed another version meanwhile (an update): it
        // replaces the running model, and what the old one answered is forgotten.
        cxxime::mt::InstalledModel installed;
#ifdef _WIN32
        const bool have = cxxime::mt::find_installed(&installed);
#else
        const bool have = cxxime::mt::find_installed(runtime_, &installed);
#endif
        if (have && installed.model != model_) {
            if (server.running()) {
                CXXIME_LOG(L"%s", L"MachineTranslator: another model installed, reloading");
                server.stop();
            }
            if (!model_.empty()) {
                std::lock_guard<std::mutex> lock(mutex_);
                cache_.clear();
            }
#ifndef _WIN32
            unanswerable.clear();
#endif
            model_ = installed.model;
        }
        const std::string& device = page.provider.device;
        if (!server.running() || server.device() != device) {
            std::string error = "the model is not installed";
            const auto started = now_ms();
            if (!have || !server.start(installed, device, &error)) {
                CXXIME_LOG(L"MachineTranslator: cannot start on %S: %S", device.c_str(), error.c_str());
                std::lock_guard<std::mutex> lock(mutex_);
#ifndef _WIN32
                if (stopping_) continue;  // cut short, not a failure
#endif
                failed_device_ = device;
                failed_at_ms_ = now_ms();
#ifndef _WIN32
                // A page that came while it was starting must not try again at once.
                if (have_page_ && page_.provider.plugin.empty() && page_.provider.device == failed_device_) {
                    have_page_ = false;
                }
#endif
                continue;
            }
            CXXIME_LOG(L"MachineTranslator: model loaded on %S in %lld ms", device.c_str(),
                       now_ms() - started);
        }
        const auto asked_at = now_ms();
#ifdef _WIN32
        const std::vector<cxxime::mt::Translation> translations = server.translate(page.items, page.context);
        const bool lost = !server.running();
#else
        const std::uint64_t responses = server.responses();
        const std::vector<cxxime::mt::Translation> translations =
            server.translate(page.items, page.context, runtime_.page_timeout_ms);
        bool lost = !server.running();
        // Nothing at all came back: a hung server (or one gone and not yet seen to be), or
        // candidates it cannot answer in time. A trial word tells them apart.
        if (!lost && server.responses() == responses) {
            const std::uint64_t before = server.responses();
            server.translate({{"en", "\xE4\xBD\xA0\xE5\xA5\xBD"}}, {}, runtime_.page_timeout_ms);  // 你好
            lost = server.responses() == before || !server.running();
            // Only one asked alone is known to be the cause (the processor's shared request,
            // for one, fails for all of its candidates together).
            if (!lost && page.items.size() == 1) {
                if (unanswerable.size() > kMaxCached) unanswerable.clear();
                unanswerable[device + '\x1F' +
                             cache_key(page.items[0].target, page.context, page.items[0].text)] = now_ms();
            }
        }
#endif
        if (lost) {  // it died: nothing is remembered, started again on the next page
            server.stop();
#ifndef _WIN32
            if (device != lost_device) lost_pages = 0;
            lost_device = device;
            if (++lost_pages >= kLostPagesBeforeBackOff) {  // time after time: not for a while
                std::lock_guard<std::mutex> lock(mutex_);
                if (stopping_) continue;  // cut short, not a failure
                CXXIME_LOG(L"MachineTranslator: %d pages in a row without an answer on %S, waiting",
                           lost_pages, device.c_str());
                failed_device_ = device;
                failed_at_ms_ = now_ms();
                if (have_page_ && page_.provider.plugin.empty() && page_.provider.device == failed_device_) {
                    have_page_ = false;
                }
            }
#endif
            continue;
        }
#ifndef _WIN32
        lost_pages = 0;
#endif
        if (page.provider.profile) {  // issue #78: the model's time for this page (not its loading)
            cxxime::ProfileStats::instance().count_latency(cxxime::ProfileStats::provider_key(false, "translator"),
                                                           cxxime::ProfileStats::Scene::kTranslate,
                                                           static_cast<std::uint32_t>(now_ms() - asked_at));
        }
        std::vector<std::pair<std::string, std::string>> done;
        Callback callback;
        {
            std::lock_guard<std::mutex> lock(mutex_);
#ifndef _WIN32
            if (stopping_) continue;  // a page cut short is not remembered
#endif
            if (page.key != cache_provider_) continue;  // the provider changed meanwhile
            if (cache_.size() > kMaxCached) cache_.clear();
            for (size_t i = 0; i < page.items.size(); ++i) {
#ifndef _WIN32
                // Timed out while others were answered: asked again when a page shows it.
                if (translations[i].unanswered) continue;
#endif
                cache_[cache_key(page.items[i].target, page.context, page.items[i].text)] =
                    Cached{{translations[i]}, 0};
                if (!translations[i].text.empty()) {
                    done.emplace_back(page.items[i].text, cxxime::mt::labelled_translation(translations[i], page.labels));
                }
            }
            callback = callback_;
        }
        if (callback && !done.empty()) callback(done);
    }
    server.stop();
}

void MachineTranslator::translate_with_plugin(Page& page) {
    cxxime::plugin::Host* host = nullptr;
    {
        std::unique_lock<std::mutex> lock(mutex_);
        // Only a page that stays: a newer one (the next key) takes its place, unasked.
        if (wake_.wait_for(lock, kPluginSettle, [this] { return stopping_ || have_page_; })) return;
        host = plugin_host_;
    }
    if (!host) return;
    struct Answer {
        bool done = false;
        cxxime::plugin::TranslateResult result;
    };
    auto answer = std::make_shared<Answer>();
    cxxime::plugin::Ticket ticket = 0;
    // The answer comes on the host's thread, which holds no lock of its own then (plugin_host.h).
    const bool sent = host->translate(
        cxxime::plugin::translate_request(page.items, page.context),
        std::chrono::milliseconds(page.provider.timeout_ms),
        [this, answer](cxxime::plugin::TranslateResult result) {
            {
                std::lock_guard<std::mutex> lock(mutex_);
                answer->result = std::move(result);
                answer->done = true;
            }
            wake_.notify_all();
        },
        &ticket);
    if (!sent) return;  // not usable now: nothing kept, asked again on a later page
    {
        std::unique_lock<std::mutex> lock(mutex_);
        wake_.wait(lock, [&] { return answer->done || stopping_ || have_page_; });
        if (!answer->done) {
            // A newer page, or the end: the plugin gets "cancel" when it has the page already.
            lock.unlock();
            host->abandon(ticket);
            return;
        }
    }
    const cxxime::plugin::TranslateResult& result = answer->result;
    if (result.outcome.status != cxxime::plugin::Status::kOk) {
        // 5.3: a failure is not remembered, so the page is asked again later.
        CXXIME_LOG(L"MachineTranslator: the plugin's page ended with status %d (code %d)",
                   static_cast<int>(result.outcome.status), result.outcome.code);
        return;
    }
    const auto senses = cxxime::plugin::translation_senses(page.items, result.translations);
    std::vector<std::pair<std::string, std::string>> done;
    Callback callback;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (page.key != cache_provider_) return;  // the provider changed meanwhile
        if (cache_.size() > kMaxCached) cache_.clear();
        const long long now = now_ms();
        for (size_t i = 0; i < page.items.size(); ++i) {
            cache_[cache_key(page.items[i].target, page.context, page.items[i].text)] =
                Cached{senses[i], senses[i].empty() ? now + kPluginNoneMs : 0};
            if (!senses[i].empty()) {
                done.emplace_back(page.items[i].text, cxxime::plugin::joined_gloss(senses[i], page.labels));
            }
        }
        callback = callback_;
    }
    if (callback && !done.empty()) callback(done);
}
