import XCTest
@testable import Strand

final class TodayRefreshPlanTests: XCTestCase {
    func testSkipsStrapAndHealthWhenUnavailable() {
        XCTAssertEqual(TodayRefreshPlan.steps(strapReady: false, healthAuthorized: false), [.recalculate, .energy])
    }

    func testRunsEverythingInOrderWhenAvailable() {
        XCTAssertEqual(TodayRefreshPlan.steps(strapReady: true, healthAuthorized: true),
                       [.strapRequest, .appleHealth, .recalculate, .energy])
    }

    func testOnlyAuthorizedHealthRuns() {
        XCTAssertEqual(TodayRefreshPlan.steps(strapReady: false, healthAuthorized: true),
                       [.appleHealth, .recalculate, .energy])
    }

    func testDoneMessageAppendsNotes() {
        XCTAssertTrue(TodayRefreshPlan.doneMessage(time: "12:41", notes: []).hasSuffix("12:41"))
        XCTAssertTrue(TodayRefreshPlan.doneMessage(time: "12:41", notes: ["a", "b"]).hasSuffix(" · a, b"))
    }
}
