import Foundation
import WhoopStore

// NettoRestFactors.swift - "why is my Rest what it is": the four terms of `Rest.composite`, with points.
//
// `explain` reads the SAME inputs and the SAME constants `composite(daily:)` reads, and reports the score
// by calling it, so the number is bit-equal by construction. Rest is consumed here exactly as the engine
// stores it (`sleep_performance`): the need is the fixed 8.0 h and consistency is not fed, so the
// consistency term is always the neutral 0.5 (5 of 10) and the best reachable score is 95.
// Not a Kotlin-twinned contract: this fork is iOS-only.

public enum RestFactorKind: String, Equatable, Sendable, CaseIterable {
    case duration, efficiency, restorative, consistency
}

public struct RestFactor: Equatable, Sendable {
    public let kind: RestFactorKind
    /// Duration: asleep minutes. Efficiency: asleep / in bed in [0,1]. Restorative: (deep+REM) share of asleep.
    /// Consistency: the neutral value the engine feeds.
    public let value: Double
    /// Duration: target minutes. Efficiency: 1. Restorative: the 50% share. Consistency: nil.
    public let target: Double?
    /// Deep share of asleep (restorative only), the second input of that term.
    public let deepShare: Double?
    /// The term's sub-score in [0,1].
    public let sub: Double
    /// Weight in [0,1] (weights sum to 1).
    public let weight: Double
    /// weight x sub x 100: points this term contributes (unrounded).
    public let earned: Double
    /// weight x 100 - earned.
    public let lost: Double
    /// Maximum points this term can contribute in this app (consistency is capped at its neutral half).
    public var maxPoints: Double { kind == .consistency ? weight * 50 : weight * 100 }
}

public struct RestExplanation: Equatable, Sendable {
    /// Bit-equal to `Rest.composite(daily:)`.
    public let score: Double
    public let factors: [RestFactor]
    /// Always false today: consistency is not fed to the score, so its term is a fixed 5 of 10.
    public let consistencyScored: Bool
    /// The best score reachable with consistency unscored (95).
    public let bestPossible: Double

    /// Integer points per factor (same order as `factors`), largest-remainder rounded to sum to round(score).
    public var displayPoints: [Int] {
        NettoRounding.largestRemainder(factors.map(\.earned), target: Int(score.rounded(.toNearestOrAwayFromZero)))
    }
}

public enum NettoRounding {
    /// Round each value down, then hand the missing units to the largest fractional parts (ties: lower index),
    /// so the integers sum to `target`. Surplus is taken from the smallest fractions.
    public static func largestRemainder(_ xs: [Double], target: Int) -> [Int] {
        var out = xs.map { Int($0.rounded(.down)) }
        var left = target - out.reduce(0, +)
        let order = xs.indices.sorted {
            let fa = xs[$0] - xs[$0].rounded(.down), fb = xs[$1] - xs[$1].rounded(.down)
            return fa != fb ? fa > fb : $0 < $1
        }
        var i = 0
        while left > 0 && !order.isEmpty { out[order[i % order.count]] += 1; left -= 1; i += 1 }
        i = order.count - 1
        while left < 0 && !order.isEmpty { out[order[(i + order.count) % order.count]] -= 1; left += 1; i -= 1 }
        return out
    }
}

extension AnalyticsEngine.Rest {
    /// Explain a Rest score from a day row. Same parameters and nil-conditions as `composite(daily:)`.
    public static func explain(daily d: DailyMetric, needHours: Double = defaultNeedHours,
                               consistency: Double? = nil) -> RestExplanation? {
        guard let score = composite(daily: d, needHours: needHours, consistency: consistency),
              let tstMin = d.totalSleepMin, let eff = d.efficiency else { return nil }
        func clamp01(_ x: Double) -> Double { max(0.0, min(1.0, x)) }
        let tst = tstMin * 60.0
        // Mirrors composite(daily:): a nil deep split counts as 0 deep, 0 restorative.
        let deep = (d.deepMin ?? 0) * 60.0
        let restorative = deep + (d.remMin ?? 0) * 60.0
        let needSec = max(needHours, 0.1) * 3600.0
        let deepShare = deep / tst
        let restShare = restorative / tst
        let deepFactor = deepFloorFactor + (1.0 - deepFloorFactor) * clamp01(deepShare / deepShareTarget)
        let subs: [(RestFactorKind, Double, Double, Double?, Double?)] = [
            (.duration, clamp01(tst / needSec), wDuration, tstMin, needSec / 60.0),
            (.efficiency, clamp01(eff), wEfficiency, eff, 1.0),
            (.restorative, clamp01(restShare / restorativeTarget) * deepFactor, wRestorative, restShare, restorativeTarget),
            (.consistency, clamp01(consistency ?? neutralConsistency), wConsistency, consistency ?? neutralConsistency, nil),
        ]
        let factors = subs.map { k, sub, w, value, target in
            RestFactor(kind: k, value: value ?? 0, target: target, deepShare: k == .restorative ? deepShare : nil,
                       sub: sub, weight: w, earned: w * sub * 100, lost: w * 100 - w * sub * 100)
        }
        return RestExplanation(score: score, factors: factors, consistencyScored: consistency != nil,
                               bestPossible: consistency == nil ? 100 - wConsistency * 50 : 100)
    }
}
