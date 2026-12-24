// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// User skins without a window: what is refused and what is installed (skin_manage), the pictures
// and the crash guard (skin_decode), the input method's loader (skin_loader), the look the shell
// gets (skin_look) and the zhiyi-skin command (skin_tool). Everything lies in a temporary folder.
// Nothing reaches the Trash: every call that would move a folder away is given its own function.

#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

#include <algorithm>
#include <cstring>
#include <string>
#include <utility>
#include <vector>

#include <json.hpp>

#include <cxxime/config.h>
#include <cxxime/data_path.h>
#include <cxxime/skin_decode.h>
#include <cxxime/skin_look.h>
#include <cxxime/skin_manage.h>
#include <cxxime/skin_package.h>
#include <zhiyi/file.h>

#include "miniz.h"
#include "skin_files_mac.h"
#include "skin_loader.h"
#include "skin_tool.h"
#include "test_support.h"

namespace {

using json = nlohmann::json;

std::string g_root;  // of this run, '/' at the end
std::string g_user;  // the user data folder
std::string g_data;  // the packaged data: themes.json, default.json, skins/templates

// Where "recycled" folders go instead of the Trash.
std::vector<std::wstring> g_recycled;
bool g_recycler_works = true;

bool recycle(const std::wstring& path) {
    if (!g_recycler_works) return false;
    const std::string from = cxxime::skin_files::to_utf8(path);
    static int counter = 0;
    const std::string to = g_root + "recycled-" + std::to_string(++counter);
    if (::rename(from.c_str(), to.c_str()) != 0) return false;
    g_recycled.push_back(path);
    return true;
}

std::wstring wide(const std::string& text) { return cxxime::skin_files::to_wide(text); }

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

std::string figure_json() { return read(g_data + "skins/templates/figure/skin.json"); }
std::string figure_png() { return read(g_data + "skins/templates/figure/assets/figure.png"); }

// A copy of the "figure" template as a source folder.
std::string make_source(const std::string& name) {
    const std::string folder = g_root + "sources/" + name;
    write(folder + "/skin.json", figure_json());
    write(folder + "/assets/figure.png", figure_png());
    return folder;
}

// Names with "XX/" in them are written as "../" (the writer itself refuses such names).
std::string make_zip(const std::vector<std::pair<std::string, std::string>>& entries) {
    mz_zip_archive zip = {};
    CHECK(mz_zip_writer_init_heap(&zip, 0, 0));
    for (const auto& entry : entries) {
        CHECK(mz_zip_writer_add_mem(&zip, entry.first.c_str(), entry.second.data(), entry.second.size(),
                                    MZ_BEST_COMPRESSION));
    }
    void* buffer = nullptr;
    std::size_t size = 0;
    CHECK(mz_zip_writer_finalize_heap_archive(&zip, &buffer, &size));
    std::string out(static_cast<const char*>(buffer), size);
    mz_free(buffer);
    mz_zip_writer_end(&zip);
    for (std::size_t at = out.find("XX/"); at != std::string::npos; at = out.find("XX/", at + 3)) {
        out.replace(at, 3, "../");
    }
    return out;
}

// Marks every entry of the archive as a Unix file of this mode, which miniz's writer cannot.
std::string with_unix_mode(std::string zip, unsigned mode) {
    for (std::size_t at = zip.find("PK\x01\x02"); at != std::string::npos; at = zip.find("PK\x01\x02", at + 4)) {
        zip[at + 5] = 3;  // made on Unix
        for (int b = 0; b < 4; ++b) zip[at + 38 + b] = static_cast<char>((mode << 16) >> (8 * b));
    }
    return zip;
}

cxxime::SkinImportResult import(const std::string& source, const std::string& id = "",
                                cxxime::SkinCollision collision = cxxime::SkinCollision::kFail) {
    cxxime::SkinImportOptions options;
    options.id = id;
    options.collision = collision;
    options.recycle = recycle;
    return cxxime::import_skin(cxxime::default_skin_roots(), source, options);
}

std::string skins() { return g_user + "skins/"; }

std::vector<std::string> ids() {
    std::vector<std::string> result;
    for (const cxxime::SkinEntry& entry : cxxime::list_skins(cxxime::default_skin_roots())) result.push_back(entry.id);
    return result;
}

void fresh_user(const char* name) {
    g_user = g_root + name + "/";
    zhiyi::platform::create_directories(g_user + "skins");
    cxxime::set_user_data_dir(g_user);
    g_recycled.clear();
    g_recycler_works = true;
}

// ---- management ----

void test_import() {
    fresh_user("import");
    const std::string archive = g_root + "good.zip";
    write(archive, make_zip({{"My Skin/skin.json", figure_json()},
                             {"My Skin/assets/figure.png", figure_png()},
                             {"My Skin/tool.exe", "not part of a skin"}}));
    const char quarantine[] = "0083;00000000;Safari;";
    CHECK(setxattr(archive.c_str(), "com.apple.quarantine", quarantine, sizeof(quarantine) - 1, 0, 0) == 0);

    const cxxime::SkinImportResult done = import(archive);
    CHECK(done.ok && done.id == "my-skin" && !done.replaced);
    CHECK(exists(skins() + "my-skin/skin.json") && exists(skins() + "my-skin/assets/figure.png"));
    CHECK(done.ignored_files == 1 && !exists(skins() + "my-skin/tool.exe"));
    CHECK(!exists(skins() + ".staging") || cxxime::list_skin_ids(cxxime::default_skin_roots()).size() == 1);
    // What came from the internet stays marked so.
    char value[64] = {};
    CHECK(getxattr((skins() + "my-skin/skin.json").c_str(), "com.apple.quarantine", value, sizeof(value), 0, 0) > 0);
    CHECK(getxattr((skins() + "my-skin/assets/figure.png").c_str(), "com.apple.quarantine", value,
                   sizeof(value), 0, 0) > 0);

    // The same id again: refused, renamed, replaced.
    const std::string folder = make_source("my-skin");
    const cxxime::SkinImportResult taken = import(folder);
    CHECK(!taken.ok && taken.id_taken && taken.suggested_id == "my-skin-2");
    const cxxime::SkinImportResult renamed = import(folder, "", cxxime::SkinCollision::kRename);
    CHECK(renamed.ok && renamed.id == "my-skin-2");
    write(skins() + "my-skin/old-only.txt", "of the replaced skin");
    const cxxime::SkinImportResult replaced = import(folder, "", cxxime::SkinCollision::kReplace);
    CHECK(replaced.ok && replaced.replaced && replaced.id == "my-skin");
    CHECK(!exists(skins() + "my-skin/old-only.txt") && g_recycled.size() == 1);

    // A recycler that fails: the import still works, the old folder waits in .staging (never
    // deleted), and the next import recycles it.
    g_recycler_works = false;
    write(skins() + "my-skin/old-only.txt", "of the replaced skin");
    CHECK(import(folder, "", cxxime::SkinCollision::kReplace).ok);
    CHECK(!exists(skins() + "my-skin/old-only.txt") && g_recycled.size() == 1);
    g_recycler_works = true;
    CHECK(import(folder, "other").ok);
    CHECK(g_recycled.size() == 2);

    // Nothing of a skin is a program: the x and setuid bits of an archive are not kept.
    const std::string programs = g_root + "programs.zip";
    write(programs, with_unix_mode(make_zip({{"skin.json", figure_json()},
                                             {"assets/figure.png", figure_png()},
                                             {"run.txt", "#!/bin/sh\n"}}),
                                   0104755));
    CHECK(import(programs, "programs").ok);
    for (const char* file : {"run.txt", "skin.json", "assets/figure.png"}) {
        struct stat status {};
        CHECK(::stat((skins() + "programs/" + file).c_str(), &status) == 0 && (status.st_mode & 07777) == 0600);
    }
}

void test_untrusted_sources() {
    fresh_user("untrusted");
    const std::string archive = g_root + "escape.zip";
    write(archive, make_zip({{"skin.json", figure_json()}, {"assets/figure.png", figure_png()},
                             {"XX/XX/XX/escaped.txt", "x"}}));
    const cxxime::SkinImportResult escape = import(archive, "escape");
    CHECK(!escape.ok && !escape.error_en.empty());
    CHECK(!exists(skins() + "escape") && !exists(g_root + "escaped.txt") && !exists(g_user + "escaped.txt"));

    // A picture that is a link out of the folder.
    const std::string linked = make_source("linked");
    CHECK(::unlink((linked + "/assets/figure.png").c_str()) == 0);
    write(g_root + "outside.png", figure_png());
    CHECK(::symlink((g_root + "outside.png").c_str(), (linked + "/assets/figure.png").c_str()) == 0);
    CHECK(!import(linked).ok && !exists(skins() + "linked"));
    // A folder of pictures that is a link.
    const std::string folder_link = g_root + "sources/folder-link";
    write(folder_link + "/skin.json", figure_json());
    CHECK(::symlink((make_source("elsewhere") + "/assets").c_str(), (folder_link + "/assets").c_str()) == 0);
    CHECK(!import(folder_link).ok && !exists(skins() + "folder-link"));

    // A cut-off picture is not installed.
    const std::string cut = make_source("cut");
    write(cut + "/assets/figure.png", figure_png().substr(0, figure_png().size() / 2));
    const cxxime::SkinImportResult broken = import(cut);
    CHECK(!broken.ok && !broken.diagnostics.empty() && !exists(skins() + "cut"));

    // The skins folder's staging place being a link: nothing is written through it.
    fresh_user("staging-link");
    zhiyi::platform::create_directories(g_root + "target");
    CHECK(::symlink((g_root + "target").c_str(), (skins() + ".staging").c_str()) == 0);
    CHECK(!import(make_source("plain")).ok);
    std::vector<cxxime::skin_files::Entry> written;
    CHECK(cxxime::skin_files::list(wide(g_root + "target"), &written) && written.empty());
}

void test_remove_rename() {
    fresh_user("remove");
    CHECK(import(make_source("one")).ok);
    const cxxime::SkinRoots roots = cxxime::default_skin_roots();

    CHECK(cxxime::rename_user_skin(roots, "one", "  \xE6\x88\x91\xE7\x9A\x84  ").ok);
    CHECK(cxxime::skin_entry(roots, "one").name == "\xE6\x88\x91\xE7\x9A\x84");
    CHECK(!cxxime::rename_user_skin(roots, "one", std::string(41, 'a')).ok);
    // Control characters are taken out of a name.
    CHECK(cxxime::rename_user_skin(roots, "one", "a\nb").ok && cxxime::skin_entry(roots, "one").name == "ab");
    CHECK(!cxxime::rename_user_skin(roots, "@dark", "x").ok);

    CHECK(!cxxime::remove_user_skin(roots, "@light", recycle).ok);
    CHECK(!cxxime::remove_user_skin(roots, "..", recycle).ok);
    CHECK(!cxxime::remove_user_skin(roots, "missing", recycle).ok);
    // A link in the skins folder is not removed, and what it points at stays.
    CHECK(::symlink(make_source("kept").c_str(), (skins() + "alias").c_str()) == 0);
    CHECK(!cxxime::remove_user_skin(roots, "alias", recycle).ok);
    CHECK(exists(g_root + "sources/kept/skin.json") && g_recycled.empty());
    ::unlink((skins() + "alias").c_str());

    g_recycler_works = false;
    CHECK(!cxxime::remove_user_skin(roots, "one", recycle).ok && exists(skins() + "one/skin.json"));
    g_recycler_works = true;
    CHECK(cxxime::remove_user_skin(roots, "one", recycle).ok && !exists(skins() + "one"));
    CHECK(g_recycled.size() == 1);
}

// ---- pictures and the crash guard ----

// A grey progressive JPEG of side x side pixels with this many (empty) scans after the first one.
std::string progressive_jpeg(int side, int scans) {
    const auto segment = [](int marker, const std::string& body) {
        const std::size_t size = body.size() + 2;
        return std::string{'\xFF', static_cast<char>(marker), static_cast<char>(size >> 8),
                           static_cast<char>(size & 0xFF)} + body;
    };
    const auto pack = [](std::string bits) {
        bits.append((8 - bits.size() % 8) % 8, '1');
        std::string out;
        for (std::size_t i = 0; i < bits.size(); i += 8) {
            const int byte = std::stoi(bits.substr(i, 8), nullptr, 2);
            out += static_cast<char>(byte);
            if (byte == 0xFF) out += '\0';
        }
        return out;
    };
    const auto bytes = [](std::initializer_list<int> values) {
        std::string out;
        for (const int value : values) out += static_cast<char>(value);
        return out;
    };
    const int blocks = ((side + 7) / 8) * ((side + 7) / 8);
    std::string out = bytes({0xFF, 0xD8});
    out += segment(0xDB, bytes({0}) + std::string(64, '\1'));
    out += segment(0xC2, bytes({8, side >> 8, side & 0xFF, side >> 8, side & 0xFF, 3, 1, 0x11, 0, 2, 0x11, 0, 3, 0x11, 0}));
    out += segment(0xC4, bytes({0x00, 1}) + std::string(15, '\0') + bytes({0}));                  // DC: "0" is 0
    out += segment(0xC4, bytes({0x10, 1, 1, 1}) + std::string(13, '\0') + bytes({0xE0, 0x10, 0}));  // AC: end of band
    out += segment(0xDA, bytes({3, 1, 0, 2, 0, 3, 0, 0, 0, 0})) + pack(std::string(blocks * 3, '0'));
    std::string runs;
    int left = blocks;
    for (; left >= 2; left -= std::min(left, 3)) runs += std::string("10") + (std::min(left, 3) == 3 ? "1" : "0");
    if (left) runs += "110";
    const std::string scan = segment(0xDA, bytes({1, 1, 0, 1, 63, 0})) + pack(runs);
    for (int i = 0; i < scans; ++i) out += scan;
    return out + bytes({0xFF, 0xD9});
}

// ImageIO gives up on very many scans, draws nothing and calls the picture complete.
void test_picture_that_draws_nothing() {
    const std::string folder = g_root + "sources/scans";
    write(folder + "/skin.json",
          "{\"schema_version\":1,\"name\":\"p\",\"base\":\"moon_light\",\"candidate\":{\"background_image\":"
          "{\"src\":\"a.jpg\",\"slice\":[1,1,1,1]}}}");
    for (const int scans : {1, 2000}) {
        write(folder + "/a.jpg", progressive_jpeg(64, scans));
        const cxxime::SkinLoadResult loaded = cxxime::load_skin_folder(folder + "/");
        CHECK(loaded.ok());
        if (!loaded.ok()) return;
        CHECK(cxxime::undecodable_skin_images(*loaded.package).size() == (scans == 1 ? 0u : 1u));
    }
}

void test_pictures() {
    const cxxime::SkinLoadResult loaded = cxxime::load_skin_folder(g_data + "skins/templates/figure/");
    CHECK(loaded.ok());
    if (!loaded.ok()) return;
    CHECK(cxxime::undecodable_skin_images(*loaded.package).empty());

    const std::string marker = g_root + "marker";
    std::string failed;
    CHECK(cxxime::prepare_skin_images(*loaded.package, marker, &failed) && !exists(marker));

    // The marker holds the pictures in use; one an earlier run left for others stays.
    cxxime::enter_skin_marker(marker, "now");
    CHECK(cxxime::read_skin_loading_marker(marker) == "now");
    cxxime::leave_skin_marker(marker, "now");
    CHECK(!exists(marker));
    CHECK(cxxime::write_skin_loading_marker(marker, "left-by-a-crash"));
    const std::string earlier = cxxime::read_skin_loading_marker(marker);
    cxxime::enter_skin_marker(marker, "now");
    cxxime::enter_skin_marker(marker, "now");
    cxxime::leave_skin_marker(marker, "now");
    CHECK(cxxime::read_skin_loading_marker(marker) == "now");
    cxxime::leave_skin_marker(marker, "now");
    CHECK(cxxime::read_skin_loading_marker(marker) == earlier);
    cxxime::remove_skin_loading_marker(marker);
}

// ---- the loader and the look ----

cxxime::Config config_with(const std::string& skin) {
    cxxime::Config config;
    CHECK(config.load_themes(g_data + "themes.json"));
    config.theme = "moon_light";
    config.layout = "horizontal";
    config.skin = skin;
    return config;
}

cxxime::SkinStatus status() {
    cxxime::SkinStatus result;
    cxxime::read_skin_status(g_user + "local/" + cxxime::kSkinStatusName, &result);
    return result;
}

void test_loader() {
    fresh_user("loader");
    CHECK(import(make_source("fig")).ok);
    zhiyi::platform::create_directories(g_user + "local");
    const std::string marker = g_user + "local/" + cxxime::kSkinLoadingMarkerName;
    const auto check = [&](const cxxime::SkinPackage& package, std::string* failed) {
        return cxxime::prepare_skin_images(package, marker, failed);
    };

    SkinLoader loader;
    loader.set_image_check(check);
    cxxime::Config config = config_with("fig");
    loader.apply(&config);
    CHECK(config.skin_applied && config.skin_package && config.unskinned_config);
    if (!config.skin_package) return;
    CHECK(status().ok && status().id == "fig" && !status().images_disabled);
    // "#FFF6F4" as 0x00BBGGRR, under the name of the theme in use.
    CHECK(config.preset_color_schemes.at("moon_light").back_color == 0xF4F6FF);
    CHECK(config.layout_config.round_corner_ex == 12);
    const std::string signature = config.skin_package->image_signature;
    CHECK(!signature.empty());

    const json look = cxxime::skin_look_json(*config.skin_package, "horizontal");
    CHECK(look["id"] == "fig" && look["base"] == "moon_light" && look["layout"] == "horizontal");
    CHECK(look["colors"]["background"] == "#FFF6F4FF" && look["colors"]["highlight_background"] == "#C95348FF");
    CHECK(look["shadow"]["color"] == "#00000030" && look["shadow"]["blur"] == 12);
    CHECK(look["decorations"].size() == 1);
    CHECK(look["decorations"][0]["anchor"] == "bottom_right" && look["decorations"][0]["pivot"] == "bottom_left");
    CHECK(look["decorations"][0]["draw_height"] == 56 && look["decorations"][0]["scale"] == 2);
    CHECK(exists(look["decorations"][0]["file"].get<std::string>()));
    CHECK(!look.contains("background_image") && !look.contains("preedit_icon"));

    // Broken afterwards: the version loaded before stays in use.
    write(skins() + "fig/skin.json", "{ not json");
    config = config_with("fig");
    loader.apply(&config);
    CHECK(config.skin_applied && status().using_last_good && !status().ok && !status().errors.empty());
    // A new run has no earlier version: the theme.
    SkinLoader later;
    later.set_image_check(check);
    config = config_with("fig");
    later.apply(&config);
    CHECK(!config.skin_applied && !config.skin_package && !status().using_last_good);
    // A picture that cannot be decoded is an error like any other.
    write(skins() + "fig/skin.json", figure_json());
    config = config_with("fig");
    SkinLoader refusing;
    refusing.set_image_check([](const cxxime::SkinPackage&, std::string* failed) {
        *failed = "assets/figure.png";
        return false;
    });
    refusing.apply(&config);
    CHECK(!config.skin_applied && !status().ok && !status().errors.empty());

    // A marker left by a run that died drawing these pictures: colors and geometry only.
    config = config_with("fig");
    SkinLoader again;
    again.set_image_check(check);
    again.apply(&config);
    CHECK(config.skin_package != nullptr);
    if (!config.skin_package) return;
    const std::string current = config.skin_package->image_signature;
    CHECK(cxxime::write_skin_loading_marker(marker, current));
    SkinLoader after_crash;
    after_crash.set_image_check(check);
    config = config_with("fig");
    after_crash.apply(&config);
    CHECK(config.skin_applied && config.skin_package->images_disabled && status().images_disabled);
    CHECK(config.skin_package->image_signature.empty());
    CHECK(cxxime::skin_look_json(*config.skin_package, "horizontal")["decorations"].empty());
    CHECK(exists(marker));
    // Chosen again: tried once more.
    config = config_with("");
    after_crash.apply(&config);
    config = config_with("fig");
    after_crash.apply(&config);
    CHECK(config.skin_applied && !config.skin_package->images_disabled && !exists(marker));
}

// ---- Windows 1.8.2 keys ----

// The "basic" template with `candidate` merged in, loaded from a folder of its own.
cxxime::SkinLoadResult load_basic_with(const std::string& name, const json& candidate) {
    json skin = json::parse(read(g_data + "skins/templates/basic/skin.json"));
    skin["candidate"].merge_patch(candidate);
    const std::string folder = g_root + "sources/" + name;
    write(folder + "/skin.json", skin.dump(2));
    return cxxime::load_skin_folder(folder);
}

bool has_diagnostic(const cxxime::SkinLoadResult& result, const std::string& pointer, bool error) {
    for (const cxxime::SkinDiagnostic& diagnostic : result.diagnostics) {
        if (diagnostic.pointer == pointer && diagnostic.error == error) return true;
    }
    return false;
}

void test_expanded_and_preedit_colors() {
    // Issue #69: the narrowest cell of the expanded panel, under layouts.horizontal (0 - 400).
    cxxime::SkinLoadResult result = load_basic_with(
        "cells", json::parse(R"({"layouts":{"horizontal":{"expanded":{"cell_min_width":120}}}})"));
    CHECK(result.ok());
    if (result.ok()) {
        CHECK(result.package->horizontal.expanded_cell_min_width == 120);
        CHECK(!result.package->vertical.expanded_cell_min_width.has_value());
        cxxime::Config config = config_with("");
        CHECK(config.layout_config.expanded_cell_min_width == 0);
    }
    result = load_basic_with("cells-zero",
                             json::parse(R"({"layouts":{"horizontal":{"expanded":{"cell_min_width":0}}}})"));
    CHECK(result.ok() && result.package->horizontal.expanded_cell_min_width == 0);
    result = load_basic_with("cells-wide",
                             json::parse(R"({"layouts":{"horizontal":{"expanded":{"cell_min_width":401}}}})"));
    CHECK(!result.ok() || !result.package->horizontal.expanded_cell_min_width.has_value() ||
          *result.package->horizontal.expanded_cell_min_width <= 400);
    CHECK(!result.diagnostics.empty());
    // A key the panel does not have is reported where it is.
    result = load_basic_with("cells-unknown",
                             json::parse(R"({"expanded":{"cell_min_width":90,"rows":4}})"));
    CHECK(!result.diagnostics.empty());
    bool reported = false;
    for (const cxxime::SkinDiagnostic& diagnostic : result.diagnostics) {
        if (diagnostic.pointer.find("/expanded") != std::string::npos) reported = true;
    }
    CHECK(reported);

    // The active segment's background in the preedit may be fully transparent: no warning there,
    // as for a border (it is not a colour that paints text).
    result = load_basic_with("preedit-colors",
                             json::parse(R"({"colors":{"preedit_active_background":"#B8651B00"}})"));
    CHECK(result.ok());
    if (result.ok()) {
        CHECK(result.package->horizontal.colors.preedit_active_background.has_value());
        CHECK(result.package->horizontal.colors.preedit_active_background->a == 0);
    }
    CHECK(!has_diagnostic(result, "/candidate/colors/preedit_active_background", false));
    CHECK(!has_diagnostic(result, "/colors/preedit_active_background", false));
    // A colour that paints text still warns.
    result = load_basic_with("text-colors", json::parse(R"({"colors":{"text":"#3A302700"}})"));
    bool warned = false;
    for (const cxxime::SkinDiagnostic& diagnostic : result.diagnostics) {
        if (!diagnostic.error && diagnostic.pointer.find("/colors/text") != std::string::npos) warned = true;
    }
    CHECK(warned);
}

// ---- the command ----

struct Run {
    int code = 0;
    std::string out, err;
    json document() const {
        const json parsed = json::parse(out, nullptr, false);
        CHECK(!parsed.is_discarded());
        return parsed;
    }
};

Run tool(const std::vector<std::string>& args) {
    Run run;
    cxxime::skin_tool::Environment environment;
    environment.out = [&run](const std::string& text) { run.out += text; };
    environment.err = [&run](const std::string& text) { run.err += text; };
    environment.recycle = recycle;
    run.code = cxxime::skin_tool::run(args, environment);
    return run;
}

json item(const json& list, const std::string& id) {
    for (const json& entry : list) {
        if (entry["id"] == id) return entry;
    }
    return json::object();
}

void test_command() {
    using namespace cxxime::skin_tool;
    fresh_user("command");

    const std::string mine = g_root + "sources/mine";
    CHECK(tool({"new", mine, "--template", "basic"}).code == kExitOk);
    Run run = tool({"validate", mine, "--json"});
    CHECK(run.code == kExitOk && run.document()["ok"] == true && run.document()["errors"].empty());
    write(g_root + "sources/bad/skin.json", "{\"schema_version\": 1}");
    run = tool({"validate", g_root + "sources/bad", "--json"});
    CHECK(run.code == kExitError && run.document()["ok"] == false && !run.document()["errors"].empty());

    // The usage names what this system has: the Trash, and no preview command.
    run = tool({"help"});
    CHECK(run.code == kExitOk && run.out.find("Trash") != std::string::npos);
    CHECK(run.out.find("Recycle Bin") == std::string::npos && run.out.find("回收站") == std::string::npos);
    CHECK(run.out.find("zhiyi-skin preview") == std::string::npos && run.out.find('\\') == std::string::npos);

    const std::string archive = g_root + "command.zip";
    write(archive, make_zip({{"skin.json", figure_json()}, {"assets/figure.png", figure_png()}}));
    run = tool({"import", archive, "--id", "fig", "--json"});
    CHECK(run.code == kExitOk && run.document()["ok"] == true && run.document()["id"] == "fig");
    run = tool({"import", archive, "--id", "fig", "--json"});
    CHECK(run.code == kExitError && run.document()["id_taken"] == true &&
          run.document()["suggested_id"] == "fig-2");

    // What somebody else wrote does not reach the terminal as an escape sequence: a key of
    // skin.json (ESC) and a name (DEL and the one-character CSI, U+009B).
    write(g_root + "sources/escapes/skin.json",
          "{\"schema_version\":1,\"name\":\"n\",\"base\":\"moon_light\",\"\\u001b[31mred\":1}");
    run = tool({"validate", g_root + "sources/escapes"});
    CHECK((run.out + run.err).find('\x1b') == std::string::npos);
    CHECK((run.out + run.err).find("\\u001b[31mred") != std::string::npos);
    write(g_user + "skins/escapes/skin.json",
          "{\"schema_version\":1,\"name\":\"a\\u007f\\u009bb\",\"base\":\"moon_light\"}");
    run = tool({"list"});
    CHECK(run.code == kExitOk && run.out.find('\x7f') == std::string::npos &&
          run.out.find("\xC2\x9B") == std::string::npos);
    CHECK(run.out.find("a\\u007f\\u009bb") != std::string::npos);
    // In JSON the same escapes read back as the name itself.
    CHECK(item(tool({"list", "--json"}).document(), "escapes")["name"] == "a\x7f\xC2\x9B" "b");
    cxxime::skin_files::remove_tree(wide(g_user + "skins/escapes"));

    CHECK(tool({"rename", "fig", "Figure", "--json"}).document()["ok"] == true);
    run = tool({"list", "--json"});
    CHECK(run.code == kExitOk);
    json list = run.document();
    CHECK(list.size() == 3 && list[0]["id"] == "@light" && list[1]["id"] == "@dark");
    CHECK(item(list, "@light")["in_use"] == true && item(list, "@light")["following_system"] == false);
    CHECK(item(list, "@dark")["patch"] ==
          json({{"skin", ""}, {"theme", "moon_dark"}, {"theme_follow_system", false}}));
    CHECK(item(list, "fig")["name"] == "Figure" && item(list, "fig")["deletable"] == true);
    CHECK(item(list, "fig")["patch"] == json({{"skin", "fig"}, {"theme", "moon_light"}}));
    CHECK(item(list, "fig")["look"]["background"] == "#FFF6F4");
    CHECK(item(list, "@dark")["look"]["background"] != item(list, "@light")["look"]["background"]);

    // The settings in force: following the system, then the skin.
    write(g_user + "default.json", "{\"theme_follow_system\": true}");
    list = tool({"list", "--json"}).document();
    CHECK(item(list, "@light")["in_use"] == false && item(list, "@light")["following_system"] == true);
    write(g_user + "default.json", "{\"theme_follow_system\": true, \"skin\": \"fig\"}");
    list = tool({"list", "--json"}).document();
    CHECK(item(list, "fig")["in_use"] == true);

    // In use: not removed without going back first, and there is no input method to tell here.
    run = tool({"remove", "fig", "--json"});
    CHECK(run.code == kExitError && run.document()["in_use"] == true && exists(skins() + "fig/skin.json"));
    CHECK(tool({"remove", "fig", "--reset", "--json"}).code == kExitError && exists(skins() + "fig/skin.json"));
    CHECK(tool({"apply", "@dark"}).code == kExitError);

    write(g_user + "default.json", "{}");
    run = tool({"remove", "fig", "--json"});
    CHECK(run.code == kExitOk && run.document()["ok"] == true && !exists(skins() + "fig"));
    CHECK(tool({"preview", mine}).code == kExitError);

    // apply of a folder copies it into the skins folder (and then finds nobody to tell); a link in
    // the way of a file is replaced, not written through.
    CHECK(tool({"apply", mine}).code == kExitError && exists(skins() + "mine/skin.json"));
    write(g_root + "victim", "untouched");
    CHECK(::unlink((skins() + "mine/skin.json").c_str()) == 0);
    CHECK(::symlink((g_root + "victim").c_str(), (skins() + "mine/skin.json").c_str()) == 0);
    tool({"apply", mine});
    CHECK(read(g_root + "victim") == "untouched");
}

}  // namespace

int main() {
    g_root = test_support::make_temp_dir("zhiyi-skin-test");
    char resolved[4096] = {};
    if (realpath(g_root.c_str(), resolved)) g_root = resolved;
    const std::string temporary = g_root;
    g_root += "/";
    // Preferences and every default folder are below the temporary folder.
    setenv("ZHIYI_HOME", g_root.c_str(), 1);

    g_data = g_root + "data/";
    const std::string source = ZHIYI_SOURCE_DATA "/";
    write(g_data + "themes.json", read(source + "themes.json"));
    write(g_data + "default.json", read(source + "default.json"));
    for (const char* file : {"basic/skin.json", "figure/skin.json", "figure/assets/figure.png"}) {
        const std::string bytes = read(source + "skins/templates/" + file);
        CHECK(!bytes.empty());
        write(g_data + "skins/templates/" + file, bytes);
    }
    cxxime::set_data_dir(g_data);

    test_import();
    test_untrusted_sources();
    test_remove_rename();
    test_pictures();
    test_picture_that_draws_nothing();
    test_loader();
    test_expanded_and_preedit_colors();
    test_command();

    if (test_support::failures().load() != 0) {
        std::printf("%d check(s) failed; the files are in %s\n", test_support::failures().load(),
                    temporary.c_str());
        return 1;
    }
    test_support::remove_tree(temporary);
    std::printf("mac_skin_test: ok\n");
    return 0;
}
