// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What stands between a downloaded plugin and the host: the digest of its folder (the consent
// covers it), the zip it comes in, plugin.json, the program it names and the consent file. No
// process of a plugin is started. Everything lies in temporary folders.

#include "plugin_test_support.h"

#include <fcntl.h>
#include <spawn.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <sys/xattr.h>

#include <cstring>
#include <vector>

#include <cxxime/plugin_package_digest.h>
#include <cxxime/safe_zip.h>

#include "miniz.h"
#include "plugin_program_mac.h"

extern char** environ;

namespace {

using namespace plugin_test;
namespace plugin = cxxime::plugin;

// ---- the digest ----

void test_digest() {
    TempDir temp;
    const std::string root = temp.path + "/p";
    write(root + "/a.txt", "abc");
    write(root + "/d/e.txt", "");
    write(root + "/d.txt", "x");
    write(root + "/\xE4\xB8\xAD.txt", "\xE5\x80\xBC");
    write(root + "/Z.bin", std::string("\x00\xFF\n\r", 4));
    // The definition (cxxime/plugin_package_digest.h) computed on its own in Python: path, NUL,
    // size as 8 bytes little-endian, bytes, in the byte order of the paths.
    const std::string expected = "6da3654a172ec76ac14b6647f95401d33a3a07eee310e3821fe0b47018f1ddeb";
    cxxime::PackageDigest digest = cxxime::plugin_package_digest(root);
    CHECK(digest.ok && digest.files == 5 && digest.bytes == 11);
    CHECK(digest.hex == expected);
    CHECK(digest.manifest.empty());

    // What macOS and Python add on their own changes nothing.
    write(root + "/.DS_Store", "finder");
    write(root + "/d/.DS_Store", "finder");
    write(root + "/._a.txt", "metadata");
    write(root + "/__pycache__/x.pyc", "bytecode");
    CHECK(cxxime::plugin_package_digest(root).hex == expected);
    // A folder with such a name is part of the package.
    write(root + "/._hidden/run.py", "print()");
    CHECK(cxxime::plugin_package_digest(root).hex != expected);
    fs::remove_all(root + "/._hidden");

    write(root + "/plugin.json", "{}");
    digest = cxxime::plugin_package_digest(root);
    CHECK(digest.ok && digest.manifest == "{}");
    fs::remove(root + "/plugin.json");

    // A link of any name, to a file or to a folder, and a pipe: not a package.
    const auto refused = [&](const std::string& name) {
        const cxxime::PackageDigest result = cxxime::plugin_package_digest(root);
        CHECK(!result.ok && !result.stopped && !result.error.empty());
        fs::remove(root + "/" + name);
        CHECK(cxxime::plugin_package_digest(root).hex == expected);
    };
    fs::create_symlink("/etc/hosts", root + "/link");
    refused("link");
    fs::create_directory_symlink(temp.path, root + "/folder-link");
    refused("folder-link");
    fs::create_symlink("a.txt", root + "/d/.DS_Store.link");
    refused("d/.DS_Store.link");
    fs::create_symlink("a.txt", root + "/._link");
    refused("._link");
    fs::create_directory_symlink(temp.path, root + "/__pycache__link");
    refused("__pycache__link");
    CHECK(mkfifo((root + "/pipe").c_str(), 0600) == 0);
    refused("pipe");
    // The folder itself as a link.
    fs::create_directory_symlink(root, temp.path + "/alias");
    CHECK(!cxxime::plugin_package_digest(temp.path + "/alias").ok);

    fs::create_directories(temp.path + "/empty");
    CHECK(!cxxime::plugin_package_digest(temp.path + "/empty").ok);
    const cxxime::PackageDigest stopped = cxxime::plugin_package_digest(root, [] { return true; });
    CHECK(!stopped.ok && stopped.stopped);
}

// ---- the zip ----

struct Entry {
    std::string name;
    std::string data;
    unsigned mode = 0100644;  // 0: made on DOS, no Unix mode
    unsigned host = 3;
};

// A zip of `entries`. Names the writer would refuse are written with placeholders and patched in
// afterwards, in the local and in the central header.
std::string make_zip(const std::vector<Entry>& entries) {
    mz_zip_archive zip = {};
    CHECK(mz_zip_writer_init_heap(&zip, 0, 0));
    std::vector<std::string> placeholders;
    for (std::size_t i = 0; i < entries.size(); ++i) {
        std::string placeholder(entries[i].name.size(), 'q');
        const std::string number = std::to_string(i);
        placeholder.replace(0, std::min(number.size(), placeholder.size()), number.substr(0, placeholder.size()));
        if (!entries[i].name.empty() && entries[i].name.back() == '/') placeholder.back() = '/';
        placeholders.push_back(placeholder);
        // A DOS entry without the UTF-8 bit, as an old Windows tool writes one.
        const mz_uint flags = MZ_BEST_COMPRESSION | (entries[i].host == 0 ? MZ_ZIP_FLAG_ASCII_FILENAME : 0);
        CHECK(mz_zip_writer_add_mem(&zip, placeholder.c_str(), entries[i].data.data(), entries[i].data.size(),
                                    flags));
    }
    void* buffer = nullptr;
    std::size_t size = 0;
    CHECK(mz_zip_writer_finalize_heap_archive(&zip, &buffer, &size));
    std::string out(static_cast<const char*>(buffer), size);
    mz_free(buffer);
    mz_zip_writer_end(&zip);

    std::size_t central = out.find("PK\x01\x02");
    for (std::size_t i = 0; i < entries.size(); ++i) {
        CHECK(central != std::string::npos);
        out[central + 5] = static_cast<char>(entries[i].host);
        const std::uint32_t attributes = static_cast<std::uint32_t>(entries[i].mode) << 16;
        for (int b = 0; b < 4; ++b) out[central + 38 + b] = static_cast<char>(attributes >> (8 * b));
        central = out.find("PK\x01\x02", central + 4);
    }
    for (std::size_t i = 0; i < entries.size(); ++i) {
        std::size_t at = 0;
        while ((at = out.find(placeholders[i], at)) != std::string::npos) {
            out.replace(at, entries[i].name.size(), entries[i].name);
            at += entries[i].name.size();
        }
    }
    return out;
}

struct Extraction {
    TempDir temp;
    std::string archive = temp.path + "/a.zip";
    std::string into = temp.path + "/into";
    cxxime::ZipError error;
    Extraction() { fs::create_directories(into); }
    bool run(const std::string& bytes, const cxxime::ZipLimits& limits = cxxime::ZipLimits::plugin()) {
        write(archive, bytes);
        return cxxime::extract_zip_safely(archive, into, limits, &error);
    }
    // Nothing but `into` and the archive: no entry got outside.
    bool contained() const {
        for (const auto& entry : fs::directory_iterator(temp.path)) {
            const std::string name = entry.path().filename().string();
            if (name != "a.zip" && name != "into") return false;
        }
        return true;
    }
};

void refused(const char* what, const std::vector<Entry>& entries,
             const cxxime::ZipLimits& limits = cxxime::ZipLimits::plugin()) {
    Extraction x;
    if (x.run(make_zip(entries), limits) || x.error.en.empty() || !x.contained()) {
        std::fprintf(stderr, "not refused: %s\n", what);
        std::_Exit(1);
    }
}

void test_zip() {
    // Told to stop while a file is being written: the extraction ends and the file goes.
    {
        Extraction x;
        write(x.archive, make_zip({{"model.bin", std::string(512 * 1024, 'm')}}));
        cxxime::SafeZip zip;
        CHECK(zip.open(x.archive, cxxime::ZipLimits::plugin(), &x.error) && zip.files().size() == 1);
        int asked = 0;
        zip.set_stop([&] { return ++asked > 2; });
        CHECK(!zip.extract(zip.files()[0], x.into, "", &x.error) && asked == 3 && fs::is_empty(x.into));
        zip.set_stop(nullptr);
        CHECK(zip.extract(zip.files()[0], x.into, "", &x.error));
        CHECK(fs::file_size(x.into + "/model.bin") == 512 * 1024);
    }
    refused("parent", {{"../evil", "x"}});
    refused("parent inside", {{"a/../../evil", "x"}});
    refused("backslash parent", {{"a\\..\\..\\evil", "x"}});
    refused("absolute", {{"/tmp/evil", "x"}});
    refused("drive", {{"C:/evil", "x"}});
    refused("control character", {{"a\nb", "x"}});
    refused("NUL", {{std::string("a\0b", 3), "x"}});
    refused("empty part", {{"a//b", "x"}});
    refused("case only", {{"A.txt", "x"}, {"a.TXT", "y"}});
    refused("composed and decomposed", {{"\xC3\xA9.txt", "x"}, {"e\xCC\x81.txt", "y"}});
    refused("file and folder", {{"a", "x"}, {"a/b", "y"}});
    refused("symbolic link", {{"link", "/etc/hosts", 0120777, 3}});
    refused("symbolic link from OS X", {{"link", "/etc/hosts", 0120777, 19}});
    refused("pipe", {{"pipe", "", 0010644, 3}});
    refused("device", {{"device", "", 0020644, 19}});
    refused("compression ratio", {{"zeros", std::string(4 << 20, '\0')}});

    cxxime::ZipLimits few = cxxime::ZipLimits::plugin();
    few.max_entries = 2;
    refused("too many entries", {{"1", "a"}, {"2", "b"}, {"3", "c"}}, few);
    cxxime::ZipLimits small = cxxime::ZipLimits::plugin();
    small.max_total_bytes = 8;
    refused("too large", {{"1", "123456"}, {"2", "123456"}}, small);
    cxxime::ZipLimits shallow = cxxime::ZipLimits::plugin();
    shallow.max_depth = 2;
    refused("too deep", {{"a/b/c", "x"}}, shallow);

    {  // Encrypted (bit 0 of the flags).
        std::string bytes = make_zip({{"secret", "x"}});
        bytes[bytes.find("PK\x01\x02") + 8] |= 1;
        bytes[6] |= 1;
        Extraction x;
        CHECK(!x.run(bytes) && x.contained());
    }
    {  // The local header names another file than the central one.
        std::string bytes = make_zip({{"honest", "x"}});
        bytes.replace(bytes.find("honest"), 6, "../bad");
        Extraction x;
        CHECK(!x.run(bytes) && x.contained());
    }
    {  // Cut short.
        const std::string bytes = make_zip({{"a", "hello"}});
        Extraction x;
        CHECK(!x.run(bytes.substr(0, bytes.size() / 2)) && x.contained());
    }
    {  // A folder that holds something, and a link in the place of the folder.
        Extraction x;
        write(x.into + "/there", "x");
        CHECK(!x.run(make_zip({{"a", "b"}})));
        fs::remove_all(x.into);
        fs::create_directories(x.temp.path + "/other");
        fs::create_directory_symlink(x.temp.path + "/other", x.into);
        CHECK(!x.run(make_zip({{"a", "b"}})) && fs::is_empty(x.temp.path + "/other"));
    }
    {  // The archive is a link or a pipe: refused at once.
        Extraction x;
        write(x.temp.path + "/real.zip", make_zip({{"a", "b"}}));
        fs::create_symlink(x.temp.path + "/real.zip", x.archive);
        CHECK(!cxxime::extract_zip_safely(x.archive, x.into, cxxime::ZipLimits::plugin(), &x.error));
        fs::remove(x.archive);
        CHECK(mkfifo(x.archive.c_str(), 0600) == 0);
        CHECK(!cxxime::extract_zip_safely(x.archive, x.into, cxxime::ZipLimits::plugin(), &x.error));
    }
    {  // A good one: Mac junk left out, only the x bits kept, a download stays marked.
        Extraction x;
        const std::string bytes = make_zip({{"plugin/", "", 040755},
                                            {"plugin/plugin.json", "{}"},
                                            {"plugin/bin/tool", "#!", 0104755},
                                            {"plugin/data", "d", 0100666},
                                            {"plugin/dos.txt", "d", 0, 0},
                                            {"__MACOSX/plugin/._data", "junk"},
                                            {"plugin/._data", "junk"}});
        write(x.archive, bytes);
        const char mark[] = "0083;00000000;Safari;";
        CHECK(setxattr(x.archive.c_str(), "com.apple.quarantine", mark, sizeof(mark) - 1, 0, 0) == 0);
        CHECK(cxxime::extract_zip_safely(x.archive, x.into, cxxime::ZipLimits::plugin(), &x.error));
        const auto mode = [&](const std::string& name) {
            struct stat info;
            CHECK(lstat((x.into + "/" + name).c_str(), &info) == 0);
            return static_cast<unsigned>(info.st_mode & 07777);
        };
        CHECK(read(x.into + "/plugin/plugin.json") == "{}");
        CHECK(mode("plugin/bin/tool") == 0700 && mode("plugin/data") == 0600 && mode("plugin/dos.txt") == 0600);
        CHECK(!fs::exists(x.into + "/__MACOSX") && !fs::exists(x.into + "/plugin/._data"));
        CHECK(getxattr((x.into + "/plugin/bin/tool").c_str(), "com.apple.quarantine", nullptr, 0, 0, 0) > 0);
    }
    {  // Names of a zip made on Chinese Windows (code page 936, no UTF-8 bit): 中文.txt.
        Extraction x;
        CHECK(x.run(make_zip({{"\xD6\xD0\xCE\xC4.txt", "x", 0, 0}})));
        CHECK(fs::exists(x.into + "/\xE4\xB8\xAD\xE6\x96\x87.txt"));
    }
}

// ---- plugin.json, the program, the consent ----

Json manifest_json() {
    return {{"protocol", 0}, {"name", "n"}, {"version", "1"}, {"command", {"windows.exe"}},
            {"command_macos", {"python3", "main.py"}}, {"capabilities", {"next"}}};
}

bool loads(const World& world, const Json& json, plugin::Manifest* manifest = nullptr) {
    write(world.plugins + "/p/plugin.json", json.dump());
    plugin::Manifest local;
    std::string error;
    return plugin::load_manifest(world.plugins, "p", manifest ? manifest : &local, &error);
}

void test_manifest() {
    World world;
    plugin::Manifest manifest;
    CHECK(loads(world, manifest_json(), &manifest));
    CHECK((manifest.command == std::vector<std::string>{"python3", "main.py"}));

    Json bad = manifest_json();
    bad["env"] = {{"DYLD_INSERT_LIBRARIES", "x.dylib"}};
    CHECK(!loads(world, bad));
    for (const char* part : {"__pycache__/x.pyc", ".DS_Store", "._run"}) {
        bad = manifest_json();
        bad["command_macos"] = {"python3", part};
        CHECK(!loads(world, bad));
    }
    bad = manifest_json();
    bad["command_macos"] = {"python3", std::string(4000, 'a')};
    CHECK(!loads(world, bad));
    // Another spelling of a file the digest leaves out: the file system opens the same one (where it
    // compares names without regard to case, as APFS does by default).
    write(world.plugins + "/p/.DS_Store", "finder");
    write(world.plugins + "/p/__pycache__/tool", "bytecode");
    write(world.plugins + "/p/__pycache__/__main__.py", "print()");
    if (fs::exists(world.plugins + "/p/.ds_store")) {
        for (const std::string& part :
             {std::string("./.ds_store"), std::string(".DS_STORE"), std::string("./.d\xC5\xBF_store"),
              std::string("./__PYCACHE__/tool"), std::string("__PyCache__"), world.plugins + "/P/.ds_store"}) {
            bad = manifest_json();
            bad["command_macos"] = {"python3", part};
            CHECK(!loads(world, bad));
            bad["command_macos"] = {part};
            CHECK(!loads(world, bad));
        }
    }
    // A file of the same spelling that is part of the digest is not refused for its look.
    fs::remove(world.plugins + "/p/.DS_Store");
    write(world.plugins + "/p/.ds_store", "covered");
    Json covered = manifest_json();
    covered["command_macos"] = {"python3", "./.ds_store"};
    CHECK(loads(world, covered));
    CHECK(cxxime::plugin_package_leaves_out("d/.DS_Store") && cxxime::plugin_package_leaves_out("__pycache__") &&
          cxxime::plugin_package_leaves_out("a/__pycache__/x.pyc") && cxxime::plugin_package_leaves_out("._a"));
    CHECK(!cxxime::plugin_package_leaves_out(".ds_store") && !cxxime::plugin_package_leaves_out("._d/run.py") &&
          !cxxime::plugin_package_leaves_out("__PYCACHE__/x") && !cxxime::plugin_package_leaves_out("plugin.json"));

    std::string error;
    // plugin.json as a pipe or a link: refused without waiting.
    const std::string path = world.plugins + "/p/plugin.json";
    fs::remove(path);
    CHECK(mkfifo(path.c_str(), 0600) == 0);
    CHECK(!plugin::load_manifest(world.plugins, "p", &manifest, &error));
    fs::remove(path);
    write(world.temp.path + "/elsewhere.json", manifest_json().dump());
    fs::create_symlink(world.temp.path + "/elsewhere.json", path);
    CHECK(!plugin::load_manifest(world.plugins, "p", &manifest, &error));
    // The plugin's folder as a link.
    write(world.temp.path + "/real/plugin.json", manifest_json().dump());
    fs::create_directory_symlink(world.temp.path + "/real", world.plugins + "/linked");
    CHECK(!plugin::load_manifest(world.plugins, "linked", &manifest, &error));
    for (const std::string& id : plugin::list_plugin_ids(world.plugins)) CHECK(id != "linked");
}

void run_program(std::vector<std::string> arguments) {
    std::vector<char*> argv;
    for (auto& argument : arguments) argv.push_back(argument.data());
    argv.push_back(nullptr);
    pid_t pid = 0;
    int status = 0;
    CHECK(posix_spawn(&pid, argv[0], nullptr, nullptr, argv.data(), environ) == 0);
    CHECK(waitpid(pid, &status, 0) == pid && status == 0);
}

void test_program() {
    World world;
    const std::string folder = world.plugins + "/p";
    plugin::Manifest manifest;
    CHECK(loads(world, manifest_json(), &manifest));
    std::string program, error;
    // A bare name: the fixed folders, not our PATH.
    setenv("PATH", world.temp.path.c_str(), 1);
    manifest.command = {"sh"};
    CHECK(plugin::resolve_command(manifest, "", &program, &error) && program == "/bin/sh");
    manifest.command = {"windows.exe"};
    CHECK(!plugin::resolve_command(manifest, "", &program, &error));

    const auto runs = [&](const std::string& name) {
        manifest.command = {name};
        error.clear();
        const bool found = plugin::resolve_command(manifest, "", &program, &error);
        CHECK(found || !error.empty());
        return found;
    };
    write(folder + "/script.sh", "#!/bin/sh\n");
    chmod((folder + "/script.sh").c_str(), 0755);
    CHECK(!runs("./script.sh") && !plugin::program_refusal(folder + "/script.sh").empty());
    write(folder + "/text", "not a program");
    chmod((folder + "/text").c_str(), 0755);
    CHECK(!runs("./text"));

    fs::copy_file("/bin/echo", folder + "/tool");
    chmod((folder + "/tool").c_str(), 0755);
    run_program({"/usr/bin/codesign", "--force", "-s", "-", folder + "/tool"});
    if (!runs("./tool")) std::fprintf(stderr, "refused: %s\n", error.c_str());
    CHECK(runs("./tool") && fs::equivalent(program, folder + "/tool") && program[0] == '/');
    chmod((folder + "/tool").c_str(), 0644);
    CHECK(!runs("./tool"));
    chmod((folder + "/tool").c_str(), 0755);

    // Downloaded and not notarized.
    const char mark[] = "0083;00000000;Safari;";
    CHECK(setxattr((folder + "/tool").c_str(), "com.apple.quarantine", mark, sizeof(mark) - 1, 0, 0) == 0);
    CHECK(!runs("./tool"));
    CHECK(removexattr((folder + "/tool").c_str(), "com.apple.quarantine", 0) == 0);

    // A program signed as this input method.
    run_program({"/usr/bin/codesign", "--force", "-s", "-", "--identifier",
                 "io.github.dd1000001000.inputmethod.zhiyi", folder + "/tool"});
    CHECK(!runs("./tool"));
}

void test_consent_file() {
    World world;
    plugin::Manifest manifest;
    Json json = manifest_json();
    json["command_macos"] = {"sh"};
    CHECK(loads(world, json, &manifest));
    CHECK(plugin::grant_consent(world.consent, manifest, "/bin/sh"));
    auto consents = plugin::read_consents(world.consent);
    CHECK(consents.count("p") == 1 && consents["p"].command == "/bin/sh" && consents["p"].hash.size() == 64);
    const std::string digest = cxxime::plugin_package_digest(manifest.folder).hex;
    CHECK(consents["p"].hash == plugin::consent_hash(digest, "/bin/sh"));
    CHECK(consents["p"].hash != plugin::consent_hash(digest, "/bin/ls"));
    struct stat info;
    CHECK(stat(world.consent.c_str(), &info) == 0 && (info.st_mode & 0077) == 0);

    // The consent file as a pipe or a link gives nothing, at once.
    const std::string saved = read(world.consent);
    fs::remove(world.consent);
    CHECK(mkfifo(world.consent.c_str(), 0600) == 0);
    CHECK(plugin::read_consents(world.consent).empty());
    fs::remove(world.consent);
    write(world.temp.path + "/forged.json", saved);
    fs::create_symlink(world.temp.path + "/forged.json", world.consent);
    CHECK(plugin::read_consents(world.consent).empty());
}

}  // namespace

int main() {
    setvbuf(stdout, nullptr, _IONBF, 0);
    test_digest();
    std::printf("digest: ok\n");
    test_zip();
    std::printf("zip: ok\n");
    test_manifest();
    std::printf("manifest: ok\n");
    test_program();
    std::printf("program: ok\n");
    test_consent_file();
    std::printf("consent file: ok\n");
    return 0;
}
