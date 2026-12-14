import XCTest
@testable import Strand

/// The strap-sync Live Activity's words and phase (`SyncActivityCopy`). `exitBackfilling` raises
/// `lastSyncError` only when the idle watchdog ended the offload, so its presence is the one honest
/// "interrupted" signal; anything else completed. A zero backlog is dropped, as `SyncChipState` drops it.
final class SyncLiveActivityStateTests: XCTestCase {

    func testCompletedWithChunksReadsSyncedWithCount() {
        let line = SyncActivityCopy.final(lastSyncError: nil, chunks: 12)
        XCTAssertEqual(line.phase, .done)
        XCTAssertEqual(line.chunks, 12)
        XCTAssertTrue(line.status.hasPrefix("Up to date"))
        XCTAssertEqual(line.detail?.contains("12"), true)
    }

    func testCompletedWithNothingPulledClaimsNoCount() {
        let line = SyncActivityCopy.final(lastSyncError: nil, chunks: 0)
        XCTAssertEqual(line.phase, .done)
        XCTAssertNil(line.detail)
    }

    func testCatchUpNamesTheNewestStoredSampleAndHoursBehind() {
        let now = Date()
        let up = SyncActivityCopy.catchUp(dataUpTo: now.addingTimeInterval(-5 * 3600), now: now)
        XCTAssertEqual(up?.status.hasPrefix("Catching up"), true)
        XCTAssertEqual(up?.behind?.contains("5"), true)
        XCTAssertNil(SyncActivityCopy.catchUp(dataUpTo: now.addingTimeInterval(-600), now: now)?.behind)
    }

    func testCatchUpWithoutDataClaimsNothingAndSyncingFallsBackToChunks() {
        let now = Date()
        XCTAssertNil(SyncActivityCopy.catchUp(dataUpTo: nil, now: now))
        XCTAssertNil(SyncActivityCopy.catchUp(dataUpTo: now.addingTimeInterval(3600), now: now))
        XCTAssertTrue(SyncActivityCopy.syncing(chunks: 4, pagesBehind: nil, dataUpTo: nil, now: now).status.contains("4"))
    }

    func testWatchdogErrorReadsInterruptedAndKeepsTheCount() {
        let line = SyncActivityCopy.final(lastSyncError: "Sync interrupted", chunks: 3)
        XCTAssertEqual(line.phase, .interrupted)
        XCTAssertEqual(line.chunks, 3)
        XCTAssertNotNil(line.detail)
    }

    func testSyncingWithNoChunksYetClaimsNoCount() {
        let line = SyncActivityCopy.syncing(chunks: 0, pagesBehind: nil)
        XCTAssertEqual(line.phase, .syncing)
        XCTAssertFalse(line.status.contains("0"))
        XCTAssertNil(line.detail)
    }

    func testSyncingCarriesTheBacklogButDropsZero() {
        XCTAssertNotNil(SyncActivityCopy.syncing(chunks: 3, pagesBehind: 120).detail)
        XCTAssertNil(SyncActivityCopy.syncing(chunks: 3, pagesBehind: 0).detail)
    }
}
