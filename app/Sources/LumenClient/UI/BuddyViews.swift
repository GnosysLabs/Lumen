import AppKit
import SwiftUI

/// Lumen's pointer: a soul of light. No edges, nothing outlined: an aura, an
/// iridescent mist of pearl colours slowly turning inside it, a white-hot
/// core lit a little from above so it reads as a sphere, and motes rising off
/// it like embers. All of it is added light (plusLighter), so it glows over
/// any background. The core is the click point; the view is centred on it.
public struct BuddyView: View {
    public let state: BuddyState
    public var micLevel: Double = 0
    public var time: Double = 0
    public var breath: Double = 0
    public var burst: Double? = nil  // seconds since a done burst started

    public init(state: BuddyState, micLevel: Double = 0, time: Double = 0, breath: Double = 0, burst: Double? = nil) {
        self.state = state
        self.micLevel = micLevel
        self.time = time
        self.breath = breath
        self.burst = burst
    }

    /// Mother-of-pearl: rose, lilac, ice, mint, champagne.
    static let pearl: [NSColor] = [
        NSColor(red: 1.00, green: 0.78, blue: 0.90, alpha: 1), NSColor(red: 0.82, green: 0.76, blue: 1.00, alpha: 1),
        NSColor(red: 0.72, green: 0.90, blue: 1.00, alpha: 1), NSColor(red: 0.76, green: 1.00, blue: 0.90, alpha: 1),
        NSColor(red: 1.00, green: 0.93, blue: 0.78, alpha: 1),
    ]

    /// 0 while the mic hears quiet, 1 while you speak.
    var speaking: Double { state == .listening ? min(1, max(0, (micLevel - 0.06) / 0.14)) : 0 }

    /// The colour the soul takes on (Theme.StateColor); nil keeps it pearl.
    /// Listening turns from blue to green as you speak.
    var tint: NSColor? {
        let C = Theme.StateColor.self
        if state == .listening { return C.listening.blended(withFraction: speaking, of: C.hearing) ?? C.hearing }
        return C.of(state)
    }

    /// How strongly it burns.
    var energy: Double {
        switch state {
        case .working: return 1.15
        case .thinking: return 1.0 + 0.08 * sin(time * 5)
        case .listening: return 0.95 + 0.45 * micLevel
        case .idle, .done: return 0.85
        default: return 0.9
        }
    }

    public var body: some View {
        let t = Theme.Motion.reduce ? 0 : time
        let tint = self.tint
        // Each mist colour leans toward the state's colour, keeping a pearl
        // sheen; idle (no state colour) is white with only a hint of pearl.
        let mist: [Color] = Self.pearl.map { c in
            Color(nsColor: c.blended(withFraction: tint == nil ? 0.85 : 0.9, of: tint ?? .white) ?? c)
        }
        let aura = Color(nsColor: tint ?? .white)
        // Deeper versions of the same colours for the ordinary-paint veil:
        // a soft neutral grey when idle, so white still reads on a white page.
        let deepBase = tint ?? NSColor(white: 0.55, alpha: 1)
        let deep = Color(nsColor: deepBase)
        let deepMist: [Color] = Self.pearl.map { c in
            let sat = c.usingColorSpace(.deviceRGB).map {
                NSColor(hue: $0.hueComponent, saturation: min(1, $0.saturationComponent * 2.4 + 0.15),
                        brightness: $0.brightnessComponent * 0.92, alpha: 1)
            } ?? c
            return Color(nsColor: sat.blended(withFraction: 0.88, of: tint ?? NSColor(white: 0.6, alpha: 1)) ?? sat)
        }
        // The hot heart: white when pearl, the state's colour lightened otherwise,
        // so a state reads as its colour and not as white with a coloured rim.
        let heart = Color(nsColor: tint.flatMap { NSColor.white.blended(withFraction: 0.55, of: $0) } ?? .white)
        let k = CGFloat(energy * (1 + 0.05 * breath))
        let spin = state == .thinking ? 1.8 : 1.0
        let burst = self.burst
        Canvas { ctx, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            // Gaussian falloff in many steps: no hard edge, no visible rings.
            func glow(_ p: CGPoint, _ r: CGFloat, _ color: Color, _ a: Double) {
                guard a > 0.002, r > 0 else { return }
                let stops: [Gradient.Stop] = (0...16).map { i in
                    let x = Double(i) / 16
                    return .init(color: color.opacity(a * exp(-x * x * 5.2) * (1 - x)), location: x)
                }
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)),
                         with: .radialGradient(Gradient(stops: stops), center: p, startRadius: 0, endRadius: r))
            }
            // Pass 1, ordinary paint: a faint coloured veil, so the soul still
            // reads on a white page where added light would vanish.
            glow(c, 22 * k, deep, tint == nil ? 0.20 : 0.30)
            for (i, col) in deepMist.enumerated() {
                let ph = Double(i) * 1.2566
                let sp = (0.45 + 0.13 * Double(i)) * spin
                let rr = 4.0 + 1.6 * sin(t * 0.6 + ph * 1.7)
                let p = CGPoint(x: c.x + rr * cos(t * sp + ph + 0.6), y: c.y + rr * 0.85 * sin(t * sp * 1.13 + ph + 0.6))
                glow(p, 10 * k, col, 0.13)
            }
            // Pass 2, added light.
            ctx.blendMode = .plusLighter
            glow(c, 36 * k, aura, tint == nil ? 0.14 : 0.2)
            glow(c, 20 * k, aura, tint == nil ? 0.18 : 0.26)
            // Iridescent mist, each wisp on its own slow orbit.
            for (i, col) in mist.enumerated() {
                let ph = Double(i) * 1.2566
                let sp = (0.45 + 0.13 * Double(i)) * spin
                let rr = 3.2 + 1.5 * sin(t * 0.6 + ph * 1.7)
                let p = CGPoint(x: c.x + rr * cos(t * sp + ph), y: c.y + rr * 0.85 * sin(t * sp * 1.13 + ph))
                glow(p, 10 * k, col, 0.2)
            }
            // A cooler sheen low on the right, so the light has a far side.
            glow(CGPoint(x: c.x + 2.4, y: c.y + 2.8), 7 * k, mist[2], 0.22)
            // The body of the sphere, lit from above, then its white-hot heart
            // and a glint where the light catches it.
            glow(CGPoint(x: c.x - 0.5, y: c.y - 0.7), 8 * k, heart, 0.22)
            glow(CGPoint(x: c.x - 0.4, y: c.y - 0.6), 5.0, heart, 0.5)
            glow(CGPoint(x: c.x - 1.6, y: c.y - 2.0), 2.2, .white, 0.28)
            // Motes rising off it and fading, like embers.
            for i in 0..<8 {
                let life = (t * 0.22 + Double(i) / 8).truncatingRemainder(dividingBy: 1)
                let ang = Double(i) * 2.39996 + 0.5 * sin(t * 0.37 + Double(i))
                let dist = (5 + life * 16) * Double(k)
                let p = CGPoint(x: c.x + dist * cos(ang), y: c.y + dist * sin(ang) * 0.8 - life * 7)
                glow(p, 2.2 - 0.7 * life, mist[i % mist.count], 0.7 * sin(life * .pi))
            }
            // Done: a soft breath of light outward.
            if let b = burst, b < 0.9 {
                let q = b / 0.9
                glow(c, (12 + 30 * q) * k, heart, 0.3 * (1 - q))
            }
        }
        .frame(width: 90, height: 90)
        .frame(width: 28, height: 28)
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: Theme.Duration.slow), value: state)
        .accessibilityHidden(true)
    }
}

extension BuddyState {
    var usesCanopy: Bool { !(self == .waiting || self == .paused || self == .error) }
}

/// A light band sweeping across at 115 degrees every 1.1 s.
struct ShimmerBand: View {
    let time: Double
    var body: some View {
        let phase: Double = time.truncatingRemainder(dividingBy: 1.1) / 1.1
        let colors: [Color] = [Color.clear, Color.white.opacity(0.8), Theme.Palette.sky.opacity(0.5), Color.clear]
        let x: CGFloat = -24 + 48 * CGFloat(phase)
        return LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
            .frame(width: 14, height: 48)
            .rotationEffect(.degrees(25))
            .offset(x: x)
            .frame(width: 28, height: 28)
    }
}

/// Capsule under the buddy: state dot, word, stop button.
public struct LabelPill: View {
    public let state: BuddyState
    public let text: String
    public var time: Double = 0
    public var onStop: () -> Void

    public init(state: BuddyState, text: String, time: Double = 0, onStop: @escaping () -> Void) {
        self.state = state
        self.text = text
        self.time = time
        self.onStop = onStop
    }

    public var body: some View {
        HStack(spacing: 7) {
            Circle().fill(state.dot).frame(width: 6, height: 6)
                .opacity(state == .listening ? 0.55 + 0.45 * cos(2 * .pi * time / 1.2) : 1)
            labelText
            Button(action: onStop) {
                ZStack {
                    Circle().fill(Theme.Palette.ink.opacity(0.10))
                    RoundedRectangle(cornerRadius: 1.5).fill(Theme.Palette.ink).frame(width: 7, height: 7)
                }
                .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop task")
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(height: 26)
        .floatingSurface(Capsule(), material: .ultraThinMaterial)
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Lumen, \(text)")
    }

    @ViewBuilder var labelText: some View {
        let t = Text(text).font(Theme.Typography.label).foregroundStyle(Theme.Palette.ink)
        if state == .thinking && !Theme.Motion.reduce {
            let phase = time.truncatingRemainder(dividingBy: 1.1) / 1.1
            t.overlay(
                LinearGradient(stops: [.init(color: .clear, location: max(0, phase - 0.25)),
                                       .init(color: Theme.Palette.sky, location: phase),
                                       .init(color: .clear, location: min(1, phase + 0.25))],
                               startPoint: .leading, endPoint: .trailing)
                    .mask(t)
            )
        } else {
            t.contentTransition(.interpolate)
        }
    }
}

/// A request for permission. The timer cancels the action if it expires.
public struct ConfirmPill: View {
    public let summary: String
    public let remaining: Double
    public let total: Double
    public var hovering = false
    public var onApprove: () -> Void
    public var onCancel: () -> Void

    public init(summary: String, remaining: Double, total: Double, hovering: Bool = false,
                onApprove: @escaping () -> Void, onCancel: @escaping () -> Void)
    {
        self.summary = summary
        self.remaining = remaining
        self.total = total
        self.hovering = hovering
        self.onApprove = onApprove
        self.onCancel = onCancel
    }

    static func question(for summary: String) -> String {
        switch summary.split(separator: " ").first {
        case "type": return "Allow Lumen to type?"
        case "press": return "Allow Lumen to press these keys?"
        case "click", "double": return "Allow Lumen to click?"
        case "open": return "Allow Lumen to open this?"
        default: return "Allow Lumen to do this?"
        }
    }

    public var body: some View {
        let secs = Int(remaining.rounded(.up))
        let detail = summary.hasPrefix("type ") ? String(summary.dropFirst(5)) : summary
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill").foregroundStyle(Theme.Palette.holdDeep)
                Text(Self.question(for: summary)).font(Theme.Typography.headline)
                Spacer()
                Text(hovering ? "Timer paused" : "Cancels in \(secs)s")
                    .font(Theme.Typography.callout.monospacedDigit()).foregroundStyle(Theme.Palette.ink2)
            }
            ViewThatFits(in: .vertical) {
                Text(verbatim: detail).fixedSize(horizontal: false, vertical: true)
                ScrollView { Text(verbatim: detail).frame(maxWidth: .infinity, alignment: .leading) }
            }
            .font(Theme.Typography.callout)
            .frame(maxWidth: .infinity, maxHeight: 70, alignment: .topLeading)
            .padding(9)
            .background(Theme.Palette.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            HStack(spacing: 10) {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Allow", action: onApprove)
                    .buttonStyle(.borderedProminent).tint(Theme.Palette.canopy)
            }
            .controlSize(.large)
        }
        .foregroundStyle(Theme.Palette.ink)
        .padding(14)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
        .floatingSurface(RoundedRectangle(cornerRadius: 18), material: .ultraThinMaterial)
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Cancel", onCancel)
        .accessibilityAction(named: "Allow", onApprove)
    }
}

struct PillTextButton: ButtonStyle {
    let color: Color
    let filled: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.Typography.label)
            .foregroundStyle(color)
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background(Capsule().fill(filled ? Theme.Palette.ink.opacity(configuration.isPressed ? 0.14 : 0.07) : .clear))
            .contentShape(Capsule())
    }
}

/// Rounded bubble with a tail toward the buddy.
public struct BubbleShape: Shape {
    public var tailOnLeft: Bool
    public func path(in r: CGRect) -> Path {
        let tail: CGFloat = 8
        let rect = CGRect(x: tailOnLeft ? r.minX + tail : r.minX, y: r.minY, width: r.width - tail, height: r.height)
        var p = Path(roundedRect: rect, cornerRadius: min(Theme.Radius.bubble, rect.height / 2), style: .continuous)
        let cy = r.midY
        if tailOnLeft {
            p.move(to: CGPoint(x: rect.minX + 1, y: cy - 5))
            p.addQuadCurve(to: CGPoint(x: r.minX, y: cy), control: CGPoint(x: rect.minX - 2, y: cy - 1))
            p.addQuadCurve(to: CGPoint(x: rect.minX + 1, y: cy + 5), control: CGPoint(x: rect.minX - 2, y: cy + 1))
        } else {
            p.move(to: CGPoint(x: rect.maxX - 1, y: cy - 5))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: cy), control: CGPoint(x: rect.maxX + 2, y: cy - 1))
            p.addQuadCurve(to: CGPoint(x: rect.maxX - 1, y: cy + 5), control: CGPoint(x: rect.maxX + 2, y: cy + 1))
        }
        return p
    }
}

public struct SpeechBubble: View {
    public let bubble: BuddyModel.Bubble
    public let time: Double
    public let tailOnLeft: Bool

    public var body: some View {
        let shown = String(bubble.text.prefix(bubble.visible(at: time)))
        HStack(spacing: 1) {
            Text(shown)
                .font(Theme.Typography.bubble)
                .foregroundStyle(bubble.style == .transcript ? Theme.Palette.ink2 : Theme.Palette.ink)
            if bubble.style == .transcript {
                Rectangle().fill(Theme.Palette.canopy).frame(width: 1.5, height: 15)
                    .opacity(time.truncatingRemainder(dividingBy: 1) < 0.5 ? 1 : 0)
            }
        }
        .lineLimit(4)
        .frame(maxWidth: 240 - 24, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 9)
        .padding(.leading, 12 + (tailOnLeft ? 8 : 0))
        .padding(.trailing, 12 + (tailOnLeft ? 0 : 8))
        .floatingSurface(BubbleShape(tailOnLeft: tailOnLeft), material: .regularMaterial)
        .opacity(bubble.opacity(at: time))
        .offset(y: -4 * (1 - bubble.opacity(at: time)))
        .accessibilityHidden(true)
    }
}
