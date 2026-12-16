import Foundation
import Testing
import LumenCore
@testable import LumenApp

/// Reported: Lumen's own windows (Settings, History) kept closing by
/// themselves. With hands-free on, every sound the mic picked up hid them,
/// before anyone knew it was a request. Now only a spoken request that the
/// brain turns into a running task clears them away, once, when it starts.
@Suite struct ClearsScreenTests {
    func update(_ id: String, _ state: String, origin: String? = "user") -> TaskUpdated {
        TaskUpdated(taskID: id, state: state, title: "close the finder window", origin: origin)
    }

    @Test func aNewSpokenTaskClearsLumensWindowsOnce() {
        let t = update("1", "active")
        #expect(AppState.clearsScreen(t, session: "s", before: [], handsFree: true, acts: true))
        var tasks: [TaskRecord] = []
        TaskBook.update(t, session: "s", mode: "drive", in: &tasks)
        // A later update of the same running task leaves Settings opened meanwhile alone.
        #expect(!AppState.clearsScreen(t, session: "s", before: tasks, handsFree: true, acts: true))
    }

    @Test func nothingElseClearsThem() {
        #expect(!AppState.clearsScreen(update("1", "done"), session: "s", before: [], handsFree: true, acts: true))
        #expect(!AppState.clearsScreen(update("1", "active", origin: "model"), session: "s", before: [], handsFree: true, acts: true))
        #expect(!AppState.clearsScreen(update("1", "active"), session: "s", before: [], handsFree: false, acts: true))
        #expect(!AppState.clearsScreen(update("1", "active"), session: "s", before: [], handsFree: true, acts: false))
    }

    @Test func theSameTaskNumberInANewBrainSessionIsANewTask() {
        var tasks: [TaskRecord] = []
        TaskBook.update(update("1", "active"), session: "old", mode: "drive", in: &tasks)
        #expect(AppState.clearsScreen(update("1", "active"), session: "new", before: tasks, handsFree: true, acts: true))
    }
}
