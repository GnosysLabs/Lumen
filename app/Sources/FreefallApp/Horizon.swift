import SwiftUI

/// A small alpine skyline for the command window and Settings sidebar.
struct Horizon: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { ctx, size in
            let night = scheme == .dark
            func color(_ day: UInt32, _ dusk: UInt32) -> Color {
                Color(nsColor: NSColor(hex: night ? dusk : day))
            }
            let w = size.width, h = size.height
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * w, y: y * h) }
            let sky = Gradient(colors: [color(0xB7D3F1, 0x1B2543), color(0xFFE7D5, 0x67506A), color(0xFFB78B, 0xE18365)])
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(sky, startPoint: .zero, endPoint: point(0, 1)))
            let sun = point(0.72, 0.57)
            for (radius, opacity) in [(37.0, 0.12), (26.0, 0.23), (16.0, 1.0)] {
                let r = CGFloat(radius) * h / 98
                ctx.fill(Path(ellipseIn: CGRect(x: sun.x - r, y: sun.y - r, width: r * 2, height: r * 2)),
                         with: .color(color(0xFFFAE1, 0xFFD1A3).opacity(opacity)))
            }
            func ridge(_ vertices: [(CGFloat, CGFloat)], _ c: Color) {
                var p = Path()
                p.move(to: point(0, 1))
                for (x, y) in vertices { p.addLine(to: point(x, y)) }
                p.addLine(to: point(1, 1))
                p.closeSubpath()
                ctx.fill(p, with: .color(c))
            }
            ridge([(0,0.88),(0.22,0.62),(0.34,0.7),(0.45,0.43),(0.49,0.56),(0.53,0.49),
                   (0.67,0.77),(0.76,0.62),(0.78,0.66),(0.9,0.43),(1,0.59)], color(0xD4998C, 0x754D61))
            ridge([(0,0.77),(0.28,0.53),(0.49,0.86),(0.56,0.66),(0.59,0.7),(0.62,0.61),
                   (0.78,0.94),(0.88,0.68),(0.92,0.72),(1,0.56)], color(0x957F8B, 0x493A59))
            ridge([(0,0.62),(0.24,0.72),(0.45,0.95),(0.57,0.82),(0.66,0.93),(0.76,0.78),
                   (0.79,0.8),(0.88,0.58),(0.91,0.61),(1,0.39)], color(0x48546D, 0x222844))
            ridge([(0,0.8),(0.38,1),(0.6,0.94),(0.75,1),(0.9,0.8),(1,0.65)], color(0x28354D, 0x111929))
            for (x, y) in [(0.56,0.29),(0.61,0.22),(0.64,0.32)] {
                var bird = Path()
                bird.move(to: point(x,y))
                bird.addQuadCurve(to: point(x+0.012,y+0.03), control: point(x+0.008,y))
                bird.addQuadCurve(to: point(x+0.025,y-0.01), control: point(x+0.017,y-0.01))
                ctx.stroke(bird, with: .color(night ? .white.opacity(0.7) : .black.opacity(0.45)), lineWidth: 1)
            }
        }
        .accessibilityHidden(true)
    }
}
