// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The scheme manager's commands (manage_mac.h): what a pack of somebody else's may do (nothing
// outside the schemes folder), what is installed, listed, checked, shown, exported and removed.
// Everything lies in a temporary folder. Nothing reaches the Trash: every command is given its
// own function for a folder that would go there.

#include <CommonCrypto/CommonDigest.h>
#include <sys/stat.h>
#include <unistd.h>

#include <cstdio>
#include <cstdlib>
#include <string>
#include <utility>
#include <vector>

#include <json.hpp>

#include <cxxime/data_path.h>
#include <zhiyi/file.h>

#include "manage_mac.h"
#include "miniz.h"
#include "test_support.h"

namespace {

using json = nlohmann::json;

std::string g_root;  // of this run, '/' at the end
std::string g_user;  // the user data folder

std::vector<std::string> g_trashed;  // where "trashed" folders went
bool g_trash_works = true;

bool trash(const std::string& path) {
    if (!g_trash_works) return false;
    const std::string to = g_root + "trash-" + std::to_string(g_trashed.size() + 1);
    if (::rename(path.c_str(), to.c_str()) != 0) return false;
    g_trashed.push_back(to);
    return true;
}

bool exists(const std::string& path) {
    struct stat status {};
    return ::lstat(path.c_str(), &status) == 0;
}

std::string read(const std::string& path) {
    std::string text;
    zhiyi::platform::read_file(path, 8 << 20, &text);
    return text;
}

void write(const std::string& path, const std::string& bytes) {
    const std::size_t slash = path.find_last_of('/');
    zhiyi::platform::create_directories(path.substr(0, slash));
    CHECK(zhiyi::platform::write_file_atomically(path, bytes));
}

std::string sha256_hex(const std::string& bytes) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH] = {};
    CC_SHA256(bytes.data(), static_cast<CC_LONG>(bytes.size()), digest);
    std::string hex;
    for (const unsigned char c : digest) {
        char pair[3] = {};
        std::snprintf(pair, sizeof(pair), "%02x", c);
        hex += pair;
    }
    return hex;
}

// Names with "XX/" in them are written as "../" and with "YY/" as "/y/" (the writer itself refuses
// such names).
std::string make_zip(const std::string& name, const std::vector<std::pair<std::string, std::string>>& entries) {
    mz_zip_archive zip = {};
    CHECK(mz_zip_writer_init_heap(&zip, 0, 0));
    for (const auto& entry : entries) {
        CHECK(mz_zip_writer_add_mem(&zip, entry.first.c_str(), entry.second.data(), entry.second.size(),
                                    MZ_DEFAULT_COMPRESSION));
    }
    void* data = nullptr;
    size_t size = 0;
    CHECK(mz_zip_writer_finalize_heap_archive(&zip, &data, &size));
    std::string bytes(static_cast<const char*>(data), size);
    mz_free(data);
    mz_zip_writer_end(&zip);
    for (const auto& [from, to] : {std::pair<const char*, const char*>{"XX/", "../"}, {"YY/", "/y/"}}) {
        for (std::size_t at = bytes.find(from); at != std::string::npos; at = bytes.find(from, at)) {
            bytes.replace(at, 3, to);
        }
    }
    const std::string path = g_root + "zips/" + name + ".zip";
    write(path, bytes);
    return path;
}

std::vector<std::string> names_in(const std::string& zip_path) {
    std::vector<std::string> names;
    const std::string bytes = read(zip_path);
    mz_zip_archive zip = {};
    if (!mz_zip_reader_init_mem(&zip, bytes.data(), bytes.size(), 0)) return names;
    for (mz_uint i = 0; i < mz_zip_reader_get_num_files(&zip); ++i) {
        char name[256] = {};
        mz_zip_reader_get_filename(&zip, i, name, sizeof(name));
        names.emplace_back(name);
    }
    mz_zip_reader_end(&zip);
    return names;
}

struct Answer {
    int status = -1;
    json value;        // discarded when the output is not one JSON object
    std::string text;  // as printed
    std::string errors;
};

Answer run(const std::vector<std::string>& args) {
    Answer answer;
    cxxime::scheme_tool::Environment environment;
    environment.out = [&](const std::string& text) { answer.text += text; };
    environment.err = [&](const std::string& text) { answer.errors += text; };
    environment.trash = trash;
    answer.status = cxxime::scheme_tool::manage(args, environment);
    answer.value = json::parse(answer.text, nullptr, false);
    return answer;
}

std::string shuangpin_json(const std::string& id, const std::string& name) {
    json pack = json::parse(read(ZHIYI_SOURCE_DATA "/schemes/shuangpin/xiaohe_shuangpin/scheme.json"));
    pack["id"] = id;
    pack["name"] = name;
    pack["name_en"] = name + " EN";
    pack["license"] = "CC0-1.0";
    pack.erase("$schema");
    return pack.dump(2);
}

std::string aux_json(const std::string& id, const std::string& name) {
    return json{{"schema_version", 1},
                {"kind", "aux_code"},
                {"id", id},
                {"name", name},
                {"version", "3"},
                {"author", "someone"},
                {"license", "CC0-1.0"},
                {"aux_code",
                 {{"alphabet", "abcdefghijklmnopqrstuvwxyz"}, {"max_code_len", 2}, {"data", "chars.tsv"},
                  {"match", "prefix"}}}}
        .dump(2);
}

const char* const kChars = "的\tab\n一\tcd\n是\tef,eg\n在\tgh\n";

json entry(const char* kind, const std::string& ref) {
    const Answer answer = run({"list"});
    CHECK(answer.status == cxxime::scheme_tool::kExitDone);
    for (const json& item : answer.value.at(kind)) {
        if (item.at("ref") == ref) return item;
    }
    return json();
}

bool no_staging_left() {
    for (const char* folder : {"/schemes", "/schemes/shuangpin", "/schemes/aux_code"}) {
        const std::string command = "/bin/ls -A '" + g_user + folder + "' 2>/dev/null | /usr/bin/grep -q '^\\.staging'";
        if (std::system(command.c_str()) == 0) return false;
    }
    return true;
}

void test_built_in() {
    const Answer answer = run({"list"});
    CHECK(answer.status == 0 && answer.value.at("ok") == true);
    CHECK(answer.value.at("shuangpin").size() == 6);  // five and Shoudao (Windows 1.8.3, #75)
    CHECK(answer.value.at("aux").size() == 4);
    const json xiaohe = entry("shuangpin", "xiaohe_shuangpin");
    CHECK(xiaohe.at("builtin") == true && xiaohe.at("state") == "ok");
    CHECK(xiaohe.at("label_key") == "general.shuangpin_xiaohe");
    CHECK(xiaohe.at("name") == "小鹤双拼" && xiaohe.at("name_en") == "Xiaohe Shuangpin");
    CHECK(xiaohe.at("can_delete") == false && xiaohe.at("can_export") == true && xiaohe.at("selectable") == true);
    CHECK(entry("aux", "components").at("state") == "ok");
    CHECK(entry("aux", "wubi").at("state") == "no_data");
    CHECK(entry("aux", "user").at("state") == "no_data" && entry("aux", "user").at("can_export") == false);
}

void test_import() {
    const std::string pack = make_zip("moqi", {{"moqi/scheme.json", shuangpin_json("moqi", "墨奇")},
                                               {"moqi/LICENSE.txt", "made up"},
                                               {"moqi/notes.md", "not a pack file"}});
    Answer answer = run({"import", pack});
    CHECK(answer.status == 0);
    CHECK(answer.value.at("ok") == true && answer.value.at("kind") == "shuangpin");
    CHECK(answer.value.at("ref") == "custom:moqi");
    CHECK(answer.value.at("ignored_files") == json::array({"moqi/notes.md"}) ||
          answer.value.at("ignored_files") == json::array({"notes.md"}));
    const std::string folder = g_user + "/schemes/shuangpin/moqi";
    CHECK(exists(folder + "/scheme.json") && exists(folder + "/LICENSE.txt") && exists(folder + "/.report.json"));
    CHECK(!exists(folder + "/notes.md"));
    CHECK(no_staging_left());

    const json listed = entry("shuangpin", "custom:moqi");
    CHECK(listed.at("builtin") == false && listed.at("can_delete") == true && listed.at("selectable") == true);
    CHECK(listed.at("state") == "ok" || listed.at("state") == "warnings");
    CHECK(listed.at("name") == "墨奇" && listed.at("name_en") == "墨奇 EN");
    CHECK(listed.at("folder") == folder);

    const std::string codes = make_zip("codes", {{"scheme.json", aux_json("codes", "码")}, {"chars.tsv", kChars}});
    answer = run({"import", codes});
    CHECK(answer.status == 0 && answer.value.at("kind") == "aux" && answer.value.at("ref") == "custom:codes");
    CHECK(entry("aux", "custom:codes").at("state") == "ok");

    // Taken: nothing changes, and the id "keep both" would use is named.
    answer = run({"import", codes});
    CHECK(answer.status == cxxime::scheme_tool::kExitRefused);
    CHECK(answer.value.at("id_taken") == true && answer.value.at("error_key") == "scheme.import_exists");
    CHECK(answer.value.at("error_args") == json::array({"codes"}) && answer.value.at("free_id") == "codes-2");
    CHECK(g_trashed.empty());
    answer = run({"import", codes, "--rename"});
    CHECK(answer.status == 0 && answer.value.at("renamed") == true && answer.value.at("ref") == "custom:codes-2");
    CHECK(entry("aux", "custom:codes-2").at("name") == "码 (2)");

    // Replaced: the old folder goes where removed packs go, only then.
    g_trash_works = false;
    answer = run({"import", codes, "--replace"});
    CHECK(answer.status == 1 && answer.value.at("error_key") == "scheme.err_disk");
    CHECK(exists(g_user + "/schemes/aux_code/codes/chars.tsv") && no_staging_left());
    g_trash_works = true;
    answer = run({"import", codes, "--replace"});
    CHECK(answer.status == 0 && answer.value.at("replaced") == true);
    CHECK(g_trashed.size() == 1 && exists(g_trashed.back() + "/chars.tsv"));
}

void test_untrusted() {
    const std::string manifest = shuangpin_json("evil", "evil");
    const struct {
        const char* name;
        std::vector<std::pair<std::string, std::string>> files;
        const char* error_key;
    } refused[] = {
        {"escape", {{"scheme.json", manifest}, {"XX/outside.txt", "x"}}, "scheme.err_zip"},
        {"deep", {{"a/XX/XX/scheme.json", manifest}}, "scheme.err_zip"},
        {"absolute", {{"scheme.json", manifest}, {"YY/zhiyi-scheme-test", "x"}}, "scheme.err_zip"},
        {"skin", {{"skin.json", "{}"}}, "scheme.err_is_skin"},
        {"package", {{"glossary.json", "{}"}}, "scheme.err_is_offline_pack"},
        {"nothing", {{"readme.txt", "x"}}, "scheme.err_not_package"},
        {"two", {{"a/scheme.json", manifest}, {"b/scheme.json", manifest}}, "scheme.err_not_package"},
    };
    for (const auto& item : refused) {
        const Answer answer = run({"import", make_zip(item.name, item.files)});
        CHECK(answer.status == 1);
        CHECK(answer.value.at("ok") == false);
        CHECK(answer.value.at("error_key") == item.error_key);
    }
    // Refused by the format's own checks: the report says why.
    json bad = json::parse(manifest);
    bad["shuangpin"] = {{"alphabet", "abc"}};
    Answer answer = run({"import", make_zip("bad", {{"scheme.json", bad.dump()}})});
    CHECK(answer.status == 1 && !answer.value.at("issues").empty() &&
          answer.value.at("issues")[0].at("error") == true);
    bad = json::parse(manifest);
    bad["id"] = "../escape";
    answer = run({"import", make_zip("badid", {{"scheme.json", bad.dump()}})});
    CHECK(answer.status == 1);
    // (what is not UTF-8 in a name does not stop the answer)
    write(g_root + "zips/text.zip", "not a zip");
    answer = run({"import", g_root + "zips/text.zip"});
    CHECK(answer.status == 1 && answer.value.at("error_key") == "scheme.err_zip");
    answer = run({"import", g_root + "zips/\xff\xfe.zip"});
    CHECK(answer.status == 1 && !answer.value.is_discarded());
    CHECK(!exists(g_user + "/schemes/outside.txt") && !exists(g_user + "/outside.txt") &&
          !exists(g_root + "outside.txt"));
    CHECK(!exists(g_user + "/schemes/shuangpin/evil") && no_staging_left());
}

void test_states() {
    // Copied in by hand: not checked; broken: listed, so that it can be removed, never offered.
    write(g_user + "/schemes/shuangpin/hand/scheme.json", shuangpin_json("hand", "手"));
    write(g_user + "/schemes/shuangpin/broken/scheme.json", "{");
    CHECK(entry("shuangpin", "custom:hand").at("state") == "not_checked");
    json broken = entry("shuangpin", "custom:broken");
    CHECK(broken.at("state") == "failed" && broken.at("selectable") == false && broken.at("can_delete") == true);
    CHECK(!broken.at("error").get<std::string>().empty());

    Answer answer = run({"check", "shuangpin", "custom:hand"});
    CHECK(answer.status == 0 && answer.value.at("ok") == true);
    CHECK(entry("shuangpin", "custom:hand").at("state") != "not_checked");
    write(g_user + "/schemes/shuangpin/hand/scheme.json", shuangpin_json("hand", "手手"));
    CHECK(entry("shuangpin", "custom:hand").at("state") == "changed");
    answer = run({"check", "shuangpin", "custom:broken"});
    CHECK(answer.status == 1 && answer.value.at("ok") == false && !answer.value.at("issues").empty());
    answer = run({"check", "shuangpin", "xiaohe_shuangpin"});
    CHECK(answer.status == 1 && !answer.value.contains("issues"));

    // A link left where the report is written is replaced, not written through.
    write(g_root + "precious", "keep");
    const std::string temporary = g_user + "/schemes/shuangpin/hand/.report.json.tmp";
    CHECK(::symlink((g_root + "precious").c_str(), temporary.c_str()) == 0);
    answer = run({"check", "shuangpin", "custom:hand"});
    CHECK(answer.status == 0);
    CHECK(read(g_root + "precious") == "keep");
    // A report that was edited or damaged: a value of another type does not end the list.
    CHECK(run({"check", "shuangpin", "custom:hand"}).status == 0);  // of the file as it is now
    const std::string report_path = g_user + "/schemes/shuangpin/hand/.report.json";
    const json saved = json::parse(read(report_path));
    const auto state_with = [&](const json::json_pointer& where, const json& value) {
        json damaged = saved;
        damaged[where] = value;
        write(report_path, damaged.dump());
        return entry("shuangpin", "custom:hand").value("state", std::string());
    };
    for (const char* where : {"/report_version", "/compiler", "/errors", "/warnings"}) {
        CHECK(state_with(json::json_pointer(where), "x") == "not_checked");
    }
    for (const char* where : {"/files/scheme.json/size", "/files/scheme.json/mtime"}) {
        CHECK(state_with(json::json_pointer(where), "x") == "changed");
    }
    json failed = saved;
    failed["errors"] = 1;
    failed["first_error"] = 7;
    write(report_path, failed.dump());
    CHECK(entry("shuangpin", "custom:hand").value("error", std::string()) == "scheme.err_load_failed");
    for (const char* text : {"[]", "{", "null"}) {
        write(report_path, text);
        CHECK(entry("shuangpin", "custom:hand").value("state", std::string()) == "not_checked");
    }
    write(report_path, saved.dump());

    // A pack folder that is a link is not one.
    CHECK(::symlink((g_user + "/schemes/shuangpin/hand").c_str(),
                    (g_user + "/schemes/shuangpin/linked").c_str()) == 0);
    CHECK(entry("shuangpin", "custom:linked").is_null());
    answer = run({"remove", "shuangpin", "custom:linked"});
    CHECK(answer.status == 1 && answer.value.at("error_key") == "scheme.err_not_found");
}

void test_view() {
    Answer answer = run({"view", "shuangpin", "xiaohe_shuangpin"});
    CHECK(answer.status == 0 && answer.value.at("keys").size() == 26);
    CHECK(answer.value.at("keys")[0].at("key") == "q" && answer.value.at("keys")[0].at("finals")[0] == "iu");
    CHECK(!answer.value.at("zero_initials").empty());
    answer = run({"view", "aux", "custom:codes"});
    CHECK(answer.status == 0 && answer.value.at("characters") == 4 && answer.value.at("common_total") == 3500);
    CHECK(answer.value.at("samples").size() == 4);
    answer = run({"view", "aux", "wubi"});
    CHECK(answer.status == 1 && answer.value.at("ok") == false);
    answer = run({"view", "aux", "custom:none"});
    CHECK(answer.status == 1 && answer.value.at("error_key") == "scheme.err_not_found");
}

void test_export_and_remove() {
    const std::string out = g_root + "out/codes.zip";
    write(g_root + "out/codes.zip.part", "the user's own file");
    Answer answer = run({"export", "aux", "custom:codes", out});
    CHECK(answer.status == 0 && answer.value.at("ok") == true);
    CHECK(names_in(out) == std::vector<std::string>({"codes/scheme.json", "codes/chars.tsv"}));
    CHECK(read(g_root + "out/codes.zip.part") == "the user's own file");
    answer = run({"export", "aux", "components", g_root + "out/components.zip"});
    CHECK(answer.status == 0 && names_in(g_root + "out/components.zip").size() == 2);
    answer = run({"export", "aux", "user", g_root + "out/user.zip"});
    CHECK(answer.status == 1 && answer.value.at("error_key") == "scheme.err_nothing_to_export");
    CHECK(!exists(g_root + "out/user.zip"));
    answer = run({"export", "aux", "custom:codes", g_root + "no/such/folder/codes.zip"});
    CHECK(answer.status == 1 && answer.value.at("error_key") == "scheme.err_export_write");
    // What was exported imports again.
    answer = run({"import", out, "--rename"});
    CHECK(answer.status == 0);

    answer = run({"remove", "shuangpin", "xiaohe_shuangpin"});
    CHECK(answer.status == 1 && answer.value.at("error_key") == "scheme.err_builtin_delete");
    const std::size_t before = g_trashed.size();
    g_trash_works = false;
    answer = run({"remove", "aux", "custom:codes"});
    CHECK(answer.status == 1 && answer.value.at("error_key") == "scheme.err_delete");
    CHECK(exists(g_user + "/schemes/aux_code/codes/chars.tsv"));
    g_trash_works = true;
    answer = run({"remove", "aux", "custom:codes"});
    CHECK(answer.status == 0 && answer.value.at("fallback") == "components");
    CHECK(!exists(g_user + "/schemes/aux_code/codes") && g_trashed.size() == before + 1);
    CHECK(entry("aux", "custom:codes").is_null());
    answer = run({"remove", "shuangpin", "custom:broken"});
    CHECK(answer.status == 0 && answer.value.at("fallback") == "xiaohe_shuangpin");
}

// Issue #91 (Windows 1.9.1): a file that is not a zip is read as a plain aux-code table and installed
// as the pack it makes; a CSV of several schemes asks for its column (--column); the share of lines
// that may be skipped is the settings' tables.import_max_bad_ratio.
void test_import_tables() {
    // One line in four skipped: refused at the default ratio (0.05)...
    const std::string table = g_root + "tables/ZRM-moran.txt";
    write(table, "张=gc\n张=zh\n的=bq\n中国=zg\n");
    Answer answer = run({"import", table});
    CHECK(answer.status == 1 && answer.value.at("ok") == false);
    CHECK(answer.value.at("error_key") == "aux_import.err_bad_lines");
    CHECK(answer.value.at("converted") == true && answer.value.at("skipped") == 1);
    CHECK(!exists(g_user + "/schemes/aux_code/zrm-moran") && no_staging_left());
    // ...taken at the ratio of the user's settings file.
    write(g_user + "/default.json", R"({"tables": {"import_max_bad_ratio": 0.5}})");
    answer = run({"import", table});
    CHECK(answer.status == 0 && answer.value.at("ok") == true);
    CHECK(answer.value.at("kind") == "aux" && answer.value.at("ref") == "custom:zrm-moran");
    CHECK(answer.value.at("converted") == true && answer.value.at("format") == "char=code");
    CHECK(answer.value.at("encoding") == "utf-8");
    CHECK(answer.value.at("chars") == 2 && answer.value.at("skipped") == 1);
    CHECK(answer.value.at("skipped_examples") == json::array({"4: 中国=zg"}));
    const std::string pack = g_user + "/schemes/aux_code/zrm-moran";
    CHECK(exists(pack + "/scheme.json") && exists(pack + "/.report.json"));
    CHECK(read(pack + "/chars.tsv").find("张\tgc,zh\n") != std::string::npos);
    const json source = json::parse(read(pack + "/scheme.json"), nullptr, false);
    CHECK(!source.is_discarded() && source.at("converted_from").at("file") == "ZRM-moran.txt");
    CHECK(source.at("converted_from").at("format") == "char=code");
    const json listed = entry("aux", "custom:zrm-moran");
    CHECK(listed.at("name") == "ZRM-moran" && listed.at("selectable") == true);
    CHECK(listed.at("state") == "ok" || listed.at("state") == "warnings");
    CHECK(no_staging_left());
    // Again: the id is taken, as for a zip; keep both.
    answer = run({"import", table});
    CHECK(answer.status == 1 && answer.value.at("id_taken") == true && answer.value.at("free_id") == "zrm-moran-2");
    answer = run({"import", table, "--rename"});
    CHECK(answer.status == 0 && answer.value.at("ref") == "custom:zrm-moran-2");

    // A CSV of two schemes: nothing done, their names; then the column chosen (0 = the first).
    const std::string csv = g_root + "tables/aux_code.csv";
    write(csv, "#,万象,自然码\n张,弓长 gc,弓长gz\n的,白勺 bs,白勺bq\n");
    answer = run({"import", csv});
    CHECK(answer.status == 1 && answer.value.at("ok") == false);
    CHECK(answer.value.at("needs_column") == true && answer.value.at("columns") == json::array({"万象", "自然码"}));
    CHECK(answer.value.at("error_key") == "");
    CHECK(!exists(g_user + "/schemes/aux_code/aux_code-1") && !exists(g_user + "/schemes/aux_code/aux_code-2"));
    answer = run({"import", csv, "--column", "1"});
    CHECK(answer.status == 0 && answer.value.at("ref") == "custom:aux_code-2");
    CHECK(answer.value.at("format") == "csv 自然码" && !answer.value.contains("needs_column"));
    CHECK(read(g_user + "/schemes/aux_code/aux_code-2/chars.tsv").find("张\tgz") != std::string::npos);
    CHECK(entry("aux", "custom:aux_code-2").at("name") == "自然码 (aux_code)");
    answer = run({"import", csv, "--column", "0", "--rename"});
    CHECK(answer.status == 0 && answer.value.at("ref") == "custom:aux_code-1");
    answer = run({"import", csv, "--column", "7"});  // no such column: no codes
    CHECK(answer.status == 1 && answer.value.at("error_key") == "aux_import.err_no_codes");

    // GBK, as many older tables are; the name of a file not in letters gets an id of its hash.
    const std::string gbk = g_root + "tables/\xe6\xb1\x89\xe5\xbf\x83.txt";  // 汉心.txt
    write(gbk, "\xd5\xc5=gc\n\xb5\xc4=bq\n");                             // 张=gc 的=bq
    answer = run({"import", gbk});
    CHECK(answer.status == 0 && answer.value.at("encoding") == "gbk" && answer.value.at("chars") == 2);
    CHECK(answer.value.at("id").get<std::string>().rfind("aux-", 0) == 0);

    // A code of a line that is not one is left out and said (Windows 1.9.3).
    write(g_root + "tables/odd.txt", "张=gc,x9\n的=bq\n");
    answer = run({"import", g_root + "tables/odd.txt"});
    CHECK(answer.status == 0 && answer.value.at("chars") == 2 && answer.value.at("dropped") == 1);
    CHECK(answer.value.at("dropped_examples").size() == 1 && answer.value.at("reading") == "");
    CHECK(answer.value.at("no_aux") == 0);

    // Codes that start with the reading (小鹤音形): it is taken off; 人 has nothing else.
    write(g_root + "tables/xhyx.txt", "张=vhgi\n的=debq\n中=vskl\n国=gowy\n好=hcnz\n人=rf\n");
    answer = run({"import", g_root + "tables/xhyx.txt"});
    CHECK(answer.status == 0 && answer.value.at("reading") == "general.shuangpin_xiaohe");
    CHECK(answer.value.at("chars") == 5 && answer.value.at("no_aux") == 1);
    const std::string taken = read(g_user + "/schemes/aux_code/xhyx/chars.tsv");
    CHECK(taken.find("张\tgi\n") != std::string::npos && taken.find("人") == std::string::npos);
    write(g_root + "tables/readings.txt", "张=zhang\n的=de\n中=zhong\n国=guo\n");
    answer = run({"import", g_root + "tables/readings.txt"});
    CHECK(answer.status == 1 && answer.value.at("error_key") == "aux_import.err_only_reading");

    // Refused: no codes, a phrase table, an empty file; none is installed.
    write(g_root + "tables/words.txt", "你好\n世界\n");
    answer = run({"import", g_root + "tables/words.txt"});
    CHECK(answer.status == 1 && answer.value.at("error_key") == "aux_import.err_no_codes");
    CHECK(answer.value.at("error_args").size() == 2);
    write(g_root + "tables/sogou.txt", "z,2=这\nweiehh,1=隈\n");
    answer = run({"import", g_root + "tables/sogou.txt"});
    CHECK(answer.status == 1 && answer.value.at("error_key") == "aux_import.err_phrase_table");
    write(g_root + "tables/empty.txt", "# nothing\n\n");
    answer = run({"import", g_root + "tables/empty.txt"});
    CHECK(answer.status == 1 && answer.value.at("error_key") == "aux_import.err_empty");
    answer = run({"import", g_root + "tables/missing.txt"});
    CHECK(answer.status == 1 && answer.value.at("error_key") == "aux_import.err_read");
    CHECK(!exists(g_user + "/schemes/aux_code/words") && !exists(g_user + "/schemes/aux_code/sogou"));
    // A zip by its first bytes is read as a zip whatever its name says.
    const std::string zipped = make_zip("named-txt", {{"scheme.json", aux_json("zipped", "z")}, {"chars.tsv", kChars}});
    const std::string renamed = g_root + "tables/zipped.txt";
    CHECK(::rename(zipped.c_str(), renamed.c_str()) == 0);
    answer = run({"import", renamed});
    CHECK(answer.status == 0 && answer.value.at("ref") == "custom:zipped" && !answer.value.contains("converted"));
    CHECK(no_staging_left());
    ::unlink((g_user + "/default.json").c_str());
}

void test_usage() {
    const std::vector<std::vector<std::string>> wrong = {
        {},
        {"list", "extra"},
        {"list", "--json"},
        {"import"},
        {"import", "a.zip", "--replace", "--rename"},
        {"import", "a.csv", "--column"},
        {"import", "a.csv", "--column", "x"},
        {"import", "a.csv", "--column", "-1"},
        {"import", "a.csv", "--column", "1", "--column", "2"},
        {"export", "aux", "components"},
        {"remove", "both", "components"},
        {"view", "aux"},
        {"frobnicate", "aux", "x"},
    };
    for (const auto& args : wrong) {
        const Answer answer = run(args);
        CHECK(answer.status == cxxime::scheme_tool::kExitUsage);
        CHECK(answer.text.empty() && !answer.errors.empty());
    }
    CHECK(cxxime::scheme_tool::is_management_command("list"));
    CHECK(!cxxime::scheme_tool::is_management_command("validate"));
    CHECK(!cxxime::scheme_tool::is_management_command("compile"));
}

}  // namespace

int main() {
    const char* bundle = std::getenv("ZHIYI_TEST_DATA_DIR");
    if (!bundle || !*bundle) {
        std::printf("ZHIYI_TEST_DATA_DIR is not set\n");
        return 1;
    }
    std::string temporary = test_support::make_temp_dir("zhiyi-scheme-test");
    char resolved[4096] = {};
    if (realpath(temporary.c_str(), resolved)) temporary = resolved;
    g_root = temporary + "/";
    // Preferences and every default folder are below the temporary folder.
    setenv("ZHIYI_HOME", g_root.c_str(), 1);

    const std::string data = g_root + "data/";
    write(data + "pinyin.spellings.bin", read(std::string(bundle) + "/pinyin.spellings.bin"));
    // The characters' readings (a large file: linked).
    CHECK(::symlink((std::string(bundle) + "/pinyin.dict.bin").c_str(), (data + "pinyin.dict.bin").c_str()) == 0);
    for (const char* id : {"microsoft", "xiaohe", "ziranma", "sogou", "abc"}) {
        const std::string file = std::string("schemes/shuangpin/") + id + "_shuangpin/scheme.json";
        const std::string text = read(ZHIYI_SOURCE_DATA "/" + file);
        CHECK(!text.empty());
        write(data + file, text);
    }
    // (a built-in pack states its data's hash)
    json built_in = json::parse(aux_json("components", "部件"));
    built_in["aux_code"]["data_sha256"] = sha256_hex(kChars);
    write(data + "auxcode/components.scheme.json", built_in.dump());
    write(data + "auxcode/components.chars.tsv", kChars);
    cxxime::set_data_dir(data);
    g_user = g_root + "user";
    zhiyi::platform::create_directories(g_user);
    cxxime::set_user_data_dir(g_user);

    test_built_in();
    test_import();
    test_untrusted();
    test_states();
    test_view();
    test_export_and_remove();
    test_import_tables();
    test_usage();

    if (test_support::failures().load() != 0) {
        std::printf("%d check(s) failed; the files are in %s\n", test_support::failures().load(), temporary.c_str());
        return 1;
    }
    test_support::remove_tree(temporary);
    std::printf("mac_scheme_manage_test: ok\n");
    return 0;
}
