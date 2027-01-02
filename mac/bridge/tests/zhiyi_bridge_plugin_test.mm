// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Model plugins through the whole input method process: ZYBService over the real dictionaries, the
// real control socket, plugin host and guard, with the made-up plugin of mac/core/tests/plugins.
// A package is imported and confirmed as the settings program would ask for it (kPluginRequest),
// the question being answered by the test; then word choice, composition, translation, next words
// and (with ZHIYI_VOICE) voice input reach it, from a session that may use plugins and from no
// other. Then 混输 and 改错 with a plugin as the user's own model, also after the service has started again. The program lies in a made-up application signed with the hardened runtime, as the input
// method is. Everything is below a new folder in /private/tmp; nothing here opens a microphone, a
// window or the user's Trash.
//
// Not covered: the Swift side (the window: mac/ime/Tests/PluginConfirmationTests.swift), the real
// devices and recognizers, a signed and installed input method.
#import "ZYBInternal.h"

#import <CoreFoundation/CoreFoundation.h>

#include <signal.h>
#include <sys/stat.h>
#include <unistd.h>

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <functional>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

#include <json.hpp>

#include <cxxime/control_client.h>
#include <cxxime/data_path.h>
#include <zhiyi/plugin.h>
#include <zhiyi/vk_codes.h>

#include "miniz.h"
#include "plugin_manifest.h"

#if ZYB_TEST_VOICE
#include "fake_recognizers.h"
#include "service_world.h"
#include "voice_feature.h"
#endif

namespace {

namespace fs = std::filesystem;
using Json = nlohmann::json;

#define EXPECT(condition)                                                                     \
    do {                                                                                      \
        if (!(condition)) {                                                                   \
            std::printf("%s:%d: EXPECT failed: %s\n", __FILE__, __LINE__, #condition);        \
            std::fflush(nullptr);                                                             \
            std::_Exit(1);                                                                    \
        }                                                                                     \
    } while (0)

NSString* ns(const std::string& text) { return [NSString stringWithUTF8String:text.c_str()]; }
std::string str(NSString* text) { return text ? std::string(text.UTF8String) : std::string(); }

void write(const std::string& path, const std::string& bytes) {
    fs::create_directories(fs::path(path).parent_path());
    std::ofstream file(path, std::ios::binary | std::ios::trunc);
    file.write(bytes.data(), static_cast<std::streamsize>(bytes.size()));
    EXPECT(file.good());
}

std::string read(const std::string& path) {
    std::ifstream file(path, std::ios::binary);
    std::ostringstream out;
    out << file.rdbuf();
    return out.str();
}

#if ZYB_TEST_VOICE
fake::Microphone g_mic;
std::shared_ptr<voice_test::Environment> g_environment;
#endif

// One turn of the main thread.
void pump(double seconds = 0.002) {
    const auto end = std::chrono::steady_clock::now() + std::chrono::duration<double>(seconds);
    do {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.002, true);
#if ZYB_TEST_VOICE
        if (g_environment) g_environment->pump();
#endif
    } while (std::chrono::steady_clock::now() < end);
}

bool wait_for(const std::function<bool()>& condition, double seconds = 20) {
    const auto end = std::chrono::steady_clock::now() + std::chrono::duration<double>(seconds);
    while (!condition()) {
        if (std::chrono::steady_clock::now() > end) return false;
        pump();
    }
    return true;
}

// ---- The input method ----

struct Ime {
    std::string root;
    std::string data;
    std::string user;
    std::string socket_dir;
    std::string socket;
    std::string trash;
    std::string record;
    std::string report;
    ZYBService* service = nil;
    std::vector<ZYBPluginQuestion*> questions;
    // What a question gets: "yes", "no" or "later" (kept in `pending`).
    std::string answer = "no";
    void (^pending)(BOOL) = nil;
    int withdrawn = 0;

    void start(bool can_ask = true) {
        ZYBServiceConfiguration* config = [[ZYBServiceConfiguration alloc] init];
        config.dataDirectory = ns(data);
        config.userDataDirectory = ns(user);
        config.queryDeadlineMilliseconds = 0;
        config.backgroundRefresh = YES;
        config.controlChannel = @"dev";
        config.controlSocketDirectoryForTesting = ns(socket_dir);
        const std::string folder = trash;
        config.trashForTesting = ^BOOL(NSString* path) {
          static int serial = 0;
          const std::string from = str(path);
          std::error_code error;
          fs::rename(from, folder + "/" + std::to_string(++serial) + "-" + fs::path(from).filename().string(), error);
          return !error;
        };
#if ZYB_TEST_VOICE
        config.voiceDevices = [[ZYBVoiceDevices alloc] initWithFactory:zyb::make_voice_factory(
                                                                           [] {
                                                                               g_environment = std::make_shared<voice_test::Environment>();
                                                                               return g_environment;
                                                                           },
                                                                           g_mic.factory())];
#endif
        service = [[ZYBService alloc] init];
        NSError* error = nil;
        const BOOL started = [service startWithConfiguration:config error:&error];
        if (!started) std::printf("start failed: %s\n", error.localizedDescription.UTF8String);
        EXPECT(started);
        if (can_ask) {
            Ime* ime = this;
            service.pluginQuestionHandler = ^(ZYBPluginQuestion* question, void (^reply)(BOOL)) {
              EXPECT(NSThread.isMainThread);
              ime->questions.push_back(question);
              if (ime->answer == "later") {
                  ime->pending = reply;
              } else {
                  reply(ime->answer == "yes");
              }
            };
            service.pluginQuestionWithdrawn = ^{
              ++ime->withdrawn;
            };
        }
    }

    // As the settings program asks.
    Json control(const Json& request) {
        cxxime::ControlMessage response;
        unsigned long error = 0;
        const bool sent = cxxime::send_control_request(
            cxxime::ControlMessageType::kPluginRequest, request.dump(), cxxime::ControlMessageType::kPluginResult,
            &response, &error, 3000, socket, 20000);
        if (!sent) std::printf("control request %s: error %lu\n", request.dump().c_str(), error);
        EXPECT(sent);
        return Json::parse(std::string(response.payload.begin(), response.payload.end()));
    }
    Json run(const Json& request) {
        const Json started = control(request);
        if (started.at("ok") != true) std::printf("%s -> %s\n", request.dump().c_str(), started.dump().c_str());
        EXPECT(started.at("ok") == true);
        Json state;
        EXPECT(wait_for([&] {
            state = control({{"op", "job"}, {"job", started["job"]}});
            return state.at("state") != "running" && state.at("state") != "waiting";
        }));
        return state;
    }

    void patch(const std::string& json, const std::function<bool(const cxxime::Config&)>& applied) {
        EXPECT([service enqueueConfigPatch:ns(json)]);
        EXPECT(wait_for([&] {
            std::shared_ptr<const cxxime::Config> config = [service currentCore]->config();
            return config && applied(*config);
        }));
    }

    bool consented(const std::string& id) {
        return cxxime::plugin::read_consents(user + "local/plugin_consent.json").count(id) != 0;
    }
    // The methods the plugins were sent after `from` bytes of the record.
    int sent(const char* method, std::size_t from = 0) {
        const std::string all = read(record);
        const std::string wanted = std::string("\"method\":\"") + method + "\"";
        int count = 0;
        for (std::size_t at = all.find(wanted, from); at != std::string::npos; at = all.find(wanted, at + 1)) ++count;
        return count;
    }
    // The "params" of the newest request of `method`.
    Json last_params(const char* method) {
        std::istringstream lines(read(record));
        std::string line;
        Json params;
        while (std::getline(lines, line)) {
            const Json message = Json::parse(line, nullptr, false);
            if (message.is_object() && message.value("method", std::string()) == method) params = message["params"];
        }
        return params;
    }
    // Whether anything a person typed or said went to a plugin after `from`.
    bool content_sent(std::size_t from) {
        for (const char* method : {"rank", "compose", "next", "translate", "voice.recognize", "voice.begin", "voice.audio"}) {
            if (sent(method, from) != 0) return true;
        }
        return false;
    }
};

// ---- One client ----

struct Client {
    ZYBSession* session;
    ZYBVoiceKeys* voice_keys;
    double voice_time = 100;
    ZYBKeyResult* last = nil;
    int told = 0;
    std::string committed;

    explicit Client(ZYBService* service, ZYBClientCapabilities more = 0) {
        voice_keys = [[ZYBVoiceKeys alloc] initWithService:service];
        session = [service createSessionWithCapabilities:ZYBClientCapabilitySegmentedSelection |
                                                         ZYBClientCapabilitySegmentedPreeditPresentation |
                                                         ZYBClientCapabilityCandidateRefresh |
                                                         ZYBClientCapabilityNextWords |
                                                         ZYBClientCapabilityVoiceInput | ZYBClientCapabilityVoiceKey | more];
        EXPECT(session != nil);
        Client* client = this;
        session.candidatesDidChange = ^{
          ++client->told;
        };
        last = [session focusIn];
    }
    ~Client() { [session end]; }
    ZYBKeyResult* key(uint32_t vk) {
        const BOOL visible = last.composing && last.page.items.count > 0;
        ZYBKeyResult* down = nil;
        for (const BOOL up : {NO, YES}) {
            ZYBKeyResult* result = [session processKeyCode:vk
                                                 modifiers:static_cast<ZYBKeyModifiers>(0)
                                                   isKeyUp:up
                                    candidateWindowVisible:visible
                                     visibleCandidateCount:static_cast<uint32_t>(last.page.items.count)
                                              wasComposing:last.composing];
            committed += str(result.commitText);
            if (!up) down = result;
        }
        last = down;
        return down;
    }
    void type(const char* letters) {
        for (const char* p = letters; *p; ++p) key(static_cast<uint32_t>(toupper(*p)));
    }
    // The page as the shell shows it: fetched again when the engine says there is a better one,
    // and only then (a fetch asks the translator for the page anew).
    bool page_shows(const std::function<bool(ZYBCandidate*)>& wanted, double seconds = 15) {
        int seen = -1;
        return wait_for(
            [&] {
                if (told == seen) return false;
                seen = told;
                last = [session refreshCandidates];
                for (ZYBCandidate* item in last.page.items) {
                    if (wanted(item)) return true;
                }
                return false;
            },
            seconds);
    }
    void end_composition() {
        last = [session clearComposition];
        key(VK_ESCAPE);
    }
    // The voice key, as the shell gives it to the engine.
    void voice_key() {
        voice_time += 1;
        Client* client = this;
        [voice_keys keyDown:VK_F8
                  modifiers:static_cast<ZYBKeyModifiers>(0)
                   isRepeat:NO
                       time:voice_time
                       send:^ZYBVoiceState(uint32_t code) {
                         return client->key(code).voiceState;
                       }];
    }
    void box(const char* before) { EXPECT([session setContext:ns(before) textRead:YES newInputBox:NO]); }
};

std::string make_zip(const std::vector<std::pair<std::string, std::string>>& entries) {
    mz_zip_archive zip = {};
    EXPECT(mz_zip_writer_init_heap(&zip, 0, 0));
    for (const auto& [name, bytes] : entries) {
        EXPECT(mz_zip_writer_add_mem(&zip, name.c_str(), bytes.data(), bytes.size(), MZ_DEFAULT_COMPRESSION));
    }
    void* buffer = nullptr;
    std::size_t size = 0;
    EXPECT(mz_zip_writer_finalize_heap_archive(&zip, &buffer, &size));
    std::string out(static_cast<const char*>(buffer), size);
    mz_free(buffer);
    mz_zip_writer_end(&zip);
    return out;
}

Json package(const Ime& ime, const std::string& name, const Json& capabilities, const char* voice_mode) {
    Json manifest = {{"protocol", 0},
                     {"name", name},
                     {"version", "1"},
                     {"command", {FAKE_PLUGIN}},
                     {"capabilities", capabilities},
                     {"env",
                      {{"FAKE_RECORD", ime.record}, {"FAKE_REPORT", ime.report}, {"FAKE_CONNECT", ime.socket}}}};
    if (voice_mode) manifest["voice"] = {{"mode", voice_mode}, {"languages", {"auto"}}};
    return manifest;
}

// The settings program's part of an import: the file into .incoming, then the request.
void import(Ime& ime, const std::string& id, const Json& manifest) {
    write(ime.user + "plugins/.incoming/" + id + ".zip", make_zip({{"plugin.json", manifest.dump()}}));
    const Json done = ime.run({{"op", "import"}, {"file", id + ".zip"}});
    EXPECT(done.at("state") == "done" && done["result"]["id"] == id);
}

}  // namespace

// The window of 改错: only what it shows last.

@interface LastCorrection : NSObject <ZYBCorrectionPanel>
@property (nonatomic) ZYBCorrectionView* view;
@end
@implementation LastCorrection
- (void)openCorrectionAt:(ZYBCorrectionPlace*)place {
    self.view = nil;
}
- (void)showCorrection:(ZYBCorrectionView*)view {
    self.view = view;
}
- (void)hideCorrection {
}
@end

namespace {

// 混输 and 改错 written by the plugin "own".
void check_own_model(Ime& ime, bool works) {
    LastCorrection* panel = [[LastCorrection alloc] init];
    ime.service.correctionPanel = panel;
    Client client(ime.service, ZYBClientCapabilityLongText | ZYBClientCapabilityCorrection);
    EXPECT([client.session setPluginsAllowed:YES]);
    EXPECT([client.session setContext:@"" textRead:YES newInputBox:YES]);
    client.last = [client.session setLanguage:ZYBLanguageMixedTyping];
    EXPECT(client.last.imeStatus.mixedTyping);
    client.type("nihao");
    EXPECT(client.last.mixedView != nil);
    client.key(VK_TAB);
    EXPECT(wait_for([&] {
        client.last = [client.session refreshCandidates];
        ZYBMixedView* view = client.last.mixedView;
        return works ? [view.text isEqualToString:@"拟好"] && view.trouble.length == 0
                     : [view.trouble isEqualToString:@"⚠ own: plugin not running"];
    }));
    client.key(VK_ESCAPE);
    client.key(VK_ESCAPE);

    [client.session beginCorrectionWithRead:ZYBCorrectionReadText
                                       text:@"我以经到了"
                                 textBefore:@""
                                   textRect:NSZeroRect
                          clientWindowLevel:0];
    if (works) {
        EXPECT(wait_for([&] { return panel.view.canApply; }));
        EXPECT([panel.view.correctedText isEqualToString:@"<我以经到了>"]);
    } else {
        EXPECT(wait_for([&] { return [panel.view.noticeText isEqualToString:@"⚠ own: plugin not running"]; }));
    }
    [client.session closeCorrection];
    [client.session setLanguage:ZYBLanguageSimplified];
}

void run_own_model(Ime& ime) {
    Json manifest = package(ime, "own", {"convert", "correct", "remember", "next"}, nullptr);
    manifest["env"]["FAKE_CONVERT"] = Json{{"nihao", "拟好"}}.dump();
    manifest["cloud"] = true;
    import(ime, "own", manifest);
    const Json facts = ime.run({{"op", "inspect"}, {"id", "own"}})["result"];
    EXPECT(facts["slots"] == Json::array({"next", "convert", "correct", "remember", "advanced_next"}));
    EXPECT(facts["cloud"] == true && facts["consent_after"] == false);
    ime.patch(R"({"languages":{"cycle":["zh_hans","en","mixed"]},"playground":{"uni":{"enable":true,"correct":{"enable":true}}},)"
              R"("plugins":{"enable":true,"convert":"own","correct":"own"}})",
              [](const cxxime::Config& config) { return config.plugins.correct == "own" && config.uni.enable; });
    check_own_model(ime, false);  // not confirmed
    const Json listed = ime.control({{"op", "status"}});
    EXPECT(listed["plugins"]["own"]["trouble"] == (Json{{"convert", "stopped"}, {"correct", "stopped"}}));
    ime.answer = "yes";
    const Json done = ime.run({{"op", "confirm"}, {"id", "own"}, {"after", true}});
    EXPECT(done.at("state") == "done" && done["result"]["after"] == true);
    check_own_model(ime, true);
    // The next engine of the same process, as after a move of the data folder.
    [ime.service stop];
    ime.start();
    check_own_model(ime, true);
    EXPECT(ime.run({{"op", "delete"}, {"id", "own"}}).at("state") == "done");
    const auto config = [ime.service currentCore]->config();
    EXPECT(config->plugins.convert.empty() && config->plugins.correct.empty());
}

void run(Ime& ime) {
    ime.start();
#if ZYB_TEST_VOICE
    voice_test::install_models(cxxime::local_data_dir());
    ime.patch(R"({"voice":{"enable":true,"auto_stop_ms":0},"shortcuts":{"voice_input":"F8"}})",
              [](const cxxime::Config& config) { return config.voice_enable; });
    const Json capabilities = {"rank", "compose", "next", "translate", "voice"};
    const char* mode = "stream";
#else
    const Json capabilities = {"rank", "compose", "next", "translate"};
    const char* mode = nullptr;
#endif
    EXPECT(ime.control({{"op", "status"}}).at("available") == true);
    import(ime, "all", package(ime, "all", capabilities, mode));

    // Chosen, not confirmed: nothing is started.
    ime.patch(R"({"plugins":{"enable":true,"rank":"all","compose":"all","next":"all","translate":"all","voice":"all"}})",
              [](const cxxime::Config& config) { return config.plugins.enable && config.plugins.rank == "all"; });
    {
        Client client(ime.service);
        EXPECT([client.session setPluginsAllowed:YES]);
        client.box("你好");
        client.type("nihao");
        pump(0.5);
        client.key(VK_SPACE);
        pump(0.5);
        client.end_composition();
    }
    EXPECT(!fs::exists(ime.report) && !fs::exists(ime.record));

    // No, then yes.
    ime.answer = "no";
    EXPECT(ime.run({{"op", "confirm"}, {"id", "all"}}).at("error") == "declined");
    EXPECT(ime.questions.size() == 1 && !ime.consented("all") && !fs::exists(ime.report));
    ZYBPluginQuestion* question = ime.questions[0];
    EXPECT(!question.voice && str(question.pluginID) == "all" && str(question.program) == FAKE_PLUGIN);
    EXPECT(str(question.signatureState) == "adhoc");
    EXPECT(str(question.message).find(FAKE_PLUGIN) != std::string::npos);

    ime.answer = "yes";
    Json done = ime.run({{"op", "confirm"}, {"id", "all"}});
    EXPECT(done.at("state") == "done" && ime.consented("all"));
#if ZYB_TEST_VOICE
    EXPECT(done["result"]["voice_ack_needed"] == true);
    EXPECT(ime.run({{"op", "confirm_voice"}, {"id", "all"}}).at("state") == "done");
    EXPECT(ime.questions.back().voice && str(ime.questions.back().signatureState).empty());
#endif

    {
        Client client(ime.service);
        client.box("你好");
        // A terminal, or a shell that has not said what the client is: nothing.
        std::size_t from = read(ime.record).size();
        client.type("nihao");
        pump(0.5);
        client.key(VK_SPACE);
        pump(0.5);
        client.end_composition();
        EXPECT(!ime.content_sent(from));

        // Word choice, composition and translation of an ordinary box. The first request starts the
        // plugin's process; keys typed while it loads are not asked about.
        EXPECT([client.session setPluginsAllowed:YES]);
        client.box("你好");
        client.type("nihao");
        EXPECT(wait_for([&] { return ime.sent("initialize") > 0; }));
        pump(0.5);
        client.end_composition();
        client.box("你好");
        from = read(ime.record).size();
        client.type("shiyan");
        EXPECT(wait_for([&] { return ime.sent("rank", from) > 0; }));
#if ZYB_TEST_TRANSLATION
        EXPECT(client.page_shows([](ZYBCandidate* item) { return str(item.gloss).find("T:") != std::string::npos; }));
        EXPECT(ime.sent("translate", from) > 0);
#endif
        client.end_composition();
        client.box("你好");
        client.type("jintiantianqizhenhaowomenquwanba");
        // (A slow machine has asked about the shorter inputs too: wait for the whole one.)
        EXPECT(wait_for([&] {
            const Json params = ime.last_params("compose");
            return params.is_object() && params.value("input", std::string()) == "jintiantianqizhenhaowomenquwanba";
        }));
        // The made-up plugin scores the sentences in rising order: the last one it was sent leads.
        const Json composed = ime.last_params("compose").at("candidates");
        const std::string favourite = composed.back().at("text");
        EXPECT(composed.size() > 1 && favourite != composed.front().at("text"));
        EXPECT(client.page_shows([&](ZYBCandidate* item) {
            return item == client.last.page.items.firstObject && str(item.text) == favourite;
        }));
        client.end_composition();

        // Next words after a commit.
        from = read(ime.record).size();
        client.type("nihao");
        pump(0.3);
        client.key(VK_SPACE);
        EXPECT(wait_for([&] { return ime.sent("next", from) > 0; }));
        EXPECT(client.page_shows([](ZYBCandidate* item) { return str(item.text) == "好的"; }));
        client.end_composition();

        // The plugin process cannot use the channel that carries the consent.
        EXPECT(wait_for([&] { return fs::exists(ime.report); }));
        const Json report = Json::parse(read(ime.report));
        EXPECT(report.at("control") == "closed");
        EXPECT(report.at("responsible") == report.at("pid"));

        // A password box, or any private one.
        EXPECT([client.session setPrivateInput:YES]);
        pump(0.5);
        from = read(ime.record).size();
        client.type("xiangjiaopingguo");
        pump(0.7);
        client.key(VK_SPACE);
        pump(0.7);
        client.end_composition();
        EXPECT(!ime.content_sent(from));
#if ZYB_TEST_VOICE
        int opened = g_mic.opened;
        client.voice_key();
        pump(0.5);
        EXPECT(g_mic.opened == opened);  // the plugin chosen for voice is not asked, nor another
#endif

        // Back in an ordinary box that then turns out to be a terminal.
        EXPECT([client.session setPrivateInput:NO]);
        client.box("a");
        EXPECT([client.session setPluginsAllowed:NO]);
        pump(0.5);
        from = read(ime.record).size();
        client.type("dianshiji");
        pump(0.7);
        client.key(VK_SPACE);
        pump(0.7);
        client.end_composition();
        EXPECT(!ime.content_sent(from));
#if ZYB_TEST_VOICE
        // Voice, streamed: the sound goes to the plugin while it is spoken.
        EXPECT([client.session setPluginsAllowed:YES]);
        client.box("a");
        const auto speak = [&](const char* expected) {
            const int before = g_mic.opened;
            client.voice_key();
            EXPECT(wait_for([&] { return g_mic.opened == before + 1; }));
            EXPECT(g_mic.push(fake::sound(1.0)));
            pump(0.5);
            client.voice_key();
            ZYBVoiceStatus* status = nil;
            EXPECT(wait_for([&] {
                status = [client.session takeVoiceStatusWithTextInBox:NO];
                return status.state != ZYBVoiceStateListening && status.state != ZYBVoiceStateRecognizing;
            }));
            EXPECT(status.state == ZYBVoiceStateDone);
            if (str(status.text).rfind(expected, 0) != 0) std::printf("heard: %s\n", status.text.UTF8String);
            EXPECT(str(status.text).rfind(expected, 0) == 0);
        };
        from = read(ime.record).size();
        speak("streamed ");
        EXPECT(ime.sent("voice.begin", from) == 1 && ime.sent("voice.audio", from) > 0);

        // Secure input (a password field somewhere): no microphone, nothing to the plugin.
        g_environment->secure = true;
        opened = g_mic.opened;
        from = read(ime.record).size();
        client.voice_key();
        pump(0.5);
        EXPECT(g_mic.opened == opened && !ime.content_sent(from));
        g_environment->secure = false;

        // Voice, recognized at the end, by another plugin.
        import(ime, "ears", package(ime, "ears", {"voice"}, "final"));
        EXPECT(ime.run({{"op", "confirm"}, {"id", "ears"}}).at("state") == "done");
        ime.patch(R"({"plugins":{"voice":"ears"}})",
                  [](const cxxime::Config& config) { return config.plugins.voice == "ears"; });
        // Its first confirmation alone does not let it hear anything.
        opened = g_mic.opened;
        client.voice_key();
        pump(0.5);
        EXPECT(g_mic.opened == opened);
        EXPECT(ime.run({{"op", "confirm_voice"}, {"id", "ears"}}).at("state") == "done");
        pump(0.5);
        from = read(ime.record).size();
        speak("heard ");
        EXPECT(ime.sent("voice.recognize", from) == 1 && ime.sent("voice.audio", from) == 0);
#endif
    }

    // Delete: out of the scenarios, its process ended, its folder in the Trash, no consent left.
    const pid_t last = Json::parse(read(ime.report)).at("pid");
    done = ime.run({{"op", "delete"}, {"id", "all"}});
    EXPECT(done.at("state") == "done" && !ime.consented("all"));
    EXPECT([ime.service currentCore]->config()->plugins.rank.empty());
    EXPECT(!fs::exists(ime.user + "plugins/all") && !fs::is_empty(ime.trash));
    (void)last;  // the report is of whichever process started last: none may be left
    EXPECT(wait_for([&] { return kill(last, 0) != 0; }));

    run_own_model(ime);

    // The input method stops with a question on screen: the question goes, its late answer counts
    // for nothing.
    import(ime, "all", package(ime, "all", {"next"}, nullptr));
    ime.answer = "later";
    const Json asked = ime.control({{"op", "confirm"}, {"id", "all"}});
    EXPECT(asked.at("ok") == true);
    EXPECT(wait_for([&] { return ime.pending != nil; }));
    const auto since = std::chrono::steady_clock::now();
    [ime.service stop];
    EXPECT(std::chrono::steady_clock::now() - since < std::chrono::seconds(10));
    EXPECT(wait_for([&] { return ime.withdrawn > 0; }));
    ime.pending(YES);
    pump(0.3);
    EXPECT(!ime.consented("all"));
    ime.pending = nil;

    // A shell that cannot ask: nothing is confirmed.
    ime.start(false);
    EXPECT(ime.run({{"op", "confirm"}, {"id", "all"}}).at("state") == "failed");
    EXPECT(!ime.consented("all"));
    [ime.service stop];
}

}  // namespace

int main() {
    @autoreleasepool {
        const char* data = std::getenv("ZHIYI_TEST_DATA_DIR");
        if (!data || !*data) {
            std::printf("skipped: ZHIYI_TEST_DATA_DIR is not set\n");
            return 77;
        }
        if (zhiyi::platform::plugin_barrier() != zhiyi::platform::PluginBarrier::kNone) {
            std::printf("skipped: plugins cannot run here: %s\n",
                        zhiyi::platform::plugin_barrier_name(zhiyi::platform::plugin_barrier()));
            return 77;
        }
        char pattern[] = "/private/tmp/zbp.XXXXXX";  // short: a socket path holds 104 bytes
        EXPECT(mkdtemp(pattern) != nullptr);
        Ime ime;
        ime.root = pattern;
        ime.data = ime.root + "/data";
        ime.user = ime.root + "/user/";
        ime.socket_dir = ime.root + "/s";
        ime.trash = ime.root + "/trash";
        ime.record = ime.root + "/record";
        ime.report = ime.root + "/report";
        setenv("ZHIYI_HOME", ime.root.c_str(), 1);
        setenv("HOME", ime.root.c_str(), 1);
        fs::create_directories(ime.data);
        fs::create_directories(ime.trash);
        fs::create_directories(ime.user);
        EXPECT(mkdir(ime.socket_dir.c_str(), 0700) == 0);
        ime.socket = cxxime::control_socket_path("dev", ime.socket_dir);
        // The test's dictionaries, with the texts of the dialog as the package's data folder has.
        for (const auto& entry : fs::directory_iterator(data)) {
            fs::create_symlink(entry.path(), ime.data + "/" + entry.path().filename().string());
        }
        for (const char* name : {"ui.zh-CN.json", "ui.en-US.json"}) {
            write(ime.data + "/" + name, read(std::string(ZHIYI_UI_DIR) + "/" + name));
        }
        write(ime.user + "default.json",
              R"({"laya":{"rank":true,"compose":true,"next_words":true},"ui":{"language":"en-US"},)"
              R"("learning":{"chinese_target":"en","english_target":"","translator":true}})");
        run(ime);
        std::error_code ignored;
        fs::remove_all(ime.root, ignored);
        std::printf("zhiyi_bridge_plugin_test: ok\n");
    }
    return 0;
}
