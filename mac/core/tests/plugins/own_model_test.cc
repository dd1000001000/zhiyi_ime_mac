// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A plugin as the user's own 高级模型 (server/src/own_model.h) with the real host and the made-up plugin, which writes down
// every line it gets and answers as the question tells it: what each function sends and takes back, wrong answers,
// cancelling, time limits, what the user is told when it does not work, 高级联想 from two sources, and 自动记忆 with a
// plugin that takes its time to start.

#include "plugin_test_support.h"

#include <algorithm>
#include <atomic>
#include <future>
#include <map>
#include <memory>
#include <vector>

#include <cxxime/config.h>
#include <cxxime/data_path.h>
#include <cxxime/input_limits.h>

#include "memory_store.h"
#include "memory_worker.h"
#include "next_words_scored.h"
#include "own_model.h"
#include "plugin_host.h"
#include "plugin_trouble.h"

namespace {

using namespace plugin_test;
namespace plugin = cxxime::plugin;
namespace uni = cxxime::uni;
using cxxime::AdvancedFunction;
using plugin::Capability;
using plugin::Status;
using std::chrono::milliseconds;
using Clock = std::chrono::steady_clock;

const std::vector<const char*> kEverything = {"next", "rank", "convert", "correct", "remember"};

struct Desk {
    World world;
    std::string record = world.temp.path + "/record";
    cxxime::Config config;
    std::unique_ptr<plugin::Host> host;
    std::unique_ptr<OwnModel> own;

    // The plugin "own" serves all five functions.
    explicit Desk(Json env = Json::object(), bool confirmed = true, const std::string& name = "own") {
        env["FAKE_RECORD"] = record;
        world.add("own", {{"protocol", 0}, {"name", name}, {"version", "1"}, {"command", {FAKE_PLUGIN}},
                          {"capabilities", kEverything}, {"env", env}});
        if (confirmed) world.confirm("own");
        config.ui_language = "zh-CN";
        config.uni.enable = true;
        config.plugins.enable = true;
        config.plugins.convert = config.plugins.correct = config.plugins.remember = "own";
        config.plugins.advanced_rank = config.plugins.advanced_next = "own";
        plugin::HostOptions options;
        options.plugins_dir = world.plugins;
        options.consent_path = world.consent;
        options.status_path = world.status;
        options.data_dir = world.data;
        options.client_version = "test";
        options.restart_backoff = {milliseconds(10), milliseconds(10), milliseconds(10)};
        options.stop_grace = milliseconds(500);
        options.zombie_grace = milliseconds(300);
        options.status_interval = milliseconds(0);
        host = std::make_unique<plugin::Host>(options);
        host->configure(config.plugins);
        own = std::make_unique<OwnModel>(*host);
    }
    ~Desk() {
        host->stop();
        own->stop();
    }
    void ready() {
        host->start(Capability::kConvert);
        CHECK(wait_until([&] { return host->ready(Capability::kConvert); }));
    }

    std::vector<Json> asked(const std::string& method) const {
        std::vector<Json> out;
        std::istringstream lines(read(record));
        for (std::string line; std::getline(lines, line);) {
            const Json message = Json::parse(line, nullptr, false);
            if (message.is_object() && message.value("method", std::string()) == method) out.push_back(message);
        }
        return out;
    }
    Json last(const std::string& method) const {
        const std::vector<Json> all = asked(method);
        CHECK(!all.empty());
        return all.back().at("params");
    }

    template <typename Result, typename Send>
    Result answer(Send send) {
        const auto came = std::make_shared<std::promise<Result>>();
        auto future = came->get_future();
        CHECK(send([came](Result result) { came->set_value(std::move(result)); }));
        CHECK(future.wait_for(std::chrono::seconds(20)) == std::future_status::ready);
        return future.get();
    }
    plugin::TextResult convert(const std::string& input, int timeout_ms = 10000) {
        plugin::ConvertRequest request;
        request.plugin = host->identity(Capability::kConvert);
        request.scheme = "pinyin";
        request.script = "hans";
        request.input = input;
        return answer<plugin::TextResult>(
            [&](auto done) { return host->convert(request, milliseconds(timeout_ms), std::move(done)); });
    }
    plugin::TextResult correct(const std::string& text) {
        plugin::CorrectRequest request;
        request.plugin = host->identity(Capability::kCorrect);
        request.script = "hans";
        request.text = text;
        return answer<plugin::TextResult>(
            [&](auto done) { return host->correct(request, milliseconds(10000), std::move(done)); });
    }
    plugin::RememberResult remember(const std::string& text, std::vector<plugin::ShownNote> notes = {}) {
        plugin::RememberRequest request;
        request.plugin = host->identity(Capability::kRemember);
        request.text = text;
        request.notes = std::move(notes);
        return answer<plugin::RememberResult>(
            [&](auto done) { return host->remember(request, milliseconds(10000), std::move(done)); });
    }
    plugin::RankResult rank(const std::string& context, Capability capability = Capability::kAdvancedRank) {
        plugin::RankRequest request;
        request.input = "nihao";
        request.context = context;
        request.candidates = {{"你好", false}, {"拟好", false}};
        request.after = "";
        return host->rank_blocking(request, capability);
    }
    uni::Written write(const uni::Prompt& prompt, bool correcting = false) {
        return answer<uni::Written>([&](auto done) {
            return (correcting ? own->correct(config, prompt, done) : own->convert(config, prompt, done)) != 0;
        });
    }
    std::string trouble(Capability capability) const {
        const auto now = host->trouble(capability);
        return now ? plugin::reason_name(now->reason) : "";
    }
};

std::string raw(const Json& result) { return "!raw:" + result.dump(); }
std::string repeated(const char* character, int count) {
    std::string out;
    for (int i = 0; i < count; ++i) out += character;
    return out;
}

// ---- The host ----

void test_what_is_sent() {
    Desk desk;
    desk.ready();
    // One process and one name for a method, however many slots it serves.
    const Json hello = desk.last("initialize");
    std::vector<std::string> named = hello.at("capabilities");
    std::sort(named.begin(), named.end());
    CHECK(named == std::vector<std::string>({"convert", "correct", "next", "rank", "remember"}));
    CHECK(hello.at("features") == Json::array({"cancel"}));

    plugin::ConvertRequest convert;
    convert.plugin = desk.host->identity(Capability::kConvert);
    CHECK(convert.plugin == "own#0");
    convert.scheme = "jyutping";
    convert.script = "hant";
    convert.input = "nei hou";
    convert.context = "前文";
    convert.after = repeated("后", 200);
    for (int i = 0; i < 12; ++i) convert.words.push_back("词" + std::to_string(i));
    const auto send = [&](const plugin::ConvertRequest& request) {
        return desk.answer<plugin::TextResult>(
            [&](auto done) { return desk.host->convert(request, milliseconds(10000), std::move(done)); });
    };
    CHECK(send(convert).text == "<nei hou>");
    Json sent = desk.last("convert");
    CHECK(sent["scheme"] == "jyutping" && sent["script"] == "hant" && sent["input"] == "nei hou");
    CHECK(sent["context"] == "前文" && sent["after"] == repeated("后", 128));
    CHECK(sent["words"].size() == 10 && !sent.contains("notes"));

    // The text before the caret is cut in blocks: one more character does not move its start.
    std::string text;
    for (int i = 100; i < 300; ++i) text += std::to_string(i);  // 600 characters
    convert.context = text;
    send(convert);
    const std::string cut = desk.last("convert")["context"];
    CHECK(cut == text.substr(600 - 384));
    convert.context += "文";
    send(convert);
    CHECK(desk.last("convert")["context"] == cut + "文");

    CHECK(desk.correct("第一行\n第二行").text == "<第一行\n第二行>");
    sent = desk.last("correct");
    CHECK(sent["text"] == "第一行\n第二行" && sent["script"] == "hans");
    desk.remember("我养了一只猫", {{"我住在杭州", false}, {"我姓陈", true}});
    sent = desk.last("remember");
    CHECK(sent["notes"].size() == 2 && sent["notes"][1]["text"] == "我姓陈" && sent["notes"][1]["locked"] == true);
    CHECK(!sent.contains("context") && !sent.contains("after"));

    // Refused: nothing to convert, too long, and a question for other settings than the host's.
    const auto refused = [&](const std::string& input, const std::string& whose) {
        plugin::ConvertRequest request = convert;
        request.input = input;
        request.plugin = whose;
        std::atomic<bool> called{false};
        const bool taken = desk.host->convert(request, milliseconds(1000), [&](plugin::TextResult) { called = true; });
        return !taken && !called;
    };
    CHECK(refused("", "own#0") && refused(repeated("a", 1025), "own#0") && refused("ni", "own#1"));
}

// 高级选词 and 高级联想 ask with the methods of 选词 and 联想, and with the text behind the caret when that was agreed to.
void test_advanced_slots() {
    Desk desk;
    desk.ready();
    CHECK(desk.rank("前文").scores.size() == 2);
    CHECK(desk.last("rank").at("after") == "");
    plugin::NextRequest next;
    next.lang = "zh";
    next.context = "你好";
    next.after = repeated("后", 130);
    const auto ask = [&](Capability capability) {
        return desk.answer<plugin::NextResult>(
            [&](auto done) { return desk.host->next(next, std::move(done), capability); });
    };
    CHECK(ask(Capability::kAdvancedNext).words.size() == 2);
    CHECK(desk.last("next").at("after") == repeated("后", 128));
    // The slot of 联想 has no plugin: the other one's is not asked for it.
    CHECK(!desk.host->next(next, [](plugin::NextResult) {}, Capability::kNext));

    // A consent from before 1.9.4: the same questions without that text.
    Json consents = Json::parse(plugin_test::read(desk.world.consent));
    consents.at("own").erase("after");
    plugin_test::write(desk.world.consent, consents.dump());
    desk.config.plugins.generation = 1;
    desk.host->configure(desk.config.plugins);
    CHECK(wait_until([&] { return desk.rank("别的").status == Status::kOk; }));
    CHECK(desk.last("rank")["context"] == "别的" && !desk.last("rank").contains("after"));
}

void test_answers_of_a_wrong_form() {
    Desk desk;
    desk.ready();
    const auto convert = [&](const Json& result) { return desk.convert(raw(result)).outcome.status; };
    CHECK(desk.convert(raw({{"text", "你好"}})).text == "你好");
    CHECK(convert(nullptr) == Status::kAbstain && convert({{"text", nullptr}}) == Status::kAbstain);
    for (const Json& bad : {Json("你好"), Json::array(), Json::object(), Json{{"text", 1}}, Json{{"text", ""}}, Json{{"text", " \t "}},
                            Json{{"text", "两\n行"}}, Json{{"text", std::string("a\0b", 3)}}}) {
        CHECK(convert(bad) == Status::kFailed);
        CHECK(desk.trouble(Capability::kConvert) == "other");
    }
    CHECK(desk.convert("!long:1025").outcome.status == Status::kFailed);
    CHECK(desk.convert("!long:1024").outcome.status == Status::kOk && desk.trouble(Capability::kConvert).empty());

    CHECK(desk.correct(raw({{"text", "一\r\n二"}})).text == "一\n二");
    CHECK(desk.correct(raw({{"text", std::string("一\x1b二")}})).outcome.status == Status::kFailed);
    CHECK(desk.correct(raw(nullptr)).outcome.status == Status::kAbstain);

    const std::vector<plugin::ShownNote> notes = {{"我住在杭州", false}, {"我姓陈", true}};
    const auto edits = [&](const Json& list) { return desk.remember(raw({{"edits", list}}), notes); };
    CHECK(desk.remember(raw(Json::object()), notes).outcome.status == Status::kFailed);
    CHECK(desk.remember(raw(nullptr), notes).outcome.status == Status::kAbstain);
    CHECK(edits(Json::array()).outcome.status == Status::kOk);
    // An edit of a wrong form is left out, the others stay.
    desk.remember("x", notes);
    const Json ids = desk.last("remember")["notes"];
    const auto kept = edits({{{"op", "add"}, {"text", "我养了一只猫"}},
                             {{"op", "add"}, {"text", "短"}},
                             {{"op", "add"}, {"text", repeated("长", 257)}},
                             {{"op", "change"}, {"id", ids[0]["id"]}, {"text", "我住在南京"}},
                             {{"op", "delete"}, {"id", ids[1]["id"]}},
                             {{"op", "delete"}, {"id", "9"}},
                             {{"op", "burn"}},
                             7});
    CHECK(kept.outcome.status == Status::kOk && kept.edits.size() == 2);
    CHECK(kept.edits[0].kind == cxxime::MemoryEdit::Kind::kAdd && kept.edits[0].text == "我养了一只猫");
    CHECK(kept.edits[1].kind == cxxime::MemoryEdit::Kind::kChange && kept.edits[1].note == 0);
}

// Cancelled: answered at once whatever the plugin does. The next question waits for the plugin's answer to the cancelled
// one; when that does not come, the plugin is started again and asked.
void test_cancel() {
    for (const bool deaf : {false, true}) {
        Desk desk(deaf ? Json{{"FAKE_DEAF", "1"}} : Json::object());
        desk.ready();
        plugin::ConvertRequest request;
        request.plugin = desk.host->identity(Capability::kConvert);
        request.scheme = "pinyin";
        request.script = "hans";
        request.input = "!hang";
        plugin::Ticket ticket = 0;
        std::atomic<int> calls{0};
        std::atomic<Status> status{Status::kOk};
        CHECK(desk.host->convert(
            request, milliseconds(deaf ? 1000 : 30000),
            [&](plugin::TextResult result) {
                status = result.outcome.status;
                ++calls;
            },
            &ticket));
        CHECK(ticket != 0 && wait_until([&] { return !desk.asked("convert").empty(); }));
        const auto from = Clock::now();
        desk.host->abandon(ticket);
        CHECK(wait_until([&] { return calls == 1; }) && status == Status::kSuperseded);
        CHECK(Clock::now() - from < milliseconds(800));
        CHECK(wait_until([&] { return !desk.asked("cancel").empty(); }));
        CHECK(desk.asked("cancel").back()["params"]["id"] == desk.asked("convert").back()["id"]);
        CHECK(desk.trouble(Capability::kConvert).empty());  // nothing is wrong with it
        desk.host->abandon(ticket);
        CHECK(desk.convert("ni hao").text == "<ni hao>" && calls == 1);
        CHECK(desk.asked("initialize").size() == (deaf ? 2 : 1));
    }
}

void test_time_limit() {
    Desk desk;
    desk.ready();
    const auto from = Clock::now();
    CHECK(desk.convert("!hang", 200).outcome.status == Status::kTimeout);
    CHECK(Clock::now() - from >= milliseconds(200) && Clock::now() - from < std::chrono::seconds(5));
    CHECK(desk.trouble(Capability::kConvert) == "timeout");
    CHECK(wait_until([&] { return !desk.asked("cancel").empty(); }));
    // The other functions of the same plugin are not in trouble for it.
    CHECK(desk.trouble(Capability::kCorrect).empty() && desk.correct("好").outcome.status == Status::kOk);
    CHECK(desk.convert("ni hao").outcome.status == Status::kOk && desk.trouble(Capability::kConvert).empty());
}

// ---- What the user is told ----

void test_reasons() {
    Desk desk;
    desk.ready();
    const std::pair<const char*, const char*> reasons[] = {
        {"-32020", "key"}, {"-32021", "connect"}, {"-32022", "model"}, {"-32023", "quota"}, {"-32603", "other"}, {"-1", "other"}};
    std::uint64_t outage = 0;
    for (const auto& [code, reason] : reasons) {
        const plugin::TextResult result = desk.convert(std::string("!error:") + code);
        CHECK(result.outcome.status == Status::kFailed && result.outcome.code == std::atoi(code));
        CHECK(desk.trouble(Capability::kConvert) == reason);
        // One outage until the plugin has answered.
        const auto now = desk.host->trouble(Capability::kConvert);
        CHECK(now->plugin == "own" && (outage == 0 || outage == now->outage));
        outage = now->outage;
    }
    CHECK(desk.convert(raw(nullptr)).outcome.status == Status::kAbstain && desk.trouble(Capability::kConvert).empty());
    desk.convert("!error:-32020");
    CHECK(desk.host->trouble(Capability::kConvert)->outage != outage);
    // Reloaded: a new start.
    desk.config.plugins.generation = 1;
    desk.host->configure(desk.config.plugins);
    CHECK(desk.host->trouble(Capability::kConvert) == std::nullopt);
    // Not confirmed by the user, or not there: it does not run.
    Desk unasked(Json::object(), false);
    unasked.host->start(Capability::kConvert);
    CHECK(wait_until([&] { return unasked.trouble(Capability::kConvert) == "stopped"; }));
    // A method the plugin has not is another thing than one that failed.
    CHECK(desk.convert("!error:-32601").outcome.cause == plugin::Cause::kNotOffered);
    CHECK(desk.trouble(Capability::kConvert) == "other");
    CHECK(wait_until([&] { return !desk.host->usable(Capability::kConvert); }));
}

void test_the_words_for_it() {
    const plugin::Trouble trouble{"我的模型", plugin::Reason::kKey, 1};
    CHECK(plugin::trouble_text(trouble, "zh-CN") == "⚠ 我的模型：密钥不对");
    CHECK(plugin::trouble_text(trouble, "en-US") == "⚠ 我的模型: wrong key");
    for (const char* language : {"zh-CN", "zh-TW", "en-US"}) {
        const std::string text = plugin::trouble_text({repeated("名", 100), plugin::Reason::kStopped, 1}, language);
        CHECK(text.size() < cxxime::kCandidateCommentCapacity && text.find("名…") != std::string::npos);
        CHECK(Json(text).dump().size() > text.size());  // whole characters: dump() throws otherwise
    }
}

// In the candidate window: 高级选词 as long as it lasts, 高级联想 once for an outage.
void test_notices() {
    Desk desk;
    desk.ready();
    desk.config.laya.rank = desk.config.laya.next_words = true;
    desk.config.uni.choice.enable = desk.config.uni.predict.enable = true;
    plugin::Notices notices(*desk.host);
    plugin::Notices::Told first, second;
    const auto text = [&](plugin::Notices::Told* told, bool jyutping = false) {
        return notices.text(desk.config, !jyutping, jyutping, told);
    };
    CHECK(text(&first).empty());
    desk.rank("!error:-32021");
    CHECK(text(&first) == "⚠ own：连不上" && text(&first) == text(&second) && text(&first, true).empty());
    desk.rank("好");
    CHECK(text(&first).empty());

    const auto next = [&](const std::string& context) {
        plugin::NextRequest request;
        request.lang = "zh";
        request.context = context;
        request.after = "";
        desk.answer<plugin::NextResult>(
            [&](auto done) { return desk.host->next(request, std::move(done), Capability::kAdvancedNext); });
    };
    next("!error:-32023");
    CHECK(text(&first) == "⚠ own：额度用完" && !text(&first).empty() && text(&second).empty());
    first.reset();
    CHECK(text(&first).empty());
    next("好");
    next("!error:-32023");
    CHECK(!text(&second).empty());
    // Switched off, it is nobody's concern.
    desk.config.uni.predict.enable = false;
    CHECK(text(&second).empty());
}

// ---- OwnModel ----

void test_own_model() {
    Desk desk;
    uni::Prompt prompt;
    prompt.tag = uni::kTagPinyin;
    prompt.input = "ni hao";
    prompt.before = "前文";
    prompt.written = "你说";
    prompt.after = "后文";
    prompt.words = {"拟好"};
    prompt.pinned = {"我姓陈"};
    prompt.recalled = {"我住在杭州"};
    // Not running yet: started, and asked then.
    const uni::Written written = desk.write(prompt);
    CHECK(written.status == uni::Status::kOk && written.ended && written.tokens.empty() && written.text == "<ni hao>");
    const Json sent = desk.last("convert");
    CHECK(sent["scheme"] == "pinyin" && sent["script"] == "hans" && sent["context"] == "前文你说" && sent["after"] == "后文");
    CHECK(sent["words"] == Json::array({"拟好"}) && sent["notes"].size() == 2);
    CHECK(desk.own->ready(desk.config, AdvancedFunction::kConvert));

    // No opinion: no sentence, but for 改错 the piece as it is.
    prompt.input = raw(nullptr);
    CHECK(desk.write(prompt).status == uni::Status::kFailed);
    prompt.tag = uni::kTagCorrectHans;
    const uni::Written same = desk.write(prompt, true);
    CHECK(same.status == uni::Status::kOk && same.text == prompt.input);
    prompt.input = "!error:-32020";
    CHECK(desk.write(prompt, true).status == uni::Status::kFailed && desk.trouble(Capability::kCorrect) == "key");

    // Cancelled once, answered once.
    prompt.tag = uni::kTagPinyin;
    prompt.input = "!hang";
    std::atomic<int> calls{0};
    std::atomic<uni::Status> status{uni::Status::kOk};
    const OwnModel::Ticket ticket = desk.own->convert(desk.config, prompt, [&](uni::Written answer) {
        status = answer.status;
        ++calls;
    });
    CHECK(ticket != 0 && OwnModel::is_own(ticket) && !OwnModel::is_own(ticket << 1 >> 1));
    desk.own->cancel(ticket);
    desk.own->cancel(ticket);
    CHECK(wait_until([&] { return calls == 1; }) && status == uni::Status::kCancelled);

    desk.config.uni.own_model.timeout_ms = 200;
    CHECK(desk.write(prompt).status == uni::Status::kTimeout);

    // The settings are new and the host does not have them yet: refused, no callback.
    cxxime::Config newer = desk.config;
    newer.plugins.generation = 5;
    CHECK(desk.own->convert(newer, prompt, [&](uni::Written) { ++calls; }) == 0);
    // Stopping answers what waits.
    desk.config.uni.own_model.timeout_ms = 30000;
    CHECK(desk.own->convert(desk.config, prompt, [&](uni::Written) { ++calls; }) != 0);
    desk.own->stop();
    CHECK(calls == 2);
    CHECK(desk.own->convert(desk.config, prompt, [&](uni::Written) { ++calls; }) == 0 && calls == 2);
}

// ---- 高级联想 from two sources ----

struct Source : cxxime::NextWordsProvider {
    std::vector<std::string> list;
    cxxime::ModelProviderInfo info(const cxxime::Config&) const override { return {}; }
    bool available(bool, const cxxime::Config&) const override { return true; }
    std::optional<std::vector<std::string>> words(const cxxime::NextWordsAsk& ask) override {
        if (ask.pool) {
            for (const std::string& word : list) ask.pool->push_back({word, 0.2});
        }
        return list;
    }
};

void test_next_words_of_two() {
    Desk desk;
    desk.ready();
    const auto config = std::make_shared<const cxxime::Config>(desk.config);
    cxxime::NextWordsAsk ask;
    ask.lang = "zh";
    ask.count = 5;
    ask.config = config.get();
    std::atomic<int> later{0};
    const auto page = [&](const std::string& context, std::vector<std::string> words, int wait_ms,
                          std::shared_ptr<NextWordsOfTwo>* kept = nullptr) {
        Source source;
        source.list = std::move(words);
        ask.context = context;
        plugin::NextRequest own;
        own.lang = "zh";
        own.context = context;
        own.after = "";
        own.plugin = desk.host->identity(Capability::kAdvancedNext);
        const auto two = std::make_shared<NextWordsOfTwo>(config, ask, [&](const std::shared_ptr<NextWordsOfTwo>&) { ++later; });
        long long ms = 0;
        two->start(*desk.host, own, &source, &ms);
        if (kept) *kept = two;
        return two->wait(Clock::now() + milliseconds(wait_ms));
    };
    const auto has = [](const std::vector<std::string>& words, const std::string& word) {
        return std::find(words.begin(), words.end(), word) != words.end();
    };
    // The made-up plugin's own two words, whatever they are.
    const std::vector<std::string> own = page("你好", {}, 10000);
    CHECK(own.size() == 2);
    const std::vector<std::string> both = page("你好", {"世界", "朋友"}, 10000);
    CHECK(both.size() == 4 && has(both, "世界") && has(both, own[0]));
    // One word alone goes behind.
    const std::vector<std::string> one = page("你好", {"世界"}, 10000);
    CHECK(one.size() == 3 && one.back() == "世界");
    // It fails, or is late: the source's own; a late answer makes the page again.
    CHECK(page("!error:-32020", {"世界", "朋友"}, 10000) == std::vector<std::string>({"世界", "朋友"}) && later == 0);
    std::shared_ptr<NextWordsOfTwo> two;
    CHECK(page("!wait:400:", {"世界", "朋友"}, 30, &two) == std::vector<std::string>({"世界", "朋友"}));
    CHECK(wait_until([&] { return later == 1; }) && two->page().size() == 4);
}

// ---- 自动记忆 ----

struct Notes {
    Desk& desk;
    UniQueue queue;
    MemoryStore store;
    MemoryWorker worker{queue, store};
    explicit Notes(Desk& around, int timeout_ms) : desk(around) {
        desk.config.uni.memory.enable = true;
        desk.config.uni.memory.model_access = "add";
        desk.config.uni.memory.auto_idle_seconds = 0;
        desk.config.uni.memory.auto_min_chars = 1;
        desk.config.uni.own_model.timeout_ms = timeout_ms;
        store.configure(desk.config);
        store.load(desk.world.temp.path + "/memory.json");
        worker.set_own_model(desk.own.get());
        worker.configure(desk.config);
    }
    ~Notes() {
        desk.host->stop();
        desk.own->stop();
        worker.stop();
        queue.stop();
        store.stop();
    }
};

void test_memory_waits_for_the_start() {
    Desk desk({{"FAKE_START_MS", "900"}});
    Notes notes(desk, 200);
    int box = 0;
    notes.worker.add(&box, "我养了一只猫");
    // The time limit passes while the plugin starts: the text is kept, and asked about when it runs.
    CHECK(wait_until([&] { return notes.store.notes().size() == 1; }));
    CHECK(notes.store.notes()[0].text == "我养了一只猫");
    CHECK(desk.asked("remember").size() == 1 && desk.asked("initialize").size() == 1);
    CHECK(notes.worker.text_for_testing().empty());
}

void test_memory_gives_up() {
    // A plugin that ends at its start is not asked for ever.
    Desk desk({{"FAKE_MODE", "exit_start"}});
    Notes notes(desk, 200);
    int box = 0;
    notes.worker.add(&box, "我养了一只猫");
    CHECK(wait_until([&] { return desk.trouble(Capability::kRemember) == "stopped"; }));
    std::this_thread::sleep_for(milliseconds(500));
    CHECK(notes.worker.text_for_testing().empty());
    CHECK(notes.store.notes().empty());
}

// Memory switched off while the plugin starts: the text is dropped, and the plugin never sees it.
void test_memory_off_during_the_start() {
    Desk desk({{"FAKE_START_MS", "900"}});
    Notes notes(desk, 200);
    int box = 0;
    notes.worker.add(&box, "我养了一只猫");
    CHECK(wait_until([&] { return !desk.asked("initialize").empty(); }));
    std::this_thread::sleep_for(milliseconds(350));  // once past the time limit
    desk.config.uni.memory.enable = false;
    notes.worker.configure(desk.config);
    CHECK(wait_until([&] { return desk.host->ready(Capability::kRemember); }));
    std::this_thread::sleep_for(milliseconds(400));
    CHECK(desk.asked("remember").empty() && notes.store.notes().empty());
    CHECK(notes.worker.text_for_testing().empty());
}

// A key while the plugin starts ends that try; the text is asked about later, and once.
void test_memory_key_during_the_start() {
    Desk desk({{"FAKE_START_MS", "900"}});
    Notes notes(desk, 200);
    int box = 0;
    notes.worker.add(&box, "我养了一只猫");
    CHECK(wait_until([&] { return !desk.asked("initialize").empty(); }));
    notes.worker.key_pressed();
    CHECK(wait_until([&] { return notes.store.notes().size() == 1; }));
    std::this_thread::sleep_for(milliseconds(300));
    CHECK(desk.asked("remember").size() == 1 && notes.store.notes().size() == 1);
}

// The built-in rules hold for its answers too (no password in a note); one that is of no use is counted.
void test_memory_checks() {
    Desk desk;
    desk.ready();
    Notes notes(desk, 10000);
    int box = 0;
    notes.worker.add(&box, "我说 " + raw({{"edits", {{{"op", "add"}, {"text", "我的密码是883201"}}}}}));
    CHECK(wait_until([&] {
        const Json status = Json::parse(desk.host->status_json());
        return status["own"].contains("unused") && status["own"]["unused"]["remember"]["count"] == 1;
    }));
    CHECK(notes.store.notes().empty());
    // Failed: dropped, not tried without end.
    notes.worker.add(&box, "我说 !error:-32021");
    CHECK(wait_until([&] { return desk.trouble(Capability::kRemember) == "connect"; }));
    std::this_thread::sleep_for(milliseconds(300));
    CHECK(desk.asked("remember").size() == 2 && notes.worker.text_for_testing().empty());
}

}  // namespace

int main(int argc, char** argv) {
    cxxime::set_data_dir(std::string(ZHIYI_UI_DIR) + "/");
    const std::pair<const char*, void (*)()> cases[] = {
        {"what_is_sent", test_what_is_sent},
        {"advanced_slots", test_advanced_slots},
        {"answers_of_a_wrong_form", test_answers_of_a_wrong_form},
        {"cancel", test_cancel},
        {"time_limit", test_time_limit},
        {"reasons", test_reasons},
        {"the_words_for_it", test_the_words_for_it},
        {"notices", test_notices},
        {"own_model", test_own_model},
        {"next_words_of_two", test_next_words_of_two},
        {"memory_waits_for_the_start", test_memory_waits_for_the_start},
        {"memory_off_during_the_start", test_memory_off_during_the_start},
        {"memory_key_during_the_start", test_memory_key_during_the_start},
        {"memory_gives_up", test_memory_gives_up},
        {"memory_checks", test_memory_checks},
    };
    for (const auto& [name, run] : cases) {
        if (argc > 1 && std::string(argv[1]) != name) continue;
        const auto from = Clock::now();
        run();
        std::printf("%s: ok (%lld ms)\n", name,
                    static_cast<long long>(std::chrono::duration_cast<milliseconds>(Clock::now() - from).count()));
        std::fflush(stdout);
    }
    return 0;
}
