import Foundation

/// Live workout calorie state: waiting for the first heart-rate-backed window, counting active/total,
/// or a heat sport where activity is not counted.
public enum LiveEnergyState: Equatable, Sendable {
    case waiting
    case counting(active: Int, total: Int)
    case heat
}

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

    /// Heart rate this long after a heat visit ends is cool-down and recovery, not training.
    public static let postHeatSeconds = 25 * 60

    /// Candidate workout windows, best first.
    /// - Parameters:
    ///   - windows: 5-minute windows; those `NettoBurn.isHeatCandidate` flags are masked, the same resolver
    ///     the Energy screen uses, so the two can never disagree about a sauna.
    ///   - extraMasked: further spans (the user's confirmed heat) masked the same way.
    ///   - savedSpans: saved workouts. Their samples are skipped and each ends the current run, so no dip or
    ///     merge bridge can cross one; any candidate that still overlaps a saved span is dropped.
    public static func detect(hr: [(ts: Int, bpm: Int)], restingBpm: Int, hrMax: Int?, windows: [NettoWindow],
                              extraMasked: [NettoSpan] = [], savedSpans: [SavedWorkoutSpan] = []) -> [DetectedWorkout] {
        let floor = floorBpm(restingBpm: restingBpm, hrMax: hrMax)
        // Confirmed and unconfirmed heat alike, merged into visits (the cool-down between rounds is inside the
        // visit), plus the recovery after the last round: none of it may become a workout suggestion.
        let heatSpans = windows.filter(NettoBurn.isHeatCandidate).map { NettoSpan(start: $0.start, end: $0.start + NettoBurn.windowSeconds) }
            + extraMasked
        let masked = NettoHeatVisits.group(heatSpans).map { (lo: $0.start, hi: $0.end + postHeatSeconds) }
        let saved = savedSpans.filter { $0.endSec > $0.startSec }
        var segments: [[(ts: Int, bpm: Int)]] = []
        var cur: [(ts: Int, bpm: Int)] = []
        for s in hr.sorted(by: { $0.ts < $1.ts }) {
            // Saved intervals terminate the run; their samples are skipped.
            if saved.contains(where: { s.ts >= $0.startSec && s.ts < $0.endSec }) {
                if !cur.isEmpty { segments.append(cur); cur = [] }
                continue
            }
            if let l = cur.last, s.ts - l.ts > splitGapSeconds
                || saved.contains(where: { l.ts < $0.endSec && $0.startSec < s.ts }) {
                segments.append(cur); cur = []
            }
            let hot = masked.contains { s.ts >= $0.lo && s.ts < $0.hi }
            cur.append((s.ts, hot ? floor - 1 : s.bpm))
        }
        if !cur.isEmpty { segments.append(cur) }
        // The detector adds its own +30, so hand it floor - 30.
        let found = segments.flatMap {
            AutoWorkoutDetector.detect(hr: $0, restingBpm: floor - AutoWorkoutDetector.elevatedMarginBPM,
                                       savedSpans: [])
        }
        let kept = found.filter { w in
            !saved.contains { w.startSec < $0.endSec && $0.startSec < w.endSec }
        }
        return rank(kept, floorBpm: floor)
    }

    /// Largest `(avg HR - floor) x minutes` first; ties go to the newer window.
    public static func rank(_ list: [DetectedWorkout], floorBpm: Int) -> [DetectedWorkout] {
        let score = { (w: DetectedWorkout) in Double(w.avgBpm - floorBpm) * Double(w.durationMin) }
        return list.sorted { score($0) != score($1) ? score($0) > score($1) : $0.startSec > $1.startSec }
    }

    /// Where a workout's energy comes from. `resting + active = total`; `heat` is active kcal inside confirmed
    /// heat spans (counted as heat, not activity) and is NOT in `total`. The `*Sec` buckets partition the span.
    public struct EnergySplit: Equatable, Sendable {
        public let resting: Double, active: Double, heat: Double
        public let creditedSec: Int, stillSec: Int, lowHrSec: Int, noHrSec: Int
        public var total: Double { resting + active }
    }

    /// Splits `[start, end)` into resting and active energy. Each 5-minute window is weighted by its overlap;
    /// a window overlapping a confirmed heat span (the whole-window test `NettoBurn.day` uses) goes to `heat`.
    public static func energySplit(windows: [NettoWindow], start: Int, end: Int, bmrPerDay: Double,
                                   confirmedHeat: [NettoSpan] = []) -> EnergySplit {
        var active = 0.0, heat = 0.0
        var credited = 0, still = 0, low = 0
        for w in windows {
            let wEnd = w.start + NettoBurn.windowSeconds
            let overlap = min(end, wEnd) - max(start, w.start)
            guard overlap > 0, w.meanHR != nil else { continue }
            let a = NettoBurn.windowActiveKcal(w) * Double(overlap) / Double(NettoBurn.windowSeconds)
            if confirmedHeat.contains(where: { w.start < $0.end && wEnd > $0.start }) { heat += a } else { active += a }
            if (w.stillShare ?? 0) >= NettoBurn.stillGate { still += overlap }
            else if a > 0 { credited += overlap }
            else { low += overlap }
        }
        return EnergySplit(resting: bmrPerDay * Double(max(0, end - start)) / 86_400, active: active, heat: heat,
                           creditedSec: credited, stillSec: still, lowHrSec: low,
                           noHrSec: max(0, end - start - credited - still - low))
    }

    /// Netto active kcal inside `[start, end)` (heat spans excluded), each window weighted by its overlap;
    /// same still-gate as the day total.
    public static func activeKcal(windows: [NettoWindow], start: Int, end: Int,
                                  confirmedHeat: [NettoSpan] = []) -> Double {
        energySplit(windows: windows, start: start, end: end, bmrPerDay: 0, confirmedHeat: confirmedHeat).active
    }

    /// Live workout state from the same split the saved row uses. A split with no heart-rate-covered
    /// seconds yet is still waiting; otherwise active and total are rounded for display.
    public static func liveEnergyState(_ split: EnergySplit, isHeatSport: Bool) -> LiveEnergyState {
        if isHeatSport { return .heat }
        if split.creditedSec + split.stillSec + split.lowHrSec == 0 { return .waiting }
        return .counting(active: Int(split.active.rounded()), total: Int(split.total.rounded()))
    }
}
