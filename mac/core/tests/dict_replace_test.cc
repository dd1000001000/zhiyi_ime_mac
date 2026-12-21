// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Dictionaries that are replaced while the input method has them mapped (MAP_SHARED, read only).
// The rule (platform/include/zhiyi/file.h, mac/ime/README.md "Dictionary reload and the data
// folder"): a file may be replaced by a NEW inode (write a temporary file, rename it over the
// path), never rewritten or shortened in place, because that makes the next read of a mapped page
// past the new end raise SIGBUS and kills the process in every application it serves.
//
//  1. Negative control, first (a forked child, before this process has any thread): a SessionManager
//     over its own copy of the bundle; one dictionary file is truncated in place; the next key
//     must kill the child with SIGBUS. If it does not, this test cannot show anything.
//  2. A SessionManager over a copy of the bundle keeps typing while a second thread types too, and
//     the five big dictionary files are replaced, each by a new inode (written to a temporary file,
//     renamed over the path), with DIFFERENT contents: a few bytes of text, nothing like a
//     dictionary, and a different size. What the path holds is checked (it is the new file, a new
//     mapping of it sees the new bytes), and so is what the engine answers: the candidates are
//     exactly those of the real dictionaries, because the engine still reads the old inodes it
//     mapped. It does not reopen anything by path until it reloads, and nothing dies. If it did read
//     the path, the answers would change or the process would fault.
//  3. The reload reads the new files: it fails (the manifest's hashes do not match the new bytes),
//     and a failed reload keeps the old resources: the candidates are still those of the real
//     dictionaries. The new sessions get them too.
//  4. The real files are put back (clones of the originals, renamed over the garbage): the reload
//     succeeds and the candidates are the same.
//
// Needs the dictionary bundle: ZHIYI_TEST_DATA_DIR (ctest makes one; platform/README.md, "Runtime
// data"). The copies are APFS clones (clonefile: new inodes, no extra space), never hard links,
// which would share the inode with the original and hide the failure.

#include <sys/clonefile.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <dirent.h>
#include <fcntl.h>
#include <unistd.h>

#include <atomic>
#include <csignal>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <memory>
#include <string>
#include <thread>
#include <vector>

#include <zhiyi/file.h>
#include <zhiyi/vk_codes.h>

#include <cxxime/config.h>
#include <cxxime/data_path.h>

#include "process_key_dispatch.h"
#include "session_manager.h"
#include "test_support.h"

namespace {

using namespace zhiyi::mac;
namespace platform = zhiyi::platform;

constexpr std::uint64_t kMacCapabilities = cxxime::kClientCapabilitySegmentedSelection |
                                           cxxime::kClientCapabilitySegmentedPreeditPresentation;

// The five files the engine maps (the manifest lists more; these are the big ones).
const char* const kMapped[] = {"pinyin.dict.bin", "pinyin.dict.idx", "pinyin.spellings.bin",
                               "pinyin.topn.bin", "wubi86.dict.bin"};

bool copy_bytes(const std::string& from, const std::string& to) {
    std::ifstream in(from, std::ios::binary);
    std::ofstream out(to, std::ios::binary | std::ios::trunc);
    out << in.rdbuf();
    return in.good() || in.eof();
}

// A new file with the contents of `from`: a clone when the volume can, a copy otherwise.
bool clone_file(const std::string& from, const std::string& to) {
    if (::clonefile(from.c_str(), to.c_str(), 0) == 0) return true;
    return copy_bytes(from, to);
}

ino_t inode_of(const std::string& path) {
    struct stat info;
    return ::stat(path.c_str(), &info) == 0 ? info.st_ino : 0;
}

// Every regular file of the bundle (it has no folders) cloned into `to`.
bool clone_bundle(const std::string& from, const std::string& to) {
    if (::mkdir(to.c_str(), 0700) != 0) return false;
    DIR* directory = ::opendir(from.c_str());
    if (!directory) return false;
    bool ok = true;
    while (const dirent* entry = ::readdir(directory)) {
        const std::string name = entry->d_name;
        if (name == "." || name == "..") continue;
        struct stat info;
        if (::stat((from + "/" + name).c_str(), &info) != 0 || !S_ISREG(info.st_mode)) continue;
        ok = clone_file(from + "/" + name, to + "/" + name) && ok;
    }
    ::closedir(directory);
    return ok;
}

std::uint32_t vk_for(char ch) { return static_cast<std::uint32_t>(ch - 'a' + 'A'); }

// The shell's side of one client, as small as it can be.
class Typist {
public:
    explicit Typist(SessionManager& mgr) : mgr_(mgr) {
        const SessionStart start = start_session(mgr_, kMacCapabilities);
        id_ = start.session_id;
        if (id_ != 0) last_ = dispatch_focus_in(mgr_, id_);
    }
    ~Typist() {
        if (id_ != 0) end_session(mgr_, id_);
    }
    bool ok() const { return id_ != 0; }

    // Types the letters and returns the first candidate, then clears the composition.
    std::string type(const std::string& letters) {
        for (const char ch : letters) {
            send(vk_for(ch), false);
            send(vk_for(ch), true);
        }
        const auto& items = last_.presentation.candidates.items;
        const std::string first = items.empty() ? std::string() : items.front().text;
        send(VK_ESCAPE, false);
        send(VK_ESCAPE, true);
        return first;
    }

private:
    void send(std::uint32_t vk, bool key_up) {
        KeyDispatchInput input;
        input.session_id = id_;
        input.event.keycode = vk;
        input.event.is_key_up = key_up;
        input.was_composing = last_.composing;
        const auto& items = last_.presentation.candidates.items;
        input.candidate_panel_visible = (last_.composing || last_.predicting) && !items.empty();
        input.shell_visible_count = static_cast<std::uint32_t>(items.size());
        const KeyDispatchOutput out = dispatch_process_key(mgr_, input);
        if (!key_up || out.composing != last_.composing || out.preedit != last_.preedit) last_ = out;
    }

    SessionManager& mgr_;
    std::uint32_t id_ = 0;
    KeyDispatchOutput last_;
};

std::shared_ptr<cxxime::Config> load_config() {
    auto config = std::make_shared<cxxime::Config>();
    if (!config->load(cxxime::data_path("default.json"))) {
        std::printf("cannot load %s\n", cxxime::data_path("default.json").c_str());
        std::exit(1);
    }
    config->laya.rank = false;
    config->laya.compose = false;
    config->laya.next_words = false;
    return config;
}

// Starts a SessionManager over the bundle in `data` with its own user data folder.
std::unique_ptr<SessionManager> start_manager(const std::string& data, const std::string& user) {
    ::mkdir(user.c_str(), 0700);
    cxxime::set_data_dir(data);
    cxxime::set_user_data_dir(user);
    auto manager = std::make_unique<SessionManager>();
    manager->set_query_deadline_ms(0);
    if (!manager->initialize(cxxime::data_path("pinyin.dict.bin"), load_config())) return nullptr;
    return manager;
}

// The child of the negative control. Never returns.
[[noreturn]] void run_control(const std::string& source, const std::string& root) {
    // The sanitizers install their own SIGBUS handler, which turns the fault into an abort with a
    // report (signal 6). The control is about the plain fault, so the default action comes back.
    {
        struct sigaction action;
        std::memset(&action, 0, sizeof(action));
        action.sa_handler = SIG_DFL;
        sigemptyset(&action.sa_mask);
        ::sigaction(SIGBUS, &action, nullptr);
    }
    const std::string data = root + "/control-data";
    if (!clone_bundle(source, data)) _exit(30);
    auto manager = start_manager(data, root + "/control-user");
    if (!manager) _exit(31);
    {
        Typist typist(*manager);
        if (!typist.ok() || typist.type("nihao").empty()) _exit(32);
        // The failure being guarded against: the file the process has mapped is shortened in
        // place (what `cp` over an installed dictionary does).
        for (const char* name : kMapped) {
            const int descriptor = ::open((data + "/" + name).c_str(), O_WRONLY | O_TRUNC);
            if (descriptor < 0) _exit(33);
            if (::write(descriptor, "short", 5) != 5) _exit(34);
            ::close(descriptor);
        }
        for (int round = 0; round < 50; ++round) {
            typist.type("zhongguo");
            typist.type("nihao");
        }
    }
    _exit(21); // survived: this control does not reproduce the failure
}

} // namespace

int main() {
    const char* source = std::getenv("ZHIYI_TEST_DATA_DIR");
    if (!source || !*source) {
        std::printf("ZHIYI_TEST_DATA_DIR is not set (see platform/README.md); skipped\n");
        return 77;
    }
    const std::string root = test_support::make_temp_dir("zhiyi-dict-replace");
    setenv("ZHIYI_HOME", root.c_str(), 1);
    for (const char* name : {"ZHIYI_USER_DATA_DIR", "ZHIYI_LOCAL_DATA_DIR", "ZHIYI_LOG_DIR",
                             "ZHIYI_RESOURCE_DIR", "ZHIYI_TEMP_DIR"}) {
        unsetenv(name);
    }

    // 1. The negative control, before this process has a thread of its own.
    {
        std::fflush(stdout);
        const pid_t child = fork();
        CHECK(child >= 0);
        if (child == 0) run_control(source, root);
        int status = 0;
        CHECK(child > 0 && waitpid(child, &status, 0) == child);
        const bool killed = WIFSIGNALED(status) && WTERMSIG(status) == SIGBUS;
        if (!killed) {
            std::printf("control: expected SIGBUS, got %s %d\n",
                        WIFSIGNALED(status) ? "signal" : "exit",
                        WIFSIGNALED(status) ? WTERMSIG(status) : WEXITSTATUS(status));
        }
        CHECK(killed);
        std::printf("control: shortening a mapped dictionary in place %s\n",
                    killed ? "killed the process with SIGBUS (as expected)" : "did NOT kill it");
    }

    // 2. Replacement by new inodes while typing.
    const std::string data = root + "/data";
    CHECK(clone_bundle(source, data));
    for (const char* name : kMapped) CHECK(inode_of(data + "/" + name) != inode_of(std::string(source) + "/" + name));
    auto manager = start_manager(data, root + "/user");
    CHECK(manager != nullptr);
    if (!manager) return 1;

    auto client = std::make_unique<Typist>(*manager);
    Typist& typist = *client;
    CHECK(typist.ok());
    const std::string hello = typist.type("nihao");
    const std::string china = typist.type("zhongguo");
    CHECK(!hello.empty() && !china.empty());

    std::atomic<bool> stop{false};
    std::atomic<int> rounds{0};
    std::atomic<int> wrong{0};
    std::thread other([&] {
        Typist second(*manager);
        while (!stop.load()) {
            if (second.type("nihao") != hello || second.type("zhongguo") != china) ++wrong;
            ++rounds;
        }
    });

    // 2. The five files get other contents by new inodes, one after the other.
    constexpr std::size_t kCount = sizeof(kMapped) / sizeof(kMapped[0]);
    ino_t before[kCount];
    std::uint64_t old_size[kCount];
    int index = 0;
    for (const char* name : kMapped) {
        const std::string path = data + "/" + name;
        platform::FileInfo info;
        CHECK(platform::get_file_info(path, &info));
        before[index] = inode_of(path);
        old_size[index] = info.size;
        ++index;
    }
    index = 0;
    for (const char* name : kMapped) {
        const std::string path = data + "/" + name;
        // What every writer must do (write_file_atomically: a temporary file, then a rename).
        const std::string garbage = std::string("NOT A DICTIONARY (") + name + ")";
        CHECK(garbage.size() != old_size[index]);
        CHECK(platform::write_file_atomically(path, garbage));
        // The path holds the new bytes, for anybody who opens it now...
        std::string now;
        CHECK(platform::read_file(path, 1000, &now) && now == garbage);
        platform::MappedRegion fresh;
        CHECK(platform::map_file_read_only(path, &fresh) && fresh.size == garbage.size());
        platform::unmap_file(&fresh);
        CHECK(inode_of(path) != before[index]);
        ++index;
        // ...and the engine, which mapped the old inode, still answers from the real dictionary.
        CHECK(typist.type("nihao") == hello);
        CHECK(typist.type("zhongguo") == china);
    }
    for (int i = 0; i < 20; ++i) {
        CHECK(typist.type("nihao") == hello);
        CHECK(typist.type("zhongguo") == china);
    }
    {
        // A session that starts now gets the same resources, not a read of the path.
        Typist fresh_session(*manager);
        CHECK(fresh_session.ok());
        CHECK(fresh_session.type("nihao") == hello);
        CHECK(fresh_session.type("zhongguo") == china);
    }

    // 3. The reload reads the paths: the new bytes do not match the manifest, so it fails and
    // the old resources stay.
    const std::string manifest = data + "/dictionary_manifest.json";
    CHECK(clone_file(std::string(source) + "/dictionary_manifest.json", manifest + ".new"));
    CHECK(platform::atomic_replace(manifest + ".new", manifest));
    CHECK(manager->reload_dictionaries() != cxxime::IPCStatus::OK);
    for (int i = 0; i < 20; ++i) {
        CHECK(typist.type("nihao") == hello);
        CHECK(typist.type("zhongguo") == china);
    }

    // 4. The real files come back by new inodes (the manifest last, as an update does); the
    // reload succeeds.
    index = 0;
    for (const char* name : kMapped) {
        const std::string path = data + "/" + name;
        const ino_t garbage_inode = inode_of(path);
        CHECK(clone_file(std::string(source) + "/" + name, path + ".new"));
        CHECK(platform::atomic_replace(path + ".new", path));
        CHECK(inode_of(path) != garbage_inode);
        platform::FileInfo info;
        CHECK(platform::get_file_info(path, &info) && info.size == old_size[index]);
        ++index;
    }
    CHECK(clone_file(std::string(source) + "/dictionary_manifest.json", manifest + ".new"));
    CHECK(platform::atomic_replace(manifest + ".new", manifest));
    CHECK(manager->reload_dictionaries() == cxxime::IPCStatus::OK);
    for (int i = 0; i < 20; ++i) {
        CHECK(typist.type("nihao") == hello);
        CHECK(typist.type("zhongguo") == china);
    }

    stop = true;
    other.join();
    CHECK(rounds.load() > 0);
    CHECK(wrong.load() == 0);
    std::printf("second thread: %d rounds, %d wrong\n", rounds.load(), wrong.load());

    client.reset(); // ends its session while the manager still exists
    manager->stop_background_continuation();
    manager.reset();
    if (test_support::failures().load() != 0) {
        std::printf("%d check(s) failed; files kept in %s\n", test_support::failures().load(),
                    root.c_str());
        return 1;
    }
    test_support::remove_tree(root);
    std::printf("all dictionary replacement checks passed\n");
    return 0;
}
