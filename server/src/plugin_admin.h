// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// macOS: what the settings program asks of the input method about model plugins (kPluginRequest of
// the control channel; mac/bridge/README.md): list, look at one, confirm it, import a package,
// delete, reload, status. On Windows the settings program does this itself on the files
// (settings/editor_models_panel.cc, models_services.cc); here it is the input method's work, because
// the consent lets the input method give typed text and the microphone to a program: the question
// is put on screen by the input method (AdminHooks::ask), never answered by the one who asks for it.
// A program running as the same user can still edit the consent file itself.
//
// One request, one JSON object; one reply: {"ok":true, ...} or {"ok":false,"error":"<code>","detail":"..."}.
// Work that reads whole packages is a job on the admin's own thread: the reply carries its number
// and {"op":"job"} tells how it went. One job at a time.
#ifndef CXXIME_SERVER_PLUGIN_ADMIN_H_
#define CXXIME_SERVER_PLUGIN_ADMIN_H_

#include <chrono>
#include <functional>
#include <memory>
#include <string>

#include <cxxime/config.h>

#include "plugin_host.h"
#include "plugin_manifest.h"
#include "plugin_program_mac.h"

namespace cxxime::plugin {

// What the person at this Mac is asked. Every text of a plugin's own in it is folded to one line
// (plugin_text.h): it cannot add lines or turn the reading direction.
struct Question {
    bool voice = false;      // the second confirmation, for voice input
    bool chinese = true;     // the interface language
    std::string id;
    std::string name;
    std::string title;
    std::string message;     // the whole text of upstream's dialog; may be long: shown scrollable
    std::string program;     // the program that will be started (empty for the voice question)
    ProgramSignature signature;  // of `program`: shown apart from the message
};

struct AdminHooks {
    // The settings in force.
    std::function<std::shared_ptr<const Config>()> settings;
    // A merge patch of the user's settings; true when it was applied.
    std::function<bool(const std::string& merge_patch)> patch;
    // Moves a file or folder to the Trash; true when it is there.
    std::function<bool(const std::string& path)> trash;
    // Puts the question on screen. `answer` is called once, from any thread, or never. False:
    // there is nobody to ask (nothing is confirmed then).
    std::function<bool(const Question& question, std::function<void(bool yes)> answer)> ask;
    // The question asked last is not waiting any more (the service stops, or it was too long).
    std::function<void()> withdraw;
};

struct AdminOptions {
    HostOptions paths;       // plugins_dir, consent_path, data_dir
    std::string ui_dir;      // holds ui.zh-CN.json and ui.en-US.json (the dialog's texts)
    // Whether this process can run plugins (kPluginHostAvailable): without it nothing is imported
    // or confirmed, and `unavailable_reason` says why (zhiyi/plugin.h, plugin_barrier_name).
    bool available = false;
    std::string unavailable_reason;
    std::chrono::milliseconds answer_wait{std::chrono::minutes(10)};  // then the answer is no
    std::chrono::milliseconds stop_wait{5000};  // for a plugin to end before its folder moves
    // Staging and incoming files an import left behind are removed once they are this old (since they
    // arrived or were last written; a copied file keeps an older modification time).
    std::chrono::seconds stale_after{std::chrono::hours(1)};
};

// A program the command of `manifest` names inside <plugins_dir>/<id>/, unpacked without its x bit
// (a zip made on Windows, or a backup, holds none): given it (0700) when it is a Mach-O program of
// this system. Nothing else is changed. The plugin import does this in its staging folder, and so
// does a backup import (user_backup_service.cc).
void make_program_executable(const std::string& plugins_dir, const std::string& id, const Manifest& manifest);

class Admin {
public:
    // `host` (its status) and everything the hooks reach must outlive stop().
    Admin(AdminOptions options, AdminHooks hooks, const Host* host);
    ~Admin();
    Admin(const Admin&) = delete;
    Admin& operator=(const Admin&) = delete;

    // Any thread but the main one (it may wait for the settings writer). Never waits for a job.
    std::string handle(const std::string& request);
    // Ends the job under way (a question is withdrawn) and joins the thread. Requests after it fail.
    void stop();

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

}  // namespace cxxime::plugin

#endif  // CXXIME_SERVER_PLUGIN_ADMIN_H_
