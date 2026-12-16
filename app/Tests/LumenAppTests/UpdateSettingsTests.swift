import Foundation
import LumenCore
import Testing
@testable import LumenApp

/// Updates are built in: the daily check is on by default, but it waits for
/// onboarding to finish, asks at most once a day, and turned off it never asks.
@MainActor
@Test func dailyUpdateCheckIsOnByDefaultAndRespectsItsLimits() {
    let suite = "com.gnosyslabs.lumen.update-default-tests"
    guard let store = UserDefaults(suiteName: suite) else { return }
    store.removePersistentDomain(forName: suite)
    defer { store.removePersistentDomain(forName: suite) }
    let state = AppState(store: store)
    #expect(state.updateDaily)  // on for a new install
    let u = UpdateController(state: state, appURL: URL(fileURLWithPath: "/nonexistent/Lumen.app"), current: "0.2.0")

    state.onboarded = false
    u.dailyTick()
    #expect(u.phase == .idle)
    #expect(store.object(forKey: "updateLastCheck") == nil)  // nothing asked during onboarding

    state.onboarded = true
    state.updateDaily = false
    #expect(store.object(forKey: "updateDailyCheck") as? Bool == false)
    #expect(!AppState(store: store).updateDaily)  // turned off stays off
    u.dailyTick()
    #expect(store.object(forKey: "updateLastCheck") == nil)  // off: nothing asked

    state.updateDaily = true
    // Checked within the last day: the tick still waits.
    store.set(Date(), forKey: "updateLastCheck")
    u.dailyTick()
    #expect(u.phase == .idle)
}

@MainActor
@Test func updateMenuFollowsThePhase() {
    let suite = "com.gnosyslabs.lumen.update-menu-tests"
    guard let store = UserDefaults(suiteName: suite) else { return }
    store.removePersistentDomain(forName: suite)
    defer { store.removePersistentDomain(forName: suite) }
    let u = UpdateController(state: AppState(store: store), appURL: URL(fileURLWithPath: "/nonexistent/Lumen.app"),
                             current: "0.2.0")
    #expect(u.menuTitle == "Check for Updates…" && u.menuEnabled)
}
