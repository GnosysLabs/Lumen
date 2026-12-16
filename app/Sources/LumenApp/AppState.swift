import AppKit
import AVFoundation
import Combine
import LumenClient
import LumenCore
import Security

/// One executed line and its six clocks (ms), for the popover and History.
struct Step: Identifiable, Codable, Equatable {
    enum Status: String, Codable { case done, active, waiting, todo, failed }
    var id: String  // cmd_id
    var line: String
    var text: String  // plain words: "Typed \"Jev\""
    var status: Status
    var ok = true
    var via = ""
    var see: Double?, send: Double?, think: Double?, act: Double?, app: Double?, check: Double?
    var waitedMs: Double?  // confirmation wait inside Act
    var totalMs: Double { [see, send, think, act, app, check].compactMap { $0 }.reduce(0, +) }
}

struct TaskRecord: Identifiable, Codable, Equatable {
    /// A UUID the app assigns when it first sees the task. Older history.json
    /// records kept the brain's task id here; they still load.
    var id: String
    /// "<brain session>/<task id>": the brain numbers tasks from 1 in every
    /// session, so the raw task id is not unique. Nil in older records.
    var run: String?
    var title: String
    var state: String  // active | queued | done | stopped
    var started: Date
    var ended: Date?
    var mode: String
    var notes: [String] = []
    var steps: [Step] = []
    var duration: Double { (ended ?? Date()).timeIntervalSince(started) }
    var landed: Bool { state == "done" }
    var writtenAnswer: String? {
        for step in steps.reversed() where step.ok {
            if case .draw(let drawing) = CommandParser.parse(step.line)?.command, drawing.shape == .answer {
                return drawing.text
            }
        }
        return nil
    }
}

/// A request waiting for the brain. A string literal is a typed request.
struct PendingText: Equatable, ExpressibleByStringLiteral {
    var text: String
    var replay = false
    init(text: String, replay: Bool = false) {
        self.text = text
        self.replay = replay
    }
    init(stringLiteral value: String) { self.init(text: value) }
}

/// History bookkeeping: brain events land on the record of their own run.
enum TaskBook {
    static func run(session: String?, task: String) -> String { "\(session ?? "")/\(task)" }

    /// Applies a task update; a task first seen gets a new record (fresh
    /// UUID, start time and mode) even when an older run had the same task id.
    static func update(_ t: TaskUpdated, session: String?, mode: String, in tasks: inout [TaskRecord], now: Date = Date()) {
        let key = run(session: session, task: t.task_id)
        if let i = tasks.firstIndex(where: { $0.run == key }) {
            tasks[i].state = t.state
            tasks[i].title = t.title
            if let n = t.notes { tasks[i].notes = n }
            if t.state == "done" || t.state == "stopped" { tasks[i].ended = tasks[i].ended ?? now }
        } else {
            let ended: Date? = t.state == "done" || t.state == "stopped" ? now : nil
            tasks.insert(TaskRecord(id: UUID().uuidString, run: key, title: t.title, state: t.state, started: now, ended: ended,
                                    mode: mode, notes: t.notes ?? []), at: 0)
        }
    }

    /// The active task of this session (never a stale record from history).
    static func activeIndex(session: String?, in tasks: [TaskRecord]) -> Int? {
        let prefix = run(session: session, task: "")
        return tasks.firstIndex { $0.state == "active" && ($0.run?.hasPrefix(prefix) ?? false) }
    }

    /// Records a finished command as a step of the active task, matching
    /// command ids within that record only.
    static func record(_ step: Step, session: String?, in tasks: inout [TaskRecord]) {
        guard let i = activeIndex(session: session, in: tasks) else { return }
        if let j = tasks[i].steps.firstIndex(where: { $0.id == step.id }) { tasks[i].steps[j] = step } else { tasks[i].steps.append(step) }
    }

    /// The step a clock report belongs to: command ids restart with each
    /// brain session, so only this session's records are searched.
    static func stepIndex(cmd: String, session: String?, in tasks: [TaskRecord]) -> (Int, Int)? {
        let prefix = run(session: session, task: "")
        for i in tasks.indices where tasks[i].run?.hasPrefix(prefix) ?? false {
            if let j = tasks[i].steps.firstIndex(where: { $0.id == cmd }) { return (i, j) }
        }
        return nil
    }
}

enum ConnectionStatus: Equatable { case off, connecting, connected, unreachable(String) }

/// The brain uses Listening between tasks even when the client microphone is closed.
struct MenuBarActivity {
    let label: BuddyState
    let microphoneOpen: Bool

    var displayLabel: BuddyState {
        guard label == .idle || label == .listening else { return label }
        return microphoneOpen ? .listening : .idle
    }

    var isActive: Bool {
        microphoneOpen || label == .thinking || label == .working || label == .waiting
    }
}

/// App-wide state. Settings persist in UserDefaults, history in Application
/// Support, API keys in the Keychain (never in files).
final class AppState: ObservableObject {
    /// Where settings persist. `--self-test` swaps in a throwaway suite before
    /// `shared` is first touched, so a test never changes the user's settings.
    /// Only the app's entry points set it. Tests pass their own store to
    /// `init(store:)` instead: tests run in parallel, and one that swapped this
    /// global changed the settings another test's AppState read.
    static var store = UserDefaults.standard
    /// Where task memory lives; `--self-test` points it at its own folder.
    static var memoryDirectory = MemoryStore.defaultDirectory
    static let shared = AppState(memory: MemoryStore(directory: memoryDirectory))

    @Published var mode: InputMode {
        didSet {
            defaults.set(mode.rawValue, forKey: "mode")
            if mode != oldValue, session != nil {
                // A mode is negotiated at session creation. Reconnect now so a
                // talk shortcut works without first submitting a typed task.
                connect()
            }
        }
    }
    @Published var brainURL: String { didSet { defaults.set(brainURL, forKey: "brainURL") } }
    @Published var provider: String { didSet { defaults.set(provider, forKey: "provider") } }
    @Published var model: String { didSet { defaults.set(model, forKey: "model") } }
    @Published var driveConsent: Bool { didSet { defaults.set(driveConsent, forKey: "driveConsent"); if !driveConsent && mode == .drive { mode = .background } } }
    /// Ask before sending, deleting, paying or entering credentials (default
    /// on). Off: Lumen never asks. Sent to the brain in session.create.
    @Published var confirmRisky: Bool { didSet { defaults.set(confirmRisky, forKey: "confirmRisky"); captureChanged(oldValue != confirmRisky) } }
    @Published var countdown: Int {
        didSet {
            let clamped = min(10, max(1, countdown))
            if clamped != countdown {
                countdown = clamped
                return
            }
            defaults.set(countdown, forKey: "countdown")
            session?.confirmCountdown = Double(countdown)
        }
    }
    @Published var showBuddy: Bool { didSet { defaults.set(showBuddy, forKey: "showBuddy"); overlay.model.visible = showBuddy } }
    @Published var followCursor: Bool { didSet { defaults.set(followCursor, forKey: "followCursor"); overlay.model.followPointer = followCursor } }
    @Published var letModelSeeLumen: Bool {
        didSet {
            defaults.set(letModelSeeLumen, forKey: "seeLumen")
            captureChanged(oldValue != letModelSeeLumen)
        }
    }
    /// Drawings (Settings > General): the model may draw on screen, sees its
    /// own drawings in the frames (on by default, so it can check them), and
    /// the companion glides at this speed.
    @Published var drawingOn: Bool {
        didSet { defaults.set(drawingOn, forKey: "drawingOn"); overlay.drawing.store.setPaused(!drawingOn) }
    }
    @Published var drawingsVisible: Bool {
        didSet {
            defaults.set(drawingsVisible, forKey: "drawingsVisible")
            overlay.drawing.setVisibleToModel(drawingsVisible)
            captureChanged(oldValue != drawingsVisible)
        }
    }
    @Published var cursorSpeed: Theme.Buddy.Speed {
        didSet { defaults.set(cursorSpeed.rawValue, forKey: "cursorSpeed"); Theme.Buddy.speed = cursorSpeed }
    }
    @Published var onboarded: Bool { didSet { defaults.set(onboarded, forKey: "onboarded") } }
    /// `screen` (default): the whole display goes to the model. `app`: Private
    /// mode, only `privateApp`'s windows.
    @Published var captureMode: CaptureMode { didSet { defaults.set(captureMode.rawValue, forKey: "captureMode"); captureChanged(oldValue != captureMode) } }
    @Published var privateApp: String { didSet { defaults.set(privateApp, forKey: "privateApp"); captureChanged(oldValue != privateApp && captureMode == .app) } }
    /// The companies the user accepted in the disclosure (what Lumen
    /// sends, and to whom). Stored as a set, so turning Live on or switching
    /// the model to a company not in it asks again before any frame or audio
    /// goes there.
    @Published var consent: Disclosure.Consent {
        didSet { defaults.set(consent.stored, forKey: "disclosureRecipients") }
    }
    /// Live was asked for, but its company is not accepted yet: the
    /// disclosure names it, and accepting turns Live on.
    @Published var wantsLive = false
    /// Who receives data right now (with the Live model while Live is on or asked for).
    var shownRecipients: [String] { recipients(includeLive: live || wantsLive) }
    /// Accepted, and the acceptance covers everyone who would receive data now.
    /// No frame is sent before this (connect() waits for it).
    var disclosureAccepted: Bool { consent.covers(shownRecipients) }
    /// Set when something wanted to connect before the disclosure was accepted.
    @Published var needsDisclosure = false
    /// Shows the disclosure window (set by the app delegate).
    var showDisclosure: () -> Void = {}

    @Published var autoStartBrain: Bool { didSet { defaults.set(autoStartBrain, forKey: "autoStartBrain") } }
    /// Settings > Startup: check GitHub for a signed newer release once a day.
    /// On by default. It asks before downloading and again before installing;
    /// turned off, Lumen makes no update request until "Check for Updates..." is clicked.
    @Published var updateDaily: Bool { didSet { defaults.set(updateDaily, forKey: "updateDailyCheck") } }
    /// Set by the update controller: one line in the popover when the daily check found a release during a task.
    @Published var updateNote: String?
    /// Told after each brain start (updates: two failures in a row offer the previous version).
    var brainHealth: (Bool) -> Void = { _ in }
    /// The popover's "Download…" on the update note (set by the app delegate).
    var openUpdate: () -> Void = {}
    /// `cohere`: Cohere Transcribe 2 Nano on this Mac (MLX), downloaded once.
    enum SpeechInput: String { case whisper, server, automatic, cohere }
    /// The Cohere model's download state (Settings > Voice, setup).
    let cohereModel = CohereModel()
    @Published var speechInput: SpeechInput {
        didSet { defaults.set(speechInput.rawValue, forKey: "speechInput") }
    }
    var voiceLocal: Bool { speechInput != .automatic }
    static var whisperInstalled: Bool {
        let fm = FileManager.default
        return ["/opt/homebrew/bin/whisper-cli", "/usr/local/bin/whisper-cli"].contains(where: fm.isExecutableFile)
            && fm.fileExists(atPath: BrainProcess.installURL.deletingLastPathComponent().appendingPathComponent("ggml-small.en.bin").path)
    }
    /// Spoken language, ISO 639-1 ("" = detect).
    @Published var voiceLanguage: String { didSet { defaults.set(voiceLanguage, forKey: "voiceLanguage") } }
    /// How much pointer motion counts as "you took control" in Drive and Dry-run.
    @Published var pointerTolerance: PointerTolerance {
        didSet {
            defaults.set(pointerTolerance.rawValue, forKey: "pointerTolerance")
            if pointerTolerance != oldValue, session != nil { connect() }  // the input tap reads it at session start
        }
    }

    // Spoken replies (Settings > Voice). Applied to the next session.
    @Published var voiceOn: Bool { didSet { defaults.set(voiceOn, forKey: "voiceOn"); speechChanged() } }
    @Published var voiceEngine: SpeechSettings.Engine { didSet { defaults.set(voiceEngine.rawValue, forKey: "voiceEngine"); speechChanged() } }
    @Published var voiceName: String { didSet { defaults.set(voiceName, forKey: "voiceName"); speechChanged() } }
    @Published var voiceRate: Double { didSet { defaults.set(voiceRate, forKey: "voiceRate"); speechChanged() } }

    var speechSettings: SpeechSettings {
        SpeechSettings(enabled: voiceOn, engine: voiceEngine, voice: voiceName.isEmpty ? nil : voiceName, rate: voiceRate)
    }

    /// The running session keeps its engine; swap it for the new settings.
    func speechChanged() {
        session?.setSpeech(speechSettings, key: { KeychainStore.read(account: "OPENAI_API_KEY") })
    }

    /// "Play a test reply" (onboarding and Settings > Voice): one fixed line in
    /// the picked voice. No microphone, no brain. The cloud voice sends only
    /// this line to OpenAI, and only with its key saved; otherwise it plays on this Mac.
    static let testReplyText = "Hi, I'm Lumen. Hold the talk keys and tell me what to do."
    var testVoice: SpeechEngine?

    func playTestReply(_ text: String = AppState.testReplyText) {
        testVoice?.stop()
        var s = speechSettings
        s.enabled = true
        testVoice = Speech.make(s, openAIKey: { KeychainStore.read(account: "OPENAI_API_KEY") })
        testVoice?.speak(text)
    }

    /// Opens onboarding again (Settings > General). Set by the app delegate.
    var runOnboarding: () -> Void = {}

    /// Shortcuts, microphone and memory (one JSON value in UserDefaults).
    @Published var companion: CompanionSettings {
        didSet {
            companion.save(to: defaults)
            if companion.talk != oldValue.talk || companion.stop != oldValue.stop || companion.open != oldValue.open {
                shortcutsChanged?()
            }
            if companion.memoryEnabled != oldValue.memoryEnabled { sendMemory() }
        }
    }
    /// Set by the app delegate: re-register the global shortcuts.
    var shortcutsChanged: (() -> Void)?
    /// A shortcut another app or macOS already holds, in plain words.
    @Published var shortcutNote: String?
    /// Why the open shortcut does not work on this Mac (set when shortcuts
    /// are registered); nil when it works. Settings and onboarding show it.
    @Published var openShortcutNote: String?
    /// The open shortcut, only when it works on this Mac.
    var workingOpenShortcut: Shortcut? { openShortcutNote == nil ? companion.open : nil }
    /// Set on the launch where a saved ⌃Space was changed to ⌃⇧Space.
    @Published var talkMovedNote: String?
    /// The latest answer Lumen gave in words (Copy / Insert).
    @Published var answer: String?
    @Published var answerNote: String?
    let memory: MemoryStore
    let loginItem: LaunchAtLogin
    let microphones: AudioInputListing
    var pasteboard: PasteboardWriting = SystemPasteboard()

    @Published var status: ConnectionStatus = .off
    @Published var label: BuddyState = .idle
    @Published var tasks: [TaskRecord] = []
    @Published var draft = ""
    @Published var listening = false
    @Published private(set) var handsFree = false
    /// Hands-free acts only on phrases that start with "Lumen" (on by default).
    @Published var wakeWord: Bool { didSet { defaults.set(wakeWord, forKey: "wakeWord") } }
    /// Hands-free can run where the brain transcribes on this Mac by itself.
    var handsFreeEngine: Bool { speechInput == .whisper || speechInput == .cohere }
    @Published private(set) var transcribing = false
    @Published private(set) var hearingSpeech = false
    private var detector = HandsFreeDetector()
    private var resumeAfter = 0.0
    @Published var live = false
    @Published var liveDetail: String?
    @Published var liveError: String?
    @Published var requestError: String?
    @Published var captureError: String?
    @Published var localDictation = false
    @Published var settingsPane = SettingsView.Pane.general
    @Published var historySelection: String?
    @Published var historyQuery = ""
    @Published var keyAccount = "OPENAI_API_KEY"
    var hideCommandBox: () -> Void = {}
    var liveName: String {
        let p = liveProvider.lowercased()
        return p.hasPrefix("openrouter") ? "OpenRouter" : p.hasPrefix("gemini") ? "Gemini" : "OpenAI"
    }
    /// The live provider as the menu shows it.
    var liveTitle: String {
        switch liveProvider {
        case LiveProviders.openRouterGemini: return "Gemini 3.8 Live via OpenRouter"
        case LiveProviders.openRouterGPT: return "GPT Realtime via OpenRouter"
        default:
            if liveName == "OpenRouter" { return liveProvider.split(separator: ":", maxSplits: 1).last.map(String.init) ?? "OpenRouter" }
            return liveName == "OpenAI" ? "OpenAI Realtime" : "Gemini Live"
        }
    }
    var liveAccount: String {
        ["Gemini": "GEMINI_API_KEY", "OpenRouter": "OPENROUTER_API_KEY"][liveName] ?? "OPENAI_API_KEY"
    }

    // A separately started brain can have its own keys. Let it answer the handshake.
    var liveNeedsKey: Bool {
        let env = ProcessInfo.processInfo.environment
        if liveName == "Gemini", env["GOOGLE_API_KEY"]?.isEmpty == false { return false }
        return brain.running && !keyIsSaved(liveAccount) && env[liveAccount]?.isEmpty != false
    }

    func selectLiveProvider(_ spec: String) {
        guard spec != liveProvider else { return }
        endLive(notify: true)
        wantsLive = false
        liveProvider = LiveProviders.forApp(spec)
        keyAccount = liveAccount
        liveError = nil
        brainSettingsChanged()
    }

    @Published var liveProvider: String { didSet { defaults.set(liveProvider, forKey: "liveProvider") } }
    /// One line about the brain: who runs it, or what went wrong, in plain words.
    @Published var brainNote: String?
    /// "Use my ChatGPT plan": is the user's Codex CLI there and signed in (category only).
    @Published var chatgptSignIn: ChatGPTPlan.SignIn = .unchecked
    /// The first-run dry run: nil = not run, else what happened.
    @Published var demo: DemoState = .idle

    enum DemoState: Equatable { case idle, running, done(planned: Int, said: String), failed(String) }

    let defaults: UserDefaults
    let overlay = OverlayController()
    let brain = BrainProcess()
    /// Keychain read for the brain we start; `--self-test` reads nothing.
    var brainKeys: ([String]) -> [String: String] = { KeychainStore.keys(for: $0) }
    /// Is a key saved for this account (existence only); `--shot` answers without the Keychain.
    var keyIsSaved: (String) -> Bool = { AppState.keyPresence.has($0) }
    /// Remembered for a few seconds: the popover's model card asks on every redraw.
    static let keyPresence = KeyPresence(lookup: { KeychainStore.has(account: $0) })
    /// `--self-test` sessions: no screen capture (plain gray frames instead),
    /// no input tap, no Drop flight and no voice, so its dry run asks for no
    /// permission, records nothing, draws nothing on screen and stays silent.
    var quietSessions = false
    @Published var pendingText: [PendingText] = []
    var forcedMode: InputMode?
    var session: ClientSession?
    let mic = MicStreamer()
    var audioSeq: UInt32 = 0
    var confirmStarted: [String: Date] = [:]
    /// The brain session task and command ids belong to (set on connect).
    var brainSession: String?

    /// `store`: where settings persist (default: `AppState.store`, read once here).
    init(store: UserDefaults = AppState.store, memory: MemoryStore = MemoryStore(),
         loginItem: LaunchAtLogin = LaunchAtLogin(), microphones: AudioInputListing = CoreAudioInputs()) {
        self.defaults = store
        self.memory = memory
        self.loginItem = loginItem
        self.microphones = microphones
        let d = store
        // Not ⌃Space on a Mac where macOS switches the input source on it: the
        // default, and a saved ⌃Space once (the popover says so). Sample and
        // self-test settings keep the plain default.
        var talkMoved = false
        if d === UserDefaults.standard {
            let loaded = CompanionSettings.load(from: d, symbolicHotKeys: AppState.symbolicHotKeys,
                                                keyboardSources: AppState.keyboardSources)
            companion = loaded.settings
            talkMoved = loaded.moved
        } else {
            companion = CompanionSettings.load(from: d)
        }
        // Drive is the only mode: Lumen uses the real mouse and keyboard, and
        // Esc twice stops it. Background, Guide and Dry-run are gone from the app.
        mode = .drive
        brainURL = d.string(forKey: "brainURL") ?? Lumen.defaultBrainURL
        provider = d.string(forKey: "provider") ?? "OpenAI"
        model = d.string(forKey: "model") ?? "gpt-6-luna"
        driveConsent = true
        rules = d.string(forKey: "rules") ?? ""
        confirmRisky = d.object(forKey: "confirmRisky") as? Bool ?? true
        let storedCountdown = d.object(forKey: "countdown") as? Int ?? 10
        countdown = min(10, max(1, storedCountdown))
        showBuddy = d.object(forKey: "showBuddy") as? Bool ?? true
        followCursor = d.object(forKey: "followCursor") as? Bool ?? true
        letModelSeeLumen = d.bool(forKey: "seeLumen")
        drawingOn = d.object(forKey: "drawingOn") as? Bool ?? true
        drawingsVisible = d.object(forKey: "drawingsVisible") as? Bool ?? true
        cursorSpeed = Theme.Buddy.Speed(rawValue: d.string(forKey: "cursorSpeed") ?? "") ?? .normal
        onboarded = d.bool(forKey: "onboarded")
        captureMode = CaptureMode(rawValue: d.string(forKey: "captureMode") ?? "") ?? .defaultMode
        privateApp = d.string(forKey: "privateApp") ?? ""
        consent = Disclosure.Consent()
        liveProvider = LiveProviders.forApp(d.string(forKey: "liveProvider"))
        autoStartBrain = d.object(forKey: "autoStartBrain") as? Bool ?? true
        updateDaily = d.object(forKey: "updateDailyCheck") as? Bool ?? true  // on unless turned off
        speechInput = d.string(forKey: "speechInput").flatMap(SpeechInput.init(rawValue:))
            ?? (d.bool(forKey: "voiceLocal") ? .server : (CohereModel.supportedHere ? .cohere : .automatic))
        voiceLanguage = d.string(forKey: "voiceLanguage") ?? ""
        wakeWord = d.object(forKey: "wakeWord") as? Bool ?? true
        // Answers are written on screen; speaking them is opt-in (off until turned on).
        voiceOn = d.object(forKey: "voiceOn") as? Bool ?? false
        voiceEngine = SpeechSettings.Engine(rawValue: d.string(forKey: "voiceEngine") ?? "") ?? .system  // cloud is opt-in
        voiceName = d.string(forKey: "voiceName") ?? ""
        voiceRate = d.object(forKey: "voiceRate") as? Double ?? 0.5
        pointerTolerance = PointerTolerance(rawValue: d.string(forKey: "pointerTolerance") ?? "") ?? .standard
        tasks = HistoryStore.load()
        for i in tasks.indices where tasks[i].state == "active" {
            tasks[i].state = "stopped"
            tasks[i].ended = tasks[i].started
            tasks[i].notes.append("Lumen closed before this task finished.")
        }
        // Before the set existed a plain flag was stored. An old `true`
        // counts as accepted for the current recipients (Live off): turning
        // Live on, or a new company, asks again.
        consent = Disclosure.Consent.load(stored: d.stringArray(forKey: "disclosureRecipients"),
                                          legacyAccepted: d.bool(forKey: "disclosureAccepted"),
                                          legacyRecipients: { self.recipients(includeLive: false) })
        if d.object(forKey: "disclosureAccepted") != nil {
            d.set(consent.stored, forKey: "disclosureRecipients")
            d.removeObject(forKey: "disclosureAccepted")
        }
        if talkMoved { talkMovedNote = SystemShortcuts.movedNote() }
        Theme.Buddy.speed = cursorSpeed  // didSet does not run in init
        overlay.drawing.setVisibleToModel(drawingsVisible)
        if !drawingOn { overlay.drawing.store.setPaused(true) }
    }

    /// macOS's own shortcut table and enabled keyboards (read-only preferences).
    static var symbolicHotKeys: [String: Any]? {
        UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys")
    }
    static var keyboardSources: Int {
        SystemShortcuts.keyboardSources(
            UserDefaults(suiteName: "com.apple.HIToolbox")?.array(forKey: "AppleEnabledInputSources") as? [[String: Any]])
    }

    var providerSpec: String { BrainLaunch.spec(provider: provider, model: model) }

    /// Voice flags for the brain we start (a brain someone else runs keeps its own).
    var brainArguments: [String] {
        if speechInput == .whisper { return ["--stt", "whisper-cli", "--stt-language", "en"] }
        if speechInput == .cohere {
            // Cohere knows 14 languages; anything else is left to its own detection.
            let known: Set<String> = ["ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh"]
            return ["--stt", "cohere-local"] + (known.contains(voiceLanguage) ? ["--stt-language", voiceLanguage] : [])
        }
        return BrainLaunch.Voice(local: voiceLocal, language: voiceLanguage).serveArguments
    }

    /// What the connected brain says about its speech-to-text
    /// (`session.created.voice_local`); nil before it says so or for an older brain.
    @Published var brainReportsVoiceLocal: Bool?

    /// True only when the connected brain reported that the voice stays on
    /// this Mac: what the disclosure says, and what drops the Live model's
    /// company from the recipients. The setting alone never counts.
    var voiceStaysLocal: Bool { BrainLaunch.Voice.staysLocal(brainReported: brainReportsVoiceLocal) }

    func setSpeechInput(_ input: SpeechInput) {
        guard input != speechInput else { return }
        speechInput = input
        liveError = nil
        requestError = nil
        if input == .cohere, !CohereModel.installed { cohereModel.download { [weak self] in self?.brainSettingsChanged() } }
        if voiceLocal {
            wantsLive = false
            endLive(notify: true)
        }
        brainSettingsChanged()
    }

    func setVoiceLocal(_ on: Bool) {
        setSpeechInput(on ? (CohereModel.supportedHere ? .cohere : Self.whisperInstalled ? .whisper : .server) : .automatic)
    }

    // MARK: - What leaves the Mac

    /// Who receives data: the model's company, the Live model's (only while
    /// Live is on), and OpenAI when its key is saved (speech-to-text and the
    /// safety check).
    func recipients(includeLive: Bool) -> [String] {
        Disclosure.recipients(provider: provider, model: model, liveProvider: includeLive ? LiveProviders.forApp(liveProvider) : nil,
                              openAIKey: keyIsSaved("OPENAI_API_KEY"), localBaseURL: localBaseURL,
                              voiceLocal: voiceStaysLocal)
    }

    /// Where the Local (Ollama) model runs, as the brain will read it.
    var localBaseURL: String? {
        let config = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/lumen/config.toml")
        return Disclosure.ollamaBaseURL(env: ProcessInfo.processInfo.environment,
                                        configText: try? String(contentsOf: config, encoding: .utf8))
    }

    var disclosureText: String {
        Disclosure.firstRun(recipients: shownRecipients, voiceLocal: voiceStaysLocal, memoryOn: companion.memoryEnabled)
    }

    /// The app Private mode shares, nil when none is picked.
    var sharedApp: String? { privateApp.isEmpty ? nil : privateApp }

    var menuBarActivity: MenuBarActivity {
        MenuBarActivity(label: status == .connected ? label : .idle, microphoneOpen: listening || (live && mic.running))
    }

    var canStop: Bool {
        menuBarActivity.isActive || current != nil || live || wantsLive || recordingEnded ||
            transcribing || !pendingText.isEmpty || scheduledInsert != nil || insertPending
    }

    /// The streaming indicator line, while connected.
    var sendingText: String {
        Disclosure.indicator(capture: captureMode, targetApp: sharedApp, recipients: recipients(includeLive: live),
                             active: menuBarActivity.isActive, voiceLocal: voiceStaysLocal || (localDictation && !live),
                             microphoneOpen: menuBarActivity.microphoneOpen)
    }

    /// Apps Private mode can share: running apps with a Dock icon, not Lumen.
    static func shareableApps() -> [String] {
        let own = ProcessInfo.processInfo.processIdentifier
        let names = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != own }
            .compactMap(\.localizedName)
        return Array(Set(names)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// A capture change takes effect on a fresh session.
    func captureChanged(_ changed: Bool) {
        guard changed, session != nil else { return }
        connect()
    }

    func acceptDisclosure() {
        let wanted = needsDisclosure  // something tried to connect before
        let liveWanted = wantsLive
        consent.accept(shownRecipients)
        needsDisclosure = false
        wantsLive = false
        if liveWanted {
            setLive(true)  // connects too when needed
        } else if wanted || !pendingText.isEmpty || demo == .running {
            connect()
        }
    }

    /// Shown under the disclosure when it comes back: the companies added
    /// since the user last agreed (nil on the first run).
    var disclosureNewLine: String? {
        consent.accepted == nil ? nil : Disclosure.newRecipientsLine(consent.unaccepted(shownRecipients))
    }

    var menuBarTitle: String {
        Disclosure.menuBarTitle(capture: captureMode, targetApp: sharedApp, recipients: recipients(includeLive: live),
                                active: menuBarActivity.isActive)
    }

    /// What the session gets: Demo forces dry run whatever the mode switch says.
    var effectiveMode: InputMode {
        BrainLaunch.effectiveMode(requested: forcedMode ?? mode, provider: provider, driveConsent: driveConsent)
    }

    /// Keychain accounts handed to the brain we start, as environment variables
    /// of that process only: the selected provider's, the Live model's, and
    /// OpenAI's (speech-to-text, safety checker). Read only for our own brain.
    var keyAccountsForBrain: [String] {
        BrainLaunch.brainKeyAccounts(provider: provider, liveProvider: LiveProviders.forApp(liveProvider))
    }

    /// What to say when the app uses a brain it did not start.
    var externalBrainNote: String {
        let account = BrainLaunch.provider(named: provider).keyAccount
        return BrainLaunch.externalBrainNote(brainURL: brainURL, provider: provider,
                                             keySaved: account.map { KeychainStore.has(account: $0) } ?? false)
    }

    /// Plain-words check before a real run: does the picked provider have a key?
    var missingKey: String? {
        let p = BrainLaunch.provider(named: provider)
        guard let account = p.keyAccount, !KeychainStore.has(account: account) else { return nil }
        return "\(p.name) needs a key. Paste it in Settings > Models."
    }

    var current: TaskRecord? { tasks.first { $0.state == "active" } }
    var recent: [TaskRecord] { Array(tasks.filter { $0.state != "active" }.prefix(3)) }

    // MARK: - Session

    private var connectionAttempt = UUID()

    private func finishSession() {
        cancelInsert()
        cancelRecording()
        endLive(notify: false)
        if let i = TaskBook.activeIndex(session: brainSession, in: tasks) {
            tasks[i].state = "stopped"
            tasks[i].ended = Date()
            tasks[i].notes.append("The connection ended before this task finished.")
            HistoryStore.save(tasks)
        }
        label = .idle
        localDictation = false
    }

    /// Start the local brain if needed (and allowed), then open the session.
    func connect() {
        if session != nil { finishSession() }
        captureError = nil
        let attempt = UUID()
        connectionAttempt = attempt
        session?.close()
        session = nil
        brainReportsVoiceLocal = nil  // the next brain says for itself
        // Nothing is captured or sent before the user accepted the disclosure.
        guard disclosureAccepted else {
            status = .off
            needsDisclosure = true
            showDisclosure()
            return
        }
        guard let url = BrainLaunch.sessionURL(brainURL) else {
            let why = "Enter a valid ws:// or wss:// address in Settings > Brain."
            status = .unreachable(why)
            brainNote = why
            failPending(why)
            return
        }
        status = .connecting
        guard autoStartBrain, BrainLaunch.localEndpoint(url.absoluteString) != nil else {
            brainNote = brain.running ? nil : externalBrainNote  // keys are never pushed to a brain we did not start
            openSession(at: url)
            return
        }
        brainNote = brain.running ? nil : "Starting the brain"
        let accounts = keyAccountsForBrain
        let read = brainKeys
        brain.ensure(brainURL: url.absoluteString, providerSpec: providerSpec, arguments: brainArguments,
                     keys: { read(accounts) }) { [weak self] outcome in
            // A newer connect() owns the session now; this completion is stale.
            guard let self, self.connectionAttempt == attempt else { return }
            if case .failed = outcome { self.brainHealth(false) } else if outcome == .started { self.brainHealth(true) }
            switch outcome {
            case .started:
                self.brainNote = nil
                self.openSession(at: url)
            case .alreadyRunning:
                self.brainNote = self.brain.running ? nil : self.externalBrainNote
                self.openSession(at: url)
            case .failed(let why):
                self.brainNote = why
                self.status = .unreachable(why)
                self.failPending(why)
            }
        }
    }

    /// A key or the model changed: restart the brain we started so it picks them up.
    func brainSettingsChanged() {
        switch BrainLaunch.settingsChange(brainRunning: brain.running, sessionOpen: session != nil) {
        case .nothing:
            return
        case .reconnect:
            connect()  // re-apply the effective mode (Demo = dry run)
        case .restart:
            // Close the old session synchronously. BrainProcess.ensure compares
            // provider, speech arguments and key fingerprint on its serial queue.
            connect()
        }
    }

    /// Applies a provider or model change; replaced in tests to count calls.
    lazy var applyBrainSettings: () -> Void = { [unowned self] in self.brainSettingsChanged() }

    /// Onboarding's model cards. On Run onboarding again while connected, the
    /// running brain and session switch to the new model at once, so frames
    /// never keep going to the old company while the menu bar names the new
    /// one; on a first run nothing is connected yet and nothing else happens.
    /// ChatGPT plan restarts through `setUseChatGPTPlan`.
    func chooseModel(_ name: String) {
        if name == ChatGPTPlan.providerName { setUseChatGPTPlan(true); return }
        guard provider != name else { return }
        if name == "Demo" {
            useDemoModel()
        } else {
            provider = name
            model = BrainLaunch.provider(named: name).defaultModel
        }
        applyBrainSettings()
    }

    func failPending(_ why: String) {
        cancelRecording()
        endLive(notify: false)
        if draft.isEmpty, let first = pendingText.first, !first.replay, forcedMode == nil { draft = first.text }
        pendingText.removeAll()
        if demo == .running {
            demo = .failed(why)
            forcedMode = nil  // the next session uses the mode the user picked
        }
    }

    func openSession(at url: URL) {
        session?.close()
        var cfg = SessionConfig()
        cfg.brainURL = url
        cfg.mode = effectiveMode
        cfg.driveConsent = driveConsent
        cfg.captureMode = captureMode
        cfg.targetApp = captureMode == .app ? sharedApp : nil  // Private mode: input and capture stay in that app
        cfg.confirmations = confirmRisky
        cfg.confirmCountdown = Double(countdown)
        cfg.captureEnabled = disclosureAccepted
        cfg.pointerTolerance = pointerTolerance
        cfg.capture.includeOwnWindows = letModelSeeLumen
        overlay.setVisibleToCapture(letModelSeeLumen)
        cfg.drawingsVisible = drawingsVisible
        overlay.drawing.setVisibleToModel(drawingsVisible)
        cfg.speakLive = true
        cfg.speech = speechSettings
        // Read only when the cloud voice is picked; it stays in this process.
        cfg.speechKey = { KeychainStore.read(account: "OPENAI_API_KEY") }
        if quietSessions {
            cfg.captureEnabled = false
            cfg.blankFrames = true
            cfg.inputTap = false
            cfg.flyToTargets = false
            cfg.speakLive = false
            cfg.speech = nil  // silent: no spoken `say`, no Keychain read for a cloud voice
            cfg.speechKey = { nil }
        }
        let s = ClientSession(config: cfg, overlay: overlay)
        bindSession(s)
        s.start()
    }

    func bindSession(_ s: ClientSession) {
        s.events.connected = { [weak self, weak s] created in
            guard let self, let s, self.session === s else { return }
            self.status = .connected
            self.brainSession = created.session
            self.brainReportsVoiceLocal = created.voice_local
            self.localDictation = created.push_to_talk_local == true && self.brain.running
            self.rememberedTaskIDs.removeAll()
            self.sendMemory()  // before any queued request, so its plan gets it
            self.sendRules()
            self.flushRecording(final: true)
            let queued = self.pendingText
            self.pendingText.removeAll()
            if !queued.isEmpty, self.effectiveMode == .drive || self.effectiveMode == .background { self.hideCommandBox() }
            queued.forEach { self.session?.sendText($0.text, replay: $0.replay) }
            // Wait for the session handshake before starting Live.
            if self.live && !self.voiceLocal && !self.voiceStaysLocal {
                s.startLive(provider: LiveProviders.forApp(self.liveProvider))
            } else if self.live {
                self.endLive(notify: false)
            }
        }
        s.events.disconnected = { [weak self, weak s] why in
            // A session we closed on purpose (reconnect, demo) reports late; ignore it.
            guard let self, let s, self.session === s else { return }
            self.status = .unreachable(why)
            self.brainNote = why
            self.finishSession()
            self.failPending(why)
            self.session = nil
        }
        s.events.captureError = { [weak self, weak s] why in
            guard let self, let s, self.session === s else { return }
            self.captureError = why
        }
        s.events.frame = { [weak self, weak s] _ in
            guard let self, let s, self.session === s, self.captureError != nil else { return }
            self.captureError = nil
        }
        s.events.liveState = { [weak self, weak s] l in
            guard let self, let s, self.session === s else { return }
            if !l.on {
                self.endLive(notify: false)
                self.liveError = l.error
                return
            }
            guard self.live else { s.stopLive(); return }
            self.startLiveMicrophone()
        }
        s.events.liveTranscript = { [weak self, weak s] transcript in
            guard let self, let s, self.session === s, transcript.final == true, transcript.role == "agent" else { return }
            self.showAnswer(transcript.text)
            if self.liveName != "Gemini" && self.voiceOn { s.speaker?.speak(transcript.text) }
        }
        s.events.liveActivity = { [weak s] activity in
            if activity.who == "user" && activity.active { s?.stopSpeaking() }
        }
        s.events.say = { [weak self] text in
            self?.demoSaid = text
            self?.showAnswer(text)
        }
        s.events.label = { [weak self, weak s] l in
            guard let self, let s, self.session === s else { return }
            self.label = BuddyState(label: l.label)
            if self.label == .listening && !self.menuBarActivity.microphoneOpen {
                self.overlay.model.set(state: .idle)
            }
            if self.handsFree && self.label == .paused { self.cancelRecording() }
        }
        s.events.task = { [weak self] t in self?.taskUpdated(t) }
        s.events.commandDone = { [weak self] c, out in
            if c.line.hasPrefix("type ") { self?.insertFinished(ok: out.ok, dryRun: c.mode == InputMode.dryRun.rawValue) }
            self?.commandDone(c, out)
        }
        s.events.stopped = { [weak self, weak s] in
            guard let self, let s, self.session === s else { return }
            self.cancelRequests()
        }
        s.events.error = { [weak self, weak s] e in
            guard let self, let s, self.session === s else { return }
            if e.code == "insert" || e.code == "bad_event" { self.insertFinished(ok: false, dryRun: false) }
            self.transcribing = false
            self.requestError = e.message
        }
        s.events.audioIgnored = { [weak self, weak s] wakeOnly in
            guard let self, let s, self.session === s else { return }
            self.transcribing = false
            guard self.handsFree else { return }
            // "Lumen" alone: show that it is listening for the request.
            self.overlay.model.set(state: .listening, text: wakeOnly ? "Yes?" : nil)
        }
        s.events.clock = { [weak self] c in self?.clock(c) }
        s.events.log = { NSLog("Lumen: %@", $0) }
        status = .connecting
        session = s
    }

    /// `replay`: History's "Replay in Dry-run". The title may have been written
    /// by the model or the Live model, so the brain starts it as a model task
    /// (origin "model") and it never becomes a remembered task or preference.
    func ask(_ text: String, replay: Bool = false) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        requestError = nil
        if let session, status == .connected, disclosureAccepted {
            if effectiveMode == .drive || effectiveMode == .background { hideCommandBox() }
            session.sendText(t, replay: replay)  // also resumes input after a stop
        } else {
            // Sent once the session is up (the brain may take a few seconds to start).
            pendingText.append(PendingText(text: t, replay: replay))
            draft = ""
            if status != .connecting { connect() }
            return
        }
        draft = ""
    }

    // MARK: - First-run dry run

    var demoSaid = ""
    var demoTaskID: String?

    /// Onboarding's "Use the Demo model": the scripted model, no key, no network.
    func useDemoModel() {
        provider = "Demo"
        model = BrainLaunch.provider(named: "Demo").defaultModel
    }

    /// A safe first run: a dry-run session (nothing is posted to any app) with
    /// the picked model, or the scripted Demo model when no key is set.
    func runDemo() {
        if let missing = missingKey {
            demo = .failed(missing + " Or go back and pick the Demo model.")
            return
        }
        demo = .running
        demoInstant = false
        demoSaid = ""
        demoTaskID = nil
        forcedMode = .dryRun
        pendingText = ["Find the most obvious button on screen and say what it does. Dry run: do not change anything."]
        connect()
    }

    /// The first value moment, before any key: an instant command in a dry
    /// run. The brain matches "scroll down" before any model call, so it
    /// works with no model key and makes no network call.
    var demoInstant = false
    static let instantDemoText = "scroll down"

    func runInstantDemo() {
        demo = .running
        demoInstant = true
        demoSaid = ""
        demoTaskID = nil
        forcedMode = .dryRun
        pendingText = [PendingText(text: Self.instantDemoText)]
        connect()
    }

    /// Called from task updates; finishes the demo and returns to the chosen mode.
    func demoProgress(_ t: TaskUpdated) {
        guard demo == .running else { return }
        if demoTaskID == nil { demoTaskID = t.task_id }
        guard t.task_id == demoTaskID, t.state == "done" || t.state == "stopped" else { return }
        let key = TaskBook.run(session: brainSession, task: t.task_id)
        let planned = tasks.first { $0.run == key }?.steps.count ?? 0
        demo = t.state == "done" ? .done(planned: planned, said: demoSaid)
            : .failed(t.notes?.last ?? "The dry run stopped before it finished.")
        forcedMode = nil
        connect()
    }

    func stop() {
        if let session { session.userStop() } else { cancelRequests() }
    }

    // Shared by Stop and double Escape. The escape NACK also stops Live on the brain.
    private func cancelRequests() {
        wantsLive = false
        cancelInsert()
        cancelRecording()
        endLive(notify: false)
        pendingText.removeAll()
        label = .paused
    }

    // MARK: - Live

    /// Live on: the mic streams continuously to the live model, which watches
    /// the screen and acts through the same safety gate and modes.
    /// Live (realtime voice) is removed from the app: Whisper with the
    /// selected model worked better. Nothing can turn it on.
    static let liveAvailable = false

    func setLive(_ on: Bool) {
        if !on || !Self.liveAvailable { wantsLive = false; endLive(notify: true); return }
        if live { return }
        // Live streams the mic to its model: refused while the voice stays on
        // this Mac (the brain refuses it too), before asking for any consent.
        liveError = nil
        if liveNeedsKey {
            liveError = "Add your \(liveName) API key to use Live."
            return
        }
        if voiceLocal || voiceStaysLocal {
            liveError = "Select Automatic in Voice settings to use Live."
            wantsLive = false
            overlay.model.showError("Voice stays on this Mac: Live is off")
            return
        }
        // The Live model's company must be in what the user accepted; if it
        // is new, ask first (accepting turns Live on). No audio or frame before.
        guard consent.covers(recipients(includeLive: true)) else {
            wantsLive = true
            needsDisclosure = true
            showDisclosure()
            return
        }
        guard !listening, !recordingEnded else { return }
        live = true
        liveDetail = "Connecting to " + liveName
        if let session, status == .connected {
            session.startLive(provider: LiveProviders.forApp(liveProvider))
        } else if status != .connecting { connect() }
    }

    // Open the microphone only after live.state confirms the provider is ready.
    private func startLiveMicrophone() {
        guard !mic.running else { return }
        mic.onLevel = { [weak self] lv in DispatchQueue.main.async { self?.overlay.model.setMicLevel(lv) } }
        mic.onChunk = { [weak self, weak session] c in
            DispatchQueue.main.async {
                guard let self, self.live, let session, self.session === session else { return }
                self.audioSeq &+= 1
                session.sendAudio(c, seq: self.audioSeq)
            }
        }
        mic.deviceID = chosenMicrophone
        do {
            try mic.start()
            liveDetail = "Listening with " + liveName
            if effectiveMode == .drive || effectiveMode == .background { hideCommandBox() }
        } catch {
            endLive(notify: true)
            liveError = "Microphone unavailable. Check access in Privacy settings."
        }
    }

    func endLive(notify: Bool) {
        guard live else { return }
        live = false
        liveDetail = nil
        mic.stop()
        if notify { session?.stopLive() }
        overlay.model.setMicLevel(0)
        overlay.model.set(state: .idle)
    }

    // Retain the start of a push-to-talk utterance while the socket connects.
    // Bind callbacks to one recording so a late chunk never joins the next one.
    private var recording = UUID()
    private var recordingBuffer: [Data] = []
    @Published private var recordingEnded = false
    private var sentAudio = false
    private var releasePointer: CGPoint?

    private func cancelRecording() {
        recording = UUID()
        if listening { mic.stop() }
        handsFree = false
        transcribing = false
        hearingSpeech = false
        detector = HandsFreeDetector()
        overlay.model.setMicLevel(0)
        listening = false
        recordingEnded = false
        sentAudio = false
        recordingBuffer.removeAll()
        releasePointer = nil
    }

    private func flushRecording(final: Bool = false) {
        guard let session, status == .connected, listening || recordingEnded else { return }
        if speechInput == .cohere && !CohereModel.installed {
            cancelRecording()
            requestError = cohereModel.isDownloading
                ? "The voice model is still downloading. Try again when it finishes. No audio was sent."
                : "The Cohere voice model isn't downloaded. Download it in Settings › Voice. No audio was sent."
            overlay.model.showError(cohereModel.isDownloading ? "Voice model still downloading" : "Voice model not downloaded")
            return
        }
        if voiceLocal && (!brain.running || !voiceStaysLocal || (speechInput == .whisper && !localDictation)) {
            cancelRecording()
            let what = speechInput == .cohere ? "On-device transcription" : "Local Whisper"
            requestError = "\(what) is unavailable. Check the voice settings. No audio was sent."
            overlay.model.showError("\(what) unavailable")
            return
        }
        for c in recordingBuffer {
            sentAudio = true
            audioSeq &+= 1
            session.sendAudio(c, seq: audioSeq)
        }
        recordingBuffer.removeAll(keepingCapacity: true)
        if recordingEnded, final {
            if sentAudio { session.endAudio(at: releasePointer) } else { requestError = "No audio received. Try holding the talk keys longer." }
            cancelRecording()
        }
    }

    func setHandsFree(_ on: Bool) {
        if on {
            guard handsFreeEngine, localDictation, voiceStaysLocal, brain.running,
                  status == .connected, !listening, !live else {
                requestError = speechInput == .cohere && !CohereModel.installed
                    ? "Download the Cohere voice model in Settings › Voice first."
                    : "Wait for on-device transcription to connect, then try again."
                return
            }
            startListening(continuous: true)
        } else if handsFree {
            let pending = transcribing
            cancelRecording()
            if pending { session?.userStop() }
            if current == nil { overlay.model.set(state: .idle) }
        }
    }

    // Only completed phrases reach the app's own local Whisper. Discard
    // silence, audio during tasks and our own spoken replies on the Mac.
    private func hearHandsFree(_ c: Data) {
        guard let session, status == .connected, brain.running, localDictation, voiceStaysLocal,
              disclosureAccepted, handsFreeEngine else { cancelRecording(); return }
        let now = ProcessInfo.processInfo.systemUptime
        if transcribing || current != nil || session.speaker?.isSpeaking == true || testVoice?.isSpeaking == true {
            resumeAfter = now + 0.35
            if hearingSpeech { hearingSpeech = false }
            detector.reset()
            return
        }
        guard now >= resumeAfter else { return }
        let result = detector.feed(c)
        if detector.hearingSpeech != hearingSpeech {
            hearingSpeech = detector.hearingSpeech
            if hearingSpeech {
                requestError = nil
                overlay.model.set(state: .listening)
            }
        }
        switch result {
        case .waiting: break
        case .tooLong:
            // 30 s that never paused: not a command. Drop it and keep
            // listening (the detector has learned the room by now); nothing
            // was sent anywhere.
            hearingSpeech = false
        case .phrase(let audio):
            transcribing = true
            let point = Displays.pointer
            // Lumen's windows stay until the phrase turns out to be a request
            // (taskUpdated): a cough or the TV used to close Settings.
            // With the wake word the orb stays calm until "Lumen" is heard.
            if !wakeWord { overlay.model.set(state: .thinking, text: "Transcribing…") }
            // Keep each packet within the existing 40 ms wire format.
            for offset in stride(from: 0, to: audio.count, by: 1920) {
                audioSeq &+= 1
                session.sendAudio(audio.subdata(in: offset..<min(offset + 1920, audio.count)), seq: audioSeq)
            }
            session.endAudio(at: point, wakeWord: wakeWord)
        }
    }

    func startListening(continuous: Bool = false) {
        session?.stopSpeaking()
        guard !listening, !recordingEnded, !live else { return }
        guard disclosureAccepted else { needsDisclosure = true; showDisclosure(); return }
        requestError = nil
        if status != .connecting && (session == nil || status != .connected) { connect() }
        guard status == .connecting || status == .connected else { return }
        // Listening alone never lifts an Esc Esc stop: only a request that is
        // actually sent does (endAudio, sendText).
        if speechInput == .whisper && !Self.whisperInstalled {
            requestError = "Whisper needs whisper-cli and the English model. Check Voice settings."
            overlay.model.showError("Whisper is missing")
            return
        }
        if MicStreamer.permission == .denied || MicStreamer.permission == .restricted {
            requestError = "Allow microphone access in Settings → Privacy."
            overlay.model.showError("Microphone access is off")
            return
        }
        let token = recording
        mic.onLevel = { [weak self] lv in DispatchQueue.main.async { self?.overlay.model.setMicLevel(lv) } }
        mic.onChunk = { [weak self] chunk in
            DispatchQueue.main.async {
                guard let self, self.recording == token else { return }
                if self.handsFree {
                    self.hearHandsFree(chunk)
                    return
                }
                if self.recordingBuffer.count >= 3000 {
                    self.cancelRecording()
                    self.requestError = "Connection timed out. Try again."
                    return
                }
                self.recordingBuffer.append(chunk)
                self.flushRecording()
            }
        }
        mic.deviceID = chosenMicrophone
        do {
            try mic.start()
            handsFree = continuous
            listening = true
            overlay.model.set(state: .listening)
        } catch {
            cancelRecording()
            requestError = "Microphone unavailable. Check access in Privacy settings."
            overlay.model.showError("Microphone unavailable")
        }
    }

    func stopListening() {
        guard listening, !live else { return }
        if handsFree { setHandsFree(false); return }
        releasePointer = Displays.pointer
        mic.stop()
        recordingEnded = true
        listening = false
        if effectiveMode == .drive || effectiveMode == .background { hideCommandBox() }
        overlay.model.set(state: .thinking)
        // MicStreamer.stop flushes its final partial chunk onto the main queue.
        DispatchQueue.main.async { [weak self] in self?.flushRecording(final: true) }
    }

    // MARK: - Companion: microphone, answer, memory

    /// The saved microphone when it is connected; nil = system default.
    var chosenMicrophone: UInt32? {
        guard companion.microphoneUID != nil else { return nil }
        return MicrophoneChoice.resolve(uid: companion.microphoneUID, in: microphones.inputDevices())?.id
    }

    func showAnswer(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, forcedMode == nil else { return }  // the first-run dry run shows its own result
        answer = t
        answerNote = nil
    }

    func copyAnswer() {
        guard let answer else { return }
        answerNote = AnswerActions.copy(answer, to: pasteboard) ? "Copied" : "Could not copy"
    }

    /// Type the answer into the focused field of the app the user was in.
    /// The brain runs it as a `type` command through the safety gate, in the
    /// current mode (Dry run only shows it). The popover closes first so
    /// focus goes back to that app.
    func insertAnswer(after delay: TimeInterval = 0.35) {
        guard let answer else { return }
        guard let session, status == .connected else {
            answerNote = "Not connected to the brain."
            return
        }
        hideCommandBox()
        let token = UUID()
        scheduledInsert = token
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.scheduledInsert == token else { return }
            self.scheduledInsert = nil
            guard self.session === session else { return }
            self.insertPending = session.insertAnswer(answer)
            self.answerNote = self.insertPending ? "Inserting" : "Nothing to insert"
        }
    }

    /// An Insert waits for its `type` command or for the brain's error.
    @Published private var scheduledInsert: UUID?
    @Published var insertPending = false

    private func cancelInsert() {
        scheduledInsert = nil
        insertFinished(ok: false, dryRun: false)
    }

    func insertFinished(ok: Bool, dryRun: Bool) {
        guard insertPending else { return }
        insertPending = false
        answerNote = !ok ? "Insert did not run" : dryRun ? "Dry run: planned, nothing typed" : "Inserted"
    }

    /// Task ids of this session already in memory (ids restart per brain session).
    var rememberedTaskIDs = Set<String>()

    func remember(task: String) {
        memory.record(task: task)
        sendMemory()
    }

    /// The planner context for the brain: the memory when on, else "".
    var memoryContext: String { companion.memoryEnabled ? memory.context() : "" }

    /// Settings > Rules: how Lumen must use this computer, in the user's
    /// words ("Only use Safari as the browser"). Sent to the brain on every
    /// connection and every edit; the planner follows them in every task.
    @Published var rules: String {
        didSet {
            defaults.set(rules, forKey: "rules")
            sendRules()
        }
    }

    func sendRules() {
        guard status == .connected else { return }
        session?.setRules(rules)
    }

    func sendMemory() {
        guard status == .connected else { return }
        session?.setMemory(memoryContext)
    }

    func clearMemory() {
        try? memory.clear()
        sendMemory()
        objectWillChange.send()
    }

    // MARK: - Task bookkeeping

    /// A spoken request just became a task that acts on the screen: clear
    /// Lumen's own windows out of its way, once, when it starts. Not on every
    /// sound the mic hears, and not again on later updates of a running task,
    /// so Settings opened meanwhile stays open.
    static func clearsScreen(_ t: TaskUpdated, session: String?, before: [TaskRecord], handsFree: Bool, acts: Bool) -> Bool {
        guard handsFree, acts, t.state == "active", t.origin == "user" else { return false }
        let key = TaskBook.run(session: session, task: t.task_id)
        return !before.contains { $0.run == key && $0.state == "active" }
    }

    func taskUpdated(_ t: TaskUpdated) {
        if Self.clearsScreen(t, session: brainSession, before: tasks, handsFree: handsFree,
                             acts: effectiveMode == .drive || effectiveMode == .background) {
            hideCommandBox()
        }
        if handsFree && t.state == "active" {
            transcribing = false
            // A spoken request the brain accepted (after "Lumen"): lift an
            // earlier Esc Esc stop so this new task can act.
            if t.origin == "user" { session?.resumeInput() }
        }
        TaskBook.update(t, session: brainSession, mode: effectiveMode.rawValue, in: &tasks)
        // Task ids restart with each brain session; this set is cleared on connect.
        if MemoryPolicy.remembers(t, memoryOn: companion.memoryEnabled, firstRun: forcedMode != nil),
           rememberedTaskIDs.insert(t.task_id).inserted {
            remember(task: t.title)
        }
        HistoryStore.save(tasks)
        demoProgress(t)
    }

    func commandDone(_ c: WireCommand, _ out: ExecOutcome) {
        var s = Step(id: c.cmd_id, line: c.line, text: Step.words(for: c.line), status: out.ok ? .done : .failed, ok: out.ok, via: out.via)
        if out.ok, out.observed["text"] == "verified" {
            s.text = "Text verified in the focused field"
        } else if out.ok, out.via == "hid-events" || out.via == "pid-events" {
            s.text = "Sent input to macOS"
        }
        if !out.ok {
            switch out.error {
            case "app_not_active": s.text = "The requested app didn’t come to the front."
            case "focus_changed": s.text = "Focus changed. Stopped before sending input."
            case "no_text_focus": s.text = "No editable field had focus."
            case "secure_field": s.text = "Lumen won’t type into a password field."
            case "unreadable_field": s.text = "This field doesn’t expose its text to macOS."
            case "text_unverified": s.text = "Couldn’t verify the text. Stopped before submitting."
            case "accessibility_required": s.text = "Allow Lumen in System Settings → Privacy & Security → Accessibility."
            case "stale_target": s.text = "Target changed. Skipped for safety."
            case "no_target_app": s.text = "Couldn’t find the target app."
            case "no_frame_mapping": s.text = "Waiting for a screen image."
            default: s.text = out.localNote ?? out.error ?? "Step failed"
            }
        }
        if let w = confirmStarted.removeValue(forKey: c.cmd_id) { s.waitedMs = Date().timeIntervalSince(w) * 1000 }
        TaskBook.record(s, session: brainSession, in: &tasks)
    }

    func clock(_ c: ClockReport) {
        guard let (i, j) = TaskBook.stepIndex(cmd: c.cmd_id, session: brainSession, in: tasks) else { return }
        tasks[i].steps[j].see = c.obs
        tasks[i].steps[j].send = c.net
        tasks[i].steps[j].think = c.inf
        tasks[i].steps[j].act = c.disp
        tasks[i].steps[j].app = c.app
        tasks[i].steps[j].check = c.fb
        HistoryStore.save(tasks)
    }
}

extension Step {
    /// Plain words for a command line ("click 712 116" -> "Clicked").
    static func words(for line: String) -> String {
        guard let c = CommandParser.parse(line)?.command else { return line }
        switch c {
        case .type(let t): return "Typed \"\(t)\""
        case .click: return "Clicked"
        case .double: return "Double-clicked"
        case .press(let k): return "Pressed \(k.joined(separator: "+"))"
        case .scroll: return "Scrolled"
        case .drag: return "Dragged"
        case .move: return "Moved"
        case .wait(let ms): return "Waited \(ms) ms"
        case .say(let t): return "Said \"\(t)\""
        case .done(let t): return t.isEmpty ? "Done" : t
        case .inspect: return "Looked closer"
        case .pressElement: return "Pressed"
        case .typeElement(_, let t): return "Typed \"\(t)\""
        case .focusElement: return "Focused"
        case .open(let name): return "Opened \(name)"
        case .pointAt(_, _, let l), .pointElement(_, let l): return l.isEmpty ? "Pointed" : "Pointed at \"\(l)\""
        case .draw(let d): return DrawWords.done(d)
        case .clearInk: return "Cleared the drawings"
        default: return line
        }
    }
}

enum HistoryStore {
    /// Off for `--self-test`: its dry run never reads or joins the user's history.
    static var enabled = true
    static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Lumen")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }
    static func load() -> [TaskRecord] {
        guard enabled, let d = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([TaskRecord].self, from: d)) ?? []
    }
    static func save(_ t: [TaskRecord]) {
        guard enabled else { return }
        if let d = try? JSONEncoder().encode(Array(t.prefix(200))) { try? d.write(to: url, options: .atomic) }
    }
}

/// Permission checks; none of these prompt.
final class PermissionsModel: ObservableObject {
    @Published var screen = CGPreflightScreenCaptureAccess()
    @Published var accessibility = AXIsProcessTrusted()
    // Microphone state lives in MicrophonePermission (LumenClient/Audio.swift).
    private var timer: Timer?

    func poll() {
        stopPolling()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    }
    func stopPolling() {
        timer?.invalidate()
        timer = nil
    }
    func refresh() {
        screen = CGPreflightScreenCaptureAccess()
        accessibility = AXIsProcessTrusted()
    }
    static func open(_ pane: String) {
        // macOS lists an app under a privacy setting only after the app has asked for it.
        switch pane {
        case "Privacy_Microphone":
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
                return
            }
        case "Privacy_ScreenCapture":
            if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        case "Privacy_Accessibility":
            if !AXIsProcessTrusted() {
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            }
        default: break
        }
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(u) }
    }
}
