// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include "plugin_program_mac.h"

#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <fcntl.h>
#include <limits.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <string>

#include <zhiyi/paths.h>

namespace cxxime::plugin {

namespace {

// The identifiers of both build channels and of their helpers (mac/package/product.env).
constexpr const char* kOurIdentifiers = "io.github.dd1000001000.inputmethod.";

template <typename T>
struct Ref {
    T value = nullptr;
    ~Ref() {
        if (value) CFRelease(value);
    }
};

std::string text_of(CFTypeRef value) {
    if (!value || CFGetTypeID(value) != CFStringGetTypeID()) return {};
    char buffer[1024];
    return CFStringGetCString(static_cast<CFStringRef>(value), buffer, sizeof(buffer), kCFStringEncodingUTF8)
               ? std::string(buffer)
               : std::string();
}

std::string signing_identifier(SecStaticCodeRef code) {
    Ref<CFDictionaryRef> information;
    if (SecCodeCopySigningInformation(code, kSecCSDefaultFlags, &information.value) != errSecSuccess) return {};
    return text_of(CFDictionaryGetValue(information.value, kSecCodeInfoIdentifier));
}

std::string own_identifier() {
    Ref<SecCodeRef> self;
    if (SecCodeCopySelf(kSecCSDefaultFlags, &self.value) != errSecSuccess) return {};
    return signing_identifier(reinterpret_cast<SecStaticCodeRef>(self.value));
}

std::string resolved(const std::string& path) {
    char buffer[PATH_MAX];
    return realpath(path.c_str(), buffer) ? std::string(buffer) : path;
}

// "<...>.app/" of this process, empty outside an application.
std::string own_bundle() {
    const std::string folder = resolved(zhiyi::platform::executable_directory());
    const std::size_t at = folder.rfind(".app/Contents/");
    return at == std::string::npos ? std::string() : folder.substr(0, at + 5);
}

// A thin or universal Mach-O file; `script` set for a "#!" file.
bool mach_o(const std::string& path, bool* script) {
    *script = false;
    const int file = open(path.c_str(), O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (file < 0) return false;
    unsigned char head[4] = {};
    const bool read_all = read(file, head, sizeof(head)) == static_cast<ssize_t>(sizeof(head));
    close(file);
    if (head[0] == '#' && head[1] == '!') *script = true;
    if (!read_all) return false;
    std::uint32_t magic = 0;
    std::memcpy(&magic, head, sizeof(magic));
    return magic == 0xfeedfacfu || magic == 0xcffaedfeu || magic == 0xfeedfaceu || magic == 0xcefaedfeu ||
           magic == 0xcafebabeu || magic == 0xbebafecau || magic == 0xcafebabfu || magic == 0xbfbafecau;
}

}  // namespace

ProgramSignature program_signature(const std::string& path) {
    ProgramSignature signature;
    const std::string real = resolved(path);
    signature.quarantined = getxattr(real.c_str(), "com.apple.quarantine", nullptr, 0, 0, 0) >= 0;
    Ref<CFURLRef> url;
    url.value = CFURLCreateFromFileSystemRepresentation(nullptr, reinterpret_cast<const UInt8*>(real.data()),
                                                        static_cast<CFIndex>(real.size()), false);
    Ref<SecStaticCodeRef> code;
    if (!url.value || SecStaticCodeCreateWithPath(url.value, kSecCSDefaultFlags, &code.value) != errSecSuccess) {
        return signature;
    }
    const OSStatus valid = SecStaticCodeCheckValidity(
        code.value, kSecCSCheckAllArchitectures | kSecCSStrictValidate, nullptr);
    if (valid == errSecCSUnsigned) {
        signature.state = "unsigned";
        return signature;
    }
    if (valid != errSecSuccess) return signature;
    Ref<SecRequirementRef> apple;
    if (SecRequirementCreateWithString(CFSTR("anchor apple"), kSecCSDefaultFlags, &apple.value) == errSecSuccess &&
        SecStaticCodeCheckValidity(code.value, kSecCSDefaultFlags, apple.value) == errSecSuccess) {
        signature.state = "apple";
        return signature;
    }
    Ref<CFDictionaryRef> information;
    if (SecCodeCopySigningInformation(code.value, kSecCSSigningInformation, &information.value) != errSecSuccess) {
        return signature;
    }
    const auto certificates =
        static_cast<CFArrayRef>(CFDictionaryGetValue(information.value, kSecCodeInfoCertificates));
    if (!certificates || CFArrayGetCount(certificates) == 0) {
        signature.state = "adhoc";
        return signature;
    }
    // A certificate's name is whatever its maker wrote, and anyone can make one that holds: it
    // names a signer only when Apple issued it.
    Ref<SecRequirementRef> issued;
    if (SecRequirementCreateWithString(CFSTR("anchor apple generic"), kSecCSDefaultFlags, &issued.value) !=
            errSecSuccess ||
        SecStaticCodeCheckValidity(code.value, kSecCSDefaultFlags, issued.value) != errSecSuccess) {
        signature.state = "untrusted";
        return signature;
    }
    signature.state = "signed";
    const auto leaf = static_cast<SecCertificateRef>(const_cast<void*>(CFArrayGetValueAtIndex(certificates, 0)));
    Ref<CFStringRef> name;
    name.value = SecCertificateCopySubjectSummary(leaf);
    signature.signer = text_of(name.value);
    signature.team = text_of(CFDictionaryGetValue(information.value, kSecCodeInfoTeamIdentifier));
    return signature;
}

std::string program_refusal(const std::string& path) {
    struct stat status;
    if (stat(path.c_str(), &status) != 0 || !S_ISREG(status.st_mode)) return "program not found: " + path;
    if ((status.st_mode & 0111) == 0 || access(path.c_str(), X_OK) != 0) {
        return "the program is not executable: " + path;
    }
    bool script = false;
    if (!mach_o(path, &script)) {
        return script ? "scripts cannot be started directly: name the interpreter (" + path + ")"
                      : "not a program of this system: " + path;
    }
    const std::string real = resolved(path);
    const std::string bundle = own_bundle();
    if (!bundle.empty() && real.compare(0, bundle.size(), bundle) == 0) {
        return "a plugin cannot run a program of the input method";
    }

    Ref<CFURLRef> url;
    url.value = CFURLCreateFromFileSystemRepresentation(nullptr, reinterpret_cast<const UInt8*>(real.data()),
                                                        static_cast<CFIndex>(real.size()), false);
    Ref<SecStaticCodeRef> code;
    if (!url.value || SecStaticCodeCreateWithPath(url.value, kSecCSDefaultFlags, &code.value) != errSecSuccess) {
        return "the program's signature cannot be read: " + path;
    }
    const std::string identifier = signing_identifier(code.value);
    const std::string own = own_identifier();
    if (!identifier.empty() &&
        (identifier.rfind(kOurIdentifiers, 0) == 0 ||
         (!own.empty() && (identifier == own || identifier.rfind(own + ".", 0) == 0)))) {
        return "a plugin cannot run a program of the input method";
    }
    if (getxattr(real.c_str(), "com.apple.quarantine", nullptr, 0, 0, 0) >= 0) {
        Ref<SecRequirementRef> notarized;
        if (SecRequirementCreateWithString(CFSTR("notarized"), kSecCSDefaultFlags, &notarized.value) !=
                errSecSuccess ||
            SecStaticCodeCheckValidity(code.value, kSecCSDefaultFlags, notarized.value) != errSecSuccess) {
            return "the program was downloaded and is not notarized, so macOS would stop it: " + path;
        }
    }
    return {};
}

}  // namespace cxxime::plugin
