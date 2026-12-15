import Testing
import FreefallCore
@testable import FreefallClient

struct FrameGateDriftTests {
    @Test func reportsGradualChangesAgainstTheLastChangedFrame() {
        var gate = FrameGate(threshold: 6)
        var grid = [UInt8](repeating: 80, count: FrameGate.cols * FrameGate.rows)
        let changedCell = 10 * FrameGate.cols + 9
        #expect(gate.feed(grid, width: 1280, height: 800) == [0, 0, 1280, 800])

        grid[changedCell] = 84
        #expect(gate.feed(grid, width: 1280, height: 800) == nil)
        grid[changedCell] = 88
        #expect(gate.feed(grid, width: 1280, height: 800) == [45, 50, 5, 5])
        #expect(gate.feed(grid, width: 1280, height: 800) == nil)
    }

    @Test func twoDistantChangesDoNotInvalidateTheUnchangedTargetBetweenThem() {
        var gate = FrameGate()
        var history = FrameHistory()
        var grid = [UInt8](repeating: 80, count: FrameGate.cols * FrameGate.rows)
        history.record(seq: 1, ts: 0, changedRect: gate.feed(grid, width: 1280, height: 800))
        grid[0] = 255
        grid[grid.count - 1] = 255
        let rect = gate.feed(grid, width: 1280, height: 800)
        history.record(seq: 2, ts: 2, changedRect: rect, changedTiles: gate.changedTiles)
        #expect(!history.isStale(seq: 1, now: 3, point: (640, 400)))
        #expect(history.isStale(seq: 1, now: 3, point: (20, 20)))
        #expect(history.isStale(seq: 1, now: 3, point: (1270, 795)))
    }
}
