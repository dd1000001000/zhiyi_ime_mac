// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// zhiyi-cli --session: the same cases typed through SessionManager and the dispatch code of
// mac/core (process_key_dispatch.h), the way the macOS input method calls them, instead of
// through the bare engine. See platform/README.md.
//
// A case is one session of a client: a SessionManager over the dictionaries, one session
// created with the chosen capabilities, focus in, the keys, and at the end (and at {reload})
// focus out, the session destroyed and the exit saves in the order session_manager.h gives. The
// shell's part is played here too: it remembers whether it shows a composition and how many
// candidates, and passes them with every key.

#include "cli_box.h"

#include <algorithm>
#include <memory>
#include <sstream>
#include <string>

#include <zhiyi/vk_codes.h>

#include <cxxime/config.h>
#include <cxxime/data_path.h>
#include <cxxime/ipc_protocol.h>

#include "process_key_dispatch.h"
#include "session_manager.h"

namespace zhiyi_cli {
namespace {

bool is_modifier_key(std::uint32_t vk) {
    return vk == VK_LSHIFT || vk == VK_RSHIFT || vk == VK_LCONTROL || vk == VK_RCONTROL ||
           vk == VK_LMENU || vk == VK_RMENU;
}

class SessionBox : public Box {
public:
    SessionBox(const cxxime::Config& config, bool chinese, std::uint64_t capabilities)
        : config_(std::make_shared<const cxxime::Config>(config)),
          chinese_(chinese),
          capabilities_(capabilities) {}
    ~SessionBox() override { close(); }

    bool open(std::string* error) {
        sessions_ = std::make_unique<SessionManager>();
        // No query deadline: the candidates must not depend on the machine's speed.
        sessions_->set_query_deadline_ms(0);
        if (!sessions_->initialize(cxxime::data_path("pinyin.dict.bin"), config_)) {
            *error = "cannot start the session manager";
            sessions_.reset();
            return false;
        }
        const zhiyi::mac::SessionStart start =
            zhiyi::mac::start_session(*sessions_, capabilities_);
        if (start.session_id == 0) {
            *error = "cannot create a session";
            sessions_.reset();
            return false;
        }
        id_ = start.session_id;
        last_ = zhiyi::mac::KeyDispatchOutput();
        last_.status = cxxime::IPCStatus::OK;
        last_.candidate_revision = start.candidate_revision;
        take(zhiyi::mac::dispatch_focus_in(*sessions_, id_));
        // The schema "english" starts in English; a restart takes what input_state.json kept.
        if (first_open_ && !chinese_) {
            take(zhiyi::mac::dispatch_set_chinese_mode(*sessions_, id_, false));
        }
        first_open_ = false;
        return true;
    }

    bool reload(std::string* error) override {
        close();
        return open(error);
    }

    void send(std::uint32_t vk, std::uint32_t modifiers, bool key_up,
              const std::string& name) override {
        zhiyi::mac::KeyDispatchInput input;
        input.session_id = id_;
        input.event.keycode = vk;
        input.event.modifiers = modifiers;
        input.event.is_key_up = key_up;
        input.was_composing = last_.composing;
        input.candidate_panel_visible =
            (last_.composing || last_.predicting) && !last_.presentation.candidates.items.empty();
        input.shell_visible_count =
            static_cast<std::uint32_t>(last_.presentation.candidates.items.size());
        const zhiyi::mac::KeyDispatchOutput out = zhiyi::mac::dispatch_process_key(*sessions_, input);
        if (out.status == cxxime::IPCStatus::ERR_INVALID_SESSION) {
            fault_ = "the session was lost";
        }
        take(out);
        if (!key_up && !name.empty() && !is_modifier_key(vk) && !out.eaten) {
            passed_ += name;
        }
    }

    bool select(int index) override {
        const zhiyi::mac::KeyDispatchOutput out = zhiyi::mac::dispatch_select_candidate(
            *sessions_, id_, index, last_.candidate_revision);
        take(out);
        return out.status == cxxime::IPCStatus::OK;
    }

    Json report() const override {
        Json j;
        j["committed"] = committed_;
        j["passed"] = passed_;
        const bool composing = last_.composing;
        j["composing"] = composing;
        j["preedit"] = composing ? last_.preedit : std::string();
        const cxxime::CandidatePresentationPage page =
            composing ? last_.presentation.candidates : cxxime::CandidatePresentationPage{};
        j["page"] = page.page_index;
        j["page_offset"] = page.page_offset;
        j["highlighted"] = page.highlighted;
        j["more"] = composing &&
                    cxxime::candidate_extent_may_continue(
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
        j["chinese"] = last_.ime_status.chinese_mode();
        return j;
    }

    std::string fault() const override { return fault_; }

private:
    // What an answer changed of the box: text typed, the state shown.
    void take(const zhiyi::mac::KeyDispatchOutput& out) {
        committed_ += out.commit_text;
        last_ = out;
    }

    // The input method going away, in the order of session_manager.h.
    void close() {
        if (!sessions_) return;
        if (id_ != 0) {
            zhiyi::mac::dispatch_focus_out(*sessions_, id_);
            zhiyi::mac::end_session(*sessions_, id_);
            id_ = 0;
        }
        sessions_->stop_background_continuation();
        sessions_->freeze_and_save_candidate_preferences();
        sessions_->close_english_learning();
        sessions_->save_input_state();
        sessions_.reset();
    }

    std::shared_ptr<const cxxime::Config> config_;
    bool chinese_;
    std::uint64_t capabilities_;
    bool first_open_ = true;
    std::unique_ptr<SessionManager> sessions_;
    std::uint32_t id_ = 0;
    zhiyi::mac::KeyDispatchOutput last_;
    std::string committed_;
    std::string passed_;
    std::string fault_;
};

} // namespace

bool parse_capabilities(const std::string& text, std::uint64_t* capabilities) {
    if (text == "macos") {
        *capabilities = cxxime::kClientCapabilitySegmentedSelection |
                        cxxime::kClientCapabilitySegmentedPreeditPresentation;
        return true;
    }
    *capabilities = 0;
    if (text == "none") return true;
    std::istringstream list(text);
    std::string name;
    while (std::getline(list, name, ',')) {
        if (name == "segmented-selection") {
            *capabilities |= cxxime::kClientCapabilitySegmentedSelection;
        } else if (name == "segmented-preedit") {
            *capabilities |= cxxime::kClientCapabilitySegmentedPreeditPresentation;
        } else if (name == "candidate-refresh") {
            *capabilities |= cxxime::kClientCapabilityCandidateRefresh;
        } else if (name == "next-words") {
            *capabilities |= cxxime::kClientCapabilityNextWords;
        } else {
            return false;
        }
    }
    return true;
}

std::unique_ptr<Box> open_session_box(const cxxime::Config& config, bool chinese,
                                      std::uint64_t capabilities, std::string* error) {
    auto box = std::make_unique<SessionBox>(config, chinese, capabilities);
    if (!box->open(error)) return nullptr;
    return box;
}

} // namespace zhiyi_cli
