import ApplicationServices
import CoreGraphics
import Foundation

/// A short diagnostic log of what the stop keys did:
/// ~/Library/Logs/Lumen/input.log. Key codes for Esc only, never text.
enum InputLog {
    static let url: URL = {
        let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/Lumen")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("input.log")
    }()
    static let lock = NSLock()

    static func write(_ line: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let data = Data("\(stamp) \(line)\n".utf8)
        lock.withLock {
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile()
                h.write(data)
                try? h.close()
            } else {
                try? data.write(to: url)
            }
        }
    }

    static func permissions() -> String {
        "input monitoring=\(CGPreflightListenEventAccess()) accessibility=\(AXIsProcessTrusted())"
    }
}
