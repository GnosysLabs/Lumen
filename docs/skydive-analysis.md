# Skydive and Lumen on macOS

## Scope and method

I examined the Skydive app bundled in ChatGPT under `Contents/Resources/Skydive.app`. Its Info.plist reports version 26.1213.1002518, build 1002518, minimum macOS 26 and commit 8669f6d18f21afd95f8c96c3555a3cce6f89c687. The arm64 executable has SHA-256 `c6dfa0abf5501b8c53484a120be7c5f487249180c50e381c9316dc7205dcf172`. REA Mach-O inventory `ev_ccc6dda4c0e887379a7cecedb4bff20358688a38e882ee414bccbcf49ffbd271` establishes the binary identity and dependencies.

This is a static study of that build. I used the bundle manifests, Swift type and field descriptors, ARM64 instructions, embedded schema and diagnostics, Metal source, and sampled frames from bundled tutorials. Offsets below are hexadecimal file offsets in the main executable unless marked VA (unslid virtual address). The Swift descriptors can be followed from `__swift5_types` to the nominal descriptor, then to the field records and reflection strings. Use `otool -tvV` for code and `strings -a -t x` for diagnostic locations. The work did not require launching Skydive, accessing account data, or capturing desktop or network activity.

## What the build shows

### Launch and composition

* The manifest advertises background launch, workspace launch, settings integration and returning to the host. The bundled LaunchAgents/SkydiveHelper.plist declares a Mach service, run at load and restart on unsuccessful exit. Shortcut registration types and the settings copy at `eb6e40–eb6ed0` link the helper to keeping a shortcut after quit. Actual registration on a particular Mac is unknown.
* The binary links AppKit, SwiftUI, AVFoundation, ScreenCaptureKit, VideoToolbox, Metal and LiveKitWebRTC. `SkydiveAppSession` (`dcb08c`) carries task and steering revisions, recent pictures and a submission fence. Queued actions (`dcc9b0`) carry display, observation, steering and stop state. This suggests that actions are tied to the screen and request that produced them. It does not establish a particular server model, network route or latency.
* The context and history schemas (`eae1f0–eaf310`) represent ordered, role-tagged entries, feedback, media flags, reply links, token chunks, task transitions and per-task notes. Recovery text at `eb5e20–eb5e80` describes pausing on crash or quit and waiting for user-requested resumption. Settings text at `eb70a0–eb7250` describes optional recordings and account-scoped history reset. These describe capabilities. Defaults, retention and what a particular account stores are unknown.

### Interaction and feedback

* In `Skydive_Skydive.bundle/Contents/Resources/SkydiveWelcome.mov`, the first 12 seconds show text entry giving way to short progress labels with Stop remaining in reach. Around 13–26 seconds the mic control collapses and the compact status alternates between listening and work while the pointer moves separately. `PracticeVideo.mp4` at 5–7 seconds also shows controls near the top center. These are depictions of the intended interaction. The permission bundle includes Accessibility and screenshot walkthrough artwork.
* `NativeMicStatus` (`dcdffc`) distinguishes off, starting, listening, muted, paused and unavailable. Instructions at VA `1001c83f0–1001c8410` reference separate unavailable, muted and startup strings. `DesktopAudio` (`dc7884`) separates recording, sending, mute, playback and composer focus. `MicrophoneMeter.SpeechEnvelope` (`dc7b2c`) includes noise, band power and speech evidence. The shipped `Shaders/BlossomSurface.metal` (lines 65–97, 108–141, 176–182 and 241–244) separates voice state from signal strength and preserves contrast with motion reduced. Exact runtime thresholds are unknown.
* Drawing grammar at `ec8090–ec82f0` includes labels, lines, arcs, polylines and shapes. Diagnostics describe picture coordinates, local overlay placement, preserved ink during pause and changed annotations. A changed-annotation path constructs and throws a fresh-picture error at VA `100a76c3c–100a76c78`. Lumen already has Guide, drawing and approval overlays.

### Capture, dispatch and interruption

* `DesktopVideo` (`dc792c`) has a pending display, held switch frames, cadence, a thumbnail epoch and an encoder. `MultiDisplayComposition` (`dc7c00`) models active frame, index and tiles. Codec cases (`dd37c8`) include H.264, HEVC and JPEG. Which codec is negotiated for a given session is unresolved.
* `DisplayFrameFence.State` (`dcd204`) records generation, switching and frame timing. `DesktopInput.ReplyProgress` (`dda504`) carries a display generation and input guard. At VA `100a913c8–100a91434` a Swift dynamic cast targets `DesktopInput.StaleDisplayInput` (metadata VA `100ff7620`, descriptor `dda6f4`). The matching branch loads the changed-display message at `ec8b40`, allocates a DesktopControl error and throws it. The message asks for a fresh picture. A separate path at VA `10046082c–10046084c` references releasing held input while awaiting a new display frame. This is direct evidence for rejecting stale display input. The precise timing of every switch is unknown.
* `UserInputInterruption` (`dca4f8–dca5a4`) groups pointer, keyboard and click activity and tracks boundaries, pressed buttons and when a new picture is required. Settings text at `eb7410–eb7530` distinguishes three quiet periods. `ClickPacing.Review` (`dd9fd8`) carries a point, command, deadline, currency check, picture request and phase. This supports separate takeover and review mechanisms. It does not establish that every click is reviewed.

## Decisions for Lumen

Keep the existing pointer, local brain protocol, user confirmation policy and provider choices. The transferable ideas are stable access to Stop, distinguishing a requested voice connection from an open mic, and invalidating coordinates when their reference frame is lost. Recording, background helpers, new network transports and changes to approval timing would expand scope and privacy exposure without solving these issues.

## Changes and verification

| Finding | Lumen behavior | Where to check |
| --- | --- | --- |
| Separate task controls from pointer motion | Stop stays above the scroll area while work or voice is pending. Right-clicking the menu-bar item also offers Stop while connected. It cancels work and the microphone. Screen capture stays connected. | `FreefallApp/PopoverView.swift`, `main.swift` |
| Voice startup and input state are distinct | The command panel distinguishes starting voice from an open microphone. Active typed tasks no longer report voice transmission with the mic closed. Mic state remains visible during work. | `FreefallApp/AppState.swift`, `FreefallCore/Disclosure.swift` |
| User interruption invalidates queued work | Stop and double Escape share cancellation for pending requests, deferred Live consent and delayed Insert. A stopped client declines late confirmations. Live shutdown clears the user transcript and discards late Live events while off. | `AppState.cancelRequests`, `ClientSession.userStop`, `clearLive` |
| Display changes invalidate coordinates | A target exit, display change, changed crop or resolution drops old mappings. Frame IDs advance across capture restarts. A pointer command naming a missing frame gets `stale_target`. The executor checks for another geometry change just before dispatch. The existing Python dispatcher waits for a newer frame before replanning. | `FreefallClient/ClientSession.swift` and `src/freefall/server/dispatch.py` |
| Capture target and overlay visibility must agree with the UI | Skydive includes explicit capture-target and own-window exclusion errors at `ea6250–ea63d0`. In Lumen, changing overlay visibility now refreshes capture. An empty Private picker withholds client state and returns empty accessibility results. Unbound private accessibility lookups also return no elements. | `AppState.captureChanged`, `ClientSession.publishState`, `answerAX` |

The frame check applies to commands with a screenshot point, including the start of a drag. Commands without a frame ID retain their existing behavior. Accessibility actions still re-read the referenced element. This check cannot undo input already posted to macOS. The Live protocol has no per-stream ID to distinguish an old packet after another Live stream has started.

The focused verification used the Swift package's offline sessions, simulated input, and synthetic frames. The 37 Swift tests covered the session controls, dispatch, privacy indicators, Live shutdown and related existing behavior. I rendered the active and idle command views using the app's sample data. Four local WebSocket cases covered takeover, held input and approval, and stale-frame replanning with both successful and insufficient final verification. The stale test previously relied on a default confidence of 0.5 while expecting success at a threshold of 0.7. It now supplies both scores explicitly and checks the terminal states.

Reproduce from the repository root with the development environment installed.

```sh
swift test --package-path app --filter 'SessionControlTests|FlightDispatchTests|MenuBarActivityTests|liveSessionsDoNotDoubleSpeak|stopCancelsWaitAndQueue|privateModeWithoutAnAppWithholdsMetadata|DisclosureTests'
.venv/bin/python -m pytest -q tests/test_server.py -k 'stale_replans or nack_stops_pending or held_modifier'
```

The broader Ghidra overview timed out. The code paths above come from local disassembly and metadata, with the separate REA inventory cited above. Skydive's live session behavior, real Lumen microphone capture, cloud responses and physical display switching were outside the offline checks. No Skydive assets or executable code were added to Lumen.
