// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The applied skin as JSON, for a candidate window that is not C++ (macOS: the Swift drawing and
// the settings program). The runtime configuration carries what the engine could fold into it:
// the colours flattened into the scheme of the theme, the geometry into "layout", the font. This is
// the rest, and the colours as the skin wrote them (with their alpha).
//
//   {"id", "base": "moon_light"|"moon_dark", "glass", "images_disabled", "folder" (ends in the
//    path separator), "image_signature", "layout": "vertical"|"horizontal",
//    "font": the skin's installed font or "",
//    "colors": {the skin_package.h SkinColors names the skin gives: "#RRGGBBAA"},
//    "background_image"?: {image, "slice": [top, right, bottom, left], "opacity"},
//    "highlight_image"?:  {image, "slice"},
//    "preedit_icon"?:     {image, "draw_width", "draw_height", "gap"}  (DIP),
//    "shadow"?:           {"color", "blur", "offset": [x, y]},
//    "decorations": [{"id", image, "draw_width", "draw_height", "anchor", "pivot" ("top_left" ..
//                     "bottom_right"), "offset": [x, y], "layer": "back"|"top", "opacity",
//                     "horizontal", "vertical", "below_caret", "above_caret",
//                     "hide_on_caret_overlap"}]}
//
// image is {"file" (absolute), "scale" (source pixels per DIP), "width", "height" (source pixels
// as shown, after "orientation"), "orientation" (EXIF 1..8: the stored pixels are turned by it),
// "jpeg"}. Lengths are DIP, which are points on macOS. Absent colours come from the scheme of the
// theme in the runtime configuration, and the derived ones as skin_package.h says.
#ifndef CXXIME_SKIN_LOOK_H_
#define CXXIME_SKIN_LOOK_H_

#include <string>

#include <json.hpp>

#include <cxxime/skin_package.h>

namespace cxxime {

// The look of `package` for the candidate layout `layout` ("vertical", else horizontal).
nlohmann::json skin_look_json(const SkinPackage& package, const std::string& layout);

}  // namespace cxxime

#endif  // CXXIME_SKIN_LOOK_H_
