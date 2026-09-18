import SwiftUI
import GameController
import AVFoundation
import Combine
import Darwin
#if canImport(TimingCore)
import TimingCore
#endif

@main
struct ControllerTimingLabApp: App {
    @StateObject private var lab = LabModel()
    @Environment(\.scenePhase) private var scenePhase
    var body: some Scene {
        WindowGroup {
            LabView(lab: lab)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background || (phase == .inactive && lab.phase == "Recording") {
                        lab.stop(reason: "App left the foreground")
                    }
                }
        }
    }
}

struct Archive: Identifiable {
    let url: URL
    let date: Date
    var id: String { url.lastPathComponent }
}

enum TestPreset: String, CaseIterable {
    case oneWired = "Backbone One wired"
    case proWired = "Pro wired"
    case proBluetooth = "Pro Bluetooth"
    case dualSenseWired = "DualSense wired"
    case dualSenseOff = "DualSense Bluetooth GM off"
    case dualSenseOn = "DualSense Bluetooth GM on"
}

@MainActor
final class LabModel: ObservableObject {
    @Published var configuration = RunConfiguration()
    @Published var phase = "Ready"
    @Published var status = "Connect exactly one controller."
    @Published var controllers: [GCController] = []
    @Published var count = 0
    @Published var seconds = 0.0
    @Published var archives: [Archive] = []
    @Published var error: String?
    @Published var share: Archive?
    @Published var setupConfirmed = false
    @Published var cueStage: GuidedSequence.Stage = .waiting
    @Published var trialNumber = 0
    @Published var validSequences = 0
    @Published var trialFeedback = ""
    private var sequence = GuidedSequence(target: 50)
    private var writer: RunWriter?
    private var microphone: MicrophoneCapture?
    private let input = ControllerCapture()
    private var activeID: UUID?
    private var armHostSeconds = Double.infinity
    private var subscriptions = Set<AnyCancellable>()
    var busy: Bool { phase != "Ready" }
    var directory: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("TimingRuns") }

    init() {
        refreshControllers(); refreshArchives()
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            NotificationCenter.default.publisher(for: name).receive(on: DispatchQueue.main).sink { [weak self] _ in
                guard let self else { return }
                if self.busy { self.stop(reason: "Controller connection changed") }
                self.refreshControllers()
            }.store(in: &subscriptions)
        }
        NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self, self.phase == "Recording", self.configuration.microphone else { return }
            self.writer?.warn("Audio route changed during measurement; do not compare this run.")
            self.stop(reason: "Audio route changed")
        }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main).sink { [weak self] note in
            if (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue {
                self?.stop(reason: "Audio session interrupted")
            }
        }.store(in: &subscriptions)
        Timer.publish(every: 0.1, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            guard let self, self.phase == "Recording", let writer = self.writer else { return }
            let progress = writer.snapshot()
            if Int(self.seconds) != Int(progress.seconds) { self.seconds = progress.seconds }
            let previousCues = self.sequence.cues.count
            self.sequence.tick(at: HostClock.now(), rest: Double.random(in: 0.6...1.2))
            if self.sequence.cues.count != previousCues { self.publishSequence() }
            if self.sequence.finished { self.stop(reason: "Target reached") }
            else if progress.seconds >= 300 { self.stop(reason: "Five-minute limit") }
            else if ProcessInfo.processInfo.thermalState == .critical { self.stop(reason: "Critical thermal state") }
        }.store(in: &subscriptions)
    }

    func refreshControllers() {
        controllers = GCController.controllers()
        setupConfirmed = false
        if !busy {
            status = controllers.count == 1 ? "Controller connected. Configure a run below." : "Connect exactly one controller; currently \(controllers.count)."
        }
    }
    func applyPreset(_ preset: TestPreset) {
        guard !busy else { return }
        setupConfirmed = false
        let family = preset == .oneWired ? "Backbone One" : (preset.rawValue.hasPrefix("Pro") ? "Pro" : "DualSense")
        if !configuration.condition.hasPrefix(family) {
            configuration.unitID = family + "-1"
            configuration.firmware = "Unknown"
            configuration.notes = ""
        }
        configuration.condition = preset.rawValue
        configuration.transport = preset == .oneWired || preset == .proWired || preset == .dualSenseWired ? "Wired (operator declared)" : "Bluetooth (operator declared)"
        configuration.gameMode = "Unknown"
        configuration.expectedGameMode = preset == .dualSenseOn ? "On" : (preset == .dualSenseOff ? "Off" : nil)
        let context = family == "Backbone One" ? "Record the physical Backbone One unit and firmware. Wired transport is operator confirmed." : family == "Pro"
            ? "Record the exact physical unit and firmware. Transport is operator declared; negotiated Bluetooth interval is not measured."
            : "Verify actual Game Mode before arming. Game Mode On is a candidate fast Bluetooth condition, not confirmation of a 7.5 ms interval."
        if !configuration.notes.contains(context) {
            configuration.notes += (configuration.notes.isEmpty ? "" : "\n") + context
        }
    }
    func refreshArchives() {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey])) ?? []
        archives = urls.filter { $0.pathExtension == "zip" }.map {
            Archive(url: $0, date: (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast)
        }.sorted { $0.date > $1.date }
    }
    private func metadata(controller: GCController) -> [String: String] {
        var system = utsname(); uname(&system)
        let capacity = MemoryLayout.size(ofValue: system.machine)
        let machine = withUnsafePointer(to: &system.machine) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { String(cString: $0) }
        }
        return ["harnessVersion": "1.1", "guidedProtocolVersion": "1",
                "cueClockDefinition": "Host timestamps of UI cue requests, not display presentation or latency start times",
                "setupConfirmed": String(setupConfirmed), "captureBuild": Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "Unknown", "deviceModel": machine,
                "osVersion": UIDevice.current.systemVersion, "osBuild": ProcessInfo.processInfo.operatingSystemVersionString,
                "controllerVendor": controller.vendorName ?? "Unknown", "controllerProductCategory": controller.productCategory,
                "controllerIsAttached": String(controller.isAttachedToDevice),
                "negotiatedBluetoothInterval": "Not measured; operator transport and Game Mode labels are not protocol verification",
                "thermalStateStart": String(ProcessInfo.processInfo.thermalState.rawValue),
                "lowPowerMode": String(ProcessInfo.processInfo.isLowPowerModeEnabled),
                "callbackAPI": "GCExtendedGamepad.valueChangedHandler on dedicated userInteractive serial queue",
                "callbackDelivery": "State changes exposed by GameController, not a complete transport packet trace"]
    }

    var controllerMismatch: String? {
        guard let controller = controllers.first else { return nil }
        let actual = (controller.productCategory + " " + (controller.vendorName ?? "")).lowercased()
        let label = configuration.condition.lowercased()
        if actual.contains("dualsense") && (label.hasPrefix("pro ") || label.contains("backbone")) {
            return "A DualSense is connected. Choose a DualSense preset or correct the condition label."
        }
        if actual.contains("backbone") && label.contains("dualsense") {
            return "A Backbone is connected. Choose a Backbone preset or correct the condition label."
        }
        return nil
    }
    private func receive(_ event: InputEvent, token: UUID) {
        guard phase == "Recording", activeID == token, event.callbackHostSeconds >= armHostSeconds, let pressed = event.pressed else { return }
        if event.element == configuration.button {
            sequence.input(pressed: pressed, at: event.callbackHostSeconds, receivedAt: HostClock.now())
        } else if pressed { sequence.flag("other_button_pressed") }
        publishSequence()
    }
    private func publishSequence() {
        cueStage = sequence.stage
        count = sequence.completed
        trialNumber = sequence.trials.count
        validSequences = sequence.validSequences
        let issue = sequence.trials.last?.issues.first
        trialFeedback = ["early_release": "Released early. This attempt is kept and flagged.",
                         "extra_press": "Extra press detected. Release and rest your finger.",
                         "press_before_cue": "Pressed before the cue. Follow the next instructions.",
                         "press_timeout": "No press received. This attempt is kept and flagged.",
                         "release_timeout": "Still waiting for release. This attempt is flagged.",
                         "other_button_pressed": "Another button was pressed. This attempt is flagged."][issue ?? ""] ?? ""
        writer?.saveSequence(sequence)
    }

    func begin() {
        guard !busy else { return }
        guard controllers.count == 1, let controller = controllers.first, controller.extendedGamepad != nil else {
            error = CaptureError.controllerChanged.localizedDescription; return
        }
        guard !configuration.condition.trimmingCharacters(in: .whitespaces).isEmpty,
              !configuration.unitID.trimmingCharacters(in: .whitespaces).isEmpty,
              !configuration.pairID.trimmingCharacters(in: .whitespaces).isEmpty else {
            error = "Fill in condition, physical unit ID, and paired block ID."; return
        }
        if let mismatch = controllerMismatch { error = mismatch; return }
        guard setupConfirmed else { error = "Confirm the detected controller, condition, transport and Game Mode before starting."; return }
        guard !ControllerCapture.pressed(configuration.button, controller: controller) else {
            error = "Release the selected button before starting."; return
        }
        if let expected = configuration.expectedGameMode, configuration.gameMode != expected {
            error = "This preset calls for Game Mode \(expected). Check its state on the phone, then set Game Mode · observed to \(expected) before starting. Selecting a preset does not activate Game Mode."
            return
        }
        sequence = GuidedSequence(target: configuration.targetPresses)
        armHostSeconds = .infinity
        let token = UUID(); activeID = token; phase = "Preparing"; count = 0; seconds = 0
        status = configuration.microphone ? "Preparing microphone. Keep quiet and release the button." : "Preparing controller event capture."
        Task {
            do {
                if configuration.microphone {
                    let allowed = await MicrophoneCapture.permission()
                    guard activeID == token else { return }
                    guard allowed else { throw NSError(domain: "Microphone", code: 1, userInfo: [NSLocalizedDescriptionKey: "Enable microphone access in Settings, or turn off acoustic capture for event diagnostics only."]) }
                }
                guard activeID == token else { return }
                guard GCController.controllers().count == 1, GCController.controllers().first === controller else { throw CaptureError.controllerChanged }
                let run = try RunWriter(configuration: configuration, metadata: metadata(controller: controller), directory: directory)
                writer = run
                if configuration.microphone {
                    let mic = MicrophoneCapture(); microphone = mic
                    try mic.start(writer: run)
                }
                input.start(controller: controller, writer: run, button: configuration.button) { [weak self] event in
                    DispatchQueue.main.async { self?.receive(event, token: token) }
                }
                UIApplication.shared.isIdleTimerDisabled = true
                try await Task.sleep(nanoseconds: 1_000_000_000)
                guard activeID == token, phase == "Preparing" else { return }
                armHostSeconds = run.arm(selectedAlreadyPressed: ControllerCapture.pressed(configuration.button, controller: controller))
                sequence = GuidedSequence(target: configuration.targetPresses)
                sequence.start(at: armHostSeconds, pressed: ControllerCapture.pressed(configuration.button, controller: controller), rest: 1)
                phase = "Recording"
                publishSequence()
            } catch {
                guard activeID == token else { return }
                self.error = error.localizedDescription
                if writer != nil { stop(reason: "Setup failed: \(error.localizedDescription)") }
                else { phase = "Ready"; activeID = nil; status = "Setup failed. Correct the issue and retry." }
            }
        }
    }

    func stop(reason: String = "Operator stopped") {
        guard busy, phase != "Saving" else { return }
        activeID = nil
        guard let run = writer else { phase = "Ready"; return }
        if !sequence.finished && phase == "Recording" { sequence.abort(at: HostClock.now()) }
        if phase == "Recording" { run.saveSequence(sequence) }
        run.markStop(reason); input.stop()
        run.setMetadata(["thermalStateEnd": String(ProcessInfo.processInfo.thermalState.rawValue)])
        if reason != "Target reached" && reason != "Operator stopped" { run.warn(reason) }
        phase = "Saving"; status = "Saving timestamped audio and input events…"
        Task {
            // Retain a short audio tail: timestamped audio can be delivered after input callbacks.
            if microphone != nil { try? await Task.sleep(nanoseconds: 300_000_000) }
            microphone?.stop(); microphone = nil
            UIApplication.shared.isIdleTimerDisabled = false
            run.finish { result in
                Task { @MainActor in
                    self.writer = nil; self.phase = "Ready"; self.refreshArchives()
                    switch result {
                    case .success((_, let captured)):
                        self.count = self.sequence.completed
                        self.status = "Saved \(captured) presses in \(self.sequence.trials.count) attempts; \(self.sequence.validSequences) passed sequencing. Export for separate acoustic review."
                    case .failure(let error):
                        self.error = error.localizedDescription
                        self.status = "Export failed. Check TimingRuns in Files for recoverable raw files."
                    }
                }
            }
        }
    }
}

struct LabView: View {
    @ObservedObject var lab: LabModel
    var body: some View {
        NavigationStack {
            Group {
            if lab.phase == "Recording" { GuidedCaptureView(lab: lab) }
            else { Form {
                Section {
                    Text("Measure controller events against an audible button click using this phone’s microphone.")
                    Text("An acoustic timing proxy. Electrical actuation and the Bluetooth interval are not measured.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Connection") {
                    ForEach(Array(lab.controllers.enumerated()), id: \.offset) { _, controller in
                        VStack(alignment: .leading) {
                            Text(controller.vendorName ?? "Controller")
                            Text(controller.productCategory).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if lab.controllers.isEmpty { Text("Pair in Settings or attach a wired controller.").foregroundStyle(.secondary) }
                }
                Section("Run conditions") {
                    Menu("Load controller preset") {
                        ForEach(TestPreset.allCases, id: \.self) { preset in
                            Button(preset.rawValue) { lab.applyPreset(preset) }
                        }
                        Button("Custom condition") { lab.configuration.expectedGameMode = nil }
                    }
                    TextField("Condition label", text: $lab.configuration.condition)
                    TextField("Physical unit ID", text: $lab.configuration.unitID)
                    TextField("Firmware version", text: $lab.configuration.firmware)
                    TextField("Paired block ID", text: $lab.configuration.pairID)
                        .keyboardType(.numbersAndPunctuation)
                    Picker("Transport · declared", selection: $lab.configuration.transport) {
                        Text("Wired").tag("Wired (operator declared)")
                        Text("Bluetooth").tag("Bluetooth (operator declared)")
                    }
                    Picker("Game Mode · observed", selection: $lab.configuration.gameMode) {
                        ForEach(["Unknown", "On", "Off"], id: \.self) { Text($0) }
                    }
                    Picker("Button", selection: $lab.configuration.button) {
                        ForEach(["A", "B", "X", "Y", "L1", "R1"], id: \.self) { Text($0) }
                    }
                    Picker("Attempts", selection: $lab.configuration.targetPresses) {
                        Text("50").tag(50); Text("100").tag(100)
                    }
                    Toggle("Record acoustic reference", isOn: $lab.configuration.microphone)
                    TextField("Position, OS settings, session notes", text: $lab.configuration.notes, axis: .vertical)
                    if let mismatch = lab.controllerMismatch { Text(mismatch).foregroundStyle(.red) }
                    Toggle("I checked the controller, labels, transport and Game Mode", isOn: $lab.setupConfirmed)
                    Text("The detected name may not distinguish Backbone One from Pro. Confirm the physical model yourself. Game Mode is changed in Control Center; this form only records your observation.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("Use the same physical unit, button, microphone position and audio route for a wired/Bluetooth pair. A / B / X / Y use the GameController layout (A is the bottom face button).")
                        .font(.footnote).foregroundStyle(.secondary)
                }.disabled(lab.busy)
                Section(lab.phase) {
                    if lab.busy || lab.count > 0 {
                        Text("\(lab.count) presses · \(Int(lab.seconds)) seconds").font(.title2.monospacedDigit())
                    }
                    Text(lab.status)
                    if lab.busy {
                        Button("Stop and save", role: .destructive) { lab.stop() }.disabled(lab.phase == "Saving")
                    } else {
                        Button("Start run") { lab.begin() }.disabled(lab.controllers.count != 1)
                    }
                }
                Section("Exports · \(lab.archives.count)") {
                    Text("ZIPs contain ambient microphone audio. Files stay on this phone until you share them. No network service is used.")
                        .font(.footnote).foregroundStyle(.secondary)
                    ForEach(lab.archives) { archive in
                        Button { lab.share = archive } label: {
                            VStack(alignment: .leading) {
                                Text(archive.date.formatted(date: .abbreviated, time: .standard))
                                Text(String(archive.id.prefix(8)) + " · Share ZIP").font(.caption)
                            }
                        }.disabled(lab.busy)
                    }
                }
            }
            }
            }
            .navigationTitle(lab.phase == "Recording" ? "Timing Lab" : "Controller Timing Lab")
            .onChange(of: lab.configuration) { _, _ in lab.setupConfirmed = false }
            .sheet(item: $lab.share) { ShareSheet(url: $0.url) }
            .alert("Recording issue", isPresented: Binding(get: { lab.error != nil }, set: { if !$0 { lab.error = nil } })) {
                Button("OK", role: .cancel) { lab.error = nil }
            } message: { Text(lab.error ?? "") }
        }
    }
}

struct GuidedCaptureView: View {
    @ObservedObject var lab: LabModel
    private var cue: (String, String, String) {
        switch lab.cueStage {
        case .waiting: return ("hand.raised", "Release the button", "Keep your grip steady. We’ll start once it’s released.")
        case .rest: return ("pause", "Rest", "Keep the button released. Wait for the next cue.")
        case .press: return ("hand.point.up", "Press and hold", "Press \(lab.configuration.button) once and keep holding.")
        case .hold: return ("hand.raised.fill", "Keep holding", "Wait until the screen says Release.")
        case .release: return ("hand.point.up.braille", "Release", "Let go of the button. Keep the controller still.")
        case .settling: return ("checkmark", "Trial recorded", "Rest your finger. Sound quality is checked after export.")
        case .finished: return ("checkmark.circle", "Finished", "Saving the recording.")
        }
    }
    var body: some View {
        VStack(spacing: 24) {
            Text("ATTEMPT \(max(1, lab.trialNumber)) / \(lab.configuration.targetPresses)")
                .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            Spacer()
            Image(systemName: cue.0).font(.system(size: 56, weight: .light)).accessibilityHidden(true)
            Text(cue.1).font(.system(size: 40, weight: .semibold, design: .rounded)).multilineTextAlignment(.center)
            Text(cue.2).font(.title3).multilineTextAlignment(.center).foregroundStyle(.secondary)
            Spacer()
            if !lab.trialFeedback.isEmpty {
                Text(lab.trialFeedback).font(.callout).foregroundStyle(.orange).multilineTextAlignment(.center)
            }
            Text("\(lab.count) complete · \(lab.validSequences) passed sequencing")
                .font(.subheadline.monospacedDigit())
            Text("Silent cues · No need to hurry")
                .font(.footnote).foregroundStyle(.secondary)
            Button("Stop and save", role: .destructive) { lab.stop() }.buttonStyle(.bordered)
        }
        .padding(28).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
