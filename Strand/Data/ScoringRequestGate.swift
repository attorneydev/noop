import Foundation

/// Result of waiting for scoring to settle.
enum ScoringOutcome: Equatable {
    case scored(generation: Int)
    case unchanged
    case deferred
    case failed
}

/// Request state for the scoring pass: join waiters to an in-flight pass only when it covers their
/// window and preservation requirements, collapse follow-ups with merged requirements, and keep the
/// pass claimed until every queued follow-up finishes.
struct ScoringRequestGate {
    /// What a scoring request needs from a pass.
    struct Request: Equatable {
        var maxDays: Int
        var force: Bool
        var preserveUnscoredHistory: Bool

        /// True when a pass with these requirements satisfies `other`: its window, force and
        /// preservation are at least what `other` asked for.
        func satisfies(_ other: Request) -> Bool {
            maxDays >= other.maxDays
                && (force || !other.force)
                && (preserveUnscoredHistory || !other.preserveUnscoredHistory)
        }

        static func merged(_ a: Request, _ b: Request) -> Request {
            Request(maxDays: max(a.maxDays, b.maxDays),
                    force: a.force || b.force,
                    preserveUnscoredHistory: a.preserveUnscoredHistory || b.preserveUnscoredHistory)
        }
    }

    enum JoinDisposition: Equatable {
        case coveredByRunning
        case queuedFollowUp
    }

    enum PassResult: Equatable {
        case scored
        case unchanged
        case failed
    }

    enum PassCompletion: Equatable {
        case runFollowUp(Request)
        case settled(ScoringOutcome)
    }

    private struct Waiter {
        let request: Request
        let onPersisted: (() -> Void)?
        let handler: ((ScoringOutcome) -> Void)?
        var persistedNotified = false
    }

    private(set) var computing = false
    private(set) var generation = 0
    private(set) var activeRequest: Request?
    private(set) var pendingFollowUp: Request?

    private var waiters: [Int: Waiter] = [:]
    private var nextWaiterID = 0
    private var chainOutcome: ScoringOutcome?

    var hasPendingFollowUp: Bool { pendingFollowUp != nil }

    /// Take the pass claim when idle. Returns false when a pass is already in flight.
    @discardableResult
    mutating func begin(request: Request) -> Bool {
        if computing { return false }
        computing = true
        activeRequest = request
        pendingFollowUp = nil
        chainOutcome = nil
        return true
    }

    /// Admit a request into the running chain. A non-forced request the running pass covers joins it;
    /// anything else queues a follow-up with the merged requirements. Forced requests always need a new
    /// pass because the data they answer may have landed after the running pass started reading.
    @discardableResult
    mutating func join(_ request: Request) -> JoinDisposition {
        guard computing else { return .coveredByRunning }
        if !request.force, let active = activeRequest, active.satisfies(request) {
            return .coveredByRunning
        }
        enqueueFollowUp(request)
        return .queuedFollowUp
    }

    /// Queue the single follow-up pass while a pass is in flight.
    mutating func queueFollowUp() {
        guard computing, let active = activeRequest else { return }
        enqueueFollowUp(Request(maxDays: active.preserveUnscoredHistory ? 21 : active.maxDays,
                                force: true,
                                preserveUnscoredHistory: false))
    }

    private mutating func enqueueFollowUp(_ request: Request) {
        if let pending = pendingFollowUp {
            pendingFollowUp = Request.merged(pending, request)
        } else {
            pendingFollowUp = request
        }
    }

    /// Register a waiter with the request it needs, an optional action after the satisfying pass
    /// persists, and an optional outcome handler called when the chain settles.
    mutating func addWaiter(request: Request,
                            onPersisted: (() -> Void)? = nil,
                            handler: ((ScoringOutcome) -> Void)? = nil) {
        waiters[nextWaiterID] = Waiter(request: request, onPersisted: onPersisted, handler: handler)
        nextWaiterID += 1
    }

    /// Record a finished pass. A queued follow-up keeps `computing` true and withholds settlement
    /// until the follow-up completes too. Waiters whose request this pass satisfies have their
    /// `onPersisted` called once it persisted (and was not cancelled).
    mutating func completePass(_ result: PassResult, notifyPersisted: Bool = true) -> PassCompletion {
        switch result {
        case .scored:
            generation += 1
            chainOutcome = .scored(generation: generation)
        case .unchanged:
            if chainOutcome == nil { chainOutcome = .unchanged }
        case .failed:
            chainOutcome = .failed
        }
        if let completed = activeRequest {
            let persisted = result == .scored && notifyPersisted
            for id in waiters.keys.sorted() {
                guard var waiter = waiters[id], !waiter.persistedNotified,
                      completed.satisfies(waiter.request) else { continue }
                if persisted {
                    waiter.persistedNotified = true
                    waiters[id] = waiter
                    waiter.onPersisted?()
                }
            }
        }
        if let followUp = pendingFollowUp {
            pendingFollowUp = nil
            activeRequest = followUp
            return .runFollowUp(followUp)
        }
        computing = false
        activeRequest = nil
        let outcome = chainOutcome ?? .failed
        chainOutcome = nil
        let handlers = waiters.keys.sorted().compactMap { waiters[$0]?.handler }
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
