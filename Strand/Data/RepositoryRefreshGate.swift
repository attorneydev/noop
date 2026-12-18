import Foundation

/// Pure ordering state for `Repository.refresh` / `refreshAndWait`.
///
/// A new refresh invocation supersedes any older one that is still in flight: only the latest token may
/// publish. Waiters that joined an older invocation are resolved when the winning invocation finishes,
/// with the generation that is actually published (or the previous generation when the winner changed
/// nothing). Keeping this state free of continuations lets `StrandTests` pin join/supersede behaviour.
struct RepositoryRefreshGate {
    /// The most recently started refresh token. Older tokens are stale and must not publish.
    private(set) var latestToken = 0
    /// Monotonic count of refreshes that actually published a changed snapshot.
    private(set) var publishedGeneration = 0
    /// Token currently owning the latest refresh, nil once it has finished.
    private(set) var inFlightToken: Int?

    /// Start a new refresh invocation, superseding any older in-flight token.
    mutating func begin() -> Int {
        latestToken &+= 1
        inFlightToken = latestToken
        return latestToken
    }

    /// True when `token` is still the latest refresh and may publish.
    func isCurrent(_ token: Int) -> Bool {
        token == latestToken
    }

    /// Record an actual publish for `token`; returns the new generation, or nil when superseded.
    mutating func publish(token: Int) -> Int? {
        guard isCurrent(token) else { return nil }
        publishedGeneration &+= 1
        return publishedGeneration
    }

    /// Finish `token`. Returns the generation that waiting callers should observe when this token is the
    /// winner, or nil when it was superseded (its waiters stay with the newer token).
    mutating func finish(token: Int) -> Int? {
        guard isCurrent(token) else { return nil }
        inFlightToken = nil
        return publishedGeneration
    }
}
