import Foundation
import Combine

/// What one coordinated refresh run did, step by step. Every field is reported rather than folded
/// into a bare "done": the UI can say "strap not connected" or "calculating continues in background"
/// from the same outcome the coordinator awaited.
struct RefreshOutcome: Equatable {
    let reason: RefreshCoordinator.Reason
    /// The strap sync result; nil when the run did not attempt one (a post-offload run).
    let strap: StrapSyncOutcome?
    /// The Apple Health result; `.notAuthorized` when the step was skipped.
    let health: HealthSyncOutcome
    /// The scoring result; `.deferred` means background work continues and was not waited on.
    let scoring: ScoringOutcome
    /// The Repository published generation the run's final refresh settled on.
    let repositoryGeneration: Int

    var strapNotConnected: Bool { strap == .notConnected }
    var scoringDeferred: Bool { scoring == .deferred }
}

/// Pure join/follow-up bookkeeping for `RefreshCoordinator`.
///
/// One run is active at a time. Callers that arrive while it runs join its chain; a caller that
/// needs a strap sync and arrives after the active run already passed its strap step queues at
/// most one follow-up run for that chain. Settlement is recorded only when the last run completes.
struct RefreshRunGate {
    enum Admission: Equatable {
        /// No run is active: start one.
        case startRun
        /// Wait for the active run (its strap step has not passed or the caller does not need one).
        case joinRun
        /// Wait for the active chain; one follow-up run is queued behind it.
        case queueFollowUp
    }

    private(set) var isRunning = false
    private(set) var hasPassedStrapStep = false
    private(set) var followUpQueued = false
    /// Repository generation the last completed chain settled on; nil until a run completes.
    private(set) var settledGeneration: Int?

    /// Admit a refresh request. `needsStrapSync` is the new request's requirement.
    mutating func admit(needsStrapSync: Bool) -> Admission {
        if !isRunning {
            isRunning = true
            hasPassedStrapStep = false
            followUpQueued = false
            return .startRun
        }
        if needsStrapSync && hasPassedStrapStep {
            followUpQueued = true
            return .queueFollowUp
        }
        return .joinRun
    }

    /// The active run is past its strap step; later strap-needing requests need a follow-up.
    mutating func markStrapStepPassed() {
        guard isRunning else { return }
        hasPassedStrapStep = true
    }

    /// Called when a run finishes. Returns true when a queued follow-up must run next (keeping the
    /// chain active); false when the chain is complete and `settledGeneration` was recorded.
    mutating func finishRun(repositoryGeneration: Int) -> Bool {
        guard isRunning else { return false }
        if followUpQueued {
            followUpQueued = false
            hasPassedStrapStep = false
            return true
        }
        isRunning = false
        hasPassedStrapStep = false
        settledGeneration = repositoryGeneration
        return false
    }
}

/// The app's one refresh pipeline. Every trigger (launch, foreground, pull-to-refresh, post-offload)
/// requests a run through `refresh(reason:)`; overlapping requests share one awaitable chain and one
/// published status instead of each running their own sync/Health/scoring/refresh steps.
///
/// Steps run in order: strap sync (skipped when disconnected or for a post-offload run, bounded by
/// ~90 s and keeping the trigger's existing BLE throttle), Health sync (skipped when unauthorized,
/// bounded by a timeout), scoring via `analyzeRecentAndWait` (its own terminal outcome — a deferred
/// pass is reported, not waited on), then `repo.refreshAndWait()`. Only when the chain completes
/// does `settledGeneration` advance and `phase` return to `.idle`.
@MainActor
final class RefreshCoordinator: ObservableObject {
    enum Reason: Equatable {
        case launch
        case foreground
        case pull
        case afterOffload

        /// A post-offload run follows its own completed offload, so it does not request another.
        var needsStrapSync: Bool { self != .afterOffload }

        /// Only foreground, launch and manual pulls read Apple Health; a strap BLE offload only
        /// needs to score the newly landed strap data (write-back runs separately after offload).
        var needsHealthSync: Bool { self != .afterOffload }

        /// Only an explicit user pull queues a follow-up chain when a refresh is already past its
        /// strap step; automatic launch/foreground triggers join the in-flight chain instead of
        /// back-to-back chaining (e.g. launch + initial scenePhase firing milliseconds apart).
        var queuesFollowUpAfterStrapStep: Bool { self == .pull }

        /// The BLE gate matching the trigger's existing throttle semantics.
        var backfillTrigger: BackfillTrigger {
            switch self {
            case .foreground, .launch: return .foreground
            case .pull: return .manual
            case .afterOffload: return .foreground   // never requested; keeps the switch total
            }
        }
    }

    enum Phase: Equatable {
        case idle
        case syncingStrap
        case readingHealth
        case calculating
        case updatingDashboard
    }

    static let strapSyncTimeout: TimeInterval = 90
    static let healthSyncTimeout: TimeInterval = 45
    static let repositoryRefreshTimeout: TimeInterval = 60

    @Published private(set) var phase: Phase = .idle
    /// The Repository published generation the last completed chain settled on.
    @Published private(set) var settledGeneration: Int = 0
    @Published private(set) var lastOutcome: RefreshOutcome?

    /// Injected by `AppModel` and the app roots so the coordinator stays free of BLE, HealthKit and
    /// store details (shared code reaches iOS-only HealthKit through the closure). Defaults are
    /// inert for tests and non-iOS builds.
    var isStrapConnected: @MainActor () -> Bool = { false }
    var requestStrapSync: @MainActor (Reason) async -> StrapSyncOutcome = { _ in .notConnected }
    var isHealthAuthorized: @MainActor () -> Bool = { false }
    var syncHealth: @MainActor (Reason) async -> HealthSyncOutcome = { _ in .notAuthorized }
    var score: @MainActor (Reason) async -> ScoringOutcome = { _ in .unchanged }
    var refreshRepository: @MainActor () async -> Int = { 0 }

    private var gate = RefreshRunGate()
    private var waiters: [Int: CheckedContinuation<RefreshOutcome, Never>] = [:]
    private var nextWaiterID = 0
    private var followUpReason: Reason?

    /// Request one coordinated refresh. Overlapping calls join the active chain and return its final
    /// outcome; a manual pull that arrives after the strap step passed queues one follow-up.
    func refresh(reason: Reason) async -> RefreshOutcome {
        switch gate.admit(needsStrapSync: reason.queuesFollowUpAfterStrapStep) {
        case .startRun:
            return await runChain(firstReason: reason)
        case .joinRun:
            return await waitForChain()
        case .queueFollowUp:
            queueFollowUp(reason)
            return await waitForChain()
        }
    }

    private func waitForChain() async -> RefreshOutcome {
        await withCheckedContinuation { continuation in
            let id = nextWaiterID
            nextWaiterID &+= 1
            waiters[id] = continuation
        }
    }

    /// Collapse overlapping follow-up asks into the single queued follow-up run, keeping the
    /// strongest reason (a manual pull outranks a throttled foreground).
    private func queueFollowUp(_ reason: Reason) {
        if let existing = followUpReason {
            followUpReason = Self.stronger(existing, reason)
        } else {
            followUpReason = reason
        }
    }

    private static func stronger(_ a: Reason, _ b: Reason) -> Reason {
        func rank(_ reason: Reason) -> Int {
            switch reason {
            case .pull: return 3
            case .foreground: return 2
            case .launch: return 1
            case .afterOffload: return 0
            }
        }
        return rank(a) >= rank(b) ? a : b
    }

    private func runChain(firstReason: Reason) async -> RefreshOutcome {
        var reason = firstReason
        while true {
            let outcome = await runOnce(reason: reason)
            if gate.finishRun(repositoryGeneration: outcome.repositoryGeneration) {
                reason = followUpReason ?? reason
                followUpReason = nil
                continue
            }
            settledGeneration = outcome.repositoryGeneration
            lastOutcome = outcome
            phase = .idle
            let pending = waiters
            waiters.removeAll()
            for continuation in pending.values { continuation.resume(returning: outcome) }
            return outcome
        }
    }

    private func runOnce(reason: Reason) async -> RefreshOutcome {
        // 1. Strap sync: skip disconnected or post-offload runs; bound the wait, never the offload.
        var strapOutcome: StrapSyncOutcome?
        if reason.needsStrapSync {
            if isStrapConnected() {
                phase = .syncingStrap
                strapOutcome = await withTimeout(seconds: Self.strapSyncTimeout,
                                                 fallback: .timedOut) {
                    await self.requestStrapSync(reason)
                }
            } else {
                strapOutcome = .notConnected
            }
        }
        gate.markStrapStepPassed()

        // 2. Health sync: skip unauthorized or post-offload runs; a stalled HealthKit pass is bounded by a timeout.
        var healthOutcome: HealthSyncOutcome = .notAuthorized
        if reason.needsHealthSync, isHealthAuthorized() {
            phase = .readingHealth
            healthOutcome = await withTimeout(seconds: Self.healthSyncTimeout,
                                              fallback: .failed) {
                await self.syncHealth(reason)
            }
        }

        // 3. Scoring: analyzeRecentAndWait has its own terminal outcome (and reports a deferred
        // pass immediately instead of waiting on background work).
        phase = .calculating
        let scoringOutcome = await score(reason)

        // 4. Dashboard publication: wait for the winning refresh, bounded so a stall cannot hang
        // the coordinator forever; a timed-out refresh leaves settledGeneration where it was.
        phase = .updatingDashboard
        let fallbackGeneration = settledGeneration
        let generation = await withTimeout(seconds: Self.repositoryRefreshTimeout,
                                           fallback: fallbackGeneration) {
            await self.refreshRepository()
        }
        return RefreshOutcome(reason: reason, strap: strapOutcome, health: healthOutcome,
                              scoring: scoringOutcome, repositoryGeneration: generation)
    }
}

/// Runs `operation` and returns its value, or `fallback` if it does not finish within `seconds`.
/// The timed-out operation is left to finish on its own; the timeout only bounds the wait.
@MainActor
private func withTimeout<T>(seconds: TimeInterval,
                            fallback: T,
                            operation: @escaping @MainActor () async -> T) async -> T {
    await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
        let gate = TimeoutGate(continuation)
        let timer = Task { @MainActor in
            let nanos = UInt64(min(max(0, seconds), 86_400) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            gate.resume(fallback)
        }
        Task { @MainActor in
            let value = await operation()
            timer.cancel()
            gate.resume(value)
        }
    }
}

/// Resumes a timeout continuation exactly once, whichever of the operation or the timer wins.
private final class TimeoutGate<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?

    init(_ continuation: CheckedContinuation<T, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: T) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}
