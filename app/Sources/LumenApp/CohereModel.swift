import Foundation
import LumenClient
import LumenCore

/// Cohere Transcribe 2 Nano on this Mac: whether its model is downloaded, and
/// the one-time download. The brain does the work
/// (`python -m lumen.audio.cohere_local fetch`): it pins the model's
/// revision, checks every file's SHA-256 and resumes a partial download. This
/// class only runs it and reports progress for Settings and setup.
final class CohereModel: ObservableObject {
    enum Phase: Equatable {
        case missing
        case downloading(Double)  // 0...1
        case ready
        case failed(String)
        case unsupported(String)
    }

    @Published private(set) var phase: Phase = .missing
    private var process: Process?

    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Lumen/models/cohere-transcribe-2.0-nano")

    /// The brain writes `.verified` only after every file matched its fingerprint.
    static var installed: Bool {
        let marker = directory.appendingPathComponent(".verified")
        return ((try? String(contentsOf: marker, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).count == 40
    }

    /// MLX needs Apple silicon.
    static var supportedHere: Bool {
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return machine == "arm64"
    }

    init() { refresh() }

    func refresh() {
        guard process == nil else { return }
        if !Self.supportedHere {
            phase = .unsupported("Needs an Apple silicon Mac (M1 or later).")
        } else {
            phase = Self.installed ? .ready : .missing
        }
    }

    var isDownloading: Bool { if case .downloading = phase { return true } else { return false } }

    var statusText: String {
        switch phase {
        case .missing: return "Not downloaded yet. The model is about 916 MB and downloads once."
        case .downloading(let f): return "Downloading the voice model… \(Int((f * 100).rounded()))%"
        case .ready: return "Ready. Your voice is transcribed on this Mac; nothing is sent to Cohere."
        case .failed(let why): return "Download failed: \(why)"
        case .unsupported(let why): return why
        }
    }

    /// Start (or resume) the download. `done` runs on success.
    func download(done: @escaping () -> Void = {}) {
        guard process == nil, Self.supportedHere else { return }
        let appURL = Bundle.main.bundleURL
        guard let cmd = try? BrainLaunch.pythonCommand(
            ["-m", "lumen.audio.cohere_local", "fetch"], install: BrainProcess.readInstall(), bundlePath: appURL.path,
            uvCandidates: BrainProcess.uvCandidates, exists: { FileManager.default.fileExists(atPath: $0) })
        else {
            phase = .failed("Lumen could not find its brain.")
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cmd.executable)
        p.arguments = cmd.arguments
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        let lines = LineReader()
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let chunk = h.availableData
            guard !chunk.isEmpty else { return }
            for line in lines.feed(chunk) {
                guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                if let e = obj["error"] as? String { lines.lastError = e }
                if let d = obj["done_bytes"] as? Double, let t = obj["total_bytes"] as? Double, t > 0 {
                    DispatchQueue.main.async { self?.phase = .downloading(min(1, d / t)) }
                }
            }
        }
        p.terminationHandler = { [weak self] proc in
            out.fileHandleForReading.readabilityHandler = nil
            let ok = proc.terminationStatus == 0
            DispatchQueue.main.async {
                guard let self else { return }
                self.process = nil
                if ok && Self.installed {
                    self.phase = .ready
                    done()
                } else {
                    self.phase = .failed(lines.lastError ?? "check your internet connection and try again.")
                }
            }
        }
        do {
            try p.run()
            process = p
            phase = .downloading(0)
        } catch {
            phase = .failed("could not start the download.")
        }
    }

    func cancel() {
        process?.terminate()
    }
}

import SwiftUI

/// Splits the download's output into JSON lines (read on the pipe's queue).
final class LineReader: @unchecked Sendable {
    private var buffer = Data()
    private let lock = NSLock()
    private var _lastError: String?
    var lastError: String? {
        get { lock.withLock { _lastError } }
        set { lock.withLock { _lastError = newValue } }
    }

    func feed(_ chunk: Data) -> [Data] {
        lock.withLock {
            buffer.append(chunk)
            var out: [Data] = []
            while let nl = buffer.firstIndex(of: 0x0A) {
                out.append(buffer.subdata(in: buffer.startIndex..<nl))
                buffer.removeSubrange(buffer.startIndex...nl)
            }
            return out
        }
    }
}

/// Settings and setup: the model's state with Download / Retry / progress.
struct CohereModelRow: View {
    @ObservedObject var model: CohereModel
    var onReady: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if case .downloading(let f) = model.phase {
                ProgressView(value: f).accessibilityLabel("Voice model download").accessibilityValue("\(Int(f * 100)) percent")
            }
            HStack(alignment: .firstTextBaseline) {
                Label(model.statusText, systemImage: icon)
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                switch model.phase {
                case .missing: Button("Download") { model.download(done: onReady) }
                case .failed: Button("Retry") { model.download(done: onReady) }
                case .downloading: Button("Cancel") { model.cancel() }
                default: EmptyView()
                }
            }
        }
        .onAppear { model.refresh() }
    }

    var icon: String {
        switch model.phase {
        case .ready: return "checkmark.circle.fill"
        case .failed, .unsupported: return "exclamationmark.triangle"
        default: return "arrow.down.circle"
        }
    }
}
