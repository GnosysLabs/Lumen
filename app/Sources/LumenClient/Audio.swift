import AudioToolbox
import AVFoundation
import Combine
import Foundation

/// Converts any PCM buffer to 24 kHz mono 16-bit little-endian samples.
public final class PCMConverter {
    public static let outputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000, channels: 1, interleaved: true)!
    let converter: AVAudioConverter

    public init?(from input: AVAudioFormat) {
        guard let c = AVAudioConverter(from: input, to: Self.outputFormat) else { return nil }
        converter = c
    }

    public func convert(_ buffer: AVAudioPCMBuffer) -> [Int16] {
        let ratio = Self.outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 32)
        guard let out = AVAudioPCMBuffer(pcmFormat: Self.outputFormat, frameCapacity: capacity) else { return [] }
        var fed = false
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard err == nil, let p = out.int16ChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: p[0], count: Int(out.frameLength)))
    }
}

/// Collects samples and emits fixed-size chunks (default 40 ms at 24 kHz).
public struct PCMChunker {
    public let samplesPerChunk: Int
    var pending: [Int16] = []

    public init(chunkMs: Int = 40, sampleRate: Int = 24_000) {
        precondition((20...40).contains(chunkMs), "chunks are 20-40 ms")
        samplesPerChunk = sampleRate * chunkMs / 1000
    }

    /// Little-endian PCM16 chunks ready to send.
    public mutating func push(_ samples: [Int16]) -> [Data] {
        pending += samples
        var out: [Data] = []
        while pending.count >= samplesPerChunk {
            let chunk = pending.prefix(samplesPerChunk)
            pending.removeFirst(samplesPerChunk)
            out.append(Self.littleEndian(Array(chunk)))
        }
        return out
    }

    public mutating func flush() -> Data? {
        guard !pending.isEmpty else { return nil }
        defer { pending.removeAll() }
        return Self.littleEndian(pending)
    }

    public static func littleEndian(_ s: [Int16]) -> Data {
        var d = Data(capacity: s.count * 2)
        for v in s {
            let u = UInt16(bitPattern: v)
            d.append(UInt8(u & 0xFF))
            d.append(UInt8(u >> 8))
        }
        return d
    }
}

/// RMS level in 0...1 (dBFS -50...0 mapped linearly), drives the listening rings.
public enum AudioLevel {
    public static func rms(_ s: [Int16]) -> Double {
        guard !s.isEmpty else { return 0 }
        var sum = 0.0
        for v in s { let f = Double(v) / 32768; sum += f * f }
        return (sum / Double(s.count)).squareRoot()
    }

    public static func level(_ s: [Int16]) -> Double {
        let r = rms(s)
        guard r > 0 else { return 0 }
        let db = 20 * log10(r)
        return min(1, max(0, (db + 50) / 50))
    }
}

/// Request access without opening an audio stream.
@MainActor
public final class MicrophonePermission: ObservableObject {
    @Published public private(set) var status: AVAuthorizationStatus
    @Published public private(set) var requesting = false
    private let readStatus: () -> AVAuthorizationStatus
    private let request: () async -> Bool

    public convenience init() {
        self.init(readStatus: { MicStreamer.permission },
                  request: { await AVCaptureDevice.requestAccess(for: .audio) })
    }

    init(readStatus: @escaping () -> AVAuthorizationStatus, request: @escaping () async -> Bool) {
        self.readStatus = readStatus
        self.request = request
        status = readStatus()
    }

    public func refresh() {
        let current = readStatus()
        if current != status { status = current }
    }

    public func resolve(openSettings: () -> Void) async {
        guard !requesting else { return }
        refresh()
        guard status == .notDetermined else {
            openSettings()
            return
        }
        requesting = true
        defer { requesting = false }
        _ = await request()
        refresh()
    }
}

/// Microphone -> 24 kHz mono PCM16 chunks. Starting it opens the mic (and may
/// prompt for permission); nothing starts it until the user holds the talk key.
public final class MicStreamer {
    let engine = AVAudioEngine()
    var converter: PCMConverter?
    var chunker = PCMChunker()
    public var onChunk: ((Data) -> Void)?
    public var onLevel: ((Double) -> Void)?
    public private(set) var running = false
    /// Core Audio device to open; nil = the system default input.
    public var deviceID: UInt32?

    public init() {}

    public static var permission: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }

    public func start() throws {
        guard !running else { return }
        let input = engine.inputNode
        if var id = deviceID, let unit = input.audioUnit {
            // A device that vanished since Settings listed it: keep the default.
            _ = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                     &id, UInt32(MemoryLayout<UInt32>.size))
        }
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0, fmt.channelCount > 0, let pcm = PCMConverter(from: fmt) else {
            throw CocoaError(.featureUnsupported)
        }
        converter = pcm
        input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak self] buf, _ in self?.handle(buf) }
        do {
            try engine.start()
            running = true
        } catch {
            input.removeTap(onBus: 0)
            chunker = PCMChunker()
            throw error
        }
    }

    public func stop() {
        guard running else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        running = false
        if let tail = chunker.flush() { onChunk?(tail) }
    }

    /// Public so tests can feed generated buffers without a microphone.
    public func handle(_ buf: AVAudioPCMBuffer) {
        if converter == nil { converter = PCMConverter(from: buf.format) }
        guard let samples = converter?.convert(buf), !samples.isEmpty else { return }
        onLevel?(AudioLevel.level(samples))
        for c in chunker.push(samples) { onChunk?(c) }
    }
}

/// Segments MicStreamer's 40 ms mono PCM chunks locally. Never forwards a
/// continuous stream or splits a long recording into unintended commands.
///
/// Speech is told from the room by loudness against the room's own level,
/// learned all the time from the quietest moments of the last 3 seconds. So a
/// fan, air conditioning or music that starts or gets louder becomes the new
/// background within about 3 seconds instead of counting as speech forever,
/// and gaps between words still read as the room while someone talks.
public struct HandsFreeDetector {
    public enum Result { case waiting, phrase(Data), tooLong }

    /// 40 ms chunks: 3 s of levels for the room, 0.8 s of quiet ends a phrase.
    static let roomWindow = 75
    static let endQuiet = 20
    static let maxBytes = 48_000 * 30   // 30 s of 24 kHz 16-bit mono
    /// 0.4 s to hear the room before anything can count as speech.
    static let warmUp = 10

    private var levels: [Double] = []
    private var lead: [Data] = []
    private var audio = Data()
    private var loud = 0
    private var quiet = 0
    private var peak = 0.0
    /// The room's level (RMS, 0...1): the 10th percentile of the last 3 s.
    public private(set) var noise = 0.0
    public var hearingSpeech: Bool { !audio.isEmpty }

    public init() {}

    /// Drop any phrase in progress but keep what was learned about the room
    /// (while a task runs or Lumen speaks).
    public mutating func reset() {
        lead.removeAll()
        audio = Data()
        loud = 0
        quiet = 0
        peak = 0
    }

    public mutating func feed(_ chunk: Data) -> Result {
        let rms = Self.rms(chunk)
        learnRoom(rms)
        if !hearingSpeech {
            guard levels.count >= Self.warmUp else { return .waiting }
            let voiced = rms > max(0.004, noise * 3)
            lead.append(chunk)
            if lead.count > 10 { lead.removeFirst() }
            loud = voiced ? loud + 1 : max(0, loud - 1)
            guard loud >= 3 else { return .waiting }
            for part in lead { audio.append(part) }
            lead.removeAll()
            peak = rms
            return .waiting
        }
        // Inside a phrase, the room and anything far below the speaker's own
        // level count as a pause.
        peak = max(rms, peak * 0.995)
        let voiced = rms > max(0.004, noise * 2, peak * 0.12)
        audio.append(chunk)
        if voiced { loud += 1 }
        quiet = voiced ? 0 : quiet + 1
        guard quiet >= Self.endQuiet || audio.count >= Self.maxBytes else { return .waiting }
        let ended = quiet >= Self.endQuiet, phrase = audio, wasLoud = loud
        reset()
        guard ended else { return .tooLong }
        return wasLoud >= 5 ? .phrase(phrase) : .waiting
    }

    private mutating func learnRoom(_ rms: Double) {
        levels.append(rms)
        if levels.count > Self.roomWindow { levels.removeFirst() }
        let sorted = levels.sorted()
        noise = sorted[(sorted.count - 1) / 10]
    }

    static func rms(_ chunk: Data) -> Double {
        chunk.withUnsafeBytes { bytes -> Double in
            let samples = bytes.bindMemory(to: Int16.self)
            var power = 0.0
            for sample in samples {
                let value = Double(sample) / 32768
                power += value * value
            }
            return sqrt(power / Double(max(1, samples.count)))
        }
    }
}
