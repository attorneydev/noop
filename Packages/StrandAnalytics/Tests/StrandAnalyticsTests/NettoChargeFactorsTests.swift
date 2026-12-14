import XCTest
@testable import StrandAnalytics

final class NettoChargeFactorsTests: XCTestCase {
    private func b(_ mean: Double, _ sigma: Double, nValid: Int = 14) -> BaselineState {
        BaselineState(baseline: mean, spread: sigma / 1.253, nValid: nValid,
                      nightsSinceUpdate: 0, status: nValid >= 14 ? .trusted : .provisional)
    }
    private let hrvB = BaselineState(baseline: 50, spread: 6 / 1.253, nValid: 14, nightsSinceUpdate: 0, status: .trusted)

    /// Grid of inputs including nil combinations.
    private func grid(_ body: (Double, Double, Double?, Double?, Double?) -> Void) {
        for hrv in [30.0, 49.0, 50.0, 58.0, 80.0] {
            for rhr in [48.0, 58.0, 70.0] {
                for resp in [nil, 13.0, 16.0, 19.0] as [Double?] {
                    for sleep in [nil, 0.6, 0.85, 0.95] as [Double?] {
                        for skin in [nil, 0.0, 0.6, -0.9] as [Double?] { body(hrv, rhr, resp, sleep, skin) }
                    }
                }
            }
        }
    }

    private func explain(_ hrv: Double, _ rhr: Double, _ resp: Double?, _ sleep: Double?, _ skin: Double?) -> ChargeExplanation? {
        RecoveryScorer.explain(hrv: hrv, rhr: rhr, resp: resp, hrvBaseline: hrvB,
                               rhrBaseline: b(58, 3), respBaseline: b(16, 2),
                               sleepPerf: sleep, skinTempDev: skin)
    }

    func testScoreBitEqualToRecoveryAndPointsSumToDistanceFromNeutral() {
        grid { hrv, rhr, resp, sleep, skin in
            let r = RecoveryScorer.recovery(hrv: hrv, rhr: rhr, resp: resp, hrvBaseline: hrvB,
                                            rhrBaseline: b(58, 3), respBaseline: b(16, 2),
                                            sleepPerf: sleep, skinTempDev: skin)
            let e = explain(hrv, rhr, resp, sleep, skin)!
            XCTAssertEqual(e.score, r)
            XCTAssertEqual(e.factors.map(\.points).reduce(0, +), e.score - e.neutralScore, accuracy: 1e-9)
            for f in e.factors where abs(f.z) > 1e-9 {
                XCTAssertEqual(f.points.sign, f.z.sign, "\(f.kind) z=\(f.z) pts=\(f.points)")
            }
            XCTAssertEqual(e.displayPoints.reduce(0, +),
                           Int(e.score.rounded()) - Int(e.neutralScore.rounded()))
        }
    }

    func testNilInputProducesNoFactorAndIsListedAsDropped() {
        let e = explain(55, 58, nil, nil, nil)!
        XCTAssertEqual(Set(e.factors.map(\.kind)), [.hrv, .restingHR])
        XCTAssertEqual(Set(e.dropped), [.sleepQuality, .respiration, .skinTemp])
    }

    func testUnusableHrvBaselineGivesNil() {
        let cal = BaselineState(baseline: 50, spread: 6 / 1.253, nValid: 1, nightsSinceUpdate: 0, status: .calibrating)
        XCTAssertNil(RecoveryScorer.explain(hrv: 60, rhr: 58, resp: nil, hrvBaseline: cal,
                                            rhrBaseline: nil, respBaseline: nil, sleepPerf: nil))
    }

    func testNearZeroCompositeWithLargeOpposingTermsStaysFinite() {
        // HRV +z cancels RHR -z almost exactly (weights 0.55 vs 0.20 -> need z ratio 20:55).
        let rhrB = b(58, 3)
        let hrvZ = 1.0, sigmaH = 1.253 * hrvB.spread
        let rhrZ = -0.55 * hrvZ / 0.20
        let e = RecoveryScorer.explain(hrv: 50 + hrvZ * sigmaH, rhr: 58 - rhrZ * 1.253 * rhrB.spread, resp: nil,
                                       hrvBaseline: hrvB, rhrBaseline: rhrB, respBaseline: nil, sleepPerf: nil)!
        for f in e.factors { XCTAssertTrue(f.points.isFinite) }
        XCTAssertEqual(e.factors.map(\.points).reduce(0, +), e.score - e.neutralScore, accuracy: 1e-6)
        // Exactly zero composite uses the slope at 0.
        let z0 = RecoveryScorer.explain(hrv: 50, rhr: 58, resp: nil, hrvBaseline: hrvB,
                                        rhrBaseline: b(58, 3), respBaseline: nil, sleepPerf: nil)!
        XCTAssertEqual(z0.score, z0.neutralScore, accuracy: 1e-9)
        z0.factors.forEach { XCTAssertEqual($0.points, 0, accuracy: 1e-9) }
    }

    func testDisplayPointsSumUnderLargestRemainder() {
        let e = explain(58.5, 55, 15, 0.93, nil)!
        XCTAssertEqual(e.displayPoints.reduce(0, +), Int(e.score.rounded()) - Int(e.neutralScore.rounded()))
    }
}
