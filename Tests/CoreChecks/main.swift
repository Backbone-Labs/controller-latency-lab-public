import Foundation

// A command-line runner for machines with Swift but without Xcode/XCTest.
@main
struct CoreChecks {
    static func main() throws {
        precondition(Statistics.percentile([-4, 0, 2, 8, .nan, .infinity], 0.5) == 1)
        precondition(Statistics.percentile([], 0.5) == nil)
        precondition(Statistics.percentile([4], 0.99) == 4)
        precondition(StoredZIP.crc32(Data("123456789".utf8)) == 0xcbf43926)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let zip = folder.appendingPathComponent("run.zip")
        try StoredZIP.make(files: [("run.json", Data("{\"value\":-4}".utf8)), ("audio.f32le", Data([0, 0, 0, 0]))]).write(to: zip)
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", zip.path, "run.json"]; process.standardOutput = pipe
        try process.run(); process.waitUntilExit()
        precondition(process.terminationStatus == 0)
        precondition(String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) == "{\"value\":-4}")
        var r = RunRecord(configuration: RunConfiguration(), metadata: ["negotiatedInterval": "not measured"])
        r.audioChunks = [AudioChunk(sampleOffset: 0, frameCount: 48, hostSeconds: nil, sampleTime: 0, sampleRate: 48000, arrivalHostSeconds: 100)]
        let decoded = try JSONDecoder().decode(RunRecord.self, from: JSONEncoder().encode(r))
        precondition(decoded.audioChunks[0].hostSeconds == nil)
        precondition(decoded.metadata["negotiatedInterval"] == "not measured")
        print("PASS: quantiles, CRC32, ZIP interoperability, recording round-trip.")
    }
}
