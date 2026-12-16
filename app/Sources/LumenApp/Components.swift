import LumenClient
import LumenCore
import SwiftUI

typealias P = Theme.Palette
typealias T = Theme.Typography

/// Lumen's mark, as on its app icon: a point of light in a night-violet tile.
struct LumenMark: View {
    var size: CGFloat = 16
    var body: some View {
        let tile = RoundedRectangle(cornerRadius: size * 0.235, style: .continuous)
        ZStack {
            tile.fill(LinearGradient(colors: [Color(nsColor: NSColor(hex: 0x0A0614)), Color(nsColor: NSColor(hex: 0x241046))],
                                     startPoint: .top, endPoint: .bottom))
            tile.fill(RadialGradient(colors: [Color(nsColor: NSColor(hex: 0x8B5CF6)).opacity(0.85),
                                              Color(nsColor: NSColor(hex: 0x4C1D95)).opacity(0.35), .clear],
                                     center: .center, startRadius: 0, endRadius: size * 0.5))
            Circle().fill(RadialGradient(colors: [.white, Color(nsColor: NSColor(hex: 0xE4DBFF)).opacity(0.9),
                                                  Color(nsColor: NSColor(hex: 0xB69CFF)).opacity(0)],
                                         center: .center, startRadius: 0, endRadius: size * 0.17))
                .frame(width: size * 0.34, height: size * 0.34)
            if size >= 24 {
                ForEach([(0.26, 0.24), (0.74, 0.30), (0.70, 0.74), (0.30, 0.70)] as [(CGFloat, CGFloat)], id: \.0) { p in
                    Circle().fill(.white.opacity(0.7)).frame(width: size * 0.035, height: size * 0.035)
                        .position(x: p.0 * size, y: p.1 * size)
                }
            }
            tile.strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct Keycap: View {
    let text: String
    var lit = false
    var body: some View {
        Text(text)
            .font(T.mono)
            .foregroundStyle(P.ink2)
            .padding(.horizontal, 6)
            .frame(height: 20)
            .background(RoundedRectangle(cornerRadius: 5).fill(P.surface))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(lit ? P.canopy : P.hairlineStrong, lineWidth: lit ? 1.5 : 0.5))
    }
}

/// Shared mode control for the command window and Settings.
struct ModeSegments: View {
    @Binding var mode: InputMode
    var driveAllowed: Bool
    var body: some View {
        HStack(spacing: 2) {
            ForEach(InputMode.allCases, id: \.self) { m in
                let disabled = m == .drive && !driveAllowed
                Button { if !disabled { mode = m } } label: {
                    VStack(spacing: 4) {
                        Image(systemName: disabled ? "lock" : m.symbol).font(.system(size: 14, weight: .medium))
                        Text(m.title).font(.system(size: 12, weight: .semibold))
                    }
                        .foregroundStyle(disabled ? P.ink3 : mode == m ? OB.accentText : OB.ink2)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background {
                            if mode == m {
                                RoundedRectangle(cornerRadius: 10).fill(OB.surface)
                                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(P.canopy.opacity(0.45)))
                                    .shadow(color: .black.opacity(0.08), radius: 1.5, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(disabled)
                .help(disabled ? "Turn on Allow Drive mode in Settings first" : m.note)
                .accessibilityLabel(m.title)
                .accessibilityAddTraits(mode == m ? .isSelected : [])
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 13).fill(OB.card))
        .animation(Theme.Motion.snappy, value: mode)
    }
}

extension InputMode {
    var symbol: String {
        switch self {
        case .dryRun: return "eye"
        case .background: return "square.on.square"
        case .drive: return "cursorarrow"
        case .guide: return "map"
        }
    }
    var title: String {
        switch self {
        case .dryRun: return "Dry-run"
        case .background: return "Background"
        case .drive: return "Drive"
        case .guide: return "Guide"
        }
    }
    var note: String {
        switch self {
        case .dryRun: return "Shows what it would do. Nothing is clicked."
        case .background: return "Works in your apps without moving your pointer."
        case .drive: return "Uses your mouse and keyboard. Move the pointer to take over."
        case .guide: return "Shows you where to click and explains each step."
        }
    }
}

/// 16 pt status glyph for a step or task.
struct StepGlyph: View {
    let status: Step.Status
    var time: Double = 0
    var body: some View {
        ZStack {
            switch status {
            case .done:
                Circle().fill(P.landed.opacity(0.14))
                Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)).foregroundStyle(OB.ok)
            case .active:
                Circle().fill(P.canopySoft)
                Circle().fill(P.canopy).frame(width: 6, height: 6)
                    .opacity(Theme.Motion.reduce ? 1 : 0.5 + 0.5 * cos(time * 4))
            case .waiting:
                Circle().stroke(P.hold, lineWidth: 2).padding(2)
            case .todo:
                Circle().stroke(P.ink3, lineWidth: 1).padding(1.5)
            case .failed:
                Circle().fill(P.cutaway.opacity(0.14))
                Image(systemName: "xmark").font(.system(size: 7, weight: .bold)).foregroundStyle(P.cutaway)
            }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

struct SectionHeader: View {
    let text: String
    var trailing: AnyView? = nil
    var body: some View {
        HStack {
            Text(text).font(T.caption).foregroundStyle(P.ink3)
            Spacer()
            trailing
        }
    }
}

struct PrimaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.button)
                .fill(LinearGradient(colors: [OB.action, configuration.isPressed ? P.canopyDeep.opacity(0.8) : P.canopyDeep], startPoint: .top, endPoint: .bottom)))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.button).stroke(P.canopyHi.opacity(0.35), lineWidth: 0.5))
            .shadow(color: P.canopy.opacity(0.45), radius: 6, y: 1)
    }
}

struct SecondaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(P.ink)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.button).fill(P.surface))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.button).stroke(P.hairlineStrong, lineWidth: 0.5))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

struct LinkButton: ButtonStyle {
    var color: Color = P.ink2
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(T.callout).foregroundStyle(color).opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// Switch tinted Canopy in every window state (the system switch greys out
/// in inactive windows, which reads as "off").
struct CanopySwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer()
            Button { configuration.isOn.toggle() } label: {
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule().fill(configuration.isOn ? P.canopy : P.ink.opacity(0.12)).frame(width: 32, height: 19)
                    Circle().fill(.white).shadow(color: .black.opacity(0.2), radius: 1, y: 0.5).frame(width: 17, height: 17).padding(1)
                }
                .animation(Theme.Motion.snappy, value: configuration.isOn)
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isOn ? "on" : "off")
        }
    }
}

struct FormHeader: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(T.headline).foregroundStyle(OB.ink2) }
}

func formatDuration(_ s: Double) -> String {
    if s < 10 { return String(format: "%.1f s", s) }
    if s < 60 { return String(format: "%.0f s", s) }
    if s < 3600 { return String(format: "%.0f min", s / 60) }
    return String(format: "%.0f h", s / 3600)
}
