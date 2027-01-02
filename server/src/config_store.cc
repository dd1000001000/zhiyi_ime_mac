// Copyright (c) 2026 CxxIME Contributors. Apache License 2.0.

#include "config_store.h"

#include <algorithm>
#include <cstdint>
#include <string>
#include <utility>

#ifdef _WIN32
#include <windows.h>
#else
#include <cerrno>

#include <zhiyi/file.h>
#include <zhiyi/unicode.h>
#endif

#include <json.hpp>

#include <cxxime/data_path.h>
#include <cxxime/machine_translation.h>
#include <cxxime/model_provider.h>
#include <cxxime/problem_log.h>
#include <cxxime/uni_model.h>

namespace {

#ifndef _WIN32
// The error codes this file hands back (*error_code, and cxxime::windows_error_text) are errno
// values on macOS; the code below names them as the Windows build does.
constexpr unsigned long ERROR_SUCCESS = 0;
constexpr unsigned long ERROR_INVALID_PARAMETER = EINVAL;
constexpr unsigned long ERROR_INVALID_DATA = EILSEQ;
constexpr unsigned long ERROR_NO_UNICODE_TRANSLATION = EILSEQ;
#endif

void set_failure(ConfigStoreFailure* failure, ConfigStoreFailure value) {
    if (failure) {
        *failure = value;
    }
}

#ifdef _WIN32

std::wstring utf8_to_wide(const std::string& text) {
    if (text.empty()) {
        return {};
    }
    int size = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(),
                                    static_cast<int>(text.size()), nullptr, 0);
    if (size <= 0) {
        return {};
    }
    std::wstring result(static_cast<std::size_t>(size), L'\0');
    if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(),
                            static_cast<int>(text.size()), &result[0], size) != size) {
        return {};
    }
    return result;
}

bool read_file(const std::wstring& path, std::string* contents, unsigned long* error_code) {
    HANDLE file = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE,
                              nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE) {
        if (error_code) {
            *error_code = GetLastError();
        }
        return false;
    }

    LARGE_INTEGER size = {};
    bool succeeded = GetFileSizeEx(file, &size) != FALSE;
    unsigned long result = succeeded ? ERROR_SUCCESS : GetLastError();
    if (succeeded &&
        (size.QuadPart < 0 || size.QuadPart > static_cast<LONGLONG>(cxxime::CONTROL_MAX_PAYLOAD))) {
        succeeded = false;
        result = ERROR_FILE_TOO_LARGE;
    }
    if (succeeded) {
        contents->resize(static_cast<std::size_t>(size.QuadPart));
        DWORD read = 0;
        succeeded =
            contents->empty() || (ReadFile(file, &(*contents)[0],
                                           static_cast<DWORD>(contents->size()), &read, nullptr) &&
                                  read == static_cast<DWORD>(contents->size()));
        result = succeeded ? ERROR_SUCCESS : GetLastError();
    }
    CloseHandle(file);
    if (error_code) {
        *error_code = result;
    }
    return succeeded;
}

bool atomic_write_file(const std::wstring& path, const std::string& contents,
                       unsigned long* error_code) {
    const std::wstring temporary_path = path + L".tmp";
    HANDLE file = CreateFileW(temporary_path.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
                              FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE) {
        if (error_code) {
            *error_code = GetLastError();
        }
        return false;
    }

    DWORD written = 0;
    bool succeeded =
        contents.empty() ||
        (WriteFile(file, contents.data(), static_cast<DWORD>(contents.size()), &written, nullptr) &&
         written == static_cast<DWORD>(contents.size()));
    if (succeeded) {
        succeeded = FlushFileBuffers(file) != FALSE;
    }
    unsigned long result = succeeded ? ERROR_SUCCESS : GetLastError();
    CloseHandle(file);

    if (succeeded) {
        succeeded = MoveFileExW(temporary_path.c_str(), path.c_str(),
                                MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != FALSE;
        result = succeeded ? ERROR_SUCCESS : GetLastError();
    }
    if (!succeeded) {
        DeleteFileW(temporary_path.c_str());
    }
    if (error_code) {
        *error_code = result;
    }
    return succeeded;
}

// Before 1.5.16 the package turned on the fuzzy pairs en=eng and in=ing; now none are on. Someone
// who used an earlier version (settings or learned words in the user folder) and never chose
// the pairs keeps the old ones: they are written into the user's settings once. For a new user
// "none" is written, so the files typing makes do not pass for an earlier version's at the next
// start; so are the keys for punctuation and full/half width, which a file without them has from
// before 1.9.5 (Config::load_user). False: the settings have the pairs already.
bool settle_first_settings(const std::wstring& user_path, nlohmann::json* user_config) {
    if (user_config->contains("engine") && (*user_config)["engine"].is_object() &&
        (*user_config)["engine"].contains("fuzzy_groups")) {
        return false;
    }
    const std::wstring folder = user_path.substr(0, user_path.find_last_of(L"\\/") + 1);
    bool earlier_user = false;
    for (const wchar_t* name : {L"default.json", L"learning_pinyin.tsv", L"user_pinyin.tsv",
                                L"learning_english.json", L"input_state.json"}) {
        earlier_user = earlier_user ||
                       GetFileAttributesW((folder + name).c_str()) != INVALID_FILE_ATTRIBUTES;
    }
    if (!(*user_config)["engine"].is_object()) {
        (*user_config)["engine"] = nlohmann::json::object();
    }
    (*user_config)["engine"]["fuzzy_groups"] =
        earlier_user ? nlohmann::json::array({"en_eng", "in_ing"}) : nlohmann::json::array();
    if (!earlier_user) {
        (*user_config)["shortcuts"] = {{"punct_toggle", "disabled"}, {"shape_toggle", "disabled"}};
    }
    return true;
}

#else  // !_WIN32

// The user's settings file is read and replaced through the platform layer (UTF-8 paths):
// write_file_atomically flushes to the disk (F_FULLFSYNC) and renames over the old file, so a
// reader sees the old or the new settings, never a part. The flush takes tens of milliseconds:
// ConfigStore is only used on the configuration writer thread (and once at start), never on the
// key path.
bool read_file(const std::string& path, std::string* contents, unsigned long* error_code) {
    int error = 0;
    const bool succeeded = zhiyi::platform::read_file(
        path, static_cast<std::uint64_t>(cxxime::CONTROL_MAX_PAYLOAD), contents, &error);
    if (error_code) {
        *error_code = succeeded ? ERROR_SUCCESS : static_cast<unsigned long>(error);
    }
    return succeeded;
}

bool atomic_write_file(const std::string& path, const std::string& contents,
                       unsigned long* error_code) {
    int error = 0;
    const bool succeeded = zhiyi::platform::write_file_atomically(path, contents, &error);
    if (error_code) {
        *error_code = succeeded ? ERROR_SUCCESS : static_cast<unsigned long>(error);
    }
    return succeeded;
}

// Windows refuses a path that is not valid UTF-8 (the path would not convert); so does this.
bool valid_utf8_path(const std::string& path) {
    std::u16string converted;
    return !path.empty() && zhiyi::platform::utf8_to_utf16_strict(path, &converted);
}

// The new user's half of the Windows version's settle_first_settings: at the first start of a new
// installation (none of these files in the user folder) the file is written with no keys for punctuation and
// full/half width, which a file without them has from before 1.9.5 (Config::load_user). A user who has any of
// the files keeps the keys he had. False: nothing to write.
//
// The other half, the fuzzy pairs of before 1.5.16, is not ported. It treats the settings file itself
// as proof of an earlier version, so a user of a new installation whose settings were saved once
// without a fuzzy_groups entry would get en=eng and in=ing switched on at the next start (since 1.9.3
// Windows writes "none" for a new user at the first start, but Mac installations made before have no
// such entry). A Mac installation has no versions before 1.5.16 to carry over, and settings without
// the entry have no pairs on here.
bool settle_first_settings(const std::string& user_path, nlohmann::json* user_config) {
    const std::string folder = user_path.substr(0, user_path.find_last_of('/') + 1);
    zhiyi::platform::FileInfo info;
    if (zhiyi::platform::get_file_info(user_path, &info, nullptr)) return false;
    for (const char* name : {"default.json", "learning_pinyin.tsv", "user_pinyin.tsv", "learning_english.json",
                             "input_state.json"}) {
        if (zhiyi::platform::get_file_info(folder + name, &info, nullptr)) return false;
    }
    (*user_config)["shortcuts"] = {{"punct_toggle", "disabled"}, {"shape_toggle", "disabled"}};
    return true;
}

// The Windows settings editor writes the whole configuration, so a settings file there always has
// schema.version, a "learning" section and a "context" section. The engine reads a file without
// them as one written by an older version (Config::load_user_json, apply_config_json):
//  - without "learning" it drops the user's style.layout (the candidate window stays vertical);
//  - without "context" it migrates the numbers of the model roles from the old keys, and a role
//    served by a plugin gets 32 characters, not the 128 / 256 the Models page offers;
//  - without schema.version every migration for files older than 1.1 ... 1.4 runs again at
//    every load.
// The Mac settings program writes only what the user changed, and never a version.
// ConfigStore::engine_user_json adds what is missing, as Windows would have written it, to the
// copy the engine reads, and to a backup's settings (user_backup_service.cc: Windows reads them);
// the file keeps only what the user changed.
bool object_member(const nlohmann::json& j, const char* section) {
    return j.contains(section) && j[section].is_object();
}

bool has_member(const nlohmann::json& j, const char* section, const char* key) {
    return object_member(j, section) && j[section].contains(key);
}
#endif  // _WIN32

} // namespace

std::vector<std::string> take_out_missing_plugins(cxxime::Config* config) {
    cxxime::Config::PluginsConfig& plugins = config->plugins;
    const bool plugin_translated = cxxime::translate_plugin_chosen(*config);
    std::vector<std::string> missing;
    for (std::string* id : {&plugins.rank, &plugins.compose, &plugins.next, &plugins.translate,
                            &plugins.translate_paused, &plugins.voice, &plugins.voice_paused, &plugins.convert,
                            &plugins.correct, &plugins.remember, &plugins.advanced_rank, &plugins.advanced_next}) {
        if (!cxxime::valid_plugin_id_syntax(*id)) continue;
#ifdef _WIN32
        const DWORD attributes = GetFileAttributesW(utf8_to_wide(cxxime::user_data_path("plugins") + "\\" + *id).c_str());
        if (attributes != INVALID_FILE_ATTRIBUTES && (attributes & FILE_ATTRIBUTE_DIRECTORY) != 0) continue;
#else
        zhiyi::platform::FileInfo folder;
        if (zhiyi::platform::get_file_info(cxxime::user_data_path("plugins") + "/" + *id, &folder, nullptr) &&
            folder.is_directory) {
            continue;
        }
#endif
        if (std::find(missing.begin(), missing.end(), *id) == missing.end()) missing.push_back(*id);
        id->clear();
    }
    // Settings switches the built-in translator off when a plugin is chosen, and it may never have had a device.
    if (plugin_translated && plugins.translate.empty()) {
        config->mt_enable = true;
        if (config->mt_device.empty()) config->mt_device = cxxime::mt::kCpuDevice;
    }
    return missing;
}

bool ConfigStore::initialize(const std::string& base_config_path,
                             const std::string& user_config_path, const std::string& themes_path,
                             std::shared_ptr<const cxxime::Config>* config,
                             unsigned long* error_code, ConfigStoreFailure* failure) {
    set_failure(failure, ConfigStoreFailure::kNone);
    if (!config || base_config_path.empty() || user_config_path.empty() || themes_path.empty()) {
        if (error_code) {
            *error_code = ERROR_INVALID_PARAMETER;
        }
        return false;
    }

#ifdef _WIN32
    std::wstring user_path = utf8_to_wide(user_config_path);
    if (user_path.empty()) {
        set_failure(failure, ConfigStoreFailure::kUserConfig);
        if (error_code) {
            *error_code = ERROR_NO_UNICODE_TRANSLATION;
        }
        return false;
    }

    std::string user_json = "{}";
    DWORD attributes = GetFileAttributesW(user_path.c_str());
    if (attributes != INVALID_FILE_ATTRIBUTES) {
        if ((attributes & FILE_ATTRIBUTE_DIRECTORY) != 0 ||
            !read_file(user_path, &user_json, error_code)) {
            set_failure(failure, ConfigStoreFailure::kUserConfig);
            return false;
        }
    } else {
        unsigned long attributes_error = GetLastError();
        if (attributes_error != ERROR_FILE_NOT_FOUND && attributes_error != ERROR_PATH_NOT_FOUND) {
            if (error_code) {
                *error_code = attributes_error;
            }
            set_failure(failure, ConfigStoreFailure::kUserConfig);
            return false;
        }
    }
#else
    if (!valid_utf8_path(user_config_path)) {
        set_failure(failure, ConfigStoreFailure::kUserConfig);
        if (error_code) {
            *error_code = ERROR_NO_UNICODE_TRANSLATION;
        }
        return false;
    }

    std::string user_json = "{}";
    zhiyi::platform::FileInfo file_info;
    int info_error = 0;
    if (zhiyi::platform::get_file_info(user_config_path, &file_info, &info_error)) {
        if (file_info.is_directory ||
            !read_file(user_config_path, &user_json, error_code)) {
            if (file_info.is_directory && error_code) {
                *error_code = EISDIR;
            }
            set_failure(failure, ConfigStoreFailure::kUserConfig);
            return false;
        }
    } else if (info_error != ENOENT && info_error != ENOTDIR) {
        // No file (or no folder for it yet) means no user settings; anything else is a failure.
        if (error_code) {
            *error_code = static_cast<unsigned long>(info_error);
        }
        set_failure(failure, ConfigStoreFailure::kUserConfig);
        return false;
    }
#endif

    try {
        nlohmann::json parsed = nlohmann::json::parse(user_json);
        if (!parsed.is_object()) {
            set_failure(failure, ConfigStoreFailure::kUserConfig);
            if (error_code) {
                *error_code = ERROR_INVALID_DATA;
            }
            return false;
        }
#ifdef _WIN32
        const bool settled = settle_first_settings(user_path, &parsed);
#else
        const bool settled = settle_first_settings(user_config_path, &parsed);
        const std::string& user_path = user_config_path;
#endif
        user_json = parsed.dump(4);
        unsigned long write_error = ERROR_SUCCESS;
        if (settled && !atomic_write_file(user_path, user_json + "\n", &write_error)) {
            cxxime::log_problem("config", "cannot write " + user_config_path + ": " +
                                              cxxime::windows_error_text(write_error));
        }
    } catch (const nlohmann::json::exception&) {
        set_failure(failure, ConfigStoreFailure::kUserConfig);
        if (error_code) {
            *error_code = ERROR_INVALID_DATA;
        }
        return false;
    }

    base_config_path_ = base_config_path;
    user_config_path_ = user_config_path;
    themes_path_ = themes_path;
    if (!build_effective_config(user_json, config, error_code, failure)) {
        return false;
    }
    user_config_json_ = std::move(user_json);
    if (error_code) {
        *error_code = ERROR_SUCCESS;
    }
    return true;
}

void ConfigStore::read_hand_edits() {
    std::string contents;
#ifdef _WIN32
    if (!read_file(utf8_to_wide(user_config_path_), &contents, nullptr)) return;
#else
    if (!read_file(user_config_path_, &contents, nullptr)) return;
#endif
    try {
        const nlohmann::json on_disk = nlohmann::json::parse(contents);
        if (on_disk == nlohmann::json::parse(user_config_json_)) return;
        std::string edited = on_disk.dump(4);
        std::shared_ptr<const cxxime::Config> config;
        if (on_disk.is_object() && build_effective_config(edited, &config, nullptr)) {
            user_config_json_ = std::move(edited);
            return;
        }
    } catch (const nlohmann::json::exception&) {
    }
    cxxime::log_problem("config", "the changes made by hand in " + user_config_path_ + " cannot be read as settings");
}

bool ConfigStore::prepare_update(const std::vector<ConfigMutation>& mutations,
                                PreparedConfigUpdate* update, unsigned long* error_code) {
    if (!update || mutations.empty()) {
        if (error_code) {
            *error_code = ERROR_INVALID_PARAMETER;
        }
        return false;
    }

    nlohmann::json user_config;
    try {
        user_config = nlohmann::json::parse(user_config_json_);
        for (const auto& mutation : mutations) {
            nlohmann::json payload = nlohmann::json::parse(mutation.payload);
            if (mutation.kind == cxxime::UserConfigMutationKind::kReplace) {
                user_config = std::move(payload);
            } else {
                user_config.merge_patch(payload);
            }
            if (!user_config.is_object()) {
                cxxime::log_problem("config", "the new settings are not a JSON object");
                if (error_code) {
                    *error_code = ERROR_INVALID_DATA;
                }
                return false;
            }
        }
    } catch (const nlohmann::json::exception& e) {
#ifdef _WIN32
        const std::string detail = e.what();
#else
        // Only "[json.exception.<kind>.<number>]": the text after it can quote the input ("last
        // read: '...'"), which may be a quick phrase or custom punctuation. The settings program
        // reads this tag out of problems.log (mac/settings, DiagnosticsFilters).
        const std::string what = e.what();
        const std::string detail = what.substr(0, what.find(']') + 1);
#endif
        cxxime::log_problem("config", std::string("the new settings are not valid JSON: ") + detail);
        if (error_code) {
            *error_code = ERROR_INVALID_DATA;
        }
        return false;
    }

    std::string serialized = user_config.dump(4);
    PreparedConfigUpdate prepared;
    ConfigStoreFailure failure = ConfigStoreFailure::kNone;
    if (!build_effective_config(serialized, &prepared.config, error_code, &failure)) {
        cxxime::log_problem("config",
                            failure == ConfigStoreFailure::kBaseConfig
                                ? "cannot read the package settings " + base_config_path_
                            : failure == ConfigStoreFailure::kThemes
                                ? "cannot read the themes " + themes_path_
                                : std::string("the new settings were not accepted"));
        return false;
    }

    prepared.user_config_json = std::move(serialized);
    *update = std::move(prepared);
    if (error_code) {
        *error_code = ERROR_SUCCESS;
    }
    return true;
}

bool ConfigStore::commit_update(const PreparedConfigUpdate& update, unsigned long* error_code) {
    if (!update.config || update.user_config_json.empty()) {
        if (error_code) {
            *error_code = ERROR_INVALID_PARAMETER;
        }
        return false;
    }

    if (update.user_config_json != user_config_json_) {
#ifdef _WIN32
        std::wstring user_path = utf8_to_wide(user_config_path_);
        if (user_path.empty()) {
            cxxime::log_problem("config", "the settings file path is not valid UTF-8");
            if (error_code) {
                *error_code = ERROR_NO_UNICODE_TRANSLATION;
            }
            return false;
        }
#else
        if (!valid_utf8_path(user_config_path_)) {
            cxxime::log_problem("config", "the settings file path is not valid UTF-8");
            if (error_code) {
                *error_code = ERROR_NO_UNICODE_TRANSLATION;
            }
            return false;
        }
        const std::string& user_path = user_config_path_;
#endif
        unsigned long write_error = ERROR_SUCCESS;
        if (!atomic_write_file(user_path, update.user_config_json + "\n", &write_error)) {
            cxxime::log_problem("config", "cannot write " + user_config_path_ + ": " +
                                              cxxime::windows_error_text(write_error));
            if (error_code) {
                *error_code = write_error;
            }
            return false;
        }
        user_config_json_ = update.user_config_json;
    }

    if (error_code) {
        *error_code = ERROR_SUCCESS;
    }
    return true;
}

#ifndef _WIN32
std::string ConfigStore::engine_user_json(const cxxime::Config& package,
                                          const std::string& user_config_json) {
    try {
        nlohmann::json user = nlohmann::json::parse(user_config_json);
        if (!user.is_object()) return user_config_json;
        const bool has_version = object_member(user, "schema") && user["schema"].contains("version") &&
                                 user["schema"]["version"].is_string();
        // A file with a version and no "learning" is one Windows wrote before that section
        // existed: it is read as Windows reads it (the layout dropped).
        const bool learning_given = has_version || object_member(user, "learning");
        // A context given through the old keys (an older Windows file, or a backup of one) is
        // migrated from them, as Windows reads that file.
        const bool context_given = object_member(user, "context") ||
                                   has_member(user, "plugins", "context_chars") ||
                                   has_member(user, "laya", "context_chars") ||
                                   has_member(user, "learning", "translator_context_chars");
        if (has_version && learning_given && context_given) return user_config_json;

        const nlohmann::json whole = nlohmann::json::parse(package.to_user_json());
        if (!has_version) {
            if (!object_member(user, "schema")) user["schema"] = nlohmann::json::object();
            user["schema"]["version"] = whole.at("schema").at("version");
        }
        if (!learning_given) user["learning"] = nlohmann::json::object();
        if (!context_given) user["context"] = whole.at("context");
        return user.dump();
    } catch (const nlohmann::json::exception&) {
        return user_config_json;  // load_user_json reports what it cannot read
    }
}
#endif

bool ConfigStore::build_effective_config(const std::string& user_config_json,
                                         std::shared_ptr<const cxxime::Config>* config,
                                         unsigned long* error_code,
                                         ConfigStoreFailure* failure) const {
    auto candidate = std::make_shared<cxxime::Config>();
    if (!candidate->load(base_config_path_)) {
        set_failure(failure, ConfigStoreFailure::kBaseConfig);
        if (error_code) {
            *error_code = ERROR_INVALID_DATA;
        }
        return false;
    }
#ifdef _WIN32
    if (!candidate->load_user_json(user_config_json)) {
#else
    // Read as Windows would have written it (engine_user_json); the candidate holds the package's
    // settings here.
    if (!candidate->load_user_json(engine_user_json(*candidate, user_config_json))) {
#endif
        set_failure(failure, ConfigStoreFailure::kUserConfig);
        if (error_code) {
            *error_code = ERROR_INVALID_DATA;
        }
        return false;
    }
    if (!candidate->load_themes(themes_path_)) {
        set_failure(failure, ConfigStoreFailure::kThemes);
        if (error_code) {
            *error_code = ERROR_INVALID_DATA;
        }
        return false;
    }
    // The user's file keeps the choice: the plugin serves again once it is imported and confirmed.
    take_out_missing_plugins(candidate.get());
    // Resolve collisions before filtering unavailable actions, including an older 改错 binding.
    // Leave the original setting in the user file for the conflict warning and future reactivation.
    candidate->mixed_shortcut = cxxime::usable_mixed_shortcut(*candidate);
    // The text services take this key from the program in front: not while 改错 cannot work. Settings has the
    // configuration built again when a model comes or goes.
    if (!cxxime::uni::correct_ready(*candidate)) candidate->correct_shortcut = {};
    skin_loader_.apply(candidate.get());  // never fails a save
    set_failure(failure, ConfigStoreFailure::kNone);
    *config = std::move(candidate);
    return true;
}
