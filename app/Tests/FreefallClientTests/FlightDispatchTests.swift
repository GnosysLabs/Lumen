import CoreGraphics
import Foundation
import Testing
@testable import FreefallClient
@testable import FreefallCore

/// An approved pointer action runs as soon as its target checks out; the
/// companion flies alongside instead of holding the action until it lands (#70).
/// Offline: dry-run records the click and posts nothing, and the overlay is never shown.
@Suite(.serialized) struct FlightDispatchTests {
    static let display = DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 1512, heightPt: 982, scale: 1)

    func waitUntil(_ timeout: Double = 2, _ cond: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !cond() && Date() < end { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    func session() -> (ClientSession, OverlayController) {
        var cfg = SessionConfig()
        cfg.mode = .dryRun
        cfg.captureEnabled = false
        let overlay = OverlayController()
        let s = ClientSession(config: cfg, overlay: overlay)
        let m = Mapping(shotW: 1512, shotH: 982, display: Self.display)
        s.frames[1] = m
        s.latest = m
        return (s, overlay)
    }

    @MainActor @Test func clickRunsWhileTheCompanionIsStillFlying() async throws {
        let (s, overlay) = session()
        overlay.model.advance(pointer: .zero)
        var done: [(line: String, out: ExecOutcome, flying: Bool, at: Double)] = []
        s.events.commandDone = { c, out in done.append((c.line, out, overlay.model.flight != nil, BuddyModel.now)) }

        let ready = BuddyModel.now
        s.queue = [WireCommand(cmdID: "c1", line: "click 900 500", frameSeq: 1, mode: "dry-run")]
        s.pump()
        // With Reduce Motion on, the companion jumps there and a click used to wait 150 ms.
        let lands = overlay.model.flight.map { $0.startTime + $0.duration } ?? ready + 0.15
        // No frame step runs here, so a click held for the landing would never come.
        await waitUntil { !done.isEmpty }
        let first = try #require(done.first)
        #expect(first.out.ok && first.out.via == "dry-run")
        #expect(first.flying || Theme.Motion.reduce)
        #expect(first.at < lands, "acted \(Int((first.at - ready) * 1000)) ms after ready; the flight lands at \(Int((lands - ready) * 1000)) ms")
        #expect(first.out.planned.filter { $0.kind == .mouseDown }.count == 1)
        #expect(s.executor.postedCount == 0)
        print("flight dispatch: ready 0 ms, done \(Int((first.at - ready) * 1000)) ms, lands \(Int((lands - ready) * 1000)) ms")

        // The landing (and its ripple) runs nothing a second time.
        overlay.model.advance(pointer: .zero, now: lands + 0.2)
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(overlay.model.flight == nil)
        #expect(done.count == 1 && s.executor.postedCount == 0)
    }

    @MainActor @Test func elementActionRunsWhileTheCompanionIsStillFlying() async throws {
        let (s, overlay) = session()
        var info = AXElementInfo(role: "AXButton", title: "Send", x: 880, y: 490, w: 40, h: 20)
        info.n = 1
        // launchd's pid: with no target app the element must belong to the app
        // in front, so dry-run refuses it before any AX read.
        let snap = ElementSnapshot(role: "AXButton", name: "Send", frame: [880, 490, 40, 20], enabled: true, pid: 1)
        let table = s.tables.add([ElementEntry(info: info, actionable: true, snapshot: snap, ref: AXNode.application(pid: 1))])
        var done: [(out: ExecOutcome, flying: Bool)] = []
        s.events.commandDone = { _, out in done.append((out, overlay.model.flight != nil)) }
        s.queue = [WireCommand(cmdID: "c1", line: "press #1", frameSeq: 1, mode: "dry-run",
                               element: .init(table: table, n: 1))]
        s.pump()
        await waitUntil { !done.isEmpty }
        let first = try #require(done.first)
        // The executor's answer comes back while the Drop is still on its way.
        #expect(first.out.error == "stale_target")
        #expect(first.flying || Theme.Motion.reduce)
        #expect(s.executor.postedCount == 0)
    }

    @MainActor @Test func stopBeforeTheActionReportsCancelsIt() async throws {
        let (s, overlay) = session()
        var done = 0
        s.events.commandDone = { _, _ in done += 1 }
        s.queue = [WireCommand(cmdID: "c1", line: "click 900 500", frameSeq: 1, mode: "dry-run")]
        s.pump()
        s.userStop()  // same main-queue turn: the result can no longer be reported
        overlay.model.advance(pointer: .zero, now: BuddyModel.now + 2)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(done == 0 && s.inFlight == nil && s.queue.isEmpty)
    }

    /// Events the dry-run executor recorded: what a real run would have posted.
    func recorded(_ s: ClientSession) -> [OSEvent] {
        (s.simulation.poster as? RecordingPoster)?.log.map(\.0) ?? []
    }

    /// The user stops while the approved click still waits on the executor
    /// queue: the click itself never runs, not just its result.
    @MainActor @Test func stopWhileTheActionIsQueuedPostsNothing() async throws {
        let (s, overlay) = session()
        overlay.model.advance(pointer: .zero)
        var done = 0
        s.events.commandDone = { _, _ in done += 1 }
        // Hold the executor queue so the stop arrives before the click runs.
        let gate = DispatchSemaphore(value: 0)
        s.work.async { gate.wait() }
        s.queue = [WireCommand(cmdID: "c1", line: "click 900 500", frameSeq: 1, mode: "dry-run")]
        s.pump()
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(50)) { gate.signal() }
        s.userStop()  // waits on the executor queue, so the queued click runs after the stop
        overlay.model.advance(pointer: .zero, now: BuddyModel.now + 2)  // the flight lands
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(done == 0 && s.inFlight == nil && s.queue.isEmpty)
        #expect(recorded(s).isEmpty)
        #expect(s.executor.postedCount == 0)
    }

    /// Every stop path drops a click still waiting on the executor queue, not
    /// only the Stop button: Esc twice, a takeover with the mouse or keyboard,
    /// and a spoken "stop" (the brain answers it with the Paused label).
    @MainActor @Test func everyStopPathDropsTheQueuedAction() async throws {
        let paths: [(String, (ClientSession) -> Void)] = [
            ("Esc twice", { $0.userInput(.killAll) }),
            ("takeover", { $0.userInput(.interrupt) }),
            ("spoken stop", {
                $0.handle(Envelope(type: EventType.labelUpdated, ts: 0, data: ["label": .string("Paused")]))
            }),
        ]
        for (name, stop) in paths {
            let (s, overlay) = session()
            overlay.model.advance(pointer: .zero)
            var done = 0
            s.events.commandDone = { _, _ in done += 1 }
            let gate = DispatchSemaphore(value: 0)
            s.work.async { gate.wait() }
            s.queue = [WireCommand(cmdID: "c1", line: "click 900 500", frameSeq: 1, mode: "dry-run")]
            s.pump()
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(50)) { gate.signal() }
            stop(s)
            overlay.model.advance(pointer: .zero, now: BuddyModel.now + 2)
            try await Task.sleep(nanoseconds: 100_000_000)
            #expect(done == 0 && s.inFlight == nil && s.queue.isEmpty, "\(name)")
            #expect(recorded(s).isEmpty, "\(name)")
            #expect(s.executor.postedCount == 0, "\(name)")
        }
    }
}

extension FlightDispatchTests {
    private func frame(x: Double = 0) -> CapturedFrame {
        var display = Self.display
        display.x = x
        return CapturedFrame(jpeg: Data(), seq: 1, ts: 0, width: 1512, height: 982, display: display)
    }

    @MainActor @Test func missingMovedAndReusedFramesCannotDriveClicks() {
        let (s, overlay) = session()
        let original = s.recordFrame(frame())
        let moved = s.recordFrame(frame(x: 40))
        let returned = s.recordFrame(frame())
        s.invalidateGeometry()  // target app exited and relaunched at the same position
        let fresh = s.recordFrame(frame())
        #expect([original.seq, moved.seq, returned.seq, fresh.seq] == [1, 2, 3, 4])
        var errors: [String?] = []
        s.events.commandDone = { _, out in errors.append(out.error) }
        for seq: UInt32 in [1, 2, 3, 99] {
            s.queue = [WireCommand(cmdID: "old-\(seq)", line: "click 900 500", frameSeq: seq, mode: "dry-run")]
            s.pump()
        }
        #expect(errors == Array(repeating: "stale_target", count: 4))
        #expect(recorded(s).isEmpty && overlay.model.flight == nil)
    }

    @MainActor @Test func queuedClickRechecksGeometryBeforePosting() async {
        let (s, _) = session()
        let base = s.recordFrame(frame())
        _ = s.recordFrame(frame())  // same geometry, still usable
        var result: ExecOutcome?
        s.events.commandDone = { _, out in result = out }
        let gate = DispatchSemaphore(value: 0)
        s.work.async { gate.wait() }
        s.queue = [WireCommand(cmdID: "click", line: "click 900 500", frameSeq: base.seq, mode: "dry-run")]
        s.pump()
        #expect(s.busy)
        _ = s.recordFrame(frame(x: -100))
        gate.signal()
        await waitUntil { result != nil }
        #expect(result?.error == "stale_target" && recorded(s).isEmpty)
    }

    @MainActor @Test func stoppedLiveDropsLateMediaAndApprovals() {
        let (s, overlay) = session()
        let ready = Envelope(type: EventType.liveState, ts: 0, data: ["on": true])
        let words = Envelope(type: EventType.liveTranscript, ts: 0, data: ["role": "user", "text": "sample"])
        var transcripts = 0
        s.events.liveTranscript = { _ in transcripts += 1 }
        s.startLive()
        s.handle(ready)
        s.handle(words)
        #expect(overlay.model.bubble?.text == "sample")
        s.stopLive()
        s.handle(ready)
        s.handle(words)
        #expect(s.live == nil && overlay.model.bubble == nil && transcripts == 1)
        s.startLive()
        s.handle(ready)
        s.handle(words)
        #expect(transcripts == 2)
        overlay.model.requestConfirm(id: "pending", summary: "Proceed?", countdown: 10)
        s.userInput(.killAll)
        s.handle(words)
        s.handle(Envelope(type: EventType.confirmRequest, ts: 0, data: [
            "confirm_id": "late", "summary": "Proceed?", "countdown_s": 10
        ]))
        #expect(overlay.model.bubble == nil && overlay.model.confirm == nil)
        #expect(s.live == nil && transcripts == 2)
    }
}
