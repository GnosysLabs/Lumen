import Foundation
import Testing
@testable import LumenClient

/// Hands-free must hear commands over a fan, air conditioning or music, and
/// never mistake that steady background for 30 seconds of speech.
@Suite struct HandsFreeDetectorTests {
    /// One 40 ms chunk (960 samples at 24 kHz, as MicStreamer sends) of noise at this RMS level.
    static func chunk(_ rms: Double, seed: inout UInt64) -> Data {
        var d = Data(capacity: 1920)
        for _ in 0..<960 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let u = Double(seed >> 11) / Double(UInt64(1) << 53) * 2 - 1   // uniform: RMS 1/sqrt(3)
            var s = Int16(max(-32767, min(32767, u * rms * 3.0.squareRoot() * 32768)))
            withUnsafeBytes(of: &s) { d.append(contentsOf: $0) }
        }
        return d
    }

    enum Outcome: Equatable { case waiting, phrase(seconds: Double, at: Double), tooLong(at: Double) }

    /// Feeds (level, chunks) runs in order; returns every phrase or tooLong.
    static func run(_ runs: [(Double, Int)], into detector: inout HandsFreeDetector) -> [Outcome] {
        var seed: UInt64 = 11, t = 0, out: [Outcome] = []
        for (rms, n) in runs {
            for _ in 0..<n {
                t += 1
                switch detector.feed(chunk(rms, seed: &seed)) {
                case .waiting: break
                case .phrase(let audio): out.append(.phrase(seconds: Double(audio.count) / 48000, at: Double(t) * 0.04))
                case .tooLong: out.append(.tooLong(at: Double(t) * 0.04))
                }
            }
        }
        return out
    }

    static func run(_ runs: [(Double, Int)]) -> [Outcome] {
        var d = HandsFreeDetector()
        return run(runs, into: &d)
    }

    static func phrases(_ o: [Outcome]) -> [Double] {
        o.compactMap { if case .phrase(let s, _) = $0 { return s } else { return nil } }
    }

    // 25 chunks = 1 s.
    @Test func aQuietRoomStaysQuiet() {
        #expect(Self.run([(0.002, 1500)]).isEmpty)
    }

    @Test func aFanFromTheStartIsTheRoomNotSpeech() {
        #expect(Self.run([(0.006, 1500)]).isEmpty)
        #expect(Self.run([(0.02, 1500)]).isEmpty)
    }

    @Test func aFanThatTurnsOnBecomesTheRoomWithinSeconds() {
        let out = Self.run([(0.002, 100), (0.012, 1500)])
        #expect(!out.contains { if case .tooLong = $0 { true } else { false } })
    }

    @Test func aCommandOverAFanIsHeardAsOnePhrase() {
        let out = Self.run([(0.006, 75), (0.05, 25), (0.006, 200)])
        #expect(out.count == 1)
        let len = Self.phrases(out).first ?? 0
        #expect(len >= 1.0 && len <= 2.5)
    }

    @Test func wordsWithShortGapsOverMusicStayOnePhrase() {
        // "open safari and search for flights": 0.3 s words, 0.2 s gaps, over music.
        var runs: [(Double, Int)] = [(0.015, 100)]
        for _ in 0..<6 { runs += [(0.08, 8), (0.015, 5)] }
        runs.append((0.015, 200))
        let out = Self.run(runs)
        #expect(Self.phrases(out).count == 1)
    }

    @Test func twoCommandsAfterASecondPauseAreTwoPhrases() {
        let out = Self.run([(0.003, 50), (0.05, 30), (0.003, 30), (0.05, 30), (0.003, 50)])
        #expect(Self.phrases(out).count == 2)
    }

    @Test func aClickOrCoughIsNotACommand() {
        #expect(Self.run([(0.003, 50), (0.2, 2), (0.003, 100)]).isEmpty)
    }

    @Test func theRoomIsKeptWhileATaskRunsOrLumenSpeaks() {
        var d = HandsFreeDetector()
        _ = Self.run([(0.01, 100)], into: &d)
        let learned = d.noise
        d.reset()
        #expect(d.noise == learned)
        #expect(Self.run([(0.01, 1500)], into: &d).isEmpty)
        let out = Self.run([(0.06, 25), (0.01, 100)], into: &d)
        #expect(Self.phrases(out).count == 1)
    }

    @Test func soundThatNeverPausesIsDroppedAfter30Seconds() {
        // Loud, varying sound with no pause (someone talking nonstop next to the mic).
        var runs: [(Double, Int)] = [(0.002, 50)]
        for i in 0..<400 { runs.append((i % 2 == 0 ? 0.25 : 0.12, 2)) }
        let out = Self.run(runs)
        #expect(out.contains { if case .tooLong = $0 { true } else { false } })
        #expect(Self.phrases(out).isEmpty)
    }
}
