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
#ifndef CXXIME_SERVER_MACHINE_TRANSLATOR_H_
#define CXXIME_SERVER_MACHINE_TRANSLATOR_H_

#include <condition_variable>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <utility>
#include <vector>

#include <cxxime/machine_translation.h>

class MachineTranslator {
public:
    // text -> translation, for the candidates just translated.
    using Callback = std::function<void(const std::vector<std::pair<std::string, std::string>>&)>;

    static MachineTranslator& instance();

    void set_callback(Callback callback);

    // The translation remembered for (target, context, text) as the candidate window shows it,
    // with `labels` of its parts of speech (cxxime::mt::labelled_translation); false when it was
    // never asked. The context (the text before the caret) picks the meaning and the part of
    // speech.
    bool cached(const std::string& target, const std::string& context, const std::string& text,
                const cxxime::mt::PosLabels& labels, std::string* translation);

    // Translates these candidates (the current page) on the graphics card `device`; replaces a
    // page still waiting. The callback gets them with `labels`.
    void request(std::vector<cxxime::mt::Item> items, std::string context, std::string device,
                 int idle_seconds, cxxime::mt::PosLabels labels);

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
        std::string device;
        int idle_seconds = 60;
        cxxime::mt::PosLabels labels;
    };

    std::mutex mutex_;
    std::condition_variable wake_;
    std::thread thread_;
    bool stopping_ = false;
    bool have_page_ = false;
    Page page_;
    Callback callback_;
    std::unordered_map<std::string, cxxime::mt::Translation> cache_;  // target \x1F context \x1F text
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
