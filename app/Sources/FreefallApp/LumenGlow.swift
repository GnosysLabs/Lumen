import SwiftUI

/// Lumen's light on black: a violet glow rising from below with a few specks,
/// for the command window and the Settings sidebar. Decorative only.
struct LumenGlow: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            func c(_ hex: UInt32, _ a: Double = 1) -> Color { Color(nsColor: NSColor(hex: hex)).opacity(a) }
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(c(0x000000)))
            // Wide haze, then a brighter core, both off to the right like a light just arrived.
            let core = CGPoint(x: w * 0.70, y: h * 0.78)
            for (r, stops) in [(max(w, h) * 0.95, [c(0x5B21B6, 0.55), c(0x2E1366, 0.25), c(0x000000, 0)]),
                               (h * 0.75, [c(0x8B5CF6, 0.75), c(0x6D28D9, 0.25), c(0x000000, 0)]),
                               (h * 0.22, [c(0xF5F0FF, 0.95), c(0xB69CFF, 0.55), c(0x8B5CF6, 0)])] {
                ctx.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .radialGradient(Gradient(colors: stops), center: core, startRadius: 0, endRadius: r))
            }
            // A soft second light at the far left keeps the band from feeling lopsided.
            ctx.fill(Path(CGRect(origin: .zero, size: size)),
                     with: .radialGradient(Gradient(colors: [c(0x7C3AED, 0.30), c(0x000000, 0)]),
                                           center: CGPoint(x: w * 0.08, y: h * 1.05), startRadius: 0, endRadius: h * 0.9))
            for (x, y, r, a) in [(0.18, 0.30, 1.2, 0.55), (0.33, 0.55, 0.9, 0.4), (0.47, 0.22, 1.4, 0.7),
                                 (0.58, 0.48, 1.0, 0.5), (0.83, 0.28, 1.3, 0.65), (0.91, 0.58, 0.9, 0.45),
                                 (0.64, 0.12, 0.8, 0.35), (0.26, 0.76, 1.0, 0.35)] as [(CGFloat, CGFloat, CGFloat, Double)] {
                ctx.fill(Path(ellipseIn: CGRect(x: x * w - r, y: y * h - r, width: r * 2, height: r * 2)),
                         with: .color(c(0xE9DEFF, a)))
            }
        }
        .accessibilityHidden(true)
    }
}

/// The onboarding hero band: black at the top, violet light at the horizon.
/// Its stops are OB.skyDark, which the contrast test checks against hero text.
struct LumenSky: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: OB.skyDark.map { Color(nsColor: NSColor(hex: $0)) }, startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Color(nsColor: NSColor(hex: 0x8B5CF6)).opacity(0.45), .clear],
                           center: UnitPoint(x: 0.5, y: 1.15), startRadius: 0, endRadius: 420)
        }
        .accessibilityHidden(true)
    }
}
