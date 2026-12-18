import Foundation

/// Whether an Apple Health observer wake can stand down because a sync that completed AFTER the wake
/// arrived already covered its day window.
///
/// A wake that arrives after the last sync completed cannot be covered by that sync: the sample that
/// woke us landed later, so skipping would drop it (a fresh food log, for instance). The old age-only
/// coalesce skipped in that direction too. Pure so `StrandTests` covers it without HealthKit.
enum HealthObserverWakePolicy {

    static let coalesceWindow: TimeInterval = 15 * 60

    static func shouldCoalesce(wakeAt: Date, lastSync: Date?, lastSyncDays: Int,
                               windowDays: Int, now: Date = Date()) -> Bool {
        guard let lastSync, lastSync >= wakeAt else { return false }
        let age = now.timeIntervalSince(lastSync)
        guard age >= 0, age < coalesceWindow else { return false }
        return windowDays <= lastSyncDays
    }
}
