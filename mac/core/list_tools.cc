// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include "list_tools.h"

#include <dirent.h>
#include <signal.h>
#include <stdlib.h>
#include <strings.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <cerrno>
#include <ctime>
#include <map>
#include <utility>
#include <vector>

#include <json.hpp>

#include <cxxime/control_protocol.h>
#include <cxxime/custom_phrases.h>
#include <cxxime/mixed_word_list.h>
#include <cxxime/ordinary_candidate.h>
#include <cxxime/phrase_template.h>
#include <cxxime/word_followers.h>
#include <cxxime/word_list.h>
#include <cxxime/word_list_control.h>
#include <zhiyi/file.h>

namespace zhiyi {
namespace mac {
namespace {

using Json = nlohmann::json;
using cxxime::MixedWordRow;
using cxxime::WordListControlRequest;
using cxxime::WordListOperation;

constexpr std::size_t kRowsPerPage = 80;
constexpr std::size_t kMaxRowText = 1024;
// The rows of an answer; the rest of CONTROL_MAX_PAYLOAD is for what stands around them.
constexpr std::size_t kMaxRowsBytes = 48 * 1024;
constexpr std::size_t kMaxShownText = 4 * 1024;  // of a template's text, when the whole does not fit
constexpr char kStagingPrefix[] = "zhiyi-words-";

std::string dump(const Json& value) {
    return value.dump(-1, ' ', false, Json::error_handler_t::replace);
}

std::string refuse(const std::string& key) { return dump({{"ok", false}, {"error", key}}); }

std::string cut(const std::string& text, std::size_t limit) {
    std::size_t n = (std::min)(text.size(), limit);
    while (n && n < text.size() && (static_cast<unsigned char>(text[n]) & 0xC0) == 0x80) --n;
    return n == text.size() ? text : text.substr(0, n) + "…";
}

std::string file_name_of(const std::string& path) {
    const auto slash = path.rfind('/');
    return slash == std::string::npos ? path : path.substr(slash + 1);
}

bool plain_name(const std::string& name) {
    return !name.empty() && name != "." && name != ".." && name.size() <= 255 &&
           name.find('/') == std::string::npos && name.find('\0') == std::string::npos;
}

// The three kinds that may be mixed; the others have their own readers.
bool text_list(const std::string& name) {
    const auto dot = name.rfind('.');
    if (dot == std::string::npos) return false;
    const std::string extension = name.substr(dot);
    return strcasecmp(extension.c_str(), ".txt") == 0 || strcasecmp(extension.c_str(), ".tsv") == 0 ||
           strcasecmp(extension.c_str(), ".csv") == 0;
}

// The word a row is about (web_api_lists.cc mixed_key).
std::string row_word(const MixedWordRow& row) {
    if (row.kind == "emoji") return cxxime::emoji_candidate_word(row.text);
    if (row.kind == "follower" || row.kind == "choose" || row.kind == "self") return row.text.substr(0, row.text.find('\t'));
    return {};
}

std::tm local_now() {
    const std::time_t now = std::time(nullptr);
    std::tm local{};
    localtime_r(&now, &local);
    return local;
}

std::string temporary_folder() {
    char path[1024];
    const std::size_t size = confstr(_CS_DARWIN_USER_TEMP_DIR, path, sizeof(path));
    std::string folder = size > 0 && size <= sizeof(path) ? path : "/tmp/";
    if (folder.back() != '/') folder += '/';
    return folder;
}

// Two files at most in a folder of its own (0700), gone with this object.
class StagedParts {
public:
    explicit StagedParts(const std::string& root) {
        std::string name = root + kStagingPrefix + std::to_string(getpid()) + "-XXXXXX";
        if (mkdtemp(name.data())) folder_ = name;
    }
    ~StagedParts() {
        for (const auto& path : files_) ::unlink(path.c_str());
        if (!folder_.empty()) ::rmdir(folder_.c_str());
    }
    StagedParts(const StagedParts&) = delete;
    StagedParts& operator=(const StagedParts&) = delete;

    // The path; "": it cannot be written.
    std::string add(const std::string& name, const std::string& contents) {
        if (folder_.empty()) return {};
        const std::string path = folder_ + "/" + name;
        files_.push_back(path);
        return platform::write_file_atomically(path, contents) ? path : std::string();
    }

private:
    std::string folder_;
    std::vector<std::string> files_;
};

// What a process that ended in the middle left: folders of this user whose process is gone.
void remove_left_folders(const std::string& root) {
    DIR* folder = opendir(root.c_str());
    if (!folder) return;
    std::vector<std::string> found;
    while (const dirent* entry = readdir(folder)) {
        const std::string name = entry->d_name;
        if (name.rfind(kStagingPrefix, 0) == 0) found.push_back(name);
    }
    closedir(folder);
    for (const auto& name : found) {
        const long process = strtol(name.c_str() + sizeof(kStagingPrefix) - 1, nullptr, 10);
        if (process <= 0 || kill(static_cast<pid_t>(process), 0) == 0 || errno != ESRCH) continue;
        const std::string path = root + name;
        struct stat info = {};
        if (lstat(path.c_str(), &info) != 0 || !S_ISDIR(info.st_mode) || info.st_uid != geteuid()) continue;
        if (DIR* inside = opendir(path.c_str())) {
            while (const dirent* entry = readdir(inside)) {
                const std::string file = entry->d_name;
                if (file != "." && file != "..") ::unlink((path + "/" + file).c_str());
            }
            closedir(inside);
        }
        ::rmdir(path.c_str());
    }
}

} // namespace

struct ListTools::File {
    std::string name, replace_id, revision;
    std::vector<MixedWordRow> rows;
    std::map<std::size_t, int> inherited;  // line -> the place in the replaced list
    std::vector<std::size_t> pending;      // of rows: those the user must decide on
    std::size_t ambiguous = 0, inherited_self = 0;
    bool automatic = false;

    void index_rows() {
        for (std::size_t i = 0; i < rows.size(); ++i) {
            const auto& row = rows[i];
            if (row.kind == "choose" || row.kind == "self") {
                pending.push_back(i);
                if (row.kind == "choose") ++ambiguous;
            } else if (row.kind != "invalid" && !row.heading) {
                automatic = true;
            }
        }
    }

    // {"rows", "next"} into `answer`.
    void page(std::size_t offset, Json* answer) const {
        Json out = Json::array();
        std::size_t bytes = 0, i = offset;
        for (; i < pending.size() && i - offset < kRowsPerPage; ++i) {
            const auto& row = rows[pending[i]];
            Json item = {{"line", row.line}, {"kind", row.kind}, {"text", cut(row.text, kMaxRowText)}};
            if (row.kind == "self") {
                item["word"] = cut(row_word(row), kMaxRowText);
                const auto prior = inherited.find(row.line);
                item["inherited"] = prior == inherited.end() ? 0 : prior->second;
            }
            const std::size_t size = dump(item).size() + 1;
            if (!out.empty() && bytes + size > kMaxRowsBytes) break;
            bytes += size;
            out.push_back(std::move(item));
        }
        (*answer)["rows"] = std::move(out);
        (*answer)["next"] = i;
    }
};

struct ListTools::Plan {
    std::string name, ordinary;
    cxxime::WordFollowerTable followers;
    std::size_t skipped = 0;
    std::string replace_id, revision, fingerprint;
};

struct ListTools::Answers {
    // kPreview or kImport of both parts in one request. "": `*result` is WordListService's answer.
    static std::string ask(const ListTools& tools, const Plan& plan, bool import, Json* result) {
        WordListControlRequest request;
        request.operation = import ? WordListOperation::kImport : WordListOperation::kPreview;
        request.name = plan.name;
        request.id = plan.replace_id;
        request.positions_resolved = !plan.replace_id.empty();
        request.revision = plan.revision;
        request.fingerprint = plan.fingerprint;
        StagedParts parts(tools.staging_root_);
        if (!plan.ordinary.empty()) {
            request.path = parts.add(plan.name, plan.ordinary);
            if (request.path.empty()) return "wordlists.mixed_storage";
        }
        if (plan.followers.word_count()) {
            const std::string bytes = cxxime::serialize_word_followers(plan.followers);
            // Not a name the list itself can have: its extension is not a word list's.
            if (bytes.size() <= cxxime::kMaxWordFollowerFileBytes) request.followers_path = parts.add("groups.zyf", bytes);
            if (request.followers_path.empty()) return "wordlists.mixed_storage";
        }
        std::string payload, response;
        if (!cxxime::encode_word_list_request(request, &payload)) return "bad_request";
        if (!tools.word_lists_(payload, &response)) return "wordlists.error_storage";
        *result = Json::parse(response, nullptr, false);
        return result->is_object() ? std::string() : "wordlists.error_storage";
    }

    static std::string with_result(Json answer, Json result) {
        const bool ok = result.value("succeeded", false);
        answer["ok"] = ok;
        answer["result"] = std::move(result);
        std::string text = dump(answer);
        if (text.size() > cxxime::CONTROL_MAX_PAYLOAD) {
            answer["result"].erase("lists");
            text = dump(answer);
        }
        return text;
    }

    // Replacing a list keeps its places, also of words that are not shown for a decision.
    static bool inherit_positions(const ListTools& tools, File* file) {
        if (file->replace_id.empty() || std::none_of(file->rows.begin(), file->rows.end(), [](const auto& row) {
                return row.kind == "self" || row.kind == "follower" || row.kind == "emoji" || row.kind == "choose";
            })) {
            return true;
        }
        WordListControlRequest request;
        request.operation = WordListOperation::kQueryFollowers;
        request.id = file->replace_id;
        request.position_only = true;
        request.limit = cxxime::kMaxMyWordsPage;
        std::map<std::string, int> stored;
        for (;;) {
            std::string payload, response;
            cxxime::WordListControlResult result;
            if (!cxxime::encode_word_list_request(request, &payload) || !tools.word_lists_(payload, &response) ||
                !cxxime::decode_word_list_result(response, &result) || !result.succeeded) {
                return false;
            }
            file->revision = request.revision = result.revision;
            for (const auto& item : result.followers) stored.emplace(item.text, item.position);
            request.offset += result.followers.size();
            if (request.offset >= result.total) break;
            if (result.followers.empty() || request.offset > cxxime::kMaxWordFollowers) return false;
        }
        for (const auto& row : file->rows) {
            const auto prior = stored.find(row_word(row));
            if (prior == stored.end() || !prior->second) continue;
            file->inherited.emplace(row.line, prior->second);
            if (row.kind == "self") ++file->inherited_self;
        }
        return true;
    }

    // The two parts by the user's choices (web_api_lists.cc preview_mixed). "" or why not.
    static std::string divide(const File& file, const Json& choices, const std::string& fallback,
                              const Json& positions, Plan* plan) {
        plan->name = file.name;
        plan->replace_id = file.replace_id;
        plan->revision = file.revision;
        std::string followers;
        std::map<std::string, int> slots, defaults;
        bool ordinary_words = false;
        for (const auto& row : file.rows) {
            const auto line = std::to_string(row.line);
            const std::string kind = row.kind == "choose" ? choices.value(line, fallback) : row.kind;
            if (kind == "word") {
                plan->ordinary += row.text + '\n';
                ordinary_words |= !row.heading;
                continue;
            }
            if (kind != "follower" && kind != "emoji" && kind != "self") {
                ++plan->skipped;
                continue;
            }
            const auto prior = file.inherited.find(row.line);
            if (kind != "self") {
                followers += row.text + '\n';
                if (prior != file.inherited.end()) defaults.try_emplace(row_word(row), prior->second);
                continue;
            }
            // A line of a word and itself (开心<Tab>开心) gives the word a place; 0 skips it.
            const auto word = row_word(row);
            if (positions.contains(line)) {
                const int position = positions[line].get<int>();
                if (!position) {
                    ++plan->skipped;
                    continue;
                }
                const auto [where, inserted] = slots.emplace(word, position);
                if (!inserted && where->second != position) return "wordlists.position_conflict";
            } else if (prior != file.inherited.end()) {
                defaults.try_emplace(word, prior->second);
            } else {
                ++plan->skipped;
            }
        }
        if (!ordinary_words) plan->ordinary.clear();
        if (!followers.empty()) {
            cxxime::WordFollowerReport report;
            if (!cxxime::parse_word_followers(followers, &plan->followers, &report) || report.bad_rows ||
                report.over_limit || report.too_long) {
                return report.over_limit ? "wordlists.mixed_limit" : "followers.invalid";
            }
            plan->skipped += report.duplicates;
        }
        slots.merge(defaults);
        for (const auto& [word, position] : slots) {
            if (position && !plan->followers.set_position(word, position)) return "followers.invalid";
        }
        return plan->followers.word_count() || !plan->ordinary.empty() ? std::string() : "wordlists.mixed_empty";
    }

    static std::string phrase_template(const Json& request) {
        const auto outputs_json = request.find("outputs");
        if (outputs_json == request.end() || !outputs_json->is_array() || outputs_json->empty() ||
            outputs_json->size() > cxxime::kMaxPhraseTemplateOutputs) {
            return refuse("bad_request");
        }
        std::vector<std::string> outputs;
        for (const auto& item : *outputs_json) outputs.push_back(item.get<std::string>());
        std::tm day = local_now();
        if (!cxxime::phrase_preview_day(request.value("date", std::string()), day)) return refuse("bad_request");
        cxxime::PhraseTemplateError error;
        const auto program = cxxime::compile_phrase_template(request.value("text", std::string()), outputs, &error);
        std::vector<std::string> texts;
        if (program) texts = cxxime::evaluate_phrase_template(program, day, &error);
        Json answer = {{"ok", true}, {"texts", texts}};
        if (!error.key.empty()) {
            answer["error"] = {{"key", error.key}, {"output", error.output}, {"line", error.line}, {"column", error.column}};
        }
        std::string text = dump(answer);
        if (text.size() > cxxime::CONTROL_MAX_PAYLOAD) {
            for (auto& shown : texts) shown = cut(shown, kMaxShownText);
            answer["texts"] = texts;
            answer["cut"] = true;
            text = dump(answer);
        }
        return text;
    }

    static std::string expand(const Json& request) {
        const std::tm now = local_now();
        Json texts = Json::array();
        for (const auto& typed : request.value("texts", Json::array())) {
            std::string phrase;  // lists_view_model.cc phrase_text
            for (char c : typed.get<std::string>()) {
                if (c != '\r') phrase += c;
            }
            while (!phrase.empty() && (phrase.back() == '\n' || phrase.back() == ' ')) phrase.pop_back();
            bool filled = false;
            const std::string text = cxxime::expand_custom_phrase(phrase, now, &filled);
            texts.push_back(filled ? Json(text) : Json());
        }
        return dump({{"ok", true}, {"texts", texts}});
    }
};

ListTools::ListTools(WordLists word_lists, std::string staging_root)
    : word_lists_(std::move(word_lists)),
      staging_root_(staging_root.empty() ? temporary_folder() : std::move(staging_root)) {
    if (staging_root_.back() != '/') staging_root_ += '/';
    remove_left_folders(staging_root_);
}

ListTools::~ListTools() = default;

void ListTools::drop_idle(std::chrono::steady_clock::time_point now) {
    std::unique_lock<std::mutex> lock(mutex_, std::try_to_lock);
    if (!lock || (!file_ && !plan_) || now - used_ < kIdle) return;
    token_.clear();
    file_.reset();
    plan_.reset();
}

std::string ListTools::handle(const std::string& payload) try {
    const Json request = Json::parse(payload, nullptr, false);
    if (!request.is_object()) return refuse("bad_request");
    const std::string operation = request.value("operation", std::string());
    if (operation == "template") return Answers::phrase_template(request);
    if (operation == "expand") return Answers::expand(request);

    std::lock_guard<std::mutex> lock(mutex_);
    used_ = std::chrono::steady_clock::now();
    const auto forget = [this] {
        token_.clear();
        file_.reset();
        plan_.reset();
    };
    if (operation == "open") {
        forget();
        auto file = std::make_unique<File>();
        const std::string path = request.value("path", std::string());
        file->name = request.value("name", std::string());
        if (file->name.empty()) file->name = file_name_of(path);
        file->replace_id = request.value("replace_id", std::string());
        if (path.empty() || path[0] != '/' || path.find('\0') != std::string::npos || !plain_name(file->name) ||
            cxxime::is_my_word_list_id(file->replace_id)) {
            return refuse("bad_request");
        }
        if (!cxxime::word_list_extension_supported(file->name)) return refuse("wordlists.error_extension");
        std::string bytes;
        // An ordinary list, or a file that cannot be read: its own importer says what is wrong.
        if (!text_list(file->name) || !platform::read_file(path, cxxime::kMaxWordListBytes, &bytes) ||
            !cxxime::split_mixed_word_list(bytes, &file->rows)) {
            return dump({{"ok", true}, {"mixed", false}});
        }
        file->index_rows();
        if (!Answers::inherit_positions(*this, file.get())) return refuse("wordlists.stale");
        token_ = "m" + std::to_string(next_token_++);
        Json answer = {{"ok", true}, {"mixed", true}, {"token", token_}, {"total", file->pending.size()},
                       {"automatic", file->automatic}, {"ambiguous", file->ambiguous},
                       {"inherited", file->inherited_self}};
        file->page(0, &answer);
        file_ = std::move(file);
        return dump(answer);
    }
    const std::string token = request.value("token", std::string());
    const bool current = !token.empty() && token == token_;
    if (operation == "cancel") {
        if (current) forget();
        return dump({{"ok", true}});
    }
    if (operation == "rows") {
        if (!current || !file_) return refuse("bad_request");
        Json answer = {{"ok", true}};
        file_->page(request.value("offset", std::size_t{0}), &answer);
        return dump(answer);
    }
    if (operation == "preview") {
        if (!current || !file_) return refuse("bad_request");
        const Json choices = request.value("choices", Json::object());
        const Json positions = request.value("positions", Json::object());
        const Json fallback = request.value("default_choice", Json("word"));
        const auto choice = [](const Json& value) { return value == "word" || value == "follower" || value == "skip"; };
        if (!choices.is_object() || !positions.is_object() || !choice(fallback) ||
            !std::all_of(choices.begin(), choices.end(), choice) ||
            !std::all_of(positions.begin(), positions.end(), [](const Json& value) {
                return value.is_number_integer() && value >= 0 && value <= 10;
            })) {
            return refuse("bad_request");
        }
        auto plan = std::make_unique<Plan>();
        Json result;
        std::string error = Answers::divide(*file_, choices, fallback.get<std::string>(), positions, plan.get());
        if (error.empty()) error = Answers::ask(*this, *plan, false, &result);
        if (!error.empty()) return refuse(error);  // the choices can be changed: the file stays
        if (!result.value("succeeded", false)) return Answers::with_result(Json::object(), std::move(result));
        plan->revision = result.value("revision", std::string());
        plan->fingerprint = result.value("fingerprint", std::string());
        file_.reset();
        plan_ = std::move(plan);
        token_ = "m" + std::to_string(next_token_++);
        return Answers::with_result({{"token", token_}, {"skipped", plan_->skipped}}, std::move(result));
    }
    if (operation == "import") {
        if (!current || !plan_) return refuse("bad_request");
        const std::unique_ptr<Plan> plan = std::move(plan_);
        forget();
        Json result;
        const std::string error = Answers::ask(*this, *plan, true, &result);
        return error.empty() ? Answers::with_result(Json::object(), std::move(result)) : refuse(error);
    }
    return refuse("bad_request");
} catch (const Json::exception&) {  // a field of another type
    return refuse("bad_request");
}

} // namespace mac
} // namespace zhiyi
