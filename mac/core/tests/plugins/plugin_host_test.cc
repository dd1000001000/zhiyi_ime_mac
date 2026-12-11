// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The real model plugin host over a made-up plugin (fake_plugin.cc): what each capability gets
// back, what a plugin's process finds itself in, crashes, hangs, floods, a plugin and what it
// started ending with the host or with the whole process, and what the host refuses. The program
// lies in PluginTest.app/Contents/MacOS beside zhiyi-plugin-guard in Helpers and is signed with
// the hardened runtime, as the input method is: without that no plugin runs (zhiyi/plugin.h).

#include "plugin_test_support.h"

#include <ApplicationServices/ApplicationServices.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/wait.h>

#include <algorithm>
#include <atomic>
#include <cstdio>
#include <cstring>
#include <future>
#include <set>
#include <vector>

#include <zhiyi/paths.h>
#include <zhiyi/plugin.h>

#include "plugin_host.h"

extern char** environ;

namespace {

using namespace plugin_test;
namespace plugin = cxxime::plugin;
using plugin::Capability;
using plugin::Status;
using std::chrono::milliseconds;
using Clock = std::chrono::steady_clock;

Json fake_manifest(const std::string& mode, std::initializer_list<const char*> capabilities,
                   Json env = Json::object()) {
    env["FAKE_MODE"] = mode;
    Json list = Json::array();
    for (const char* capability : capabilities) list.push_back(capability);
    return {{"protocol", 0},
            {"name", "fake " + mode},
            {"version", "1"},
            {"command", {FAKE_PLUGIN}},
            {"capabilities", list},
            {"env", env}};
}

plugin::HostOptions options_for(const World& world) {
    plugin::HostOptions options;
    options.plugins_dir = world.plugins;
    options.consent_path = world.consent;
    options.status_path = world.status;
    options.data_dir = world.data;
    options.client_version = "test";
    options.restart_backoff = {milliseconds(10), milliseconds(10), milliseconds(10)};
    options.stop_grace = milliseconds(500);
    options.status_interval = milliseconds(0);
    options.min_translate_timeout = milliseconds(0);
    return options;
}

cxxime::Config::PluginsConfig choose(const std::string& next, const std::string& rank = "",
                                     const std::string& compose = "", const std::string& translate = "",
                                     const std::string& voice = "", int generation = 0) {
    cxxime::Config::PluginsConfig config;
    config.enable = true;
    config.next = next;
    config.rank = rank;
    config.compose = compose;
    config.translate = translate;
    config.voice = voice;
    config.generation = generation;
    return config;
}

std::string status_of(const plugin::Host& host, const std::string& id, const char* member) {
    const Json status = Json::parse(host.status_json(), nullptr, false);
    if (!status.is_object() || !status.contains(id)) return {};
    return status[id].value(member, std::string());
}

plugin::NextResult next(plugin::Host& host, const std::string& context = "你好") {
    plugin::NextRequest request;
    request.lang = "zh";
    request.context = context;
    return host.next_blocking(request);
}

plugin::RankRequest rank_request() {
    plugin::RankRequest request;
    request.input = "nihao";
    request.pinyin = "ni'hao";
    request.context = "上文";
    request.candidates = {{"你好", false}, {"拟好", false}};
    return request;
}

// A next-words request while the plugin is still starting is not kept waiting: asked until answered.
bool answered(plugin::Host& host) {
    Status last = Status::kUnavailable;
    if (wait_until([&] { return (last = next(host).status) == Status::kOk; })) return true;
    std::fprintf(stderr, "no answer (status %d): %s\n", static_cast<int>(last), host.status_json().c_str());
    return false;
}

bool alive(pid_t pid) { return pid > 1 && kill(pid, 0) == 0; }

Json report_of(const std::string& path) {
    CHECK(wait_until([&] { return fs::exists(path); }));
    return Json::parse(read(path));
}

// The argument and environment strings the kernel holds for `pid` (KERN_PROCARGS2).
bool process_strings(pid_t pid, std::vector<std::string>* arguments, std::vector<std::string>* variables) {
    int mib[3] = {CTL_KERN, KERN_PROCARGS2, pid};
    std::size_t size = 0;
    if (sysctl(mib, 3, nullptr, &size, nullptr, 0) != 0 || size < sizeof(int)) return false;
    std::vector<char> data(size);
    if (sysctl(mib, 3, data.data(), &size, nullptr, 0) != 0) return false;
    int count = 0;
    std::memcpy(&count, data.data(), sizeof(count));
    const char* at = data.data() + sizeof(count);
    const char* end = data.data() + size;
    at += strnlen(at, static_cast<std::size_t>(end - at));  // the executable's path
    while (at < end && *at == '\0') ++at;
    for (int i = 0; i < count && at < end; ++i) {
        arguments->emplace_back(at);
        at += arguments->back().size() + 1;
    }
    while (at < end && *at != '\0') {
        variables->emplace_back(at);
        at += variables->back().size() + 1;
    }
    return true;
}

pid_t start(const std::vector<std::string>& arguments, const std::vector<std::string>& extra_environment,
            int* output = nullptr) {
    std::vector<char*> argv, envp;
    for (const auto& argument : arguments) argv.push_back(const_cast<char*>(argument.c_str()));
    argv.push_back(nullptr);
    for (char** entry = environ; *entry; ++entry) envp.push_back(*entry);
    for (const auto& entry : extra_environment) envp.push_back(const_cast<char*>(entry.c_str()));
    envp.push_back(nullptr);
    int ends[2] = {-1, -1};
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    if (output) {
        CHECK(pipe(ends) == 0);
        posix_spawn_file_actions_adddup2(&actions, ends[1], 1);
        posix_spawn_file_actions_addclose(&actions, ends[0]);
        posix_spawn_file_actions_addclose(&actions, ends[1]);
    }
    pid_t pid = 0;
    CHECK(posix_spawn(&pid, argv[0], &actions, nullptr, argv.data(), envp.data()) == 0);
    posix_spawn_file_actions_destroy(&actions);
    if (output) {
        close(ends[1]);
        *output = ends[0];
    }
    return pid;
}

// ---- the capabilities ----

void test_capabilities() {
    World world;
    world.add("all", fake_manifest("", {"next", "rank", "compose", "translate"}));
    Json final_voice = fake_manifest("", {"voice"});
    final_voice["voice"] = {{"mode", "final"}};
    world.add("ear", final_voice);
    world.confirm("all");
    world.confirm("ear");

    plugin::Host host(options_for(world));
    host.configure(choose("all", "all", "all", "all", "ear"));

    CHECK(answered(host));
    const plugin::NextResult words = next(host);
    CHECK(words.status == Status::kOk);
    CHECK((words.words == std::vector<std::string>{"好的", "不错"}));

    const plugin::RankResult ranked = host.rank_blocking(rank_request());
    CHECK(ranked.status == Status::kOk && ranked.scores.size() == 2 && ranked.scores[1] == 1.0);

    const plugin::RankResult composed = host.compose_blocking(rank_request());
    CHECK(composed.status == Status::kOk && composed.sentences.size() == 1);
    CHECK(composed.sentences[0].text == "插件写的句子");

    std::promise<plugin::TranslateResult> translated;
    plugin::TranslateRequest page;
    page.items = {{"苹果", "zh", "en"}};
    CHECK(host.translate(page, milliseconds(5000),
                         [&](plugin::TranslateResult result) { translated.set_value(std::move(result)); }));
    const plugin::TranslateResult gloss = translated.get_future().get();
    CHECK(gloss.outcome.status == Status::kOk && gloss.translations.size() == 1 && gloss.translations[0]);
    CHECK(gloss.translations[0]->gloss.text == "T:苹果");

    CHECK(wait_until([&] { return host.usable(Capability::kVoice); }));
    plugin::VoiceManifest voice;
    const plugin::Ticket hold = host.hold(&voice);
    CHECK(hold != 0 && voice.plugin_id == "ear");
    std::vector<float> samples(1600, 0.25f);
    plugin::VoiceRecognizeRequest recording;
    recording.hold = hold;
    recording.body = plugin::voice_recognize_body(samples.data(), samples.size(), "auto", std::nullopt, "user");
    recording.ended = Clock::now();
    recording.ready_by = Clock::now() + std::chrono::seconds(20);
    recording.budget = std::chrono::seconds(20);
    std::promise<plugin::VoiceResult> heard;
    CHECK(host.voice_recognize(std::move(recording),
                               [&](plugin::VoiceResult result) { heard.set_value(std::move(result)); }));
    const plugin::VoiceResult text = heard.get_future().get();
    CHECK(text.outcome.status == Status::kOk && text.text == "heard 1600");
    host.release(hold);

    const Json status = Json::parse(host.status_json());
    CHECK(status["all"].value("state", "") == "running");
    CHECK(wait_until([&] { return fs::exists(world.status); }));
    host.stop();
}

void test_voice_stream(const char* mode) {
    World world;
    Json manifest = fake_manifest(mode, {"voice"});
    manifest["voice"] = {{"mode", "stream"}};
    world.add("stream", manifest);
    world.confirm("stream");
    plugin::HostOptions options = options_for(world);
    options.notification_flood = milliseconds(200);
    // Under the size of one of the flood's messages, so none of them ever fits (a message that fits
    // starts the flood's time anew).
    if (std::string(mode) == "flood") options.notification_rate = 100;
    plugin::Host host(options);
    host.configure(choose("", "", "", "", "stream"));
    CHECK(wait_until([&] { return host.usable(Capability::kVoice); }));
    const plugin::Ticket hold = host.hold(nullptr);
    CHECK(hold != 0);

    plugin::VoiceStreamRequest request;
    request.hold = hold;
    request.language = "auto";
    request.begin_by = Clock::now() + std::chrono::seconds(20);
    std::promise<plugin::VoiceResult> done;
    std::atomic<bool> ended{false};
    plugin::Ticket session = 0;
    CHECK(host.voice_stream_begin(request,
                                  [&](plugin::VoiceResult result) {
                                      ended = true;
                                      done.set_value(std::move(result));
                                  },
                                  &session));
    const std::vector<float> samples(1600, 0.1f);
    const bool flood = std::string(mode) == "flood";
    bool partial = false;
    for (int i = 0; i < 40 && !(flood && ended); ++i) {
        host.voice_stream_audio(session, samples.data(), samples.size(), true);
        std::this_thread::sleep_for(milliseconds(25));
        if (const auto text = host.voice_partial(session)) partial = partial || !text->empty();
        if (!flood && i >= 4 && partial) break;
    }
    host.voice_stream_end(session, Clock::now(), std::chrono::seconds(20), "user");
    const plugin::VoiceResult result = done.get_future().get();
    if (flood) {
        // The process is restarted for flooding; the session fails with it.
        CHECK(result.outcome.status == Status::kFailed && result.outcome.cause == plugin::Cause::kProcessFailed);
    } else {
        CHECK(partial);
        CHECK(result.outcome.status == Status::kOk && result.text.rfind("streamed ", 0) == 0);
        CHECK(result.text != "streamed 0");
    }
    host.release(hold);
    host.stop();
}

// ---- what the plugin's process finds itself in ----

void test_environment_and_responsibility() {
    World world;
    const std::string report = world.temp.path + "/report.json";
    world.add("look", fake_manifest("", {"next"}, {{"FAKE_REPORT", report}}));
    world.confirm("look");
    setenv("ZHIYI_TEST_SECRET", "not for plugins", 1);
    // A descriptor of ours that is not close-on-exec must not reach the plugin either.
    const int leaked = open("/dev/null", O_RDONLY);
    CHECK(leaked >= 0);
    plugin::Host host(options_for(world));
    host.configure(choose("look"));
    CHECK(answered(host));
    const Json seen = report_of(report);
    close(leaked);

    const pid_t pid = seen["pid"].get<pid_t>();
    const pid_t guard = seen["ppid"].get<pid_t>();
    // The one thing that keeps our privacy grants from the plugin: it is responsible for itself,
    // while the guard still answers to whoever answers for this process.
    CHECK(seen["responsible"].get<pid_t>() == pid);
    CHECK(seen["parent_responsible"].get<pid_t>() != pid);
    CHECK(seen["pgid"].get<pid_t>() == pid);
    CHECK(seen["fds"] == Json::array({0, 1, 2}));
    CHECK(seen["cwd"] == world.plugins + "/look");
    const std::set<std::string> allowed = {
        "HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "__CF_USER_TEXT_ENCODING",
        "PATH", "PYTHONUTF8", "PYTHONUNBUFFERED", "PYTHONPYCACHEPREFIX", "FAKE_MODE", "FAKE_REPORT"};
    for (const auto& item : seen["env"].items()) {
        if (!allowed.count(item.key())) {
            std::fprintf(stderr, "unexpected variable: %s\n", item.key().c_str());
            CHECK(false);
        }
    }
    CHECK(seen["env"]["PATH"] == plugin::kProgramSearchPath);
    CHECK(seen["env"]["PYTHONPYCACHEPREFIX"] == world.data + "/look/pycache");

    // Nothing of the package reaches the guard, which keeps our responsibility.
    std::vector<std::string> arguments, variables;
    CHECK(process_strings(guard, &arguments, &variables));
    CHECK(arguments == std::vector<std::string>{"zhiyi-plugin-guard"});
    CHECK(variables.empty() || variables.front().find('=') == std::string::npos);

    if (CGPreflightScreenCaptureAccess()) {
        CHECK(seen["screen"] == 0);
        std::printf("  a grant of this process (screen recording) is not the plugin's\n");
    } else {
        std::printf("  NOT COMPARED: this process holds no screen recording grant to look for in the plugin\n");
    }

    host.stop();
    CHECK(wait_until([&] { return !alive(pid) && !alive(guard); }));
}

// ---- failures ----

void test_crash_and_give_up() {
    World world;
    world.add("crash", fake_manifest("crash", {"next"}));
    world.confirm("crash");
    plugin::Host host(options_for(world));
    host.configure(choose("crash"));
    for (int i = 0; i < 3; ++i) {
        CHECK(wait_until([&] { return host.usable(Capability::kNext); }));
        const plugin::NextResult result = next(host);
        CHECK(result.status == Status::kFailed || result.status == Status::kUnavailable);
        std::this_thread::sleep_for(milliseconds(50));
    }
    CHECK(wait_until([&] {
        next(host);
        return status_of(host, "crash", "state") == "disabled";
    }));
    CHECK(status_of(host, "crash", "last_error").find("exited (code 3)") != std::string::npos);
    // "Reload plugins" forgets the crashes.
    host.configure(choose("crash", "", "", "", "", 1));
    CHECK(wait_until([&] { return status_of(host, "crash", "state") != "disabled"; }));
}

void expect_failure(const std::string& mode, const std::function<void(plugin::HostOptions&)>& adjust,
                    const std::string& error) {
    World world;
    world.add("bad", fake_manifest(mode, {"next"}));
    world.confirm("bad");
    plugin::HostOptions options = options_for(world);
    options.restart_backoff = {std::chrono::seconds(60)};
    adjust(options);
    plugin::Host host(options);
    host.configure(choose("bad"));
    const auto began = Clock::now();
    const plugin::NextResult result = next(host);
    CHECK(result.status == Status::kFailed || result.status == Status::kUnavailable);
    CHECK(Clock::now() - began < std::chrono::seconds(8));
    CHECK(wait_until([&] { return !status_of(host, "bad", "last_error").empty(); }));
    if (status_of(host, "bad", "last_error").find(error) == std::string::npos) {
        std::fprintf(stderr, "%s: %s\n", mode.c_str(), status_of(host, "bad", "last_error").c_str());
        CHECK(false);
    }
    const auto stopping = Clock::now();
    host.stop();
    CHECK(Clock::now() - stopping < std::chrono::seconds(5));
}

void test_failures() {
    expect_failure("hang", [](plugin::HostOptions& o) { o.call_timeout = milliseconds(500); }, "");
    expect_failure("hang_start", [](plugin::HostOptions& o) { o.start_timeout = milliseconds(500); }, "");
    expect_failure("exit_start", [](plugin::HostOptions&) {}, "code 7");
    expect_failure("long_line", [](plugin::HostOptions& o) { o.max_line = 64 * 1024; }, "");
    // No guard where it should be: nothing is started another way.
    expect_failure("", [](plugin::HostOptions& o) { o.guard_path = "/nonexistent/zhiyi-plugin-guard"; },
                   "guard cannot be started");
    // A guard that is not one: no answer, no plugin.
    expect_failure("", [](plugin::HostOptions& o) { o.guard_path = "/usr/bin/true"; }, "did not answer");
}

void test_unavailable_starts_nothing() {
    World world;
    const std::string report = world.temp.path + "/report.json";
    world.add("never", fake_manifest("", {"next"}, {{"FAKE_REPORT", report}}));
    world.confirm("never");
    plugin::HostOptions options = options_for(world);
    options.available = false;
    plugin::Host host(options);
    host.configure(choose("never"));
    CHECK(!host.selected(Capability::kNext) && !host.usable(Capability::kNext));
    CHECK(next(host).status == Status::kUnavailable);
    std::this_thread::sleep_for(milliseconds(200));
    CHECK(!fs::exists(report));
}

void test_noisy_log_and_links() {
    World world;
    world.add("noisy", fake_manifest("noisy", {"next"}));
    world.confirm("noisy");
    plugin::HostOptions options = options_for(world);
    options.log_cap = 64 * 1024;
    const std::string log = world.data + "/noisy/plugin.log";
    {
        plugin::Host host(options);
        host.configure(choose("noisy"));
        CHECK(answered(host));
        CHECK(next(host).status == Status::kOk);
        CHECK(wait_until([&] { return fs::exists(log) && fs::file_size(log) > 0; }));
        std::this_thread::sleep_for(milliseconds(200));
        CHECK(fs::file_size(log) <= options.log_cap);
        struct stat info;
        CHECK(stat(log.c_str(), &info) == 0 && (info.st_mode & 0777) == 0600);
    }

    // What a plugin can plant in its data folder is never written through, appended to or removed.
    const std::string outside = world.temp.path + "/outside";
    write(outside + "/victim", "keep me");
    const auto start_once = [&] {
        plugin::Host host(options);
        host.configure(choose("noisy"));
        CHECK(answered(host));
        std::this_thread::sleep_for(milliseconds(200));
        host.stop();
    };
    // plugin.log as a link, and as a second name of another file.
    fs::remove(log);
    fs::create_symlink(outside + "/victim", log);
    fs::create_directory_symlink(outside, world.data + "/noisy/voice-tmp");
    start_once();
    CHECK(read(outside + "/victim") == "keep me");
    fs::remove(log);
    CHECK(link((outside + "/victim").c_str(), log.c_str()) == 0);
    start_once();
    CHECK(read(outside + "/victim") == "keep me");
    // The plugin's data folder itself, and plugin-data, as links.
    fs::remove_all(world.data + "/noisy");
    fs::create_directory_symlink(outside, world.data + "/noisy");
    start_once();
    CHECK(!fs::exists(outside + "/plugin.log") && !fs::exists(outside + "/pycache"));
    fs::remove_all(world.data);
    fs::create_directory_symlink(outside, world.data);
    start_once();
    CHECK(!fs::exists(outside + "/noisy") && read(outside + "/victim") == "keep me");
}

// ---- consent ----

void test_consent() {
    World world;
    const std::string record = world.temp.path + "/record";
    world.add("p", fake_manifest("", {"next"}, {{"FAKE_RECORD", record}}));
    {
        plugin::Host host(options_for(world));
        host.configure(choose("p"));
        CHECK(next(host).status == Status::kUnavailable);
        CHECK(wait_until([&] { return status_of(host, "p", "state") == "needs_consent"; }));
        CHECK(!fs::exists(record));
    }
    world.confirm("p");
    {
        plugin::Host host(options_for(world));
        host.configure(choose("p"));
        CHECK(answered(host));
    }
    // Any change of the folder: confirm again. Mac metadata files are no change.
    write(world.plugins + "/p/.DS_Store", "finder");
    write(world.plugins + "/p/._plugin.json", "metadata");
    {
        plugin::Host host(options_for(world));
        host.configure(choose("p"));
        CHECK(answered(host));
    }
    write(world.plugins + "/p/new.py", "print()");
    {
        plugin::Host host(options_for(world));
        host.configure(choose("p"));
        CHECK(next(host).status == Status::kUnavailable);
        CHECK(wait_until([&] { return status_of(host, "p", "state") == "needs_consent"; }));
    }
    // plugin.json swapped between the host reading it and reading the folder: what was confirmed
    // would be hashed and another command run.
    world.confirm("p");
    const std::string confirmed = read(world.plugins + "/p/plugin.json");
    const std::string swapped = fake_manifest("", {"next"}, {{"SWAPPED", "1"}}).dump();
    write(world.plugins + "/p/plugin.json", swapped);
    plugin::HostOptions options = options_for(world);
    options.package_digest = [&](const std::filesystem::path& folder, const std::function<bool()>& stop) {
        write(world.plugins + "/p/plugin.json", confirmed);
        return cxxime::plugin_package_digest(folder, stop);
    };
    fs::remove(record);
    plugin::Host host(options);
    host.configure(choose("p"));
    CHECK(wait_until([&] { return status_of(host, "p", "last_error").find("changed while") != std::string::npos; }));
    CHECK(!fs::exists(record));
}

// The calls the key path makes return at once while the host is busy reading a large folder.
void test_callers_never_wait() {
    World world;
    world.add("slow", fake_manifest("", {"next", "rank"}));
    world.confirm("slow");
    plugin::HostOptions options = options_for(world);
    std::atomic<bool> reading{false};
    options.package_digest = [&](const std::filesystem::path& folder, const std::function<bool()>& stop) {
        reading = true;
        for (int i = 0; i < 300 && !stop(); ++i) std::this_thread::sleep_for(milliseconds(10));
        return cxxime::plugin_package_digest(folder, stop);
    };
    plugin::Host host(options);
    host.configure(choose("slow", "slow"));
    plugin::NextRequest request;
    request.lang = "zh";
    request.context = "你";
    CHECK(wait_until([&] { return host.usable(Capability::kNext); }));
    host.next(request, [](plugin::NextResult) {});
    CHECK(wait_until([&] { return reading.load(); }));
    const auto began = Clock::now();
    host.selected(Capability::kNext);
    host.usable(Capability::kNext);
    host.ready(Capability::kNext);
    host.next(request, [](plugin::NextResult) {});
    host.rank(rank_request(), [](plugin::RankResult) {});
    CHECK(Clock::now() - began < milliseconds(100));
    // And a stop does not wait for the reading to finish.
    const auto stopping = Clock::now();
    host.stop();
    CHECK(Clock::now() - stopping < milliseconds(1500));
}

int open_descriptors() {
    int count = 0;
    for (int fd = 0; fd < 1024; ++fd) {
        if (fcntl(fd, F_GETFD) >= 0) ++count;
    }
    return count;
}

void test_start_and_stop_repeatedly() {
    World world;
    world.add("p", fake_manifest("", {"next"}));
    world.confirm("p");
    plugin::Host host(options_for(world));
    host.configure(choose("p"));
    CHECK(answered(host));
    const int before = open_descriptors();
    for (int generation = 1; generation <= 40; ++generation) {
        host.configure(choose("p", "", "", "", "", generation));
        CHECK(answered(host));
    }
    host.configure(choose("p", "", "", "", "", 41));
    CHECK(answered(host));
    CHECK(open_descriptors() <= before + 2);
}

// ---- the end of the plugin ----

struct Family {
    pid_t plugin = 0, guard = 0, group_child = 0, session_child = 0;
    explicit Family(const Json& report)
        : plugin(report["pid"]), guard(report["ppid"]), group_child(report["group_child"]),
          session_child(report["session_child"]) {}
    bool any_alive() const { return alive(plugin) || alive(guard) || alive(group_child) || alive(session_child); }
    bool all_alive() const { return alive(plugin) && alive(guard) && alive(group_child) && alive(session_child); }
};

Json family_manifest(const std::string& report) {
    return fake_manifest("", {"next"}, {{"FAKE_REPORT", report}, {"FAKE_CHILDREN", "1"}});
}

void test_stop_ends_descendants() {
    World world;
    const std::string report = world.temp.path + "/report.json";
    world.add("family", family_manifest(report));
    world.confirm("family");
    plugin::Host host(options_for(world));
    host.configure(choose("family"));
    CHECK(answered(host));
    const Family family(report_of(report));
    CHECK(family.all_alive());
    host.stop();
    CHECK(wait_until([&] { return !family.any_alive(); }));
}

void test_guard_signalled() {
    World world;
    const std::string report = world.temp.path + "/report.json";
    world.add("family", family_manifest(report));
    world.confirm("family");
    plugin::Host host(options_for(world));
    host.configure(choose("family"));
    for (const int signal_number : {SIGTERM, SIGKILL}) {
        fs::remove(report);
        CHECK(answered(host));
        const Family family(report_of(report));
        CHECK(family.all_alive());
        kill(family.guard, signal_number);
        // SIGTERM (the installer's): the guard ends it all. SIGKILL of the guard: the host ends the
        // plugin and its group; what left the group is nobody's then.
        CHECK(wait_until([&] { return !alive(family.plugin) && !alive(family.group_child); }));
        if (signal_number == SIGTERM) CHECK(wait_until([&] { return !alive(family.session_child); }));
        kill(family.session_child, SIGKILL);
    }
}

// The input method is killed without notice: nothing of its plugin stays.
void test_orphans(const std::string& self) {
    World world;
    const std::string report = world.temp.path + "/report.json";
    world.add("family", family_manifest(report));
    world.confirm("family");
    const pid_t child = start({self, "--host", world.temp.path}, {});
    const Family family(report_of(report));
    CHECK(family.all_alive());
    CHECK(kill(child, SIGKILL) == 0);
    int status = 0;
    CHECK(waitpid(child, &status, 0) == child);
    CHECK(wait_until([&] { return !family.any_alive(); }));
}

int run_host(const std::string& root) {
    plugin::HostOptions options;
    options.plugins_dir = root + "/plugins";
    options.consent_path = root + "/local/plugin_consent.json";
    options.status_path = root + "/local/plugin_status.json";
    options.data_dir = root + "/local/plugin-data";
    plugin::Host host(options);
    host.configure(choose("family"));
    answered(host);
    for (;;) pause();
}

// What `csrutil status` says of System Integrity Protection, its first line; "" when it cannot be run.
std::string integrity_protection_status() {
    FILE* pipe = popen("/usr/bin/csrutil status 2>/dev/null", "r");
    if (!pipe) return "";
    char line[256] = {};
    const bool read = std::fgets(line, sizeof line, pipe) != nullptr;
    pclose(pipe);
    std::string status = read ? line : "";
    while (!status.empty() && (status.back() == '\n' || status.back() == '\r')) status.pop_back();
    return status;
}

// The reason a plugin is kept apart at all: the loader's variables put nobody's code into a program
// with the hardened runtime, which this one is. macOS holds that only while System Integrity
// Protection is on; with it off (GitHub's hosted runners) the last check says nothing about us and
// is left out. Any other status keeps it.
void test_hardened_program_takes_no_library(const std::string& self) {
    World world;
    const std::string marker = world.temp.path + "/injected";
    const std::vector<std::string> environment = {"DYLD_INSERT_LIBRARIES=" INJECT_LIBRARY,
                                                  "INJECT_MARKER=" + marker};
    int status = 0;
    // The control: a program without it takes the library.
    pid_t child = start({FAKE_PLUGIN}, {environment[0], environment[1], "FAKE_MODE=exit_start"});
    CHECK(waitpid(child, &status, 0) == child);
    CHECK(fs::exists(marker));
    fs::remove(marker);
    child = start({self, "--nothing"}, environment);
    CHECK(waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 0);
    const std::string protection = integrity_protection_status();
    std::printf("%s\n", protection.empty() ? "csrutil status: no answer" : protection.c_str());
    if (protection == "System Integrity Protection status: disabled.") {
        std::printf("NOT CHECKED here: the hardened runtime refuses no library while protection is off\n");
        return;
    }
    CHECK(!fs::exists(marker));
}

}  // namespace

int main(int argc, char** argv) {
    const std::string self = zhiyi::platform::executable_path();
    if (argc > 2 && std::strcmp(argv[1], "--host") == 0) return run_host(argv[2]);
    if (argc > 1 && std::strcmp(argv[1], "--nothing") == 0) return 0;
    const zhiyi::platform::PluginBarrier barrier = zhiyi::platform::plugin_barrier();
    if (barrier == zhiyi::platform::PluginBarrier::kNoDisclaim) {
        std::printf("SKIPPED: this macOS cannot start a plugin responsible for itself; plugins stay off here\n");
        return 77;
    }
    // Anything else missing is a mistake in how this test was built.
    CHECK(barrier == zhiyi::platform::PluginBarrier::kNone);
    setvbuf(stdout, nullptr, _IONBF, 0);
    const auto run = [](const char* name, const std::function<void()>& test) {
        const auto began = Clock::now();
        test();
        std::printf("%-40s ok (%lld ms)\n", name,
                    static_cast<long long>(std::chrono::duration_cast<milliseconds>(Clock::now() - began).count()));
    };
    run("capabilities", test_capabilities);
    run("voice stream", [] { test_voice_stream(""); });
    run("voice stream flood", [] { test_voice_stream("flood"); });
    run("environment and responsibility", test_environment_and_responsibility);
    run("crash, give up, reload", test_crash_and_give_up);
    run("hang, long line, no guard", test_failures);
    run("unavailable starts nothing", test_unavailable_starts_nothing);
    run("noisy output, links in the data folder", test_noisy_log_and_links);
    run("consent", test_consent);
    run("callers never wait", test_callers_never_wait);
    run("start and stop repeatedly", test_start_and_stop_repeatedly);
    run("stop ends descendants", test_stop_ends_descendants);
    run("guard signalled", test_guard_signalled);
    run("process killed: no orphans", [&] { test_orphans(self); });
    run("hardened: no library injected", [&] { test_hardened_program_takes_no_library(self); });
    return 0;
}
