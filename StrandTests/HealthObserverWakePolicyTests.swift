import XCTest
@testable import Strand

/// The observer-wake coalescing rule: a wake may stand down only if the last successful sync's reads
/// reached its wake time, covered its day window, and completed inside the coalesce window.
final class HealthObserverWakePolicyTests: XCTestCase {

    private let wake = Date(timeIntervalSince1970: 10_000)
    private let now = Date(timeIntervalSince1970: 10_060)

    private func shouldCoalesce(lastSync: Date?, lastSyncCutoff: Date? = nil,
                                lastSyncDays: Int = 30, windowDays: Int = 1,
                                now: Date? = nil) -> Bool {
        HealthObserverWakePolicy.shouldCoalesce(
            wakeAt: wake, lastSync: lastSync, lastSyncCutoff: lastSyncCutoff,
            lastSyncDays: lastSyncDays, windowDays: windowDays, now: now ?? self.now)
    }

    func testSyncCompletedBeforeWakeCannotCoverIt() {
        let lastSync = wake.addingTimeInterval(-5)
        XCTAssertFalse(shouldCoalesce(lastSync: lastSync, lastSyncCutoff: lastSync))
    }

    func testSyncCompletedAfterWakeWithoutCutoffCoverageCannotCoalesce() {
        let lastSync = wake.addingTimeInterval(5)
        XCTAssertFalse(shouldCoalesce(lastSync: lastSync,
                                      lastSyncCutoff: wake.addingTimeInterval(-5)))
    }

    func testCutoffAtOrAfterWakeCanCoalesceCoveredWindow() {
        let lastSync = wake.addingTimeInterval(5)
        XCTAssertTrue(shouldCoalesce(lastSync: lastSync, lastSyncCutoff: wake))
        XCTAssertTrue(shouldCoalesce(lastSync: lastSync, lastSyncCutoff: wake.addingTimeInterval(1)))
    }

    func testWindowWiderThanLastSyncIsNotCovered() {
        let lastSync = wake.addingTimeInterval(5)
        XCTAssertFalse(shouldCoalesce(lastSync: lastSync, lastSyncCutoff: lastSync,
                                      lastSyncDays: 5, windowDays: 10))
    }

    func testNoLastSyncDoesNotCoalesce() {
        XCTAssertFalse(shouldCoalesce(lastSync: nil, lastSyncCutoff: wake))
    }

    func testNoCutoffDoesNotCoalesce() {
        XCTAssertFalse(shouldCoalesce(lastSync: wake.addingTimeInterval(5), lastSyncCutoff: nil))
    }

    func testExpiredCoalesceWindowDoesNotCoalesce() {
        let lastSync = wake.addingTimeInterval(5)
        let later = lastSync.addingTimeInterval(HealthObserverWakePolicy.coalesceWindow)
        XCTAssertFalse(shouldCoalesce(lastSync: lastSync, lastSyncCutoff: lastSync, now: later))
    }

    func testWallClockMovingBackwardsDoesNotCoalesce() {
        let lastSync = wake.addingTimeInterval(5)
        let earlier = lastSync.addingTimeInterval(-1)
        XCTAssertFalse(shouldCoalesce(lastSync: lastSync, lastSyncCutoff: lastSync, now: earlier))
    }

    func testChangedFieldNamesAreOnlyTheChangedOnes() {
        let old = TodayValues.Snapshot(steps: 100, calories: 200, netKcal: -50, hrv: 40,
                                       restingHr: 52, respiratory: 14, charge: 70, effort: 30, rest: 80)
        var new = old
        new.netKcal = -10
        new.effort = 35
        XCTAssertEqual(TodayValues.changedFieldNames(from: old, to: new), ["net", "effort"])
        XCTAssertTrue(TodayValues.changedFieldNames(from: old, to: old).isEmpty)
    }
}
