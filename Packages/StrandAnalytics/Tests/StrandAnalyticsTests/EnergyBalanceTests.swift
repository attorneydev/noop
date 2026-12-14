import XCTest
@testable import StrandAnalytics

final class EnergyBalanceTests: XCTestCase {
    func testNetIsIntakeMinusBurned() {
        let d = EnergyBalance.days(burned: [("2026-12-01", 2500)], intake: [("2026-12-01", 2000)],
                                   fallbackIntake: [], from: "2026-12-01", to: "2026-12-01")
        XCTAssertEqual(d, [EnergyDay(day: "2026-12-01", burned: 2500, intake: 2000)])
        XCTAssertEqual(d[0].net, -500)
    }

    func testMissingIntakeCountsAsNothingEaten() {
        let d = EnergyBalance.days(burned: [("2026-12-01", 2500)], intake: [], fallbackIntake: [],
                                   from: "2026-12-01", to: "2026-12-01")
        XCTAssertEqual(d[0].net, -2500)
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

    func testSummarySkipsTodayAndCountsUnloggedAsZero() {
        let days = [
            EnergyDay(day: "2026-12-01", burned: 2500, intake: 2000),   // -500
            EnergyDay(day: "2026-12-02", burned: 2000, intake: 2300),   // +300
            EnergyDay(day: "2026-12-03", burned: 2000, intake: nil),    // nothing logged, -2000
            EnergyDay(day: "2026-12-04", burned: 1500, intake: 500),    // today, -1000
        ]
        XCTAssertEqual(EnergyBalance.summary(days, bmrPerDay: 2400, excluding: "2026-12-04"),
                       EnergySummary(netKcal: -2200, countedDays: 3, eatenKcal: 4300, burnedKcal: 6500))
        XCTAssertEqual(EnergyBalance.summary([days[2]], bmrPerDay: 2400, excluding: "2026-12-04").countedDays, 0)
    }

    func testSevenThousandSevenHundredKcalIsOneKilo() {
        XCTAssertEqual(EnergySummary(netKcal: -7_700, countedDays: 7).kg, -1, accuracy: 1e-9)
        XCTAssertEqual(EnergySummary(netKcal: 3_850, countedDays: 7).kg, 0.5, accuracy: 1e-9)
    }

    private func nettoDay(resting: Double, active: Double, cov: Double) -> NettoDay {
        NettoDay(resting: resting, active: active, heatRemoved: 0, offset: 0, coverageHours: cov,
                 heatCandidates: [], gaps: [])
    }

    func testApplyNettoReplacesBurnedAndKeepsNoopEstimate() {
        let d = EnergyBalance.applyNetto([EnergyDay(day: "2026-12-01", burned: 1500, intake: 2000, coverageHours: 20)],
                                         netto: ["2026-12-01": nettoDay(resting: 2400, active: 300, cov: 22)],
                                         exportDays: [])[0]
        XCTAssertEqual(d.burned ?? 0, 2700, accuracy: 1e-9)
        XCTAssertEqual(d.noopKcal, 1500)
        XCTAssertEqual(d.coverageHours, 22)
        XCTAssertEqual(d.net ?? 0, -700, accuracy: 1e-9)
    }

    func testApplyNettoLeavesExportDaysUntouched() {
        let d = EnergyBalance.applyNetto([EnergyDay(day: "2026-12-01", burned: 2500, intake: 2000, coverageHours: 5)],
                                         netto: ["2026-12-01": nettoDay(resting: 2400, active: 300, cov: 22)],
                                         exportDays: ["2026-12-01"])[0]
        XCTAssertEqual(d.burned, 2500)
        XCTAssertNil(d.netto)
        XCTAssertNil(d.noopKcal)
        XCTAssertTrue(d.isExportTotal)
    }

    func testApplyNettoKeepsNoopValueWithoutNettoDay() {
        let out = EnergyBalance.applyNetto([EnergyDay(day: "2026-12-01", burned: 1500, intake: 2000),
                                            EnergyDay(day: "2026-12-02", burned: nil, intake: 2000)],
                                           netto: [:], exportDays: [])
        XCTAssertEqual(out.map(\.burned), [1500, nil])
        XCTAssertEqual(out.map(\.netto), [nil, nil])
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
                       EnergySummary(netKcal: -1000, countedDays: 2, lowCoverageDays: 1, eatenKcal: 4000, burnedKcal: 5000))
    }

    func testSummaryCountsUnloggedDaysAsZeroAfterLoggingStarts() {
        let days = [
            EnergyDay(day: "2026-11-30", burned: 2500, intake: nil, coverageHours: 24),    // before logging: left out
            EnergyDay(day: "2026-12-01", burned: 2500, intake: 1440, coverageHours: 24),   // counted, -1060
            EnergyDay(day: "2026-12-02", burned: 2500, intake: nil, coverageHours: 24),    // nothing logged: -2500
            EnergyDay(day: "2026-12-03", burned: 2500, intake: 400, coverageHours: 10),    // low coverage
            EnergyDay(day: "2026-12-04", burned: 100, intake: 0, coverageHours: 24),       // today
        ]
        XCTAssertEqual(EnergyBalance.summary(days, bmrPerDay: 2400, excluding: "2026-12-04"),
                       EnergySummary(netKcal: -3560, countedDays: 2, lowCoverageDays: 1, eatenKcal: 1440, burnedKcal: 5000))
    }

    func testSummaryWithNoLoggedIntakeIsEmpty() {
        let days = [EnergyDay(day: "2026-12-01", burned: 2500, intake: nil, coverageHours: 24)]
        XCTAssertEqual(EnergyBalance.summary(days, bmrPerDay: 2400, excluding: "2026-12-04"),
                       EnergySummary(netKcal: 0, countedDays: 0))
    }

    func testSummaryUsesCallerSuppliedLoggingStart() {
        let days = [
            EnergyDay(day: "2026-12-01", burned: 2500, intake: nil, coverageHours: 24),   // unlogged, but logging began Nov 20
            EnergyDay(day: "2026-12-02", burned: 2500, intake: 2000, coverageHours: 24),
        ]
        XCTAssertEqual(EnergyBalance.summary(days, bmrPerDay: 2400, excluding: "2026-12-04").countedDays, 1)
        let s = EnergyBalance.summary(days, bmrPerDay: 2400, excluding: "2026-12-04", loggingStarted: "2026-11-20")
        XCTAssertEqual(s.countedDays, 2)
        XCTAssertEqual(s.netKcal, -3000)
    }

    /// A week that starts the day before the first logged intake still shows the logged days; only the
    /// unlogged leading day is left out.
    func testWeekStartingBeforeLoggingKeepsLoggedDays() {
        let days = [
            EnergyDay(day: "2026-11-09", burned: 2500, intake: nil, coverageHours: 24),
            EnergyDay(day: "2026-11-10", burned: 2500, intake: 2000, coverageHours: 24),
            EnergyDay(day: "2026-11-11", burned: 2500, intake: 2100, coverageHours: 24),
        ]
        let s = EnergyBalance.summary(days, bmrPerDay: 2400, excluding: "2026-12-14")
        XCTAssertEqual(s.countedDays, 2)
        XCTAssertEqual(s.eatenKcal, 4100)
    }
}
