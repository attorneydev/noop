import XCTest
@testable import Strand

/// Pins the shared save gate used by both End and the pre-End blocker.
final class WorkoutSaveOutcomeTests: XCTestCase {

    func testFiftyNineSecondsIsTooShort() {
        XCTAssertEqual(AppModel.saveBlocker(elapsedSeconds: 59, sampleCount: 2, hasRoute: false),
                       .some(.tooShort))
    }

    func testSixtySecondsWithTwoSamplesIsSaveable() {
        XCTAssertNil(AppModel.saveBlocker(elapsedSeconds: 60, sampleCount: 2, hasRoute: false))
    }

    func testGPSOnlyRouteIsSaveable() {
        XCTAssertNil(AppModel.saveBlocker(elapsedSeconds: 60, sampleCount: 0, hasRoute: true))
    }

    func testNoSamplesAndNoRouteIsNoData() {
        XCTAssertEqual(AppModel.saveBlocker(elapsedSeconds: 120, sampleCount: 0, hasRoute: false),
                       .some(.noData))
    }
}
