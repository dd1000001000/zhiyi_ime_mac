// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The glassy look of the window. General > Settings window theme says light, dark or the system's
// (WindowLook); both are translucent, "glassy light" and "glassy dark". The window is a blurred
// material over what is behind it, the sidebar keeps the system's own sidebar material, the pages
// are grouped forms on top of it (their cards are the system's, which stay readable on any
// material), and from macOS 26 the page is a floating tile of Liquid Glass.
//
//   macOS 26 and later  material window, system sidebar, the page a floating glass tile (GlassPane)
//   macOS 15            material window (containerBackground), system sidebar
//   macOS 14            the window made see-through and an NSVisualEffectView behind it
//   Reduce Transparency the system's opaque window colour, as before this look existed. It follows
//                       the system's switch while the window is open (Core/ReduceTransparency.swift).
//
// The macOS 14, 15 and 26 paths have not been seen on those systems (README.md "Glassy window").

import AppKit
import SwiftUI

extension ReduceTransparency {
    /// The system's switch, as NSWorkspace reports it and as it changes.
    static let system = ReduceTransparency(
        read: { NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency },
        center: NSWorkspace.shared.notificationCenter,
        name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
}

private struct GlassReducedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while the user asks for less transparency: every part of the glassy look then draws what
    /// it drew before. Set by `glassWindow()` for everything in the window.
    var glassReduced: Bool {
        get { self[GlassReducedKey.self] }
        set { self[GlassReducedKey.self] = newValue }
    }
}

/// The window's background: see-through and blurred, or the system's window colour when reduced. The
/// content is the same view in both cases (its state is not lost when the system's switch turns).
struct GlassWindowStyle: ViewModifier {
    @ObservedObject private var transparency = ReduceTransparency.system

    func body(content: Content) -> some View {
        styled(content, reduced: transparency.isReduced)
    }

    /// Not a ViewBuilder on purpose: an availability check inside one makes the compiler ask the
    /// builder for buildLimitedAvailability, which SwiftUI's does not have (an error at a macOS 15
    /// target). The system is the same for the whole run, so the type erasure costs nothing.
    private func styled(_ content: Content, reduced: Bool) -> AnyView {
        if #available(macOS 15.0, *) {
            return AnyView(
                content
                    .containerBackground(for: .window) {
                        if reduced {
                            Color(nsColor: .windowBackgroundColor)
                        } else {
                            Rectangle().fill(.thinMaterial)
                        }
                    }
                    .environment(\.glassReduced, reduced))
        } else {
            return AnyView(
                content
                    .background {
                        ZStack {
                            if !reduced { WindowVibrancy().ignoresSafeArea() }
                            WindowTransparency(clear: !reduced)
                        }
                    }
                    .environment(\.glassReduced, reduced))
        }
    }
}

/// macOS 14, which has no containerBackground: an NSVisualEffectView blurs what is behind the window.
struct WindowVibrancy: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// macOS 14: the window itself is made see-through for the vibrancy behind its content, and made
/// opaque again (the system's window colour) when it is not wanted any more.
struct WindowTransparency: NSViewRepresentable {
    let clear: Bool

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let clear = clear
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.isOpaque = !clear
            window.backgroundColor = clear ? .clear : .windowBackgroundColor
        }
    }
}

/// Behind a page's form: the grouped cards of the system darken the page in the light look, which
/// makes it muddy on a colourful background, so the light look gets a veil of white under them.
struct GlassPageBackdrop: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.glassReduced) private var reduced

    var body: some View {
        (scheme == .light && !reduced ? Color.white.opacity(0.25) : Color.clear).ignoresSafeArea()
    }
}

struct GlassPageStyle: ViewModifier {
    @Environment(\.glassReduced) private var reduced

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(reduced ? .automatic : .hidden)
            .background(GlassPageBackdrop())
    }
}

/// The detail column: a floating tile of Liquid Glass on macOS 26 and later, as it is before
/// elsewhere and when reduced.
struct GlassPane<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            LiquidGlassTile(content: content)
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

#if compiler(>=6.2)
@available(macOS 26.0, *)
private struct LiquidGlassTile<Content: View>: View {
    @Environment(\.glassReduced) private var reduced
    let content: () -> Content

    var body: some View {
        // The same views in both states: reduced, the tile has no radius, no margin and no glass.
        let shape = RoundedRectangle(cornerRadius: reduced ? 0 : 24, style: .continuous)
        content()
            .clipShape(shape)
            .glassEffect(reduced ? .identity : .regular, in: shape)
            .padding([.trailing, .bottom], reduced ? 0 : 10)
    }
}
#endif

extension View {
    func glassWindow() -> some View { modifier(GlassWindowStyle()) }
    func glassPage() -> some View { modifier(GlassPageStyle()) }
}
