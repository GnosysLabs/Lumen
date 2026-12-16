#!/usr/bin/env swift
// Generate Lumen's macOS AppIcon.icns: a violet light on black.
// Usage: swift app/scripts/make_icon.swift [output.icns]
import AppKit
import CoreGraphics
import Foundation

let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "app/Resources/AppIcon.icns"

func color(_ hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
    CGColor(
        colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
        components: [
            CGFloat((hex >> 16) & 0xFF) / 255.0,
            CGFloat((hex >> 8) & 0xFF) / 255.0,
            CGFloat(hex & 0xFF) / 255.0,
            alpha,
        ]
    )!
}

func drawIcon(size px: Int) -> NSBitmapImageRep {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: s, height: s)

    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!

    // Flip to top-left origin to match SwiftUI coordinates.
    ctx.translateBy(x: 0, y: s)
    ctx.scaleBy(x: 1, y: -1)

    // Standard macOS Big Sur+ icon inset (~9.7% margin, continuous-feel rounded rect).
    let inset = s * (100.0 / 1024.0)
    let box = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let radius = box.width * 0.225
    let squircle = CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Subtle outer elevation shadow.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.018), blur: s * 0.032, color: color(0x000000, alpha: 0.4))
    ctx.addPath(squircle)
    ctx.setFillColor(color(0x000000))
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to squircle for background, light and rim.
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    // Black, with the faintest violet at the bottom so the tile reads as lit from within.
    let bgGrad = CGGradient(
        colorsSpace: cs,
        colors: [color(0x000000), color(0x05030A), color(0x150A2B)] as CFArray,
        locations: [0.0, 0.55, 1.0]
    )!
    ctx.drawLinearGradient(bgGrad, start: CGPoint(x: box.midX, y: box.minY), end: CGPoint(x: box.midX, y: box.maxY), options: [])

    // The light: a wide violet haze, a brighter violet aura, then a white-hot core.
    let center = CGPoint(x: box.midX, y: box.midY + box.height * 0.02)
    func glow(_ colors: [CGColor], _ locations: [CGFloat], _ radius: CGFloat) {
        let g = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: locations)!
        ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }
    glow([color(0x7C3AED, alpha: 0.55), color(0x5B21B6, alpha: 0.22), color(0x000000, alpha: 0)], [0, 0.5, 1], box.width * 0.62)
    glow([color(0xA78BFA, alpha: 0.95), color(0x8B5CF6, alpha: 0.55), color(0x6D28D9, alpha: 0)], [0, 0.45, 1], box.width * 0.30)
    glow([color(0xFFFFFF), color(0xF1EAFF, alpha: 0.95), color(0xC4B0FF, alpha: 0)], [0, 0.4, 1], box.width * 0.13)

    // A tilted highlight on the core, the mark's one signature detail.
    ctx.saveGState()
    ctx.translateBy(x: center.x - box.width * 0.025, y: center.y - box.width * 0.025)
    ctx.rotate(by: -CGFloat.pi / 4.0)
    ctx.setFillColor(color(0xFFFFFF, alpha: 0.9))
    ctx.fillEllipse(in: CGRect(x: -box.width * 0.045, y: -box.width * 0.026, width: box.width * 0.09, height: box.width * 0.052))
    ctx.restoreGState()

    // Specks of light around it, skipped at small sizes where they would be noise.
    if px >= 64 {
        let specks: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (0.27, 0.30, 0.012, 0.85), (0.74, 0.27, 0.009, 0.7), (0.80, 0.62, 0.013, 0.8),
            (0.22, 0.70, 0.010, 0.6), (0.62, 0.80, 0.008, 0.55), (0.40, 0.18, 0.007, 0.5),
        ]
        for (x, y, r, a) in specks {
            let p = CGPoint(x: box.minX + x * box.width, y: box.minY + y * box.height)
            let rr = r * box.width
            ctx.setFillColor(color(0xE9DEFF, alpha: a))
            ctx.fillEllipse(in: CGRect(x: p.x - rr, y: p.y - rr, width: rr * 2, height: rr * 2))
        }
    }

    // Subtle violet glass rim.
    ctx.addPath(squircle)
    ctx.setStrokeColor(color(0xB69CFF, alpha: 0.22))
    ctx.setLineWidth(max(1.0, s * 0.008))
    ctx.strokePath()

    ctx.restoreGState()  // unclip squircle
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let fm = FileManager.default
let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Lumen-\(ProcessInfo.processInfo.processIdentifier).iconset")
try? fm.removeItem(at: tmpDir)
try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)

// iconset names: icon_<pt>x<pt>.png and the 2x variant with an "@2x" suffix.
let specs: [(String, Int)] = [16, 32, 128, 256, 512].flatMap { pt in
    [1, 2].map { scale in ("icon_\(pt)x\(pt)\(scale == 2 ? "@" + "2x" : "").png", pt * scale) }
}

for (name, px) in specs {
    let rep = drawIcon(size: px)
    let data = rep.representation(using: .png, properties: [:])!
    try data.write(to: tmpDir.appendingPathComponent(name))
}

let outURL = URL(fileURLWithPath: outPath)
try fm.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", tmpDir.path, "-o", outURL.path]
try proc.run()
proc.waitUntilExit()
guard proc.terminationStatus == 0 else {
    fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
    exit(1)
}

// Keep a 512px preview copy only if FREEFALL_ICON_PREVIEW is set.
if let preview = ProcessInfo.processInfo.environment["FREEFALL_ICON_PREVIEW"], !preview.isEmpty {
    try? fm.removeItem(atPath: preview)
    try fm.copyItem(at: tmpDir.appendingPathComponent("icon_512x512.png"), to: URL(fileURLWithPath: preview))
}

try? fm.removeItem(at: tmpDir)
print("wrote \(outURL.path)")
