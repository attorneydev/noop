import XCTest
import WhoopProtocol
@testable import WhoopStore

final class RawStreamDeltaTests: XCTestCase {

    func testColdSnapshotTriggersFullInvalidation() async throws {
        let store = try await WhoopStore.inMemory()
        let delta = try await store.rawStreamDelta(since: nil)
        XCTAssertTrue(delta.fullInvalidation)
        XCTAssertTrue(delta.overlapsAll(from: 1000, to: 2000))
        XCTAssertTrue(delta.overlapsHr(from: 1000, to: 2000))
        XCTAssertTrue(delta.overlapsGravity(from: 1000, to: 2000))
        XCTAssertTrue(delta.overlapsStep(from: 1000, to: 2000))
    }

    func testAppendOnlyDeltaPinpointsTouchedWindowsWithoutInvalidatingOldDays() async throws {
        let store = try await WhoopStore.inMemory()
        let day1 = 1_780_000_000
        let day2 = day1 + 86_400
        _ = try await store.insert(Streams(
            hr: [HRSample(ts: day1 + 100, bpm: 60)],
            gravity: [GravitySample(ts: day1 + 100, x: 0, y: 0, z: 1)],
            steps: [StepSample(ts: day1 + 100, counter: 10)]
        ), deviceId: "my-whoop")

        let base = try await store.rawStreamDelta(since: nil).snapshot

        // Append only on day2 (HR + steps, no gravity).
        _ = try await store.insert(Streams(
            hr: [HRSample(ts: day2 + 200, bpm: 72), HRSample(ts: day2 + 250, bpm: 74)],
            steps: [StepSample(ts: day2 + 200, counter: 25)]
        ), deviceId: "my-whoop")

        let delta = try await store.rawStreamDelta(since: base)
        XCTAssertFalse(delta.fullInvalidation)
        // Old day1 window is untouched across every stream.
        XCTAssertFalse(delta.overlapsAll(from: day1, to: day1 + 86_000))
        XCTAssertFalse(delta.overlapsHr(from: day1, to: day1 + 86_000))
        XCTAssertFalse(delta.overlapsStep(from: day1, to: day1 + 86_000))
        XCTAssertFalse(delta.overlapsGravity(from: day1, to: day1 + 86_000))
        // New day2 window is flagged for HR and steps, still untouched for gravity.
        XCTAssertTrue(delta.overlapsAll(from: day2, to: day2 + 86_000))
        XCTAssertTrue(delta.overlapsHr(from: day2, to: day2 + 86_000))
        XCTAssertTrue(delta.overlapsStep(from: day2, to: day2 + 86_000))
        XCTAssertFalse(delta.overlapsGravity(from: day2, to: day2 + 86_000))
    }

    func testInPlaceRrPromotionScopesTouchedWindowWhileDeleteTriggersFullInvalidation() async throws {
        let store = try await WhoopStore.inMemory()
        let oldDay = 1_780_000_000
        let ts = oldDay + 200_000
        _ = try await store.insert(Streams(
            hr: [HRSample(ts: oldDay, bpm: 55), HRSample(ts: ts, bpm: 60)],
            rr: [RRInterval(ts: ts, rrMs: 900, srcChannel: nil)]
        ), deviceId: "my-whoop")
        let snap1 = try await store.rawStreamDelta(since: nil).snapshot

        // Promote existing RR row in place (same PK, higher-precedence srcChannel).
        _ = try await store.insert(Streams(
            rr: [RRInterval(ts: ts, rrMs: 900, srcChannel: .whoop5Historical)]
        ), deviceId: "my-whoop")
        let deltaAfterPromote = try await store.rawStreamDelta(since: snap1)
        XCTAssertFalse(deltaAfterPromote.fullInvalidation)
        XCTAssertTrue(deltaAfterPromote.overlapsAll(from: ts - 10, to: ts + 10))
        XCTAssertFalse(deltaAfterPromote.overlapsAll(from: oldDay - 10, to: oldDay + 10))
        XCTAssertFalse(deltaAfterPromote.overlapsHr(from: ts - 10, to: ts + 10))
        XCTAssertFalse(deltaAfterPromote.overlapsGravity(from: ts - 10, to: ts + 10))
        XCTAssertFalse(deltaAfterPromote.overlapsStep(from: ts - 10, to: ts + 10))

        let snap2 = deltaAfterPromote.snapshot
        try await store.deleteAllData(deviceId: "my-whoop")
        let deltaAfterDelete = try await store.rawStreamDelta(since: snap2)
        XCTAssertTrue(deltaAfterDelete.fullInvalidation)
    }

    func testBatchGravityFingerprintsMatchSingleQueries() async throws {
        let store = try await WhoopStore.inMemory()
        let base = 1_780_200_000
        _ = try await store.insert(Streams(gravity: [
            GravitySample(ts: base + 10, x: 0, y: 0, z: 1),
            GravitySample(ts: base + 20, x: 0, y: 0, z: 1),
            GravitySample(ts: base + 90_000, x: 0, y: 0, z: 1),
        ]), deviceId: "my-whoop")

        let ranges = [(from: base, to: base + 1_000), (from: base + 10_000, to: base + 20_000), (from: base + 80_000, to: base + 100_000)]
        let batch = try await store.gravityFingerprints(deviceId: "my-whoop", ranges: ranges)
        XCTAssertEqual(batch.count, 3)
        XCTAssertEqual(batch[0].count, 2)
        XCTAssertEqual(batch[0].maxTs, base + 20)
        XCTAssertEqual(batch[1].count, 0)
        XCTAssertEqual(batch[1].maxTs, 0)
        XCTAssertEqual(batch[2].count, 1)
        XCTAssertEqual(batch[2].maxTs, base + 90_000)
    }
}
