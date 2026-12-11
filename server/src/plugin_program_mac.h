// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// macOS: which programs a model plugin may be started from. Asked when the program is chosen for
// the user to confirm, and again at every start (plugin_manifest.cc).
#ifndef CXXIME_SERVER_PLUGIN_PROGRAM_MAC_H_
#define CXXIME_SERVER_PLUGIN_PROGRAM_MAC_H_

#include <string>

namespace cxxime::plugin {

// Empty when `path` (absolute) may be started, else why not, in English:
//  - not a regular file with an x bit, a "#!" script (posix_spawn would run it through a shell or
//    an interpreter nobody confirmed), or not a Mach-O program;
//  - a program of this input method (in its application, or signed with one of its identifiers):
//    started with a library of the plugin's own it would hold the input method's privacy grants;
//  - downloaded (com.apple.quarantine) and not notarized: starting it would raise a Gatekeeper
//    dialog from an input method. The attribute is never removed here.
std::string program_refusal(const std::string& path);

// What the code signature of the program at `path` says, for the person confirming a plugin. It
// describes that file only: with an interpreter it says nothing about the scripts it is given.
struct ProgramSignature {
    // "unsigned"; "broken" (a signature that does not hold, or cannot be read); "adhoc" (signed by
    // nobody in particular); "untrusted" (with a certificate Apple did not issue, which may say
    // anything of its owner); "signed" (by `signer`, with a certificate from Apple); "apple" (part
    // of macOS).
    std::string state = "broken";
    std::string signer;        // the leaf certificate's name, "signed" only
    std::string team;          // its team identifier, "signed" only, may be empty
    bool quarantined = false;  // downloaded: it carries com.apple.quarantine
};
ProgramSignature program_signature(const std::string& path);

}  // namespace cxxime::plugin

#endif  // CXXIME_SERVER_PLUGIN_PROGRAM_MAC_H_
