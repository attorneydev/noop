import Foundation
import WhoopStore

/// Netto: this week's activity counts by type (used by the Workouts breakdown).
enum NettoWeekCounts {
    /// Counts per sport (`WorkoutSource.sportKey`), most frequent first. A row overlapping an already counted row
    /// by more than half of the shorter one is the same session and is dropped; typed sports are counted before
    /// generic "Workout" / "Activity" rows, so the typed label survives.
    static func counts(_ rows: [WorkoutRow]) -> [(sport: String, count: Int)] {
        byKey(dedupedSessions(rows))
    }

    /// One row per session: a row overlapping an already kept row by more than half of the shorter one is dropped,
    /// typed sports before generic "Workout" / "Activity" ones. Shared with the Workouts breakdown so both agree.
    static func dedupedSessions(_ rows: [WorkoutRow]) -> [WorkoutRow] {
        func generic(_ r: WorkoutRow) -> Bool { ["workout", "activity"].contains(WorkoutSource.sportKey(r.sport)) }
        var kept: [WorkoutRow] = []
        for r in rows.sorted(by: { (generic($0) ? 1 : 0, $0.startTs) < (generic($1) ? 1 : 0, $1.startTs) }) {
            let dup = kept.contains { k in
                let overlap = min(k.endTs, r.endTs) - max(k.startTs, r.startTs)
                let shorter = max(1, min(k.endTs - k.startTs, r.endTs - r.startTs))
                return overlap > 0 && Double(overlap) > 0.5 * Double(shorter)
            }
            if !dup { kept.append(r) }
        }
        return kept
    }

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
