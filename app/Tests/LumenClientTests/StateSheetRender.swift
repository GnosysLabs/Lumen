import AppKit
import SwiftUI
import Testing
@testable import LumenClient

/// Renders every orb state to a PNG when LUMEN_STATE_SHEET names a path (a
/// design check, skipped otherwise).
@Suite struct StateSheetRender {
    @Test @MainActor func renderStateSheet() throws {
        guard let path = ProcessInfo.processInfo.environment["LUMEN_STATE_SHEET"] else { return }
        let r = ImageRenderer(content: BuddySheetView().environment(\.colorScheme, .dark).frame(width: 1240, height: 190))
        r.scale = 2
        let img = try #require(r.nsImage)
        let rep = try #require(img.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        try #require(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }
}
