// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// User skins in the input method process: the pictures are decoded when a skin loads (under the
// crash guard), the runtime JSON carries the applied skin's look (and the expanded panel's cell
// width, which the shared runtime JSON leaves out), and the candidate window puts the same guard
// around its first drawing of them.
#import "ZYBInternal.h"

#include <cxxime/data_path.h>
#include <cxxime/skin_decode.h>
#include <cxxime/skin_look.h>
#include <cxxime/skin_package.h>

#include <json.hpp>

namespace zyb {
namespace {

std::string skin_marker_path() {
    const std::string folder = cxxime::local_data_dir();
    return folder.empty() ? std::string() : folder + cxxime::kSkinLoadingMarkerName;
}

}  // namespace

bool check_skin_images(const cxxime::SkinPackage& package, std::string* failed) {
    return cxxime::prepare_skin_images(package, skin_marker_path(), failed);
}

std::string runtime_json_of(const cxxime::Config& config) {
    std::string text = config.to_runtime_json();
    try {
        nlohmann::json document = nlohmann::json::parse(text);
        // Issue #69: the narrowest cell of the expanded panel (a skin's
        // candidate.layouts.horizontal.expanded.cell_min_width; 0: from the font). Windows' window
        // reads it from the Config itself, so the shared runtime JSON does not carry it.
        document["layout"]["expanded_cell_min_width"] = config.layout_config.expanded_cell_min_width;
        if (config.skin_applied && config.skin_package) {
            document["skin_look"] = cxxime::skin_look_json(*config.skin_package, config.layout);
        }
        return document.dump(-1, ' ', false, nlohmann::json::error_handler_t::replace);
    } catch (const nlohmann::json::exception&) {
        log_error("the skin's look could not be added to the settings");
        return text;
    }
}

}  // namespace zyb

@implementation ZYBService (Skin)

+ (void)beginSkinImageUse:(NSString*)imageSignature {
    cxxime::enter_skin_marker(zyb::skin_marker_path(), zyb::utf8_from_ns(imageSignature));
}

+ (void)endSkinImageUse:(NSString*)imageSignature {
    cxxime::leave_skin_marker(zyb::skin_marker_path(), zyb::utf8_from_ns(imageSignature));
}

@end
