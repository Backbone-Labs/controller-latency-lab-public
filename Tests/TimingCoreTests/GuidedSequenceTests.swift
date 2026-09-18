import XCTest
@testable import TimingCore

final class GuidedSequenceTests: XCTestCase {
    func ready(target: Int = 1) -> GuidedSequence {
        var s = GuidedSequence(target: target)
        s.start(at: 0, pressed: false, rest: 1)
        s.tick(at: 1, rest: 1)
        XCTAssertEqual(s.stage, .press)
        return s
    }
    func testFinalTrialWaitsForReleaseAndTail() {
        var s = ready()
        s.input(pressed: true, at: 1.2, receivedAt: 1.21)
        s.tick(at: 1.8, rest: 1)
        XCTAssertEqual(s.stage, .hold)
        s.tick(at: 1.92, rest: 1)
        XCTAssertEqual(s.stage, .release)
        XCTAssertFalse(s.finished)
        s.input(pressed: false, at: 2.1, receivedAt: 2.11)
        s.tick(at: 2.3, rest: 1)
        XCTAssertFalse(s.finished)
        s.tick(at: 2.5, rest: 1)
        XCTAssertTrue(s.finished)
        XCTAssertEqual(s.trials.count, 1)
        XCTAssertEqual(s.trials[0].releaseHostSeconds, 2.1)
        XCTAssertTrue(s.trials[0].issues.isEmpty)
    }
    func testEarlyReleaseCountsAsInvalidAttempt() {
        var s = ready()
        s.input(pressed: true, at: 1.2, receivedAt: 1.2)
        s.input(pressed: false, at: 1.3, receivedAt: 1.3)
        s.tick(at: 1.7, rest: 1)
        XCTAssertTrue(s.finished)
        XCTAssertEqual(s.trials[0].issues, ["early_release"])
    }
    func testHeldAtStartCannotArmTrial() {
        var s = GuidedSequence(target: 1)
        s.start(at: 0, pressed: true, rest: 1)
        s.tick(at: 2, rest: 1)
        XCTAssertTrue(s.trials.isEmpty)
        s.input(pressed: false, at: 3, receivedAt: 3)
        s.tick(at: 3, rest: 1)
        s.tick(at: 4.1, rest: 1)
        XCTAssertEqual(s.stage, .press)
    }
    func testExtraPressDuringTailIsLoggedAndDelaysFinish() {
        var s = ready()
        s.input(pressed: true, at: 1.2, receivedAt: 1.2)
        s.tick(at: 2, rest: 1)
        s.input(pressed: false, at: 2.1, receivedAt: 2.1)
        s.input(pressed: true, at: 2.2, receivedAt: 2.2)
        s.tick(at: 3, rest: 1)
        XCTAssertFalse(s.finished)
        XCTAssertTrue(s.trials[0].issues.contains("extra_press"))
        s.input(pressed: false, at: 3.1, receivedAt: 3.1)
        s.tick(at: 3.5, rest: 1)
        XCTAssertTrue(s.finished)
    }
    func testTimeoutAndAbortAreNotSilentRetries() {
        var s = ready(target: 2)
        s.tick(at: 10, rest: 1)
        XCTAssertEqual(s.trials[0].issues, ["press_timeout"])
        s.tick(at: 10.4, rest: 1)
        s.tick(at: 11.5, rest: 1)
        s.input(pressed: true, at: 11.6, receivedAt: 11.6)
        s.abort(at: 12)
        XCTAssertEqual(s.trials.count, 2)
        XCTAssertTrue(s.trials[1].issues.contains("incomplete_trial"))
    }
    func testLateDeliveryDoesNotMakeEarlyReleaseValid() {
        var s = ready()
        s.input(pressed: true, at: 1.2, receivedAt: 1.3)
        s.tick(at: 2.1, rest: 1)
        s.input(pressed: false, at: 1.9, receivedAt: 2.2)
        XCTAssertTrue(s.trials[0].issues.contains("early_release"))
    }
    func testPressDuringRestIsAnInvalidAttempt() {
        var s = GuidedSequence(target: 1)
        s.start(at: 0, pressed: false, rest: 1)
        s.input(pressed: true, at: 0.2, receivedAt: 0.2)
        XCTAssertEqual(s.trials.count, 1)
        XCTAssertTrue(s.trials[0].issues.contains("press_before_cue"))
    }
}
