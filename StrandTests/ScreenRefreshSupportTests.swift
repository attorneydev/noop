import XCTest
@testable import Strand

final class ScreenRefreshSupportTests: XCTestCase {

    func testDataGenerationTakesTheLargerPublishedOrSettledValue() {
        XCTAssertEqual(screenDataGeneration(repositoryGeneration: 0, settledGeneration: 0), 0)
        XCTAssertEqual(screenDataGeneration(repositoryGeneration: 4, settledGeneration: 3), 4)
        XCTAssertEqual(screenDataGeneration(repositoryGeneration: 3, settledGeneration: 4), 4)
        XCTAssertEqual(screenDataGeneration(repositoryGeneration: 9), 9)
    }

    func testLoadAttemptAcceptsOnlyTheSameUncancelledKey() {
        let attempt = ScreenLoadAttempt(EnergyLoadKey(generation: 7, day: "2026-12-18", from: "2026-11-01"))
        let same = EnergyLoadKey(generation: 7, day: "2026-12-18", from: "2026-11-01")
        let newer = EnergyLoadKey(generation: 8, day: "2026-12-18", from: "2026-11-01")
        let moved = EnergyLoadKey(generation: 7, day: "2026-12-18", from: "2026-10-01")

        XCTAssertTrue(attempt.accepts(same))
        XCTAssertFalse(attempt.accepts(newer))
        XCTAssertFalse(attempt.accepts(moved))
        XCTAssertFalse(attempt.accepts(same, cancelled: true))
    }

    func testTodayLoadKeyIncludesGenerationAndDaySelection() {
        let base = TodayLoadKey(generation: 3, offset: 0, dayCycleMode: "sleepOnset")
        XCTAssertEqual(base, TodayLoadKey(generation: 3, offset: 0, dayCycleMode: "sleepOnset"))
        XCTAssertNotEqual(base, TodayLoadKey(generation: 4, offset: 0, dayCycleMode: "sleepOnset"))
        XCTAssertNotEqual(base, TodayLoadKey(generation: 3, offset: 1, dayCycleMode: "sleepOnset"))
        XCTAssertNotEqual(base, TodayLoadKey(generation: 3, offset: 0, dayCycleMode: "midnight"))
    }

    func testScreenTaskKeysIncludeGeneration() {
        XCTAssertNotEqual(SleepRefreshTaskKey(generation: 1), SleepRefreshTaskKey(generation: 2))
        XCTAssertEqual(SleepRefreshTaskKey(generation: 5), SleepRefreshTaskKey(generation: 5))

        XCTAssertNotEqual(TrendsRestSeriesTaskKey(generation: 1), TrendsRestSeriesTaskKey(generation: 2))
        XCTAssertEqual(TrendsRestSeriesTaskKey(generation: 5), TrendsRestSeriesTaskKey(generation: 5))

        let base = WorkoutsLoadKey(generation: 2, windowDays: 400, seedSelection: true)
        XCTAssertEqual(base, WorkoutsLoadKey(generation: 2, windowDays: 400, seedSelection: true))
        XCTAssertNotEqual(base, WorkoutsLoadKey(generation: 3, windowDays: 400, seedSelection: true))
        XCTAssertNotEqual(base, WorkoutsLoadKey(generation: 2, windowDays: nil, seedSelection: true))
        XCTAssertNotEqual(base, WorkoutsLoadKey(generation: 2, windowDays: 400, seedSelection: false))

        let energy = EnergyLoadKey(generation: 2, day: "2026-12-18", from: "2026-11-01")
        XCTAssertEqual(energy, EnergyLoadKey(generation: 2, day: "2026-12-18", from: "2026-11-01"))
        XCTAssertNotEqual(energy, EnergyLoadKey(generation: 3, day: "2026-12-18", from: "2026-11-01"))
    }

    func testSleepCalculationUsesCoordinatorPhaseInsteadOfAFixedWait() {
        XCTAssertFalse(sleepIsCalculating(intelligenceComputing: false, coordinatorPhase: nil))
        XCTAssertFalse(sleepIsCalculating(intelligenceComputing: false, coordinatorPhase: .idle))
        XCTAssertFalse(sleepIsCalculating(intelligenceComputing: false, coordinatorPhase: .syncingStrap))
        XCTAssertTrue(sleepIsCalculating(intelligenceComputing: false, coordinatorPhase: .calculating))
        XCTAssertTrue(sleepIsCalculating(intelligenceComputing: false, coordinatorPhase: .updatingDashboard))
        XCTAssertTrue(sleepIsCalculating(intelligenceComputing: true, coordinatorPhase: .idle))
    }
}
