import LumenClient
import LumenCore
import SwiftUI

/// Settings shares its selection with the shortcuts in the command window.
struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case general = "General", rules = "Rules", voice = "Voice", models = "Models", safety = "Safety", shortcuts = "Shortcuts", privacy = "Privacy", about = "About"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .general: return "gearshape.fill"
            case .rules: return "list.bullet.rectangle.fill"
            case .voice: return "mic.fill"
            case .models: return "cpu"
            case .safety: return "shield.fill"
            case .shortcuts: return "command"
            case .privacy: return "lock.fill"
            case .about: return "info"
            }
        }
    }

    @ObservedObject var state: AppState
    @StateObject var mic = MicrophonePermission()

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    BuddyView(state: .idle)
                    Text("Lumen").font(.system(size: 18, weight: .bold, design: .rounded))
                }.padding(.leading, 9).padding(.bottom, 17)
                ForEach(Pane.allCases) { p in
                    let selected = p == state.settingsPane
                    Button { state.settingsPane = p } label: {
                        HStack(spacing: 10) {
                            Image(systemName: p.icon).frame(width: 18)
                            Text(p.rawValue)
                            Spacer()
                        }
                        .foregroundStyle(selected ? OB.accentText : OB.ink2)
                        .font(.system(size: 14, weight: selected ? .semibold : .medium))
                        .padding(.horizontal, 11).frame(height: 36)
                        .background(selected ? P.canopySoft : Color.clear, in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                }
                Spacer()
            }
            .padding(.horizontal, 13).padding(.top, 21).frame(width: 185)
            .background(alignment: .bottom) {
                LumenGlow().frame(height: 116).mask(LinearGradient(colors: [.clear,.white], startPoint: .top, endPoint: .bottom))
            }
            .background(OB.surface)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                Text(state.settingsPane.rawValue).font(.system(size: 23, weight: .bold, design: .rounded))
                    .padding(.horizontal, 21).padding(.top, 21)
                Group {
                    switch state.settingsPane {
                    case .general: general
                    case .rules: rulesPane
                    case .models: models
                    case .safety: safety
                    case .privacy: privacy
                    case .shortcuts: shortcuts
                    case .voice: voice
                    case .about: about
                    }
                }
                .formStyle(.grouped)
                .toggleStyle(CanopySwitch())
            }
        }
        .background(OB.surface)
        .scrollContentBackground(.hidden)
        .onChange(of: state.keyAccount) { _, _ in keyDraft = KeychainDraft() }
        .tint(OB.accentText)
        .frame(width: 780, height: 580)
    }

    var general: some View {
        Form {
            Section(header: FormHeader("Controls")) {
                Toggle("Show the companion", isOn: $state.showBuddy)
                Toggle("Follow my cursor when idle", isOn: $state.followCursor)
            }
            Section(header: FormHeader("Drawing on screen")) {
                Toggle(isOn: $state.drawingOn) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Let Lumen draw on my screen")
                        Text("Boxes, arrows, numbered steps, notes and written answers. Esc clears them; click one to dismiss it.")
                            .font(T.callout).foregroundStyle(P.ink2)
                    }
                }
                Toggle(isOn: $state.drawingsVisible) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Let the model see its drawings")
                        Text("On: the drawings are in the screenshots, so the model can check where it drew. Private mode never includes them.")
                            .font(T.callout).foregroundStyle(P.ink2)
                    }
                }
                Picker("Pointer speed", selection: $state.cursorSpeed) {
                    Text("Slow").tag(Theme.Buddy.Speed.slow)
                    Text("Normal").tag(Theme.Buddy.Speed.normal)
                    Text("Fast").tag(Theme.Buddy.Speed.fast)
                }
                .pickerStyle(.segmented)
            }
            startupSection
            Section(header: FormHeader("Setup")) {
                LabeledContent("Onboarding") {
                    Button("Run onboarding again") { state.runOnboarding() }
                        .accessibilityHint("Opens the first-run setup from the start. Your settings and consent stay.")
                }
            }
        }
    }

    var rulesPane: some View {
        Form {
            Section(header: FormHeader("Rules Lumen always follows")) {
                Text("Write how Lumen should use your computer, one rule per line. It follows them in every task. "
                     + "If you ask for something a rule forbids, your request wins for that task.")
                    .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
                ZStack(alignment: .topLeading) {
                    if state.rules.isEmpty {
                        Text("Only use Safari as the browser.\nNever close my tabs.\nSave downloads to the Desktop.")
                            .font(.system(size: 13)).foregroundStyle(P.ink2.opacity(0.6))
                            .padding(.horizontal, 5).padding(.vertical, 8).allowsHitTesting(false)
                    }
                    TextEditor(text: Binding(get: { state.rules }, set: { state.rules = String($0.prefix(2_000)) }))
                        .font(.system(size: 13)).scrollContentBackground(.hidden)
                        .padding(.vertical, 4)
                        .accessibilityLabel("Rules")
                        .accessibilityHint("One rule per line. Lumen follows them in every task.")
                }
                .frame(minHeight: 220)
                .background(OB.card, in: RoundedRectangle(cornerRadius: 8))
                HStack {
                    Text("\(state.rules.count) / 2000 characters").font(T.caption).foregroundStyle(P.ink2)
                    Spacer()
                    if !state.rules.isEmpty { Button("Clear") { state.rules = "" } }
                }
            }
        }
    }

    var safetySection: some View {
        Section(header: FormHeader("Safety")) {
            Toggle(isOn: $state.confirmRisky) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ask before sending, deleting, paying or entering a password")
                    Text("Everything else runs without asking. Off: Lumen never asks.").font(T.callout).foregroundStyle(P.ink2)
                }
            }
            Stepper(value: $state.countdown, in: 1...10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack { Text("Countdown"); Spacer(); Text("\(state.countdown) s").font(T.mono.monospacedDigit()).foregroundStyle(P.ink2) }
                    Text("How long a confirmation waits. If you don't choose Now, Lumen does not do it.").font(T.callout).foregroundStyle(P.ink2)
                }
            }
            LabeledContent("Stop") { Text("Esc twice, always on").foregroundStyle(P.ink2) }
            VStack(alignment: .leading, spacing: 4) {
                Picker("Pointer tolerance", selection: $state.pointerTolerance) {
                    ForEach(PointerTolerance.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(state.pointerTolerance.note).font(T.callout).foregroundStyle(P.ink2)
            }
        }
    }

    var brainSection: some View {
        Section(header: FormHeader("Brain")) {
            LabeledContent("Brain") {
                HStack(spacing: 8) {
                    statusDot
                    TextField("", text: $state.brainURL).font(T.mono).textFieldStyle(.roundedBorder).frame(width: 230)
                    if case .unreachable = state.status { Button("Retry") { state.connect() } }
                }
            }
            if let note = state.brainNote {
                Text(note).font(T.callout).foregroundStyle(P.ink2).textSelection(.enabled)
            }
            Toggle(isOn: $state.autoStartBrain) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Start the brain automatically")
                    Text("When nothing answers at a local brain URL, Lumen starts one with your model and keys.")
                        .font(T.callout).foregroundStyle(P.ink2)
                }
            }
        }
    }

    var statusDot: some View {
        let (text, color): (String, Color) = {
            switch state.status {
            case .connected: return ("Connected", P.landed)
            case .connecting: return ("Connecting", P.hold)
            case .unreachable: return ("Not reachable", P.cutaway)
            case .off: return ("Not connected", P.ink3)
            }
        }()
        return HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(T.caption).foregroundStyle(P.ink2)
        }
    }

    @State var keyDraft = KeychainDraft()

    var models: some View {
        Form {
            Section(header: FormHeader("Tasks and push-to-talk")) {
                LabeledContent("Provider and model") {
                    HStack {
                        Picker("", selection: Binding(get: { state.provider }, set: { name in
                            if let key = BrainLaunch.provider(named: name).keyAccount { state.keyAccount = key }
                            state.chooseModel(name)
                        })) {
                            ForEach(BrainLaunch.providers, id: \.name) { Text($0.name).tag($0.name) }
                        }.labelsHidden().frame(width: 150)
                        TextField("", text: $state.model).font(T.mono).textFieldStyle(.roundedBorder).frame(width: 170)
                            .onSubmit { state.brainSettingsChanged() }
                    }
                }
                ChatGPTPlanRow(state: state)
            }
            Section(header: FormHeader("API keys")) {
                Picker("Key", selection: $state.keyAccount) {
                    ForEach(BrainLaunch.keyAccounts, id: \.self) { Text($0).font(T.mono) }
                }
                if state.keyIsSaved(state.keyAccount) && !keyDraft.replacing {
                    LabeledContent("Saved in Keychain") {
                        Button("Replace") { keyDraft.beginReplacement() }
                    }
                } else {
                    HStack {
                        SecureField("Paste the key", text: $keyDraft.value)
                        Button("Save") {
                            if keyDraft.save(using: { KeychainStore.save($0, account: state.keyAccount) }) {
                                state.keySaved(account: state.keyAccount)
                                if state.keyAccount == state.liveAccount { state.liveError = nil }
                            }
                        }.disabled(!keyDraft.canSave)
                    }
                }
                if keyDraft.saveFailed { Text("Could not save to Keychain. Try again.").foregroundStyle(.red) }
                Text("Keys stay in your login Keychain. Saving restarts the local service. A remote service uses its own keys.")
                    .font(T.callout).foregroundStyle(P.ink2)
            }
            brainSection
        }
    }

    var safety: some View { Form { safetySection } }

    var privacy: some View {
        Form {
            Section(header: FormHeader("What leaves your Mac")) {
                Picker("Share", selection: $state.captureMode) {
                    Text("Whole screen").tag(CaptureMode.screen)
                    Text("Private mode: one app").tag(CaptureMode.app)
                }
                if state.captureMode == .app {
                    Picker("App to share", selection: $state.privateApp) {
                        Text("Pick an app").tag("")
                        ForEach(Self.appChoices(state.privateApp), id: \.self) { Text($0).tag($0) }
                    }
                }
                Text(state.sendingText + ".").font(T.callout).foregroundStyle(P.ink2)
                Text(state.captureMode == .screen
                     ? "Every window on the display you are using streams to the model while Lumen runs, plus your voice and the text of the app you are using."
                     : "Only that app's windows are sent; everything else is blacked out, and Lumen reads and acts in that app only.")
                    .font(T.callout).foregroundStyle(P.ink2)
                if state.companion.memoryEnabled {
                    Text(state.shownRecipients.isEmpty ? Disclosure.memoryLocal : Disclosure.memorySent)
                        .font(T.callout).foregroundStyle(P.ink2)
                }
            }
            Section(header: FormHeader("What the model sees")) {
                Toggle("Let the model see Lumen", isOn: $state.letModelSeeLumen)
                Text("Off: the buddy, pills and popover are hidden from screen capture.").font(T.callout).foregroundStyle(P.ink2)
            }
            memorySection
            Section(header: FormHeader("Permissions")) {
                permissionRow("Screen Recording", CGPreflightScreenCaptureAccess()) {
                    PermissionsModel.open("Privacy_ScreenCapture")
                }
                permissionRow("Accessibility", AXIsProcessTrusted()) {
                    PermissionsModel.open("Privacy_Accessibility")
                }
                permissionRow("Microphone", mic.status == .authorized,
                              button: mic.status == .notDetermined ? "Allow" : "Open") {
                    Task { await mic.resolve { PermissionsModel.open("Privacy_Microphone") } }
                }
                .disabled(mic.requesting)
                .onAppear { mic.refresh() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    mic.refresh()
                }
            }
        }
    }

    /// Running apps for the Private mode picker, keeping the saved one listed.
    static func appChoices(_ saved: String) -> [String] {
        var apps = AppState.shareableApps()
        if !saved.isEmpty, !apps.contains(saved) { apps.insert(saved, at: 0) }
        return apps
    }

    func permissionRow(_ name: String, _ ok: Bool, button: String = "Open", action: @escaping () -> Void) -> some View {
        LabeledContent(name) {
            HStack {
                Image(systemName: ok ? "checkmark.circle.fill" : "circle").foregroundStyle(ok ? P.landed : P.ink3)
                Button(button, action: action)
            }
        }
    }

    var shortcuts: some View {
        Form {
            Section(header: FormHeader("Keys")) {
                LabeledContent("Push to talk (hold)") {
                    ShortcutRecorder(current: state.companion.talk, others: [state.companion.stop, state.companion.open],
                                     clearable: false) { s in
                        if let s { state.companion.talk = s }
                    }
                }
                LabeledContent("Open the command box") {
                    ShortcutRecorder(current: state.companion.open, others: [state.companion.talk, state.companion.stop],
                                     clearable: true) { s in
                        state.companion.open = s
                    }
                }
                if let note = state.openShortcutNote { Text(note).font(T.callout).foregroundStyle(P.cutaway) }
                LabeledContent("Stop everything") { Keycap(text: "Esc Esc") }
                LabeledContent("Also stop with") {
                    ShortcutRecorder(current: state.companion.stop, others: [state.companion.talk, state.companion.open],
                                     clearable: true) { s in
                        state.companion.stop = s
                    }
                }
                LabeledContent("Confirm / cancel") { HStack { Keycap(text: "Return"); Keycap(text: "Esc") } }
                if let note = state.shortcutNote { Text(note).font(T.callout).foregroundStyle(P.cutaway) }
                Text("Esc twice always stops everything and cannot be changed. Shortcuts macOS already uses (Spotlight, screenshots, app switching and others) are refused.")
                    .font(T.callout).foregroundStyle(P.ink2)
                if state.companion.talk != .defaultTalk {
                    Button("Restore ⌃Space") { state.companion.talk = .defaultTalk }.buttonStyle(LinkButton())
                }
            }
        }
    }

    @State var microphoneList: [AudioInputDevice] = []

    @ViewBuilder var handsFreeControls: some View {
        Toggle("Hands-free · listen for commands after each pause",
               isOn: Binding(get: { state.handsFree }, set: state.setHandsFree))
            .disabled(!state.localDictation || (state.listening && !state.handsFree))
        Toggle("Only when I say “Lumen” first", isOn: $state.wakeWord)
            .accessibilityHint("Hands-free acts only on requests that start with Lumen.")
        Text(state.wakeWord
             ? "Start with “Lumen”, as in “Lumen, open Safari”. Or say “Lumen”, wait, then your request. Everything else is ignored, and it never leaves this Mac. Press Esc twice to turn off the microphone."
             : "No wake word: nearby speech can trigger actions. Press Esc twice to turn off the microphone.")
            .font(T.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
    }

    var voice: some View {
        Form {
            Section(header: FormHeader("Voice")) {
                Picker("Microphone", selection: Binding(get: { state.companion.microphoneUID ?? "" },
                                                        set: { state.companion.microphoneUID = $0.isEmpty ? nil : $0 })) {
                    Text("System default").tag("")
                    ForEach(microphoneList) { Text($0.name).tag($0.uid) }
                    if let uid = state.companion.microphoneUID, MicrophoneChoice.resolve(uid: uid, in: microphoneList) == nil {
                        Text("Not connected (system default)").tag(uid)
                    }
                }
                LabeledContent("Format") { Text("24 kHz mono, 40 ms chunks").font(T.mono).foregroundStyle(P.ink2) }
                Text("Hold \(state.companion.talk.display) to speak or click the mic to start and finish. Live keeps the microphone open.")
                    .font(T.callout).foregroundStyle(P.ink2)
            }
            Section(header: FormHeader("Speech to text")) {
                Picker("Transcription", selection: Binding(get: { state.speechInput }, set: state.setSpeechInput)) {
                    Text("Whisper on this Mac").tag(AppState.SpeechInput.whisper)
                    Text("Whisper server").tag(AppState.SpeechInput.server)
                    Text("Automatic").tag(AppState.SpeechInput.automatic)
                    Text("Cohere Transcribe 2 Nano on this Mac").tag(AppState.SpeechInput.cohere)
                }
                if state.speechInput == .cohere {
                    CohereModelRow(model: state.cohereModel) { state.brainSettingsChanged() }
                    Picker("Language", selection: Binding(get: { state.voiceLanguage }, set: { code in
                        state.voiceLanguage = code
                        state.brainSettingsChanged()
                    })) {
                        ForEach(BrainLaunch.Voice.languages, id: \.code) { Text($0.name).tag($0.code) }
                    }
                    handsFreeControls
                } else if state.speechInput == .whisper {
                    handsFreeControls
                    Label(AppState.whisperInstalled
                          ? "English audio stays on this Mac. Whisper sends the transcript to your selected planner. No server or API key needed."
                          : "Install whisper-cli and put ggml-small.en.bin in ~/Library/Application Support/Lumen/.",
                          systemImage: AppState.whisperInstalled ? "checkmark.circle.fill" : "exclamationmark.triangle")
                        .font(T.callout).foregroundStyle(OB.ink2)
                } else {
                    Picker("Language", selection: Binding(get: { state.voiceLanguage }, set: { code in
                        state.voiceLanguage = code
                        state.brainSettingsChanged()
                    })) {
                        ForEach(BrainLaunch.Voice.languages, id: \.code) { Text($0.name).tag($0.code) }
                    }
                    Text(state.speechInput == .server
                         ? "Requires a running Whisper server at \(BrainLaunch.Voice.localURL). Audio stays local and Live is disabled."
                         : "Uses the configured transcription provider. English falls back to local Whisper when the OpenAI key is missing. Live requires its own key.")
                        .font(T.callout).foregroundStyle(OB.ink2)
                }
            }
            Section(header: FormHeader("Spoken replies")) {
                Toggle(isOn: $state.voiceOn) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Speak replies")
                        Text("Off by default. Answers are always written on screen; this reads them out loud too.")
                            .font(T.callout).foregroundStyle(P.ink2)
                    }
                }
                Picker("Voice engine", selection: $state.voiceEngine) {
                    Text("On this Mac").tag(SpeechSettings.Engine.system)
                    Text("OpenAI (cloud)").tag(SpeechSettings.Engine.openai)
                }
                .disabled(!state.voiceOn)
                .onChange(of: state.voiceEngine) { _, _ in state.voiceName = "" }
                Picker("Voice", selection: $state.voiceName) {
                    Text("Default").tag("")
                    if state.voiceEngine == .system {
                        ForEach(SystemSpeech.voices, id: \.id) { v in Text(v.name).tag(v.id) }
                    } else {
                        ForEach(SpeechSettings.cloudVoices, id: \.self) { Text($0.capitalized).tag($0) }
                    }
                }
                .disabled(!state.voiceOn)
                HStack {
                    Text("Rate")
                    Spacer()
                    Text("Slow").font(T.caption).foregroundStyle(P.ink3)
                    Slider(value: $state.voiceRate, in: 0...1).frame(width: 150)
                    Text("Fast").font(T.caption).foregroundStyle(P.ink3)
                }
                .disabled(!state.voiceOn)
                LabeledContent("Test") {
                    Button("Play a test reply") { state.playTestReply() }
                        .accessibilityHint("Speaks one sample line in the chosen voice. No microphone needed.")
                }
                .disabled(!state.voiceOn)
                Text(state.voiceEngine == .system
                     ? "Spoken on this Mac: no key, nothing leaves your computer. The talk keys or Esc stop it at once."
                     : (KeychainStore.has(account: "OPENAI_API_KEY")
                        ? "Each reply's text goes to OpenAI with your OpenAI key and plays as it streams. The talk keys or Esc stop it at once."
                        : "Needs an OpenAI key (Settings > Models). Until then replies are spoken on this Mac."))
                    .font(T.callout).foregroundStyle(P.ink2)
            }
        }
        .onAppear { microphoneList = state.microphones.inputDevices() }
    }

    @State var launchAtLogin = false
    @State var launchNote: String?

    var startupSection: some View {
        Section(header: FormHeader("Startup")) {
            Toggle("Open Lumen at login", isOn: Binding(get: { launchAtLogin }, set: { on in
                state.loginItem.set(on)
                launchAtLogin = state.loginItem.isOn
                launchNote = state.loginItem.note
            }))
            if let launchNote { Text(launchNote).font(T.callout).foregroundStyle(P.ink2) }
            Toggle(isOn: $state.updateDaily) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Check for updates automatically")
                    Text("Once a day Lumen asks GitHub for a newer release signed with Lumen's key. It asks before downloading and again before restarting to install, never during a task. Off: Lumen checks only when you pick Check for Updates in the menu-bar icon's right-click menu.")
                        .font(T.callout).foregroundStyle(P.ink2)
                }
            }
        }
        .onAppear {
            launchAtLogin = state.loginItem.isOn
            launchNote = state.loginItem.note
        }
    }

    @State var memoryContents = MemoryStore.Contents()

    var memorySection: some View {
        Section(header: FormHeader("Memory")) {
            Toggle(isOn: $state.companion.memoryEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Remember my recent tasks and preferences")
                    Text("Kept only on this Mac in ~/.lumen/memory.json (readable by you alone). A short summary goes to the model you picked with each request, so it plans with your context. Nothing else leaves the Mac.")
                        .font(T.callout).foregroundStyle(P.ink2)
                }
            }
            if memoryContents.isEmpty {
                Text("Nothing remembered yet.").font(T.callout).foregroundStyle(P.ink3)
            } else {
                ForEach(memoryContents.preferences) { e in
                    LabeledContent("Preference") { Text(e.text).font(T.callout).lineLimit(2).textSelection(.enabled) }
                }
                ForEach(memoryContents.tasks) { e in
                    LabeledContent("Task") { Text(e.text).font(T.callout).lineLimit(1).truncationMode(.middle).textSelection(.enabled) }
                }
            }
            Button("Clear memory") {
                state.clearMemory()
                memoryContents = state.memory.load()
            }
            .disabled(memoryContents.isEmpty)
        }
        .onAppear { memoryContents = state.memory.load() }
    }

    var about: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    LumenMark(size: 56)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Lumen").font(.system(size: 22, weight: .bold)).tracking(-0.4)
                        Text("Version \(Lumen.version)").font(T.callout).foregroundStyle(P.ink2)
                        Text("Talk to your Mac. Lumen sees your screen and does it.").font(T.callout).foregroundStyle(P.ink2)
                    }
                }
                .padding(.vertical, 6)
            }
            Section {
                LabeledContent("Source") {
                    Link("github.com/GnosysLabs/Lumen", destination: URL(string: "https://github.com/GnosysLabs/Lumen")!)
                }
                LabeledContent("License") {
                    Link("MIT", destination: URL(string: "https://github.com/GnosysLabs/Lumen/blob/main/LICENSE")!)
                }
                Text("Open source and model-agnostic. Your keys stay in your Keychain.")
                    .font(T.callout).foregroundStyle(P.ink2)
            }
        }
    }
}
