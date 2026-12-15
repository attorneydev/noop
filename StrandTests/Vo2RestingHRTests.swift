import XCTest
@testable import Strand

/// `IntelligenceEngine.vo2RestingHR`: one RHR definition per median, never a mix.
final class Vo2RestingHRTests: XCTestCase {
    func testSleepMeanWinsWithoutFloorLeaking() {
        let r = IntelligenceEngine.vo2RestingHR(sleepMean: [60, 62, 64, 66], floor: [50, 50, 50, 50, 50, 50])
        XCTAssertEqual(r, 63)
    }

    func testFallsBackToFloorUnderFourSleepMeanNights() {
        let r = IntelligenceEngine.vo2RestingHR(sleepMean: [60, 62, 64], floor: [52, 54, 56, 58])
        XCTAssertEqual(r, 55)
    }

    func testImplausibleValuesDroppedBeforeCounting() {
        // Only 3 plausible sleep-mean nights (20 and 120 are dropped) -> floor is used.
        XCTAssertEqual(IntelligenceEngine.vo2RestingHR(sleepMean: [20, 60, 62, 64, 120], floor: [52, 54, 56, 58]), 55)
        // Floor with fewer than 4 plausible nights and no sleep-mean -> nil.
        XCTAssertNil(IntelligenceEngine.vo2RestingHR(sleepMean: [], floor: [20, 52, 54, 56]))
    }
}
