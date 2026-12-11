// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// macOS: the pictures of a skin decoded with ImageIO, and the crash guard around it (what
// ui/skin/include/cxxime/skin_draw.h is on Windows; the drawing itself is the candidate
// window's). The parser reads only a picture's header, so the input method decodes every one
// when it loads a skin. While something that may take the process down runs on a skin's
// pictures, the marker file holds the package's image_signature (skin_package.h); found at the
// next start, it keeps those pictures off.
#ifndef CXXIME_SKIN_DECODE_H_
#define CXXIME_SKIN_DECODE_H_

#include <string>
#include <vector>

#include <cxxime/skin_package.h>

namespace cxxime {

// Whether one picture of a package is complete (check_skin_image) and ImageIO decodes it to the
// size the header says. The file is read again: not through a link, and only the version the
// package was read from (its size and time).
bool decode_skin_image(const SkinImage& image);

// The relative paths of the pictures of `package` that cannot be decoded (zhiyi-skin validate).
std::vector<std::string> undecodable_skin_images(const SkinPackage& package);

// Every picture of `package` decoded once, with the marker written to `marker_path` ("" : none)
// meanwhile; a version that got through is not guarded again in this process. A marker an
// earlier run left for other pictures stays. False: the one named by `error` cannot be decoded.
bool prepare_skin_images(const SkinPackage& package, const std::string& marker_path,
                         std::string* error);

// The same marker around something else done with the pictures, such as drawing a version of them
// for the first time. Every enter needs its leave, on any thread. An empty signature or path does
// nothing.
void enter_skin_marker(const std::string& marker_path, const std::string& signature);
void leave_skin_marker(const std::string& marker_path, const std::string& signature);

}  // namespace cxxime

#endif  // CXXIME_SKIN_DECODE_H_
