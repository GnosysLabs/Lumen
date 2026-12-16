import AppKit
import LumenClient
import LumenCore
import SwiftUI

// Decorative art for the onboarding hero band (720 x 168) and the welcome.
// One visual language: Lumen is a point of light rising over a lit horizon;
// everything else is dark frosted glass with a hairline of light on its
// edge, joined by threads of light. All of it is hidden from VoiceOver;
// every fact it shows is also in text.

private func hex(_ v: UInt32, _ a: Double = 1) -> Color { Color(nsColor: NSColor(hex: v)).opacity(a) }
private let ink = hex(0xF5F3FA)
private let ink2 = hex(0xA9A3B8)
private let violet = hex(0x8B5CF6)
private let lilac = hex(0xC4B5FD)
private let mint = hex(0x4FD39A)

// MARK: - Materials

/// Dark frosted glass: a faint top sheen, a hairline that is brighter where
/// the light comes from, and a deep soft shadow.
private struct Glass: ViewModifier {
    var radius: CGFloat = 14
    var lit = false
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(
                shape.fill(hex(0x0D0A15, 0.78))
                    .overlay(shape.fill(LinearGradient(colors: [.white.opacity(0.09), .white.opacity(0.015)],
                                                       startPoint: .top, endPoint: .bottom)))
            )
            .overlay(
                shape.strokeBorder(LinearGradient(colors: lit ? [lilac.opacity(0.95), violet.opacity(0.55)]
                                                              : [.white.opacity(0.30), .white.opacity(0.05)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing),
                                   lineWidth: lit ? 1.4 : 1)
            )
            .shadow(color: lit ? violet.opacity(0.55) : .clear, radius: 16)
            .shadow(color: .black.opacity(0.55), radius: 22, y: 14)
    }
}

private extension View {
    func glass(_ radius: CGFloat = 14, lit: Bool = false) -> some View { modifier(Glass(radius: radius, lit: lit)) }
}

/// The lit edge of a dark world, seen from just above: a wide arc of light
/// with an atmosphere glowing over it. `y` is where its crest sits.
struct Horizon: View {
    var crest: CGFloat
    var width: CGFloat
    var bright: Double = 1
    /// Larger is flatter.
    var flat: CGFloat = 2.6
    /// Height of the world as a share of its width: deep enough that its far edge stays out of view.
    var depth: CGFloat = 0.42
    var body: some View {
        let w = width * flat, h = w * depth
        let arc = Ellipse().frame(width: w, height: h).offset(y: crest + h / 2)
        ZStack {
            // Atmosphere: violet light hanging over the crest, fading to nothing
            // in every direction (a circle's gradient, squashed: no hard edge).
            Circle().fill(RadialGradient(colors: [violet.opacity(0.6 * bright), hex(0x4C1D95, 0.25 * bright), .clear],
                                         center: .center, startRadius: 0, endRadius: width * 0.3))
                .frame(width: width * 0.6, height: width * 0.6)
                .scaleEffect(x: 2.2, y: 0.55)
                .offset(y: crest)
            // The dark world.
            arc.foregroundStyle(LinearGradient(colors: [hex(0x0B0614), .black], startPoint: .top, endPoint: .bottom))
            // Its rim: a wide glow, then a fine bright line, brightest at the crest.
            Ellipse().stroke(violet.opacity(0.75 * bright), lineWidth: 6).blur(radius: 12)
                .frame(width: w, height: h).offset(y: crest + h / 2)
            Ellipse().stroke(AngularGradient(colors: [.clear, lilac.opacity(0.35), .white, lilac.opacity(0.35), .clear,
                                                      .clear, .clear, .clear],
                                             center: .center, startAngle: .degrees(180), endAngle: .degrees(540)),
                             lineWidth: 1.3)
                .frame(width: w, height: h).offset(y: crest + h / 2)
        }
        .frame(width: width)
        .allowsHitTesting(false)
    }
}

/// A few faint, fixed stars. Same field every time.
struct StarField: View {
    var count = 34
    var body: some View {
        Canvas { ctx, size in
            var seed: UInt64 = 0x9E3779B97F4A7C15
            func next() -> Double {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return Double(seed >> 11) / Double(1 << 53)
            }
            for _ in 0..<count {
                let p = CGPoint(x: next() * size.width, y: next() * size.height * 0.75)
                let r = 0.4 + next() * 0.9
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                         with: .color(hex(0xE9DEFF, 0.15 + next() * 0.5)))
            }
        }
        .allowsHitTesting(false)
    }
}

/// Lumen's light, larger than life: a bloom behind the live companion.
struct LumenLight: View {
    var state: BuddyState = .idle
    var scale: CGFloat = 2
    var mic: Double = 0
    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [lilac.opacity(0.45), violet.opacity(0.18), .clear],
                                         center: .center, startRadius: 0, endRadius: 26 * scale))
                .frame(width: 52 * scale, height: 52 * scale)
            BuddyView(state: state, micLevel: mic).scaleEffect(scale)
        }
    }
}

/// A thread of light from `a` to `b`, bowed by `bend`; brighter when `lit`.
private struct Thread: View {
    let a: CGPoint
    let b: CGPoint
    var bend: CGFloat = 0
    var lit = false
    var body: some View {
        let path = Path { p in
            p.move(to: a)
            p.addQuadCurve(to: b, control: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 + bend))
        }
        let colors: [Color] = lit ? [lilac.opacity(0.0), lilac, .white, lilac.opacity(0.2)]
                                  : [.white.opacity(0.0), .white.opacity(0.22), .white.opacity(0.06)]
        ZStack {
            if lit { path.stroke(violet.opacity(0.7), lineWidth: 3).blur(radius: 5) }
            path.stroke(LinearGradient(colors: colors, startPoint: UnitPoint(x: a.x / 720, y: 0.5),
                                       endPoint: UnitPoint(x: b.x / 720, y: 0.5)),
                        style: StrokeStyle(lineWidth: lit ? 1.4 : 1, lineCap: .round))
        }
        .allowsHitTesting(false)
    }
}

/// A physical-looking key: a lit top face on a darker skirt.
private struct GlassKey: View {
    let label: String
    var width: CGFloat = 58
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 11, style: .continuous).fill(hex(0x08060C))
                .offset(y: 4)
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(LinearGradient(colors: [hex(0x2C2638), hex(0x16121E)], startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.03)],
                                                 startPoint: .top, endPoint: .bottom), lineWidth: 1))
            Text(label).font(.system(size: 15, weight: .medium, design: .rounded)).foregroundStyle(ink)
                .offset(y: -1)
        }
        .frame(width: width, height: 44)
        .shadow(color: .black.opacity(0.6), radius: 12, y: 10)
    }
}

/// A glass pill: a provider, a recipient, a label.
private struct Pill: View {
    let text: String
    var icon: String?
    var on = false
    var body: some View {
        HStack(spacing: 7) {
            if let icon {
                Image(systemName: icon).font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(on ? lilac : ink2)
            }
            Text(text).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(on ? .white : ink)
            if on {
                Circle().fill(.white).frame(width: 5, height: 5).shadow(color: lilac, radius: 4)
            }
        }
        .padding(.horizontal, 13).frame(height: 30)
        .glass(15, lit: on)
        .fixedSize()
    }
}

/// Blurred lines standing in for a page's text.
private func lines(_ widths: [CGFloat], opacity: Double = 0.14) -> some View {
    VStack(alignment: .leading, spacing: 6) {
        ForEach(widths.indices, id: \.self) { i in
            Capsule().fill(Color.white.opacity(opacity)).frame(width: widths[i], height: 4)
        }
    }
}

private struct TrafficLights: View {
    var size: CGFloat = 7
    var body: some View {
        HStack(spacing: size * 0.65) {
            ForEach([0xFF5F57, 0xFEBC2E, 0x28C840] as [UInt32], id: \.self) {
                Circle().fill(hex($0, 0.9)).frame(width: size, height: size)
            }
        }
    }
}

// MARK: - The sky behind every step

/// The onboarding hero band: night at the top, Lumen's horizon at the bottom.
/// Its stops are OB.skyDark, which the contrast test checks against hero text.
struct LumenSky: View {
    var body: some View {
        GeometryReader { g in
            ZStack {
                LinearGradient(colors: OB.skyDark.map { Color(nsColor: NSColor(hex: $0)) }, startPoint: .top, endPoint: .bottom)
                StarField(count: 26)
                Horizon(crest: g.size.height * 0.30, width: g.size.width, bright: 0.85)
            }
            .frame(width: g.size.width, height: g.size.height)
            .clipped()
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Steps

/// The welcome: Lumen's light rising over its horizon. No rings, no frames.
struct WelcomeArt: View {
    let reduceMotion: Bool
    @State private var rise = false
    var body: some View {
        GeometryReader { g in
            ZStack {
                StarField(count: 60)
                Horizon(crest: -105, width: g.size.width, flat: 1.7, depth: 0.9)
                // Where the light touches the world, the rim burns white.
                Circle().fill(RadialGradient(colors: [.white.opacity(0.35), lilac.opacity(0.18), .clear],
                                             center: .center, startRadius: 0, endRadius: 90))
                    .frame(width: 180, height: 180).scaleEffect(x: 1.9, y: 0.32)
                    .offset(y: -105)
                LumenLight(state: .idle, scale: 3.6)
                    .offset(y: -178 + (rise ? -5 : 5))
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 3.2).repeatForever(autoreverses: true)) { rise = true }
        }
    }
}

/// Pick a model: the providers hang on threads of light from Lumen; the one
/// you picked is lit.
struct ModelArt: View {
    let selected: String
    // Centre of the band (720 x 124) and each provider's pill centre.
    static let centre = CGPoint(x: 360, y: 52)
    static let spots: [(name: String, label: String, icon: String?, at: CGPoint)] = [
        (ChatGPTPlan.providerName, "ChatGPT plan", "bubble.left.fill", CGPoint(x: 150, y: 30)),
        ("OpenAI", "OpenAI", "key.fill", CGPoint(x: 210, y: 80)),
        ("Local", "Ollama · this Mac", "desktopcomputer", CGPoint(x: 96, y: 84)),
        ("OpenRouter", "OpenRouter", nil, CGPoint(x: 560, y: 28)),
        ("Anthropic", "Anthropic", nil, CGPoint(x: 650, y: 80)),
        ("Gemini", "Gemini", nil, CGPoint(x: 515, y: 82)),
    ]
    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Self.spots, id: \.name) { s in
                Thread(a: Self.centre, b: s.at, bend: s.at.y < Self.centre.y ? -14 : 14, lit: s.name == selected)
            }
            ForEach(Self.spots, id: \.name) { s in
                Pill(text: s.label, icon: s.icon, on: s.name == selected)
                    .position(s.at)
            }
            LumenLight(state: .thinking, scale: 1.7).position(Self.centre)
        }
        .frame(width: 720, height: 124)
        .environment(\.colorScheme, .dark)
    }
}

/// What is sent: your screen travels on a thread of light to the companies
/// you picked. In Private mode the other windows are blacked out first.
struct ShareArt: View {
    let recipients: [String]
    let privateApp: String?
    var body: some View {
        ZStack(alignment: .topLeading) {
            // Other windows: shown, or blacked out before anything is sent.
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(privateApp != nil ? Color.black : hex(0x16121E, 0.9))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.08)))
                .frame(width: 150, height: 92).position(x: 168, y: 62)
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(privateApp != nil ? Color.black : hex(0x16121E, 0.9))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.08)))
                .frame(width: 120, height: 78).position(x: 300, y: 108)
            // The shared window.
            VStack(alignment: .leading, spacing: 10) {
                TrafficLights()
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.07)).frame(width: 46, height: 52)
                    lines([92, 70, 100, 58])
                }
            }
            .padding(12)
            .frame(width: 190, height: 106, alignment: .topLeading)
            .glass(12)
            .position(x: 238, y: 80)
            Text(privateApp.map { "Only \($0)" } ?? "Your screen")
                .font(.system(size: 11, weight: .semibold)).tracking(0.3).foregroundStyle(ink)
                .padding(.horizontal, 10).frame(height: 22).glass(11)
                .fixedSize()
                .position(x: 238, y: 142)
            // The thread to each recipient.
            let ends = recipients.isEmpty ? [CGPoint(x: 545, y: 80)]
                : Array(recipients.prefix(3).indices.map { CGPoint(x: 545, y: 80 + CGFloat($0 * 2 - (min(recipients.count, 3) - 1)) * 21) })
            ForEach(ends.indices, id: \.self) { i in
                Thread(a: CGPoint(x: 338, y: 80), b: CGPoint(x: ends[i].x - 54, y: ends[i].y), bend: 0, lit: true)
            }
            if recipients.isEmpty {
                Pill(text: "This Mac only", icon: "desktopcomputer", on: true).position(ends[0])
            } else {
                ForEach(Array(recipients.prefix(3).enumerated()), id: \.offset) { i, r in
                    Pill(text: r, icon: "building.2.fill", on: i == 0).position(ends[i])
                }
            }
        }
        .frame(width: 720, height: OnboardingView.heroHeight)
        .environment(\.colorScheme, .dark)
    }
}

/// Three permissions as three glass tiles; each lights up once allowed.
struct PermissionsArt: View {
    let granted: [Bool]
    var body: some View {
        HStack(spacing: 22) {
            tile("cursorarrow.click.2", "ACT", granted[0])
            tile("rectangle.dashed.badge.record", "SEE", granted[1])
            tile("waveform", "HEAR", granted[2])
        }
        .offset(y: -4)
        .environment(\.colorScheme, .dark)
    }

    func tile(_ icon: String, _ word: String, _ on: Bool) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 27, weight: .medium))
                .foregroundStyle(LinearGradient(colors: on ? [.white, lilac] : [ink2, ink2.opacity(0.6)],
                                                startPoint: .top, endPoint: .bottom))
                .frame(width: 76, height: 76)
                .glass(20, lit: on)
            HStack(spacing: 6) {
                Circle().fill(on ? mint : hex(0x6B6578)).frame(width: 6, height: 6)
                    .shadow(color: on ? mint : .clear, radius: 4)
                Text(word).font(.system(size: 10.5, weight: .bold)).tracking(1.6).foregroundStyle(on ? ink : ink2)
            }
        }
    }
}

/// You speak: your voice flows into Lumen as light, and the answer comes back
/// written on glass.
struct VoiceArt: View {
    // A soft bell of bar heights, the shape of a spoken phrase.
    static let bars: [CGFloat] = (0..<30).map { i in
        let x = Double(i) / 29 * 2 - 1
        let bell = exp(-x * x * 2.4)
        let wobble = 0.55 + 0.45 * abs(sin(Double(i) * 1.9))
        return CGFloat(4 + 44 * bell * wobble)
    }
    var body: some View {
        ZStack(alignment: .topLeading) {
            HStack(spacing: 3) {
                ForEach(Self.bars.indices, id: \.self) { i in
                    Capsule()
                        .fill(LinearGradient(colors: [.white, lilac, violet], startPoint: .top, endPoint: .bottom))
                        .frame(width: 2.5, height: Self.bars[i])
                        .opacity(0.35 + 0.65 * Double(Self.bars[i] / 48))
                }
            }
            .frame(width: 170, height: 60)
            .mask(LinearGradient(colors: [.clear, .black, .black, .black.opacity(0.4)], startPoint: .leading, endPoint: .trailing))
            .position(x: 150, y: 78)
            Thread(a: CGPoint(x: 240, y: 78), b: CGPoint(x: 330, y: 78), lit: true)
            LumenLight(state: .listening, scale: 2.1, mic: 0.6).position(x: 360, y: 78)
            Thread(a: CGPoint(x: 392, y: 78), b: CGPoint(x: 470, y: 78), lit: true)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(mint)
                    Text("Found one result").font(.system(size: 13, weight: .semibold)).foregroundStyle(ink)
                }
                Text("Jev Lindqvist, Design. Opened in Directory.")
                    .font(.system(size: 11.5)).foregroundStyle(ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(13)
            .frame(width: 200, alignment: .leading)
            .glass(13)
            .position(x: 574, y: 78)
        }
        .frame(width: 720, height: OnboardingView.heroHeight)
        .environment(\.colorScheme, .dark)
    }
}

/// Drive: Lumen outlines what it is about to press, presses it with your
/// mouse and keyboard, and Esc twice stops it.
struct ModesArt: View {
    var body: some View {
        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 13) {
                HStack(spacing: 10) {
                    TrafficLights()
                    Text("Directory").font(.system(size: 11, weight: .semibold)).foregroundStyle(ink2)
                }
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(ink2)
                        Text("Jev").font(.system(size: 12)).foregroundStyle(ink)
                        Spacer()
                    }
                    .padding(.horizontal, 8).frame(width: 150, height: 26)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.05)))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.1)))
                    // Lumen's own outline, as it draws it on your screen.
                    Text("Search").font(.system(size: 12, weight: .semibold)).foregroundStyle(ink)
                        .frame(width: 66, height: 26)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.08)))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(violet, lineWidth: 2)
                                .padding(-5)
                                .shadow(color: violet, radius: 8)
                        )
                }
                lines([170, 130], opacity: 0.09)
            }
            .padding(14)
            .frame(width: 270, height: 122, alignment: .topLeading)
            .glass(13)
            .position(x: 250, y: 84)
            Text("Press Search")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 9).frame(height: 22)
                .background(Capsule().fill(violet)).shadow(color: violet.opacity(0.7), radius: 8)
                .fixedSize()
                .position(x: 420, y: 112)
            LumenLight(state: .working, scale: 1.3).position(x: 352, y: 90)
            HStack(spacing: 10) {
                GlassKey(label: "esc")
                GlassKey(label: "esc")
            }
            .position(x: 582, y: 70)
            Text("TWICE TO STOP").font(.system(size: 9.5, weight: .bold)).tracking(1.8).foregroundStyle(ink2)
                .fixedSize()
                .position(x: 582, y: 114)
        }
        .frame(width: 720, height: OnboardingView.heroHeight)
        .environment(\.colorScheme, .dark)
    }
}

/// The practice directory with Lumen doing the search (first try).
struct PracticeStage: View {
    let phase: GuidePhase

    // Stage coordinates (720 x 168): the card's search field and button
    // (header 14 + 17, gap 10, field 28 high).
    static let card = CGRect(x: 150, y: 22, width: 380, height: 126)
    static let field = CGPoint(x: 150 + 16 + 150, y: 22 + 14 + 17 + 10 + 14)
    /// Near the button's right edge, so the companion does not hide its label.
    static let search = CGPoint(x: 150 + 16 + 230 + 8 + 66, y: 22 + 14 + 17 + 10 + 20)
    static let rest = CGPoint(x: 610, y: 116)

    var query: String { phase.rawValue >= GuidePhase.typing.rawValue ? "Jev" : "" }
    var result: String { phase == .done ? "Results for Jev: Jev Lindqvist" : "No search yet" }

    var target: CGPoint {
        switch phase {
        case .idle, .asked: return Self.rest
        case .clickField, .typing: return Self.field
        case .pressSearch, .done: return Self.search
        }
    }

    var buddy: BuddyState {
        switch phase {
        case .idle: return .idle
        case .asked: return .thinking
        case .clickField, .typing, .pressSearch: return .working
        case .done: return .done
        }
    }

    func outlined(_ on: Bool) -> some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(on ? violet : .clear, lineWidth: 2)
            .padding(-4)
            .shadow(color: on ? violet : .clear, radius: 7)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    TrafficLights(size: 8)
                    Text("Practice: Directory").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(ink).padding(.leading, 4)
                }
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(ink2)
                        Text(query.isEmpty ? "Search people" : query).font(.system(size: 13))
                            .foregroundStyle(query.isEmpty ? ink2 : ink)
                        Spacer()
                    }
                    .padding(.horizontal, 9).frame(width: 230, height: 28)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.05)))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.1)))
                    .overlay(outlined(phase == .clickField || phase == .typing))
                    Text("Search").font(.system(size: 13, weight: .semibold)).foregroundStyle(ink)
                        .frame(width: 76, height: 28)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.09)))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.1)))
                        .overlay(outlined(phase == .pressSearch))
                }
                HStack(spacing: 6) {
                    if phase == .done {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(mint)
                    }
                    Text(result).font(.system(size: 12, design: .monospaced)).foregroundStyle(ink2)
                }
            }
            .padding(.horizontal, 16).padding(.top, 14)
            .frame(width: Self.card.width, height: Self.card.height, alignment: .topLeading)
            .glass(13)
            .offset(x: Self.card.minX, y: Self.card.minY)

            if phase == .asked {
                Text("\u{201C}Search the directory for Jev\u{201D}")
                    .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(ink)
                    .padding(.horizontal, 13).frame(height: 32)
                    .glass(16)
                    .fixedSize()
                    .offset(x: 470, y: 64)
            }
            // The companion's tip sits on the target.
            BuddyView(state: buddy).scaleEffect(1.4)
                .frame(width: 28, height: 28)
                .offset(x: target.x - 4, y: target.y - 4)
            if phase.running && phase != .asked {
                Text(phase.caption).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 10).frame(height: 24)
                    .background(Capsule().fill(violet)).shadow(color: violet.opacity(0.7), radius: 8)
                    .fixedSize()
                    .offset(x: target.x + 30, y: target.y + 22)
            }
        }
        .frame(width: 720, height: OnboardingView.heroHeight)
        .environment(\.colorScheme, .dark)
    }
}
