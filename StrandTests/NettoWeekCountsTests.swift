import XCTest
import WhoopStore
@testable import Strand

final class NettoWeekCountsTests: XCTestCase {
    private func row(_ start: Int, _ end: Int, _ sport: String) -> WorkoutRow {
        WorkoutRow(startTs: start, endTs: end, sport: sport, source: "manual",
                   durationS: Double(end - start), energyKcal: nil, avgHr: nil, maxHr: nil,
                   strain: nil, distanceM: nil, zonesJSON: nil, notes: nil, steps: nil)
    }

    func testOverlapCountsOnceAndKeepsTypedSport() {
        let rows = [row(0, 3600, "Workout"), row(60, 3500, "Strength"), row(10_000, 13_600, "strength"), row(20_000, 21_800, "Stairmaster")]
        let c = NettoWeekCounts.counts(rows)
        XCTAssertEqual(c.map { $0.count }, [2, 1])
        XCTAssertEqual(c.first?.sport, "Strength")
    }

    private func src(_ source: String, _ sport: String, _ start: Int, _ end: Int, strain: Double?, kcal: Double?) -> WorkoutRow {
        WorkoutRow(startTs: start, endTs: end, sport: sport, source: source,
                   durationS: Double(end - start), energyKcal: kcal, avgHr: nil, maxHr: nil,
                   strain: strain, distanceM: nil, zonesJSON: nil, notes: nil, steps: nil)
    }

    /// 2026-12-09: Hevy + WHOOP + Apple Health rows of one lift, WHOOP + Apple rows of one stair session.
    func testCrossSourceTwinsGroupIntoTwoSessions() {
        let t = 1_000_000   // 16:44:00
        let rows = [
            src("lifting", "Strength Training", t, t + 4380, strain: nil, kcal: nil),
            src("whoop", "Strength Trainer", t + 24, t + 4427, strain: 65.71, kcal: 391),
            src("apple-health", "Strength Training", t + 24, t + 4427, strain: 38.98, kcal: 391),
            src("whoop", "Stairmaster", t + 4464, t + 5678, strain: 39.05, kcal: 224),
            src("apple-health", "Stairs", t + 4464, t + 5678, strain: 41.29, kcal: 224),
        ]
        let s = NettoWeekCounts.sessions(rows)
        XCTAssertEqual(s.count, 2)
        let stairs = s[0], lift = s[1]   // newest first
        XCTAssertEqual(lift.primary.source, "lifting")
        XCTAssertEqual(lift.shown.strain, 65.71)
        XCTAssertEqual(lift.shown.energyKcal, 391)
        XCTAssertEqual(stairs.primary.source, "whoop")
        XCTAssertEqual(stairs.shown.strain, 39.05)
        XCTAssertEqual(stairs.shown.energyKcal, 224)
    }

    func testSeparateSameSportAndDifferentSportsStayApart() {
        let t = 1_000_000
        let sameSportLater = [src("whoop", "Strength Trainer", t, t + 3600, strain: 50, kcal: 300),
                              src("lifting", "Strength Training", t + 20_000, t + 23_600, strain: nil, kcal: nil)]
        XCTAssertEqual(NettoWeekCounts.sessions(sameSportLater).count, 2)
        let differentSports = [src("whoop", "Running", t, t + 3600, strain: 50, kcal: 300),
                               src("apple-health", "Strength Training", t, t + 3600, strain: 40, kcal: 200)]
        XCTAssertEqual(NettoWeekCounts.sessions(differentSports).count, 2)
    }
}
