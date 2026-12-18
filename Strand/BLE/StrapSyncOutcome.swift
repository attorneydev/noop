import Foundation

/// Terminal result of a manual strap-sync request, for callers that need to wait for the offload
/// to actually finish before refreshing derived data.
public enum StrapSyncOutcome: Equatable {
    /// The burst ended after persisting this many rows.
    case completed(rowsPersisted: Int)
    /// The burst completed cleanly but persisted no new rows.
    case nothingNew
    /// No strap link was ready to accept the request.
    case notConnected
    /// A burst was already in flight when the request was made.
    case alreadyRunning
    /// The caller stopped waiting before the burst ended.
    case timedOut
    /// The request was refused or the burst ended without a usable result.
    case failed
}

/// Pure waiter bookkeeping for `BLEManager.requestSyncAndWait`. One offload burst runs at a time;
/// a request arriving mid-burst joins it. Every waiter resolves exactly once, either on burst end
/// or on its own timeout. Kept free of CoreBluetooth and continuations so it is unit-testable.
struct StrapSyncWaiters {
    typealias Resume = (StrapSyncOutcome) -> Void

    private var nextID: Int = 0
    private var running: Bool = false
    private var waiters: [Int: Resume] = [:]

    var isRunning: Bool { running }

    /// Register a waiter for the active burst (or the next one). The returned flag reports whether
    /// a burst was already in progress when it joined.
    mutating func register(_ resume: @escaping Resume) -> (id: Int, joined: Bool) {
        nextID &+= 1
        let id = nextID
        waiters[id] = resume
        return (id, running)
    }

    /// Mark a burst as running. Returns false when one is already in progress.
    @discardableResult
    mutating func begin() -> Bool {
        guard !running else { return false }
        running = true
        return true
    }

    /// End the active burst and resume every pending waiter with `outcome`.
    @discardableResult
    mutating func finish(_ outcome: StrapSyncOutcome) -> Int {
        running = false
        let pending = waiters
        waiters.removeAll()
        for resume in pending.values { resume(outcome) }
        return pending.count
    }

    /// Resolve one waiter with `.timedOut` if it is still pending. Returns false once it has
    /// already resolved, so a late timeout can never resume a continuation twice.
    @discardableResult
    mutating func timeout(_ id: Int) -> Bool {
        guard let resume = waiters.removeValue(forKey: id) else { return false }
        resume(.timedOut)
        return true
    }

    /// Drop a pending waiter without resuming it.
    @discardableResult
    mutating func cancel(_ id: Int) -> Bool {
        waiters.removeValue(forKey: id) != nil
    }
}
