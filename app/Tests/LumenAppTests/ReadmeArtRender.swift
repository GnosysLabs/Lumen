import AppKit
import LumenClient
import SwiftUI
import Testing
@testable import LumenApp

/// The README's logo and hero banner, drawn with the onboarding's own
/// horizon and light. Skipped unless LUMEN_README_ART names a folder; the
/// hero places `popover.png` from that folder (an `--shot popover` render).
@Suite struct ReadmeArtRender {
    static let violet = Color(nsColor: NSColor(hex: 0x8B5CF6))
    static let lilac = Color(nsColor: NSColor(hex: 0xC4B5FD))

    @MainActor func write<V: View>(_ view: V, _ size: CGSize, to url: URL) throws {
        let img = try #require(DrawShots.render(view.environment(\.colorScheme, .dark), size: size))
        try DrawShots.writePNG(img, to: url)
    }

    /// The site's header logo: the app's tile mark and the wordmark (shown at 107 x 24).
    struct Logo: View {
        let ink: Color
        var body: some View {
            HStack(spacing: 9) {
                LumenMark(size: 24)
                Text("Lumen").font(.system(size: 21, weight: .bold)).tracking(-0.6).foregroundStyle(ink)
            }
            .frame(width: 107, height: 24, alignment: .leading)
        }
    }

    /// The link preview (1200 x 630): the hero, with the mark and name on top.
    struct Preview: View {
        let popover: NSImage?
        var body: some View {
            ZStack(alignment: .topLeading) {
                Color.black
                Hero(popover: popover).frame(width: 1280, height: 640).offset(y: 16)
            }
            .frame(width: 1280, height: 672)
            .clipped()
        }
    }

    struct Hero: View {
        let popover: NSImage?
        var body: some View {
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [.black, Color(nsColor: NSColor(hex: 0x07040D)), Color(nsColor: NSColor(hex: 0x170A2E))],
                               startPoint: .top, endPoint: .bottom)
                StarField(count: 90)
                Horizon(crest: 170, width: 1280, flat: 2.0, depth: 0.6)
                    .frame(width: 1280, height: 640)
                // Lumen's light, just risen.
                LumenLight(state: .idle, scale: 3.2).position(x: 440, y: 418)
                VStack(alignment: .leading, spacing: 18) {
                    Text("LUMEN FOR MAC").font(.system(size: 15, weight: .bold)).tracking(3.5)
                        .foregroundStyle(ReadmeArtRender.lilac)
                    Text("Say it.\nLumen does it.")
                        .font(.system(size: 76, weight: .bold)).tracking(-2.2).lineSpacing(-6)
                        .foregroundStyle(LinearGradient(colors: [.white, Color(nsColor: NSColor(hex: 0xE4DBFF))],
                                                        startPoint: .top, endPoint: .bottom))
                    Text("A voice and screen agent that sees what you see\nand uses your Mac for you. Any model. Open source.")
                        .font(.system(size: 21, weight: .medium)).foregroundStyle(Color.white.opacity(0.72))
                        .lineSpacing(4)
                }
                .position(x: 350, y: 205)
                if let popover {
                    Image(nsImage: popover).resizable().interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 400)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .shadow(color: ReadmeArtRender.violet.opacity(0.45), radius: 40)
                        .shadow(color: .black.opacity(0.7), radius: 30, y: 24)
                        .position(x: 1000, y: 330)
                }
            }
            .frame(width: 1280, height: 640)
            .clipped()
        }
    }

    /// Every state of the companion, in its colour, on one strip.
    struct States: View {
        static let rows: [(BuddyState, String, String, Double)] = [
            (.idle, "Idle", "Follows your cursor", 0), (.listening, "Listening", "Hears you", 0),
            (.listening, "Hearing", "You are talking", 0.8), (.thinking, "Thinking", "Planning the step", 0),
            (.working, "Working", "Using your Mac", 0), (.waiting, "Waiting", "Asks before risky steps", 0),
            (.done, "Done", "Checked and finished", 0), (.error, "Stuck", "Says why, in words", 0),
        ]
        var body: some View {
            ZStack {
                RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Color(nsColor: NSColor(hex: 0x07050C)))
                    .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .strokeBorder(LinearGradient(colors: [.white.opacity(0.16), .white.opacity(0.03)], startPoint: .top, endPoint: .bottom)))
                StarField(count: 40)
                HStack(spacing: 0) {
                    ForEach(Self.rows.indices, id: \.self) { i in
                        let (state, name, line, mic) = Self.rows[i]
                        VStack(spacing: 12) {
                            LumenLight(state: state, scale: 1.7, mic: mic).frame(width: 90, height: 90)
                            Text(name).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                            Text(line).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.white.opacity(0.55))
                                .multilineTextAlignment(.center).frame(height: 32, alignment: .top)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 24)
            }
            .frame(width: 1280, height: 250)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
    }

    @Test @MainActor func renderReadmeArt() throws {
        guard let dir = ProcessInfo.processInfo.environment["LUMEN_README_ART"] else { return }
        let out = URL(fileURLWithPath: dir)
        try write(Logo(ink: Color(nsColor: NSColor(hex: 0xEEEDEA))), CGSize(width: 107, height: 24),
                  to: out.appendingPathComponent("lumen-logo-dark.png"))
        try write(Logo(ink: Color(nsColor: NSColor(hex: 0x15111D))), CGSize(width: 107, height: 24),
                  to: out.appendingPathComponent("lumen-logo-light.png"))
        let pop = NSImage(contentsOf: out.appendingPathComponent("popover.png"))
        try write(Hero(popover: pop), CGSize(width: 1280, height: 640), to: out.appendingPathComponent("lumen-hero.png"))
        try write(States(), CGSize(width: 1280, height: 250), to: out.appendingPathComponent("lumen-states.png"))
        try write(Preview(popover: pop), CGSize(width: 1280, height: 672), to: out.appendingPathComponent("og-large.png"))
    }
}
