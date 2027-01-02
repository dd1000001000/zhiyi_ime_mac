// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// 改错 (server/src/correction_service.h) with a window that only remembers what it is shown and a model the test
// answers for: the keys on macOS, every message, and what the window asks for.

#include <zhiyi/plugin.h>
#include <zhiyi/vk_codes.h>

#include <fstream>
#include <functional>
#include <iterator>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include <cxxime/config.h>
#include <cxxime/utf8_path.h>

#include "correction_panel_text.h"
#include "correction_service.h"
#include "support.h"

// In place of platform/macos/plugin.cc: a plugin counts as chosen in this program, which is not signed as the input
// method is. None is started.
namespace zhiyi {
namespace platform {
bool is_plugin_process(int) { return false; }
std::string plugin_guard_path() { return {}; }
PluginBarrier plugin_barrier() { return PluginBarrier::kNone; }
const char* plugin_barrier_name(PluginBarrier) { return ""; }
}  // namespace platform
}  // namespace zhiyi

namespace {

using cxxime::CorrectionAnswer;
using cxxime::CorrectionRead;
using cxxime::CorrectionWrite;
using uni_functions::written;
namespace uni = cxxime::uni;
using cxxime::PopupHit;
using cxxime::PopupTarget;
using Notice = CorrectionState::Notice;

struct FakeUi : CorrectionUi {
    std::mutex mutex;
    Clicked clicked;
    CorrectionState view;
    bool visible = false;
    int opened = 0;
    std::uint32_t session = 0;
    std::wstring copied;
    cxxime::CorrectionStart place;

    void start(Clicked given) override { clicked = std::move(given); }
    void stop() override {}
    void update_config(const std::shared_ptr<const cxxime::Config>&) override {}
    void open(std::uint32_t id, const cxxime::CorrectionStart& where) override {
        ++opened;
        session = id;
        place = where;
    }
    void show(const CorrectionState& given) override {
        std::lock_guard<std::mutex> lock(mutex);
        view = given;
        visible = true;
    }
    void hide() override { visible = false; }
    void copy(const std::wstring& text) override { copied = text; }
    void click(PopupTarget target, std::uint32_t item = 0) { clicked(session, PopupHit{target, item}); }
};

struct Request {
    uni::Prompt prompt;
    std::function<void(uni::Written)> done;
    bool cancelled = false, answered = false;
};

const std::string kWrong = "我们以经完成登录页的开发，下周在测试支付。";
const std::string kRight = "我们已经完成登录页的开发，下周再测试支付。";

struct Desk {
    std::map<UniQueue::Ticket, Request> requests;
    bool usable = true, loaded = true, may_use_model = true;
    int applied = 0;
    // The user's own model.
    bool own_loaded = true, own_refuses = false;
    std::string trouble;
    std::vector<uni::Prompt> own_prompts;
    std::shared_ptr<cxxime::Config> config = std::make_shared<cxxime::Config>();
    FakeUi* ui = nullptr;
    std::unique_ptr<CorrectionService> service;

    explicit Desk(const std::string& own = "") {
        config->plugins.enable = !own.empty();
        config->plugins.correct = own;
        config->uni.enable = config->uni.correct.enable = true;
        config->uni.device = "cpu";
        CorrectionModel model;
        model.usable = [this](const cxxime::Config&, UniQueue::Options*) { return usable; };
        model.loaded = [this] { return loaded; };
        model.write = [this](const UniQueue::Options&, uni::Prompt prompt, int, int, std::function<void(uni::Written)> done) {
            const UniQueue::Ticket ticket = requests.size() + 1;
            requests[ticket] = {std::move(prompt), std::move(done)};
            return ticket;
        };
        model.own_ready = [this](const cxxime::Config&) { return own_loaded; };
        model.own_trouble = [this](const cxxime::Config&) { return trouble; };
        model.write_own = [this](const cxxime::Config&, const uni::Prompt& prompt, std::function<void(uni::Written)> done) {
            own_prompts.push_back(prompt);
            if (own_refuses) return UniQueue::Ticket(0);
            const UniQueue::Ticket ticket = requests.size() + 1;
            requests[ticket] = {prompt, std::move(done)};
            return ticket;
        };
        model.cancel = [this](UniQueue::Ticket ticket) { requests.at(ticket).cancelled = true; };
        auto window = std::make_unique<FakeUi>();
        ui = window.get();
        service = std::make_unique<CorrectionService>(std::move(window), std::move(model));
        CorrectionService::Sessions sessions;
        sessions.describe = [this](std::uint32_t id, bool* may, bool* traditional, std::string* after) {
            *may = may_use_model;
            *traditional = false;
            after->clear();
            return id != 99;
        };
        sessions.user_word = [](const std::string&) { return false; };
        sessions.apply = [this](std::uint32_t) { ++applied; };
        service->start(std::move(sessions), config);
    }
    ~Desk() { service->stop(); }

    void begin(const std::string& text, CorrectionRead read = CorrectionRead::kText) {
        cxxime::CorrectionStart start;
        start.read = read;
        start.text = text;
        service->begin(1, start);
        service->wait_until_asked_for_testing();
    }
    int waiting() const {
        int count = 0;
        for (const auto& [ticket, request] : requests) count += !request.answered && !request.cancelled;
        return count;
    }
    // The same answer to 整理 and 改错, piece after piece.
    void answer(const std::string& text, uni::Status status = uni::Status::kOk) {
        const UniQueue::Ticket last = requests.size();  // an answer may bring the requests of the next piece
        for (UniQueue::Ticket ticket = 1; ticket <= last; ++ticket) {
            Request& request = requests.at(ticket);
            if (request.answered || request.cancelled) continue;
            request.answered = true;
            const std::function<void(uni::Written)> done = request.done;
            done(written(text, status));
        }
    }
    void open(const std::string& wrong = kWrong, const std::string& right = kRight) {
        begin(wrong);
        answer(right);
    }
    CorrectionAnswer key(std::uint32_t code) { return service->key(1, code); }
    std::vector<cxxime::TextEdit> edits() {
        std::vector<cxxime::TextEdit> out;
        CHECK(cxxime::decode_text_edits(service->edits(1), &out));
        return out;
    }
};

const std::uint32_t kPanelKeys[] = {'0', '1', '2', '5', '9', VK_LEFT, VK_RIGHT, VK_SPACE};

void test_from_the_text_to_the_edits() {
    Desk desk;
    desk.begin(kWrong);
    CHECK(desk.ui->visible && desk.ui->view.notice == Notice::kWorking && desk.waiting() == 2);
    desk.answer(kRight);
    CHECK(desk.ui->view.notice == Notice::kNone && desk.ui->view.can_apply && desk.ui->view.changes.size() == 2);
    CHECK(desk.key('2') == CorrectionAnswer::kEaten);
    CHECK(!desk.ui->view.changes[1].on);
    CHECK(desk.key(VK_RETURN) == CorrectionAnswer::kTake);
    const auto edits = desk.edits();
    CHECK(edits.size() == 1 && edits[0].start == 2 && edits[0].length == 1 && edits[0].text == "已");
    desk.service->written(1, CorrectionWrite::kDone);
    CHECK(!desk.ui->visible);
    CHECK(desk.key(VK_RETURN) == CorrectionAnswer::kNone);  // the application's again
}

// The keys of the window never reach the application while the text is looked at, nor a number no change has: they
// would replace what is selected there.
void test_keys_stay_in_the_window() {
    Desk desk;
    desk.begin(kWrong);
    for (const std::uint32_t code : kPanelKeys) CHECK(desk.key(code) == CorrectionAnswer::kEaten);
    CHECK(desk.key(VK_RETURN) == CorrectionAnswer::kEaten);
    CHECK(desk.ui->visible && desk.waiting() == 2);  // it goes on
    desk.answer(kRight);
    CHECK(desk.ui->view.changes.size() == 2);
    CHECK(desk.key('3') == CorrectionAnswer::kEaten);
    CHECK(desk.key('9') == CorrectionAnswer::kEaten && desk.key('0') == CorrectionAnswer::kEaten);
    CHECK(desk.ui->visible && desk.ui->view.changes[0].on && desk.ui->view.changes[1].on);
    CHECK(desk.key(VK_RIGHT) == CorrectionAnswer::kEaten && desk.ui->view.current == 0);
    CHECK(desk.key(VK_SPACE) == CorrectionAnswer::kEaten && !desk.ui->view.changes[0].on);
    CHECK(desk.key(VK_ESCAPE) == CorrectionAnswer::kClosed && !desk.ui->visible);
    // A message has no numbers: the key is the application's and the message goes.
    desk.open(kWrong, kWrong);
    CHECK(desk.ui->view.notice == Notice::kNoChanges);
    CHECK(desk.key('1') == CorrectionAnswer::kNone && !desk.ui->visible);
    // Esc while it works lets the model go.
    desk.begin(kWrong);
    CHECK(desk.key(VK_ESCAPE) == CorrectionAnswer::kClosed && desk.waiting() == 0);
}

void test_the_application_refuses() {
    Desk desk;
    desk.open();
    CHECK(desk.key(VK_RETURN) == CorrectionAnswer::kTake);
    desk.service->written(1, CorrectionWrite::kFailed);
    CHECK(desk.ui->visible && desk.ui->view.notice == Notice::kNotWritten);
    CHECK(desk.ui->view.can_copy && !desk.ui->view.can_apply && !desk.ui->view.text.empty());
    CHECK(desk.edits().empty());
    CHECK(desk.key(VK_ESCAPE) == CorrectionAnswer::kClosed);
    // Another text there now is said in other words.
    desk.open();
    desk.service->written(1, CorrectionWrite::kChanged);
    CHECK(desk.ui->view.notice == Notice::kLost && desk.ui->view.can_copy);
    desk.ui->click(PopupTarget::kCopy);
    CHECK(desk.ui->copied == cxxime::utf8_to_wide_path(kRight) && !desk.ui->visible);
}

void test_a_message_alone() {
    Desk desk;
    cxxime::CorrectionStart busy;
    busy.read = CorrectionRead::kBusy;
    busy.left = 10;
    busy.top = 20;
    busy.right = 30;
    busy.bottom = 40;
    desk.service->begin(1, busy);
    CHECK(desk.ui->visible && desk.ui->view.notice == Notice::kBusy && desk.ui->view.text.empty());
    CHECK(desk.ui->place.left == 10 && desk.ui->place.bottom == 40);
    CHECK(desk.requests.empty());
    CHECK(desk.key('1') == CorrectionAnswer::kNone && !desk.ui->visible);  // typing goes on
    // It takes the place of an open text, whose requests end; a late answer changes nothing.
    desk.begin(kWrong);
    const std::function<void(uni::Written)> late = desk.requests.at(1).done;
    desk.service->begin(1, busy);
    CHECK(desk.waiting() == 0);
    late(written(kRight));
    CHECK(desk.ui->view.notice == Notice::kBusy && desk.edits().empty());
    CHECK(desk.service->close(1) && !desk.ui->visible);
}

void test_other_messages() {
    Desk desk;
    for (const auto& [read, notice] : {std::pair{CorrectionRead::kPrivate, Notice::kPrivate},
                                       {CorrectionRead::kUnreadable, Notice::kUnreadable},
                                       {CorrectionRead::kTooLong, Notice::kTooLong},
                                       {CorrectionRead::kNothing, Notice::kNothing}}) {
        desk.begin("", read);
        CHECK(desk.ui->visible && desk.ui->view.notice == notice);
    }
    desk.may_use_model = false;
    desk.begin(kWrong);
    CHECK(desk.ui->view.notice == Notice::kPrivate && desk.waiting() == 0);
    desk.may_use_model = true;
    desk.usable = false;
    desk.begin(kWrong);
    CHECK(desk.ui->view.notice == Notice::kNoModel);
    desk.usable = true;
    desk.loaded = false;
    desk.begin(kWrong);
    CHECK(desk.ui->view.notice == Notice::kLoading);
    desk.answer("", uni::Status::kUnavailable);
    CHECK(desk.ui->view.notice == Notice::kUnavailable);
    desk.loaded = true;
    desk.begin(kWrong);
    desk.answer("", uni::Status::kTimeout);
    CHECK(desk.ui->view.notice == Notice::kFailed);
}

// Places in the window's text and in the edits are characters, an emoji one of them.
void test_emoji() {
    Desk desk;
    desk.open("😀我门👍到了。\r\n他以经走了🎉。", "😀我们👍到了。");
    desk.answer("他已经走了🎉。");
    const auto& changes = desk.ui->view.changes;
    CHECK(changes.size() == 2);
    if (changes.size() != 2) return;
    CHECK(changes[0].start == 2 && changes[0].length == 1 && changes[0].text == L"们");
    CHECK(changes[1].start == 10 && changes[1].length == 1 && changes[1].text == L"已");
    const auto edits = desk.edits();
    CHECK(edits.size() == 2 && edits[1].start == 10 && edits[1].text == "已");
    CHECK(corrected_text(desk.ui->view) == L"😀我们👍到了。\r\n他已经走了🎉。");
}

void test_the_mouse() {
    Desk desk;
    desk.open();
    desk.ui->click(PopupTarget::kChange, 0);
    CHECK(!desk.ui->view.changes[0].on);
    desk.ui->click(PopupTarget::kChange, 7);  // none there
    desk.ui->click(PopupTarget::kApply);
    CHECK(desk.applied == 1);
    // A click that belongs to a window of another session is not for this one.
    desk.ui->clicked(2, PopupHit{PopupTarget::kClosed, 0});
    CHECK(desk.ui->visible);
    desk.ui->click(PopupTarget::kClosed);
    CHECK(desk.key(VK_RETURN) == CorrectionAnswer::kNone);
}

// The user's own model is asked once for a piece, and its answer is shown as it is.
void test_own_model() {
    Desk desk("p");
    desk.usable = false;  // the downloaded one is not looked at
    const std::string right = "全部重写了一遍，和原来的一点也不像。";
    desk.begin(kWrong);
    CHECK(desk.waiting() == 1 && desk.own_prompts.size() == 1 && desk.own_prompts[0].input == kWrong);
    CHECK(desk.own_prompts[0].tag == uni::kTagCorrectHans);
    desk.answer(right);
    CHECK(desk.ui->view.notice == Notice::kNone && desk.ui->view.can_apply && corrected_text(desk.ui->view) == cxxime::utf8_to_wide_path(right));
    // Nothing to change comes as the piece itself.
    desk.open(kWrong, kWrong);
    CHECK(desk.ui->view.notice == Notice::kNoChanges && desk.ui->view.trouble.empty());
    // Closed: the question ends.
    desk.begin(kWrong);
    CHECK(desk.key(VK_ESCAPE) == CorrectionAnswer::kClosed && desk.waiting() == 0);
}

// It is not there, or fails: the window says why, and the downloaded model is not asked instead.
void test_own_model_in_trouble() {
    Desk desk("p");
    desk.trouble = "⚠ p：密钥不对";
    desk.begin(kWrong);
    desk.answer("", uni::Status::kFailed);
    CHECK(desk.ui->view.notice == Notice::kFailed && desk.ui->view.trouble == L"⚠ p：密钥不对");
    desk.own_refuses = true;
    desk.begin(kWrong);
    CHECK(desk.ui->view.notice == Notice::kUnavailable && desk.ui->view.trouble == L"⚠ p：密钥不对" && desk.waiting() == 0);
    // Only the user's own model has such a line.
    Desk builtin;
    builtin.trouble = desk.trouble;
    builtin.begin(kWrong);
    builtin.answer("", uni::Status::kTimeout);
    CHECK(builtin.ui->view.notice == Notice::kFailed && builtin.ui->view.trouble.empty());
}

// The plugin was still starting when the time was over: that is said, not what went wrong in the run before.
void test_own_model_still_starting() {
    Desk desk("p");
    desk.trouble = "⚠ p：连不上";
    desk.begin(kWrong);
    desk.answer("", uni::Status::kLoading);
    CHECK(desk.ui->view.notice == Notice::kStarting && desk.ui->view.trouble.empty() && !desk.ui->view.can_apply);
    // It has started: the next one is as always.
    desk.open(kWrong, kRight);
    CHECK(desk.ui->view.notice == Notice::kNone && desk.ui->view.can_apply);
    // A failure after that has its line again.
    desk.begin(kWrong);
    desk.answer("", uni::Status::kFailed);
    CHECK(desk.ui->view.notice == Notice::kFailed && desk.ui->view.trouble == L"⚠ p：连不上");
}

// A line break it adds is written as the text's own; as macOS writes one when the text has none.
void test_line_breaks() {
    const auto written_back = [](const std::string& text, const std::string& answer) {
        Desk desk("p");
        desk.begin(text);
        while (desk.waiting() != 0) desk.answer(answer);
        return corrected_text(desk.ui->view);
    };
    CHECK(written_back("一二三四", "一二\n三四") == L"一二\n三四");
    const std::wstring crlf = written_back("一二三四\r\n", "一二\n三四");
    CHECK(crlf == L"一二\r\n三四\r\n");
    CHECK(written_back("一二三四\n", "一二\n三四") == L"一二\n三四\n");
}

// Every message has its words in the three languages of the interface.
void test_words_and_settings() {
    cxxime::Config config;
    CHECK(config.load_json(R"({"playground": {"uni": {"correct": {"user_words": 3}}}})"));
    CHECK(config.uni.correct.user_words == 3);
    CHECK(config.load_json(R"({"playground": {"uni": {"correct": {"user_words": 99}}}})"));
    CHECK(config.uni.correct.user_words <= 10);

    // Every message has words of its own in the three languages.
    const CorrectionPanelText fallback = correction_panel_text_from("{}");
    std::map<std::string, CorrectionPanelText> texts;
    for (const char* language : {"en-US", "zh-CN", "zh-TW"}) {
        std::ifstream file(std::string(ZHIYI_SOURCE_DATA "/ui.") + language + ".json", std::ios::binary);
        CHECK(file.good());
        texts[language] = correction_panel_text_from(std::string(std::istreambuf_iterator<char>(file), {}));
    }
    for (int i = 1; i <= static_cast<int>(Notice::kNotWritten); ++i) {
        CHECK(!fallback.notices[i].empty());
        CHECK(texts["en-US"].notices[i] == fallback.notices[i]);
        CHECK(texts["zh-CN"].notices[i] != fallback.notices[i]);  // the key is there
        CHECK(texts["zh-TW"].notices[i] != fallback.notices[i]);
    }
}

}  // namespace

int main(int argc, char** argv) {
    test_support::start_watchdog(120, "correction_service_test");
    const uni_functions::Case cases[] = {
        {"from_the_text_to_the_edits", test_from_the_text_to_the_edits},
        {"keys_stay_in_the_window", test_keys_stay_in_the_window},
        {"the_application_refuses", test_the_application_refuses},
        {"a_message_alone", test_a_message_alone},
        {"other_messages", test_other_messages},
        {"emoji", test_emoji},
        {"the_mouse", test_the_mouse},
        {"own_model", test_own_model},
        {"own_model_in_trouble", test_own_model_in_trouble},
        {"own_model_still_starting", test_own_model_still_starting},
        {"line_breaks", test_line_breaks},
        {"words_and_settings", test_words_and_settings},
    };
    return uni_functions::run_cases(cases, argc, argv);
}
