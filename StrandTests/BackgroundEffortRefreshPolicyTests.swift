import XCTest
@testable import Strand

/// The light today-only background Effort refresh gate.
final class BackgroundEffortRefreshPolicyTests: XCTestCase {

    private func should(_ isBackground: Bool = true, connected: Bool = true, streaming: Bool = true,
                        strapSyncing: Bool = false, rescoreRunning: Bool = false,
                        lastRefreshAt: Date? = nil, now: Date = Date(timeIntervalSince1970: 10_000)) -> Bool {
        BackgroundEffortRefreshPolicy.shouldRefresh(
            isBackground: isBackground, connected: connected, streaming: streaming,
            strapSyncing: strapSyncing, rescoreRunning: rescoreRunning,
            lastRefreshAt: lastRefreshAt, now: now)
    }

    func testRunsInBackgroundWithStreamingStrap() {
        XCTAssertTrue(should())
    }

    func testSkipsInForeground() {
        XCTAssertFalse(should(isBackground: false))
    }

    func testSkipsWithoutConnectedOrStreamingStrap() {
        XCTAssertFalse(should(connected: false))
        XCTAssertFalse(should(streaming: false))
    }

    func testSkipsDuringStrapOffload() {
        XCTAssertFalse(should(strapSyncing: true))
    }

    func testSkipsDuringFullRescore() {
        XCTAssertFalse(should(rescoreRunning: true))
    }

    func testAtMostOncePerFiveMinutes() {
        let now = Date(timeIntervalSince1970: 10_000)
        XCTAssertFalse(should(lastRefreshAt: now.addingTimeInterval(-299), now: now))
        XCTAssertTrue(should(lastRefreshAt: now.addingTimeInterval(-300), now: now))
        XCTAssertTrue(should(lastRefreshAt: now.addingTimeInterval(-301), now: now))
    }

    func testWallClockMovingBackwardsDoesNotFreezeRefresh() {
        let now = Date(timeIntervalSince1970: 10_000)
        XCTAssertTrue(should(lastRefreshAt: now.addingTimeInterval(60), now: now))
    }
}
