// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The two windows around a skinned candidate box: the shadow and the decorations behind it, and
// the decorations in front of it. Child windows of the candidate panel that take no mouse event
// and never the focus. What they show and where is Sources/Layout/SkinGeometry.swift.

import AppKit
import Foundation

/// A click-through window that shows one picture.
@MainActor
final class SkinOverlayPanel: NSPanel {
    /// What the picture shown depends on, relative to the box: moving the box only moves it.
    var key: [CGFloat] = []

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        worksWhenModal = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        animationBehavior = .none
        // As the candidate panel (the reason for `.transient` is there).
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let view = NSView(frame: .zero)
        view.wantsLayer = true
        view.layer?.contentsGravity = .resize
        contentView = view
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(_ image: CGImage, scale: CGFloat) {
        guard let layer = contentView?.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contentsScale = scale
        layer.contents = image
        CATransaction.commit()
    }
}

@MainActor
final class SkinOverlays {
    private(set) var back: SkinOverlayPanel?
    private(set) var front: SkinOverlayPanel?

    /// Shows the layers around `parent`, which is on screen.
    func show(around parent: NSWindow, skin: SkinLook, pictures: SkinPictures, scale: CGFloat, monitor: CGRect,
              aboveCaret: Bool, caret: CGRect?, cornerRadius: CGFloat) {
        let frame = parent.frame
        let around = skinSurroundings(skin, frame: frame, scale: scale, aboveCaret: aboveCaret, caret: caret,
                                      monitor: monitor)
        let radius = cornerRadius * scale
        pictures.firstDraw(.overlay, scale: scale) {
            back = update(back, .back, parent: parent, skin: skin, pictures: pictures, around: around,
                          scale: scale, radius: radius)
            front = update(front, .top, parent: parent, skin: skin, pictures: pictures, around: around,
                           scale: scale, radius: radius)
        }
    }

    func hide() {
        for panel in [back, front] {
            guard let panel else { continue }
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
    }

    /// Forgets the pictures: they are another skin's.
    func invalidate() {
        back?.key = []
        front?.key = []
    }

    private func update(_ existing: SkinOverlayPanel?, _ layer: SkinLayer, parent: NSWindow, skin: SkinLook,
                        pictures: SkinPictures, around: SkinSurroundings, scale: CGFloat,
                        radius: CGFloat) -> SkinOverlayPanel? {
        func hidden() -> SkinOverlayPanel? {
            existing?.parent?.removeChildWindow(existing!)
            existing?.orderOut(nil)
            return existing
        }
        guard let bounds = skinLayerBounds(skin, placements: around.placements, layer: layer, box: around.box,
                                           scale: scale, monitor: around.monitor) else { return hidden() }
        var key = [scale, around.box.width, around.box.height, radius,
                   bounds.minX, bounds.minY, bounds.width, bounds.height]
        for placement in around.placements where placement.shown && skin.decorations[placement.index].layer == layer {
            key += [CGFloat(placement.index), placement.rect.minX, placement.rect.minY,
                    placement.rect.width, placement.rect.height]
        }
        let panel = existing ?? SkinOverlayPanel()
        if panel.key != key {
            guard let made = pictures.layer(layer, of: skin, placements: around.placements, box: around.box,
                                            scale: scale, monitor: around.monitor, cornerRadius: radius) else {
                panel.key = []
                return hidden() ?? panel
            }
            panel.show(made.image, scale: scale)
            panel.key = key
        }
        panel.level = parent.level
        panel.setFrame(skinScreenRect(bounds, box: parent.frame, scale: scale), display: true)
        if panel.parent !== parent {
            panel.parent?.removeChildWindow(panel)
            parent.addChildWindow(panel, ordered: layer == .back ? .below : .above)
        }
        return panel
    }
}
