// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include "plugin_admin.h"

#include <dirent.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <ctime>
#include <filesystem>
#include <iterator>
#include <map>
#include <mutex>
#include <optional>
#include <thread>
#include <utility>
#include <vector>

#include <json.hpp>

#include <zhiyi/file.h>
#include <zhiyi/safe_file.h>
#include <zhiyi/unicode.h>

#include <cxxime/ime_menu.h>
#include <cxxime/plugin_package_digest.h>
#include <cxxime/problem_log.h>
#include <cxxime/safe_zip.h>

#include "models_util.h"  // settings/: the parts of the Windows models page that need no window
#include "plugin_manifest.h"
#include "plugin_text.h"

namespace cxxime::plugin {

namespace {

namespace models = cxxime::settings::models;
namespace platform = zhiyi::platform;
using Json = nlohmann::json;

constexpr std::size_t kMostRequestBytes = 4096;
constexpr std::size_t kMostReplyBytes = 48 * 1024;  // of the plugins of one "list" reply
constexpr const char* kIncoming = ".incoming";
constexpr const char* kStaging = ".import-";

std::string dump(const Json& json) { return json.dump(-1, ' ', false, Json::error_handler_t::replace); }

std::string refused(const std::string& error, const std::string& detail = {}) {
    Json reply = {{"ok", false}, {"error", error}};
    if (!detail.empty()) reply["detail"] = detail;
    return dump(reply);
}

std::string text_member(const Json& json, const char* name) {
    const auto it = json.find(name);
    return it != json.end() && it->is_string() ? it->get<std::string>() : std::string();
}

// The manifest's own names: 高级选词 and 高级联想 are "rank" and "next" again.
Json declared(const Manifest& manifest) {
    Json list = Json::array();
    for (std::size_t i = 0; i < kCapabilityCount; ++i) {
        const auto capability = static_cast<Capability>(i);
        if (capability == Capability::kAdvancedRank || capability == Capability::kAdvancedNext) continue;
        if (manifest.declares(capability)) list.push_back(capability_name(capability));
    }
    return list;
}

// The keys under "plugins" the plugin can be chosen for. models::kPluginChoices stands in Capability's order.
Json slots(const Manifest& manifest) {
    static_assert(std::size(models::kPluginChoices) == kCapabilityCount, "every capability has its choice");
    Json list = Json::array();
    for (std::size_t i = 0; i < kCapabilityCount; ++i) {
        if (manifest.declares(static_cast<Capability>(i))) list.push_back(models::kPluginChoices[i].key);
    }
    return list;
}

models::ConsentDeclares consent_declares(const Manifest& manifest) {
    models::ConsentDeclares declares;
    declares.next = manifest.declares(Capability::kNext);
    declares.rank = manifest.declares(Capability::kRank);
    declares.compose = manifest.declares(Capability::kCompose);
    declares.translate = manifest.declares(Capability::kTranslate);
    declares.voice = manifest.declares(Capability::kVoice);
    declares.voice_stream = manifest.voice_options.mode == VoiceMode::kStream;
    declares.voice_cloud = manifest.voice_options.cloud;
    declares.translate_cloud = manifest.translate_options.cloud;
    declares.convert = manifest.declares(Capability::kConvert);
    declares.correct = manifest.declares(Capability::kCorrect);
    declares.remember = manifest.declares(Capability::kRemember);
    declares.cloud = manifest.cloud;
    return declares;
}

// The keys of data/ui.*.json for what the confirmation says the plugin receives, in its order.
Json receives_keys(const Manifest& manifest) {
    Json list = Json::array();
    for (const char* key : models::consent_parts(consent_declares(manifest))) list.push_back(key);
    return list;
}

bool entry_exists(const std::string& path) {
    struct stat status = {};
    return lstat(path.c_str(), &status) == 0;
}

// Never over anything, an empty folder included.
bool move_into_place(const std::string& from, const std::string& to) {
    return platform::rename_exclusive(from, to);
}

void remove_entry(const std::string& folder, const std::string& name) {
    const int base = platform::open_folder(folder);
    if (base < 0) return;
    platform::remove_beneath(base, name);
    close(base);
}

// What was left behind by an import that never ended, in `folder`: entries whose name starts with
// `prefix`, other than `keep`, and older than `age`. Its age is that of its status change, not of
// its modification: a copy that kept the time of an older file has just arrived.
void remove_stale(const std::string& folder, const std::string& prefix, const std::string& keep,
                  std::chrono::seconds age) {
    const int base = platform::open_folder(folder);
    if (base < 0) return;
    std::vector<std::string> names;
    if (DIR* entries = opendir(folder.c_str())) {
        while (const dirent* entry = readdir(entries)) {
            const std::string name = entry->d_name;
            if (name != "." && name != ".." && name != keep && name.compare(0, prefix.size(), prefix) == 0) {
                names.push_back(name);
            }
        }
        closedir(entries);
    }
    const std::time_t now = std::time(nullptr);
    for (const std::string& name : names) {
        struct stat status = {};
        if (fstatat(base, name.c_str(), &status, AT_SYMLINK_NOFOLLOW) == 0 && now - status.st_ctime > age.count()) {
            platform::remove_beneath(base, name);
        }
    }
    close(base);
}

}  // namespace

// A program the command names inside the package, packed without its x bit (a zip made on Windows
// holds none): given it when it is a program of this system.
void make_program_executable(const std::string& staging, const std::string& id, const Manifest& manifest) {
    namespace platform = zhiyi::platform;
    if (manifest.command.empty()) return;
    std::string name = manifest.command.front();
    while (name.rfind("./", 0) == 0) name.erase(0, 2);
    if (name.empty() || name.front() == '/' || name.find('/') == std::string::npos) return;
    const int base = platform::open_folder(staging);
    if (base < 0) return;
    const int file = platform::open_file_beneath(base, id + "/" + name);
    close(base);
    if (file < 0) return;
    std::uint32_t magic = 0;
    if (read(file, &magic, sizeof(magic)) == static_cast<ssize_t>(sizeof(magic)) &&
        (magic == 0xfeedfacfu || magic == 0xbebafecau || magic == 0xbfbafecau)) {
        fchmod(file, 0700);
    }
    close(file);
}

namespace {

// ---- Looking at one plugin ----

struct Inspection {
    std::string error;  // empty: the rest is filled
    std::string detail;
    Manifest manifest;
    PackageDigest digest;
    bool granted = false;  // the consent on record covers the package as it is
    bool after = false;    // and the text after the caret for 高级选词 and 高级联想
    std::string program;   // what is started: on record, else what the command resolves to
};

Inspection inspect(const HostOptions& paths, const std::string& id, const std::function<bool()>& stopped) {
    Inspection result;
    const std::string folder = plugin_folder(paths.plugins_dir, id);
    if (folder.empty()) {
        result.error = "bad_id";
        return result;
    }
    if (!entry_exists(folder)) {
        result.error = "not_found";
        return result;
    }
    // The package first, then plugin.json: what is shown is part of what the consent covers.
    result.digest = plugin_package_digest(std::filesystem::path(folder), stopped);
    if (!result.digest.ok) {
        result.error = result.digest.stopped ? "stopped" : "unreadable";
        result.detail = result.digest.error;
        return result;
    }
    if (!load_manifest(paths.plugins_dir, id, &result.manifest, &result.detail)) {
        result.error = "invalid";
        return result;
    }
    if (result.manifest.bytes != result.digest.manifest) {
        result.error = "changed";
        return result;
    }
    result.granted = consent_granted(paths.consent_path, result.manifest, result.digest.hex, &result.program);
    if (result.granted) {
        const std::map<std::string, Consent> consents = read_consents(paths.consent_path);
        const auto record = consents.find(id);
        result.after = record != consents.end() && record->second.after;
    }
    if (!result.granted && !resolve_command(result.manifest, "", &result.program, &result.detail)) {
        result.error = "unusable";
    }
    return result;
}

// The dialog's texts, from data/ui.<language>.json.
class Strings {
public:
    Strings(const std::string& folder, bool chinese) {
        std::string bytes;
        if (platform::read_file(folder + (chinese ? "/ui.zh-CN.json" : "/ui.en-US.json"), 4 * 1024 * 1024, &bytes)) {
            table_ = Json::parse(bytes, nullptr, false);
        }
    }
    std::wstring operator()(const char* key) {
        if (table_.is_object()) {
            const auto found = table_.find(key);
            if (found != table_.end() && found->is_string()) {
                return platform::utf8_to_wide(found->get<std::string>());
            }
        }
        missing_ = true;
        return {};
    }
    bool missing() const { return missing_; }

private:
    Json table_;
    bool missing_ = false;
};

std::wstring one_line(const std::string& text) { return platform::utf8_to_wide(fold_plugin_text(text)); }

}  // namespace

struct Admin::Impl {
    struct Job {
        std::uint64_t number = 0;
        std::string kind;
        std::string state = "running";  // running, waiting, done, failed, exists
        std::string error;
        std::string detail;
        Json result = Json::object();
        std::uint64_t done_bytes = 0;
        std::uint64_t total_bytes = 0;
    };
    // An unpacked package waiting for "replace or keep both".
    struct Held {
        std::string staging;  // a folder of ours in the plugins folder
        std::string staged;   // the plugin inside it
        std::string id;
    };
    // Where the person's answer arrives. Shared with the answering block, which may outlive us.
    struct Mailbox {
        std::mutex mutex;
        std::condition_variable event;
        bool stopping = false;
        std::uint64_t asked = 0;
        std::optional<bool> answer;
    };
    enum class Answer { kYes, kNo, kNobody, kStopped };

    AdminOptions options;
    AdminHooks hooks;
    const Host* host;
    const std::shared_ptr<Mailbox> mailbox = std::make_shared<Mailbox>();

    std::mutex mutex;  // everything below
    std::condition_variable wake;
    std::thread thread;
    std::function<void()> task;
    bool busy = false;
    std::uint64_t numbers = 0;
    Job job;
    std::optional<Held> held;
    std::atomic<bool> stopping{false};
    std::mutex stop_mutex;  // one stop() at a time

    Impl(AdminOptions given, AdminHooks used, const Host* running)
        : options(std::move(given)), hooks(std::move(used)), host(running) {}

    void run() {
        for (;;) {
            std::function<void()> next;
            {
                std::unique_lock<std::mutex> lock(mutex);
                wake.wait(lock, [&] { return stopping.load() || static_cast<bool>(task); });
                if (stopping) return;
                next = std::move(task);
                task = nullptr;
            }
            try {
                next();
            } catch (...) {
                log_problem("plugins", "a plugin request stopped on an exception");
                fail("failed");
            }
            std::lock_guard<std::mutex> lock(mutex);
            busy = false;
        }
    }

    // ---- The job ----

    void finish(Json result) {
        std::lock_guard<std::mutex> lock(mutex);
        job.state = "done";
        job.result = std::move(result);
    }
    void fail(const std::string& error, const std::string& detail = {}) {
        std::lock_guard<std::mutex> lock(mutex);
        job.state = "failed";
        job.error = error;
        job.detail = detail;
    }
    void state(const char* name) {
        std::lock_guard<std::mutex> lock(mutex);
        job.state = name;
    }

    // ---- Settings ----

    Config::PluginsConfig chosen() const {
        const std::shared_ptr<const Config> config = hooks.settings ? hooks.settings() : nullptr;
        return config ? config->plugins : Config::PluginsConfig();
    }
    bool patch(const std::string& merge_patch) { return hooks.patch && hooks.patch(merge_patch); }
    // The host reads manifests and consents again.
    bool reload() {
        return patch("{\"plugins\":{\"generation\":" +
                     std::to_string(models::next_generation(chosen().generation)) + "}}");
    }
    // True once the host has no process for `id` and starts none: only then may its folders move
    // (a program still running would write them anew; macOS renames them under it without a word).
    bool wait_until_stopped(const std::string& id) {
        const auto due = std::chrono::steady_clock::now() + options.stop_wait;
        while (host && host->has_process(id)) {
            if (stopping || std::chrono::steady_clock::now() >= due) return false;
            std::this_thread::sleep_for(std::chrono::milliseconds(20));
        }
        return true;
    }

    // ---- The question ----

    Answer ask(const Question& question) {
        std::uint64_t serial = 0;
        {
            std::lock_guard<std::mutex> lock(mailbox->mutex);
            if (mailbox->stopping) return Answer::kStopped;
            serial = ++mailbox->asked;
            mailbox->answer.reset();
        }
        const auto answer = [box = mailbox, serial](bool yes) {
            std::lock_guard<std::mutex> lock(box->mutex);
            if (box->asked != serial || box->answer) return;
            box->answer = yes;
            box->event.notify_all();
        };
        state("waiting");
        if (!hooks.ask || !hooks.ask(question, answer)) return Answer::kNobody;
        std::optional<bool> given;
        bool stopped = false;
        {
            std::unique_lock<std::mutex> lock(mailbox->mutex);
            mailbox->event.wait_for(lock, options.answer_wait,
                                    [&] { return mailbox->stopping || mailbox->answer.has_value(); });
            stopped = mailbox->stopping;
            given = mailbox->answer;
            ++mailbox->asked;  // a later answer is for nobody
        }
        state("running");
        if (stopped || !given) {
            if (hooks.withdraw) hooks.withdraw();
            return stopped ? Answer::kStopped : Answer::kNo;
        }
        return *given ? Answer::kYes : Answer::kNo;
    }

    // False with the job failed when the answer is not yes.
    bool agreed(const Question& question) {
        switch (ask(question)) {
        case Answer::kYes: return true;
        case Answer::kNo: fail("declined"); break;
        case Answer::kNobody: fail("no_confirmation"); break;
        case Answer::kStopped: fail("stopped"); break;
        }
        return false;
    }

    bool chinese() const {
        const std::shared_ptr<const Config> config = hooks.settings ? hooks.settings() : nullptr;
        return ime_menu_uses_chinese(config ? config->ui_language : std::string("auto"));
    }

    std::string name_of(const Manifest& manifest) const {
        const std::string name = fold_plugin_text(manifest.name);
        return name.empty() ? manifest.id : name;
    }

    // ---- Jobs ----

    std::function<bool()> stop_check() {
        return [this] { return stopping.load(); };
    }

    void inspect_job(const std::string& id) {
        const Inspection found = inspect(options.paths, id, stop_check());
        if (!found.error.empty()) return fail(found.error, found.detail);
        const Manifest& manifest = found.manifest;
        Json env = Json::object();
        for (const auto& [name, value] : manifest.env) env[fold_plugin_text(name)] = fold_plugin_text(value);
        const ProgramSignature signature = program_signature(found.program);
        const std::string record = found.granted ? consent_hash(found.digest.hex, found.program) : std::string();
        finish({{"id", id},
                {"name", name_of(manifest)},
                {"version", fold_plugin_text(manifest.version)},
                {"description", fold_plugin_text(manifest.description)},
                {"declares", declared(manifest)},
                {"slots", slots(manifest)},
                {"cloud", manifest.cloud},
                {"receives", receives_keys(manifest)},
                {"command", fold_plugin_text(command_line(found.program, manifest.command))},
                {"env", env},
                {"folder", manifest.folder},
                {"program", found.program},
                {"files", found.digest.files},
                {"bytes", found.digest.bytes},
                {"digest", found.digest.hex},
                {"signature",
                 {{"state", signature.state},
                  {"signer", fold_plugin_text(signature.signer)},
                  {"team", fold_plugin_text(signature.team)},
                  {"quarantined", signature.quarantined}}},
                {"consent", found.granted ? "granted" : "needed"},
                {"consent_after", found.after},
                {"voice_ack", found.granted && voice_acknowledged(options.paths.consent_path, id, record)}});
    }

    // `after`: it is to get the text after the caret (高级选词, 高级联想), which a consent of 1.9.3 and
    // before did not say: such a consent is asked for again.
    void confirm_job(const std::string& id, bool after) {
        const Inspection shown = inspect(options.paths, id, stop_check());
        if (!shown.error.empty()) return fail(shown.error, shown.detail);
        const Manifest& manifest = shown.manifest;
        const auto done = [&](const Inspection& package, bool asked) {
            const std::string record = consent_hash(package.digest.hex, package.program);
            finish({{"id", id},
                    {"asked", asked},
                    {"after", package.after},
                    {"voice_ack_needed", package.manifest.voice && !voice_acknowledged(options.paths.consent_path, id, record)}});
        };
        const Config::PluginsConfig plugins = chosen();
        after = after || plugins.advanced_rank == id || plugins.advanced_next == id;
        if (shown.granted && (!after || shown.after)) return done(shown, false);

        Question question;
        question.id = id;
        question.chinese = chinese();
        question.name = name_of(manifest);
        question.program = shown.program;
        question.signature = program_signature(shown.program);
        question.signature.signer = fold_plugin_text(question.signature.signer);
        question.signature.team = fold_plugin_text(question.signature.team);

        // Shown whole: nothing the user consents to is cut off.
        const std::wstring command = one_line(command_line(shown.program, manifest.command));
        std::wstring environment;
        for (const auto& [name, value] : manifest.env) {
            environment += L"\n    " + one_line(name) + L"=" + one_line(value);
        }
        if (command.size() + environment.size() > kMostShownUnits) return fail("too_long");
        Strings text(options.ui_dir, question.chinese);
        if (!environment.empty()) environment = L"\n" + text("plugins.consent_env") + environment;
        std::wstring receives;
        for (const char* part : models::consent_parts(consent_declares(manifest))) {
            if (!receives.empty()) receives += L"\n";
            receives += text(part);
        }
        question.title = platform::wide_to_utf8(text("plugins.consent_title"));
        question.message = platform::wide_to_utf8(models::filled(
            text("models.consent"), {{L"{name}", platform::utf8_to_wide(question.name)},
                                     {L"{command}", command},
                                     {L"{folder}", one_line(manifest.folder)},
                                     {L"{env}", environment},
                                     {L"{files}", std::to_wstring(shown.digest.files)},
                                     {L"{size}", models::size_text(shown.digest.bytes)},
                                     {L"{receives}", receives}}));
        // A question that cannot be put into words is not asked.
        if (text.missing()) return fail("no_confirmation", "the interface texts are missing");
        if (!agreed(question)) return;

        // What was shown is what is consented to.
        Inspection now = inspect(options.paths, id, stop_check());
        if (!now.error.empty()) return fail(now.error, now.detail);
        if (now.digest.hex != shown.digest.hex || now.program != shown.program ||
            now.manifest.bytes != shown.manifest.bytes) {
            return fail("changed");
        }
        if (!grant_consent(options.paths.consent_path, now.manifest, now.program, now.digest.hex)) {
            return fail("not_saved");
        }
        now.after = true;  // grant_consent: the question said so
        reload();
        done(now, true);
    }

    // The second confirmation: only for a plugin whose consent covers it as it is.
    void confirm_voice_job(const std::string& id) {
        const Inspection shown = inspect(options.paths, id, stop_check());
        if (!shown.error.empty()) return fail(shown.error, shown.detail);
        if (!shown.manifest.voice) return fail("not_voice");
        if (!shown.granted) return fail("needs_consent");
        const std::string record = consent_hash(shown.digest.hex, shown.program);
        if (voice_acknowledged(options.paths.consent_path, id, record)) {
            return finish({{"id", id}, {"asked", false}});
        }
        Question question;
        question.voice = true;
        question.id = id;
        question.chinese = chinese();
        question.name = name_of(shown.manifest);
        question.signature = program_signature(shown.program);
        question.signature.signer = fold_plugin_text(question.signature.signer);
        question.signature.team = fold_plugin_text(question.signature.team);
        Strings text(options.ui_dir, question.chinese);
        const bool stream = shown.manifest.voice_options.mode == VoiceMode::kStream;
        question.title = platform::wide_to_utf8(text("models.voice_ack_title"));
        question.message = platform::wide_to_utf8(models::filled(
            text("models.voice_ack"),
            {{L"{name}", platform::utf8_to_wide(question.name)},
             {L"{mode}", text(stream ? "models.voice_mode_stream" : "models.voice_mode_final")}}));
        if (text.missing()) return fail("no_confirmation", "the interface texts are missing");
        if (!agreed(question)) return;
        const Inspection now = inspect(options.paths, id, stop_check());
        if (!now.error.empty()) return fail(now.error, now.detail);
        if (!now.granted || consent_hash(now.digest.hex, now.program) != record) return fail("changed");
        if (!grant_voice_ack(options.paths.consent_path, id, record)) return fail("not_saved");
        reload();
        finish({{"id", id}, {"asked", true}});
    }

    // ---- Import ----

    void discard(const Held& package) {
        const std::size_t slash = package.staging.rfind('/');
        if (slash != std::string::npos) remove_entry(package.staging.substr(0, slash), package.staging.substr(slash + 1));
    }

    // Unpacks `name` of the incoming folder into a staging folder of ours. False: the job failed.
    bool unpack(const std::string& name, Held* package, std::string* version) {
        const std::string& plugins = options.paths.plugins_dir;
        const std::string incoming = plugins + "/" + kIncoming;
        const int base = platform::open_folder(incoming);
        const int file = base >= 0 ? platform::open_file_beneath(base, name) : -1;
        // The incoming file goes whatever becomes of it.
        struct Incoming {
            int base;
            int file;
            const std::string& name;
            ~Incoming() {
                if (file >= 0) close(file);
                if (base >= 0) {
                    unlinkat(base, name.c_str(), 0);
                    close(base);
                }
            }
        } const arrived{base, file, name};
        if (file < 0) return fail("bad_file"), false;

        for (int attempt = 0; attempt < 100 && package->staging.empty(); ++attempt) {
            static std::atomic<unsigned> serial{0};
            const std::string staging = plugins + "/" + kStaging + std::to_string(getpid()) + "-" + std::to_string(++serial);
            if (mkdir(staging.c_str(), 0700) == 0) package->staging = staging;
        }
        if (package->staging.empty()) return fail("io"), false;

        SafeZip zip;
        ZipError error;
        const auto zip_failed = [&] {
            fail("zip", chinese() ? error.zh : error.en);
            return false;
        };
        if (!zip.open(incoming + "/" + name, ZipLimits::plugin(), &error)) return zip_failed();
        zip.set_stop(stop_check());  // one entry may be a model of gigabytes: exit does not wait for it
        // plugin.json at the top, else in the one folder that has it.
        std::string prefix;
        std::string base_name = name.substr(0, name.rfind('.'));
        bool top = false;
        std::vector<std::string> folders;
        std::uint64_t total = 0;
        for (const ZipEntry& entry : zip.files()) {
            total += entry.size;
            if (entry.path == "plugin.json") {
                top = true;
                continue;
            }
            const std::size_t slash = entry.path.find('/');
            if (slash != std::string::npos && slash > 0 && entry.path.substr(slash + 1) == "plugin.json") {
                const std::string folder = entry.path.substr(0, slash);
                if (std::find(folders.begin(), folders.end(), folder) == folders.end()) folders.push_back(folder);
            }
        }
        if (!top) {
            if (folders.size() != 1) return fail("no_manifest"), false;
            base_name = folders[0];
            prefix = folders[0] + "/";
        }
        package->id = models::derive_plugin_id(base_name);
        package->staged = package->staging + "/" + package->id;
        if (mkdir(package->staged.c_str(), 0700) != 0) return fail("io"), false;
        std::uint64_t done = 0;
        for (const ZipEntry& entry : zip.files()) {
            if (stopping) return fail("stopped"), false;
            if (!prefix.empty() && entry.path.compare(0, prefix.size(), prefix) != 0) continue;
            // What the confirmation would not cover is not installed.
            if (plugin_package_leaves_out(entry.path.substr(prefix.size()))) continue;
            if (!zip.extract(entry, package->staged, prefix, &error)) {
                if (stopping) return fail("stopped"), false;
                return zip_failed();
            }
            done += entry.size;
            std::lock_guard<std::mutex> lock(mutex);
            job.done_bytes = done;
            job.total_bytes = total;
        }
        // The manifest must load: nothing is installed that Settings could not list.
        Manifest manifest;
        std::string why;
        if (!load_manifest(package->staging, package->id, &manifest, &why)) return fail("invalid", why), false;
        make_program_executable(package->staging, package->id, manifest);
        *version = fold_plugin_text(manifest.version);
        return true;
    }

    void import_job(const std::string& name) {
        const std::string& plugins = options.paths.plugins_dir;
        platform::create_directories(plugins);
        remove_stale(plugins, kStaging, "", options.stale_after);
        remove_stale(plugins + "/" + kIncoming, "", name, options.stale_after);
        Held package;
        std::string version;
        if (!unpack(name, &package, &version)) return discard(package);
        const std::string target = plugins + "/" + package.id;
        if (!entry_exists(target)) {
            const bool moved = move_into_place(package.staged, target);
            discard(package);
            if (!moved) return fail("io");
            return finish({{"id", package.id}, {"version", version}});
        }
        Manifest installed;
        std::string why;
        Json result = {{"id", package.id}, {"version", version}};
        if (load_manifest(plugins, package.id, &installed, &why)) {
            result["installed_version"] = fold_plugin_text(installed.version);
        }
        result["keep_both_id"] = models::unused_plugin_id(
            package.id, [&](const std::string& id) { return entry_exists(plugins + "/" + id); });
        std::lock_guard<std::mutex> lock(mutex);
        held = package;
        job.state = "exists";
        job.result = std::move(result);
    }

    void commit_job(const Held& package, bool replace) {
        const std::string& plugins = options.paths.plugins_dir;
        const std::string target = plugins + "/" + package.id;
        if (!replace) {
            const std::string id = models::unused_plugin_id(
                package.id, [&](const std::string& other) { return entry_exists(plugins + "/" + other); });
            const bool moved = move_into_place(package.staged, plugins + "/" + id);
            discard(package);
            if (!moved) return fail("io");
            return finish({{"id", id}});
        }
        const Config::PluginsConfig before = chosen();
        const bool in_use = models::uses_plugin(before, package.id);
        if (in_use && !patch(models::clear_patch(before, package.id))) {
            discard(package);
            return fail("patch_failed");
        }
        const bool gone = wait_until_stopped(package.id);
        const auto put_back = [&] {
            if (in_use) patch(models::restore_patch(before, package.id, models::next_generation(chosen().generation)));
        };
        if (!gone) {
            put_back();
            discard(package);
            return fail(stopping ? "stopped" : "replace_failed", "the plugin is still running");
        }
        // Not a name of a plugin (the space), and one the Trash shows.
        std::string old = plugins + "/" + package.id + " (old)";
        for (int n = 2; entry_exists(old) && n < 100; ++n) {
            old = plugins + "/" + package.id + " (old " + std::to_string(n) + ")";
        }
        const bool existed = entry_exists(target);
        if (existed && !move_into_place(target, old)) {
            put_back();
            discard(package);
            return fail("replace_failed");
        }
        if (!move_into_place(package.staged, target)) {
            if (existed) move_into_place(old, target);
            put_back();
            discard(package);
            return fail("replace_failed");
        }
        discard(package);
        const bool trashed = !existed || (hooks.trash && hooks.trash(old));
        if (in_use) {
            put_back();
        } else {
            reload();
        }
        Json result = {{"id", package.id}, {"replaced", true}};
        if (!trashed) result["left_at"] = old;
        finish(std::move(result));
    }

    // ---- Delete ----

    // The folder or file at `path` to the Trash; a link standing there is only removed.
    bool trash_entry(const std::string& path) {
        struct stat status = {};
        if (lstat(path.c_str(), &status) != 0) return true;
        if (S_ISLNK(status.st_mode)) return unlink(path.c_str()) == 0;
        return hooks.trash && hooks.trash(path);
    }

    void delete_job(const std::string& id) {
        const std::string folder = plugin_folder(options.paths.plugins_dir, id);
        if (!entry_exists(folder)) return fail("not_found");
        const Config::PluginsConfig before = chosen();
        // A paused translation / voice choice is not running, yet it goes from the settings too (names_plugin, as
        // Windows' remove_plugin): switching translation or voice back on must not bring back a deleted plugin.
        const bool in_use = models::names_plugin(before, id);
        if (in_use && !patch(models::clear_patch(before, id))) return fail("patch_failed");
        const auto put_back = [&] {
            if (in_use) patch(models::restore_patch(before, id, models::next_generation(chosen().generation)));
        };
        if (!wait_until_stopped(id)) {
            put_back();
            return fail(stopping ? "stopped" : "trash_failed", "the plugin is still running");
        }
        if (!trash_entry(folder)) {
            put_back();
            return fail("trash_failed", folder);
        }
        const std::string data = options.paths.data_dir + "/" + id;
        const bool data_gone = trash_entry(data);
        revoke_consent(options.paths.consent_path, id);
        if (!in_use) reload();
        Json result = {{"id", id}};
        if (!data_gone) result["data_left_at"] = data;
        finish(std::move(result));
    }

    // ---- Requests ----

    std::string status() const {
        Json plugins = host ? Json::parse(host->status_json(), nullptr, false) : Json::object();
        if (!plugins.is_object()) plugins = Json::object();
        return dump({{"ok", true},
                     {"available", options.available},
                     {"reason", options.unavailable_reason},
                     {"plugins", plugins}});
    }

    std::string list(std::size_t offset) const {
        const std::vector<std::string> ids = list_plugin_ids(options.paths.plugins_dir);
        const std::map<std::string, Consent> consents = read_consents(options.paths.consent_path);
        Json rows = Json::array();
        std::size_t bytes = 0;
        std::size_t next = std::min(offset, ids.size());
        for (; next < ids.size(); ++next) {
            const std::string& id = ids[next];
            Manifest manifest;
            std::string error;
            Json row = {{"id", id}};
            if (load_manifest(options.paths.plugins_dir, id, &manifest, &error)) {
                const auto record = consents.find(id);
                row["valid"] = true;
                row["name"] = name_of(manifest);
                row["version"] = fold_plugin_text(manifest.version);
                row["description"] = fold_plugin_text(manifest.description);
                row["declares"] = declared(manifest);
                row["slots"] = slots(manifest);
                row["cloud"] = manifest.cloud;
                // What the Models page says under the voice plugin chosen.
                if (manifest.declares(Capability::kVoice)) {
                    row["voice_stream"] = manifest.voice_options.mode == VoiceMode::kStream;
                    row["voice_max_seconds"] = manifest.voice_options.max_seconds;
                }
                // The languages the Learning page offers while this plugin translates, with or
                // without a language pack.
                if (manifest.declares(Capability::kTranslate)) {
                    row["translate_sources"] = manifest.translate_options.sources;
                    row["translate_targets"] = manifest.translate_options.targets;
                }
                // What is on record, without reading the package: "inspect" tells whether it holds.
                row["recorded"] = consent_may_match(options.paths.consent_path, manifest);
                row["after_recorded"] = record != consents.end() && record->second.after;
                row["voice_recorded"] = record != consents.end() && !record->second.hash.empty() &&
                                        record->second.voice_ack == record->second.hash;
            } else {
                row["valid"] = false;
                row["error"] = fold_plugin_text(error);
            }
            const std::size_t size = dump(row).size();
            if (!rows.empty() && bytes + size > kMostReplyBytes) break;
            bytes += size;
            rows.push_back(std::move(row));
        }
        return dump({{"ok", true}, {"plugins", rows}, {"next", next}, {"more", next < ids.size()}});
    }

    std::string job_reply(const Json& request) {
        std::lock_guard<std::mutex> lock(mutex);
        const auto number = request.find("job");
        if (number == request.end() || !number->is_number_unsigned() || job.number == 0 ||
            number->get<std::uint64_t>() != job.number) {
            return refused("no_job");
        }
        // Not over before the next job can be taken (the thread may still be putting things away).
        const bool settled = !busy || job.state == "waiting";
        Json reply = {{"ok", true},
                      {"job", job.number},
                      {"kind", job.kind},
                      {"state", settled ? job.state : std::string("running")},
                      {"result", job.result},
                      {"done_bytes", job.done_bytes},
                      {"total_bytes", job.total_bytes}};
        if (!job.error.empty()) reply["error"] = job.error;
        if (!job.detail.empty()) reply["detail"] = job.detail;
        return dump(reply);
    }

    // With `mutex` held: a new job of `kind` running `work`, and its reply.
    std::string post(const char* kind, std::function<void()> work) {
        if (stopping) return refused("stopped");
        if (busy) return refused("busy");
        if (held) {  // a package nobody decided about
            discard(*held);
            held.reset();
        }
        job = Job();
        job.number = ++numbers;
        job.kind = kind;
        busy = true;
        task = std::move(work);
        if (!thread.joinable()) thread = std::thread([this] { run(); });
        wake.notify_all();
        return dump({{"ok", true}, {"job", job.number}});
    }

    std::string handle(const std::string& payload) {
        if (stopping) return refused("stopped");
        if (payload.size() > kMostRequestBytes) return refused("bad_request");
        const Json request = Json::parse(payload, nullptr, false);
        if (!request.is_object()) return refused("bad_request");
        const std::string op = text_member(request, "op");
        if (op == "status") return status();
        if (op == "list") {
            const auto offset = request.find("offset");
            return list(offset != request.end() && offset->is_number_unsigned() ? offset->get<std::size_t>() : 0);
        }
        if (op == "job") return job_reply(request);
        if (op == "reload") return reload() ? dump({{"ok", true}}) : refused("patch_failed");

        if (op == "import_commit" || op == "import_cancel") {
            std::lock_guard<std::mutex> lock(mutex);
            const auto number = request.find("job");
            if (busy || !held || number == request.end() || !number->is_number_unsigned() ||
                number->get<std::uint64_t>() != job.number) {
                return refused(busy ? "busy" : "no_job");
            }
            const Held package = *held;
            if (op == "import_cancel") {
                held.reset();
                discard(package);
                job.state = "failed";
                job.error = "cancelled";
                return dump({{"ok", true}});
            }
            const std::string mode = text_member(request, "mode");
            if (mode != "replace" && mode != "keep_both") return refused("bad_request");
            held.reset();
            job.state = "running";
            busy = true;
            const bool replace = mode == "replace";
            task = [this, package, replace] { commit_job(package, replace); };
            wake.notify_all();
            return dump({{"ok", true}, {"job", job.number}});
        }

        if (op == "import") {
            if (!options.available) return refused("unavailable", options.unavailable_reason);
            const std::string file = text_member(request, "file");
            if (file.empty() || file.front() == '.' || file.size() > 255 || file.find('/') != std::string::npos ||
                file.find('\0') != std::string::npos) {
                return refused("bad_file");
            }
            std::lock_guard<std::mutex> lock(mutex);
            return post("import", [this, file] { import_job(file); });
        }

        if (op != "inspect" && op != "confirm" && op != "confirm_voice" && op != "delete") {
            return refused("unknown_op");
        }
        const std::string id = text_member(request, "id");
        if (!valid_plugin_id(id)) return refused("bad_id");
        if ((op == "confirm" || op == "confirm_voice") && !options.available) {
            return refused("unavailable", options.unavailable_reason);
        }
        const auto after_member = request.find("after");
        if (after_member != request.end() && !after_member->is_boolean()) return refused("bad_request");
        const bool after = after_member != request.end() && after_member->get<bool>();
        std::lock_guard<std::mutex> lock(mutex);
        if (op == "inspect") return post("inspect", [this, id] { inspect_job(id); });
        if (op == "confirm") return post("confirm", [this, id, after] { confirm_job(id, after); });
        if (op == "confirm_voice") return post("confirm_voice", [this, id] { confirm_voice_job(id); });
        return post("delete", [this, id] { delete_job(id); });
    }

    void stop() {
        std::lock_guard<std::mutex> one(stop_mutex);
        {
            std::lock_guard<std::mutex> lock(mutex);
            stopping = true;
        }
        {
            std::lock_guard<std::mutex> lock(mailbox->mutex);
            mailbox->stopping = true;
            mailbox->event.notify_all();
        }
        wake.notify_all();
        if (thread.joinable()) thread.join();
        std::lock_guard<std::mutex> lock(mutex);
        if (held) {
            discard(*held);
            held.reset();
        }
    }
};

Admin::Admin(AdminOptions options, AdminHooks hooks, const Host* host)
    : impl_(std::make_unique<Impl>(std::move(options), std::move(hooks), host)) {}

Admin::~Admin() { stop(); }

std::string Admin::handle(const std::string& request) {
    try {
        return impl_->handle(request);
    } catch (...) {
        log_problem("plugins", "a plugin request failed with an exception");
        return refused("failed");
    }
}

void Admin::stop() { impl_->stop(); }

}  // namespace cxxime::plugin
