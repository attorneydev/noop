import XCTest
import WhoopProtocol
import WhoopStore
@testable import StrandAnalytics

final class NettoRestEffortFactorsTests: XCTestCase {
    private func day(_ tst: Double?, _ eff: Double?, _ deep: Double?, _ rem: Double?) -> DailyMetric {
        DailyMetric(day: "2026-12-13", totalSleepMin: tst, efficiency: eff, deepMin: deep, remMin: rem, lightMin: nil,
                    disturbances: nil, restingHr: nil, avgHrv: nil, recovery: nil, strain: nil, exerciseCount: nil)
    }

    func testRestScoreBitEqualAndPointsRoundToScore() {
        for tst in [nil, 0.0, 200.0, 420.0, 475.0, 540.0] as [Double?] {
            for eff in [nil, 0.6, 0.93, 1.0] as [Double?] {
                for deep in [nil, 0.0, 30.0, 80.0] as [Double?] {
                    for rem in [nil, 0.0, 60.0, 170.0] as [Double?] {
                        let d = day(tst, eff, deep, rem)
                        let c = AnalyticsEngine.Rest.composite(daily: d)
                        let e = AnalyticsEngine.Rest.explain(daily: d)
                        XCTAssertEqual(e?.score, c)
                        guard let e else { continue }
                        XCTAssertEqual(e.factors.map(\.earned).reduce(0, +), e.score, accuracy: 0.0051)
                        XCTAssertEqual(e.displayPoints.reduce(0, +), Int(e.score.rounded(.toNearestOrAwayFromZero)))
                        XCTAssertFalse(e.consistencyScored)
                        XCTAssertEqual(e.bestPossible, 95)
                    }
                }
            }
        }
    }

    func testRest20261213Literal() {
        let e = AnalyticsEngine.Rest.explain(daily: day(475, 0.93, 80, 170))!
        XCTAssertEqual(e.score, 93.08, accuracy: 1e-9)
        XCTAssertEqual(e.displayPoints, [49, 19, 20, 5])
        XCTAssertEqual(e.factors[0].lost, 0.52, accuracy: 0.01)
    }

    // MARK: Effort

    private let rest = 50.0, maxHR = 190.0   // zone lows: 120 / 134 / 148 / 162 / 176 bpm
    private func stream(_ counts: [Int]) -> [HRSample] {   // counts[z] samples at 10 s in zone z
        let bpm = [100, 125, 140, 155, 170, 185]
        var out: [HRSample] = []; var ts = 1_000_000
        for z in 0..<6 { for _ in 0..<counts[z] { out.append(HRSample(ts: ts, bpm: bpm[z])); ts += 10 } }
        return out
    }

    func testEffortScoreBitEqualAndSharesSum() {
        for mix in [[500, 100, 50, 30, 10, 5], [700, 0, 0, 0, 0, 0], [0, 0, 300, 400, 0, 0], [200, 90, 90, 90, 90, 90]] {
            let hr = stream(mix)
            let s = StrainScorer.strain(hr, maxHR: maxHR, restingHR: rest)
            let blocks = [(start: 1_000_000 + 10 * 600, end: 1_000_000 + 10 * 750)]
            let e = StrainScorer.explain(hr, maxHR: maxHR, restingHR: rest, blocks: blocks)
            XCTAssertEqual(e?.score, s)
            guard let e else { continue }
            XCTAssertEqual(e.zonePoints.reduce(0, +), e.score, accuracy: 1e-9)
            XCTAssertEqual(e.blockPoints.reduce(0, +) + e.outsidePoints, e.score, accuracy: 1e-9)
            XCTAssertEqual(e.zoneLowBpm, [120, 134, 148, 162, 176])
            // Recovers the injected mix: minutes per zone = samples x 10 s (the last sample reuses its gap).
            for z in 0..<6 { XCTAssertEqual(e.zoneMinutes[z], Double(mix[z]) * 10 / 60, accuracy: 1e-9) }
        }
    }

    func testEffortNilForBanisterAndShortStreams() {
        XCTAssertNil(StrainScorer.explain(stream([700, 0, 0, 0, 0, 0]), maxHR: maxHR, restingHR: rest, method: .banister))
        XCTAssertNil(StrainScorer.explain(stream([5, 0, 0, 0, 0, 0]), maxHR: maxHR, restingHR: rest))
    }
}
