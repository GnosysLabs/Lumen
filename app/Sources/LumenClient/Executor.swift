import AppKit
import ApplicationServices
import Foundation
import LumenCore

/// What happened when one command ran.
public struct ExecOutcome: Sendable {
    public var ok: Bool
    public var error: String?
    /// How it was done: "ax-press", "ax-focus", "ax-insert", "ax-value", "ax-confirm", "pid-events",
    /// "hid-events", "dry-run", "virtual", "noop".
    public var via: String
    /// Session-clock time when the OS event (or AX call) was issued.
    public var postedAt: Double?
    /// AX read-back and other facts for `computer.command.results.observed`.
    public var observed: [String: String]
    /// The OS events this command maps to (always filled, also in dry-run).
    public var planned: [OSEvent]
    /// Global point the companion should fly to, if any.
    public var cursor: CGPoint?
    /// For the user only (client log, pill), never sent to the brain: may
    /// name other apps, e.g. "Blocked by Slack".
    public var localNote: String?
    /// `point #N`: the element's frame now (global points), for the overlay.
    /// Local only, never sent.
    public var area: CGRect?

    public init(ok: Bool, error: String? = nil, via: String, postedAt: Double? = nil, observed: [String: String] = [:],
                planned: [OSEvent] = [], cursor: CGPoint? = nil)
    {
        self.ok = ok
        self.error = error
        self.via = via
        self.postedAt = postedAt
        self.observed = observed
        self.planned = planned
        self.cursor = cursor
    }

    public var observedJSON: JSONValue {
        var o: [String: JSONValue] = ["via": .string(via)]
        for (k, v) in observed { o[k] = .string(v) }
        return .object(o)
    }
}

/// Runs parsed commands in one of three modes.
///
/// * dry-run: plans OS events, posts nothing.
/// * background: AX first (press, focus, insert text, confirm), else
///   `CGEventPostToPid` to the target app; the real pointer never moves.
/// * drive: foreground input, with focused-field insertion and read-back.
///
/// Tracks held keys and buttons and releases them on stop, NACK or crash.
/// Every posted event carries `Lumen.eventTag`.
public final class Executor {
    public var mode: InputMode
    /// App name or bundle id to aim background input at; nil = the app under the point.
    public var targetApp: String?
    public let poster: EventPoster
    public let clock: SessionClock
    public private(set) var held = HeldState()
    /// Our own pid, never targeted.
    let ownPID = ProcessInfo.processInfo.processIdentifier
    /// Where the last pid-targeted command went (keyboard follows the last click).
    public private(set) var lastPID: pid_t?
    /// Background mode tries AX before events. Off = always CGEventPostToPid.
    public var preferAX = true
    /// OS events actually posted (not planned), for proofs and tests.
    public private(set) var postedCount = 0
    /// Element focused by the last background click, used by `type`.
    var lastFocused: AXNode?
    /// Drive mode with a target app refuses clicks that would land on another
    /// app's window. Sessions set this from the capture mode: on in Private
    /// mode, off when the whole screen is shared (the agent may act on any window).
    public var restrictClicksToTarget = true
    /// Drive mode with a target app: every on-screen window that can take the
    /// click now, front to back, marked when the target owns it; nil when the
    /// target is not running. Replaceable in tests.
    public lazy var windowStack: () -> [StackedWindow]? = { [unowned self] in
        guard let name = self.targetApp, let pid = Apps.find(name)?.processIdentifier else { return nil }
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        let own = OwnWindows.snapshot()
        return Self.clickStack(info, target: pid, own: self.ownPID, ownClickThrough: own.clickThrough, ownTakingClicks: own.takingClicks)
    }

    /// The windows a HID click can land on, front to back, from
    /// CGWindowListCopyWindowInfo rows (already front to back, all layers):
    /// floating panels, banners, the Dock, menus and popovers count like any
    /// window, so another app's on top of the target blocks the point. Rows
    /// with alpha 0 are dropped. Lumen's own windows are dropped only when
    /// they ignore mouse events (`ownClickThrough`, by window number), and
    /// the parts of those that still take clicks (`ownTakingClicks`, Quartz
    /// global points) go on top as blocking.
    static func clickStack(_ info: [[String: Any]], target pid: pid_t, own: pid_t,
                           ownClickThrough: Set<Int>, ownTakingClicks: [CGRect]) -> [StackedWindow] {
        var out = ownTakingClicks.map {
            StackedWindow(x: Double($0.minX), y: Double($0.minY), w: Double($0.width), h: Double($0.height), isTarget: false, owner: "Lumen")
        }
        for w in info {
            guard let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            if let a = (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, a <= 0 { continue }
            let owner = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
            if owner == own, let n = (w[kCGWindowNumber as String] as? NSNumber)?.intValue, ownClickThrough.contains(n) { continue }
            out.append(StackedWindow(x: Double(b["X"] ?? 0), y: Double(b["Y"] ?? 0), w: Double(b["Width"] ?? 0), h: Double(b["Height"] ?? 0),
                                     isTarget: owner == pid && owner != own, owner: w[kCGWindowOwnerName as String] as? String))
        }
        return out
    }
    /// The `off_target_window` error line for the brain, plus a note for the
    /// user only. Another app's name never goes to the brain or a model: the
    /// error says just "blocked by another app's window", and the owner's name
    /// (kCGWindowOwnerName; "Window Server" for the menu bar) goes into the
    /// local note for the client log and the pill.
    static func offTarget(app: String, blocker: StackedWindow?) -> (error: String, localNote: String?) {
        guard let blocker else {
            return ("off_target_window: that point is not on a visible part of \(app)'s windows (a gap or the border "
                + "around them); aim inside a visible part of the app", nil)
        }
        let name = blocker.owner.flatMap { $0.isEmpty ? nil : $0 }
        return ("off_target_window: blocked by another app's window", name.map { "Blocked by \($0)" } ?? "Blocked by another window")
    }

    /// The real pointer (Quartz points), where a press without a point lands.
    public var pointerLocation: () -> (x: Double, y: Double) = {
        let p = CGEvent(source: nil)?.location ?? .zero
        return (Double(p.x), Double(p.y))
    }

    /// The frontmost app's pid: where drive-mode key events land.
    public var frontmostPID: () -> pid_t? = { Apps.frontmost?.processIdentifier }
    // Drive binds a sequence to the app it actually opened or clicked. Keep
    // the field identity locally through submission, never its contents.
    var drivePID: pid_t?
    var typedField: AXNode?
    /// The app the last drive click landed in. Some apps (ChatGPT, other
    /// Electron apps) report no focused element at all, so a click into their
    /// text box is the only sign of where typing goes.
    var clickedPID: pid_t?
    var focusedNode: (pid_t) -> AXNode? = { pid in
        let app = AXNode.application(pid: pid)
        AXUIElementSetMessagingTimeout(app.element, 0.15)
        return app.focused
    }

    func resetDriveFocus() {
        drivePID = nil
        typedField = nil
        clickedPID = nil
    }

    /// How long drive mode waits for the target to come forward after a click.
    public var frontmostWait: Double = 0.5
    /// How long `axType` polls `AXValue` after an AX write returns success, so
    /// asynchronous AX trees (Chromium/Electron `contenteditable`) settle before
    /// falling back to key events (which would otherwise insert a duplicate copy).
    public var axTypeSettleTimeout: Double = 0.2
    var axTypeSleep: (useconds_t) -> Void = { usleep($0) }

    public init(mode: InputMode, targetApp: String? = nil, poster: EventPoster? = nil, clock: SessionClock = SessionClock()) {
        self.mode = mode
        self.targetApp = targetApp
        // Dry-run and Guide never get a poster that can reach the OS.
        self.poster = poster ?? (mode == .dryRun || mode == .guide ? RecordingPoster() : CGEventPoster())
        self.clock = clock
    }

    public var inputBackend: String {
        switch mode {
        case .dryRun, .guide: return "none"
        case .background: return "ax+pid"
        case .drive: return "cgevent"
        }
    }

    /// Guide mode's refusal, for every command that is not guide-safe.
    public static let guideRefusal = "guide_mode: Guide never acts; point, circle or say instead"

    // MARK: - Target resolution

    public func targetPID(at point: CGPoint?) -> pid_t? {
        if let name = targetApp {
            return Apps.find(name)?.processIdentifier
        }
        if let p = point, let pid = Apps.pidAt(p, excluding: [ownPID]) { return pid }
        if let last = lastPID { return last }
        if let f = Apps.frontmost?.processIdentifier, f != ownPID { return f }
        return nil
    }

    // MARK: - Execute

    public func execute(_ cmd: Command, mapping: Mapping?) -> ExecOutcome {
        // Guide never acts: refused before planning, so nothing is posted or held.
        if mode == .guide && !cmd.isGuideSafe {
            return ExecOutcome(ok: false, error: Self.guideRefusal, via: "none")
        }
        if cmd.element != nil {  // only executeElement acts on table ids
            return ExecOutcome(ok: false, error: "bad_command: element commands need an element table", via: "none")
        }
        if case .open(let name) = cmd { return open(name) }
        // The picture travels with the wire command; the session calls copyPicture.
        if case .copyRegion = cmd { return copyPicture(nil) }
        var planHeld = held
        let planned: [OSEvent]
        do {
            planned = try EventPlanner.plan(cmd, mapping: mapping, held: &planHeld)
        } catch {
            return ExecOutcome(ok: false, error: "no_frame_mapping", via: "none")
        }
        let cursor: CGPoint? = cmd.point.flatMap { p in
            mapping.map { m in let g = m.toGlobal(Double(p.x), Double(p.y)); return CGPoint(x: g.x, y: g.y) }
        }
        if cmd.isShow {  // points and ink: the overlay draws them, in every mode
            return ExecOutcome(ok: true, via: "overlay", postedAt: clock.now(), cursor: cursor)
        }
        switch mode {
        case .guide:
            // Only guide-safe commands get here, and they plan no input
            // (a wait plans a sleep, which the session runs off this queue).
            return ExecOutcome(ok: true, via: "noop", postedAt: clock.now(), cursor: cursor)
        case .dryRun:
            held = planHeld
            for e in planned { try? poster.post(e, to: .system) }
            return ExecOutcome(ok: true, via: cmd.isMutating || cursor != nil ? "dry-run" : "noop", postedAt: clock.now(),
                               planned: planned, cursor: cursor)
        case .drive:
            if poster is CGEventPoster, cmd.isMutating, !planned.isEmpty, !CGEventPoster.canPost {
                return ExecOutcome(ok: false, error: "accessibility_required", via: "none")
            }
            // A release without a point (`release_mouse`) always goes through.
            if targetApp != nil, restrictClicksToTarget, planned.contains(where: { $0.kind == .mouseDown || $0.kind == .scroll || ($0.kind == .mouseUp && $0.x != nil) }) {
                // HID events land on the frontmost window under the point:
                // refuse any where that is not the target app's.
                guard let stack = windowStack() else {
                    return ExecOutcome(ok: false, error: "no_target_app", via: "none", planned: planned, cursor: cursor)
                }
                if let off = CaptureSource.offTarget(planned, stack: stack, pointer: pointerLocation()) {
                    let msg = Self.offTarget(app: targetApp ?? "the target app", blocker: off.blocker)
                    var out = ExecOutcome(ok: false, error: msg.error, via: "none", planned: planned, cursor: cursor)
                    out.localNote = msg.localNote
                    return out
                }
            }
            var destination = PostTarget.system
            if planned.contains(where: { $0.kind == .keyDown || $0.kind == .unicode }) {
                guard let pid = frontmostPID(), pid != ownPID,
                      drivePID == nil || drivePID == pid else { return focusError() }
                if let name = targetApp, restrictClicksToTarget, Apps.find(name)?.processIdentifier != pid {
                    return focusError()
                }
                drivePID = pid
                if case .type(let text) = cmd {
                    return driveType(text, pid: pid)
                }
                if case .press(let keys) = cmd, keys.contains("return"), let field = typedField {
                    guard isFocused(field, pid: pid) else { return focusError() }
                    if keys == ["return"], held.isEmpty { destination = .process(pid) }
                }
                typedField = nil
            }
            let clicked = planned.contains { $0.kind == .mouseDown }
            let owner = clicked ? cursor.flatMap { Apps.pidAt($0, excluding: [ownPID]) } : nil
            let t = clock.now()
            do {
                try postAll(planned, to: destination)
            } catch {
                return ExecOutcome(ok: false, error: "\(error)", via: "hid-events", planned: planned, cursor: cursor)
            }
            if clicked {
                resetDriveFocus()
                drivePID = owner
                clickedPID = owner
            } else if case .press(let keys) = cmd, keys.contains("tab") && keys.contains("cmd") {
                resetDriveFocus()
            }
            let via = destination == .system ? "hid-events" : "pid-events"
            return ExecOutcome(ok: true, via: planned.isEmpty ? "noop" : via, postedAt: t, planned: planned, cursor: cursor)
        case .background:
            return background(cmd, planned: planned, planHeld: planHeld, cursor: cursor)
        }
    }

    func focusError() -> ExecOutcome {
        ExecOutcome(ok: false, error: "focus_changed", via: "none")
    }

    func isFocused(_ field: AXNode, pid: pid_t) -> Bool {
        guard let current = focusedNode(pid), CFEqual(current.element, field.element) else { return false }
        return frontmostPID() == pid
    }

    /// One key pair per character so native and web editors receive normal
    /// key and input events. Keep Unicode for characters outside the layout.
    /// Control characters require a literal selection write. Never convert
    /// them to Return or Tab, which could submit a form or switch fields.
    static func typingEvents(_ text: String, stroke: (String) -> KeyStroke? = KeyboardLayout.shared.resolveStroke) -> [OSEvent]? {
        guard !text.contains(where: { $0.isNewline || $0 == "\t" }) else { return nil }
        return text.map { ch in
            let string = String(ch)
            var event = OSEvent(.unicode, text: string)
            if ch.isASCII, let code = stroke(string), code.code <= 50 {
                event.keyCode = code.code
                event.flags = code.flags | (ch.isUppercase ? Keys.modifierFlags["shift"] ?? 0 : 0)
            }
            return event
        }
    }

    /// Short text (amounts, codes, names) goes at a human pace: web fields that
    /// reformat on every keystroke (Coinbase's amount box turns "14." into
    /// "14") drop characters that arrive in one burst. Long text stays fast.
    static func paced(_ evs: [OSEvent], text: String, ms: Int? = nil) -> [OSEvent] {
        let gap = ms ?? (text.count <= 40 ? 30 : 0)
        guard gap > 0, evs.count > 1 else { return evs }
        var out: [OSEvent] = []
        for (i, e) in evs.enumerated() {
            if i > 0 { out.append(OSEvent(.sleep, ms: gap)) }
            out.append(e)
        }
        return out
    }

    /// True when a field that formats numbers shows the amount that was typed:
    /// "14.50" may read back as "14.5", "$14.50" or "14.50 USD".
    static func sameAmount(_ text: String, shown: String) -> Bool {
        func number(_ s: String) -> Decimal? {
            let kept = s.filter { $0.isNumber || $0 == "." }
            guard !kept.isEmpty, kept.filter({ $0 == "." }).count <= 1 else { return nil }
            return Decimal(string: kept, locale: Locale(identifier: "en_US_POSIX"))
        }
        let t = text.trimmingCharacters(in: .whitespaces)
        guard t.range(of: #"^[$€£¥]?\s*[0-9][0-9,]*(\.[0-9]+)?$"#, options: .regularExpression) != nil,
              let want = number(t.replacingOccurrences(of: ",", with: "")),
              let got = number(shown.replacingOccurrences(of: ",", with: "")) else { return false }
        return want == got
    }

    /// AX supplies focus and read-back. A successful AXSelectedText write can
    /// leave a web editor completely unchanged, so type through its input path.
    func driveType(_ text: String, pid: pid_t) -> ExecOutcome {
        let deadline = Date().addingTimeInterval(frontmostWait)
        var field: AXNode?
        var reportsFocus = false
        var focused: AXNode?
        repeat {
            guard frontmostPID() == pid else { return focusError() }
            let node = focusedNode(pid)
            reportsFocus = reportsFocus || node != nil
            if let node { focused = node }
            if let node, node.pid == pid, node.enabled,
               node.isText || node.isSettable(kAXSelectedTextAttribute) {
                field = node
                break
            }
            if Date() >= deadline { break }
            usleep(20_000)
        } while true
        guard let field else {
            // The app tells macOS nothing about its focus: type where the last
            // click in this same app put the caret. The text cannot be read
            // back, so the result says so and the next screenshot decides.
            if !reportsFocus, clickedPID == pid { return opaqueType(text, pid: pid) }
            // Rich editors built on web content (Mail's message body, Notes,
            // many web apps) report a web area or group as focused, never a
            // text field. Type there when it is editable web content, or where
            // the last click in this app put the caret.
            if let focused, focused.pid == pid, !focused.isSecure,
               focused.role == "AXWebArea" || focused.attr("AXEditableAncestor") != nil || clickedPID == pid {
                return opaqueType(text, pid: pid)
            }
            return ExecOutcome(ok: false, error: "no_text_focus", via: "none")
        }
        guard !field.isSecure else { return ExecOutcome(ok: false, error: "secure_field", via: "none") }
        let empty = (field.attr(kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue == 0
        guard let before = field.value ?? (empty ? "" : nil) else {
            return ExecOutcome(ok: false, error: "unreadable_field", via: "none")
        }
        let selected = field.string(kAXSelectedTextAttribute)
        let keys = Self.typingEvents(text).map { Self.paced($0, text: text) }
        guard isFocused(field, pid: pid) else { return focusError() }
        let t = clock.now()
        let via: String
        if let keys {
            via = "pid-events"
            do {
                try postAll(keys, to: .process(pid))
            } catch {
                return ExecOutcome(ok: false, error: "text_unverified", via: via, postedAt: t)
            }
        } else {
            via = "ax-insert"
            guard field.set(kAXSelectedTextAttribute, text as CFString) else {
                return ExecOutcome(ok: false, error: "text_unverified", via: via, postedAt: t)
            }
        }
        // The whole field was meant to end up as this text: it was empty, or
        // all of it was selected (type #N, Cmd+A) so typing replaces it.
        let wholeField = before.isEmpty || (selected.map { !$0.isEmpty && $0 == before } ?? false)
        func landed() -> Bool {
            let replacedSame = selected == text && field.value == before && field.string(kAXSelectedTextAttribute) == ""
            if replacedSame { return true }
            if waitForAXInsert(text, before: before, field: AXTextField(field),
                               requireCountIncrease: !(selected?.contains(text) ?? false), timeout: 0.65) != nil { return true }
            return wholeField && Self.sameAmount(text, shown: field.value ?? "")
        }
        var confirmed = landed()
        if !confirmed, wholeField, keys != nil, text.count <= 40, isFocused(field, pid: pid) {
            // Characters were lost (a field that reformats as you type): clear
            // it and type once more, slowly.
            selectAllText(field, pid: pid)
            if let slow = Self.typingEvents(text).map({ Self.paced($0, text: text, ms: 120) }) {
                try? postAll(slow, to: .process(pid))
                confirmed = landed()
            }
        }
        guard confirmed, isFocused(field, pid: pid) else {
            var out = ExecOutcome(ok: false, error: "text_unverified", via: via, postedAt: t, planned: keys ?? [])
            // What the field shows now, so the planner can see what went wrong
            // ("1450" for "14.50") instead of retrying blind.
            if let shown = field.value { out.observed["field_text"] = String(shown.prefix(80)) }
            return out
        }
        typedField = field
        return ExecOutcome(ok: true, via: via, postedAt: t, observed: ["text": "verified"], planned: keys ?? [])
    }

    /// Typing for apps that expose no accessibility focus. Line breaks become
    /// Shift+Return, which adds a line in chat boxes instead of sending.
    func opaqueType(_ text: String, pid: pid_t) -> ExecOutcome {
        let shift = Keys.flags(for: ["shift"])
        var keys: [OSEvent] = []
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        for (i, line) in lines.enumerated() {
            if i > 0 {
                keys += [OSEvent(.keyDown, key: "shift", flags: shift), OSEvent(.keyDown, key: "return", flags: shift),
                         OSEvent(.keyUp, key: "return", flags: shift), OSEvent(.keyUp, key: "shift")]
            }
            guard let evs = Self.typingEvents(String(line).replacingOccurrences(of: "\t", with: "    "))
                .map({ Self.paced($0, text: text) }) else {
                return ExecOutcome(ok: false, error: "no_text_focus", via: "none")
            }
            keys += evs
        }
        guard frontmostPID() == pid else { return focusError() }
        let t = clock.now()
        do {
            try postAll(keys, to: .process(pid))
        } catch {
            return ExecOutcome(ok: false, error: "text_unverified", via: "pid-events", postedAt: t)
        }
        return ExecOutcome(ok: true, via: "pid-events", postedAt: t, observed: ["text": "unverified"], planned: keys)
    }

    func postAll(_ evs: [OSEvent], to target: PostTarget) throws {
        do {
            for e in evs {
                try poster.post(e, to: target)
                if e.kind != .sleep { postedCount += 1 }
                // Track only events actually posted, including partial chords and drags.
                switch e.kind {
                case .keyDown:
                    if let key = e.key, !held.keys.contains(key) { held.keys.append(key) }
                case .keyUp: held.keys.removeAll { $0 == e.key }
                case .mouseDown: held.button = e.button
                case .mouseUp: held.button = nil
                default: break
                }
            }
        } catch {
            releaseAll()
            throw error
        }
    }

    func background(_ cmd: Command, planned: [OSEvent], planHeld: HeldState, cursor: CGPoint?) -> ExecOutcome {
        func fail(_ why: String) -> ExecOutcome { ExecOutcome(ok: false, error: why, via: "none", planned: planned, cursor: cursor) }

        switch cmd {
        case .say, .done, .note, .taskAdd, .taskActivate, .taskDone:
            return ExecOutcome(ok: true, via: "noop", postedAt: clock.now(), planned: planned)
        case .wait(let ms):
            usleep(useconds_t(max(0, ms)) * 1000)
            return ExecOutcome(ok: true, via: "noop", postedAt: clock.now(), planned: planned)
        case .inspect:
            guard let p = cursor, let pid = targetPID(at: p) else { return fail("no_target_app") }
            let node = AXNode.application(pid: pid).element(at: p)
            return ExecOutcome(ok: true, via: "ax-read", postedAt: clock.now(), observed: node?.summary ?? [:], planned: planned, cursor: cursor)
        default:
            break
        }

        guard let pid = targetPID(at: cursor) else { return fail("no_target_app") }
        if !held.isEmpty && lastPID != pid {
            releaseAll()
            return fail("target_changed")
        }
        lastPID = pid
        let app = AXNode.application(pid: pid)

        // AX first.
        switch preferAX ? cmd : .wait(ms: 0) {
        case .click(_, _, let button, let count) where button == .left && count == 1:
            if let p = cursor, let hit = app.elementOrDeepest(at: p) {
                if let out = axClick(hit, planned: planned, cursor: p) { return out }
            }
        case .type(let text):
            if let out = axType(text, app: app, planned: planned) { return out }
        case .press(let keys) where keys.count == 1:
            if let out = axPress(keys[0], app: app, planned: planned) { return out }
        default:
            break
        }

        // Fallback: events to the process; the real pointer stays put.
        let t = clock.now()
        do {
            try postAll(planned, to: .process(pid))
        } catch {
            return fail("\(error)")
        }
        var observed: [String: String] = ["pid": String(pid)]
        if let f = app.focused { observed.merge(f.summary.mapValues { $0 }, uniquingKeysWith: { a, _ in a }) }
        return ExecOutcome(ok: true, via: planned.isEmpty ? "noop" : "pid-events", postedAt: t, observed: observed, planned: planned, cursor: cursor)
    }

    /// Press a button-like element, or focus a text element.
    func axClick(_ hit: AXNode, planned: [OSEvent], cursor: CGPoint) -> ExecOutcome? {
        var node: AXNode? = hit
        for _ in 0..<4 {
            guard let n = node else { break }
            if n.isText {
                let t = clock.now()
                guard n.set(kAXFocusedAttribute, kCFBooleanTrue) else { return nil }
                lastFocused = n
                var obs = n.summary
                obs["focused"] = String(AXNode.application(pid: n.pid).focused.map { CFEqual($0.element, n.element) } ?? false)
                return ExecOutcome(ok: true, via: "ax-focus", postedAt: t, observed: obs, planned: planned, cursor: cursor)
            }
            if AXNode.pressRoles.contains(n.role), n.actions.contains(kAXPressAction) {
                let t = clock.now()
                guard n.perform(kAXPressAction) else { return nil }
                return ExecOutcome(ok: true, via: "ax-press", postedAt: t, observed: n.summary, planned: planned, cursor: cursor)
            }
            node = n.parent
        }
        return nil
    }

    /// Testable seam for `axType`: wraps the AX attributes of one focused text field.
    struct AXTextField {
        var isSecure: Bool
        var readValue: () -> String?
        var isSettable: (String) -> Bool
        var set: (String, String) -> Bool
        var summary: () -> [String: String]

        init(_ node: AXNode) {
            isSecure = node.isSecure
            readValue = { node.value }
            isSettable = { node.isSettable($0) }
            set = { node.set($0, $1 as CFString) }
            summary = { node.summary }
        }

        init(isSecure: Bool = false, readValue: @escaping () -> String?, isSettable: @escaping (String) -> Bool,
             set: @escaping (String, String) -> Bool, summary: @escaping () -> [String: String] = { ["role": "AXTextArea"] })
        {
            self.isSecure = isSecure
            self.readValue = readValue
            self.isSettable = isSettable
            self.set = set
            self.summary = summary
        }
    }

    static func normalizeAXText(_ s: String) -> String {
        s.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    static func occurrenceCount(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var count = 0
        var start = haystack.startIndex
        while let range = haystack.range(of: needle, range: start..<haystack.endIndex) {
            count += 1
            start = range.upperBound
        }
        return count
    }

    /// True when `after` reflects inserting `text` into `before`, allowing
    /// editor normalization (e.g. Electron/Chromium `contenteditable` reporting
    /// `"\n"` when empty and `text + "\n"` after insert, or NBSP spaces).
    static func didAXInsert(_ text: String, before: String, after: String, requireCountIncrease: Bool) -> Bool {
        let normText = normalizeAXText(text)
        guard !normText.isEmpty else { return false }
        let normBefore = normalizeAXText(before)
        let normAfter = normalizeAXText(after)
        guard normAfter != normBefore, normAfter.contains(normText) else { return false }
        if requireCountIncrease && normBefore.contains(normText) {
            return occurrenceCount(of: normText, in: normAfter) > occurrenceCount(of: normText, in: normBefore)
        }
        return true
    }

    func waitForAXInsert(_ text: String, before: String, field: AXTextField, requireCountIncrease: Bool, timeout: Double? = nil) -> String? {
        let stepUs: useconds_t = 10_000  // 10 ms
        let maxPolls = max(0, Int(((timeout ?? axTypeSettleTimeout) * 1000 / 10).rounded()))
        for attempt in 0...maxPolls {
            let after = field.readValue() ?? ""
            if Self.didAXInsert(text, before: before, after: after, requireCountIncrease: requireCountIncrease) {
                return after
            }
            if attempt < maxPolls { axTypeSleep(stepUs) }
        }
        return nil
    }

    /// Insert text into the focused text element of the app.
    func axType(_ text: String, app: AXNode, planned: [OSEvent]) -> ExecOutcome? {
        let candidates = [app.focused, lastFocused].compactMap { $0 }.filter { $0.isText && $0.pid == app.pid }
        guard let node = candidates.first else { return nil }
        return axType(text, field: AXTextField(node), planned: planned)
    }

    func axType(_ text: String, field: AXTextField, planned: [OSEvent]) -> ExecOutcome? {
        guard !text.isEmpty else { return nil }
        let before = field.readValue() ?? ""
        let t = clock.now()
        // 1) Replace the selection (inserts at the caret, like typing).
        if field.isSettable(kAXSelectedTextAttribute), field.set(kAXSelectedTextAttribute, text) {
            if field.isSecure {
                return ExecOutcome(ok: true, via: "ax-insert", postedAt: t, observed: field.summary(), planned: planned)
            }
            if let after = waitForAXInsert(text, before: before, field: field, requireCountIncrease: false) {
                var obs = field.summary()
                obs["value"] = after
                return ExecOutcome(ok: true, via: "ax-insert", postedAt: t, observed: obs, planned: planned)
            }
        }
        // 2) Set the whole value. Empty Chromium/Electron `contenteditable`
        // fields report `"\n"` as their empty-block sentinel; drop it so we do
        // not prepend a stray leading newline/space before the dictated text.
        let nextValue = (before == "\n" || before == "\r\n") && !text.hasPrefix("\n") ? text : before + text
        if field.isSettable(kAXValueAttribute), field.set(kAXValueAttribute, nextValue) {
            if field.isSecure {
                return ExecOutcome(ok: true, via: "ax-value", postedAt: clock.now(), observed: field.summary(), planned: planned)
            }
            if let after = waitForAXInsert(text, before: before, field: field, requireCountIncrease: true) {
                var obs = field.summary()
                obs["value"] = after
                return ExecOutcome(ok: true, via: "ax-value", postedAt: clock.now(), observed: obs, planned: planned)
            }
        }
        return nil
    }

    /// Return confirms and Escape cancels the focused element when it supports it.
    func axPress(_ key: String, app: AXNode, planned: [OSEvent]) -> ExecOutcome? {
        guard let f = app.focused else { return nil }
        let action: String
        switch key {
        case "return": action = kAXConfirmAction
        case "escape": action = kAXCancelAction
        default: return nil
        }
        guard f.actions.contains(action) else { return nil }
        let t = clock.now()
        guard f.perform(action) else { return nil }
        return ExecOutcome(ok: true, via: "ax-confirm", postedAt: t, observed: f.summary, planned: planned)
    }

    // MARK: - open "name"

    /// Name -> app or folder on this Mac (OpenTarget), else a running app by
    /// name or bundle id. Replaceable in tests.
    public var resolveOpen: (String) -> OpenTarget? = { name in
        let fm = FileManager.default
        let isFolder: (String) -> Bool = { p in
            var dir: ObjCBool = false
            return fm.fileExists(atPath: p, isDirectory: &dir) && dir.boolValue && !NSWorkspace.shared.isFilePackage(atPath: p)
        }
        if let t = OpenTarget.resolve(name, home: fm.homeDirectoryForCurrentUser.path, isFolder: isFolder,
                                      list: { (try? fm.contentsOfDirectory(atPath: $0)) ?? [] }) {
            return t
        }
        if !name.hasPrefix("/"), !name.hasPrefix("~"), let url = Apps.find(name)?.bundleURL { return .app(path: url.path) }
        return nil
    }

    /// Opens the app (NSWorkspace) or the folder (in Finder). `activate`:
    /// bring it forward (drive); background opens without taking focus.
    /// Returns an error string or nil. Replaceable in tests.
    var openedPID: pid_t?
    public lazy var performOpen: (OpenTarget, Bool) -> String? = { [unowned self] target, activate in
        let ws = NSWorkspace.shared
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = activate
        let done = DispatchSemaphore(value: 0)
        var process: NSRunningApplication?
        switch target {
        case .app(let path):
            ws.openApplication(at: URL(fileURLWithPath: path), configuration: cfg) { app, e in
                if e == nil { process = app }
                done.signal()
            }
        case .folder(let path):
            // Finder, never the folder's default handler: a folder only ever shows in Finder.
            guard let finder = ws.urlForApplication(withBundleIdentifier: "com.apple.finder") else { return "open_failed" }
            ws.open([URL(fileURLWithPath: path, isDirectory: true)], withApplicationAt: finder, configuration: cfg) { app, e in
                if e == nil { process = app }
                done.signal()
            }
        }
        if done.wait(timeout: .now() + 5) == .timedOut { return "open_timeout" }
        guard let process else { return "open_failed" }
        self.openedPID = process.processIdentifier
        return nil
    }

    /// With a target app, `open` may only bring that app forward.
    func isTargetApp(_ path: String) -> Bool {
        guard let t = targetApp?.lowercased() else { return true }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        if let running = Apps.find(t)?.bundleURL?.standardizedFileURL, running == url { return true }
        if url.deletingPathExtension().lastPathComponent.lowercased() == t { return true }
        return Bundle(url: url)?.bundleIdentifier?.lowercased() == t
    }

    /// `open "name"`: no input events. Dry-run resolves and reports only.
    /// Background opens without bringing anything forward; drive brings it
    /// forward. A session with a target app opens only that app. What the
    /// brain gets back is the kind (app or folder), never another app's name.
    func open(_ name: String) -> ExecOutcome {
        func fail(_ why: String) -> ExecOutcome { ExecOutcome(ok: false, error: why, via: "none") }
        // execute() refuses this first in Guide; kept here too so no path opens an app.
        if mode == .guide { return fail(Self.guideRefusal) }
        guard let target = resolveOpen(name) else { return fail("open_not_found") }
        let kind: String
        switch target {
        case .app(let path):
            kind = "app"
            if !isTargetApp(path) { return fail("off_target_app") }
        case .folder:
            kind = "folder"
            if targetApp != nil { return fail("off_target_app") }
        }
        if mode == .dryRun {
            return ExecOutcome(ok: true, via: "dry-run", postedAt: clock.now(), observed: ["open": kind])
        }
        let t = clock.now()
        openedPID = nil
        if let err = performOpen(target, mode == .drive) { return fail(err) }
        if mode == .drive {
            resetDriveFocus()
            let pid: pid_t?
            switch target {
            case .app(let path): pid = openedPID ?? runningPID(path)
            case .folder: pid = openedPID ?? Apps.find("com.apple.finder")?.processIdentifier
            }
            guard let pid, pid != ownPID, waitFrontmost(pid) else { return fail("app_not_active") }
            drivePID = pid
        }
        // Background opens without bringing the app forward, so nothing says
        // where the next keys go: a `press cmd+l` straight after `open
        // "Safari"` came back as no_target_app, or went to the app used before.
        // The app just opened is now the one that receives pointless commands
        // (keys, typing) until a click names another.
        if mode == .background, case .app(let path) = target, held.isEmpty, let pid = runningPID(path) {
            lastPID = pid
        }
        return ExecOutcome(ok: true, via: "workspace", postedAt: t, observed: ["open": kind])
    }

    // MARK: - copy X Y W H

    /// Largest picture accepted for the clipboard (a full 1280 px frame as PNG is well under this).
    public static let maxClipboardPNG = 12 * 1024 * 1024

    /// Puts PNG data on the general pasteboard. Replaceable in tests.
    public var writeClipboard: (Data) -> Bool = { png in
        guard NSImage(data: png) != nil else { return false }
        let pb = NSPasteboard.general
        pb.clearContents()
        return pb.setData(png, forType: .png)
    }

    /// `copy X Y W H`: the picture the brain sent with the command goes to the
    /// clipboard. No input events. Dry-run reports only; Guide refuses.
    public func copyPicture(_ png: Data?) -> ExecOutcome {
        func fail(_ why: String) -> ExecOutcome { ExecOutcome(ok: false, error: why, via: "none") }
        if mode == .guide { return fail(Self.guideRefusal) }
        guard let png, !png.isEmpty, png.count <= Self.maxClipboardPNG,
              png.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { return fail("bad_command: copy came without a picture") }
        if mode == .dryRun {
            return ExecOutcome(ok: true, via: "dry-run", postedAt: clock.now(), observed: ["copied": "picture"])
        }
        let t = clock.now()
        guard writeClipboard(png) else { return fail("copy_failed") }
        return ExecOutcome(ok: true, via: "clipboard", postedAt: t, observed: ["copied": "picture"])
    }

    /// The running process for an app bundle path. Replaceable in tests.
    public var runningPID: (String) -> pid_t? = { path in
        let url = URL(fileURLWithPath: path).standardizedFileURL
        return NSWorkspace.shared.runningApplications.first { $0.bundleURL?.standardizedFileURL == url }?.processIdentifier
    }

    // MARK: element commands (press #N, type #N "...", focus #N)

    /// Act on an element of an `ax.elements` table. Refuses an element that
    /// is not in the target app (`off_target_element`) and one whose role,
    /// name or frame changed since the table was sent (`stale_target`).
    /// Dry-run only re-reads it. Otherwise the AX action comes first; when the
    /// element has none, the command falls back to a click or typed keys at
    /// the element (the same path, and checks, as pixel commands).
    public func executeElement(_ cmd: Command, node: AXNode, expected: ElementSnapshot, mapping: Mapping?) -> ExecOutcome {
        func fail(_ why: String, _ detail: String? = nil) -> ExecOutcome {
            ExecOutcome(ok: false, error: why, via: "none", observed: detail.map { ["detail": $0] } ?? [:])
        }
        if mode == .guide && !cmd.isGuideSafe { return fail(Self.guideRefusal) }
        let pid: pid_t
        if let name = targetApp {
            guard let p = Apps.find(name)?.processIdentifier else { return fail("no_target_app") }
            pid = p
        } else {
            // Whole screen: the table was read from the app in front. Act only
            // while that app is still in front, so a hidden window is never used.
            guard let front = frontmostPID(), front == expected.pid else {
                return fail("stale_target", "another app is in front")
            }
            pid = front
        }
        guard expected.pid == pid, node.pid == pid else { return fail("off_target_element") }
        let now = ElementReader.snapshot(node)
        if let why = ElementCheck.changed(expected, now) { return fail("stale_target", why) }
        guard let now else { return fail("stale_target", "element gone") }
        let center = now.center.map { CGPoint(x: $0.x, y: $0.y) }
        if cmd.isShow {
            // Re-read and checked like any element line; then only shown.
            var out = ExecOutcome(ok: true, via: "overlay", postedAt: clock.now(), observed: node.summary, cursor: center)
            if now.frame.count == 4 { out.area = CGRect(x: now.frame[0], y: now.frame[1], width: now.frame[2], height: now.frame[3]) }
            return out
        }
        if case .focusElement = cmd {} else if !now.enabled { return fail("element_disabled") }
        if mode == .dryRun {
            return ExecOutcome(ok: true, via: "dry-run", postedAt: clock.now(), observed: node.summary, cursor: center)
        }
        if !held.isEmpty && lastPID != pid {
            releaseAll()
            return fail("target_changed")
        }
        lastPID = pid
        let app = AXNode.application(pid: pid)
        let t = clock.now()

        func focus() -> Bool {
            guard node.set(kAXFocusedAttribute, kCFBooleanTrue) else { return false }
            lastFocused = node
            return true
        }
        // The pixel path at the element's centre, for elements without the AX action.
        func atCenter(_ c: Command) -> ExecOutcome {
            guard let p = center, let m = mapping, let shot = m.toShot(Double(p.x), Double(p.y)) else {
                return fail("no_frame_mapping")
            }
            switch c {
            case .click: return execute(.click(x: shot.x, y: shot.y, button: .left, count: 1), mapping: m)
            default: return execute(c, mapping: m)
            }
        }

        switch cmd {
        case .pressElement:
            if node.isText {
                if focus() { return ExecOutcome(ok: true, via: "ax-focus", postedAt: t, observed: node.summary, cursor: center) }
            } else if node.actions.contains(kAXPressAction), node.perform(kAXPressAction) {
                return ExecOutcome(ok: true, via: "ax-press", postedAt: t, observed: node.summary, cursor: center)
            }
            return atCenter(.click(x: 0, y: 0, button: .left, count: 1))
        case .focusElement:
            if focus() { return ExecOutcome(ok: true, via: "ax-focus", postedAt: t, observed: node.summary, cursor: center) }
            return atCenter(.click(x: 0, y: 0, button: .left, count: 1))
        case .typeElement(_, let text):
            var out = typeIntoElement(text, pid: pid, mapping: mapping, focus: focus,
                                      matchesFocus: { self.isFocused(node, pid: pid) },
                                      selectAll: { self.selectAllText(node, pid: pid) },
                                      axInsert: { self.axType(text, app: app, planned: []) },
                                      clickCenter: { atCenter(.click(x: 0, y: 0, button: .left, count: 1)) })
            if out.ok { out.cursor = center }
            return out
        default:
            return fail("bad_command: not an element command")
        }
    }

    /// Only insert in the exact element we found. AX focus by itself does
    /// not bring an app forward. Background mode can act without activation.
    func typeIntoElement(_ text: String, pid: pid_t, mapping: Mapping?, focus: () -> Bool,
                         matchesFocus: () -> Bool = { false }, selectAll: () -> Void = {},
                         axInsert: () -> ExecOutcome?,
                         clickCenter: () -> ExecOutcome) -> ExecOutcome {
        if (mode == .drive && frontmostPID() != pid) || !focus() {
            let click = clickCenter()
            guard click.ok else { return click }
        }
        if mode == .drive {
            guard waitFrontmost(pid), matchesFocus() else {
                return ExecOutcome(ok: false, error: "off_target_element", via: "none")
            }
            drivePID = pid
            selectAll()  // `type #N` fills the field: what was there is replaced
            return execute(.type(text: text), mapping: mapping)
        }
        selectAll()
        if let out = axInsert() { return out }
        let prevPreferAX = preferAX
        preferAX = false
        defer { preferAX = prevPreferAX }
        return execute(.type(text: text), mapping: mapping)  // keys to the focused field
    }

    /// Select all of a text field's text so typing replaces it. Through
    /// accessibility first; where the app ignores that (many web fields),
    /// Cmd+A to the app, whose focus is already this field.
    func selectAllText(_ node: AXNode, pid: pid_t) {
        guard node.isText, !node.isSecure else { return }
        let count = (node.attr(kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue ?? (node.value?.utf16.count ?? 0)
        guard count > 0 else { return }  // empty: nothing to replace
        var range = CFRange(location: 0, length: count)
        if let v = AXValueCreate(.cfRange, &range), node.set(kAXSelectedTextRangeAttribute, v),
           let sel = node.string(kAXSelectedTextAttribute), sel.utf16.count == count {
            return
        }
        guard mode == .drive, frontmostPID() == pid else { return }
        let cmd = Keys.flags(for: ["cmd"])
        try? postAll([OSEvent(.keyDown, key: "cmd", flags: cmd), OSEvent(.keyDown, key: "a", flags: cmd),
                      OSEvent(.keyUp, key: "a", flags: cmd), OSEvent(.keyUp, key: "cmd")], to: .process(pid))
        usleep(60_000)
    }

    func waitFrontmost(_ pid: pid_t) -> Bool {
        let deadline = Date().addingTimeInterval(frontmostWait)
        while true {
            if frontmostPID() == pid { return true }
            if Date() >= deadline { return false }
            usleep(20_000)
        }
    }

    // MARK: - Stop

    /// Release every held key and button. Returns the names released
    /// (for `computer.input.nack.released`).
    @discardableResult
    public func releaseAll() -> [String] {
        let names = held.names
        guard !names.isEmpty else { return [] }
        let evs = EventPlanner.releaseAll(&held)
        switch mode {
        case .dryRun, .guide: break
        case .drive: for e in evs { try? poster.post(e, to: .system) }
        case .background:
            if let pid = lastPID { for e in evs { try? poster.post(e, to: .process(pid)) } }
        }
        return names
    }
}
