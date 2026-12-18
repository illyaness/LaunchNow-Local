// Used only by the standalone preview build on the macOS 15 SDK.
import AppKit
import SwiftUI

extension Font {
    static var `default`: Font { .body }
}

extension Color {
    // Match the light and dark variants of FoundaryColor.colorset.
    static var foundary: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(white: 0.4, alpha: 0.7) : .white
        })
    }
}

enum PreviewGlassStyle { case clear }

extension View {
    func glassEffect(_ style: PreviewGlassStyle, in shape: RoundedRectangle) -> some View {
        background {
            PreviewGlass(radius: shape.cornerSize.width)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

// The command line SDK predates SwiftUI's glassEffect. Use AppKit's public
// NSGlassEffectView when present, without linking a new SDK into the preview.
private struct PreviewGlass: NSViewRepresentable {
    let radius: CGFloat

    func makeNSView(context: Context) -> NSView {
        if let type = NSClassFromString("NSGlassEffectView") as? NSView.Type {
            let view = type.init()
            if view.responds(to: NSSelectorFromString("setStyle:")) {
                view.setValue(1, forKey: "style") // NSGlassEffectViewStyleClear
            }
            return view
        }
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if view.responds(to: NSSelectorFromString("setCornerRadius:")) {
            view.setValue(radius, forKey: "cornerRadius")
        } else {
            view.layer?.cornerRadius = radius
        }
    }
}
