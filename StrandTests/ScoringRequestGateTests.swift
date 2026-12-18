import XCTest
@testable import Strand

/// Pure state-machine tests for `ScoringRequestGate`: overlapping requests, joined waiters with
/// per-request coverage, merged follow-ups, and per-waiter persistence callbacks.
final class ScoringRequestGateTests: XCTestCase {

    private final class OutcomeRecorder {
        var outcomes: [ScoringOutcome] = []
    }

    private func request(maxDays: Int = 21, force: Bool = true,
                         preserve: Bool = false) -> ScoringRequestGate.Request {
        ScoringRequestGate.Request(maxDays: maxDays, force: force,
                                   preserveUnscoredHistory: preserve)
    }

    /// Overlapping forced requests collapse to one follow-up, and the claim stays held across it.
    func testOverlappingForcedRequestsCollapseToOneFollowUp() {
        var gate = ScoringRequestGate()
        let forced = request()
        XCTAssertTrue(gate.begin(request: forced))
        XCTAssertTrue(gate.computing)

        for _ in 0..<5 {
            XCTAssertFalse(gate.begin(request: forced))
            XCTAssertEqual(gate.join(forced), .queuedFollowUp)
        }
        XCTAssertEqual(gate.pendingFollowUp, forced)

        XCTAssertEqual(gate.completePass(.scored), .runFollowUp(forced))
        XCTAssertEqual(gate.generation, 1)
        XCTAssertTrue(gate.computing, "computing must stay true between the pass and its follow-up")
        XCTAssertFalse(gate.hasPendingFollowUp, "the single follow-up is consumed before it runs")

        XCTAssertEqual(gate.completePass(.scored), .settled(.scored(generation: 2)))
        XCTAssertEqual(gate.generation, 2)
        XCTAssertFalse(gate.computing)
    }

    /// Waiters joined during a pass (including one that queued a follow-up) resume only after the
    /// follow-up settles, never in the gap between the two passes.
    func testWaitersResumeAfterFollowUpWithNoComputingGap() {
        let recorder = OutcomeRecorder()
        var gate = ScoringRequestGate()
        XCTAssertTrue(gate.begin(request: request(force: true)))

        gate.addWaiter(request: request(force: false)) { recorder.outcomes.append($0) }
        XCTAssertFalse(gate.begin(request: request(force: false)))
        XCTAssertEqual(gate.join(request(force: false)), .coveredByRunning)
        gate.addWaiter(request: request(force: false)) { recorder.outcomes.append($0) }

        XCTAssertFalse(gate.begin(request: request(force: true)))
        XCTAssertEqual(gate.join(request(force: true)), .queuedFollowUp)
        XCTAssertTrue(gate.hasPendingFollowUp)
        gate.addWaiter(request: request(force: true)) { recorder.outcomes.append($0) }

        XCTAssertEqual(gate.completePass(.scored), .runFollowUp(request(force: true)))
        XCTAssertTrue(gate.computing)
        XCTAssertTrue(recorder.outcomes.isEmpty, "waiters must wait for the queued follow-up")

        XCTAssertEqual(gate.completePass(.scored), .settled(.scored(generation: 2)))
        XCTAssertFalse(gate.computing)
        XCTAssertEqual(recorder.outcomes, Array(repeating: .scored(generation: 2), count: 3))
    }

    /// A short pass only coalesces requests it covers; longer or preservation-sensitive requests
    /// queue one merged follow-up, and each waiter's onPersisted runs after its satisfying pass.
    func testLongerRepairRequestQueuesMergedFollowUpAndCallsEveryWaiterOnPersisted() {
        var gate = ScoringRequestGate()
        var order: [String] = []
        let outcomes = OutcomeRecorder()
        let short = request(maxDays: 21, force: false, preserve: false)
        let longer = request(maxDays: 120, force: false, preserve: false)
        let repair = request(maxDays: 4000, force: false, preserve: true)

        XCTAssertTrue(gate.begin(request: short))
        gate.addWaiter(request: short, onPersisted: { order.append("short") }) {
            outcomes.outcomes.append($0)
        }

        XCTAssertEqual(gate.join(longer), .queuedFollowUp)
        XCTAssertEqual(gate.pendingFollowUp, longer)
        gate.addWaiter(request: longer, onPersisted: { order.append("longer") }) {
            outcomes.outcomes.append($0)
        }

        XCTAssertEqual(gate.join(repair), .queuedFollowUp)
        let merged = request(maxDays: 4000, force: false, preserve: true)
        XCTAssertEqual(gate.pendingFollowUp, merged, "the follow-up merges maxDays and preserve")
        gate.addWaiter(request: repair, onPersisted: { order.append("repair") }) {
            outcomes.outcomes.append($0)
        }

        XCTAssertEqual(gate.completePass(.scored), .runFollowUp(merged))
        XCTAssertEqual(order, ["short"], "only the waiter the first pass satisfied runs onPersisted yet")
        XCTAssertTrue(outcomes.outcomes.isEmpty, "all waiters settle after the follow-up")

        XCTAssertEqual(gate.completePass(.scored), .settled(.scored(generation: 2)))
        XCTAssertEqual(order, ["short", "longer", "repair"])
        XCTAssertEqual(outcomes.outcomes, Array(repeating: .scored(generation: 2), count: 3))
        XCTAssertFalse(gate.computing)
    }

    /// Preservation and window coverage: a forcing or larger/preserving request queues a follow-up;
    /// a smaller non-forced one is covered by the running pass.
    func testCoverageRespectsWindowForceAndPreserve() {
        var gate = ScoringRequestGate()
        let running = request(maxDays: 60, force: false, preserve: true)
        XCTAssertTrue(gate.begin(request: running))

        XCTAssertEqual(gate.join(request(maxDays: 21, force: false, preserve: false)),
                       .coveredByRunning)
        XCTAssertEqual(gate.join(request(maxDays: 21, force: false, preserve: true)),
                       .coveredByRunning)
        XCTAssertEqual(gate.join(request(maxDays: 120, force: false, preserve: false)),
                       .queuedFollowUp)
        XCTAssertEqual(gate.join(request(maxDays: 21, force: true, preserve: false)),
                       .queuedFollowUp)
        XCTAssertEqual(gate.pendingFollowUp,
                       request(maxDays: 120, force: true, preserve: false),
                       "queued follow-up ORs force/preserve and takes the max maxDays")

        var other = ScoringRequestGate()
        XCTAssertTrue(other.begin(request: request(maxDays: 21, force: false, preserve: false)))
        XCTAssertEqual(other.join(request(maxDays: 21, force: false, preserve: true)),
                       .queuedFollowUp, "a preserving request cannot join a non-preserving pass")
    }

    /// A skipped fingerprint pass settles `.unchanged` without bumping the generation.
    func testUnchangedPassSettlesUnchanged() {
        let recorder = OutcomeRecorder()
        var gate = ScoringRequestGate()
        let req = request(force: false)
        XCTAssertTrue(gate.begin(request: req))
        gate.addWaiter(request: req) { recorder.outcomes.append($0) }

        XCTAssertEqual(gate.completePass(.unchanged), .settled(.unchanged))
        XCTAssertEqual(gate.generation, 0)
        XCTAssertFalse(gate.computing)
        XCTAssertEqual(recorder.outcomes, [.unchanged])
    }

    /// A failed pass still releases the claim and settles waiters with `.failed`.
    func testFailedPassSettlesFailed() {
        let recorder = OutcomeRecorder()
        var gate = ScoringRequestGate()
        let req = request(force: true)
        XCTAssertTrue(gate.begin(request: req))
        gate.addWaiter(request: req) { recorder.outcomes.append($0) }

        XCTAssertEqual(gate.completePass(.failed), .settled(.failed))
        XCTAssertFalse(gate.computing)
        XCTAssertEqual(recorder.outcomes, [.failed])
    }

    /// onPersisted is never called for an unchanged/failed pass or a cancelled scored pass.
    func testOnPersistedOnlyRunsAfterPersistedScoredPass() {
        var order: [String] = []
        var gate = ScoringRequestGate()
        let req = request(force: true)
        XCTAssertTrue(gate.begin(request: req))
        gate.addWaiter(request: req, onPersisted: { order.append("persisted") })
        XCTAssertEqual(gate.completePass(.failed), .settled(.failed))
        XCTAssertTrue(order.isEmpty)

        var cancelled = ScoringRequestGate()
        XCTAssertTrue(cancelled.begin(request: req))
        cancelled.addWaiter(request: req, onPersisted: { order.append("cancelled") })
        XCTAssertEqual(cancelled.completePass(.scored, notifyPersisted: false),
                       .settled(.scored(generation: 1)))
        XCTAssertTrue(order.isEmpty)
    }

    /// A scheduler deferral maps to `.deferred`; a skipped backstop maps to `.unchanged`.
    func testDeferralReturnsDeferredOutcome() {
        XCTAssertEqual(ScoringRequestGate.outcomeWhenNotStarted(RescoreRunResult<Void>.deferred), .deferred)
        XCTAssertEqual(ScoringRequestGate.outcomeWhenNotStarted(RescoreRunResult<Void>.skipped), .unchanged)
        XCTAssertNil(ScoringRequestGate.outcomeWhenNotStarted(RescoreRunResult<Void>.ran(())))
    }
}
