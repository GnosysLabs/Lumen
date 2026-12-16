import AppKit
import CoreGraphics
import Foundation
import LumenCore

/// Listen-only CGEventTap: tells the session when the user touches the mouse
/// or keyboard (stop, NACK) and when Esc is pressed twice (stop everything).
/// It never modifies or blocks events. Events Lumen posts carry
/// `Lumen.eventTag` and are ignored.
public final class UserInputTap {
    public var onDecision: ((InputArbiter.Decision, ObservedInput) -> Void)?
    /// Every Esc the user presses (not ours): stops speech and clears ink.
    public var onEscape: (() -> Void)?
    /// Whether commands are in flight (user input interrupts only then).
    public var agentBusy: () -> Bool = { false }
    public private(set) var arbiter = InputArbiter()
    public private(set) var error: String?
    let clock: SessionClock
    var tap: CFMachPort?
    var source: CFRunLoopSource?
    /// A second way to hear Esc. The tap needs Input Monitoring, which macOS
    /// can reset when the app is re-signed, and then key presses never reach
    /// it: Esc Esc did nothing. Key monitors need only Accessibility.
    var keyMonitors: [Any] = []
    var lastEscapeStamp: CGEventTimestamp = 0

    /// False when this Esc press already arrived the other way (the tap and
    /// a key monitor carry the same hardware timestamp).
    func firstSight(_ stamp: CGEventTimestamp) -> Bool {
        guard stamp == 0 || stamp != lastEscapeStamp else { return false }
        lastEscapeStamp = stamp
        return true
    }

    // A queued Quartz event can outlive the session. Pass an opaque number
    // through userInfo instead of a pointer to a potentially released object.
    private static let lock = NSLock()
    private static var nextID: UInt = 0
    private static let owners = NSMapTable<NSNumber, UserInputTap>.strongToWeakObjects()
    private var registration: UInt?

    public init(clock: SessionClock) { self.clock = clock }
    deinit { stop() }

    func register() -> UInt {
        Self.lock.withLock {
            Self.nextID += 1
            registration = Self.nextID
            Self.owners.setObject(self, forKey: NSNumber(value: Self.nextID))
            return Self.nextID
        }
    }

    static func owner(_ id: UInt) -> UserInputTap? {
        lock.withLock { owners.object(forKey: NSNumber(value: id)) }
    }

    public static let mask: CGEventMask = {
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                                    .leftMouseUp, .mouseMoved, .leftMouseDragged, .rightMouseDragged, .scrollWheel]
        return types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
    }()

    /// Reduce a CGEvent to what the arbiter needs. Pure; tests feed synthetic events.
    public static func observe(_ type: CGEventType, _ event: CGEvent, time: Double) -> ObservedInput? {
        let kind: ObservedInput.Kind
        switch type {
        case .keyDown: kind = .keyDown
        case .keyUp: kind = .keyUp
        case .flagsChanged: kind = .flagsChanged
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: kind = .mouseDown
        case .leftMouseUp, .rightMouseUp, .otherMouseUp: kind = .mouseUp
        case .mouseMoved: kind = .mouseMove
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: kind = .mouseDrag
        case .scrollWheel: kind = .scroll
        default: return nil
        }
        let isKey = kind == .keyDown || kind == .keyUp || kind == .flagsChanged
        let code = (kind == .keyDown || kind == .keyUp) ? UInt16(event.getIntegerValueField(.keyboardEventKeycode)) : nil
        let p = isKey ? nil : Optional(event.location)
        return ObservedInput(kind: kind, keyCode: code, userData: event.getIntegerValueField(.eventSourceUserData), time: time,
                             x: p.map { Double($0.x) }, y: p.map { Double($0.y) })
    }

    /// How much pointer motion counts as the user taking over.
    public var tolerance: PointerTolerance = .standard {
        didSet { arbiter.apply(tolerance) }
    }

    /// Feed one event through the arbiter (also used by tests).
    @discardableResult
    public func handle(_ input: ObservedInput) -> InputArbiter.Decision {
        if input.kind == .keyDown, input.keyCode == 53, !input.isOurs {
            onEscape?()
        }
        let d = arbiter.observe(input, agentBusy: agentBusy())
        if input.kind == .keyDown, input.keyCode == 53 {
            InputLog.write("esc ours=\(input.isOurs) decision=\(d)")
        }
        if d != .ignore { onDecision?(d, input) }
        return d
    }

    public func resetKillSwitch() { arbiter.killSwitch.reset() }

    /// Install on the main run loop. Needs Accessibility or Input Monitoring;
    /// returns false (and sets `error`) when the system refuses.
    @discardableResult
    public func start() -> Bool {
        if tap != nil { return true }
        let ref = UnsafeMutableRawPointer(bitPattern: register())
        let cb: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon, let me = UserInputTap.owner(UInt(bitPattern: refcon)) else {
                return Unmanaged.passUnretained(event)
            }
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                InputLog.write("tap disabled by macOS (\(type.rawValue)); re-enabling")
                if let t = me.tap { CGEvent.tapEnable(tap: t, enable: true) }
            } else if let o = UserInputTap.observe(type, event, time: me.clock.now()),
                      o.kind != .keyDown || o.keyCode != 53 || { InputLog.write("esc via tap"); return true }(),
                      o.keyCode != 53 || o.kind != .keyDown || me.firstSight(event.timestamp) {
                me.handle(o)
            }
            return Unmanaged.passUnretained(event)
        }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                        eventsOfInterest: Self.mask, callback: cb, userInfo: ref)
        else {
            stop()
            error = "cannot create the input tap (grant Accessibility or Input Monitoring)"
            InputLog.write("tap failed; " + InputLog.permissions())
            return false
        }
        InputLog.write("tap started; " + InputLog.permissions())
        tap = t
        source = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        watchEscape()
        return true
    }

    func watchEscape() {
        guard keyMonitors.isEmpty else { return }
        let feed: (NSEvent) -> Void = { [weak self] e in
            if e.keyCode == 53 { InputLog.write("esc via key monitor") }
            guard let self, e.keyCode == 53, !e.isARepeat, self.firstSight(e.cgEvent?.timestamp ?? 0) else { return }
            let tag = e.cgEvent?.getIntegerValueField(.eventSourceUserData) ?? 0
            self.handle(ObservedInput(kind: .keyDown, keyCode: 53, userData: tag, time: self.clock.now()))
        }
        // Global: Esc pressed in other apps. Local: Esc in Lumen's own windows.
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: feed) { keyMonitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { feed($0); return $0 }) {
            keyMonitors.append(m)
        }
    }

    public func stop() {
        keyMonitors.forEach { NSEvent.removeMonitor($0) }
        keyMonitors.removeAll()
        if let id = registration {
            Self.lock.withLock { Self.owners.removeObject(forKey: NSNumber(value: id)) }
            registration = nil
        }
        if let t = tap {
            CGEvent.tapEnable(tap: t, enable: false)
            CFMachPortInvalidate(t)
        }
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        tap = nil
        source = nil
    }
}
