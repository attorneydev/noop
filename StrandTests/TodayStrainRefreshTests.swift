import XCTest
import StrandAnalytics
import WhoopProtocol
@testable import Strand

/// Pure decisions behind the light today-only Effort refresh: cycle window, failure/nil gating,
/// generation check and off-main merge order.
final class TodayStrainRefreshTests: XCTestCase {

    // MARK: - Cycle window

    func testMidnightModeScoresTheCalendarDay() {
        let now = 1_800_000_000
        let cal = DayCycleResolver.calendarWindow(now: now, offsetSec: 0)
        let range = DayCycleIntelligenceIntegration.todayStrainWindow(
            mode: .midnight, today: cal.displayDay, now: now, offsetSec: 0,
            onsetByDay: ["2000-01-01": now - 3_600])
        XCTAssertEqual(range, cal.startInclusive...(cal.startInclusive + 86_400 - 1))
    }

    func testSleepOnsetModeUsesTodaysPersistedOnset() {
        let now = 1_800_000_000
        let cal = DayCycleResolver.calendarWindow(now: now, offsetSec: 0)
        let onset = now - 7_200
        let range = DayCycleIntelligenceIntegration.todayStrainWindow(
            mode: .sleepOnset, today: cal.displayDay, now: now, offsetSec: 0,
            onsetByDay: [cal.displayDay: onset])
        XCTAssertEqual(range, onset...(now - 1))
    }

    func testSleepOnsetModeDoesNothingWhilePreviousCycleIsStillOpen() {
        let now = 1_800_000_000
        let cal = DayCycleResolver.calendarWindow(now: now, offsetSec: 0)
        let range = DayCycleIntelligenceIntegration.todayStrainWindow(
            mode: .sleepOnset, today: cal.displayDay, now: now, offsetSec: 0,
            onsetByDay: ["2000-01-01": now - 90_000])
        XCTAssertNil(range)
    }

    func testSleepOnsetModeColdStartKeepsCalendarDayLikeFullPass() {
        let now = 1_800_000_000
        let cal = DayCycleResolver.calendarWindow(now: now, offsetSec: 0)
        let range = DayCycleIntelligenceIntegration.todayStrainWindow(
            mode: .sleepOnset, today: cal.displayDay, now: now, offsetSec: 0, onsetByDay: [:])
        XCTAssertEqual(range, cal.startInclusive...(cal.startInclusive + 86_400 - 1))
    }

    // MARK: - Failure / nil-overwrite gate

    func testReadFailureOrNoSamplesNeverWrites() {
        XCTAssertFalse(IntelligenceEngine.shouldWriteRefreshedStrain(
            computed: 55, stored: 40, sampleCount: 1_000, readFailed: true, generationCurrent: true))
        XCTAssertFalse(IntelligenceEngine.shouldWriteRefreshedStrain(
            computed: 55, stored: 40, sampleCount: 0, readFailed: false, generationCurrent: true))
    }

    func testNilNeverOverwritesStoredScore() {
        XCTAssertFalse(IntelligenceEngine.shouldWriteRefreshedStrain(
            computed: nil, stored: 42, sampleCount: 1_000, readFailed: false, generationCurrent: true))
        XCTAssertFalse(IntelligenceEngine.shouldWriteRefreshedStrain(
            computed: nil, stored: nil, sampleCount: 1_000, readFailed: false, generationCurrent: true))
    }

    func testUnchangedScoreIsNotWritten() {
        XCTAssertFalse(IntelligenceEngine.shouldWriteRefreshedStrain(
            computed: 42, stored: 42, sampleCount: 1_000, readFailed: false, generationCurrent: true))
    }

    func testChangedValidScoreIsWrittenOnlyWhileGenerationIsCurrent() {
        XCTAssertTrue(IntelligenceEngine.shouldWriteRefreshedStrain(
            computed: 50, stored: 40, sampleCount: 1_000, readFailed: false, generationCurrent: true))
        XCTAssertTrue(IntelligenceEngine.shouldWriteRefreshedStrain(
            computed: 50, stored: nil, sampleCount: 1_000, readFailed: false, generationCurrent: true))
        XCTAssertFalse(IntelligenceEngine.shouldWriteRefreshedStrain(
            computed: 50, stored: 40, sampleCount: 1_000, readFailed: false, generationCurrent: false))
    }

    // MARK: - Generation check

    func testGenerationIsCurrentOnlyWhenEverythingIsUnchanged() {
        XCTAssertTrue(IntelligenceEngine.refreshGenerationIsCurrent(
            capturedRefreshSeq: 3, currentRefreshSeq: 3,
            capturedFingerprint: "v5|h10:20", currentFingerprint: "v5|h10:20",
            computing: false, backfilling: false))
        XCTAssertFalse(IntelligenceEngine.refreshGenerationIsCurrent(
            capturedRefreshSeq: 3, currentRefreshSeq: 4,
            capturedFingerprint: "v5|h10:20", currentFingerprint: "v5|h10:20",
            computing: false, backfilling: false))
        XCTAssertFalse(IntelligenceEngine.refreshGenerationIsCurrent(
            capturedRefreshSeq: 3, currentRefreshSeq: 3,
            capturedFingerprint: "v5|h10:20", currentFingerprint: "v5|h10:21",
            computing: false, backfilling: false))
        XCTAssertFalse(IntelligenceEngine.refreshGenerationIsCurrent(
            capturedRefreshSeq: 3, currentRefreshSeq: 3,
            capturedFingerprint: "v5|h10:20", currentFingerprint: "v5|h10:20",
            computing: true, backfilling: false))
        XCTAssertFalse(IntelligenceEngine.refreshGenerationIsCurrent(
            capturedRefreshSeq: 3, currentRefreshSeq: 3,
            capturedFingerprint: "v5|h10:20", currentFingerprint: "v5|h10:20",
            computing: false, backfilling: true))
    }

    // MARK: - Off-main HR merge

    func testMergeDedupesEarlierOwnerWinsAndSorts() {
        let first = [HRSample(ts: 300, bpm: 100), HRSample(ts: 100, bpm: 80)]
        let second = [HRSample(ts: 100, bpm: 160), HRSample(ts: 200, bpm: 90)]
        let merged = IntelligenceEngine.mergeHRByTimestamp(ownerLists: [first, second])
        XCTAssertEqual(merged.map(\.ts), [100, 200, 300])
        XCTAssertEqual(merged.map(\.bpm), [80, 90, 100])
    }
}
