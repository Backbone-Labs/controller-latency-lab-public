import Foundation

public struct RunConfiguration: Codable, Equatable {
    public var condition = "Pro wired"
    public var unitID = "Pro-1"
    public var firmware = "Unknown"
    public var transport = "Wired (operator declared)"
    public var gameMode = "Unknown"
    public var expectedGameMode: String? = nil
    public var pairID = "1"
    public var button = "A"
    public var microphone = true
    public var targetPresses = 50
    public var notes = ""
    public init() {}
}

public struct InputEvent: Codable {
    public var callbackHostSeconds: Double
    public var frameworkEventTimestamp: Double
    public var element: String
    public var value: Double
    public var pressed: Bool?
    public var selectedPress: Bool
    public init(callbackHostSeconds: Double, frameworkEventTimestamp: Double, element: String, value: Double, pressed: Bool?, selectedPress: Bool) {
        self.callbackHostSeconds = callbackHostSeconds
        self.frameworkEventTimestamp = frameworkEventTimestamp
        self.element = element; self.value = value; self.pressed = pressed; self.selectedPress = selectedPress
    }
}

public struct AudioChunk: Codable {
    public var sampleOffset: Int
    public var frameCount: Int
    public var hostSeconds: Double?
    public var sampleTime: Int64?
    public var sampleRate: Double
    public var arrivalHostSeconds: Double
    public init(sampleOffset: Int, frameCount: Int, hostSeconds: Double?, sampleTime: Int64?, sampleRate: Double, arrivalHostSeconds: Double) {
        self.sampleOffset = sampleOffset; self.frameCount = frameCount; self.hostSeconds = hostSeconds
        self.sampleTime = sampleTime; self.sampleRate = sampleRate; self.arrivalHostSeconds = arrivalHostSeconds
    }
}

public struct RunRecord: Codable {
    public var schemaVersion = 1
    public var id: String
    public var createdUTC: String
    public var configuration: RunConfiguration
    public var metadata: [String: String]
    public var armHostSeconds: Double?
    public var stopHostSeconds: Double?
    public var stopReason = ""
    public var events: [InputEvent] = []
    public var audioChunks: [AudioChunk] = []
    public var guidedTrials: [GuidedTrial]? = nil
    public var cueMarkers: [CueMarker]? = nil
    public var warnings: [String] = []
    public var measurementDefinition = "callback host timestamp minus microphone transient sample host timestamp; an uncalibrated acoustic proxy, not physical button-to-app latency"
    public var clockDefinition = "callback and audio host timestamps use AVAudioTime.seconds(forHostTime:), based on mach_absolute_time. Framework timestamps are stored separately; their epoch is not assumed."
    public var audioDefinition = "audio.f32le contains mono channel 0, IEEE Float32 little-endian; audioChunks map file offsets to timestamped buffers. No audio output is generated."
    public init(configuration: RunConfiguration, metadata: [String: String]) {
        self.id = UUID().uuidString
        self.createdUTC = ISO8601DateFormatter().string(from: Date())
        self.configuration = configuration; self.metadata = metadata
    }
}

public enum Statistics {
    public static func percentile(_ values: [Double], _ p: Double) -> Double? {
        let sorted = values.filter(\.isFinite).sorted()
        guard !sorted.isEmpty else { return nil }
        let pos = min(1, max(0, p)) * Double(sorted.count - 1)
        let lo = Int(pos), hi = min(lo + 1, sorted.count - 1)
        return sorted[lo] + (sorted[hi] - sorted[lo]) * (pos - Double(lo))
    }
}

// Uncompressed ZIP32, avoiding a third-party dependency on the phone.
// A run is capped to three minutes, well below the ZIP32 size limit.
public enum StoredZIP {
    public static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xffffffff
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ ((crc & 1) != 0 ? 0xedb88320 : 0) }
        }
        return crc ^ 0xffffffff
    }
    public static func make(files: [(String, Data)]) -> Data {
        var result = Data(), directory = Data()
        func u16(_ v: UInt16, into d: inout Data) { var v = v.littleEndian; withUnsafeBytes(of: &v) { d.append(contentsOf: $0) } }
        func u32(_ v: UInt32, into d: inout Data) { var v = v.littleEndian; withUnsafeBytes(of: &v) { d.append(contentsOf: $0) } }
        for (name, data) in files {
            let bytes = Data(name.utf8), offset = UInt32(result.count), crc = crc32(data), size = UInt32(data.count)
            u32(0x04034b50, into: &result)
            for n: UInt16 in [20, 0x0800, 0, 0, 33] { u16(n, into: &result) }
            for n in [crc, size, size] { u32(n, into: &result) }
            u16(UInt16(bytes.count), into: &result); u16(0, into: &result)
            result.append(bytes); result.append(data)
            u32(0x02014b50, into: &directory)
            for n: UInt16 in [20, 20, 0x0800, 0, 0, 33] { u16(n, into: &directory) }
            for n in [crc, size, size] { u32(n, into: &directory) }
            for n in [UInt16(bytes.count), 0, 0, 0, 0] { u16(n, into: &directory) }
            u32(0, into: &directory); u32(offset, into: &directory); directory.append(bytes)
        }
        let directoryOffset = UInt32(result.count), directorySize = UInt32(directory.count)
        result.append(directory); u32(0x06054b50, into: &result)
        for n in [UInt16(0), 0, UInt16(files.count), UInt16(files.count)] { u16(n, into: &result) }
        u32(directorySize, into: &result); u32(directoryOffset, into: &result); u16(0, into: &result)
        return result
    }
}
