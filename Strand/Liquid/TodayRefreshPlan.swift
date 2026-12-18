import Foundation

/// Pure presentation and loading bookkeeping for Liquid Today: the single status line driven by the
/// coordinated refresh phase, the stale-result guard, and the read-window bounds.
enum TodayRefreshPlan {
    /// The line shown while the coordinator is running that phase; nil when idle.
    static func phaseMessage(for phase: RefreshCoordinator.Phase) -> String? {
        switch phase {
        case .idle: return nil
        case .syncingStrap: return String(localized: "Syncing strap…")
        case .readingHealth: return String(localized: "Reading Health…")
        case .calculating: return String(localized: "Calculating…")
        case .updatingDashboard: return String(localized: "Updating…")
        }
    }

    /// The honest one-line result after a coordinator run, never "Done" while scoring is deferred.
    static func outcomeMessage(for outcome: RefreshOutcome) -> String {
        if outcome.scoringDeferred { return String(localized: "Calculating continues in the background") }
        if outcome.strapNotConnected { return String(localized: "Strap not connected") }
        return String(localized: "Up to date")
    }

    static func isUpToDate(_ outcome: RefreshOutcome) -> Bool {
        !outcome.scoringDeferred && !outcome.strapNotConnected
    }

    /// The one line under Today's header: the active phase, else an independent strap backfill, else the
    /// brief run result.
    static func statusText(phase: RefreshCoordinator.Phase,
                           lastOutcome: RefreshOutcome?,
                           strapBackfilling: Bool = false,
                           showsOutcome: Bool = true,
                           backfillText: String? = nil) -> String? {
        if let active = phaseMessage(for: phase) { return active }
        if strapBackfilling {
            return backfillText ?? String(localized: "Catching up on strap data…")
        }
        guard showsOutcome, let lastOutcome else { return nil }
        return outcomeMessage(for: lastOutcome)
    }

    /// A result is publishable only while both the loader key and the settled repository generation it
    /// started from are still current.
    static func isCurrent(capturedKey: String, currentKey: String,
                          capturedGeneration: Int, currentGeneration: Int) -> Bool {
        capturedKey == currentKey && capturedGeneration == currentGeneration
    }

    /// Trailing days needed for exact-window reads of the selected logical day (its day-cycle markers,
    /// workout window and sleep blocks), with boundary margin.
    static func dayWindowLookbackDays(selectedDayOffset: Int) -> Int {
        max(0, selectedDayOffset) + 3
    }

    /// Trailing days needed for the selected day's 30-day Key Metrics spark window plus the 2-day carry
    /// tail, with boundary margin.
    static func seriesLookbackDays(selectedDayOffset: Int) -> Int {
        max(0, selectedDayOffset) + 32
    }

    /// Maximum raw HR rows a per-device query can return in `[from, to]`: the store holds at most one
    /// sample per second, so bounding the limit to the window keeps every sample without asking for 200k.
    static func hrSampleLimit(from: Int, to: Int) -> Int {
        min(200_000, max(1, to - from + 1))
    }
}
