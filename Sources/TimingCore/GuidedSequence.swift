import Foundation

public struct GuidedTrial: Codable {
    public var number: Int
    public var cueHostSeconds: Double?
    public var pressHostSeconds: Double?
    public var releaseCueHostSeconds: Double?
    public var releaseHostSeconds: Double?
    public var endHostSeconds: Double?
    public var issues: [String] = []
}

public struct CueMarker: Codable {
    public var stage: String
    public var hostSeconds: Double
    public var trial: Int
}

/// UI cue requests use host time but are not display-presentation timestamps.
/// Only the original input callback and audio sample clocks enter latency estimates.
public struct GuidedSequence {
    public enum Stage: String { case waiting, rest, press, hold, release, settling, finished }
    public private(set) var stage: Stage = .waiting
    public private(set) var trials: [GuidedTrial] = []
    public private(set) var cues: [CueMarker] = []
    public private(set) var isPressed = false
    private var deadline = Double.infinity
    private let target: Int
    public var finished: Bool { stage == .finished }
    public var completed: Int { trials.filter { $0.endHostSeconds != nil }.count }
    public var validSequences: Int { trials.filter { $0.endHostSeconds != nil && $0.issues.isEmpty }.count }
    public init(target: Int) { self.target = max(1, target) }

    public mutating func start(at now: Double, pressed: Bool, rest: Double) {
        isPressed = pressed
        transition(pressed ? .waiting : .rest, at: now)
        deadline = now + rest
    }
    private mutating func transition(_ next: Stage, at now: Double) {
        stage = next
        cues.append(CueMarker(stage: next.rawValue, hostSeconds: now, trial: trials.count))
    }
    public mutating func flag(_ reason: String) {
        guard !trials.isEmpty, !trials[trials.count - 1].issues.contains(reason) else { return }
        trials[trials.count - 1].issues.append(reason)
    }
    private mutating func settle(at now: Double) {
        if !trials.isEmpty { trials[trials.count - 1].endHostSeconds = now }
        transition(.settling, at: now)
        deadline = now + 0.3
    }
    public mutating func input(pressed: Bool, at eventTime: Double, receivedAt now: Double) {
        guard !finished, pressed != isPressed else { return }
        isPressed = pressed
        if pressed {
            switch stage {
            case .rest, .waiting:
                trials.append(GuidedTrial(number: trials.count + 1))
                flag("press_before_cue")
                fallthrough
            case .press:
                trials[trials.count - 1].pressHostSeconds = eventTime
                if let cue = trials.last?.cueHostSeconds, eventTime < cue { flag("press_before_cue") }
                transition(.hold, at: now)
                deadline = now + 0.7
            case .settling:
                flag("extra_press")
            default:
                flag("extra_press")
            }
        } else {
            switch stage {
            case .hold, .release:
                trials[trials.count - 1].releaseHostSeconds = eventTime
                if let cue = trials.last?.releaseCueHostSeconds {
                    if eventTime < cue { flag("early_release") }
                } else { flag("early_release") }
                settle(at: now)
            case .settling:
                deadline = now + 0.3
            default: break
            }
        }
    }
    public mutating func tick(at now: Double, rest: Double) {
        switch stage {
        case .waiting where !isPressed:
            transition(.rest, at: now); deadline = now + rest
        case .rest where now >= deadline && !isPressed:
            trials.append(GuidedTrial(number: trials.count + 1, cueHostSeconds: now))
            transition(.press, at: now); deadline = now + 8
        case .press where now >= deadline:
            flag("press_timeout"); settle(at: now)
        case .hold where now >= deadline:
            trials[trials.count - 1].releaseCueHostSeconds = now
            transition(.release, at: now); deadline = now + 8
        case .release where now >= deadline:
            // Never silently end a held-button trial. Keep waiting, bounded by the run safety limit.
            flag("release_timeout")
        case .settling where now >= deadline && !isPressed:
            if trials.count >= target { transition(.finished, at: now) }
            else { transition(.rest, at: now); deadline = now + rest }
        default: break
        }
    }
    public mutating func abort(at now: Double) {
        if !trials.isEmpty && trials.last?.endHostSeconds == nil {
            flag("incomplete_trial")
            trials[trials.count - 1].endHostSeconds = now
        }
        transition(.finished, at: now)
    }
}
