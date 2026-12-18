import XCTest
@testable import Strand

/// The observer-wake coalescing rule: only a sync that finished AFTER the wake arrived may stand the wake down.
final class HealthObserverWakePolicyTests: XCTestCase {

    private let wake = Date(timeIntervalSince1970: 10_000)
    private let now = Date(timeIntervalSince1970: 10_060)

    func testSyncCompletedBeforeWakeCannotCoverIt() {
        let lastSync = wake.addingTimeInterval(-5)
        XCTAssertFalse(HealthObserverWakePolicy.shouldCoalesce(
            wakeAt: wake, lastSync: lastSync, lastSyncDays: 30, windowDays: 1, now: now))
    }

    func testSyncCompletedAfterWakeCanCoalesceCoveredWindow() {
        let lastSync = wake.addingTimeInterval(5)
        XCTAssertTrue(HealthObserverWakePolicy.shouldCoalesce(
            wakeAt: wake, lastSync: lastSync, lastSyncDays: 30, windowDays: 1, now: now))
    }

    func testWindowWiderThanLastSyncIsNotCovered() {
        let lastSync = wake.addingTimeInterval(5)
        XCTAssertFalse(HealthObserverWakePolicy.shouldCoalesce(
            wakeAt: wake, lastSync: lastSync, lastSyncDays: 5, windowDays: 10, now: now))
    }

    func testNoLastSyncDoesNotCoalesce() {
        XCTAssertFalse(HealthObserverWakePolicy.shouldCoalesce(
            wakeAt: wake, lastSync: nil, lastSyncDays: 30, windowDays: 1, now: now))
    }

    func testExpiredCoalesceWindowDoesNotCoalesce() {
        let lastSync = wake.addingTimeInterval(5)
        let later = lastSync.addingTimeInterval(HealthObserverWakePolicy.coalesceWindow)
        XCTAssertFalse(HealthObserverWakePolicy.shouldCoalesce(
            wakeAt: wake, lastSync: lastSync, lastSyncDays: 30, windowDays: 1, now: later))
    }

    func testWallClockMovingBackwardsDoesNotCoalesce() {
        let lastSync = wake.addingTimeInterval(5)
        let earlier = lastSync.addingTimeInterval(-1)
        XCTAssertFalse(HealthObserverWakePolicy.shouldCoalesce(
            wakeAt: wake, lastSync: lastSync, lastSyncDays: 30, windowDays: 1, now: earlier))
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
