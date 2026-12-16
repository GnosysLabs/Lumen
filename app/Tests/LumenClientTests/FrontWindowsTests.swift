import Testing
@testable import LumenClient

/// The brain is told the front app's open windows so it can see that a window
/// it closed is gone (it once reopened Finder to close a window again).
@Suite struct FrontWindowsTests {
    @Test func onlyRealWindowsCountAndMinimizedOnesAreMarked() {
        let names = ClientSession.windowNames([
            ("Downloads", "AXStandardWindow", false),
            ("", "AXStandardWindow", false),
            ("Save", "AXDialog", false),
            ("Inspector", "AXFloatingWindow", false),
            ("Desktop", "AXUnknown", false),
            ("Notes", "AXStandardWindow", true),
        ])
        #expect(names == ["Downloads", "", "Save", "Notes (minimized)"])
    }

    @Test func noWindowsIsAnEmptyListAndLongListsAndTitlesAreCut() {
        #expect(ClientSession.windowNames([]) == [])
        let many = (0..<30).map { _ in (String(repeating: "x", count: 200), "AXStandardWindow", false) }
        let names = ClientSession.windowNames(many)
        #expect(names.count == ClientSession.maxFrontWindows)
        #expect(names.allSatisfy { $0.count == 80 })
    }
}
