import XCTest
@testable import TimingCore

final class TimingCoreTests: XCTestCase {
    func testPercentilesPreserveNegativeMeasurementsAndIgnoreNonfinite() {
        XCTAssertEqual(Statistics.percentile([-4, 0, 2, 8, .nan, .infinity], 0.5), 1)
        XCTAssertNil(Statistics.percentile([], 0.5))
        XCTAssertEqual(Statistics.percentile([4], 0.99), 4)
    }
    func testArchiveInteroperability() throws {
        XCTAssertEqual(StoredZIP.crc32(Data("123456789".utf8)), 0xcbf43926)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let zip = folder.appendingPathComponent("run.zip")
        try StoredZIP.make(files: [("run.json", Data("{\"value\":-4}".utf8)), ("audio.f32le", Data([0, 0, 0, 0]))]).write(to: zip)
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", zip.path, "run.json"]; process.standardOutput = pipe
        try process.run(); process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8), "{\"value\":-4}")
    }
    func testRecordingRoundTripPreservesClockDefinitions() throws {
        var r = RunRecord(configuration: RunConfiguration(), metadata: ["negotiatedInterval": "not measured"])
        r.audioChunks = [AudioChunk(sampleOffset: 0, frameCount: 48, hostSeconds: nil, sampleTime: 0, sampleRate: 48000, arrivalHostSeconds: 100)]
        let decoded = try JSONDecoder().decode(RunRecord.self, from: JSONEncoder().encode(r))
        XCTAssertNil(decoded.audioChunks[0].hostSeconds)
        XCTAssertEqual(decoded.metadata["negotiatedInterval"], "not measured")
    }
}
