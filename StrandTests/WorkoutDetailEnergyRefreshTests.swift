import XCTest
import WhoopStore
@testable import Strand

/// Pins the saved-workout detail page's open-time refresh: opening a row may only update `energyKcal`
/// (when it drifted by >= 1 kcal), never the saved active duration, HR, Effort, distance or metadata.
final class WorkoutDetailEnergyRefreshTests: XCTestCase {

    private func row(source: String = "manual", sport: String = "Running") -> WorkoutRow {
        // Active duration (2400 s) intentionally differs from the wall-clock span (3600 s).
        WorkoutRow(startTs: 1_000, endTs: 4_600, sport: sport, source: source,
                   durationS: 2_400, energyKcal: 200, avgHr: 148, maxHr: 172,
                   strain: 12.4, distanceM: 10_321.5, zonesJSON: #"{"z1":10}"#,
                   notes: "easy", steps: 1_234)
    }

    func testOpenRefreshUpdatesOnlyEnergyKcal() {
        let old = row()
        let new = WorkoutDetailView.energyOnlyRefresh(row: old, activeKcal: 512, isSauna: false,
                                                      tooOldToRetime: false)
        XCTAssertNotNil(new)
        XCTAssertEqual(new?.energyKcal, 512)
        XCTAssertEqual(new?.durationS, 2_400)
        XCTAssertEqual(new?.avgHr, 148)
        XCTAssertEqual(new?.maxHr, 172)
        XCTAssertEqual(new?.strain, 12.4)
        XCTAssertEqual(new?.distanceM, 10_321.5)
        XCTAssertEqual(new?.zonesJSON, #"{"z1":10}"#)
        XCTAssertEqual(new?.notes, "easy")
        XCTAssertEqual(new?.steps, 1_234)
        XCTAssertEqual(new?.startTs, old.startTs)
        XCTAssertEqual(new?.endTs, old.endTs)
        XCTAssertEqual(new?.sport, old.sport)
        XCTAssertEqual(new?.source, old.source)
    }

    func testNoRefreshWithinOneKcalDrift() {
        let old = row()
        XCTAssertNil(WorkoutDetailView.energyOnlyRefresh(row: old, activeKcal: 200.6, isSauna: false,
                                                         tooOldToRetime: false))
        XCTAssertNil(WorkoutDetailView.energyOnlyRefresh(row: old, activeKcal: 0, isSauna: false,
                                                         tooOldToRetime: false))
    }

    func testImportedRowsStayReadOnly() {
        for source in ["whoop", "apple_health", "activity-file"] {
            XCTAssertNil(WorkoutDetailView.energyOnlyRefresh(row: row(source: source), activeKcal: 512,
                                                             isSauna: false, tooOldToRetime: false),
                         source)
        }
    }

    func testSaunaAndOldRowsStayUntouched() {
        let sauna = row(sport: "Sauna")
        XCTAssertNil(WorkoutDetailView.energyOnlyRefresh(row: sauna, activeKcal: 512,
                                                         isSauna: true, tooOldToRetime: false))
        XCTAssertNil(WorkoutDetailView.energyOnlyRefresh(row: row(), activeKcal: 512,
                                                         isSauna: false, tooOldToRetime: true))
    }

    func testLiftingRowsStillGetEnergyOnlyRefresh() {
        let old = row(source: "lifting", sport: "Strength Training")
        let new = WorkoutDetailView.energyOnlyRefresh(row: old, activeKcal: 321, isSauna: false,
                                                      tooOldToRetime: false)
        XCTAssertEqual(new?.energyKcal, 321)
        XCTAssertEqual(new?.durationS, 2_400)
        XCTAssertEqual(new?.strain, 12.4)
    }
}
