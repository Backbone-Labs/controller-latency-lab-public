// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "ControllerTimingLab", platforms: [.macOS(.v13), .iOS(.v17)], products: [.library(name: "TimingCore", targets: ["TimingCore"])], targets: [.target(name: "TimingCore"), .testTarget(name: "TimingCoreTests", dependencies: ["TimingCore"])])
