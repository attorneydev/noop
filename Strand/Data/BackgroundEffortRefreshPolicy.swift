import Foundation

/// Whether the light today-only Effort refresh may run while NOOP is in the background with the strap
/// streaming. At most once per five minutes, and never while an offload or a full re-score is running.
///
/// Pure and platform-free so `StrandTests` covers it; the controller that calls it is iOS-only.
enum BackgroundEffortRefreshPolicy {

    static let interval: TimeInterval = 300

    static func shouldRefresh(isBackground: Bool, connected: Bool, streaming: Bool,
                              strapSyncing: Bool, rescoreRunning: Bool,
                              lastRefreshAt: Date?, now: Date = Date()) -> Bool {
        guard isBackground, connected, streaming else { return false }
        guard !strapSyncing, !rescoreRunning else { return false }
        if let last = lastRefreshAt {
            let age = now.timeIntervalSince(last)
            // A negative age is a wall clock that moved backwards; keep refreshing rather than freeze.
            if age >= 0, age < interval { return false }
        }
        return true
    }
}
