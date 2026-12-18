import Foundation

/// Result of waiting for scoring to settle.
enum ScoringOutcome: Equatable {
    case scored(generation: Int)
    case unchanged
    case deferred
    case failed
}

/// Request state for the scoring pass: join waiters to an in-flight pass, collapse overlapping forced
/// requests into one follow-up, and keep the pass claimed until that follow-up also finishes.
struct ScoringRequestGate {
    enum PassResult: Equatable {
        case scored
        case unchanged
        case failed
    }

    enum PassCompletion: Equatable {
        case runFollowUp
        case settled(ScoringOutcome)
    }

    private(set) var computing = false
    private(set) var pendingForcedRescore = false
    private(set) var generation = 0

    private var waiters: [Int: (ScoringOutcome) -> Void] = [:]
    private var nextWaiterID = 0
    private var chainOutcome: ScoringOutcome?

    /// Take the pass claim when idle. Returns false when a pass is already in flight, queuing a
    /// follow-up when `force` is true.
    @discardableResult
    mutating func begin(force: Bool) -> Bool {
        if computing {
            if force { pendingForcedRescore = true }
            return false
        }
        computing = true
        chainOutcome = nil
        return true
    }

    /// Queue the single follow-up pass while a pass is in flight.
    mutating func queueFollowUp() {
        guard computing else { return }
        pendingForcedRescore = true
    }

    /// Register a waiter that resumes with the chain's settled outcome.
    mutating func addWaiter(_ handler: @escaping (ScoringOutcome) -> Void) {
        waiters[nextWaiterID] = handler
        nextWaiterID += 1
    }

    /// Record a finished pass. A queued follow-up keeps `computing` true and withholds settlement
    /// until the follow-up completes too.
    mutating func completePass(_ result: PassResult) -> PassCompletion {
        switch result {
        case .scored:
            generation += 1
            chainOutcome = .scored(generation: generation)
        case .unchanged:
            if chainOutcome == nil { chainOutcome = .unchanged }
        case .failed:
            chainOutcome = .failed
        }
        if pendingForcedRescore {
            pendingForcedRescore = false
            return .runFollowUp
        }
        computing = false
        let outcome = chainOutcome ?? .failed
        chainOutcome = nil
        let handlers = Array(waiters.values)
        waiters.removeAll()
        for handler in handlers { handler(outcome) }
        return .settled(outcome)
    }

    /// Map a scheduler result that did not run `work` to its scoring outcome.
    static func outcomeWhenNotStarted<Value>(_ result: RescoreRunResult<Value>) -> ScoringOutcome? {
        switch result {
        case .deferred:
            return .deferred
        case .skipped:
            return .unchanged
        case .ran:
            return nil
        }
    }
}
