import XCTest
@testable import StrandAnalytics

final class EnergyBalanceTests: XCTestCase {
    func testNetIsIntakeMinusBurned() {
        let d = EnergyBalance.days(burned: [("2026-12-01", 2500)], intake: [("2026-12-01", 2000)],
                                   fallbackIntake: [], from: "2026-12-01", to: "2026-12-01")
        XCTAssertEqual(d, [EnergyDay(day: "2026-12-01", burned: 2500, intake: 2000)])
        XCTAssertEqual(d[0].net, -500)
    }

    func testMissingIntakeHasNoNet() {
        let d = EnergyBalance.days(burned: [("2026-12-01", 2500)], intake: [], fallbackIntake: [],
                                   from: "2026-12-01", to: "2026-12-01")
        XCTAssertNil(d[0].net)
        XCTAssertEqual(d[0].burned, 2500)
    }

    func testPrimaryIntakeWinsOverFallback() {
        let d = EnergyBalance.days(burned: [], intake: [("2026-12-01", 1800)],
                                   fallbackIntake: [("2026-12-01", 2200), ("2026-12-02", 1500)],
                                   from: "2026-12-01", to: "2026-12-02")
        XCTAssertEqual(d.map(\.intake), [1800, 1500])
    }

    func testFillsEveryDayInRange() {
        let d = EnergyBalance.days(burned: [("2026-12-02", 2400)], intake: [], fallbackIntake: [],
                                   from: "2026-12-01", to: "2026-12-03")
        XCTAssertEqual(d.map(\.day), ["2026-12-01", "2026-12-02", "2026-12-03"])
        XCTAssertNil(d[0].burned)
        XCTAssertNil(d[2].burned)
    }

    func testFillsAcrossMonthEnd() {
        let d = EnergyBalance.days(burned: [], intake: [], fallbackIntake: [], from: "2026-11-29", to: "2026-12-02")
        XCTAssertEqual(d.map(\.day), ["2026-11-29", "2026-11-30", "2026-12-01", "2026-12-02"])
    }

    func testSummarySkipsTodayAndIncomplete() {
        let days = [
            EnergyDay(day: "2026-12-01", burned: 2500, intake: 2000),   // -500
            EnergyDay(day: "2026-12-02", burned: 2000, intake: 2300),   // +300
            EnergyDay(day: "2026-12-03", burned: 2000, intake: nil),    // incomplete
            EnergyDay(day: "2026-12-04", burned: 1500, intake: 500),    // today, -1000
        ]
        XCTAssertEqual(EnergyBalance.summary(days, bmrPerDay: 2400, excluding: "2026-12-04"),
                       EnergySummary(netKcal: -200, countedDays: 2))
        XCTAssertEqual(EnergyBalance.summary([days[2]], bmrPerDay: 2400, excluding: "2026-12-04").countedDays, 0)
    }

    func testSevenThousandSevenHundredKcalIsOneKilo() {
        XCTAssertEqual(EnergySummary(netKcal: -7_700, countedDays: 7).kg, -1, accuracy: 1e-9)
        XCTAssertEqual(EnergySummary(netKcal: 3_850, countedDays: 7).kg, 0.5, accuracy: 1e-9)
    }

    private func fill(_ days: [EnergyDay], export: Set<String> = []) -> [EnergyDay] {
        EnergyBalance.fillResting(days, exportDays: export, bmrPerDay: 2400, today: "2026-12-04", todayElapsedHours: 12)
    }

    func testFillOnPastDayUses24Hours() {
        let d = fill([EnergyDay(day: "2026-12-01", burned: 1500, intake: 2000, coverageHours: 20)])[0]
        XCTAssertEqual(d.restingFillKcal ?? 0, 400, accuracy: 1e-9)   // 4 h × 100 kcal/h
        XCTAssertEqual(d.burned ?? 0, 1900, accuracy: 1e-9)
        XCTAssertEqual(d.net ?? 0, 100, accuracy: 1e-9)
    }

    func testFillOnTodayUsesElapsedHours() {
        let d = fill([EnergyDay(day: "2026-12-04", burned: 800, intake: nil, coverageHours: 9)])[0]
        XCTAssertEqual(d.restingFillKcal ?? 0, 300, accuracy: 1e-9)   // (12 − 9) h × 100
        XCTAssertEqual(d.burned ?? 0, 1100, accuracy: 1e-9)
    }

    func testNoFillOnExportDays() {
        let d = fill([EnergyDay(day: "2026-12-01", burned: 2500, intake: 2000, coverageHours: 5)],
                     export: ["2026-12-01"])[0]
        XCTAssertNil(d.restingFillKcal)
        XCTAssertEqual(d.burned, 2500)
        XCTAssertTrue(d.isExportTotal)
    }

    func testNoFillWithoutCoverageOrBurned() {
        let out = fill([EnergyDay(day: "2026-12-01", burned: 1500, intake: 2000),
                        EnergyDay(day: "2026-12-02", burned: nil, intake: 2000, coverageHours: 3)])
        XCTAssertEqual(out.map(\.burned), [1500, nil])
        XCTAssertEqual(out.map(\.restingFillKcal), [nil, nil])
    }

    func testSummaryLeavesOutLowCoverageStrapDaysButKeepsExport() {
        var exp = EnergyDay(day: "2026-12-03", burned: 2500, intake: 2000, coverageHours: 2)
        exp.isExportTotal = true
        let days = [
            EnergyDay(day: "2026-12-01", burned: 2500, intake: 2000, coverageHours: 18),   // counted, -500
            EnergyDay(day: "2026-12-02", burned: 2500, intake: 2000, coverageHours: 17.9), // left out
            exp,                                                                           // counted, -500
            EnergyDay(day: "2026-12-04", burned: 100, intake: 0, coverageHours: 1),        // today
        ]
        XCTAssertEqual(EnergyBalance.summary(days, bmrPerDay: 2400, excluding: "2026-12-04"),
                       EnergySummary(netKcal: -1000, countedDays: 2, lowCoverageDays: 1))
    }

    func testSummaryLeavesOutDaysWithImplausiblyLowIntake() {
        // bmr 2400 -> threshold 1440 kcal
        let days = [
            EnergyDay(day: "2026-12-01", burned: 2500, intake: 1440, coverageHours: 24),   // counted, -1060
            EnergyDay(day: "2026-12-02", burned: 2500, intake: 1439, coverageHours: 24),   // abandoned log
            EnergyDay(day: "2026-12-03", burned: 2500, intake: 400, coverageHours: 10),    // both gates: low coverage only
            EnergyDay(day: "2026-12-04", burned: 100, intake: 0, coverageHours: 24),       // today
        ]
        XCTAssertEqual(EnergyBalance.summary(days, bmrPerDay: 2400, excluding: "2026-12-04"),
                       EnergySummary(netKcal: -1060, countedDays: 1, lowCoverageDays: 1, incompleteIntakeDays: 1))
    }
}
