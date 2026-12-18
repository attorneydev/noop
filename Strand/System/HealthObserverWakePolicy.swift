import Foundation

/// Whether an Apple Health observer wake can stand down because a successful sync's reads covered its
/// day window and reached at least the wake time.
///
/// Completion time alone is not coverage: `sync` captures its query cutoff before reading, so a pass
/// that started just before a wake can finish after it without ever reading the sample that woke us.
/// The cutoff must be at/after the wake. Pure so `StrandTests` covers it without HealthKit.
enum HealthObserverWakePolicy {

    static let coalesceWindow: TimeInterval = 15 * 60

    static func shouldCoalesce(wakeAt: Date, lastSync: Date?, lastSyncCutoff: Date?,
                               lastSyncDays: Int, windowDays: Int, now: Date = Date()) -> Bool {
        guard let lastSync, lastSync >= wakeAt,
              let lastSyncCutoff, lastSyncCutoff >= wakeAt else { return false }
        let age = now.timeIntervalSince(lastSync)
        guard age >= 0, age < coalesceWindow else { return false }
        return windowDays <= lastSyncDays
    }
}
