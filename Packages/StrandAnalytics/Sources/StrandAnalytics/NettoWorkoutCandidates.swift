import Foundation

/// Netto fork: feeds the UNCHANGED `AutoWorkoutDetector` with a stricter floor, heat-masked samples and gap-split
/// series, then ranks what it finds. App-layer suggestion only; nothing here is stored or has a Kotlin twin.
public enum NettoWorkoutCandidates {
    /// Share of the resting-to-maximum heart-rate reserve the floor must reach.
    public static let reserveShareTenths = 4
    /// A gap between consecutive samples longer than this closes a span (upstream bridges data holes).
    public static let splitGapSeconds = 90

    /// Elevated floor in bpm: the larger of rest + 30 and 40 % of the reserve above rest, rounded up.
    /// Integer arithmetic so a whole-number reserve never lands a hair above its exact value.
    public static func floorBpm(restingBpm: Int, hrMax: Int?) -> Int {
        let base = restingBpm + AutoWorkoutDetector.elevatedMarginBPM
        guard let m = hrMax, m > restingBpm else { return base }
        return max(base, restingBpm + (reserveShareTenths * (m - restingBpm) + 9) / 10)
    }

    /// Candidate workout windows, best first.
    /// - Parameters:
    ///   - windows: 5-minute windows; those `NettoBurn.isHeatCandidate` flags are masked, the same resolver
    ///     the Energy screen uses, so the two can never disagree about a sauna.
    ///   - extraMasked: further spans (the user's confirmed heat) masked the same way.
    public static func detect(hr: [(ts: Int, bpm: Int)], restingBpm: Int, hrMax: Int?, windows: [NettoWindow],
                              extraMasked: [NettoSpan] = [], savedSpans: [SavedWorkoutSpan] = []) -> [DetectedWorkout] {
        let floor = floorBpm(restingBpm: restingBpm, hrMax: hrMax)
        let masked = windows.filter(NettoBurn.isHeatCandidate).map { (lo: $0.start, hi: $0.start + NettoBurn.windowSeconds) }
            + extraMasked.map { (lo: $0.start, hi: $0.end) }
        var segments: [[(ts: Int, bpm: Int)]] = []
        var cur: [(ts: Int, bpm: Int)] = []
        for s in hr.sorted(by: { $0.ts < $1.ts }) {
            if let l = cur.last, s.ts - l.ts > splitGapSeconds { segments.append(cur); cur = [] }
            let hot = masked.contains { s.ts >= $0.lo && s.ts < $0.hi }
            cur.append((s.ts, hot ? floor - 1 : s.bpm))
        }
        if !cur.isEmpty { segments.append(cur) }
        // The detector adds its own +30, so hand it floor - 30.
        let found = segments.flatMap {
            AutoWorkoutDetector.detect(hr: $0, restingBpm: floor - AutoWorkoutDetector.elevatedMarginBPM,
                                       savedSpans: savedSpans)
        }
        return rank(found, floorBpm: floor)
    }

    /// Largest `(avg HR - floor) x minutes` first; ties go to the newer window.
    public static func rank(_ list: [DetectedWorkout], floorBpm: Int) -> [DetectedWorkout] {
        let score = { (w: DetectedWorkout) in Double(w.avgBpm - floorBpm) * Double(w.durationMin) }
        return list.sorted { score($0) != score($1) ? score($0) > score($1) : $0.startSec > $1.startSec }
    }

    /// Netto active kcal inside `[start, end)`, each window weighted by its overlap; same still-gate as the day total.
    public static func activeKcal(windows: [NettoWindow], start: Int, end: Int) -> Double {
        windows.reduce(0) { sum, w in
            let overlap = min(end, w.start + NettoBurn.windowSeconds) - max(start, w.start)
            return overlap > 0 ? sum + NettoBurn.windowActiveKcal(w) * Double(overlap) / Double(NettoBurn.windowSeconds) : sum
        }
    }
}
