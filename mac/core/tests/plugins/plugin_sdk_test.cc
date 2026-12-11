// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The template and the example plugin of the public plugin SDK (a repository of its own, under
// the Apache licence; nothing of it is kept here) under the real host: copied to a temporary
// folder, confirmed as a user would, started with the system's python3 and asked.
//
// The SDK's folder: ZHIYI_PLUGIN_SDK_DIR at run time, else as configured. Skipped without it.

#include "plugin_test_support.h"

#include <cstring>
#include <vector>

#include <zhiyi/plugin.h>
#include <zhiyi/unicode.h>

#include "plugin_host.h"

namespace {

using namespace plugin_test;
namespace plugin = cxxime::plugin;
using plugin::Status;

// The package as a download would hold it: without Python's caches.
void copy_package(const std::string& from, const std::string& to) {
    fs::create_directories(to);
    for (const auto& entry : fs::directory_iterator(from)) {
        const std::string name = entry.path().filename().string();
        if (name == "__pycache__" || name == ".DS_Store") continue;
        fs::copy(entry.path(), to + "/" + name, fs::copy_options::recursive);
    }
}

plugin::HostOptions options_for(const World& world) {
    plugin::HostOptions options;
    options.plugins_dir = world.plugins;
    options.consent_path = world.consent;
    options.status_path = world.status;
    options.data_dir = world.data;
    options.client_version = "test";
    return options;
}

cxxime::Config::PluginsConfig all_three(const std::string& id) {
    cxxime::Config::PluginsConfig config;
    config.enable = true;
    config.next = config.rank = config.compose = id;
    return config;
}

void show(const plugin::Host& host, const World& world, const std::string& id) {
    std::fprintf(stderr, "status: %s\nplugin.log: %s\n", host.status_json().c_str(),
                 read(world.data + "/" + id + "/plugin.log").c_str());
}

void test_template(const std::string& sdk) {
    World world;
    copy_package(sdk + "/plugins/template", world.plugins + "/my-template");
    world.confirm("my-template");
    plugin::Host host(options_for(world));
    host.configure(all_three("my-template"));

    // Word choice: a word already written above comes first.
    plugin::RankRequest rank;
    rank.input = "tianqi";
    rank.pinyin = "tian'qi";
    rank.context = "今天天气很好，";
    rank.candidates = {{"田七", false}, {"天气", false}};
    const plugin::RankResult ranked = host.rank_blocking(rank);
    if (ranked.status != Status::kOk) show(host, world, "my-template");
    CHECK(ranked.status == Status::kOk && ranked.scores.size() == 2);
    CHECK(*ranked.scores[1] > *ranked.scores[0]);

    // Composition: it writes a sentence of its own from the syllables.
    plugin::RankRequest compose;
    compose.input = "jintiantianqi";
    compose.pinyin = "jin'tian'tian'qi";
    compose.candidates = {{"金田天气", true}};
    const plugin::RankResult composed = host.compose_blocking(compose);
    CHECK(composed.status == Status::kOk);
    CHECK(composed.sentences.size() == 1 && composed.sentences[0].text == "今天天气");
    CHECK(host.generates(plugin::Capability::kCompose));

    // Next words: the template has none, and nothing else takes its place.
    plugin::NextRequest next;
    next.lang = "zh";
    next.context = "今天";
    CHECK(host.next_blocking(next).status == Status::kAbstain);

    // English completion goes to the same plugin.
    plugin::RankRequest english;
    english.scheme = plugin::kSchemeEnglish;
    english.input = "wea";
    english.context = "the weather is";
    english.candidates = {{"wealth", false}, {"weather", false}};
    const plugin::RankResult completed = host.rank_blocking(english);
    CHECK(completed.status == Status::kOk && *completed.scores[1] > *completed.scores[0]);
    host.stop();
    // Its bytecode went to its data folder, not into the confirmed package.
    CHECK(!fs::exists(world.plugins + "/my-template/__pycache__"));
}

bool chinese(char32_t c) { return c >= 0x4E00 && c <= 0x9FFF; }

std::string utf8_of(const std::u16string& text, std::size_t from, std::size_t count) {
    return zhiyi::platform::utf16_to_utf8(text.substr(from, count));
}

void test_bigram(const std::string& sdk) {
    World world;
    copy_package(sdk + "/plugins/examples/my-text-bigram", world.plugins + "/my-text-bigram");
    world.confirm("my-text-bigram");
    plugin::Host host(options_for(world));
    host.configure(all_three("my-text-bigram"));

    // Three characters its sample text has in a row.
    std::u16string sample;
    for (const auto& entry : fs::directory_iterator(world.plugins + "/my-text-bigram/texts")) {
        sample += zhiyi::platform::utf8_to_utf16(read(entry.path().string()));
    }
    std::size_t at = 0;
    while (at + 3 <= sample.size() && !(chinese(sample[at]) && chinese(sample[at + 1]) && chinese(sample[at + 2]))) {
        ++at;
    }
    CHECK(at + 3 <= sample.size());
    const std::string before = utf8_of(sample, at, 2);
    const std::string seen = utf8_of(sample, at + 2, 1);

    plugin::NextRequest next;
    next.lang = "zh";
    next.context = before;
    const plugin::NextResult words = host.next_blocking(next);
    if (words.status != Status::kOk) show(host, world, "my-text-bigram");
    CHECK(words.status == Status::kOk && !words.words.empty());

    plugin::RankRequest rank;
    rank.input = "x";
    rank.context = before;
    rank.candidates = {{"龘", false}, {seen, false}};
    const plugin::RankResult ranked = host.rank_blocking(rank);
    CHECK(ranked.status == Status::kOk && *ranked.scores[1] > *ranked.scores[0]);

    rank.candidates = {{"龘龘", true}, {seen + "龘", true}};
    const plugin::RankResult composed = host.compose_blocking(rank);
    CHECK(composed.status == Status::kOk && composed.scores.size() == 2);
    host.stop();
}

}  // namespace

int main() {
    const char* given = std::getenv("ZHIYI_PLUGIN_SDK_DIR");
    const std::string sdk = given && *given ? given : ZHIYI_PLUGIN_SDK_DEFAULT;
    if (sdk.empty() || !fs::exists(sdk + "/plugins/template/plugin.json")) {
        std::printf("SKIPPED: no plugin SDK (set ZHIYI_PLUGIN_SDK_DIR to a checkout of it)\n");
        return 77;
    }
    if (zhiyi::platform::plugin_barrier() == zhiyi::platform::PluginBarrier::kNoDisclaim) {
        std::printf("SKIPPED: plugins stay off on this macOS\n");
        return 77;
    }
    CHECK(zhiyi::platform::plugin_barrier() == zhiyi::platform::PluginBarrier::kNone);
    test_template(sdk);
    std::printf("template under the host: ok\n");
    test_bigram(sdk);
    std::printf("my-text-bigram under the host: ok\n");
    return 0;
}
