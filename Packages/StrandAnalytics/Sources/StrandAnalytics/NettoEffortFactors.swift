import Foundation
import WhoopProtocol

// NettoEffortFactors.swift - "why is my Effort what it is": the Edwards TRIMP split by zone and by activity.
//
// `explain` calls `strain(...)` for the score (bit-equal) and recomputes the TRIMP from the same helpers
// (`sampleDurationsMinutes`, `zoneWeight`). Shares are of the day's LOAD: zonePoints_z = load_z / sum(load) x
// score, so they sum to the score exactly (score = 100 ln(TRIMP+1)/ln(7201) is not linear in TRIMP; this is
// a proportional split, not a marginal one). Not a Kotlin-twinned contract: this fork is iOS-only.

public struct EffortExplanation: Equatable, Sendable {
    public let score: Double
    public let trimp: Double
    public let restingHR: Double
    public let maxHR: Double
    /// Minutes credited per Edwards zone, index 0 = below zone 1, 1...5 = zones 1 to 5.
    public let zoneMinutes: [Double]
    /// Lowest whole bpm that counts as zone 1...5 (index 0 = zone 1).
    public let zoneLowBpm: [Int]
    /// Share of the score by zone 1...5 (index 0 = zone 1); sums to `score`.
    public let zonePoints: [Double]
    /// Share of the score by supplied block (same order as the `blocks` argument); with `outsidePoints` sums to `score`.
    public let blockPoints: [Double]
    public let outsidePoints: Double
}

extension StrainScorer {
    /// Explain an Edwards Effort score. nil for Banister, or whenever `strain(...)` is nil.
    /// `blocks` are (start, end) unix-second intervals (inclusive) of logged activities; a sample belongs to
    /// the first block that contains it.
    public static func explain(_ hr: [HRSample], maxHR: Double? = nil, restingHR: Double = defaultRestingHR,
                               method: Method = .edwards, sex: String = "male",
                               blocks: [(start: Int, end: Int)] = []) -> EffortExplanation? {
        guard method == .edwards,
              let score = strain(hr, maxHR: maxHR, restingHR: restingHR, method: method, sex: sex) else { return nil }
        let effMax = maxHR ?? Double(defaultMaxHR())
        let reserve = effMax - restingHR
        let durations = sampleDurationsMinutes(hr)
        var zoneLoad = [Double](repeating: 0, count: 6)
        var minutes = [Double](repeating: 0, count: 6)
        var blockLoad = [Double](repeating: 0, count: blocks.count)
        var outsideLoad = 0.0
        for i in hr.indices {
            let w = zoneWeight(Double(hr[i].bpm), restingHR: restingHR, hrReserve: reserve)
            let load = Double(w) * durations[i]
            zoneLoad[w] += load; minutes[w] += durations[i]
            let ts = hr[i].ts
            if let b = blocks.firstIndex(where: { ts >= $0.start && ts <= $0.end }) { blockLoad[b] += load }
            else { outsideLoad += load }
        }
        let trimp = zoneLoad.reduce(0, +)
        let scale = trimp > 0 ? score / trimp : 0
        let low = (1...5).map { z -> Int in
            var b = Int(restingHR.rounded(.down))
            while zoneWeight(Double(b), restingHR: restingHR, hrReserve: reserve) < z && b < 400 { b += 1 }
            return b
        }
        return EffortExplanation(score: score, trimp: trimp, restingHR: restingHR, maxHR: effMax,
                                 zoneMinutes: minutes, zoneLowBpm: low,
                                 zonePoints: (1...5).map { zoneLoad[$0] * scale },
                                 blockPoints: blockLoad.map { $0 * scale }, outsidePoints: outsideLoad * scale)
    }
}
