import Foundation
import WhoopStore

/// Netto: this week's activity counts by type (used by the Workouts breakdown).
enum NettoWeekCounts {
    /// Counts per sport (`WorkoutSource.sportKey`), most frequent first. A row overlapping an already counted row
    /// by more than half of the shorter one is the same session and is dropped; typed sports are counted before
    /// generic "Workout" / "Activity" rows, so the typed label survives.
    static func counts(_ rows: [WorkoutRow]) -> [(sport: String, count: Int)] {
        byKey(dedupedSessions(rows).sorted { $0.startTs < $1.startTs })   // oldest first: the first label seen names the sport
    }

    /// One session: `primary` is the row to open on tap, `shown` is that row with the group's missing fields filled in.
    struct Session {
        let primary: WorkoutRow
        let shown: WorkoutRow
    }

    /// Sport family for grouping: WHOOP / Hevy / Apple label one lift or stair session differently.
    static func family(_ sport: String) -> String {
        let k = WorkoutSource.sportKey(sport)
        if k.contains("strength") || k.contains("weightlift") || k == "lifting" { return "strength" }
        if k.contains("stair") { return "stairs" }
        return k
    }

    private static func generic(_ r: WorkoutRow) -> Bool { ["workout", "activity"].contains(WorkoutSource.sportKey(r.sport)) }

    // Display priority: on-device (manual / recomputed) > Hevy `lifting` (keeps its sets) > whoop import > apple-health.
    private static func rank(_ r: WorkoutRow) -> Int {
        switch WorkoutSource.classify(r.source) {
        case .manual, .detected: return 0
        case .lifting: return 1
        case .whoop, .activityFile: return 2
        case .apple: return 3
        }
    }

    /// One session per real workout: rows overlapping a group's primary by more than half of the shorter one, in
    /// the same sport family (generic "Workout" / "Activity" fits any), are one session. Fields the primary lacks
    /// (strain, kcal, HR, zones, distance, steps, typed sport) come from the next-best row. Newest first.
    /// Shared by `Repository.workoutRows` (Today, Workouts, week counts) so they all agree.
    static func sessions(_ rows: [WorkoutRow]) -> [Session] {
        var groups: [[WorkoutRow]] = []
        for r in rows.sorted(by: { (rank($0), $0.startTs) < (rank($1), $1.startTs) }) {
            let i = groups.firstIndex { g in
                let k = g[0]
                let overlap = min(k.endTs, r.endTs) - max(k.startTs, r.startTs)
                let shorter = max(1, min(k.endTs - k.startTs, r.endTs - r.startTs))
                return overlap > 0 && Double(overlap) > 0.5 * Double(shorter)
                    && (generic(k) || generic(r) || family(k.sport) == family(r.sport))
            }
            if let i { groups[i].append(r) } else { groups.append([r]) }
        }
        return groups.map { g in
            let p = g[0]
            let sport = generic(p) ? (g.first { !generic($0) }?.sport ?? p.sport) : p.sport
            let shown = WorkoutRow(
                startTs: p.startTs, endTs: p.endTs, sport: sport, source: p.source, durationS: p.durationS,
                energyKcal: g.lazy.compactMap(\.energyKcal).first, avgHr: g.lazy.compactMap(\.avgHr).first,
                maxHr: g.lazy.compactMap(\.maxHr).first, strain: g.lazy.compactMap(\.strain).first,
                distanceM: g.lazy.compactMap(\.distanceM).first, zonesJSON: g.lazy.compactMap(\.zonesJSON).first,
                notes: p.notes, steps: g.lazy.compactMap(\.steps).first)
            return Session(primary: p, shown: shown)
        }.sorted { $0.primary.startTs > $1.primary.startTs }
    }

    /// The `shown` rows of `sessions`, for callers that only count / sum.
    static func dedupedSessions(_ rows: [WorkoutRow]) -> [WorkoutRow] { sessions(rows).map(\.shown) }

    private static func byKey(_ kept: [WorkoutRow]) -> [(sport: String, count: Int)] {
        var order: [String] = []
        var acc: [String: (sport: String, count: Int)] = [:]
        for r in kept {
            let key = WorkoutSource.sportKey(r.sport)
            if acc[key] == nil { order.append(key); acc[key] = (r.sport, 0) }
            acc[key]?.count += 1
        }
        return order.compactMap { acc[$0] }.sorted { $0.count > $1.count }
    }
}
