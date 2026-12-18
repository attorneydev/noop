import XCTest
import StrandAnalytics
import WhoopProtocol
@testable import Strand

/// Pins the live-workout capture path: incremental average/peak/time-in-zone over a long session,
/// snapshot round-trip, and the pure throttle gates for strain scoring and persistence.
final class ActiveWorkoutCaptureTests: XCTestCase {

    private let zoneSet = HRZones.zones(maxHR: 200)

    private func assertMatchesFull(
        _ workout: AppModel.ActiveWorkout,
        expectedPeak: Int,
        zoneSet: HRZoneSet,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let sampleCount = workout.samples.count
        let sum = workout.samples.map(\.bpm).reduce(0, +)
        let expectedAvg = sampleCount > 0
            ? Int((Double(sum) / Double(sampleCount)).rounded()) : 0
        XCTAssertEqual(workout.hrSampleCount, sampleCount, file: file, line: line)
        XCTAssertEqual(workout.hrBpmSum, sum, file: file, line: line)
        XCTAssertEqual(workout.avgHr, expectedAvg, file: file, line: line)
        XCTAssertEqual(workout.peakHr, expectedPeak, file: file, line: line)
        XCTAssertEqual(workout.savedPeak, expectedPeak, file: file, line: line)

        let expected = HRZones.timeInZone(workout.samples, zoneSet: zoneSet)
        let actual = workout.timeInZone
        for i in 0..<5 {
            XCTAssertEqual(actual.seconds[i], expected.seconds[i], accuracy: 1e-9,
                           "zone \(i + 1)", file: file, line: line)
        }
        XCTAssertEqual(actual.belowZone1, expected.belowZone1, accuracy: 1e-9, file: file, line: line)
    }

    func testIncrementalAggregatesMatchFullRecomputeOverFourHoursWithGapsDuplicatesAndPauses() {
        var workout = AppModel.ActiveWorkout(start: Date(timeIntervalSince1970: 10_000))
        let start = 10_000
        let end = start + 4 * 3_600
        let pauseStart = start + 2 * 3_600
        let hugeGapStart = start + 3 * 3_600
        var ts = start
        var expectedPeak = 0
        var nextCheckpoint = start + 3_600
        var accepted = 0
        var didPause = false
        var didHugeGap = false

        while ts < end {
            // A pause contributes a gap with no samples, plus a single pathological gap.
            if !didPause && ts >= pauseStart {
                didPause = true
                ts += 120
                continue
            }
            if !didHugeGap && ts >= hugeGapStart {
                didHugeGap = true
                ts += 600
                continue
            }
            let step: Int
            if accepted < 5 {
                step = [5, 2, 1, 4, 1][accepted]
            } else if ts % 2_401 == 0 {
                step = 4
            } else {
                step = 1
            }
            let bpm = 85 + ((ts - start) * 37) % 110
            let didAccept = workout.recordSample(HRSample(ts: ts, bpm: bpm), zoneSet: zoneSet)
            XCTAssertTrue(didAccept)
            accepted += 1
            expectedPeak = max(expectedPeak, bpm)

            // The same second arriving again is refused, but its higher reading still reaches peak.
            if accepted % 97 == 0 {
                let repeated = workout.recordSample(HRSample(ts: ts, bpm: 260), zoneSet: zoneSet)
                XCTAssertFalse(repeated)
                expectedPeak = max(expectedPeak, 260)
            }

            ts += step
            if ts >= nextCheckpoint {
                assertMatchesFull(workout, expectedPeak: expectedPeak, zoneSet: zoneSet)
                nextCheckpoint += 3_600
            }
        }
        assertMatchesFull(workout, expectedPeak: expectedPeak, zoneSet: zoneSet)
        XCTAssertGreaterThan(workout.samples.count, 12_000)
    }

    func testIncrementalZonesTrackMedianChangesAndZoneSetSwitch() {
        var workout = AppModel.ActiveWorkout(start: Date(timeIntervalSince1970: 1_000))
        let otherZoneSet = HRZones.zones(maxHR: 190)
        var expectedPeak = 0
        var ts = 1_000
        let steps = [5, 2, 1, 4, 1, 300, 2, 1, 1, 3, 1, 1, 1, 1, 1]
        for (i, step) in steps.enumerated() {
            let bpm = 100 + i * 7
            XCTAssertTrue(workout.recordSample(HRSample(ts: ts, bpm: bpm), zoneSet: zoneSet))
            expectedPeak = max(expectedPeak, bpm)
            assertMatchesFull(workout, expectedPeak: expectedPeak, zoneSet: zoneSet)
            ts += step
        }
        // Switching zone definitions rebuilds the buckets against the new set exactly once.
        let bpm = 160
        XCTAssertTrue(workout.recordSample(HRSample(ts: ts, bpm: bpm), zoneSet: otherZoneSet))
        expectedPeak = max(expectedPeak, bpm)
        assertMatchesFull(workout, expectedPeak: expectedPeak, zoneSet: otherZoneSet)
        workout.adoptZoneSet(zoneSet)
        assertMatchesFull(workout, expectedPeak: expectedPeak, zoneSet: zoneSet)
    }

    func testPersistenceRoundTripRestoresSameActiveWorkout() {
        var workout = AppModel.ActiveWorkout(start: Date(timeIntervalSince1970: 1_700_000_000))
        workout.sport = "Tennis"
        var expectedPeak = 0
        for i in 0..<200 {
            let bpm = 100 + (i * 11) % 80
            XCTAssertTrue(workout.recordSample(
                HRSample(ts: 1_700_000_000 + i, bpm: bpm), zoneSet: zoneSet))
            expectedPeak = max(expectedPeak, bpm)
        }
        XCTAssertFalse(workout.recordSample(
            HRSample(ts: 1_700_000_199, bpm: 199), zoneSet: zoneSet))
        expectedPeak = max(expectedPeak, 199)
        workout.liveStrain = 8.4
        workout.pausedAt = Date(timeIntervalSince1970: 1_700_000_500)
        workout.pausedDuration = 45

        let snapshot = ActiveWorkoutPersistence.Snapshot(
            startSec: Int(workout.start.timeIntervalSince1970),
            sport: workout.sport,
            samples: workout.samples,
            avgHr: workout.avgHr,
            peakHr: workout.peakHr,
            liveStrain: workout.liveStrain,
            pausedAtSec: Int(workout.pausedAt!.timeIntervalSince1970),
            pausedDurationSec: Int(workout.pausedDuration))
        let suiteName = "test.activeWorkout.capture.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        ActiveWorkoutPersistence.store(snapshot, into: defaults)
        guard let decoded = ActiveWorkoutPersistence.load(from: defaults) else {
            return XCTFail("snapshot did not decode")
        }
        XCTAssertEqual(decoded, snapshot)

        var restored = AppModel.ActiveWorkout(
            start: Date(timeIntervalSince1970: TimeInterval(decoded.startSec)), sport: decoded.sport)
        restored.samples = decoded.samples
        restored.avgHr = decoded.avgHr
        restored.peakHr = decoded.peakHr
        restored.liveStrain = decoded.liveStrain
        restored.pausedAt = decoded.pausedAtSec.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        restored.pausedDuration = TimeInterval(decoded.pausedDurationSec ?? 0)
        restored.rebuildAggregates(zoneSet: zoneSet, preservingAverage: true)

        XCTAssertEqual(restored.samples, workout.samples)
        XCTAssertEqual(restored.avgHr, workout.avgHr)
        XCTAssertEqual(restored.peakHr, workout.peakHr)
        XCTAssertEqual(restored.savedPeak, workout.savedPeak)
        XCTAssertEqual(restored.liveStrain, workout.liveStrain, accuracy: 1e-9)
        XCTAssertEqual(restored.pausedAt, workout.pausedAt)
        XCTAssertEqual(restored.pausedDuration, workout.pausedDuration)
        XCTAssertEqual(restored.timeInZone, workout.timeInZone)
        assertMatchesFull(restored, expectedPeak: expectedPeak, zoneSet: zoneSet)

        // Continuing after restore stays exact.
        let nextBpm = 150
        XCTAssertTrue(restored.recordSample(
            HRSample(ts: 1_700_000_201, bpm: nextBpm), zoneSet: zoneSet))
        assertMatchesFull(restored, expectedPeak: max(expectedPeak, nextBpm), zoneSet: zoneSet)
    }

    func testPersistThrottleDecisionIsPure() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(ActiveWorkoutCaptureCadence.shouldPersist(
            lastScheduledAt: nil, lastSucceededAt: nil, now: t0))
        XCTAssertTrue(ActiveWorkoutCaptureCadence.shouldPersist(
            lastScheduledAt: nil, lastSucceededAt: nil, now: t0, force: false))
        XCTAssertFalse(ActiveWorkoutCaptureCadence.shouldPersist(
            lastScheduledAt: t0, lastSucceededAt: t0, now: t0.addingTimeInterval(9.999)))
        XCTAssertTrue(ActiveWorkoutCaptureCadence.shouldPersist(
            lastScheduledAt: t0, lastSucceededAt: t0, now: t0.addingTimeInterval(10)))
        XCTAssertTrue(ActiveWorkoutCaptureCadence.shouldPersist(
            lastScheduledAt: t0, lastSucceededAt: t0, now: t0.addingTimeInterval(1), force: true))
        XCTAssertFalse(ActiveWorkoutCaptureCadence.shouldPersist(
            lastScheduledAt: t0.addingTimeInterval(20), lastSucceededAt: t0.addingTimeInterval(20),
            now: t0.addingTimeInterval(5)))
        // A scheduled write that has not succeeded does not count as a successful checkpoint; a
        // recent success still blocks even when the last schedule attempt was longer ago.
        XCTAssertTrue(ActiveWorkoutCaptureCadence.shouldPersist(
            lastScheduledAt: t0, lastSucceededAt: nil, now: t0.addingTimeInterval(10)))
        XCTAssertFalse(ActiveWorkoutCaptureCadence.shouldPersist(
            lastScheduledAt: t0, lastSucceededAt: t0.addingTimeInterval(5),
            now: t0.addingTimeInterval(12)))
    }

    func testStrainRescoreThrottleDecisionIsPure() {
        let t0 = Date(timeIntervalSince1970: 2_000)
        XCTAssertTrue(ActiveWorkoutCaptureCadence.shouldRescoreStrain(lastScoredAt: nil, now: t0))
        XCTAssertFalse(ActiveWorkoutCaptureCadence.shouldRescoreStrain(
            lastScoredAt: t0, now: t0.addingTimeInterval(4.999)))
        XCTAssertTrue(ActiveWorkoutCaptureCadence.shouldRescoreStrain(
            lastScoredAt: t0, now: t0.addingTimeInterval(5)))
    }
}
