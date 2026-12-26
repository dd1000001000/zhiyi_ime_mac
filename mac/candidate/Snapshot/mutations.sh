#!/bin/sh
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Mutation check of the snapshot suite: breaks the product code on a COPY of mac/candidate (the
# working tree is never touched), builds and runs the suite on the copy, and reports which tests
# caught it. A mutation that no test catches is reported as SURVIVED and the script fails; so does
# a mutation whose edit did not apply (the source changed under it: update the expression).
#
#   mac/candidate/Snapshot/mutations.sh [work-dir] [name-filter]
#
# Needs perl. Runs four builds at a time; each is about 20 seconds.
set -u

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../../.." && pwd)"
work="${1:-${TMPDIR:-/tmp}/candidate-mutations}"
filter="${2:-}"
mkdir -p "$work"
work="$(cd "$work" && pwd)"
rm -rf "$work/runs" "$work/results"
mkdir -p "$work/runs" "$work/results"

# name | file under mac/candidate | perl substitution (applied with -0)
cat > "$work/mutations.txt" <<'MUTATIONS'
layout-ignores-fallback-glyphs|Sources/Layout/CandidateLayout.swift|s/m\.base as\? TextExtentMeasuring/(nil as TextExtentMeasuring?)/
layout-row-too-short|Sources/Layout/CandidateLayout.swift|s/var height = m\.lineHeight\(font\)/var height = m.lineHeight(font) - 4/
layout-shrinks-rows|Sources/Layout/CandidateLayout.swift|s/height = max\(height, max\(0, extents/height = min(height, max(0, extents/
layout-rounds-down|Sources/Layout/CandidateLayout.swift|s/extents\.drawnHeight\(of: entry\.text, font: entry\.font\)\)\.rounded\(\.up\)/extents.drawnHeight(of: entry.text, font: entry.font)).rounded(.down)/
layout-horizontal-ignores-comments|Sources/Layout/CandidateLayout.swift|s/\[\(\$0\.text, font\), \(formatCandidateComment\(\$0\.comment\), font\)\] \}\)/[(\$0.text, font)] })/
layout-vertical-ignores-gloss|Sources/Layout/CandidateLayout.swift|s/,\n         \(glossDisplayText\(\$0\.gloss, count: Int\.max\), glossFont\)//
measurer-ignores-ink|Sources/AppKit/AppKitText.swift|s/return max\(base, baseline - ink\.minY\)/return max(base, baseline - ink.minY - 1000)/
measurer-baseline-zero|Sources/AppKit/AppKitText.swift|s/let baseline = font\.ascender\.rounded\(\)/let baseline: CGFloat = 0/
measurer-wrong-sign|Sources/AppKit/AppKitText.swift|s/baseline - ink\.minY/baseline + ink.minY/
fonts-by-face-name|Sources/AppKit/AppKitText.swift|s/font = Self\.makeFont\(resolution, size: size\)/font = NSFont(name: spec.name, size: size) ?? NSFont.systemFont(ofSize: size)/
fonts-case-sensitive|Sources/AppKit/AppKitText.swift|s/installed\.contains\(\$0\.lowercased\(\)\)/installed.contains(\$0)/
fonts-weight-ignored|Sources/AppKit/AppKitText.swift|s/if weight != \.regular \{ attributes/if weight != .regular \&\& weight == .regular { attributes/
fonts-invalidate-noop|Sources/AppKit/AppKitText.swift|s/        fonts\.removeAll\(\)\n        families = nil/        fonts.removeAll()/
names-wrong-simsun|Sources/Layout/FontNames.swift|s/\[\.family\("Songti SC"\), \.family\("STSong"\)/[.family("Kaiti SC"), .family("STSong")/
names-no-installed-first|Sources/Layout/FontNames.swift|s/if !name\.isEmpty, isFamilyInstalled\(name\)/if name.isEmpty, isFamilyInstalled(name)/
names-case-sensitive|Sources/Layout/FontNames.swift|s/\.joined\(separator: " "\)\.lowercased\(\)/.joined(separator: " ")/
names-no-skip-missing|Sources/Layout/FontNames.swift|s/if isFamilyInstalled\(family\) \{\n                        return Resolution\(choice: \.family\(family\), weight: known\.weight/if true {\n                        return Resolution(choice: .family(family), weight: known.weight/
names-fallback-order|Sources/Layout/FontNames.swift|s/\.family\("PingFang SC"\), \.family\("Hiragino Sans GB"\), \.systemUI,\n    \]/.family("Hiragino Sans GB"), .family("PingFang SC"), .systemUI,\n    ]/
names-light-lost|Sources/Layout/FontNames.swift|s/pingFang, weight: \.light, into: &t\)\n        entry\(\["SimHei"/pingFang, weight: .regular, into: \&t)\n        entry(["SimHei"/
palette-appearance-ignored|Sources/AppKit/AppKitText.swift|s/appearance\.performAsCurrentDrawingAppearance \{/NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {/
palette-translucent-text|Sources/AppKit/AppKitText.swift|s/windowText: text\.composited\(over: opaqueWindow\)/windowText: text/
view-no-text-clip|Sources/AppKit/CandidatePanelView.swift|s/NSBezierPath\(rect: rect\)\.addClip\(\)/_ = rect/
view-text-3pt-low|Sources/AppKit/CandidatePanelView.swift|s/\.draw\(at: rect\.origin\)/.draw(at: CGPoint(x: rect.origin.x, y: rect.origin.y + 3))/
view-wrong-highlight|Sources/AppKit/CandidatePanelView.swift|s/theme\.hilitedBack\.nsColor\.setFill\(\)\n            box\.fill\(\)/theme.hoverBack.nsColor.setFill()\n            box.fill()/
view-no-border|Sources/AppKit/CandidatePanelView.swift|s/if cfg\.borderWidth > 0 \{/if cfg.borderWidth > 99 {/
view-divider-colour|Sources/AppKit/CandidatePanelView.swift|s/theme\.preeditDivider\.nsColor\.setStroke/theme.text.nsColor.setStroke/
view-disabled-button-colour|Sources/AppKit/CandidatePanelView.swift|s/\(button\.enabled \? button\.color : theme\.preeditText\)/(button.enabled ? theme.preeditText : button.color)/
view-corner-radius|Sources/AppKit/CandidatePanelView.swift|s/NSBezierPath\(roundedRect: bounds, xRadius: radius, yRadius: radius\)\n        drawBox/NSBezierPath(roundedRect: bounds, xRadius: radius + 3, yRadius: radius + 3)\n        drawBox/
theme-red-blue-swapped|Sources/Layout/Theme.swift|s/red = UInt8\(truncatingIfNeeded: value\)\n/red = UInt8(truncatingIfNeeded: value >> 16)\n/; s/blue = UInt8\(truncatingIfNeeded: value >> 16\)/blue = UInt8(truncatingIfNeeded: value)/
glass-radius-ignored|Sources/Layout/PanelGlass.swift|s/surface == \.glass \? cornerRadius : configured/configured/
glass-scrim-light-weak|Sources/Layout/PanelGlass.swift|s/lightScrimAlpha = 0\.60/lightScrimAlpha = 0.20/
glass-scrim-dark-weak|Sources/Layout/PanelGlass.swift|s/darkScrimAlpha = 0\.50/darkScrimAlpha = 0.10/
glass-selection-solid|Sources/Layout/PanelGlass.swift|s/result\.hilitedBack = PanelGlass\.veil\(look, alpha: PanelGlass\.selectionAlpha\(look\)\)/result.hilitedBack = hilitedBack/
glass-selected-text-solid|Sources/Layout/PanelGlass.swift|s/result\.hilitedText = text\n/result.hilitedText = hilitedText\n/
glass-selected-comment-weak|Sources/Layout/PanelGlass.swift|s/selectedCommentMixPercent = 50/selectedCommentMixPercent = 0/
glass-appearance-inverted|Sources/Layout/PanelGlass.swift|s/relativeLuminance\(background\.bgr\) < 0\.5 \? \.dark : \.light/relativeLuminance(background.bgr) < 0.5 ? .light : .dark/
glass-fallback-ignores-contrast|Sources/Layout/PanelGlass.swift|s/reduceTransparency \|\| increaseContrast \? \.opaque/reduceTransparency ? .opaque/
glass-view-stays-opaque|Sources/AppKit/CandidatePanelView.swift|s/surface == \.glass \? theme\.forGlass\(\) : theme/theme/
glass-no-clear|Sources/AppKit/CandidatePanelView.swift|s/if surface == \.glass \|\| theme\.skinned \{ context\.cgContext\.clear\(dirtyRect\) \}/_ = dirtyRect/
backdrop-wrong-material|Sources/AppKit/PanelBackdrop.swift|s/view\.material = \.menu/view.material = .sidebar/
backdrop-no-mask|Sources/AppKit/PanelBackdrop.swift|s/view\.maskImage = Self\.maskImage\(radius: radius\)/view.maskImage = nil/
backdrop-content-not-fitted|Sources/AppKit/PanelBackdrop.swift|s/        content\.frame = area\n/        _ = area\n/
backdrop-never-liquid-glass|Sources/AppKit/PanelBackdrop.swift|s/hasLiquidGlass\(\) \? \.liquidGlass : \.visualEffect/.visualEffect/
backdrop-observer-deaf|Sources/AppKit/DisplayOptionsObserver.swift|s/forName: Self\.notification/forName: NSWorkspace.didWakeNotification/
glass-pill-veiled|Sources/Layout/PanelGlass.swift|s/if !builtIn \{/if true {/
look-labels-full-size|Sources/Layout/CandidateLayout.swift|s/static let builtIn = TypeScale\(label: 0\.80, comment: 0\.74\)/static let builtIn = TypeScale()/
look-no-baseline|Sources/AppKit/CandidatePanelView.swift|s/max\(0, font\.ascender\.rounded\(\) - small\.ascender\.rounded\(\)\)/0/
aux-error-keeps-highlight|Sources/Layout/WindowLayout.swift|s/lr\.rows\.isEmpty \|\| input\.auxError \? -1/lr.rows.isEmpty ? -1/
aux-list-not-greyed|Sources/AppKit/CandidatePanelView.swift|s/layout\.candidatesGreyed \? /false ? /
aux-no-error-colour|Sources/AppKit/CandidatePanelView.swift|s/case \.auxError: color = theme\.auxErrorText/case .auxError: color = theme.preeditText/
skin-no-hide-on-caret-line|Sources/Layout/SkinGeometry.swift|s/placement\.reason = \.caretLine/placement.visible = placement.rect.intersection(monitor)/
skin-overlay-takes-clicks|Sources/AppKit/SkinOverlays.swift|s/ignoresMouseEvents = true/ignoresMouseEvents = false/
skin-guard-not-ended|Sources/AppKit/SkinPictures.swift|s/defer \{ crashGuard\.end\(key\.signature\) \}/_ = 0/
skin-keeps-system-shadow|Sources/AppKit/CandidatePanel.swift|s/hasShadow = drawnSkin == nil/hasShadow = true/
skin-ignores-increase-contrast|Sources/AppKit/SkinPictures.swift|s/options\.increaseContrast \? nil : style\.skin/style.skin/
skin-box-not-clickable|Sources/AppKit/CandidatePanelView.swift|s/alpha: 1\.0 \/ 255\)\.setFill/alpha: 0).setFill/
skin-picture-follows-links|Sources/AppKit/SkinPictures.swift|s/O_RDONLY \| O_NOFOLLOW \| /O_RDONLY | /
preedit-corrected-not-faded|Sources/AppKit/CandidatePanelView.swift|s/case \.corrected: color = Self\.faded\(theme\.preeditText\)/case .corrected: color = theme.preeditText/
preedit-corrected-not-struck|Sources/AppKit/CandidatePanelView.swift|s/struckThrough: run\.kind == \.corrected\)/struckThrough: false)/
preedit-no-scroll|Sources/Layout/PreeditLayout.swift|s/if keepRight > clipRight \{/if keepRight > clipRight + 100_000 {/
panel-labels-everywhere|Sources/AppKit/CandidatePanelView.swift|s/if !row\.labelHidden \{/if true {/
panel-button-not-flipped|Sources/AppKit/CandidatePanelView.swift|s/let up = layout\.expandButtonOpen/let up = false/
panel-thumb-stays-top|Sources/Layout/ExpandedLayout.swift|s/\(trackHeight - thumbHeight\) \* CGFloat\(first\)/(trackHeight - thumbHeight) * CGFloat(0)/
panel-no-button|Sources/AppKit/CandidatePanelView.swift|s/chevron\.stroke\(\)/_ = chevron/
panel-thumb-fills-track|Sources/AppKit/CandidatePanelView.swift|s/let thumb = layout\.scrollbarThumbRect/let thumb = layout.scrollbarTrackRect/
mixed-no-pill|Sources/AppKit/CandidatePanelView.swift|s/mixed\.behind\.forEach\(draw\)/_ = mixed.behind/
mixed-no-marks|Sources/AppKit/CandidatePanelView.swift|s/mixed\.over\.forEach\(draw\)/_ = mixed.over/
mixed-pill-text-colour|Sources/Layout/MixedLayout.swift|s/case \.pillText: return hilitedText/case .pillText: return text/
mixed-low-glyphs-cut|Sources/Layout/MixedLayout.swift|s/let height = rowHeight\(measurer, font: font, texts: \[.*?\]\)/let height = measurer.lineHeight(font)/
mixed-marks-stay|Sources/AppKit/CandidatePanel.swift|s/self\.input\.mixed\?\.changed = \[\]/_ = self.input/
mixed-window-not-named|Sources/AppKit/CandidatePanel.swift|s/if accessibilityLabel\(\) != name \{ setAccessibilityLabel\(name\) \}/_ = name/
MUTATIONS

run_one() {
    name="$1"; file="$2"; expr="$3"
    dir="$work/runs/$name"
    mkdir -p "$dir/mac"
    cp -R "$here/.." "$dir/mac/candidate"
    rm -rf "$dir/mac/candidate/Snapshot/golden.orig"
    ln -s "$root/data" "$dir/data"
    target="$dir/mac/candidate/$file"
    cp "$target" "$target.orig"
    perl -0pi -e "$expr" "$target"
    if cmp -s "$target" "$target.orig"; then
        echo "NOT-APPLIED" > "$work/results/$name"
        return
    fi
    rm -f "$target.orig"
    if "$dir/mac/candidate/Snapshot/build_and_test.sh" "$dir/build" > "$dir/log" 2>&1; then
        echo "SURVIVED" > "$work/results/$name"
    elif grep -q "error:" "$dir/log" && ! grep -q "^FAIL " "$dir/log"; then
        echo "DID-NOT-COMPILE" > "$work/results/$name"
    else
        { echo "KILLED"; grep "^FAIL " "$dir/log" | sed 's/^FAIL  //'; } > "$work/results/$name"
    fi
}

count=0
while IFS='|' read -r name file expr; do
    [ -z "$name" ] && continue
    case "$name" in *"$filter"*) ;; *) continue ;; esac
    run_one "$name" "$file" "$expr" < /dev/null &
    count=$((count + 1))
    if [ $((count % 4)) -eq 0 ]; then wait; fi
done < "$work/mutations.txt"
wait

status=0
for result in "$work"/results/*; do
    name="$(basename "$result")"
    first="$(head -1 "$result")"
    if [ "$first" = "KILLED" ]; then
        echo "KILLED    $name: $(tail -n +2 "$result" | tr '\n' ';' | cut -c1-230)"
    else
        echo "$first  $name"
        status=1
    fi
done
exit $status
