import Foundation

/// Pure ordering state for `Repository.refresh` / `refreshAndWait`.
///
/// A new refresh invocation supersedes any older one that is still in flight: only the latest token may
/// publish. Waiters carry the minimum token that may settle them and are resolved when the winning
/// invocation finishes, with the generation that is actually published (or the previous generation when
/// the winner changed nothing). Keeping this state free of continuations lets `StrandTests` pin
/// join/supersede behaviour.
struct RepositoryRefreshGate {
    /// The most recently claimed refresh token. Older tokens are stale and must not publish.
    private(set) var latestToken = 0
    /// Monotonic count of refreshes that actually published a changed snapshot.
    private(set) var publishedGeneration = 0
    /// Token currently owning the latest refresh, nil once it has finished.
    private(set) var inFlightToken: Int?
    /// Waiters keyed by id, holding the minimum refresh token that may resume them.
    private var waiterMinTokens: [Int: Int] = [:]
    private var nextWaiterID = 0

    /// Generation and waiter ids settled by a finishing refresh.
    struct Settlement: Equatable {
        let generation: Int
        let waiterIDs: [Int]
    }

    /// Claim a new refresh token synchronously, superseding any older in-flight token.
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

    /// Register a waiter that only a refresh with token >= `minToken` may settle.
    mutating func addWaiter(minToken: Int) -> Int {
        let id = nextWaiterID
        nextWaiterID += 1
        waiterMinTokens[id] = minToken
        return id
    }

    /// Finish `token`. When `token` is the winner, returns the published generation and every waiter
    /// whose minimum token is <= `token`; waiters for newer tokens stay pending. Returns nil when
    /// `token` was superseded (its waiters stay with the newer token).
    mutating func finish(token: Int) -> Settlement? {
        guard isCurrent(token) else { return nil }
        inFlightToken = nil
        let settled = waiterMinTokens.filter { $0.value <= token }.map(\.key).sorted()
        for id in settled { waiterMinTokens.removeValue(forKey: id) }
        return Settlement(generation: publishedGeneration, waiterIDs: settled)
    }
}
