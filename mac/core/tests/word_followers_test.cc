// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Word lists with alternatives in them (issue #135) as the settings program and the typing see them:
//
//   - a file with both, through ListTools (mac/core/list_tools.h): what the user must decide, the preview,
//     the import, a replacement that keeps the places, what is left behind; a phrase template's preview;
//   - the files WordListService keeps (wordlists/): a restart, a change that cannot be written, index.json
//     lost, damaged or rewritten by 1.9.5, parts nobody refers to, the merged file of a preview version;
//   - a backup with alternatives, and that its ordinary part is what 1.9.5 reads;
//   - an alternative that is typed is not learned: no file of the user's but the list has it.
// The Mac's error codes: ESTALE where Windows has ERROR_REVISION_MISMATCH, EIO for ERROR_WRITE_FAULT.

#include <algorithm>
#include <cerrno>
#include <chrono>
#include <filesystem>
#include <set>
#include <string>
#include <vector>

#include <sys/stat.h>
#include <unistd.h>

#include <json.hpp>

#include <cxxime/control_protocol.h>
#include <cxxime/experience_log.h>
#include <cxxime/word_followers.h>
#include <cxxime/word_list.h>
#include <cxxime/word_list_control.h>

#include "list_tools.h"
#include "word_list_service.h"
#include "world_support.h"

namespace {

using namespace world_support;
using nlohmann::json;
using Op = cxxime::WordListOperation;
using Request = cxxime::WordListControlRequest;
using Answer = cxxime::WordListControlResult;
namespace fs = std::filesystem;

// Words no composer makes up by itself.
const std::string kPlain = "匀鞭笑阵\tyun bian xiao zhen\n";
const std::string kFollowers = "开心\t开心呀呀 高兴得很\n";

std::string put(const std::string& name, const std::string& contents) {
    const std::string dir = root() + "/files";
    ::mkdir(dir.c_str(), 0700);
    CHECK(write_file(dir + "/" + name, contents));
    return dir + "/" + name;
}

Answer ask(World& world, const Request& request) {
    std::string payload, response;
    Answer answer;
    CHECK(cxxime::encode_word_list_request(request, &payload));
    CHECK(WordListService(&world.mgr()).handle_request(payload, &response));
    CHECK(cxxime::decode_word_list_result(response, &answer));
    world.mgr().wait_for_word_lists();
    return answer;
}

Answer list(World& world) {
    Request request;
    request.operation = Op::kList;
    return ask(world, request);
}

Answer import(World& world, const std::string& words, const std::string& followers, const std::string& name) {
    Request request;
    request.operation = Op::kImport;
    request.name = name;
    if (!words.empty()) request.path = put("words.txt", words);
    if (!followers.empty()) request.followers_path = put("followers.zyf", followers);
    return ask(world, request);
}

Answer followers_of(World& world, const std::string& id) {
    Request request;
    request.operation = Op::kQueryFollowers;
    request.id = id;
    request.limit = 50;
    return ask(world, request);
}

std::string lists_dir(World& world) { return world.user_dir() + "/wordlists"; }

std::set<std::string> parts(World& world) {
    std::set<std::string> names;
    std::error_code none;
    for (const auto& entry : fs::directory_iterator(lists_dir(world) + "/files", none)) names.insert(entry.path().filename());
    return names;
}

std::vector<std::string> page(World& world, const std::string& keys) {
    Typist typist(world.mgr());
    typist.text(keys);
    std::vector<std::string> words;
    for (const auto& item : typist.last().presentation.candidates.items) words.push_back(item.text);
    typist.key(VK_ESCAPE);
    typist.end();
    return words;
}

bool offers(World& world, const std::string& keys, const std::string& word) {
    const auto words = page(world, keys);
    return std::find(words.begin(), words.end(), word) != words.end();
}

struct Tools {
    std::string root = world_support::root() + "/staging";
    zhiyi::mac::ListTools tools;
    explicit Tools(World& world)
        : tools([&world](const std::string& payload, std::string* response) {
              return WordListService(&world.mgr()).handle_request(payload, response);
          }, (::mkdir(root.c_str(), 0700), root)) {}
    json operator()(const json& request) {
        const std::string answer = tools.handle(request.dump());
        CHECK(answer.size() <= cxxime::CONTROL_MAX_PAYLOAD);
        CHECK(fs::is_empty(root));  // nothing stays there
        return json::parse(answer);
    }
};

// ---- Typing ----

void test_typed_and_not_learned() {
    World world;
    const Answer imported = import(world, kPlain, kFollowers, "both.txt");
    CHECK(imported.succeeded && imported.list.groups == 1 && imported.list.followers == 2);
    CHECK(imported.list.name == "both");
    CHECK(offers(world, "yunbianxiaozhen", "匀鞭笑阵"));
    CHECK(offers(world, "kaixin", "开心呀呀"));
    for (int i = 0; i < 3; ++i) {
        Typist typist(world.mgr());
        typist.text("kaixin");
        const auto& items = typist.last().presentation.candidates.items;
        const auto at = std::find_if(items.begin(), items.end(), [](const auto& item) { return item.text == "开心呀呀"; });
        CHECK(at != items.end());
        if (at == items.end()) return;
        typist.key('1' + static_cast<std::uint32_t>(at - items.begin()));
        CHECK(typist.committed() == "开心呀呀");
        typist.end();
    }
    world.restart();
    world.mgr().wait_for_word_lists();
    CHECK(offers(world, "kaixin", "开心呀呀"));
    world.shut_down();
    for (const auto& entry : fs::recursive_directory_iterator(world.user_dir())) {
        if (!entry.is_regular_file() || entry.path().string().find("/wordlists/") != std::string::npos) continue;
        if (read_file(entry.path()).find("呀呀") != std::string::npos) {
            std::printf("in %s\n", entry.path().filename().c_str());
            CHECK(false);
        }
    }
    world.start();
    // Switched off, both parts go.
    Request off;
    off.operation = Op::kSetEnabled;
    off.id = imported.list.id;
    off.enabled = false;
    CHECK(ask(world, off).succeeded);
    CHECK(!offers(world, "kaixin", "开心呀呀") && !offers(world, "yunbianxiaozhen", "匀鞭笑阵"));
}

// An input that showed a follower is not in the user's input log; one without is.
void test_not_logged() {
    const std::string logs = root() + "/log-followers";
    CHECK(::mkdir(logs.c_str(), 0700) == 0);
    cxxime::ExperienceLog& log = cxxime::ExperienceLog::instance();
    log.begin_new_run();
    log.set_directory_for_testing(std::wstring(logs.begin(), logs.end()));
    WorldOptions options;
    options.tweak = [](cxxime::Config& config) { config.experience_program = config.collect_input = true; };
    World world(options);
    CHECK(import(world, "", kFollowers, "log.txt").succeeded);
    const auto logged = [&] {
        std::string all;
        for (const auto& entry : fs::directory_iterator(logs)) all += read_file(entry.path());
        std::size_t inputs = 0;
        for (std::size_t at = 0; (at = all.find("\"event\":\"input\"", at)) != std::string::npos; ++at) ++inputs;
        CHECK(all.find("呀呀") == std::string::npos);
        return inputs;
    };
    Typist typist(world.mgr());
    typist.text("zhongguorenmin");
    typist.key(VK_SPACE);
    CHECK(logged() == 1);
    typist.text("kaixin");
    typist.key(VK_SPACE);
    CHECK(typist.committed().find("开心") != std::string::npos);
    CHECK(logged() == 1);
    typist.end();
}

// ---- What is kept ----

void test_revisions_and_groups() {
    World world;
    const Answer first = import(world, kPlain, kFollowers, "one.txt");
    const std::string id = first.list.id;
    // A change that was asked for on an older state of the lists.
    Request edit;
    edit.operation = Op::kSetFollowers;
    edit.id = id;
    edit.anchor = "开心";
    edit.position = 2;
    edit.position_only = true;
    edit.revision = "old";
    CHECK(!ask(world, edit).succeeded && ask(world, edit).error_code == ESTALE);
    edit.revision = first.revision;
    CHECK(ask(world, edit).succeeded);
    Answer groups = followers_of(world, id);
    CHECK(groups.total == 2 && groups.followers.size() == 2 && groups.followers[0].position == 2);
    // My words has its own.
    Request add;
    add.operation = Op::kAddWords;
    add.anchor = "你好";
    add.values = {"你好哇哇"};
    CHECK(ask(world, add).succeeded);
    CHECK(offers(world, "nihao", "你好哇哇"));
    // The same file again; then another in its place.
    CHECK(import(world, kPlain, kFollowers, "one.txt").error_code == cxxime::kWordListErrorDuplicate ||
          followers_of(world, id).followers[0].position == 2);
    const std::set<std::string> before = parts(world);
    Request replace;
    replace.operation = Op::kImport;
    replace.id = id;
    replace.name = "two.txt";
    replace.followers_path = put("followers.zyf", "开心\t开心极了\n");
    const Answer replaced = ask(world, replace);
    CHECK(replaced.succeeded && replaced.list.id == id && replaced.list.name == "one");
    CHECK(!offers(world, "yunbianxiaozhen", "匀鞭笑阵"));
    groups = followers_of(world, id);
    CHECK(groups.total == 1 && groups.followers.at(0).value == "开心极了" && groups.followers[0].position == 2);
    for (const std::string& name : parts(world)) CHECK(!before.count(name) || read_file(lists_dir(world) + "/files/" + name).find("你好") != std::string::npos);
}

void test_a_change_that_cannot_be_written() {
    World world;
    const Answer first = import(world, kPlain, kFollowers, "one.txt");
    const std::set<std::string> before = parts(world);
    const std::string index = read_file(lists_dir(world) + "/index.json");
    CHECK(::chmod(lists_dir(world).c_str(), 0500) == 0);
    const Answer failed = import(world, "轻矢橡扣\tqing shi xiang kou\n", "高兴\t高兴坏了\n", "two.txt");
    CHECK(!failed.succeeded && failed.error_code == EIO);
    CHECK(::chmod(lists_dir(world).c_str(), 0700) == 0);
    CHECK(read_file(lists_dir(world) + "/index.json") == index && parts(world) == before);
    CHECK(list(world).lists.size() == 1);
    CHECK(offers(world, "kaixin", "开心呀呀") && !offers(world, "gaoxing", "高兴坏了"));
}

void test_the_index() {
    const auto index_of = [](World& world) { return lists_dir(world) + "/index.json"; };
    const auto again = [&](World& world, const std::string& contents) {
        world.shut_down();
        CHECK(contents.empty() ? ::unlink(index_of(world).c_str()) == 0 : write_file(index_of(world), contents));
        world.start();
        world.mgr().wait_for_word_lists();
    };
    World world;
    const Answer first = import(world, kPlain, kFollowers, "one.txt");
    const std::string good = read_file(index_of(world));
    CHECK(json::parse(good)["format"] == 2 && file_exists(index_of(world) + ".recovery"));
    CHECK(good.find("呀呀") == std::string::npos);  // no words in it
    // Lost, cut off, or written by 1.9.5, which knows nothing of the parts: the copy has them.
    json old = json::parse(good);
    old.erase("revision");
    old["format"] = 1;
    for (auto& item : old["lists"]) {
        for (const char* key : {"word_file", "follower_file", "groups", "followers", "positions"}) item.erase(key);
    }
    for (const std::string& contents : {std::string(), good.substr(0, good.size() / 2), old.dump()}) {
        again(world, contents);
        CHECK(offers(world, "kaixin", "开心呀呀") && offers(world, "yunbianxiaozhen", "匀鞭笑阵"));
        CHECK(list(world).lists.size() == 1 && list(world).revision == first.revision);
        if (!contents.empty()) CHECK(read_file(index_of(world) + ".damaged") == contents);
    }
    // Neither can be read: nothing is guessed and nothing deleted.
    const std::set<std::string> kept = parts(world);
    world.shut_down();
    CHECK(write_file(index_of(world), "{") && write_file(index_of(world) + ".recovery", "{"));
    world.start();
    world.mgr().wait_for_word_lists();
    const Answer broken = list(world);
    CHECK(!broken.succeeded && broken.error_code == cxxime::kWordListErrorStorage);
    CHECK(parts(world) == kept);
}

void test_parts_nobody_has() {
    World world;
    CHECK(import(world, kPlain, kFollowers, "one.txt").succeeded);
    const std::set<std::string> kept = parts(world);
    const std::string dir = lists_dir(world) + "/files/";
    world.shut_down();
    for (const char* name : {"123-4.tsv", "123-5.private", "123-6.tsv.tmp.77.1"}) CHECK(write_file(dir + name, "x"));
    CHECK(write_file(dir + "mine.txt", "x") && ::mkdir((dir + "123-7.tsv").c_str(), 0700) == 0);
    CHECK(::symlink("mine.txt", (dir + "123-8.tsv").c_str()) == 0);
    world.start();
    world.mgr().wait_for_word_lists();
    std::set<std::string> expected = kept;
    expected.insert({"mine.txt", "123-7.tsv", "123-8.tsv"});
    CHECK(parts(world) == expected);
}

void test_a_broken_part() {
    World world;
    const Answer first = import(world, kPlain, kFollowers, "one.txt");
    const Answer second = import(world, "", "高兴\t高兴坏了\n", "two.txt");
    CHECK(first.succeeded && second.succeeded && second.list.format == "followers");
    world.shut_down();
    for (const std::string& name : parts(world)) {
        const std::string path = lists_dir(world) + "/files/" + name;
        if (read_file(path).find("呀呀") != std::string::npos) CHECK(write_file(path, "\xFF\xFE broken"));
    }
    world.start();
    world.mgr().wait_for_word_lists();
    // The rest works, and the list says so.
    CHECK(offers(world, "gaoxing", "高兴坏了") && offers(world, "yunbianxiaozhen", "匀鞭笑阵"));
    CHECK(!offers(world, "kaixin", "开心呀呀"));
    bool said = false;
    for (const auto& info : list(world).lists) {
        CHECK(info.followers_unavailable == (info.id == first.list.id));
        said |= info.followers_unavailable;
    }
    CHECK(said && followers_of(world, first.list.id).error_code == cxxime::kWordListErrorStorage);
}

void test_too_many() {
    World world;
    const auto many = [](std::size_t from, std::size_t count) {
        std::string text;
        for (std::size_t i = from; i < from + count; ++i) text += "词" + std::to_string(i / 100) + "\t替" + std::to_string(i) + "\n";
        return text;
    };
    CHECK(import(world, "", many(0, 60000), "many.txt").succeeded);
    const Answer over = import(world, "", many(60000, 60000), "more.txt");
    CHECK(!over.succeeded && over.error_code == cxxime::kWordListErrorFollowerLimit);
    CHECK(over.lists.size() == 1);
    CHECK(!import(world, "", many(0, cxxime::kMaxWordFollowers + 1), "huge.txt").succeeded);
}

// word_followers.txt of a preview version becomes a list, once.
void test_the_file_of_before() {
    World world;
    world.shut_down();
    const std::string old = cxxime::word_followers_path();
    CHECK(old.rfind(world.user_dir(), 0) == 0);
    fs::create_directories(fs::path(old).parent_path());
    CHECK(write_file(old, kFollowers));
    // It cannot be moved now: it is used from where it is.
    CHECK(::mkdir(lists_dir(world).c_str(), 0700) == 0);
    CHECK(write_file(lists_dir(world) + "/files", "x"));
    world.start();
    world.mgr().wait_for_word_lists();
    CHECK(offers(world, "kaixin", "开心呀呀") && file_exists(old));
    world.shut_down();
    CHECK(::unlink((lists_dir(world) + "/files").c_str()) == 0);
    world.start();
    world.mgr().wait_for_word_lists();
    CHECK(offers(world, "kaixin", "开心呀呀"));
    CHECK(!file_exists(old));
    CHECK(list(world).lists.size() == 1 && list(world).lists[0].groups == 1);
    world.restart();
    world.mgr().wait_for_word_lists();
    CHECK(list(world).lists.size() == 1 && offers(world, "kaixin", "开心呀呀"));
}

// ---- Backups ----

void test_a_backup() {
    std::string saved;
    {
        World world;
        CHECK(import(world, kPlain, kFollowers, "one.txt").succeeded);
        CHECK(import(world, "", "高兴\t高兴坏了\n", "two.txt").succeeded);
        cxxime::UserBackupProblems problems;
        saved = snapshot_word_lists(cxxime::kMaxUserBackupEntrySize, &problems);
        CHECK(problems.empty() && validate_word_lists_backup(saved));
    }
    // 1.9.5 takes format 1 and an ordinary list with contents in every place of "lists".
    json root = json::parse(saved);
    CHECK(root["format"] == 1 && root["lists"].size() == 1 && root["follower_lists"].size() == 1);
    cxxime::ResolvedWordList words;
    CHECK(cxxime::parse_word_list_contents(root["lists"][0]["contents"].get<std::string>(), &words));
    CHECK(words.entries.size() == 1 && words.entries[0].text == "匀鞭笑阵");
    CHECK(root["lists"][0]["contents"].get<std::string>().find("呀呀") == std::string::npos);

    World other;
    std::size_t imported = 0, skipped = 0;
    cxxime::UserBackupProblems problems;
    merge_word_lists_backup(&other.mgr(), saved, &imported, &skipped, &problems);
    other.mgr().wait_for_word_lists();
    CHECK(imported == 2 && skipped == 0 && problems.empty());
    CHECK(offers(other, "kaixin", "开心呀呀") && offers(other, "gaoxing", "高兴坏了") && offers(other, "yunbianxiaozhen", "匀鞭笑阵"));
    merge_word_lists_backup(&other.mgr(), saved, &imported, &skipped, &problems);
    CHECK(imported == 2 && skipped == 2);

    // The alternatives are damaged: the words come back, and it is said.
    root["lists"][0]["follower_groups"] = "\x01";
    CHECK(!validate_word_lists_backup(root.dump()));
    World third;
    imported = skipped = 0;
    merge_word_lists_backup(&third.mgr(), root.dump(), &imported, &skipped, &problems);
    third.mgr().wait_for_word_lists();
    CHECK(imported == 2 && problems[cxxime::kBackupBroken].size() == 1);
    CHECK(offers(third, "yunbianxiaozhen", "匀鞭笑阵") && !offers(third, "kaixin", "开心呀呀"));
}

// ---- ListTools ----

void test_a_mixed_file() {
    World world;
    Tools tools(world);
    CHECK(tools({{"operation", "open"}, {"path", put("plain.txt", kPlain)}})["mixed"] == false);
    CHECK(tools({{"operation", "open"}, {"path", put("list.doc", kPlain)}})["error"] == "wordlists.error_extension");
    CHECK(tools({{"operation", "open"}, {"path", root() + "/nothing.txt"}})["mixed"] == false);
    CHECK(tools({{"operation", "open"}, {"path", "nothing.txt"}})["error"] == "bad_request");
    CHECK(tools.tools.handle("[]") == R"({"error":"bad_request","ok":false})");

    // A word, a pair that may be either, alternatives, a place for a word.
    const std::string path = put("staged.txt", kPlain + "轻矢橡扣\tqing shi xiang kou\n" + kFollowers + "高兴\t高兴\n");
    json file = tools({{"operation", "open"}, {"path", path}, {"name", "my list.txt"}});
    CHECK(file["ok"] == true && file["mixed"] == true && file["automatic"] == true);
    CHECK(file["total"] == 3 && file["ambiguous"] == 2 && file["next"] == 3);
    CHECK(file["rows"][0]["line"] == 1 && file["rows"][0]["kind"] == "choose");
    CHECK(file["rows"][2]["line"] == 4 && file["rows"][2]["kind"] == "self" && file["rows"][2]["word"] == "高兴" &&
          file["rows"][2]["inherited"] == 0);
    const std::string token = file["token"];
    CHECK(tools({{"operation", "rows"}, {"token", token}, {"offset", 2}})["rows"].size() == 1);
    CHECK(tools({{"operation", "rows"}, {"token", "m0"}})["error"] == "bad_request");
    CHECK(tools({{"operation", "import"}, {"token", token}})["error"] == "bad_request");  // not previewed
    CHECK(tools({{"operation", "preview"}, {"token", token}, {"choices", {{"1", "maybe"}}}})["error"] == "bad_request");
    json preview = tools({{"operation", "preview"}, {"token", token}, {"choices", {{"2", "skip"}}}, {"default_choice", "word"},
                          {"positions", {{"4", 3}}}});
    CHECK(preview["ok"] == true && preview["skipped"] == 1 && preview["result"]["list"]["name"] == "my list");
    CHECK(preview["result"]["list"]["added"] == 1 && preview["result"]["list"]["groups"] == 2 &&
          preview["result"]["list"]["positions"] == 1);
    CHECK(list(world).lists.empty());
    CHECK(tools({{"operation", "import"}, {"token", token}})["error"] == "bad_request");  // the token of before
    const json imported = tools({{"operation", "import"}, {"token", preview["token"]}});
    CHECK(imported["ok"] == true && imported["result"]["lists"].size() == 1);
    world.mgr().wait_for_word_lists();
    CHECK(offers(world, "yunbianxiaozhen", "匀鞭笑阵") && offers(world, "kaixin", "开心呀呀"));
    CHECK(!offers(world, "qingshixiangkou", "轻矢橡扣"));
    CHECK(tools({{"operation", "import"}, {"token", preview["token"]}})["error"] == "bad_request");  // once

    // In its place: the word keeps the third place, unless the user says otherwise.
    const std::string id = imported["result"]["list"]["id"];
    file = tools({{"operation", "open"}, {"path", path}, {"replace_id", id}});
    CHECK(file["inherited"] == 1 && file["rows"][2]["inherited"] == 3);
    preview = tools({{"operation", "preview"}, {"token", file["token"]}, {"default_choice", "skip"}});
    CHECK(preview["ok"] == true && preview["result"]["list"]["positions"] == 1);
    // The lists changed after the preview.
    CHECK(import(world, "", "你好\t你好哇哇\n", "x.txt").succeeded);
    const json stale = tools({{"operation", "import"}, {"token", preview["token"]}});
    CHECK(stale["ok"] == false && stale["result"]["error_code"] == ESTALE);
    CHECK(offers(world, "yunbianxiaozhen", "匀鞭笑阵"));
    CHECK(tools({{"operation", "open"}, {"path", path}, {"replace_id", "wl0"}})["error"] == "wordlists.stale");
}

void test_what_a_choice_can_do() {
    World world;
    Tools tools(world);
    const std::string path = put("self.txt", "高兴\t高兴\n高兴\t高兴\n");
    json file = tools({{"operation", "open"}, {"path", path}});
    CHECK(file["total"] == 2 && file["automatic"] == false);
    json request = {{"operation", "preview"}, {"token", file["token"]}, {"positions", {{"1", 2}, {"2", 3}}}};
    CHECK(tools(request)["error"] == "wordlists.position_conflict");
    request["positions"] = {{"1", 0}, {"2", 0}};
    CHECK(tools(request)["error"] == "wordlists.mixed_empty");
    request["positions"] = {{"1", 11}};
    CHECK(tools(request)["error"] == "bad_request");
    request["positions"] = {{"1", 2}, {"2", 2}};
    CHECK(tools(request)["ok"] == true);  // the file was kept after each refusal

    // Forgotten after a while, or when the user says so.
    file = tools({{"operation", "open"}, {"path", path}});
    const auto now = std::chrono::steady_clock::now();
    tools.tools.drop_idle(now + std::chrono::minutes(14));
    CHECK(tools({{"operation", "rows"}, {"token", file["token"]}})["ok"] == true);
    tools.tools.drop_idle(now + std::chrono::minutes(16));
    CHECK(tools({{"operation", "rows"}, {"token", file["token"]}})["error"] == "bad_request");
    file = tools({{"operation", "open"}, {"path", path}});
    CHECK(tools({{"operation", "cancel"}, {"token", file["token"]}})["ok"] == true);
    CHECK(tools({{"operation", "rows"}, {"token", file["token"]}})["error"] == "bad_request");
}

// More rows than an answer holds, some very long.
void test_many_rows() {
    World world;
    Tools tools(world);
    std::string text = kFollowers;
    for (int i = 0; i < 300; ++i) text += "轻矢橡扣" + std::string(i % 7 == 0 ? 3000 : 0, 'x') + "\tqing shi xiang kou\n";
    for (int i = 0; i < 300; ++i) text += "匀鞭笑阵\tyun bian xiao zhen\n";
    const json file = tools({{"operation", "open"}, {"path", put("long.txt", text)}});
    CHECK(file["mixed"] == true);
    const std::size_t total = file["total"];
    CHECK(total >= 300);
    std::size_t next = file["next"], seen = file["rows"].size();
    while (next < total) {
        const json more = tools({{"operation", "rows"}, {"token", file["token"]}, {"offset", next}});
        CHECK(!more["rows"].empty() && more["next"].get<std::size_t>() == next + more["rows"].size());
        if (more["rows"].empty()) break;
        for (const auto& row : more["rows"]) CHECK(row["text"].get<std::string>().size() <= 1024 + 3);
        seen += more["rows"].size();
        next = more["next"];
    }
    CHECK(seen == total);
}

// A folder of a process that is gone goes; one of a process that runs stays.
void test_left_folders() {
    const std::string staging = root() + "/left/";
    CHECK(::mkdir(staging.c_str(), 0700) == 0);
    const std::string gone = staging + "zhiyi-words-99999999-abcdef", running = staging + "zhiyi-words-" + std::to_string(getppid()) + "-abcdef";
    for (const auto& dir : {gone, running}) CHECK(::mkdir(dir.c_str(), 0700) == 0 && write_file(dir + "/x.txt", "x"));
    CHECK(write_file(staging + "zhiyi-words-99999999", "x"));
    zhiyi::mac::ListTools tools([](const std::string&, std::string*) { return false; }, staging);
    CHECK(!file_exists(gone) && file_exists(running + "/x.txt") && file_exists(staging + "zhiyi-words-99999999"));
}

void test_templates() {
    World world;
    Tools tools(world);
    const json plain = tools({{"operation", "template"}, {"text", "你好"}, {"outputs", {"世界"}}, {"date", "2026-02-28"}});
    CHECK(plain["ok"] == true && plain["texts"].is_array());
    CHECK(tools({{"operation", "template"}, {"text", ""}, {"outputs", json::array()}})["error"] == "bad_request");
    CHECK(tools({{"operation", "template"}, {"text", ""}, {"outputs", {"a"}}, {"date", "2026-02-30"}})["error"] == "bad_request");
    CHECK(tools({{"operation", "template"}, {"text", ""}, {"outputs", {7}}})["error"] == "bad_request");
    // The day the preview is of, in the shared part and in two of the outputs; the third cannot be worked out.
    json days = tools({{"operation", "template"}, {"text", "${let d = addDays(today(), 1)}"},
                       {"outputs", {"${format(d, \"YYYY-MM-DD\")} $$", "${upper(\"Café\")}", "${1 / 0}"}},
                       {"date", "2028-02-28"}});
    CHECK(days["ok"] == true && days["texts"].size() == 3);
    CHECK(days["texts"][0] == "2028-02-29 $" && days["texts"][1] == "CAFÉ" && days["texts"][2] == "");
    CHECK(days["error"]["output"] == 3 && days["error"]["key"].get<std::string>().rfind("phrases.template_error_", 0) == 0);
    days = tools({{"operation", "template"}, {"text", ""}, {"outputs", {"a", "x${nothing}"}}});
    CHECK(days["error"]["output"] == 2 && days["error"]["line"] == 1 && days["error"]["column"].get<int>() > 1);
    const json expanded = tools({{"operation", "expand"}, {"texts", {"没有日期", ""}}});
    CHECK(expanded["texts"].size() == 2 && expanded["texts"][0].is_null() && expanded["texts"][1].is_null());
}

} // namespace

int main(int argc, char** argv) {
    if (const int skipped = init_world_tests("zhiyi-word-followers-test")) return skipped;
    const std::pair<const char*, void (*)()> cases[] = {
        {"typed_and_not_learned", test_typed_and_not_learned},
        {"not_logged", test_not_logged},
        {"revisions_and_groups", test_revisions_and_groups},
        {"a_change_that_cannot_be_written", test_a_change_that_cannot_be_written},
        {"the_index", test_the_index},
        {"parts_nobody_has", test_parts_nobody_has},
        {"a_broken_part", test_a_broken_part},
        {"too_many", test_too_many},
        {"the_file_of_before", test_the_file_of_before},
        {"a_backup", test_a_backup},
        {"a_mixed_file", test_a_mixed_file},
        {"what_a_choice_can_do", test_what_a_choice_can_do},
        {"many_rows", test_many_rows},
        {"left_folders", test_left_folders},
        {"templates", test_templates},
    };
    for (const auto& [name, run] : cases) {
        if (argc > 1 && std::string(argv[1]) != name) continue;
        const int before = test_support::failures();
        run();
        std::printf("%s %s\n", test_support::failures() == before ? "ok    " : "FAILED", name);
        std::fflush(stdout);
    }
    test_support::remove_tree(root());
    return test_support::failures() == 0 ? 0 : 1;
}
