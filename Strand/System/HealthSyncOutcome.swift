import Foundation

/// Outcome of an awaited Apple Health sync (`HealthKitBridge.syncAndWait`).
///
/// Shared rather than nested in the iOS-only bridge so callers in shared code can switch on it.
enum HealthSyncOutcome: Equatable {
    /// The pass read Health data and wrote it to the store.
    case imported
    /// The pass completed successfully but had no Health data in its window to import.
    case unchanged
    /// Apple Health is not authorized, so no read/write pass could run.
    case notAuthorized
    /// A read, write, or store step failed; `lastError` carries the detail.
    case failed
}
