import Foundation
import AVFoundation
import GameController
import UIKit
#if canImport(TimingCore)
import TimingCore
#endif

enum HostClock {
    static func now() -> Double { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }
}

final class RunWriter {
    private let queue = DispatchQueue(label: "lab.recording", qos: .utility)
    private var record: RunRecord
    private var audio: FileHandle?
    private var frames = 0
    private var closed = false
    private var lastSelectedPressed = false
    private var count = 0
    let folder: URL

    init(configuration: RunConfiguration, metadata: [String: String], directory: URL) throws {
        record = RunRecord(configuration: configuration, metadata: metadata)
        folder = directory.appendingPathComponent(record.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if configuration.microphone {
            let url = folder.appendingPathComponent("audio.f32le")
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            audio = try FileHandle(forWritingTo: url)
        }
    }
    func arm(selectedAlreadyPressed: Bool) -> Double {
        queue.sync {
            record.armHostSeconds = HostClock.now()
            lastSelectedPressed = selectedAlreadyPressed
            if selectedAlreadyPressed { record.warnings.append("Selected button was held at arm time; release it before the first trial.") }
            return record.armHostSeconds!
        }
    }
    func add(_ event: InputEvent, selectedButton: String) {
        queue.async {
            guard !self.closed, let arm = self.record.armHostSeconds, event.callbackHostSeconds >= arm,
                  self.record.stopHostSeconds.map({ event.callbackHostSeconds <= $0 }) ?? true else { return }
            // Keep all event changes for audit; only the chosen button's rising edges count.
            var event = event
            if event.element == selectedButton, let pressed = event.pressed {
                event.selectedPress = pressed && !self.lastSelectedPressed
                self.lastSelectedPressed = pressed
                if event.selectedPress { self.count += 1 }
            }
            self.record.events.append(event)
            if self.record.events.count >= 200000 {
                self.record.stopHostSeconds = event.callbackHostSeconds
                self.record.warnings.append("Event safety cap reached; recording truncated.")
            }
        }
    }
    func appendAudio(_ data: Data, frames: Int, hostSeconds: Double?, sampleTime: Int64?, sampleRate: Double, arrival: Double) {
        queue.async {
            guard !self.closed else { return }
            do {
                try self.audio?.write(contentsOf: data)
                self.record.audioChunks.append(AudioChunk(sampleOffset: self.frames, frameCount: frames, hostSeconds: hostSeconds, sampleTime: sampleTime, sampleRate: sampleRate, arrivalHostSeconds: arrival))
                self.frames += frames
            } catch {
                self.record.warnings.append("Audio write failed: \(error.localizedDescription)")
            }
        }
    }
    func markStop(_ reason: String) {
        let now = HostClock.now()
        queue.sync { record.stopHostSeconds = record.stopHostSeconds ?? now; record.stopReason = reason }
    }
    func saveSequence(_ sequence: GuidedSequence) {
        queue.async {
            self.record.guidedTrials = sequence.trials
            self.record.cueMarkers = sequence.cues
        }
    }
    func snapshot() -> (count: Int, seconds: Double) {
        queue.sync { (count, record.armHostSeconds.map { HostClock.now() - $0 } ?? 0) }
    }
    func setMetadata(_ metadata: [String: String]) { queue.sync { record.metadata.merge(metadata) { _, new in new } } }
    func warn(_ text: String) { queue.async { self.record.warnings.append(text) } }
    func finish(completion: @escaping (Result<(URL, Int), Error>) -> Void) {
        queue.async {
            self.closed = true
            do {
                try self.audio?.close(); self.audio = nil
                let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let json = try encoder.encode(self.record)
                try json.write(to: self.folder.appendingPathComponent("run.json"), options: .atomic)
                var entries = [("run.json", json)]
                let audioURL = self.folder.appendingPathComponent("audio.f32le")
                if FileManager.default.fileExists(atPath: audioURL.path) { entries.append(("audio.f32le", try Data(contentsOf: audioURL))) }
                let explanation = "Controller Timing Lab. Experimental acoustic timing proxy, not absolute electrical input latency. Includes microphone audio; review before sharing. Run analyze.py on this ZIP. Negotiated Bluetooth interval is not measured by this app."
                entries.append(("READ-ME.txt", Data(explanation.utf8)))
                let zip = self.folder.appendingPathExtension("zip")
                try StoredZIP.make(files: entries).write(to: zip, options: .atomic)
                completion(.success((zip, self.count)))
            } catch { completion(.failure(error)) }
        }
    }
}

final class MicrophoneCapture {
    private let engine = AVAudioEngine()
    private var tapped = false
    static func permission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in continuation.resume(returning: granted) }
        }
    }
    static func metadata() -> [String: String] {
        let s = AVAudioSession.sharedInstance()
        return ["audioCategory": s.category.rawValue, "audioMode": s.mode.rawValue,
                "audioSampleRate": String(s.sampleRate), "audioIOBufferSeconds": String(s.ioBufferDuration),
                "audioInputLatencySeconds": String(s.inputLatency),
                "audioInputPorts": s.currentRoute.inputs.map { "\($0.portType.rawValue):\($0.portName):\($0.uid)" }.joined(separator: "|"),
                "audioOutputPorts": s.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: "|")]
    }
    func start(writer: RunWriter) throws {
        let session = AVAudioSession.sharedInstance()
        // Passive microphone recording: no Bluetooth audio route and no response sound.
        try session.setCategory(.record, mode: .measurement, options: [])
        try session.setPreferredSampleRate(48000)
        try session.setPreferredIOBufferDuration(0.005)
        try session.setActive(true)
        guard let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) else { throw CaptureError.noBuiltInMicrophone }
        try session.setPreferredInput(builtIn)
        guard session.currentRoute.inputs.allSatisfy({ $0.portType == .builtInMic }), !session.currentRoute.inputs.isEmpty else { throw CaptureError.noBuiltInMicrophone }
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CaptureError.invalidAudioFormat }
        node.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, when in
            let arrival = HostClock.now()
            guard let channels = buffer.floatChannelData else { writer.warn("Non-Float32 microphone buffer; audio omitted."); return }
            let count = Int(buffer.frameLength), stride = buffer.stride
            // Copy before the tap returns; never retain borrowed AVAudioPCMBuffer memory.
            var samples = [Float](repeating: 0, count: count)
            for i in 0..<count { samples[i] = channels[0][i * stride] }
            let data = samples.withUnsafeBytes { Data($0) }
            writer.appendAudio(data, frames: count, hostSeconds: when.isHostTimeValid ? AVAudioTime.seconds(forHostTime: when.hostTime) : nil,
                               sampleTime: when.isSampleTimeValid ? when.sampleTime : nil, sampleRate: buffer.format.sampleRate, arrival: arrival)
        }
        tapped = true
        engine.prepare(); try engine.start()
        var metadata = Self.metadata()
        metadata["audioTapSampleRate"] = String(format.sampleRate)
        metadata["audioTapChannels"] = String(format.channelCount)
        metadata["audioSelectedChannel"] = "0"
        writer.setMetadata(metadata)
    }
    func stop() {
        engine.stop()
        if tapped { engine.inputNode.removeTap(onBus: 0); tapped = false }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

enum CaptureError: LocalizedError {
    case noBuiltInMicrophone, invalidAudioFormat, controllerChanged
    var errorDescription: String? {
        switch self {
        case .noBuiltInMicrophone: return "The built-in microphone is unavailable. Disconnect audio accessories and retry."
        case .invalidAudioFormat: return "The microphone format is unavailable."
        case .controllerChanged: return "Connect exactly one supported controller before starting."
        }
    }
}

final class ControllerCapture {
    private let queue = DispatchQueue(label: "lab.controller", qos: .userInteractive)
    private var controller: GCController?
    private var originalQueue: DispatchQueue?
    func start(controller: GCController, writer: RunWriter, button: String, onEvent: @escaping (InputEvent) -> Void) {
        self.controller = controller
        originalQueue = controller.handlerQueue
        controller.handlerQueue = queue
        controller.extendedGamepad?.valueChangedHandler = { profile, element in
            let callbackTime = HostClock.now() // First operation: before logging, UI or queue hops.
            let timestamp = profile.lastEventTimestamp
            let buttons: [(String, GCControllerButtonInput)] = [("A", profile.buttonA), ("B", profile.buttonB), ("X", profile.buttonX), ("Y", profile.buttonY), ("L1", profile.leftShoulder), ("R1", profile.rightShoulder), ("L2", profile.leftTrigger), ("R2", profile.rightTrigger)]
            if let (name, input) = buttons.first(where: { $0.1 === element }) {
                let event = InputEvent(callbackHostSeconds: callbackTime, frameworkEventTimestamp: timestamp, element: name, value: Double(input.value), pressed: input.isPressed, selectedPress: false)
                writer.add(event, selectedButton: button)
                onEvent(event) // UI/sequence delivery happens only after timestamping and raw logging.
            } else {
                let pads: [(String, GCControllerDirectionPad)] = [("leftStick", profile.leftThumbstick), ("rightStick", profile.rightThumbstick), ("dpad", profile.dpad)]
                for (name, pad) in pads where pad === element || pad.xAxis === element || pad.yAxis === element {
                    writer.add(InputEvent(callbackHostSeconds: callbackTime, frameworkEventTimestamp: timestamp, element: name + ".x", value: Double(pad.xAxis.value), pressed: nil, selectedPress: false), selectedButton: button)
                    writer.add(InputEvent(callbackHostSeconds: callbackTime, frameworkEventTimestamp: timestamp, element: name + ".y", value: Double(pad.yAxis.value), pressed: nil, selectedPress: false), selectedButton: button)
                }
            }
        }
    }
    func stop() {
        queue.sync { controller?.extendedGamepad?.valueChangedHandler = nil }
        if let originalQueue { controller?.handlerQueue = originalQueue }
        controller = nil; originalQueue = nil
    }
    static func pressed(_ button: String, controller: GCController) -> Bool {
        guard let p = controller.extendedGamepad else { return false }
        return ["A": p.buttonA, "B": p.buttonB, "X": p.buttonX, "Y": p.buttonY, "L1": p.leftShoulder, "R1": p.rightShoulder][button]?.isPressed ?? false
    }
}
