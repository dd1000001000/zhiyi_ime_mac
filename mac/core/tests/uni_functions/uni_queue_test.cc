// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The queue in front of 高级模型 (server/src/uni_queue.h) with the fake llama-server of tests/uni_model: a real process
// and real connections, answers made up.

#include <algorithm>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include <cxxime/config.h>

#include "uni_model/uni_test_support.h"
#include "uni_queue.h"

namespace {

using namespace uni_test;
namespace uni = cxxime::uni;
using uni::Lora;
using uni::Status;
using Priority = UniQueue::Priority;

std::string g_temporary;
constexpr int kLong = 20000;

struct Line {
    Folder folder{g_temporary, {"choice", "predict", "compose", "correct", "memory"}};
    UniQueue::Options options{"cpu", 2, 300};
    std::mutex mutex;
    std::vector<std::pair<std::string, Status>> answers;
    std::map<std::string, std::string> texts;
    UniQueue queue;  // last: it ends before what its callbacks use

    Line() { folder.use(); }
    ~Line() { queue.stop(); }

    static uni::Prompt prompt(const std::string& input) {
        uni::Prompt out;
        out.tag = uni::kTagPinyin;
        out.input = input;
        return out;
    }
    void got(const std::string& name, Status status, const std::string& text) {
        std::lock_guard<std::mutex> lock(mutex);
        answers.emplace_back(name, status);
        texts[name] = text;
    }
    UniQueue::Ticket write(const std::string& name, Priority priority = Priority::kAsked, Lora lora = Lora::kCompose,
                           int timeout_ms = kLong) {
        return queue.write(options, priority, lora, prompt(name), 60, timeout_ms,
                           [this, name](uni::Written written) { got(name, written.status, written.text); });
    }
    UniQueue::Ticket score(const std::string& name) {
        return queue.score(options, Priority::kTyping, Lora::kChoice, prompt(name), {"ab", "a"}, kLong,
                           [this, name](uni::Scores scores) {
                               got(name, scores.status, scores.ln_p == std::vector<double>{-2, -1} ? "scored" : "");
                           });
    }
    std::size_t count() {
        std::lock_guard<std::mutex> lock(mutex);
        return answers.size();
    }
    std::optional<Status> answer_of(const std::string& name) {
        std::optional<Status> status;
        CHECK(wait_until([&] {
            std::lock_guard<std::mutex> lock(mutex);
            for (const auto& [who, what] : answers) {
                if (who == name) status = what;
            }
            return status.has_value();
        }, kLong));
        return status;
    }
    // The inputs the server was sent, in order.
    std::vector<std::string> sent() const {
        std::vector<std::string> names;
        for (const json& request : folder.events("request")) {
            const std::string text = request["body"]["prompt"].get<std::string>(), mark = "<|fim_prefix|>";
            const std::size_t from = text.find(mark);
            if (from == std::string::npos) continue;
            names.push_back(text.substr(from + mark.size(), text.find("<|", from + 1) - from - mark.size()));
        }
        return names;
    }
    bool was_sent(const std::string& name) const {
        const auto names = sent();
        return std::find(names.begin(), names.end(), name) != names.end();
    }
};

void test_loads_and_answers() {
    Line line;
    CHECK(!line.queue.ready());
    CHECK(line.write("ni hao") != 0);
    CHECK(line.answer_of("ni hao") == Status::kOk && line.texts["ni hao"] == "ni hao");
    CHECK(line.queue.ready());
    line.score("shi");
    CHECK(line.answer_of("shi") == Status::kOk && line.texts["shi"] == "scored");
    CHECK(line.folder.events("start").size() == 1);
    CHECK(line.count() == 2);
}

void test_order_and_cancelling() {
    Line line;
    line.write("first");
    CHECK(line.answer_of("first") == Status::kOk);
    line.folder.behave("hold=1\n");
    line.write("held");
    CHECK(wait_until([&] { return line.was_sent("held"); }, kLong));
    line.write("asked");
    const UniQueue::Ticket dropped = line.write("dropped");
    line.write("typing", Priority::kTyping);  // before those that wait
    line.queue.cancel(dropped);
    CHECK(line.answer_of("dropped") == Status::kCancelled);
    line.folder.go();
    CHECK(line.answer_of("asked") == Status::kOk && line.answer_of("typing") == Status::kOk);
    CHECK((line.sent() == std::vector<std::string>{"first", "held", "typing", "asked"}));
    CHECK(!line.was_sent("dropped"));
    line.queue.cancel(dropped);  // long answered
    CHECK(line.count() == 5);
}

void test_the_background_makes_room() {
    Line line;
    line.write("first");
    line.answer_of("first");
    line.folder.behave("token_ms=100\n");
    line.write("a b c d e f g h i j k l m n o p", Priority::kBackground, Lora::kMemory);
    CHECK(wait_until([&] { return line.was_sent("a b c d e f g h i j k l m n o p"); }, kLong));
    line.write("now", Priority::kTyping);
    CHECK(line.answer_of("a b c d e f g h i j k l m n o p") == Status::kCancelled);
    CHECK(line.answer_of("now") == Status::kOk);
}

void test_time_limits() {
    Line line;
    line.folder.behave("load_ms=1500\n");
    line.write("early", Priority::kAsked, Lora::kCompose, 200);
    CHECK(line.answer_of("early") == Status::kLoading);  // the model goes on loading
    line.write("later");
    CHECK(line.answer_of("later") == Status::kOk);
    CHECK(line.folder.events("start").size() == 1);
    line.folder.behave("hold=1\n");
    line.write("slow", Priority::kAsked, Lora::kCompose, 200);
    CHECK(line.answer_of("slow") == Status::kTimeout);
    line.folder.go();
}

void test_unloads() {
    Line line;
    line.options.idle_seconds = 1;
    line.write("one");
    CHECK(line.answer_of("one") == Status::kOk);
    const int pid = line.folder.last_pid();
    CHECK(wait_until([&] { return !line.queue.ready() && process_gone(pid); }, kLong));
    line.options.idle_seconds = 300;
    line.write("two");
    CHECK(line.answer_of("two") == Status::kOk && line.folder.last_pid() != pid);
    // At once, when the settings program asks for it.
    const int second = line.folder.last_pid();
    line.queue.unload();
    CHECK(wait_until([&] { return !line.queue.ready() && process_gone(second); }, kLong));
}

// Asked while the model is being loaded: it ends once what waited for it is answered.
void test_unloads_what_is_being_loaded() {
    Line line;
    CHECK(!line.queue.in_memory());
    line.folder.behave("load_ms=1000\n");
    line.write("one");
    CHECK(wait_until([&] { return line.folder.events("start").size() == 1; }, kLong));
    CHECK(line.queue.in_memory() && !line.queue.ready());
    line.queue.unload();
    CHECK(line.answer_of("one") == Status::kOk);
    const int pid = line.folder.last_pid();
    CHECK(wait_until([&] { return !line.queue.in_memory() && process_gone(pid); }, kLong));
    // The wish is spent: the next one stays.
    line.folder.behave("");
    line.write("two");
    CHECK(line.answer_of("two") == Status::kOk);
    std::this_thread::sleep_for(std::chrono::milliseconds(300));
    CHECK(line.queue.ready());
}

// A model in memory follows new settings, without another request.
void test_follows_the_settings() {
    Line line;
    cxxime::Config config;
    config.uni.enable = true;
    config.uni.device = line.options.device;
    config.uni.idle_seconds = 1;
    line.write("one");
    CHECK(line.answer_of("one") == Status::kOk);
    int pid = line.folder.last_pid();
    line.queue.update_config(config);
    CHECK(wait_until([&] { return !line.queue.ready() && process_gone(pid); }, kLong));
    line.write("two");
    CHECK(line.answer_of("two") == Status::kOk);
    pid = line.folder.last_pid();
    config.uni.enable = false;
    line.queue.update_config(config);
    CHECK(wait_until([&] { return !line.queue.ready() && process_gone(pid); }, kLong));
}

void test_a_crash_and_what_is_missing() {
    Line line;
    line.write("one");
    line.answer_of("one");
    line.folder.behave("die=1\n");
    line.write("two");
    CHECK(line.answer_of("two") == Status::kFailed);
    line.folder.behave("");
    line.write("three");
    CHECK(line.answer_of("three") == Status::kOk && line.folder.events("start").size() == 2);

    Line without;
    json state = without.folder.state();
    state["loras"] = json::array({Folder::lora("choice")});
    without.folder.save(state);
    without.write("compose");
    CHECK(without.answer_of("compose") == Status::kUnavailable);
    without.score("choice");
    CHECK(without.answer_of("choice") == Status::kOk);
}

void test_stops_and_starts_again() {
    Line line;
    line.write("one");
    line.answer_of("one");
    line.folder.behave("hold=1\n");
    line.write("held");
    CHECK(wait_until([&] { return line.was_sent("held"); }, kLong));
    line.write("waiting");
    const int pid = line.folder.last_pid();
    line.queue.stop();
    CHECK(line.answer_of("held") == Status::kCancelled && line.answer_of("waiting") == Status::kCancelled);
    CHECK(process_gone(pid) && line.count() == 3);
    CHECK(line.write("refused") == 0);
    line.folder.behave("");
    line.queue.begin_new_run();
    CHECK(line.write("again") != 0 && line.answer_of("again") == Status::kOk);
}

// stop() waits neither for a score nor for a text that is read ahead; cancel() lets a score run on.
void test_stops_while_it_scores() {
    for (const bool ahead : {false, true}) {
        Line line;
        line.write("one");
        line.answer_of("one");
        line.folder.behave("hold=1\n");
        UniQueue::Ticket sent = 0;
        if (ahead) line.queue.read_ahead(line.options, Lora::kChoice, Line::prompt("sent"), kLong);
        else sent = line.score("sent");
        CHECK(wait_until([&] { return line.folder.events("request").size() == 2; }, kLong));
        if (!ahead) {
            line.queue.cancel(sent);
            std::this_thread::sleep_for(std::chrono::milliseconds(100));
            CHECK(line.count() == 1);
        }
        const auto since = Clock::now();
        line.queue.stop();
        CHECK(elapsed_ms(since) < 3000);
        if (!ahead) CHECK(line.answer_of("sent") == Status::kCancelled);
        CHECK(line.count() == (ahead ? 1u : 2u));
    }
}

void test_settings() {
    cxxime::Config config;
    UniQueue::Options options;
    CHECK(!uni_options(config, &options));
    config.uni.enable = true;
    config.uni.device.clear();
    CHECK(!uni_options(config, &options));
    config.uni.device = "metal";
    config.uni.idle_seconds = 60;
    CHECK(uni_options(config, &options) && options.device == "metal" && options.idle_seconds == 60);
    config.uni.enable = false;
    CHECK(!uni_options(config, &options));
}

}  // namespace

int main(int argc, char** argv) {
    test_support::start_watchdog(200, "uni_queue_test");
    g_temporary = temporary_root("zhiyi-uni-queue");
    const Case cases[] = {
        {"loads_and_answers", test_loads_and_answers},
        {"order_and_cancelling", test_order_and_cancelling},
        {"the_background_makes_room", test_the_background_makes_room},
        {"time_limits", test_time_limits},
        {"unloads", test_unloads},
        {"unloads_what_is_being_loaded", test_unloads_what_is_being_loaded},
        {"follows_the_settings", test_follows_the_settings},
        {"a_crash_and_what_is_missing", test_a_crash_and_what_is_missing},
        {"stops_and_starts_again", test_stops_and_starts_again},
        {"stops_while_it_scores", test_stops_while_it_scores},
        {"settings", test_settings},
    };
    return run_cases(cases, argc, argv, g_temporary);
}
