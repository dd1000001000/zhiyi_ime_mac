// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The whole path as the input method takes it, nothing injected: typing in learning mode with the
// offline translator on, SessionManager asks MachineTranslator::instance(), which finds
// Contents/Helpers/llama-server of the application this test is in (CMakeLists.txt puts it there,
// with the fake as the server) and the model in <user data folder>/translator/; the translations
// arrive, show on the page after a refresh, and Ctrl+1 types one. Needs the dictionary bundle.

#include <atomic>

#include "machine_translator.h"
#include "translation_test_support.h"
#include "watchdog.h"
#include "world_support.h"

using namespace translation_test;
using world_support::Typist;
using world_support::World;
using world_support::WorldOptions;

int main() {
    if (const int skipped = world_support::init_world_tests("zhiyi-mt-session")) return skipped;
    test_support::start_watchdog(600, "mac_core_translation_session_test");

    std::atomic<int> arrived{0};
    MachineTranslator::instance().set_callback(
        [&arrived](const MachineTranslator::Glosses&, const MachineTranslator::Shown&) { ++arrived; });
    {
        WorldOptions options;
        options.tweak = [](cxxime::Config& config) {
            config.chinese_gloss_target = "en";
            config.english_gloss_target = "";
            config.layout = "vertical";
            config.mt_enable = true;
            config.mt_device = cxxime::mt::kMetalDevice;
        };
        World world(options);
        const Installation installation(world.user_dir() + "/");
        CHECK(cxxime::mt::translator_directory() == installation.dir);
        cxxime::mt::InstalledModel installed;
        CHECK(cxxime::mt::find_installed(&installed));
        CHECK(installed.server.find(".app/Contents/Helpers/llama-server") != std::string::npos);

        Typist typist(world.mgr());
        typist.text("nihao");
        CHECK(typist.last().composing);
        CHECK(world_support::wait_for([&] { return arrived > 0; }, 10000));
        // The page again, as the shell fetches it when told; the last key's page may still be on
        // its way to the model.
        const std::string first = typist.first_candidate();
        CHECK(!first.empty());
        std::string gloss;
        CHECK(world_support::wait_for(
            [&] {
                const auto page = typist.refresh();
                if (page.presentation.candidates.items.empty()) return false;
                gloss = page.presentation.candidates.items.front().gloss;
                return !gloss.empty();
            },
            10000));
        CHECK(gloss == "n.\x1Ftr:" + first);
        CHECK(installation.starts() == 1);
        CHECK(installation.events("unauthorized").empty());

        // Ctrl+1 types the translation.
        typist.key('1', 0x02);
        CHECK(typist.committed() == "tr:" + first + " " || typist.committed() == "tr:" + first);
        typist.end();

        // The engine stopped and started again in one process (a data folder move).
        const int pid = installation.last_pid();
        MachineTranslator::instance().unload();
        CHECK(process_gone(pid));
        CHECK(no_children());
        const int before = arrived;
        Typist again(world.mgr());
        again.text("pingguo");
        CHECK(world_support::wait_for([&] { return arrived > before; }, 10000));
        again.end();
        const int second = installation.last_pid();
        MachineTranslator::instance().stop();
        CHECK(process_gone(second));
        CHECK(no_children());
    }
    MachineTranslator::instance().set_callback({});
    test_support::remove_tree(world_support::root());
    if (test_support::failures() > 0) {
        std::printf("%d checks failed\n", test_support::failures().load());
        return 1;
    }
    std::printf("ok\n");
    return 0;
}
