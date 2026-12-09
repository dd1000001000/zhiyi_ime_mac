// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What a refused settings change leaves in problems.log: ConfigStore over files in a folder of its
// own, with changes that are not valid JSON. nlohmann's text of such an error quotes what it read
// last, which may be a quick phrase or custom punctuation; on macOS only the error's tag is logged.
// No dictionaries.

#include <cerrno>
#include <cstdio>
#include <string>
#include <vector>

#include <cxxime/data_path.h>

#include "config_store.h"
#include "test_support.h"

namespace {

const char* const kWords = "SECRETPHRASE";
const char* const kChinese = "秘密词语";
const char* const kDigits = "13800138000";

std::string read(const std::string& path) {
    std::string text;
    FILE* f = std::fopen(path.c_str(), "rb");
    if (!f) return text;
    char buffer[4096];
    for (std::size_t n; (n = std::fread(buffer, 1, sizeof(buffer), f)) > 0;) text.append(buffer, n);
    std::fclose(f);
    return text;
}

bool ends_with(const std::string& text, const std::string& end) {
    return text.size() >= end.size() && text.compare(text.size() - end.size(), end.size(), end) == 0;
}

struct Case {
    std::string payload;
    const char* tag;
};

}  // namespace

int main() {
    const std::string temp = test_support::make_temp_dir("zhiyi-problem-log");
    const std::string user = temp + "/";
    cxxime::set_user_data_dir(user);  // the logs go to <temp>/logs/
    const std::string log = user + "logs/problems.log";

    ConfigStore store;
    std::shared_ptr<const cxxime::Config> config;
    unsigned long error = 0;
    CHECK(store.initialize(ZHIYI_DEFAULT_JSON, user + "default.json", ZHIYI_THEMES_JSON, &config, &error));
    const std::string before = store.user_config_json();

    const std::string words = kWords, chinese = kChinese, digits = kDigits;
    const std::vector<Case> cases = {
        // A string that does not end.
        {"{\"a\":\"" + words, "[json.exception.parse_error.101]"},
        {"{\"a\":\"" + chinese, "[json.exception.parse_error.101]"},
        // A string where a comma belongs.
        {"{\"a\":1 \"" + words + "\":2}", "[json.exception.parse_error.101]"},
        // Bytes that are not UTF-8.
        {"{\"a\":\"" + chinese + "\xff\"}", "[json.exception.parse_error.101]"},
        // A number too large for the library.
        {"{\"a\":" + digits + "e999}", "[json.exception.out_of_range.406]"},
    };

    std::size_t lines = 0;
    for (const auto kind : {cxxime::UserConfigMutationKind::kMergePatch, cxxime::UserConfigMutationKind::kReplace}) {
        for (const Case& c : cases) {
            PreparedConfigUpdate update;
            error = 0;
            CHECK(!store.prepare_update({{kind, c.payload}}, &update, &error));
            CHECK(error == EILSEQ);
            CHECK(!update.config);

            const std::string text = read(log);
            ++lines;
            std::size_t count = 0;
            for (const char ch : text) count += ch == '\n';
            CHECK(count == lines);
            // The line ends at the tag: nothing of the library's text follows it.
            CHECK(ends_with(text, std::string(" [config] the new settings are not valid JSON: ") + c.tag + "\n"));
        }
    }

    const std::string text = read(log);
    CHECK(text.find(words) == std::string::npos);
    CHECK(text.find(chinese) == std::string::npos);
    CHECK(text.find(digits) == std::string::npos);
    CHECK(text.find("last read") == std::string::npos);
    CHECK(store.user_config_json() == before);

    if (test_support::failures().load()) std::printf("--- problems.log ---\n%s", text.c_str());
    test_support::remove_tree(temp);
    const int failures = test_support::failures().load();
    std::printf("problem_log_test: %d failure(s)\n", failures);
    return failures ? 1 : 0;
}
