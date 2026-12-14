import XCTest
@testable import Strand

/// Pins the one-definition-per-median rule for the VO₂max RHR input (Netto).
@MainActor
final class IntelligenceUthRHRMedianTests: XCTestCase {
    private typealias IE = IntelligenceEngine

    func testSleepMeanWinsAndIsNeverMixedWithFloor() {
        // Floor values (50s) must not leak into the sleep-mean median (60s).
        XCTAssertEqual(IE.uthRHRMedian(sleepMean: [60, 62, 64, 66], floor: [50, 50, 50, 50, 50]), 63)
    }

    func testFallsBackToFloorUnderFourSleepMeanNights() {
        XCTAssertEqual(IE.uthRHRMedian(sleepMean: [60, 62, 64], floor: [50, 52, 54, 56]), 53)
    }

    func testImplausibleValuesAreDroppedBeforeCounting() {
        XCTAssertNil(IE.uthRHRMedian(sleepMean: [60, 62, 64, 20], floor: [50, 52, 54, 120]))
    }
}
