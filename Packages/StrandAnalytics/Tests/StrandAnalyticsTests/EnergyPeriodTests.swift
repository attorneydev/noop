import XCTest
@testable import StrandAnalytics

final class EnergyPeriodTests: XCTestCase {
    private func week(_ d: String) -> EnergyPeriod { EnergyPeriod(containing: d, kind: .week)! }
    private func month(_ d: String) -> EnergyPeriod { EnergyPeriod(containing: d, kind: .month)! }

    func testWeekStartsMondayEndsSunday() {
        // 2026-12-14 is a Monday, 2026-12-13 a Sunday.
        XCTAssertEqual(week("2026-12-14").start, "2026-12-14")
        XCTAssertEqual(week("2026-12-14").end, "2026-12-20")
        XCTAssertEqual(week("2026-12-13").start, "2026-12-07")
        XCTAssertEqual(week("2026-12-13").end, "2026-12-13")
        XCTAssertEqual(week("2026-12-10").days.count, 7)
    }

    func testWeekCrossingMonthAndYearBoundary() {
        XCTAssertEqual(week("2026-12-01").start, "2026-11-30")
        XCTAssertEqual(week("2026-12-01").days, ["2026-11-30", "2026-12-01", "2026-12-02", "2026-12-03",
                                                  "2026-12-04", "2026-12-05", "2026-12-06"])
        XCTAssertEqual(week("2026-12-31").end, "2027-01-03")
    }

    func testWeeksAcrossDstChanges() {
        // EU DST: 2026-03-29 and 2026-10-25 (Sundays). Day labels carry no time, so these stay 7 days.
        XCTAssertEqual(week("2026-03-29").days.first, "2026-03-23")
        XCTAssertEqual(week("2026-03-29").days.count, 7)
        XCTAssertEqual(week("2026-10-25").days.last, "2026-10-25")
        XCTAssertEqual(week("2026-10-25").days.count, 7)
    }

    func testMonthLengths() {
        XCTAssertEqual(month("2026-12-14").days.count, 31)
        XCTAssertEqual(month("2026-11-05").end, "2026-11-30")
        XCTAssertEqual(month("2026-02-10").end, "2026-02-28")
        XCTAssertEqual(month("2028-02-10").end, "2028-02-29")
        XCTAssertEqual(month("2026-12-14").start, "2026-12-01")
    }

    func testPreviousAndNext() {
        XCTAssertEqual(week("2026-12-14").previous, week("2026-12-10"))
        XCTAssertEqual(week("2026-12-10").next, week("2026-12-14"))
        XCTAssertEqual(month("2026-01-15").previous, month("2025-12-31"))
        XCTAssertEqual(month("2026-12-14").next.start, "2027-01-01")
        XCTAssertEqual(month("2026-03-01").previous.end, "2026-02-28")
    }

    func testPreviousWeekAcrossYearBoundary() {
        XCTAssertEqual(week("2026-01-01").previous, week("2025-12-25"))
        XCTAssertEqual(week("2026-01-01").previous.start, "2025-12-22")
    }

    func testCurrentPartialPeriodContainsToday() {
        let p = month("2026-12-14")
        XCTAssertTrue(p.contains("2026-12-14"))
        XCTAssertTrue(p.contains("2026-12-31"))   // the period itself is whole; callers clip to today
        XCTAssertFalse(p.contains("2026-11-30"))
    }

    func testInvalidDay() {
        XCTAssertNil(EnergyPeriod(containing: "nope", kind: .week))
    }
}
