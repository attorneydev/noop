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
}
