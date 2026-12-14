import Foundation

// NettoChargeFactors.swift - "why is my Charge what it is": one points definition for every screen.
//
// `explain` reads the SAME terms `recovery(...)` reads (via `chargeTerms`) and splits the distance
// between the score and the all-at-baseline score across the terms. Because the logistic is
// non-linear, a term's points use the SECANT split: pointsᵢ = (wᵢ·zᵢ / Σw) × S with
// S = (score − neutral) / Z, so the points sum EXACTLY to score − neutral and each term's sign
// equals the sign of its z. Not a Kotlin-twinned contract: this fork is iOS-only.

/// The five terms production feeds into Charge.
public enum ChargeFactorKind: String, Equatable, Sendable, CaseIterable {
    case hrv, restingHR, sleepQuality, respiration, skinTemp
}

/// One term of an explained Charge score.
public struct ChargeFactor: Equatable, Sendable {
    public let kind: ChargeFactorKind
    /// Measured value in `unit` (sleep quality on its 0-100 scale).
    public let value: Double
    /// Reference the value is compared against (personal mean, 85 for sleep, 0 for skin temp).
    public let baseline: Double?
    /// One effective sigma in `unit` (the spread the z-score used); nil for none.
    public let sigma: Double?
    public let unit: String
    public let z: Double
    /// wᵢ / Σw over the terms present.
    public let weightShare: Double
    /// Signed contribution to score − neutral (unrounded; see `ChargeExplanation.displayPoints`).
    public let points: Double

    public init(kind: ChargeFactorKind, value: Double, baseline: Double?, sigma: Double?, unit: String,
                z: Double, weightShare: Double, points: Double) {
        self.kind = kind; self.value = value; self.baseline = baseline; self.sigma = sigma
        self.unit = unit; self.z = z; self.weightShare = weightShare; self.points = points
    }
}

public struct ChargeExplanation: Equatable, Sendable {
    public let score: Double
    /// The score with every present term at its baseline (Z = 0).
    public let neutralScore: Double
    public let factors: [ChargeFactor]
    /// Optional terms whose input was missing or unusable today (never the HRV term).
    public let dropped: [ChargeFactorKind]

    /// Integer points per factor (same order as `factors`), largest-remainder rounded so they sum to
    /// round(score) − round(neutralScore).
    public var displayPoints: [Int] {
        let target = Int(score.rounded(.toNearestOrAwayFromZero))
            - Int(neutralScore.rounded(.toNearestOrAwayFromZero))
        var out = factors.map { Int($0.points.rounded(.down)) }
        var left = target - out.reduce(0, +)
        let order = factors.indices.sorted {
            let fa = factors[$0].points - factors[$0].points.rounded(.down)
            let fb = factors[$1].points - factors[$1].points.rounded(.down)
            return fa != fb ? fa > fb : $0 < $1
        }
        var i = 0
        while left > 0 && !order.isEmpty { out[order[i % order.count]] += 1; left -= 1; i += 1 }
        i = order.count - 1
        while left < 0 && !order.isEmpty { out[order[(i + order.count) % order.count]] -= 1; left += 1; i -= 1 }
        return out
    }
}

extension RecoveryScorer {
    /// Explain a Charge score. Same parameters as the `BaselineState` overload of `recovery`, minus the
    /// two terms production never feeds. `score` is bit-equal to `recovery(...)`. Nil when `recovery`
    /// would be nil.
    public static func explain(hrv: Double,
                               rhr: Double,
                               resp: Double?,
                               hrvBaseline: BaselineState,
                               rhrBaseline: BaselineState?,
                               respBaseline: BaselineState?,
                               sleepPerf: Double?,
                               skinTempDev: Double? = nil) -> ChargeExplanation? {
        let rhrB = rhrBaseline.flatMap { $0.usable ? $0 : nil }.map(DriverBaseline.init)
        let respB = respBaseline.flatMap { $0.usable ? $0 : nil }.map(DriverBaseline.init)
        guard let score = recovery(hrv: hrv, rhr: rhr, resp: resp, hrvBaseline: hrvBaseline,
                                   rhrBaseline: rhrBaseline, respBaseline: respBaseline,
                                   sleepPerf: sleepPerf, skinTempDev: skinTempDev) else { return nil }
        let terms = chargeTerms(hrv: hrv, rhr: rhr, resp: resp, hrvBaseline: DriverBaseline(hrvBaseline),
                                rhrBaseline: rhrB, respBaseline: respB, sleepPerf: sleepPerf,
                                skinTempDev: skinTempDev, recoveryIndexSlope: nil,
                                effortBaseline: nil, priorDayEffort: nil)
        let totalW = terms.reduce(0) { $0 + $1.w }
        let z = terms.reduce(0) { $0 + $1.z * $1.w } / totalW
        let neutral = logisticScore(compositeZ: 0)
        // Secant slope; at Z ~ 0 the secant is undefined, use the slope of the logistic at 0.
        let s = abs(z) < 1e-9 ? logisticK * neutral * (1 - neutral / 100) : (score - neutral) / z

        func info(_ k: ChargeFactorKind) -> (Double, Double?, Double?, String) {
            switch k {
            case .hrv: return (hrv, hrvBaseline.baseline, 1.253 * hrvBaseline.spread, "ms")
            case .restingHR: return (rhr, rhrB?.mean, rhrB.map { 1.253 * $0.spread }, "bpm")
            case .respiration: return (resp ?? 0, respB?.mean, respB.map { 1.253 * $0.spread }, "br/min")
            case .sleepQuality: return ((sleepPerf ?? 0) * 100, sleepPerfCenter * 100, sleepPerfScale * 100, "")
            case .skinTemp: return (skinTempDev ?? 0, 0, skinTempScaleC, "°C")
            }
        }
        let factors: [ChargeFactor] = terms.compactMap { t in
            guard let k = t.kind else { return nil }
            let (v, b, sg, u) = info(k)
            return ChargeFactor(kind: k, value: v, baseline: b, sigma: sg, unit: u, z: t.z,
                                weightShare: t.w / totalW, points: t.w * t.z / totalW * s)
        }
        let present = Set(factors.map(\.kind))
        let dropped = ChargeFactorKind.allCases.filter { !present.contains($0) }
        return ChargeExplanation(score: score, neutralScore: neutral, factors: factors, dropped: dropped)
    }
}
