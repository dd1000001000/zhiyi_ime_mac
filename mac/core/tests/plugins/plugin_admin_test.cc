// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the settings program asks the input method about model plugins (server/src/plugin_admin.h),
// with the real host and the made-up plugin: nothing runs and nothing is on record before the person
// at the Mac says yes; no, no answer, nobody to ask and a package changed meanwhile record nothing;
// the second confirmation for voice; import, replace, keep both, delete and stop; an old archive, what
// an import leaves out, and a plugin that takes its time to leave. The question is
// answered by the test, and the Trash is a folder of the test's.

#include "plugin_test_support.h"

#include <sys/stat.h>
#include <sys/time.h>

#include <algorithm>
#include <atomic>
#include <ctime>
#include <memory>
#include <mutex>
#include <vector>

#include <cxxime/config.h>

#include "miniz.h"
#include "plugin_admin.h"

namespace {

using namespace plugin_test;
namespace plugin = cxxime::plugin;
using plugin::Capability;
using plugin::Status;
using std::chrono::milliseconds;

// ---- The input method around the admin ----

struct Bench {
    World world;
    std::mutex mutex;  // plugins, patches, questions, pending
    cxxime::Config::PluginsConfig plugins;
    std::vector<std::string> patches;
    std::vector<plugin::Question> questions;
    std::function<void(bool)> pending;  // the answer of a question left open
    // What a question gets: "yes", "no", "later" (kept in `pending`), "nobody".
    std::string reply = "no";
    std::function<void()> before_answer;
    std::atomic<int> withdrawn{0};
    bool trash_works = true;
    std::string trash = world.temp.path + "/trash";
    std::unique_ptr<plugin::Host> host;
    std::unique_ptr<plugin::Admin> admin;

    explicit Bench(milliseconds answer_wait = milliseconds(20000), bool available = true,
                   milliseconds stop_wait = milliseconds(5000),
                   std::chrono::seconds stale_after = std::chrono::hours(1)) {
        fs::create_directories(trash);
        plugin::HostOptions host_options;
        host_options.plugins_dir = world.plugins;
        host_options.consent_path = world.consent;
        host_options.status_path = world.status;
        host_options.data_dir = world.data;
        host_options.client_version = "test";
        host_options.stop_grace = milliseconds(500);
        host_options.status_interval = milliseconds(0);
        host = std::make_unique<plugin::Host>(host_options);

        plugin::AdminOptions options;
        options.paths = host_options;
        options.ui_dir = ZHIYI_UI_DIR;
        options.available = available;
        options.unavailable_reason = available ? "" : "not_hardened";
        options.answer_wait = answer_wait;
        options.stop_wait = stop_wait;
        options.stale_after = stale_after;
        plugin::AdminHooks hooks;
        hooks.settings = [this] {
            auto config = std::make_shared<cxxime::Config>();
            config->ui_language = "en-US";
            std::lock_guard<std::mutex> lock(mutex);
            config->plugins = plugins;
            return std::shared_ptr<const cxxime::Config>(config);
        };
        hooks.patch = [this](const std::string& text) {
            apply(text);
            return true;
        };
        hooks.trash = [this](const std::string& path) {
            if (!trash_works) return false;
            std::error_code error;
            static std::atomic<int> serial{0};
            fs::rename(path, trash + "/" + std::to_string(++serial) + "-" + fs::path(path).filename().string(), error);
            return !error;
        };
        hooks.ask = [this](const plugin::Question& question, std::function<void(bool)> answer) {
            std::string how;
            {
                std::lock_guard<std::mutex> lock(mutex);
                questions.push_back(question);
                how = reply;
                if (how == "later") pending = answer;
            }
            if (before_answer) before_answer();
            if (how == "nobody") return false;
            if (how != "later") answer(how == "yes");
            return true;
        };
        hooks.withdraw = [this] { ++withdrawn; };
        admin = std::make_unique<plugin::Admin>(options, hooks, host.get());
    }
    ~Bench() {
        admin->stop();
        host->stop();
    }

    void apply(const std::string& text) {
        cxxime::Config::PluginsConfig now;
        {
            std::lock_guard<std::mutex> lock(mutex);
            patches.push_back(text);
            const Json patch = Json::parse(text)["plugins"];
            for (const auto& [key, value] : patch.items()) {
                if (key == "enable") plugins.enable = value;
                if (key == "generation") plugins.generation = value;
                if (key == "next") plugins.next = value;
                if (key == "rank") plugins.rank = value;
                if (key == "compose") plugins.compose = value;
                if (key == "translate") plugins.translate = value;
                if (key == "voice") plugins.voice = value;
                if (key == "translate_paused") plugins.translate_paused = value;
                if (key == "voice_paused") plugins.voice_paused = value;
                if (key == "convert") plugins.convert = value;
                if (key == "correct") plugins.correct = value;
                if (key == "remember") plugins.remember = value;
                if (key == "advanced_rank") plugins.advanced_rank = value;
                if (key == "advanced_next") plugins.advanced_next = value;
            }
            now = plugins;
        }
        host->configure(now);
    }
    void choose_next(const std::string& id) { apply(Json{{"plugins", {{"enable", true}, {"next", id}}}}.dump()); }
    std::string chosen_next() {
        std::lock_guard<std::mutex> lock(mutex);
        return plugins.next;
    }

    Json ask(const Json& request) {
        const Json reply_json = Json::parse(admin->handle(request.dump()));
        return reply_json;
    }
    std::string error_of(const Json& request) {
        const Json answer = ask(request);
        CHECK(answer.at("ok") == false);
        return answer.at("error");
    }
    Json job(std::uint64_t number) { return ask({{"op", "job"}, {"job", number}}); }
    // The job of `request` once it is not running.
    Json run(const Json& request) {
        const Json started = ask(request);
        if (started.at("ok") != true) {
            std::fprintf(stderr, "%s -> %s\n", request.dump().c_str(), started.dump().c_str());
            std::_Exit(1);
        }
        const std::uint64_t number = started.at("job");
        Json state;
        CHECK(wait_until([&] {
            state = job(number);
            return state.at("state") != "running" && state.at("state") != "waiting";
        }));
        return state;
    }

    std::string status_of(const std::string& id) {
        const Json status = Json::parse(host->status_json());
        return status.contains(id) ? status[id].value("state", "") : "";
    }
    bool consented(const std::string& id) { return plugin::read_consents(world.consent).count(id) != 0; }

    // A next words request: how many words the plugin gives (0: it does not run).
    std::size_t words() {
        plugin::NextRequest request;
        request.lang = "zh";
        request.context = "好";
        plugin::NextResult result;
        wait_until(
            [&] {
                result = host->next_blocking(request);
                return result.status != Status::kLoading;
            },
            5000);
        return result.status == Status::kOk ? result.words.size() : 0;
    }
};

Json manifest(const std::string& name, const std::string& report, std::initializer_list<const char*> capabilities,
              const std::string& version = "1.0") {
    Json list = Json::array();
    for (const char* capability : capabilities) list.push_back(capability);
    Json out = {{"protocol", 0},
                {"name", name},
                {"version", version},
                {"command", {FAKE_PLUGIN}},
                {"capabilities", list},
                {"env", {{"FAKE_REPORT", report}}}};
    return out;
}

// As a consent given before 1.9.4 stands in the file.
void forget_after(const World& world, const std::string& id) {
    Json consents = Json::parse(read(world.consent));
    consents.at(id).erase("after");
    write(world.consent, consents.dump());
}

std::string make_zip(const std::vector<std::pair<std::string, std::string>>& entries) {
    mz_zip_archive zip = {};
    CHECK(mz_zip_writer_init_heap(&zip, 0, 0));
    for (const auto& [name, data] : entries) {
        CHECK(mz_zip_writer_add_mem(&zip, name.c_str(), data.data(), data.size(), MZ_DEFAULT_COMPRESSION));
    }
    void* buffer = nullptr;
    std::size_t size = 0;
    CHECK(mz_zip_writer_finalize_heap_archive(&zip, &buffer, &size));
    std::string bytes(static_cast<const char*>(buffer), size);
    mz_free(buffer);
    mz_zip_writer_end(&zip);
    return bytes;
}

std::size_t leftovers(const World& world) {
    std::size_t count = 0;
    for (const auto& entry : fs::directory_iterator(world.plugins)) {
        const std::string name = entry.path().filename().string();
        if (name.rfind(".import-", 0) == 0 || name.find("(old") != std::string::npos) ++count;
    }
    if (fs::exists(world.plugins + "/.incoming")) {
        for (const auto& entry : fs::directory_iterator(world.plugins + "/.incoming")) {
            (void)entry;
            ++count;
        }
    }
    return count;
}

// ---- Tests ----

void test_nothing_before_the_yes() {
    Bench bench;
    const std::string report = bench.world.temp.path + "/report.json";
    Json description = manifest("two\nlines \xE2\x80\xAE"
                                "backwards",
                                report, {"next"});
    bench.world.add("words", description);
    bench.choose_next("words");

    CHECK(bench.words() == 0);
    CHECK(wait_until([&] { return bench.status_of("words") == "needs_consent"; }));
    CHECK(!fs::exists(report));

    const Json listed = bench.ask({{"op", "list"}});
    CHECK(listed.at("ok") == true && listed.at("plugins").size() == 1 && listed.at("more") == false);
    CHECK(listed["plugins"][0]["id"] == "words" && listed["plugins"][0]["recorded"] == false);
    CHECK(listed["plugins"][0]["name"] == "two lines backwards");

    const Json seen = bench.run({{"op", "inspect"}, {"id", "words"}});
    CHECK(seen.at("state") == "done");
    CHECK(seen["result"]["consent"] == "needed" && seen["result"]["program"] == FAKE_PLUGIN);
    CHECK(seen["result"]["files"] == 1 && seen["result"]["signature"]["state"] == "adhoc");
    CHECK(bench.questions.empty() && !fs::exists(report));

    // No.
    bench.reply = "no";
    Json done = bench.run({{"op", "confirm"}, {"id", "words"}});
    CHECK(done.at("state") == "failed" && done.at("error") == "declined");
    CHECK(bench.questions.size() == 1);
    const plugin::Question question = bench.questions[0];
    CHECK(!question.voice && !question.chinese && question.id == "words");
    CHECK(question.name == "two lines backwards" && question.program == FAKE_PLUGIN);
    CHECK(question.signature.state == "adhoc");
    CHECK(question.message.find(FAKE_PLUGIN) != std::string::npos);
    CHECK(question.message.find("FAKE_REPORT=" + report) != std::string::npos);
    CHECK(question.message.find("two lines backwards") != std::string::npos);
    CHECK(question.message.find('{') == std::string::npos);  // every placeholder was filled
    CHECK(!bench.consented("words") && !fs::exists(report));

    // Nobody to ask.
    bench.reply = "nobody";
    done = bench.run({{"op", "confirm"}, {"id", "words"}});
    CHECK(done.at("error") == "no_confirmation" && !bench.consented("words"));

    // The package changed while the question was open: what was shown is not what is there.
    bench.reply = "yes";
    bench.before_answer = [&] { write(bench.world.plugins + "/words/more.txt", "added"); };
    done = bench.run({{"op", "confirm"}, {"id", "words"}});
    CHECK(done.at("error") == "changed" && !bench.consented("words") && !fs::exists(report));
    bench.before_answer = nullptr;
    CHECK(bench.words() == 0);

    // The settings program cannot answer for the person: no request does.
    CHECK(bench.error_of({{"op", "answer"}, {"yes", true}}) == "unknown_op");

    // Yes.
    const int generation = bench.plugins.generation;
    done = bench.run({{"op", "confirm"}, {"id", "words"}});
    CHECK(done.at("state") == "done" && done["result"]["asked"] == true);
    CHECK(done["result"]["voice_ack_needed"] == false);
    CHECK(bench.consented("words") && bench.plugins.generation != generation);
    CHECK(bench.words() == 2);
    CHECK(fs::exists(report));

    // Confirmed already: nothing is asked.
    const std::size_t asked = bench.questions.size();
    done = bench.run({{"op", "confirm"}, {"id", "words"}});
    CHECK(done["result"]["asked"] == false && bench.questions.size() == asked);
    const Json again = bench.run({{"op", "inspect"}, {"id", "words"}});
    CHECK(again["result"]["consent"] == "granted");
    CHECK(Json::parse(bench.admin->handle(R"({"op":"status"})"))["plugins"].contains("words"));
}

void test_open_question() {
    // Unanswered for too long: no.
    {
        Bench bench(milliseconds(200));
        bench.world.add("words", manifest("w", bench.world.temp.path + "/r", {"next"}));
        bench.reply = "later";
        const Json done = bench.run({{"op", "confirm"}, {"id", "words"}});
        CHECK(done.at("error") == "declined" && bench.withdrawn == 1);
        bench.pending(true);  // too late
        CHECK(!bench.consented("words"));
    }
    // One job at a time while the question is open; quick requests still answer.
    Bench bench;
    bench.world.add("words", manifest("w", bench.world.temp.path + "/r", {"next"}));
    bench.reply = "later";
    const Json started = bench.ask({{"op", "confirm"}, {"id", "words"}});
    CHECK(started.at("ok") == true);
    CHECK(wait_until([&] { return bench.job(started["job"]).at("state") == "waiting"; }));
    CHECK(bench.error_of({{"op", "inspect"}, {"id", "words"}}) == "busy");
    CHECK(bench.error_of({{"op", "delete"}, {"id", "words"}}) == "busy");
    CHECK(bench.ask({{"op", "list"}}).at("ok") == true);
    // The exit of the input method with the question open.
    bench.admin->stop();
    CHECK(bench.withdrawn == 1);
    bench.pending(true);
    CHECK(!bench.consented("words"));
    CHECK(bench.error_of({{"op", "list"}}) == "stopped");
}

void test_voice() {
    Bench bench;
    Json description = manifest("ears", bench.world.temp.path + "/r", {"voice"});
    description["voice"] = {{"mode", "stream"}, {"languages", {"zh"}}, {"max_seconds", 45}};
    bench.world.add("ears", description);
    CHECK(bench.run({{"op", "confirm_voice"}, {"id", "ears"}}).at("error") == "needs_consent");

    bench.reply = "yes";
    Json done = bench.run({{"op", "confirm"}, {"id", "ears"}});
    CHECK(done.at("state") == "done" && done["result"]["voice_ack_needed"] == true);
    const std::string record = plugin::read_consents(bench.world.consent)["ears"].hash;
    CHECK(!plugin::voice_acknowledged(bench.world.consent, "ears", record));

    bench.reply = "no";
    done = bench.run({{"op", "confirm_voice"}, {"id", "ears"}});
    CHECK(done.at("error") == "declined" && bench.questions.back().voice);
    CHECK(bench.questions.back().program.empty());
    CHECK(!plugin::voice_acknowledged(bench.world.consent, "ears", record));

    bench.reply = "yes";
    done = bench.run({{"op", "confirm_voice"}, {"id", "ears"}});
    CHECK(done.at("state") == "done" && plugin::voice_acknowledged(bench.world.consent, "ears", record));
    CHECK(bench.run({{"op", "confirm_voice"}, {"id", "ears"}})["result"]["asked"] == false);
    CHECK(bench.run({{"op", "inspect"}, {"id", "ears"}})["result"]["voice_ack"] == true);

    bench.world.add("words", manifest("w", bench.world.temp.path + "/r2", {"next"}));
    CHECK(bench.run({{"op", "confirm_voice"}, {"id", "words"}}).at("error") == "not_voice");

    // The list says how a voice plugin recognizes and how long it listens, and which languages a
    // translation plugin translates from and into (the manifest's, else all of them); of others
    // nothing.
    Json narrow = manifest("n", bench.world.temp.path + "/r3", {"translate"});
    narrow["translate"] = {{"sources", {"zh"}}, {"targets", {"ja", "en"}}};
    bench.world.add("narrow", narrow);
    bench.world.add("wide", manifest("a", bench.world.temp.path + "/r4", {"translate"}));
    const Json rows = bench.ask({{"op", "list"}}).at("plugins");
    CHECK(rows.size() == 4);
    for (const Json& row : rows) {
        if (row.at("id") == "ears") {
            CHECK(row.value("voice_stream", false) && row.value("voice_max_seconds", 0) == 45);
        } else {
            CHECK(!row.contains("voice_stream") && !row.contains("voice_max_seconds"));
        }
        if (row.at("id") == "narrow") {
            CHECK(row.at("translate_sources") == Json({"zh"}) && row.at("translate_targets") == Json({"ja", "en"}));
        } else if (row.at("id") == "wide") {
            CHECK(row.at("translate_sources") == Json({"zh", "en"}));
            CHECK(row.at("translate_targets") == Json({"en", "ja", "ko", "fr", "de", "es", "ru", "zh"}));
        } else {
            CHECK(!row.contains("translate_sources") && !row.contains("translate_targets"));
        }
    }
}

void test_import_replace_delete() {
    Bench bench;
    const std::string incoming = bench.world.plugins + "/.incoming";
    fs::create_directories(incoming);
    const std::string report = bench.world.temp.path + "/report";
    Json packed = manifest("packed", report, {"next"}, "1.0");
    packed["command"] = {"bin/tool"};
    const std::string program = read(FAKE_PLUGIN);
    const auto put = [&](const std::string& name, const Json& description) {
        // In one folder of its own, and the program without its x bit.
        write(incoming + "/" + name, make_zip({{"My Plugin/plugin.json", description.dump()},
                                              {"My Plugin/bin/tool", program}}));
    };

    for (const char* name : {"../x.zip", ".hidden.zip", "a/b.zip", ""}) {
        CHECK(bench.error_of({{"op", "import"}, {"file", name}}) == "bad_file");
    }
    fs::create_symlink("/etc/hosts", incoming + "/link.zip");
    CHECK(bench.run({{"op", "import"}, {"file", "link.zip"}}).at("error") == "bad_file");
    CHECK(!fs::is_symlink(incoming + "/link.zip") && fs::exists("/etc/hosts"));
    write(incoming + "/junk.zip", "not a zip");
    CHECK(bench.run({{"op", "import"}, {"file", "junk.zip"}}).at("error") == "zip");
    write(incoming + "/empty.zip", make_zip({{"readme.txt", "x"}}));
    CHECK(bench.run({{"op", "import"}, {"file", "empty.zip"}}).at("error") == "no_manifest");
    write(incoming + "/bad.zip", make_zip({{"plugin.json", "{}"}}));
    CHECK(bench.run({{"op", "import"}, {"file", "bad.zip"}}).at("error") == "invalid");
    write(incoming + "/escape.zip", make_zip({{"plugin.json", packed.dump()}, {"../escaped", "x"}}));
    CHECK(bench.run({{"op", "import"}, {"file", "escape.zip"}}).at("error") == "zip");
    CHECK(!fs::exists(bench.world.plugins + "/escaped") && leftovers(bench.world) == 0);

    put("p.zip", packed);
    Json done = bench.run({{"op", "import"}, {"file", "p.zip"}});
    CHECK(done.at("state") == "done" && done["result"]["id"] == "my-plugin");
    struct stat status = {};
    CHECK(stat((bench.world.plugins + "/my-plugin/bin/tool").c_str(), &status) == 0 && (status.st_mode & S_IXUSR));
    CHECK(leftovers(bench.world) == 0 && !bench.consented("my-plugin") && !fs::exists(report));

    // Again: replace or keep both.
    put("p.zip", packed);
    done = bench.run({{"op", "import"}, {"file", "p.zip"}});
    CHECK(done.at("state") == "exists" && done["result"]["keep_both_id"] == "my-plugin-2");
    CHECK(bench.error_of({{"op", "import_commit"}, {"job", done["job"]}, {"mode", "other"}}) == "bad_request");
    CHECK(bench.ask({{"op", "import_commit"}, {"job", done["job"]}, {"mode", "keep_both"}}).at("ok") == true);
    Json state;
    CHECK(wait_until([&] { return (state = bench.job(done["job"])).at("state") == "done"; }));
    CHECK(state["result"]["id"] == "my-plugin-2" && leftovers(bench.world) == 0);

    put("p.zip", packed);
    done = bench.run({{"op", "import"}, {"file", "p.zip"}});
    CHECK(bench.ask({{"op", "import_cancel"}, {"job", done["job"]}}).at("ok") == true);
    CHECK(leftovers(bench.world) == 0);
    CHECK(bench.error_of({{"op", "import_commit"}, {"job", done["job"]}, {"mode", "replace"}}) == "no_job");

    // Confirmed and in use, then replaced by another version: the choice stays, the consent does not
    // hold, and nothing of the new package runs.
    bench.reply = "yes";
    CHECK(bench.run({{"op", "confirm"}, {"id", "my-plugin"}}).at("state") == "done");
    bench.choose_next("my-plugin");
    CHECK(bench.words() == 2);
    fs::remove(report);
    packed["version"] = "2.0";
    put("my-plugin.zip", packed);
    done = bench.run({{"op", "import"}, {"file", "my-plugin.zip"}});
    CHECK(done["result"]["installed_version"] == "1.0" && done["result"]["version"] == "2.0");
    CHECK(bench.ask({{"op", "import_commit"}, {"job", done["job"]}, {"mode", "replace"}}).at("ok") == true);
    CHECK(wait_until([&] { return (state = bench.job(done["job"])).at("state") == "done"; }));
    CHECK(state["result"]["replaced"] == true && leftovers(bench.world) == 0);
    CHECK(bench.chosen_next() == "my-plugin");
    CHECK(!fs::is_empty(bench.trash));
    CHECK(read(bench.world.plugins + "/my-plugin/plugin.json").find("\"2.0\"") != std::string::npos);
    CHECK(wait_until([&] { return bench.status_of("my-plugin") == "needs_consent"; }));
    CHECK(bench.words() == 0 && !fs::exists(report));

    // Delete: a Trash that does not work changes nothing.
    bench.trash_works = false;
    done = bench.run({{"op", "delete"}, {"id", "my-plugin"}});
    CHECK(done.at("error") == "trash_failed" && bench.chosen_next() == "my-plugin");
    CHECK(fs::exists(bench.world.plugins + "/my-plugin/plugin.json") && bench.consented("my-plugin"));
    bench.trash_works = true;
    CHECK(bench.run({{"op", "confirm"}, {"id", "my-plugin"}}).at("state") == "done");
    CHECK(bench.words() == 2);
    write(bench.world.data + "/my-plugin/cache", "kept by the plugin");
    done = bench.run({{"op", "delete"}, {"id", "my-plugin"}});
    CHECK(done.at("state") == "done" && bench.chosen_next().empty());
    CHECK(!fs::exists(bench.world.plugins + "/my-plugin") && !fs::exists(bench.world.data + "/my-plugin"));
    CHECK(!bench.consented("my-plugin") && bench.words() == 0);
    CHECK(bench.run({{"op", "delete"}, {"id", "my-plugin"}}).at("error") == "not_found");
}

// A plugin kept only as the paused translation / voice choice (plugins.*_paused, translation or voice switched
// off): a delete takes it out of those too (Windows 1.8.3 remove_plugin, names_plugin), so switching translation
// back on cannot bring back a deleted plugin; a delete that fails puts it back without switching the plugins on.
// A replace leaves a paused choice alone (Windows replace_installed keeps uses_plugin): the id still names the
// same plugin.
void test_paused_choice() {
    Bench bench;
    bench.world.add("words", manifest("w", bench.world.temp.path + "/r", {"next"}));
    const auto pause = [&] {
        std::lock_guard<std::mutex> lock(bench.mutex);
        bench.plugins.enable = false;
        bench.plugins.translate.clear();
        bench.plugins.translate_paused = "words";
        bench.plugins.voice_paused = "words";
        bench.plugins.generation = 7;
        bench.patches.clear();
    };
    const auto paused = [&] {
        std::lock_guard<std::mutex> lock(bench.mutex);
        return std::make_pair(bench.plugins.translate_paused, bench.plugins.voice_paused);
    };
    pause();
    bench.trash_works = false;
    Json done = bench.run({{"op", "delete"}, {"id", "words"}});
    CHECK(done.at("error") == "trash_failed");
    CHECK(paused() == std::make_pair(std::string("words"), std::string("words")));
    {
        std::lock_guard<std::mutex> lock(bench.mutex);
        CHECK(bench.patches.size() == 2 && !bench.plugins.enable);
        const Json cleared = Json::parse(bench.patches[0])["plugins"];
        CHECK(cleared.at("translate_paused") == "" && cleared.at("voice_paused") == "" &&
              cleared.at("generation") == 8);
        const Json restored = Json::parse(bench.patches[1])["plugins"];
        CHECK(restored.at("translate_paused") == "words" && !restored.contains("enable"));
    }
    bench.trash_works = true;
    pause();
    done = bench.run({{"op", "delete"}, {"id", "words"}});
    CHECK(done.at("state") == "done" && !fs::exists(bench.world.plugins + "/words"));
    CHECK(paused() == std::make_pair(std::string(), std::string()));
    {
        std::lock_guard<std::mutex> lock(bench.mutex);
        CHECK(bench.patches.size() == 1 && bench.plugins.generation == 8);
    }

    // Replace: nothing is cleared for a paused choice.
    const std::string incoming = bench.world.plugins + "/.incoming";
    fs::create_directories(incoming);
    Json packed = manifest("packed", bench.world.temp.path + "/r", {"next"}, "1.0");
    const auto put = [&] { write(incoming + "/p.zip", make_zip({{"My Plugin/plugin.json", packed.dump()}})); };
    put();
    CHECK(bench.run({{"op", "import"}, {"file", "p.zip"}}).at("state") == "done");
    {
        std::lock_guard<std::mutex> lock(bench.mutex);
        bench.plugins.translate_paused = "my-plugin";
        bench.patches.clear();
    }
    packed["version"] = "2.0";
    put();
    done = bench.run({{"op", "import"}, {"file", "p.zip"}});
    CHECK(done.at("state") == "exists");
    CHECK(bench.ask({{"op", "import_commit"}, {"job", done["job"]}, {"mode", "replace"}}).at("ok") == true);
    Json state;
    CHECK(wait_until([&] { return (state = bench.job(done["job"])).at("state") == "done"; }));
    // Only the reload of a plugin not in use (the generation alone).
    std::lock_guard<std::mutex> lock(bench.mutex);
    CHECK(bench.plugins.translate_paused == "my-plugin");
    for (const std::string& text : bench.patches) {
        const Json sent = Json::parse(text)["plugins"];
        CHECK(sent.size() == 1 && sent.contains("generation"));
    }
}

// A copy keeps the modification time of what it was made from: the archive being imported is not what
// an earlier import left behind, however old it says it is.
void test_old_archive() {
    Bench bench(milliseconds(20000), true, milliseconds(5000), std::chrono::seconds(0));
    const std::string incoming = bench.world.plugins + "/.incoming";
    const std::string staging = bench.world.plugins + "/.import-1-1";
    fs::create_directories(incoming);
    fs::create_directories(staging);
    write(incoming + "/abandoned.zip", "left behind");
    std::this_thread::sleep_for(milliseconds(1100));  // what was left behind is now over its age
    const Json description = manifest("p", bench.world.temp.path + "/r", {"next"});
    const std::string zip = incoming + "/p.zip";
    write(zip, make_zip({{"plugin.json", description.dump()}}));
    struct timeval times[2] = {};
    times[0].tv_sec = times[1].tv_sec = std::time(nullptr) - 7 * 24 * 3600;
    CHECK(utimes(zip.c_str(), times) == 0);
    const Json done = bench.run({{"op", "import"}, {"file", "p.zip"}});
    CHECK(done.at("state") == "done" && done["result"]["id"] == "p");
    CHECK(!fs::exists(incoming + "/abandoned.zip") && !fs::exists(staging) && leftovers(bench.world) == 0);
}

// What the digest leaves out is not installed: an "update" with the same plugin.json could otherwise
// bring other code there, and the confirmation would still hold.
void test_left_out_files_are_not_installed() {
    Bench bench;
    const std::string incoming = bench.world.plugins + "/.incoming";
    fs::create_directories(incoming);
    const Json description = manifest("p", bench.world.temp.path + "/r", {"next"});
    write(incoming + "/p.zip", make_zip({{"plugin.json", description.dump()},
                                         {".DS_Store", "code"},
                                         {"lib/.DS_Store", "code"},
                                         {"__pycache__/main.cpython-312.pyc", "code"},
                                         {"lib/__pycache__/x.pyc", "code"},
                                         {"._run", "code"},
                                         {"lib/run.py", "print()"},
                                         {"__PYCACHE__/covered", "listed in the digest"}}));
    CHECK(bench.run({{"op", "import"}, {"file", "p.zip"}}).at("state") == "done");
    std::vector<std::string> installed;
    for (const auto& entry : fs::recursive_directory_iterator(bench.world.plugins + "/p")) {
        if (entry.is_regular_file()) {
            installed.push_back(entry.path().string().substr(bench.world.plugins.size() + 3));
        }
    }
    std::sort(installed.begin(), installed.end());
    CHECK((installed == std::vector<std::string>{"__PYCACHE__/covered", "lib/run.py", "plugin.json"}));
}

// Delete and replace move the folders only once the program has ended: one that saves something as it
// leaves must not bring back the data of a deleted plugin.
void test_slow_to_leave() {
    for (const bool leaves_in_time : {true, false}) {
        Bench bench(milliseconds(20000), true, leaves_in_time ? milliseconds(5000) : milliseconds(20));
        Json description = manifest("w", bench.world.temp.path + "/r", {"next"});
        description["env"]["FAKE_LEAVE"] = "300";
        bench.world.add("words", description);
        bench.reply = "yes";
        CHECK(bench.run({{"op", "confirm"}, {"id", "words"}}).at("state") == "done");
        bench.choose_next("words");
        CHECK(bench.words() == 2);
        const std::string saved = bench.world.data + "/words/state";
        const Json done = bench.run({{"op", "delete"}, {"id", "words"}});
        if (leaves_in_time) {
            CHECK(done.at("state") == "done" && bench.status_of("words").empty());
            std::this_thread::sleep_for(milliseconds(600));
            CHECK(!fs::exists(bench.world.data + "/words") && !fs::exists(bench.world.plugins + "/words"));
        } else {
            // Still running: nothing moves, and the choice and the consent stay.
            CHECK(done.at("state") == "failed" && done.at("error") == "trash_failed");
            CHECK(fs::exists(bench.world.plugins + "/words/plugin.json") && bench.consented("words"));
            CHECK(bench.chosen_next() == "words" && fs::is_empty(bench.trash));
            CHECK(wait_until([&] { return fs::exists(saved); }));
        }
    }
    // Switched away from and still on its way out: it is no longer in the status, and is waited for.
    Bench bench;
    Json description = manifest("w", bench.world.temp.path + "/r", {"next"});
    description["env"]["FAKE_LEAVE"] = "300";
    bench.world.add("words", description);
    bench.reply = "yes";
    CHECK(bench.run({{"op", "confirm"}, {"id", "words"}}).at("state") == "done");
    bench.choose_next("words");
    CHECK(bench.words() == 2);
    bench.choose_next("");
    CHECK(bench.run({{"op", "delete"}, {"id", "words"}}).at("state") == "done");
    CHECK(!bench.host->has_process("words"));
    std::this_thread::sleep_for(milliseconds(600));
    CHECK(!fs::exists(bench.world.data + "/words"));
}

void test_refusals() {
    Bench bench(milliseconds(1000), false);
    bench.world.add("words", manifest("w", bench.world.temp.path + "/r", {"next"}));
    const Json status = bench.ask({{"op", "status"}});
    CHECK(status.at("available") == false && status.at("reason") == "not_hardened");
    CHECK(bench.error_of({{"op", "confirm"}, {"id", "words"}}) == "unavailable");
    CHECK(bench.error_of({{"op", "confirm_voice"}, {"id", "words"}}) == "unavailable");
    CHECK(bench.error_of({{"op", "import"}, {"file", "a.zip"}}) == "unavailable");
    CHECK(bench.run({{"op", "delete"}, {"id", "words"}}).at("state") == "done");
    CHECK(bench.error_of({{"op", "inspect"}, {"id", "../words"}}) == "bad_id");
    CHECK(bench.error_of({{"op", "job"}, {"job", 99}}) == "no_job");
    CHECK(Json::parse(bench.admin->handle("nonsense"))["error"] == "bad_request");
    CHECK(Json::parse(bench.admin->handle("{\"op\":\"" + std::string(5000, 'x') + "\"}"))["error"] == "bad_request");
    CHECK(bench.questions.empty());

    // Many plugins come in more than one reply.
    for (int i = 0; i < 40; ++i) {
        Json description = manifest("n", "r", {"next"});
        description["description"] = std::string(2000, 'd');
        bench.world.add("p" + std::to_string(100 + i), description);
    }
    std::size_t offset = 0, seen = 0, replies = 0;
    for (;;) {
        const std::string raw = bench.admin->handle(Json{{"op", "list"}, {"offset", offset}}.dump());
        CHECK(raw.size() <= 64 * 1024);
        const Json page = Json::parse(raw);
        seen += page["plugins"].size();
        offset = page["next"];
        ++replies;
        if (page["more"] == false) break;
    }
    CHECK(seen == 40 && replies > 1);
}

// A plugin as the user's own 高级模型: what is said about it, and what its confirmation says.
void test_own_model() {
    Bench bench;
    Json description = manifest("own", "", {"next", "rank", "convert", "correct", "remember"});
    description["cloud"] = true;
    bench.world.add("own", description);
    bench.world.add("words", manifest("words", "", {"next"}));

    const Json names = Json::array({"next", "rank", "convert", "correct", "remember"});
    const Json slots = Json::array({"next", "rank", "convert", "correct", "remember", "advanced_rank", "advanced_next"});
    const Json listed = bench.ask({{"op", "list"}})["plugins"];
    CHECK(listed.size() == 2 && listed[0]["id"] == "own");
    CHECK(listed[0]["declares"] == names && listed[0]["slots"] == slots && listed[0]["cloud"] == true);
    CHECK(listed[0]["after_recorded"] == false);
    CHECK(listed[1]["slots"] == Json::array({"next", "advanced_next"}) && listed[1]["cloud"] == false);
    const Json seen = bench.run({{"op", "inspect"}, {"id", "own"}})["result"];
    CHECK(seen["declares"] == names && seen["slots"] == slots && seen["cloud"] == true && seen["consent_after"] == false);
    CHECK(seen["receives"] == Json::array({"models.consent_next", "models.consent_rank", "models.consent_convert",
                                           "models.consent_correct", "models.consent_remember", "models.consent_after",
                                           "models.consent_cloud", "models.consent_caret_note"}));

    bench.reply = "yes";
    Json done = bench.run({{"op", "confirm"}, {"id", "own"}});
    CHECK(done["result"]["asked"] == true && done["result"]["after"] == true);
    CHECK(bench.questions.size() == 1);
    const Json texts = Json::parse(read(std::string(ZHIYI_UI_DIR) + "/ui.en-US.json"));
    for (const Json& key : seen["receives"]) {
        CHECK(bench.questions[0].message.find(texts.at(key.get<std::string>()).get<std::string>()) != std::string::npos);
    }
    CHECK(bench.ask({{"op", "list"}})["plugins"][0]["after_recorded"] == true);
    CHECK(bench.run({{"op", "inspect"}, {"id", "own"}})["result"]["consent_after"] == true);

    // Every slot goes with the plugin.
    bench.apply(R"({"plugins":{"enable":true,"convert":"own","correct":"own","remember":"own","advanced_rank":"own","advanced_next":"own"}})");
    CHECK(bench.run({{"op", "delete"}, {"id", "own"}}).at("state") == "done");
    CHECK(bench.plugins.convert.empty() && bench.plugins.correct.empty() && bench.plugins.remember.empty());
    CHECK(bench.plugins.advanced_rank.empty() && bench.plugins.advanced_next.empty());
}

// A consent that does not name the text after the caret holds for everything else.
void test_after_the_caret() {
    Bench bench;
    bench.world.add("words", manifest("words", "", {"next"}));
    bench.reply = "yes";
    CHECK(bench.run({{"op", "confirm"}, {"id", "words"}}).at("state") == "done");
    forget_after(bench.world, "words");

    Json seen = bench.run({{"op", "inspect"}, {"id", "words"}})["result"];
    CHECK(seen["consent"] == "granted" && seen["consent_after"] == false);
    Json done = bench.run({{"op", "confirm"}, {"id", "words"}});
    CHECK(done["result"]["asked"] == false && done["result"]["after"] == false && bench.questions.size() == 1);
    CHECK(bench.error_of({{"op", "confirm"}, {"id", "words"}, {"after", 1}}) == "bad_request");

    // Chosen for 高级联想: asked again. No leaves the old consent.
    bench.reply = "no";
    done = bench.run({{"op", "confirm"}, {"id", "words"}, {"after", true}});
    CHECK(done.at("error") == "declined" && bench.questions.size() == 2);
    seen = bench.run({{"op", "inspect"}, {"id", "words"}})["result"];
    CHECK(seen["consent"] == "granted" && seen["consent_after"] == false);
    bench.reply = "yes";
    done = bench.run({{"op", "confirm"}, {"id", "words"}, {"after", true}});
    CHECK(done["result"]["asked"] == true && done["result"]["after"] == true && bench.questions.size() == 3);
    done = bench.run({{"op", "confirm"}, {"id", "words"}, {"after", true}});
    CHECK(done["result"]["asked"] == false && bench.questions.size() == 3);

    // In use there already: asked without being told ("reload" on the Models page).
    forget_after(bench.world, "words");
    bench.apply(R"({"plugins":{"enable":true,"advanced_next":"words"}})");
    done = bench.run({{"op", "confirm"}, {"id", "words"}});
    CHECK(done["result"]["asked"] == true && bench.questions.size() == 4);
}

// The status the settings program shows: what is wrong with a plugin, for each place it is chosen for.
void test_trouble_in_the_status() {
    Bench bench;
    bench.world.add("own", manifest("own", "", {"next", "convert"}));
    const auto status = [&] { return bench.ask({{"op", "status"}})["plugins"].value("own", Json::object()); };
    bench.apply(R"({"plugins":{"enable":true,"convert":"own","advanced_next":"own"}})");
    CHECK(wait_until([&] { return status().value("trouble", Json()) == Json{{"advanced_next", "stopped"}, {"convert", "stopped"}}; }));
    bench.reply = "yes";
    CHECK(bench.run({{"op", "confirm"}, {"id", "own"}}).at("state") == "done");
    CHECK(wait_until([&] { return bench.host->usable(Capability::kConvert) && !status().contains("trouble"); }));

    const auto ask = [&](const std::string& input) {
        plugin::ConvertRequest request;
        request.plugin = bench.host->identity(Capability::kConvert);
        request.scheme = "pinyin";
        request.script = "hans";
        request.input = input;
        std::atomic<bool> answered{false};
        CHECK(bench.host->convert(request, milliseconds(10000), [&](plugin::TextResult) { answered = true; }));
        CHECK(wait_until([&] { return answered.load(); }));
    };
    ask("!error:-32020");
    CHECK(wait_until([&] { return status().value("trouble", Json()) == Json{{"convert", "key"}}; }));
    CHECK(!status().value("last_error", "").empty());
    ask("ni hao");
    CHECK(wait_until([&] { return !status().contains("trouble") && status().value("last_error", "x").empty(); }));
    bench.host->answer_unused(Capability::kConvert, bench.host->identity(Capability::kConvert));
    CHECK(wait_until([&] {
        return status().value("unused", Json()) == Json{{"convert", {{"count", 1}, {"reason", "did not match the keys"}}}};
    }));
}

}  // namespace

int main() {
    test_nothing_before_the_yes();
    test_open_question();
    test_voice();
    test_import_replace_delete();
    test_paused_choice();
    test_old_archive();
    test_left_out_files_are_not_installed();
    test_slow_to_leave();
    test_refusals();
    test_own_model();
    test_after_the_caret();
    test_trouble_in_the_status();
    std::puts("plugin_admin_test: ok");
    return 0;
}
