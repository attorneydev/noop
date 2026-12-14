import Foundation

/// One 5-minute slice of a calendar day, already aggregated by the store. Netto fork, display layer only.
public struct NettoWindow: Equatable, Sendable {
    /// Window start, unix seconds (a multiple of `NettoBurn.windowSeconds`).
    public let start: Int
    /// Mean heart rate over the window; nil when the window has no heart rate.
    public let meanHR: Double?
    /// Share (0...1) of the window's 1 Hz gravity steps that were still; nil when there is no gravity.
    public let stillShare: Double?
    /// Highest skin temperature in the window in °C; nil when unknown.
    public let skinMax: Double?

    public init(start: Int, meanHR: Double?, stillShare: Double?, skinMax: Double?) {
        self.start = start; self.meanHR = meanHR; self.stillShare = stillShare; self.skinMax = skinMax
    }
}

/// A span of unix time `[start, end)` plus the active kcal credited inside it (0 for gaps).
public struct NettoSpan: Equatable, Sendable, Codable {
    public let start: Int
    public let end: Int
    public let kcal: Double

    public init(start: Int, end: Int, kcal: Double = 0) { self.start = start; self.end = end; self.kcal = kcal }
}

/// Netto burn for one calendar day. `total = resting + active + offset`; `heatRemoved` is NOT in the total.
public struct NettoDay: Equatable, Sendable {
    public let resting: Double
    public let active: Double
    public let heatRemoved: Double
    public let offset: Double
    /// Hours of the day span that had heart rate.
    public let coverageHours: Double
    /// Possible sauna/heat spans that are not (yet) confirmed; their active kcal is still in `active`.
    public let heatCandidates: [NettoSpan]
    /// Runs of at least `NettoBurn.gapMinSeconds` with no heart rate, inside the elapsed span.
    public let gaps: [NettoSpan]

    public var total: Double { resting + active + offset }
}

/// Netto: the fork's own burn estimate for the Energy screen. Pure math over 5-minute windows; the stored
/// `activeKcalEst` and `Calories.estimateDayEnergy` are deliberately left alone.
public enum NettoBurn {
    public static let windowSeconds = 300
    /// WHOOP's kcal/min curve fitted on the owner's sessions, minus WHOOP's floor: zero near 90.7 bpm.
    public static let slopePerBpm = 0.193
    public static let interceptKcalPerMin = 17.50
    /// Heart rate (bpm) at which the curve above reaches zero active kcal.
    public static var zeroBpm: Double { interceptKcalPerMin / slopePerBpm }
    /// A window at least this still earns no active kcal.
    public static let stillGate = 0.80
    /// Heat candidate: skin at least this warm (°C) while at least this still.
    public static let heatSkinC = 36.0
    public static let heatStillShare = 0.50
    public static let gapMinSeconds = 300

    /// Active kcal for one window from its mean HR; 0 without HR.
    public static func activeKcal(meanHR: Double?) -> Double {
        guard let hr = meanHR else { return 0 }
        return Double(windowSeconds) / 60.0 * max(0, slopePerBpm * hr - interceptKcalPerMin)
    }

    /// Active kcal one window credits: the HR curve, zero when the window was still.
    static func windowActiveKcal(_ w: NettoWindow) -> Double {
        if let s = w.stillShare, s >= stillGate { return 0 }
        return activeKcal(meanHR: w.meanHR)
    }

    public static func isHeatCandidate(_ w: NettoWindow) -> Bool {
        guard let t = w.skinMax, let s = w.stillShare else { return false }
        return t >= heatSkinC && s >= heatStillShare
    }

    /// Netto burn for one day, or nil when the span holds no heart rate at all (nothing to estimate from).
    /// - Parameters:
    ///   - dayStart: local midnight, unix seconds.
    ///   - spanSeconds: 86 400 (23/25 h on DST days) for a past day, the elapsed seconds for today.
    ///   - offsetPerDay: user calibration in kcal/day, scaled by `spanSeconds / 86 400`.
    ///   - confirmedHeat: spans the user confirmed as sauna/heat; active inside them becomes `heatRemoved`.
    ///   - dismissedHeat: spans the user said were not heat; they are never listed as candidates again.
    ///   - openEnded: today. A missing run at the end of the span is "not synced yet" (or not happened yet: the
    ///     span is floored to an hour just after midnight), not "strap off", so only gaps with data after them count.
    public static func day(dayStart: Int, spanSeconds: Int, windows: [NettoWindow], bmrPerDay: Double,
                           offsetPerDay: Double, confirmedHeat: [NettoSpan],
                           dismissedHeat: [NettoSpan] = [], openEnded: Bool = false) -> NettoDay? {
        let dayEnd = dayStart + spanSeconds
        var active = 0.0, removed = 0.0
        var hrSlots = Set<Int>()
        var cands: [NettoSpan] = []
        var open: (start: Int, end: Int, kcal: Double)?
        for w in windows.sorted(by: { $0.start < $1.start }) where w.start >= dayStart && w.start < dayEnd {
            if w.meanHR != nil { hrSlots.insert(w.start / windowSeconds) }
            let a = windowActiveKcal(w)
            let end = w.start + windowSeconds
            let candidate = isHeatCandidate(w)
            if candidate, let o = open, o.end == w.start {
                open = (o.start, end, o.kcal + a)
            } else if candidate {
                if let o = open { cands.append(NettoSpan(start: o.start, end: o.end, kcal: o.kcal)) }
                open = (w.start, end, a)
            }
            if !candidate, let o = open { cands.append(NettoSpan(start: o.start, end: o.end, kcal: o.kcal)); open = nil }
            if confirmedHeat.contains(where: { w.start < $0.end && end > $0.start }) { removed += a } else { active += a }
        }
        if let o = open { cands.append(NettoSpan(start: o.start, end: o.end, kcal: o.kcal)) }
        guard !hrSlots.isEmpty else { return nil }
        // A span that credited nothing (all windows at rest HR) is not worth a prompt.
        let unconfirmed = cands.filter { c in
            c.kcal >= 1 && !(confirmedHeat + dismissedHeat).contains(where: { c.start < $0.end && c.end > $0.start })
        }
        // Slots are counted inside the span only, so a half-elapsed slot at "now" does not overcount.
        let first = dayStart / windowSeconds, last = (dayEnd - 1) / windowSeconds
        var gaps: [NettoSpan] = []
        var runStart: Int?
        for slot in first...last + 1 {
            let missing = slot <= last && !hrSlots.contains(slot)
            if missing { if runStart == nil { runStart = slot } }
            else if let rs = runStart {
                if openEnded && slot > last { break }
                let s = max(dayStart, rs * windowSeconds), e = min(dayEnd, slot * windowSeconds)
                if e - s >= gapMinSeconds { gaps.append(NettoSpan(start: s, end: e)) }
                runStart = nil
            }
        }
        let hrHours = Double(hrSlots.filter { $0 >= first && $0 <= last }.count * windowSeconds) / 3600
        return NettoDay(resting: bmrPerDay * Double(spanSeconds) / 86_400, active: active, heatRemoved: removed,
                        offset: offsetPerDay * Double(spanSeconds) / 86_400,
                        coverageHours: min(hrHours, Double(spanSeconds) / 3600),
                        heatCandidates: unconfirmed, gaps: gaps)
    }
}

/// Netto: sauna rounds with a cool-down between them are one visit, asked about once.
public enum NettoHeatVisits {
    /// Candidate spans closer than this are the same visit.
    public static let maxGapSeconds = 20 * 60

    /// Merges spans whose gap is at most `maxGapSeconds` into one span (first start to last end, kcal summed).
    public static func group(_ spans: [NettoSpan], maxGap: Int = maxGapSeconds) -> [NettoSpan] {
        var out: [NettoSpan] = []
        for s in spans.sorted(by: { $0.start < $1.start }) {
            if let l = out.last, s.start - l.end <= maxGap {
                out[out.count - 1] = NettoSpan(start: l.start, end: max(l.end, s.end), kcal: l.kcal + s.kcal)
            } else { out.append(s) }
        }
        return out
    }
}
