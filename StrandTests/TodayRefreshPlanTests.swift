import XCTest
@testable import Strand

@MainActor
final class TodayRefreshPlanTests: XCTestCase {
    private func outcome(strap: StrapSyncOutcome? = .nothingNew,
                         health: HealthSyncOutcome = .notAuthorized,
                         scoring: ScoringOutcome = .unchanged) -> RefreshOutcome {
        RefreshOutcome(reason: .pull, strap: strap, health: health, scoring: scoring,
                       repositoryGeneration: 3)
    }

    func testPhaseMessagesMatchCoordinatorPhases() {
        XCTAssertNil(TodayRefreshPlan.phaseMessage(for: .idle))
        XCTAssertEqual(TodayRefreshPlan.phaseMessage(for: .syncingStrap), String(localized: "Syncing strap…"))
        XCTAssertEqual(TodayRefreshPlan.phaseMessage(for: .readingHealth), String(localized: "Reading Health…"))
        XCTAssertEqual(TodayRefreshPlan.phaseMessage(for: .calculating), String(localized: "Calculating…"))
        XCTAssertEqual(TodayRefreshPlan.phaseMessage(for: .updatingDashboard), String(localized: "Updating…"))
    }

    func testStatusTextFollowsPhaseAndHonestOutcome() {
        let connected = outcome()
        XCTAssertEqual(TodayRefreshPlan.statusText(phase: .syncingStrap, lastOutcome: connected),
                       String(localized: "Syncing strap…"))
        XCTAssertEqual(TodayRefreshPlan.statusText(phase: .readingHealth, lastOutcome: connected),
                       String(localized: "Reading Health…"))
        XCTAssertEqual(TodayRefreshPlan.statusText(phase: .calculating, lastOutcome: connected),
                       String(localized: "Calculating…"))
        XCTAssertEqual(TodayRefreshPlan.statusText(phase: .updatingDashboard, lastOutcome: connected),
                       String(localized: "Updating…"))
        XCTAssertEqual(TodayRefreshPlan.statusText(phase: .idle, lastOutcome: connected),
                       String(localized: "Up to date"))
        XCTAssertEqual(TodayRefreshPlan.statusText(phase: .idle,
                                                   lastOutcome: outcome(strap: .notConnected)),
                       String(localized: "Strap not connected"))
        XCTAssertEqual(TodayRefreshPlan.statusText(phase: .idle,
                                                   lastOutcome: outcome(scoring: .deferred)),
                       String(localized: "Calculating continues in the background"))
        XCTAssertNil(TodayRefreshPlan.statusText(phase: .idle, lastOutcome: nil))
        XCTAssertNil(TodayRefreshPlan.statusText(phase: .idle, lastOutcome: connected, showsOutcome: false))
    }

    func testBackfillShowsWhenIdleButYieldsToActivePhase() {
        let connected = outcome()
        XCTAssertEqual(TodayRefreshPlan.statusText(phase: .idle, lastOutcome: connected,
                                                   strapBackfilling: true, backfillText: "Backfill"),
                       "Backfill")
        XCTAssertEqual(TodayRefreshPlan.statusText(phase: .syncingStrap, lastOutcome: connected,
                                                   strapBackfilling: true, backfillText: "Backfill"),
                       String(localized: "Syncing strap…"))
    }

    func testOutcomePrecedenceAndSuccessFlag() {
        let both = outcome(strap: .notConnected, scoring: .deferred)
        XCTAssertEqual(TodayRefreshPlan.outcomeMessage(for: both),
                       String(localized: "Calculating continues in the background"))
        XCTAssertFalse(TodayRefreshPlan.isUpToDate(both))
        XCTAssertFalse(TodayRefreshPlan.isUpToDate(outcome(strap: .notConnected)))
        XCTAssertTrue(TodayRefreshPlan.isUpToDate(outcome()))
    }

    func testStaleResultGuardRequiresKeyAndGenerationMatch() {
        XCTAssertTrue(TodayRefreshPlan.isCurrent(capturedKey: "a", currentKey: "a",
                                                 capturedGeneration: 4, currentGeneration: 4))
        XCTAssertFalse(TodayRefreshPlan.isCurrent(capturedKey: "a", currentKey: "b",
                                                  capturedGeneration: 4, currentGeneration: 4))
        XCTAssertFalse(TodayRefreshPlan.isCurrent(capturedKey: "a", currentKey: "a",
                                                  capturedGeneration: 4, currentGeneration: 5))
    }

    func testReadWindowBounds() {
        XCTAssertEqual(TodayRefreshPlan.dayWindowLookbackDays(selectedDayOffset: 0), 3)
        XCTAssertEqual(TodayRefreshPlan.dayWindowLookbackDays(selectedDayOffset: 5), 8)
        XCTAssertEqual(TodayRefreshPlan.seriesLookbackDays(selectedDayOffset: 0), 32)
        XCTAssertEqual(TodayRefreshPlan.seriesLookbackDays(selectedDayOffset: 5), 37)
        XCTAssertEqual(TodayRefreshPlan.hrSampleLimit(from: 100, to: 100), 1)
        XCTAssertEqual(TodayRefreshPlan.hrSampleLimit(from: 0, to: 86_400), 86_401)
        XCTAssertEqual(TodayRefreshPlan.hrSampleLimit(from: 0, to: 400_000), 200_000)
    }
}
