// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// zhiyi-cli: types key sequences into the engine and prints what it did, one JSON line per input
// line, for comparing the engine between builds and platforms. The syntax of a case and the
// output fields are described in platform/README.md.
//
// It stands where the server stands for one input box: the part of the server that publishes the
// switch states (Chinese/English, punctuation, width, input style) around Engine::process_key is
// repeated here. Every case starts from an empty user data directory, with no query deadline and
// no context model, so the same input gives the same output on every machine. Nothing here
// installs custom phrases or word lists. The built-in rq / sj / xq phrases use the current time:
// keep them out of comparisons.
//
// With --session the same cases go through SessionManager and the dispatch code of mac/core
// instead (session_mode.cc), the way the macOS input method calls them.

#include <algorithm>
#include <cctype>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <istream>
#include <memory>
#include <optional>
#include <random>
#include <string>
#include <system_error>
#include <vector>

#ifdef _WIN32
#    ifndef NOMINMAX
#        define NOMINMAX
#    endif
#    include <fcntl.h>
#    include <io.h>
#    include <windows.h>
#else
#    include <zhiyi/vk_codes.h>
#endif

#include <json.hpp>

#include <cxxime/composition_presentation.h>
#include <cxxime/config.h>
#include <cxxime/data_path.h>
#include <cxxime/dict.h>
#include <cxxime/dictionary_manifest.h>
#include <cxxime/engine.h>
#include <cxxime/engine_runtime.h>
#include <cxxime/fuzzy_pinyin.h>
#include <cxxime/english_learning.h>
#include <cxxime/key_event.h>
#include <cxxime/output_composer.h>
#include <cxxime/pinyin_resource.h>
#include <cxxime/pinyin_scheme.h>
#include <cxxime/punctuation.h>
#include <cxxime/symbol_table.h>
#include <cxxime/typo_suppressions.h>

#include "cli_box.h"

namespace {

namespace fs = std::filesystem;
using zhiyi_cli::Json;

constexpr char kUsage[] =
#ifdef ZHIYI_CLI_SESSION
    "Usage: zhiyi-cli --data-dir DIR [--schema NAME] [--cases FILE] [--session]\n"
    "                 [--capabilities LIST]\n"
#else
    "Usage: zhiyi-cli --data-dir DIR [--schema NAME] [--cases FILE]\n"
#endif
    "  --data-dir DIR  runtime data: the generated dictionaries with dictionary_manifest.json,\n"
    "                  and default.json, punctuation.json, symbols.json, english.words.tsv,\n"
    "                  uv_chars.tsv\n"
    "  --schema NAME   full (default; initials reads as full), wubi, english, or a shuangpin scheme:\n"
    "                  microsoft, xiaohe, ziranma, sogou, abc, shoudao (also with _shuangpin)\n"
    "  --cases FILE    one key sequence per line (default: standard input)\n"
#ifdef ZHIYI_CLI_SESSION
    "  --session       type through SessionManager and the input method's dispatch code, not\n"
    "                  through the bare engine\n"
    "  --capabilities  with --session: what the client can do: macos (default), none, or a\n"
    "                  comma list of segmented-selection, segmented-preedit, candidate-refresh,\n"
    "                  next-words\n"
#endif
    ;

struct Options {
    std::string data_dir;
    std::string schema = "full";
    std::string cases;
    bool session = false;
    std::string capabilities = "macos";
    bool capabilities_given = false;
};

// ---------------------------------------------------------------------------------------------
// The schema, as settings of the configuration.

bool apply_schema(const std::string& schema, cxxime::Config* config, bool* chinese) {
    *chinese = true;
    config->input_mode = 0;
    config->pinyin_style = cxxime::PinyinStyle::kFull;
    if (schema == "full") return true;
    if (schema == "initials") return true;  // Windows 1.8.3 removed the style (#79): full pinyin
    if (schema == "wubi") {
        config->input_mode = 1;
        return true;
    }
    if (schema == "english") {
        *chinese = false;
        return true;
    }
    const std::string suffix = "_shuangpin";
    std::string id = schema;
    if (id.size() < suffix.size() ||
        id.compare(id.size() - suffix.size(), suffix.size(), suffix) != 0) {
        id += suffix;
    }
    const cxxime::PinyinSchemeDescriptor* scheme = cxxime::find_pinyin_scheme(id);
    if (!scheme || scheme->kind != cxxime::PinyinSchemeKind::kShuangpin) return false;
    config->pinyin_style = cxxime::PinyinStyle::kShuangpin;
    config->shuangpin_scheme = scheme->id;
    return true;
}

// ---------------------------------------------------------------------------------------------
// Resources that no case changes, and the dictionaries of one case.

struct SharedData {
    cxxime::Config config;
    bool chinese = true;
    std::string pinyin_dict, pinyin_idx, pinyin_topn, wubi_dict, wubi_idx;
    std::shared_ptr<const cxxime::PinyinResourceSet> pinyin_resources;
    std::shared_ptr<const cxxime::PinyinResourceSet> shuangpin_resources;
    std::shared_ptr<const cxxime::SymbolTable> symbols;
    std::shared_ptr<const cxxime::PunctMapping> punctuation;
};

bool load_shared_data(const Options& options, SharedData* shared, std::string* error) {
    if (!shared->config.load(cxxime::data_path("default.json"))) {
        *error = "cannot load " + cxxime::data_path("default.json");
        return false;
    }
    if (!apply_schema(options.schema, &shared->config, &shared->chinese)) {
        *error = "unknown schema: " + options.schema;
        return false;
    }
    // The context model is not part of what is compared: none of its three switches (issue #95).
    shared->config.laya.rank = false;
    shared->config.laya.compose = false;
    shared->config.laya.next_words = false;

    const cxxime::PinyinSchemeDescriptor& full =
        cxxime::resolve_pinyin_scheme(shared->config.pinyin_scheme);
    const cxxime::PinyinSchemeDescriptor& shuangpin =
        cxxime::resolve_shuangpin_scheme(shared->config.shuangpin_scheme);
    cxxime::DictionaryManifest manifest;
    const std::vector<std::string> roles = {
        "pinyin_dict", "pinyin_idx", full.manifest_role, shuangpin.manifest_role,
        "pinyin_topn", "wubi_dict",  "wubi_prefix_index"};
    if (!cxxime::load_dictionary_manifest(cxxime::dictionary_manifest_default_path(), manifest,
                                          error) ||
        !cxxime::validate_dictionary_manifest_files(manifest, roles, error)) {
        *error = "dictionary manifest: " + *error;
        return false;
    }
    const auto path = [&manifest](const char* role) {
        const cxxime::DictionaryManifestFile* file = manifest.find_role(role);
        return file ? file->absolute_path : std::string();
    };
    shared->pinyin_dict = path("pinyin_dict");
    shared->pinyin_idx = path("pinyin_idx");
    shared->pinyin_topn = path("pinyin_topn");
    shared->wubi_dict = path("wubi_dict");
    shared->wubi_idx = path("wubi_prefix_index");

    shared->pinyin_resources =
        cxxime::PinyinResourceSet::create(full.id, full.kind, path(full.manifest_role));
    shared->shuangpin_resources = cxxime::PinyinResourceSet::create(shuangpin.id, shuangpin.kind,
                                                                    path(shuangpin.manifest_role));
    if (!shared->pinyin_resources || !shared->shuangpin_resources) {
        *error = "cannot load the spelling tables";
        return false;
    }

    auto symbols = std::make_shared<cxxime::SymbolTable>();
    if (!symbols->load(cxxime::data_path("symbols.json"))) {
        *error = "cannot load " + cxxime::data_path("symbols.json");
        return false;
    }
    shared->symbols = std::move(symbols);
    const auto table = cxxime::load_punctuation_file(cxxime::data_path("punctuation.json"));
    if (!table) {
        *error = "cannot load " + cxxime::data_path("punctuation.json");
        return false;
    }
    shared->punctuation = std::make_shared<cxxime::PunctMapping>(
        cxxime::apply_punctuation_config(*table, shared->config.punctuation));
    // Missing files would otherwise only mean fewer candidates.
    for (const char* name : {"english.words.tsv", "uv_chars.tsv"}) {
        std::error_code ec;
        if (!fs::is_regular_file(fs::u8path(cxxime::data_path(name)), ec)) {
            *error = "missing " + cxxime::data_path(name);
            return false;
        }
    }
    return true;
}

bool open_runtime(const SharedData& shared,
                  std::shared_ptr<const cxxime::EngineRuntimeState>* runtime, std::string* error) {
    auto pinyin = std::make_shared<cxxime::Dict>(cxxime::UserDictKind::PINYIN);
    if (!pinyin->open_bundle(shared.pinyin_dict, cxxime::user_data_path("user_pinyin.tsv"),
                             shared.pinyin_idx, shared.pinyin_topn) ||
        !pinyin->load_candidate_preferences(cxxime::user_data_path("learning_pinyin.tsv")) ||
        !pinyin->load_manual_candidate_order(
            cxxime::user_data_path("candidate_order_pinyin.tsv")) ||
        !pinyin->load_disabled_system_entries(cxxime::user_data_path("disabled_pinyin.tsv"))) {
        *error = "cannot open the pinyin dictionary";
        return false;
    }
    // As SharedResources::load_dictionary_resources: the fuzzy pinyin picks and the inputs not to
    // correct again (issue #64); a file that cannot be read starts with none.
    pinyin->fuzzy_picks().load(cxxime::user_data_path("learning_fuzzy.txt"));
    pinyin->typo_suppressions().load(cxxime::user_data_path("learning_typo.txt"));
    auto wubi = std::make_shared<cxxime::Dict>(cxxime::UserDictKind::WUBI);
    if (!wubi->open_wubi_bundle(shared.wubi_dict, cxxime::user_data_path("user_wubi.tsv"),
                                shared.wubi_idx) ||
        !wubi->load_candidate_preferences(cxxime::user_data_path("learning_wubi.tsv")) ||
        !wubi->load_manual_candidate_order(cxxime::user_data_path("candidate_order_wubi.tsv")) ||
        !wubi->load_disabled_system_entries(cxxime::user_data_path("disabled_wubi.tsv"))) {
        *error = "cannot open the wubi dictionary";
        return false;
    }
    if (!cxxime::EnglishLearning::open_shared(cxxime::user_data_path("learning_english.json"))) {
        *error = "cannot open the English learning file";
        return false;
    }
    *runtime = cxxime::EngineRuntimeState::create(shared.config, std::move(pinyin), std::move(wubi),
                                                  shared.pinyin_resources, shared.symbols,
                                                  shared.shuangpin_resources);
    if (!*runtime) {
        *error = "cannot create the engine runtime";
        return false;
    }
    return true;
}

// ---------------------------------------------------------------------------------------------
// One input box.

bool is_modifier_key(std::uint32_t vk) {
    return vk == VK_LSHIFT || vk == VK_RSHIFT || vk == VK_LCONTROL || vk == VK_RCONTROL ||
           vk == VK_LMENU || vk == VK_RMENU;
}

class InputBox : public zhiyi_cli::Box {
public:
    explicit InputBox(const SharedData& shared)
        : shared_(shared) {
        status_.set_chinese_mode(shared.chinese);
        status_.input_mode = static_cast<cxxime::InputMode>(shared.config.input_mode);
        status_.set_pinyin_style(shared.config.pinyin_style);
        status_.set_english_words(shared.config.english.word_mode);
    }
    ~InputBox() override { close(); }

    // Opens the dictionaries with what the current user data directory holds.
    bool open(std::string* error) {
        if (!open_runtime(shared_, &runtime_, error)) return false;
        engine_ = std::make_unique<cxxime::Engine>();
        if (!engine_->initialize(runtime_)) {
            *error = "cannot start the engine";
            return false;
        }
        engine_->set_query_deadline_ms(0);
        engine_->set_trace_enabled(false);
        align();
        return true;
    }

    void close() {
        engine_.reset();
        if (runtime_) {
            // What the server writes when it exits.
            runtime_->pinyin_dict().save_candidate_preferences();
            if (runtime_->wubi_dict()) runtime_->wubi_dict()->save_candidate_preferences();
            runtime_.reset();
        }
        cxxime::EnglishLearning::close_shared();
    }

    // The input method restarting: unfinished input is gone, learning is read back from disk.
    bool reload(std::string* error) override {
        close();
        return open(error);
    }

    // One key down or up. `name` is what the case wrote, recorded when the application gets it.
    void send(std::uint32_t vk, std::uint32_t modifiers, bool key_up,
              const std::string& name) override {
        cxxime::KeyEvent event;
        event.keycode = vk;
        event.modifiers = modifiers;
        event.is_key_up = key_up;

        align();
        cxxime::OutputOptions opts = cxxime::OutputOptions::from(status_);
        opts.punct_mapping = shared_.punctuation.get();
        cxxime::ProcessResult result = engine_->process_key(
            event, opts, static_cast<int>(engine_->context().candidate_count()));
        if (result == cxxime::ProcessResult::COMMIT_TRANSLATION) {
            // Learning mode has no language pack here: nothing to type.
            const std::optional<int> index = engine_->take_translation_request();
            result = engine_->commit_translation(index.value_or(-1), std::string());
        }
        engine_->take_candidate_pick();
        engine_->take_voice_request();
        publish(result);
        if (result == cxxime::ProcessResult::COMMITTED) {
            take_commit(opts);
        } else if (result == cxxime::ProcessResult::REJECTED && !key_up && !name.empty() &&
                   !is_modifier_key(vk)) {
            passed_ += name;
        }
        align();
    }

    // A mouse click on candidate `index` (from 0) of the page.
    bool select(int index) override {
        align();
        const cxxime::OutputOptions opts = cxxime::OutputOptions::from(status_);
        if (!engine_->select_candidate(index)) return false;
        engine_->take_candidate_pick();
        if (!engine_->context().is_composing()) take_commit(opts);
        return true;
    }

    Json report() const override {
        const cxxime::Context& context = engine_->context();
        Json j;
        j["committed"] = committed_;
        j["passed"] = passed_;
        const bool composing = context.is_composing();
        j["composing"] = composing;
        j["preedit"] = composing ? preedit() : std::string();

        const cxxime::CandidatePresentationPage page =
            composing ? context.translation().presentation_page()
                      : cxxime::CandidatePresentationPage{};
        j["page"] = page.page_index;
        j["page_offset"] = page.page_offset;
        j["highlighted"] = page.highlighted;
        j["more"] =
            composing && cxxime::candidate_extent_may_continue(
                             page.extent, page.page_offset + static_cast<int>(page.items.size()));
        Json candidates = Json::array();
        for (const auto& item : page.items) {
            Json candidate;
            candidate["text"] = item.text;
            if (!item.hint.empty()) candidate["comment"] = item.hint;
            if (item.learned) candidate["learned"] = true;
            candidates.push_back(std::move(candidate));
        }
        j["candidates"] = std::move(candidates);
        j["chinese"] = status_.chinese_mode();
        return j;
    }

private:
    // The engine takes the published switch states before and after each key.
    void align() {
        engine_->set_pinyin_style(status_.pinyin_style());
        if (engine_->mode() != status_.input_mode) engine_->switch_mode(status_.input_mode);
        // Then the style's runtime, as the server has one for each: its candidate search reads one way of typing.
        if (runtime_->config().pinyin_style != status_.pinyin_style()) {
            cxxime::Config config = runtime_->config();
            config.pinyin_style = status_.pinyin_style();
            auto runtime = cxxime::EngineRuntimeState::create(
                std::move(config), runtime_->pinyin_dict_ptr(), runtime_->wubi_dict_ptr(), runtime_->pinyin_resources_ptr(),
                runtime_->symbol_table_ptr(), runtime_->shuangpin_resources_ptr());
            if (runtime && engine_->apply_runtime_state(runtime)) runtime_ = std::move(runtime);
        }
        cxxime::AsciiComposer& ascii = engine_->ascii_composer();
        if (!ascii.is_temporary_ascii() || !status_.chinese_mode()) {
            ascii.set_ascii_mode(!status_.chinese_mode());
        }
        ascii.sync_caps_lock(false, engine_->context());
        engine_->set_english_word_mode(status_.english_words());
    }

    // What a key changed of the switch states.
    void publish(cxxime::ProcessResult result) {
        cxxime::AsciiComposer& ascii = engine_->ascii_composer();
        if (!ascii.is_temporary_ascii() && status_.chinese_mode() == ascii.is_ascii_mode()) {
            status_.set_chinese_mode(!ascii.is_ascii_mode());
        }
        switch (result) {
        case cxxime::ProcessResult::TOGGLE_SHAPE:
            status_.set_full_shape(!status_.full_shape());
            break;
        case cxxime::ProcessResult::TOGGLE_PUNCT:
            if (!status_.chinese_mode()) {
                status_.set_chinese_mode(true);
                ascii.set_ascii_mode(false);
            }
            status_.set_chinese_punct(!status_.chinese_punct());
            break;
        case cxxime::ProcessResult::SWITCH_INPUT_MODE:
            engine_->switch_mode(status_.input_mode == cxxime::InputMode::PINYIN
                                     ? cxxime::InputMode::WUBI
                                     : cxxime::InputMode::PINYIN);
            status_.input_mode = engine_->mode();
            break;
        case cxxime::ProcessResult::TOGGLE_ENGLISH_STYLE:
            status_.set_english_words(!status_.english_words());
            break;
        case cxxime::ProcessResult::CYCLE_INPUT_STYLE:
            cycle_input_style();
            break;
        default:
            break;
        }
    }

    // Full pinyin -> Wubi -> shuangpin -> full pinyin (as the server's style key, 1.8.3).
    void cycle_input_style() {
        if (status_.input_mode == cxxime::InputMode::WUBI) {
            status_.input_mode = cxxime::InputMode::PINYIN;
            status_.set_pinyin_style(cxxime::PinyinStyle::kShuangpin);
        } else if (status_.pinyin_style() == cxxime::PinyinStyle::kFull) {
            status_.input_mode = cxxime::InputMode::WUBI; // the pinyin style stays for later
        } else {
            status_.set_pinyin_style(cxxime::PinyinStyle::kFull);
        }
    }

    void take_commit(const cxxime::OutputOptions& opts) {
        const auto [raw, source] = engine_->take_commit_text_with_source();
        committed_ += cxxime::OutputComposer::transform(raw, opts, source);
    }

    // The preedit as a client showing syllable boundaries gets it.
    std::string preedit() const {
        const cxxime::Context& context = engine_->context();
        std::size_t focused = context.active_input().size();
        std::string syllables;
        const std::vector<std::size_t>* word_boundaries = nullptr;
        const std::vector<std::size_t>* corrected_keys = nullptr;
        bool decorate = context.composition_scheme() == cxxime::CompositionScheme::kPinyin;
        // As SessionManager::fill_session_presentation: the highlighted candidate's pieces and the
        // keys it reads as other letters, the aux letters and the spaces of engine.auto_space.
        if (const cxxime::CandidateEntry* entry = context.highlighted_entry()) {
            if (const auto* action = std::get_if<cxxime::TextSelectionAction>(&entry->selection)) {
                focused = action->consumed_input_bytes;
                if (action->primary_variant < action->variants.size()) {
                    syllables = action->variants[action->primary_variant].syllables;
                }
                if (!action->preedit_boundaries.empty()) word_boundaries = &action->preedit_boundaries;
                corrected_keys = &action->corrected_keys;
            }
        }
        const cxxime::PinyinResourceSet* resources = engine_->active_pinyin_resources();
        const cxxime::PinyinQueryPolicy policy = runtime_->pinyin_query_policy();
        return cxxime::derive_composition_presentation(
                   context.composition(), resources, focused, decorate, syllables,
                   resources && resources->kind() == cxxime::PinyinSchemeKind::kShuangpin,
                   policy.enable_fuzzy, policy.fuzzy_groups, word_boundaries,
                   engine_->typed_aux_input_bytes(), corrected_keys, context.word_spacing().on)
            .display_preedit;
    }

    const SharedData& shared_;
    std::shared_ptr<const cxxime::EngineRuntimeState> runtime_;
    std::unique_ptr<cxxime::Engine> engine_;
    cxxime::ImeStatus status_;
    std::string committed_;
    std::string passed_;
};

// ---------------------------------------------------------------------------------------------
// The syntax of a case.

struct Key {
    std::uint32_t vk = 0;
    bool shift = false;
};

// A printable ASCII character on a US keyboard.
std::optional<Key> key_for_char(char ch) {
    if (ch >= 'a' && ch <= 'z') return Key{static_cast<std::uint32_t>(ch - 'a' + 'A'), false};
    if (ch >= 'A' && ch <= 'Z') return Key{static_cast<std::uint32_t>(ch), true};
    if (ch >= '0' && ch <= '9') return Key{static_cast<std::uint32_t>(ch), false};
    if (ch == ' ') return Key{VK_SPACE, false};
    static constexpr char kShiftedDigits[] = ")!@#$%^&*(";
    if (const char* found = ch ? std::strchr(kShiftedDigits, ch) : nullptr) {
        return Key{static_cast<std::uint32_t>('0' + (found - kShiftedDigits)), true};
    }
    struct Oem {
        char plain, shifted;
        std::uint32_t vk;
    };
    static const Oem kOem[] = {
        {';', ':', VK_OEM_1},     {'=', '+', VK_OEM_PLUS},   {',', '<', VK_OEM_COMMA},
        {'-', '_', VK_OEM_MINUS}, {'.', '>', VK_OEM_PERIOD}, {'/', '?', VK_OEM_2},
        {'`', '~', VK_OEM_3},     {'[', '{', VK_OEM_4},      {'\\', '|', VK_OEM_5},
        {']', '}', VK_OEM_6},     {'\'', '"', VK_OEM_7},
    };
    for (const Oem& oem : kOem) {
        if (ch == oem.plain) return Key{oem.vk, false};
        if (ch == oem.shifted) return Key{oem.vk, true};
    }
    return std::nullopt;
}

std::optional<Key> key_for_name(const std::string& name) {
    struct Named {
        const char* name;
        std::uint32_t vk;
    };
    static const Named kNamed[] = {
        {"space", VK_SPACE},   {"enter", VK_RETURN},   {"bs", VK_BACK},      {"esc", VK_ESCAPE},
        {"tab", VK_TAB},       {"del", VK_DELETE},     {"left", VK_LEFT},    {"right", VK_RIGHT},
        {"up", VK_UP},         {"down", VK_DOWN},      {"home", VK_HOME},    {"end", VK_END},
        {"pgup", VK_PRIOR},    {"pgdn", VK_NEXT},      {"shift", VK_LSHIFT}, {"rshift", VK_RSHIFT},
        {"ctrl", VK_LCONTROL}, {"rctrl", VK_RCONTROL},
    };
    for (const Named& named : kNamed) {
        if (name == named.name) return Key{named.vk, false};
    }
    if (name.size() == 1) return key_for_char(name[0]);
    return std::nullopt;
}

std::uint32_t modifier_of(std::uint32_t vk) {
    if (vk == VK_LSHIFT || vk == VK_RSHIFT) return cxxime::kKeyModifierShift;
    if (vk == VK_LCONTROL || vk == VK_RCONTROL) return cxxime::kKeyModifierControl;
    return 0;
}

// Presses and releases a key with the modifiers around it, as a keyboard sends them.
void press(zhiyi_cli::Box& box, std::uint32_t vk, std::uint32_t modifiers, const std::string& name) {
    struct Modifier {
        std::uint32_t bit, vk;
    };
    static const Modifier kModifiers[] = {{cxxime::kKeyModifierControl, VK_LCONTROL},
                                          {cxxime::kKeyModifierAlt, VK_LMENU},
                                          {cxxime::kKeyModifierShift, VK_LSHIFT}};
    std::uint32_t held = 0;
    for (const Modifier& modifier : kModifiers) {
        if (!(modifiers & modifier.bit)) continue;
        held |= modifier.bit;
        box.send(modifier.vk, held, false, std::string());
    }
    // A modifier pressed on its own is down in its own key down and up again in its key up.
    box.send(vk, held | modifier_of(vk), false, name);
    box.send(vk, held, true, std::string());
    for (int i = 2; i >= 0; --i) {
        const Modifier& modifier = kModifiers[i];
        if (!(modifiers & modifier.bit)) continue;
        held &= ~modifier.bit;
        box.send(modifier.vk, held, true, std::string());
    }
}

// One {...} of a case, without the braces.
bool run_command(zhiyi_cli::Box& box, const std::string& command, std::string* error) {
    if (command == "reload") return box.reload(error);
    if (command.compare(0, 7, "select:") == 0) {
        const std::string number = command.substr(7);
        if (number.empty() || number.size() > 3 ||
            !std::all_of(number.begin(), number.end(),
                         [](unsigned char c) { return std::isdigit(c) != 0; })) {
            *error = "bad {select:N}";
            return false;
        }
        const int index = std::atoi(number.c_str());
        if (index < 1 || !box.select(index - 1)) {
            *error = "no candidate " + number + " to select";
            return false;
        }
        return true;
    }
    std::uint32_t modifiers = 0;
    std::string rest = command;
    for (;;) {
        if (rest.size() > 5 && rest.compare(0, 5, "ctrl+") == 0) {
            modifiers |= cxxime::kKeyModifierControl;
            rest.erase(0, 5);
        } else if (rest.size() > 4 && rest.compare(0, 4, "alt+") == 0) {
            modifiers |= cxxime::kKeyModifierAlt;
            rest.erase(0, 4);
        } else if (rest.size() > 6 && rest.compare(0, 6, "shift+") == 0) {
            modifiers |= cxxime::kKeyModifierShift;
            rest.erase(0, 6);
        } else {
            break;
        }
    }
    const std::optional<Key> key = key_for_name(rest);
    if (!key) {
        *error = "unknown key {" + command + "}";
        return false;
    }
    if (key->shift) modifiers |= cxxime::kKeyModifierShift;
    press(box, key->vk, modifiers, "{" + command + "}");
    return true;
}

bool run_keys(zhiyi_cli::Box& box, const std::string& line, std::string* error) {
    for (std::size_t i = 0; i < line.size(); ++i) {
        const char ch = line[i];
        if (ch == '{') {
            if (i + 1 < line.size() && line[i + 1] == '{') {
                ++i; // "{{" is the key {
            } else {
                // The name may itself be the brace } ("{ctrl+}}").
                std::size_t end = line.find('}', i + 1);
                if (end != std::string::npos && end + 1 < line.size() && line[end + 1] == '}' &&
                    line[end - 1] == '+') {
                    ++end;
                }
                if (end == std::string::npos) {
                    *error = "unterminated {";
                    return false;
                }
                if (!run_command(box, line.substr(i + 1, end - i - 1), error)) return false;
                i = end;
                continue;
            }
        }
        const std::optional<Key> key = key_for_char(ch);
        if (!key) {
            *error = "a case may only hold printable ASCII";
            return false;
        }
        press(box, key->vk, key->shift ? cxxime::kKeyModifierShift : 0, std::string(1, ch));
    }
    return true;
}

// ---------------------------------------------------------------------------------------------

// A directory of its own under the temporary directory, removed with everything in it.
class TemporaryDirectory {
public:
    TemporaryDirectory() {
        std::error_code ec;
        const fs::path base = fs::temp_directory_path(ec);
        if (ec) return;
        std::random_device random;
        for (int attempt = 0; attempt < 16; ++attempt) {
            const fs::path candidate =
                base / ("zhiyi-cli-" + std::to_string(random()) + "-" + std::to_string(random()));
            if (fs::create_directory(candidate, ec)) {
                path_ = candidate;
                return;
            }
        }
    }
    ~TemporaryDirectory() {
        std::error_code ec;
        if (!path_.empty()) fs::remove_all(path_, ec);
    }
    TemporaryDirectory(const TemporaryDirectory&) = delete;
    TemporaryDirectory& operator=(const TemporaryDirectory&) = delete;

    bool ok() const { return !path_.empty(); }
    std::string path() const { return path_.u8string(); }

private:
    fs::path path_;
};

// The box of one case: the bare engine, or with --session a client of SessionManager. Null, with
// `error` set, when it cannot be opened.
std::unique_ptr<zhiyi_cli::Box> open_box(const Options& options, const SharedData& shared,
                                         std::string* error) {
#ifdef ZHIYI_CLI_SESSION
    if (options.session) {
        std::uint64_t capabilities = 0;
        if (!zhiyi_cli::parse_capabilities(options.capabilities, &capabilities)) {
            *error = "unknown capabilities: " + options.capabilities;
            return nullptr;
        }
        return zhiyi_cli::open_session_box(shared.config, shared.chinese, capabilities, error);
    }
#else
    (void)options;
#endif
    auto box = std::make_unique<InputBox>(shared);
    if (!box->open(error)) return nullptr;
    return box;
}

// Returns false when the case could not be run to its end.
bool run_case(const Options& options, const SharedData& shared, int line_number,
              const std::string& line, const std::string& idle_user_dir) {
    Json j;
    j["line"] = line_number;
    j["schema"] = options.schema;
    j["keys"] = line;
    std::string error;
    {
        TemporaryDirectory user_dir;
        if (!user_dir.ok()) {
            error = "cannot create a temporary user data directory";
        } else {
            cxxime::set_user_data_dir(user_dir.path());
            {
                std::unique_ptr<zhiyi_cli::Box> box = open_box(options, shared, &error);
                if (box && run_keys(*box, line, &error)) {
                    if (!box->fault().empty()) error = box->fault();
                    j.update(box->report());
                }
            } // closed, and its learning saved, before the directory goes
            // Never fall back to the real user's directory between cases.
            cxxime::set_user_data_dir(idle_user_dir);
        }
    }
    if (!error.empty()) j["error"] = error;
    // A line that is not UTF-8 is reported, not a reason to stop.
    std::cout << j.dump(-1, ' ', false, Json::error_handler_t::replace) << '\n';
    return error.empty();
}

int run(const Options& options) {
    // Before anything else: nothing may read or write the real user's data.
    TemporaryDirectory idle;
    if (!idle.ok()) {
        std::cerr << "zhiyi-cli: cannot create a temporary directory\n";
        return 1;
    }
    cxxime::set_user_data_dir(idle.path());
    cxxime::set_data_dir(options.data_dir);

    SharedData shared;
    std::string error;
    if (!load_shared_data(options, &shared, &error)) {
        std::cerr << "zhiyi-cli: " << error << '\n';
        return 1;
    }

    std::ifstream file;
    if (!options.cases.empty()) {
        file.open(fs::u8path(options.cases), std::ios::binary);
        if (!file) {
            std::cerr << "zhiyi-cli: cannot read " << options.cases << '\n';
            return 1;
        }
    }
    std::istream& input = options.cases.empty() ? std::cin : file;

    int failed = 0;
    int line_number = 0;
    std::string line;
    while (std::getline(input, line)) {
        ++line_number;
        if (line_number == 1 && line.compare(0, 3, "\xEF\xBB\xBF") == 0) line.erase(0, 3);
        if (!line.empty() && line.back() == '\r') line.pop_back();
        if (line.empty() || line[0] == '#') continue;
        if (!run_case(options, shared, line_number, line, idle.path())) ++failed;
    }
    std::cout.flush();
    return failed ? 2 : 0;
}

int run_command_line(const std::vector<std::string>& args) {
    Options options;
    for (std::size_t i = 0; i < args.size(); ++i) {
        const std::string& arg = args[i];
        if (arg == "--help" || arg == "-h") {
            std::cout << kUsage;
            return 0;
        }
#ifdef ZHIYI_CLI_SESSION
        if (arg == "--session") {
            options.session = true;
            continue;
        }
        if (arg == "--capabilities" && i + 1 < args.size()) {
            options.capabilities = args[++i];
            options.capabilities_given = true;
            continue;
        }
#endif
        std::string* value = arg == "--data-dir" ? &options.data_dir
                             : arg == "--schema" ? &options.schema
                             : arg == "--cases"  ? &options.cases
                                                 : nullptr;
        if (!value || i + 1 == args.size()) {
            std::cerr << kUsage;
            return 1;
        }
        *value = args[++i];
    }
    if (options.data_dir.empty() || (options.capabilities_given && !options.session)) {
        std::cerr << kUsage;
        return 1;
    }
    return run(options);
}

} // namespace

#ifdef _WIN32
int wmain(int argc, wchar_t** argv) {
    _setmode(_fileno(stdout), _O_BINARY); // the same bytes as elsewhere: no CR LF
    std::vector<std::string> args;
    for (int i = 1; i < argc; ++i)
        args.push_back(fs::path(argv[i]).u8string());
    return run_command_line(args);
}
#else
int main(int argc, char** argv) {
    return run_command_line(std::vector<std::string>(argv + 1, argv + argc));
}
#endif
