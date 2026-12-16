import LumenClient
import LumenCore
import SwiftUI

/// Shared by the menu-bar popover and the standalone command window.
struct PopoverView: View {
    @ObservedObject var state: AppState
    var openSettings: () -> Void = {}
    var openHistory: () -> Void = {}
    @FocusState var askFocused: Bool

    private func settings(_ pane: SettingsView.Pane) {
        state.settingsPane = pane
        openSettings()
    }

    private var panelHeight: CGFloat { min(576, max(320, (NSScreen.main?.visibleFrame.height ?? 800) - 68)) }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    askField
                    notices
                    // Live (realtime) mode is off: voice always goes through
                    // Whisper and the selected model, which worked better.
                    if state.voiceLocal { whisperRow }
                    if let t = state.current { now(t) }
                    if let a = state.answer { answerCard(a) }
                    Text("Lumen uses your mouse and keyboard. Press Esc twice to stop it.")
                        .font(T.callout).foregroundStyle(OB.ink2)
                    if state.current == nil { recent }
                }
                .padding(.horizontal, 19).padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            footer.padding(.horizontal, 18).frame(height: 44)
        }
        .frame(width: 432, height: panelHeight)
        .background(OB.surface)
        .tint(OB.accentText)
        .onAppear { askFocused = true }
    }

    @ViewBuilder var notices: some View {
        if case .unreachable(let why) = state.status {
            brainProblem(why)
        } else if state.status == .connecting, let note = state.brainNote {
            brainProblem(note)
        } else if state.needsDisclosure {
            Button("Review what Lumen shares") { state.showDisclosure() }.buttonStyle(SecondaryButton())
        }
        if let issue = state.captureError {
            HStack {
                Text("Screen capture unavailable. " + issue).lineLimit(3)
                Spacer()
                Button("Privacy") { settings(.privacy) }
                Button("Retry") { state.connect() }
            }.font(T.callout)
        }
        if let issue = state.requestError {
            HStack(alignment: .top) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(P.cutaway)
                Text(issue).font(T.callout).textSelection(.enabled)
                Spacer()
                Button { state.requestError = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).accessibilityLabel("Dismiss error")
            }
        }
        if let offer = state.modelOffer { modelOffer(offer) }
        if let note = state.talkMovedNote ?? state.shortcutNote {
            shortcutNotice(note, dismissable: state.talkMovedNote != nil)
        }
        if let note = state.updateNote { updateNotice(note) }
    }

    var statusText: (String, Color) {
        switch state.status {
        case .off: return ("Not connected", P.ink3)
        case .connecting: return ("Connecting", P.hold)
        case .unreachable: return ("Not reachable", P.cutaway)
        case .connected:
            if state.brain.running, let key = BrainLaunch.provider(named: state.provider).keyAccount,
               !state.keyIsSaved(key), ProcessInfo.processInfo.environment[key]?.isEmpty != false {
                return ("\(state.provider) needs an API key", P.hold)
            }
            let activity = state.menuBarActivity
            let s = activity.displayLabel
            if state.live && !activity.microphoneOpen { return ("Starting voice", P.hold) }
            if s == .working || s == .thinking || s == .waiting {
                return (s.word + (activity.microphoneOpen ? " · Mic on" : ""), s.dot)
            }
            if state.live { return (state.liveDetail ?? "Live", P.landed) }
            if state.handsFree { return ("Hands-free on", P.landed) }
            return s == .idle && !state.listening ? ("Mic off", OB.ink2) : (s.word, s.dot)
        }
    }

    /// Why the brain is not there, in plain words, with a retry.
    func brainProblem(_ note: String) -> some View {
        let failed: Bool = { if case .unreachable = state.status { return true }; return false }()
        return HStack(alignment: .top, spacing: 8) {
            if failed {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(P.cutaway)
            } else {
                ProgressView().controlSize(.mini)
            }
            Text(note).font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            if failed {
                if note.contains("Input Monitoring") {
                    Button("Allow") { PermissionsModel.open("Privacy_ListenEvent") }.buttonStyle(LinkButton())
                }
                Button("Retry") { state.connect() }.buttonStyle(LinkButton(color: OB.accentText))
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// The selected model cannot do real work (the Demo model, or no key):
    /// say so plainly and offer one click to a model that can.
    func modelOffer(_ offer: ModelChoice.Offer) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(P.hold)
                Text(offer.note).font(T.callout).foregroundStyle(P.ink).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 10) {
                Button(offer.title) { if !state.acceptModelOffer() { settings(.models) } }.buttonStyle(PrimaryButton())
                if offer.provider != nil {
                    Button("Other models") { settings(.models) }.buttonStyle(LinkButton())
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(P.surfaceSunken))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).stroke(P.hold.opacity(0.6), lineWidth: 1))
        .onAppear { if state.chatgptSignIn == .unchecked { state.checkChatGPTPlan() } }
    }

    var header: some View {
        HStack(spacing: 11) {
            BuddyView(state: state.menuBarActivity.displayLabel).scaleEffect(1.25).frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 4) {
                Text("Lumen").font(.system(size: 23, weight: .bold, design: .rounded)).foregroundStyle(OB.ink)
                HStack(spacing: 6) {
                    Circle().fill(statusText.1).frame(width: 7, height: 7)
                    Text(statusText.0).font(T.label).foregroundStyle(OB.ink2)
                }
            }
            Spacer()
            if state.canStop {
                Button(action: state.stop) {
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2).fill(P.cutaway).frame(width: 9, height: 9)
                        Text("Stop").font(T.headline).foregroundStyle(P.ink)
                    }
                    .padding(.horizontal, 12).frame(height: 31)
                    .background(P.surfaceSunken, in: Capsule(style: .circular))
                    .overlay(Capsule(style: .circular).strokeBorder(P.cutaway.opacity(0.45), lineWidth: 1))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain).fixedSize()
                .accessibilityLabel("Stop tasks and microphone")
                .help("Stop tasks and microphone. Screen capture stays connected.")
            }
            Button { settings(.general) } label: {
                Image(systemName: "gearshape").font(.system(size: 15, weight: .medium)).foregroundStyle(OB.ink)
                    .frame(width: 31, height: 31).background(OB.surface.opacity(0.85), in: Circle())
            }
            .buttonStyle(.plain).help("Settings").accessibilityLabel("Settings")
        }
        .padding(.horizontal, 18).frame(height: 84)
        .background(alignment: .top) {
            // The light spills past the header and fades out, so there is no
            // hard edge where the header meets the ask field.
            LumenGlow().overlay(LinearGradient(stops: [.init(color: OB.surface, location: 0),
                .init(color: OB.surface.opacity(0.95), location: 0.28), .init(color: OB.surface.opacity(0), location: 0.68)],
                startPoint: .leading, endPoint: .trailing))
                .frame(height: 84 + 64)
                .mask(LinearGradient(stops: [.init(color: .white, location: 0), .init(color: .white, location: 0.45),
                                             .init(color: .white.opacity(0.55), location: 0.68), .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
                .allowsHitTesting(false)
        }
    }

    private var hasDraft: Bool { !state.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var askField: some View {
        VStack(alignment: .leading, spacing: 13) {
            TextField("Ask Lumen", text: $state.draft,
                      prompt: Text(state.listening ? "Listening…" : "What can I help you do?").foregroundColor(OB.ink2))
                .textFieldStyle(.plain).font(.system(size: 16, weight: .medium))
                .foregroundStyle(OB.ink).focused($askFocused)
                .onSubmit { if !state.listening { state.ask(state.draft) } }
                .frame(height: 24)
            HStack(spacing: 8) {
                Button { settings(.models) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "cpu")
                        Text(state.provider).lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                    }.font(T.label).foregroundStyle(OB.ink2)
                }.buttonStyle(.plain).help("Choose a model")
                Spacer(minLength: 2)
                if !state.live {
                    Text(state.handsFree ? "Mic on" : state.listening ? "Tap to finish" : "Hold").font(T.caption).foregroundStyle(OB.ink2)
                    if !state.listening { Keycap(text: state.companion.talk.display) }
                }
                Button { state.listening ? state.stopListening() : state.startListening() } label: {
                    Image(systemName: state.listening ? "stop.fill" : "mic.fill")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(state.listening ? .white : OB.ink)
                        .frame(width: 31, height: 31)
                        .background(state.listening ? P.cutaway : P.hairline, in: Circle())
                }
                .buttonStyle(.plain).disabled(state.live)
                .accessibilityLabel(state.listening ? "Stop listening" : "Talk")
                .help("Click to talk or hold " + state.companion.talk.display)
                Button { state.ask(state.draft) } label: {
                    Image(systemName: "arrow.up").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 31, height: 31).background(OB.action.opacity(hasDraft ? 1 : 0.58), in: Circle())
                }.buttonStyle(.plain).disabled(!hasDraft || state.listening).help("Send (Return)").accessibilityLabel("Send")
            }
        }
        .padding(13)
        .background(OB.card, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(askFocused ? P.canopy.opacity(0.68) : P.hairlineStrong, lineWidth: 1))
        .contentShape(Rectangle()).onTapGesture { askFocused = true }
    }

    /// Under the talk hint: the shortcut was changed for this Mac, or the
    /// chosen one is held by macOS or another app (also in Settings > Shortcuts).
    func shortcutNotice(_ note: String, dismissable: Bool) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "keyboard").font(.system(size: 10)).foregroundStyle(P.hold)
            Text(note).font(T.caption).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if dismissable {
                Button("OK") { state.talkMovedNote = nil }.buttonStyle(LinkButton())
            } else {
                Button("Change") { settings(.shortcuts) }.buttonStyle(LinkButton())
            }
        }
    }

    /// The opt-in daily check found a newer release: it only tells, the user downloads.
    func updateNotice(_ note: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "arrow.down.circle").font(.system(size: 10)).foregroundStyle(P.sky)
            Text(note).font(T.caption).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Download…") { state.openUpdate() }.buttonStyle(LinkButton())
            Button("Later") { state.updateNote = nil }.buttonStyle(LinkButton())
        }
        .accessibilityElement(children: .contain)
    }

    var whisperRow: some View {
        let direct = state.handsFreeEngine
        let ready = state.voiceStaysLocal && state.brain.running && (!direct || state.localDictation)
        let hint = !ready ? (state.status == .connecting ? "Connecting…" : "Check local transcription settings.") :
            state.transcribing ? "Transcribing on this Mac…" :
            state.current != nil ? "Waiting for this task to finish." :
            state.hearingSpeech ? "Hearing speech… Pause to send." :
            state.handsFree ? (state.wakeWord ? "Say “Lumen” and your request. Esc twice turns off the mic."
                                              : "Listening for requests. Esc twice turns off the mic.") :
            direct ? (state.wakeWord ? "Turn on to talk hands-free: start with “Lumen”." : "Acts on nearby speech after a pause. No wake word.")
                   : "Hold \(state.companion.talk.display) to talk."
        return HStack(spacing: 10) {
            Image(systemName: "waveform").font(.system(size: 16, weight: .semibold))
                .foregroundStyle(state.hearingSpeech ? OB.ok : OB.accentText)
                .frame(width: 32, height: 32).background(P.canopySoft, in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                Text(direct ? (state.speechInput == .cohere ? "Hands-free · Cohere" : "Hands-free · Whisper") : "Whisper server").font(T.headline)
                Text(hint).font(T.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 2)
            if direct && ready {
                Toggle("", isOn: Binding(get: { state.handsFree }, set: state.setHandsFree))
                    .labelsHidden().toggleStyle(.switch).accessibilityLabel("Hands-free listening")
                    .disabled(state.listening && !state.handsFree)
            } else {
                Button("Voice") { settings(.voice) }.buttonStyle(SecondaryButton())
            }
        }
        .padding(12).background(OB.card, in: RoundedRectangle(cornerRadius: 13))
    }

    var liveToggle: some View {
        let needsKey = state.liveNeedsKey
        let localOnly = state.voiceStaysLocal || state.voiceLocal
        let details = state.liveError ?? state.liveDetail ?? (localOnly ? "Off while voice stays on this Mac" :
            needsKey ? "Requires a separate \(state.liveName) API key" : "Turn on to share your screen and mic hands-free. Esc twice stops.")
        return HStack(spacing: 10) {
            Image(systemName: "waveform").font(.system(size: 15, weight: .semibold))
                .foregroundStyle(OB.accentText).frame(width: 32, height: 32)
                .background(P.canopySoft, in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                Text(state.liveTitle).font(T.headline).foregroundStyle(OB.ink)
                Text(details).font(T.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 2)
            if !state.live && (needsKey || localOnly || state.liveError != nil) {
                Button(localOnly ? "Voice" : needsKey ? "Set up" : "Settings") {
                    state.keyAccount = state.liveAccount
                    settings(localOnly ? .voice : .models)
                }.buttonStyle(SecondaryButton())
                if state.liveError != nil && !needsKey && !localOnly {
                    Button { state.liveError = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("Dismiss Live error")
                }
            } else {
                Button(state.live ? "Stop Live" : "Start Live") { state.setLive(!state.live) }
                    .buttonStyle(PrimaryButton()).disabled(state.listening)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
        .background(OB.card, in: RoundedRectangle(cornerRadius: 13))
    }

    var mode: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Control mode").font(T.headline)
                Spacer()
                if !state.driveConsent {
                    Button("Enable Drive…") { settings(.safety) }.buttonStyle(LinkButton(color: OB.accentText))
                }
                if state.mode == .drive {
                    Text("Esc twice to stop").font(T.caption).foregroundStyle(OB.accentText)
                }
            }
            ModeSegments(mode: $state.mode, driveAllowed: state.driveConsent)
                .disabled(state.current != nil || state.live || state.listening)
            Text(BrainLaunch.provider(named: state.provider).scripted && state.mode != .guide
                 ? "Demo previews steps without clicking." : state.mode.note)
                .font(T.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The latest answer in words: copy it, or type it into the field you were in.
    func answerCard(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(text: "Answer", trailing: AnyView(Button("Dismiss") { state.answer = nil }.buttonStyle(LinkButton())))
            Text(text).font(T.body).foregroundStyle(P.ink).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Button("Copy") { state.copyAnswer() }.buttonStyle(SecondaryButton())
                Button("Insert") { state.insertAnswer() }.buttonStyle(SecondaryButton())
                    .help("Types the answer into the field you were in, through the safety checks, in the current mode.")
                Spacer()
                if let note = state.answerNote { Text(note).font(T.caption).foregroundStyle(P.ink2) }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(P.surfaceSunken))
    }

    func now(_ t: TaskRecord) -> some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(text: "Now")
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(t.title).font(T.headline).foregroundStyle(P.ink).lineLimit(1)
                        Spacer()
                        Text(elapsed(t.duration)).font(T.mono.monospacedDigit()).foregroundStyle(P.ink2)
                    }
                    .padding(.bottom, 8)
                    ZStack(alignment: .topLeading) {
                        Rectangle().fill(P.hairlineStrong).frame(width: 1).padding(.leading, 7.5).padding(.vertical, 8)
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(t.steps.suffix(4)) { s in
                                stepRow(s, time: ctx.date.timeIntervalSinceReferenceDate)
                                    .transition(.move(edge: .top).combined(with: .opacity))
                            }
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(P.surfaceSunken))
                .animation(Theme.Motion.soft, value: t.steps)
            }
        }
    }

    func stepRow(_ s: Step, time: Double) -> some View {
        HStack(spacing: 8) {
            StepGlyph(status: s.status, time: time).background(Circle().fill(P.surfaceSunken))
            Text(s.text).font(s.status == .active || s.status == .waiting ? T.headline : T.body)
                .foregroundStyle(s.status == .todo ? P.ink3 : P.ink).lineLimit(1)
            Spacer()
            if s.status == .waiting {
                Text("in \(state.countdown) s").font(T.mono).foregroundStyle(P.hold)
            } else if s.totalMs > 0 {
                Text(String(format: "%.1f s", s.totalMs / 1000)).font(T.mono.monospacedDigit()).foregroundStyle(P.ink3)
            }
        }
        .frame(height: 24)
        .accessibilityElement(children: .combine)
        .accessibilityValue("\(s.status.rawValue), \(String(format: "%.1f", s.totalMs / 1000)) seconds")
    }

    var recent: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Recent tasks").font(T.headline)
                Spacer()
                Button(action: openHistory) {
                    Label("History", systemImage: "clock.arrow.circlepath").font(T.label).foregroundStyle(OB.accentText)
                }.buttonStyle(.plain)
            }
            if state.recent.isEmpty {
                Text("Try a quick command").font(T.callout).foregroundStyle(OB.ink2)
                HStack {
                    ForEach(["Scroll down", "Next tab", "Zoom in"], id: \.self) { example in
                        Button(example) { state.draft = example; askFocused = true }.buttonStyle(SecondaryButton())
                    }
                }
            }
            ForEach(state.recent) { t in
                Button {
                    state.historyQuery = ""
                    state.historySelection = t.id
                    openHistory()
                } label: {
                    HStack(spacing: 9) {
                        StepGlyph(status: t.landed ? .done : .failed)
                        Text(t.title).font(T.body).foregroundStyle(OB.ink).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(ago(t.started)).font(T.callout).foregroundStyle(OB.ink2)
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(P.ink3)
                    }.frame(height: 25).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityValue(t.landed ? "Completed" : "Stopped")
            }
        }
    }

    var footer: some View {
        HStack(spacing: 10) {
            Button { settings(.privacy) } label: {
                HStack(spacing: 7) {
                    Image(systemName: "lock.shield").font(.system(size: 14))
                    Text(state.status == .connected ? state.sendingText : "No screen sharing")
                        .font(T.caption).lineLimit(2).multilineTextAlignment(.leading)
                }.foregroundStyle(OB.ink2)
            }.buttonStyle(.plain).help("Privacy settings")
            Spacer(minLength: 2)
            Button { NSApp.terminate(nil) } label: {
                Image(systemName: "power").font(.system(size: 13, weight: .medium)).foregroundStyle(OB.ink2)
            }.buttonStyle(.plain).help("Quit Lumen").accessibilityLabel("Quit Lumen")
        }
    }

    func elapsed(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }

    func ago(_ d: Date) -> String {
        let s = Date().timeIntervalSince(d)
        if s < 60 { return "Just now" }
        if s < 3600 { return "\(max(1, Int(s / 60)))m ago" }
        if s < 86400 { return "\(Int(s / 3600))h ago" }
        let f = DateFormatter()
        f.dateFormat = "EEE"
        return f.string(from: d)
    }
}
