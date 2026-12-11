// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include <cxxime/skin_look.h>

#include <cstdio>
#include <optional>

#include <zhiyi/unicode.h>

namespace cxxime {
namespace {

using json = nlohmann::json;

std::string hex(const SkinColor& color) {
    char text[10] = {};
    std::snprintf(text, sizeof(text), "#%02X%02X%02X%02X", color.r, color.g, color.b, color.a);
    return text;
}

json image_json(const SkinImage& image) {
    return {{"file", zhiyi::platform::wide_to_utf8(image.file)},
            {"scale", image.scale},
            {"width", image.width},
            {"height", image.height},
            {"orientation", image.orientation},
            {"jpeg", image.jpeg}};
}

json slice_json(const SkinSlice& slice) { return json::array({slice.top, slice.right, slice.bottom, slice.left}); }

const char* point_name(SkinPoint point) {
    static const char* const names[] = {"top_left",    "top",    "top_right",
                                        "left",        "center", "right",
                                        "bottom_left", "bottom", "bottom_right"};
    return names[static_cast<int>(point)];
}

json colors_json(const SkinColors& colors) {
    json result = json::object();
    const auto put = [&result](const char* name, const std::optional<SkinColor>& color) {
        if (color) result[name] = hex(*color);
    };
    put("background", colors.background);
    put("border", colors.border);
    put("text", colors.text);
    put("label", colors.label);
    put("comment", colors.comment);
    put("preedit_text", colors.preedit_text);
    put("preedit_separator", colors.preedit_separator);
    put("preedit_caret", colors.preedit_caret);
    put("preedit_active_background", colors.preedit_active_background);
    put("preedit_active_border", colors.preedit_active_border);
    put("highlight_background", colors.highlight_background);
    put("highlight_text", colors.highlight_text);
    put("highlight_label", colors.highlight_label);
    put("highlight_comment", colors.highlight_comment);
    put("hover_background", colors.hover_background);
    put("divider", colors.divider);
    put("page_arrow", colors.page_arrow);
    put("placeholder_text", colors.placeholder_text);
    put("recommend_start", colors.recommend_start);
    put("recommend_end", colors.recommend_end);
    return result;
}

}  // namespace

json skin_look_json(const SkinPackage& package, const std::string& layout) {
    const SkinCandidate& look = package.candidate(layout);
    json result = {{"id", package.id},
                   {"base", package.base},
                   {"glass", package.glass},
                   {"images_disabled", package.images_disabled},
                   {"folder", package.folder},
                   {"image_signature", package.image_signature},
                   {"layout", layout == "vertical" ? "vertical" : "horizontal"},
                   {"font", look.font},
                   {"colors", colors_json(look.colors)}};
    if (look.background_image) {
        json image = image_json(look.background_image->image);
        image["slice"] = slice_json(look.background_image->slice);
        image["opacity"] = look.background_image->opacity;
        result["background_image"] = std::move(image);
    }
    if (look.highlight_image) {
        json image = image_json(look.highlight_image->image);
        image["slice"] = slice_json(look.highlight_image->slice);
        result["highlight_image"] = std::move(image);
    }
    if (look.preedit_icon) {
        json image = image_json(look.preedit_icon->image);
        image["draw_width"] = look.preedit_icon->width;
        image["draw_height"] = look.preedit_icon->height;
        image["gap"] = look.preedit_icon->gap;
        result["preedit_icon"] = std::move(image);
    }
    if (look.shadow) {
        result["shadow"] = {{"color", hex(look.shadow->color)},
                            {"blur", look.shadow->blur},
                            {"offset", json::array({look.shadow->offset_x, look.shadow->offset_y})}};
    }
    json decorations = json::array();
    for (const SkinDecoration& decoration : look.decorations) {
        json item = image_json(decoration.image);
        item["id"] = decoration.id;
        item["draw_width"] = decoration.width;
        item["draw_height"] = decoration.height;
        item["anchor"] = point_name(decoration.anchor);
        item["pivot"] = point_name(decoration.pivot);
        item["offset"] = json::array({decoration.offset_x, decoration.offset_y});
        item["layer"] = decoration.layer == SkinDecorationLayer::kBack ? "back" : "top";
        item["opacity"] = decoration.opacity;
        item["horizontal"] = decoration.horizontal;
        item["vertical"] = decoration.vertical;
        item["below_caret"] = decoration.below_caret;
        item["above_caret"] = decoration.above_caret;
        item["hide_on_caret_overlap"] = decoration.hide_on_caret_overlap;
        decorations.push_back(std::move(item));
    }
    result["decorations"] = std::move(decorations);
    return result;
}

}  // namespace cxxime
