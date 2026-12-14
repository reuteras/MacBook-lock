import Foundation
import XCTest
@testable import ProximityCore

final class SignalMeasurementTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 2_000_000)

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    func testStartsIdle() {
        XCTAssertEqual(SignalMeasurement().phase, .idle)
        XCTAssertFalse(SignalMeasurement().phase.isRunning)
    }

    func testCountsDownWhileWalkingAway() {
        var measurement = SignalMeasurement(walkDuration: 10, measureDuration: 10)
        measurement.start(at: at(0))
        XCTAssertEqual(measurement.phase, .walkingAway(secondsLeft: 10))
        measurement.tick(at: at(0.5))
        XCTAssertEqual(measurement.phase, .walkingAway(secondsLeft: 10))
        measurement.tick(at: at(3))
        XCTAssertEqual(measurement.phase, .walkingAway(secondsLeft: 7))
        measurement.tick(at: at(9.9))
        XCTAssertEqual(measurement.phase, .walkingAway(secondsLeft: 1))
    }

    func testReadingsWhileWalkingAwayAreIgnored() {
        var measurement = SignalMeasurement(walkDuration: 10, measureDuration: 10, margin: 0)
        measurement.start(at: at(0))
        measurement.record(rssi: -40, at: at(1))
        measurement.record(rssi: -40, at: at(5))
        measurement.record(rssi: -80, at: at(12))
        measurement.tick(at: at(20))
        guard case .finished(let result) = measurement.phase else {
            return XCTFail("expected finished, got \(measurement.phase)")
        }
        XCTAssertEqual(result.sampleCount, 1)
        XCTAssertEqual(result.average, -80)
    }

    func testTickReportsPhaseChanges() {
        var measurement = SignalMeasurement(walkDuration: 10, measureDuration: 10)
        measurement.start(at: at(0))
        XCTAssertFalse(measurement.tick(at: at(5)))
        XCTAssertTrue(measurement.tick(at: at(10)))
        XCTAssertEqual(measurement.phase, .measuring(secondsLeft: 10))
        XCTAssertFalse(measurement.tick(at: at(15)))
        XCTAssertEqual(measurement.phase, .measuring(secondsLeft: 5))
        measurement.record(rssi: -70, at: at(16))
        XCTAssertTrue(measurement.tick(at: at(20)))
        XCTAssertFalse(measurement.phase.isRunning)
        XCTAssertFalse(measurement.tick(at: at(30)))
    }

    func testResultAndSuggestion() {
        var measurement = SignalMeasurement(walkDuration: 0, measureDuration: 10, margin: 3)
        measurement.start(at: at(0))
        for (index, rssi) in [-76, -80, -78, -84, -72].enumerated() {
            measurement.record(rssi: rssi, at: at(Double(index + 1)))
        }
        measurement.tick(at: at(10))
        XCTAssertEqual(measurement.phase, .finished(.init(
            sampleCount: 5,
            average: -78,
            minimum: -84,
            maximum: -72,
            suggestedLockRSSI: -75
        )))
    }

    func testSuggestionIsClampedToSliderRange() {
        var near = SignalMeasurement(walkDuration: 0, measureDuration: 5, margin: 3)
        near.start(at: at(0))
        near.record(rssi: -40, at: at(1))
        near.tick(at: at(5))
        guard case .finished(let nearResult) = near.phase else { return XCTFail("not finished") }
        XCTAssertEqual(nearResult.suggestedLockRSSI, -50)

        var far = SignalMeasurement(walkDuration: 0, measureDuration: 5, margin: 3)
        far.start(at: at(0))
        far.record(rssi: -110, at: at(1))
        far.tick(at: at(5))
        guard case .finished(let farResult) = far.phase else { return XCTFail("not finished") }
        XCTAssertEqual(farResult.suggestedLockRSSI, -100)
    }

    func testFailsWithoutReadings() {
        var measurement = SignalMeasurement(walkDuration: 2, measureDuration: 5)
        measurement.start(at: at(0))
        measurement.record(rssi: 127, at: at(3))
        XCTAssertTrue(measurement.tick(at: at(7)))
        guard case .failed = measurement.phase else {
            return XCTFail("expected failed, got \(measurement.phase)")
        }
    }

    func testCancelAndRestart() {
        var measurement = SignalMeasurement(walkDuration: 0, measureDuration: 5, margin: 0)
        measurement.start(at: at(0))
        measurement.record(rssi: -90, at: at(1))
        measurement.cancel()
        XCTAssertEqual(measurement.phase, .idle)
        XCTAssertFalse(measurement.tick(at: at(10)))

        measurement.start(at: at(100))
        measurement.record(rssi: -60, at: at(101))
        measurement.tick(at: at(105))
        guard case .finished(let result) = measurement.phase else { return XCTFail("not finished") }
        XCTAssertEqual(result.sampleCount, 1)
        XCTAssertEqual(result.average, -60)
    }
}
