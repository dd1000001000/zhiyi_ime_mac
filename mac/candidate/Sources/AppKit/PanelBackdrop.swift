// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The content view of the candidate window and of the indicator panel: it holds the view that draws
// (the content) and puts a material behind it when the window is glass.
//
//   macOS 26 and later   NSGlassEffectView, style .regular, the content as its content view
//   macOS 14 and 15      NSVisualEffectView, material .menu, behind the window, always active, the
//                        content as its subview; its corners are cut by a stretchable mask image
//   opaque               no material: the content is the only subview (today's drawing)
//
// The container and its hosts are made once, with the panel; changing between the three only moves
// the content from one host to another (the display options changed), never per keystroke. The
// content always has the size of the container. Neither material is verified on macOS 14, 15 or 26:
// this was made against the headers of the macOS 27 SDK and run on macOS 27 only.

import AppKit
import Foundation

@MainActor
final class PanelBackdrop: NSView {
    /// What lies behind the content.
    enum Material: Equatable {
        case none
        case visualEffect
        case liquidGlass
    }

    /// The view that draws; `CandidatePanelView`, or the box of the indicator.
    let content: NSView
    private(set) var material = Material.none
    /// Whether this system has `NSGlassEffectView` (and this Xcode knows it). Tests replace it to
    /// walk the macOS 14 / 15 path on a newer system.
    var hasLiquidGlass: () -> Bool = { PanelBackdrop.systemHasLiquidGlass }

    /// The corner radius of the material.
    private(set) var radius = PanelGlass.cornerRadius
    private var effectView: NSVisualEffectView?
    /// An `NSGlassEffectView`; held as `NSView` so that the property needs no availability.
    private var glassView: NSView?

    static var systemHasLiquidGlass: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) { return true }
        #endif
        return false
    }

    init(content: NSView) {
        self.content = content
        super.init(frame: .zero)
        autoresizesSubviews = false
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Puts the material of `surface` behind the content: `.opaque` none, `.glass` the glass of this
    /// system, with corners of `radius`. Does nothing when it already is so.
    func apply(surface: PanelSurface, radius: CGFloat = PanelGlass.cornerRadius) {
        if radius != self.radius {
            self.radius = radius
            effectView?.maskImage = Self.maskImage(radius: radius)
            #if compiler(>=6.2)
            if #available(macOS 26.0, *), let glass = glassView as? NSGlassEffectView { glass.cornerRadius = radius }
            #endif
        }
        let wanted: Material
        switch surface {
        case .opaque: wanted = .none
        case .glass: wanted = hasLiquidGlass() ? .liquidGlass : .visualEffect
        }
        guard wanted != material else { return }
        material = wanted
        releaseContent()
        switch wanted {
        case .none: addSubview(content)
        case .visualEffect: visualEffect().addSubview(content)
        case .liquidGlass: attachToGlass()
        }
        effectView?.isHidden = wanted != .visualEffect
        glassView?.isHidden = wanted != .liquidGlass
        fit()
    }

    // MARK: Layout

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        fit()
    }

    /// The hosts and the content have the size of the container: whatever order the panel and its
    /// content were resized in, the view that draws is never smaller or larger than the window.
    private func fit() {
        let area = CGRect(origin: .zero, size: bounds.size)
        effectView?.frame = area
        glassView?.frame = area
        content.frame = area
    }

    // MARK: Hosts

    /// Takes the content out of whatever holds it.
    private func releaseContent() {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), let glass = glassView as? NSGlassEffectView, glass.contentView === content {
            glass.contentView = nil
        }
        #endif
        content.removeFromSuperview()
    }

    private func visualEffect() -> NSVisualEffectView {
        if let effectView { return effectView }
        let view = NSVisualEffectView(frame: bounds)
        view.material = .menu
        view.blendingMode = .behindWindow
        view.state = .active
        view.maskImage = Self.maskImage(radius: radius)
        view.autoresizesSubviews = false
        addSubview(view)
        effectView = view
        return view
    }

    private func attachToGlass() {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let view: NSGlassEffectView
            if let existing = glassView as? NSGlassEffectView {
                view = existing
            } else {
                view = NSGlassEffectView(frame: bounds)
                view.style = .regular
                view.cornerRadius = radius
                addSubview(view)
                glassView = view
            }
            view.contentView = content
        }
        #endif
    }

    /// The system appearance the colours of the theme are made for, which the glass window takes
    /// instead of the system's: light material for a light theme, dark for a dark one.
    static func appearance(for theme: Theme) -> NSAppearance? {
        NSAppearance(named: theme.appearance == .dark ? .darkAqua : .aqua)
    }

    /// A rounded rectangle that stretches: the corners keep their radius at any size, so the mask
    /// is made once and survives the window changing its size with every keystroke.
    static func maskImage(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}
