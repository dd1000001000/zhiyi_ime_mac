// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What zhiyi-cli's two modes share: one input box that gets keys and reports its state. The
// engine mode (zhiyi_cli.cc) types into the bare engine; the session mode (session_mode.cc) goes
// through SessionManager and the dispatch code of mac/core, as the macOS input method does.
#ifndef ZHIYI_CLI_BOX_H_
#define ZHIYI_CLI_BOX_H_

#include <cstdint>
#include <memory>
#include <string>

#include <json.hpp>

#include <cxxime/config.h>

namespace zhiyi_cli {

using Json = nlohmann::ordered_json;

class Box {
public:
    virtual ~Box() = default;
    Box() = default;
    Box(const Box&) = delete;
    Box& operator=(const Box&) = delete;

    // The input method restarting: unfinished input is gone, learning is saved and read back.
    virtual bool reload(std::string* error) = 0;
    // One key down or up. `name` is what the case wrote, recorded when the application gets it.
    virtual void send(std::uint32_t vk, std::uint32_t modifiers, bool key_up,
                      const std::string& name) = 0;
    // A mouse click on candidate `index` (from 0) of the page.
    virtual bool select(int index) = 0;
    // The state after the last key, as the fields of platform/README.md.
    virtual Json report() const = 0;
    // Something went wrong that the keys could not report (a session that was lost).
    virtual std::string fault() const { return std::string(); }
};

#ifdef ZHIYI_CLI_SESSION
// The capabilities of a client, as `--capabilities` writes them: "macos" (the segmented selection
// and preedit the input method asks for), "none", or a comma list of segmented-selection,
// segmented-preedit, candidate-refresh, next-words.
bool parse_capabilities(const std::string& text, std::uint64_t* capabilities);

// Opens a session box on a SessionManager over the dictionaries in the data directory, with the
// user data directory set at the time of the call. `config` has the schema applied.
std::unique_ptr<Box> open_session_box(const cxxime::Config& config, bool chinese,
                                      std::uint64_t capabilities, std::string* error);
#endif

} // namespace zhiyi_cli

#endif // ZHIYI_CLI_BOX_H_
