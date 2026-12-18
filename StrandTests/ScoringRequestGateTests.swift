import XCTest
@testable import Strand

/// Pure state-machine tests for `ScoringRequestGate`: overlapping requests, joined waiters, and the
/// single follow-up that must complete before settlement without dropping the `computing` claim.
final class ScoringRequestGateTests: XCTestCase {

    private final class OutcomeRecorder {
        var outcomes: [ScoringOutcome] = []
    }

    /// Overlapping forced requests collapse to one follow-up, and the claim stays held across it.
    func testOverlappingForcedRequestsCollapseToOneFollowUp() {
        var gate = ScoringRequestGate()
        XCTAssertTrue(gate.begin(force: true))
        XCTAssertTrue(gate.computing)

        for _ in 0..<5 { XCTAssertFalse(gate.begin(force: true)) }
        XCTAssertTrue(gate.pendingForcedRescore)

        XCTAssertEqual(gate.completePass(.scored), .runFollowUp)
        XCTAssertEqual(gate.generation, 1)
        XCTAssertTrue(gate.computing, "computing must stay true between the pass and its follow-up")
        XCTAssertFalse(gate.pendingForcedRescore, "the single follow-up is consumed before it runs")

        XCTAssertEqual(gate.completePass(.scored), .settled(.scored(generation: 2)))
        XCTAssertEqual(gate.generation, 2)
        XCTAssertFalse(gate.computing)
    }

    /// Waiters joined during a pass (including one that queued a follow-up) resume only after the
    /// follow-up settles, never in the gap between the two passes.
    func testWaitersResumeAfterFollowUpWithNoComputingGap() {
        let recorder = OutcomeRecorder()
        var gate = ScoringRequestGate()
        XCTAssertTrue(gate.begin(force: true))

        gate.addWaiter { recorder.outcomes.append($0) }   // non-forced join
        XCTAssertFalse(gate.begin(force: false))
        gate.addWaiter { recorder.outcomes.append($0) }   // another non-forced join

        XCTAssertFalse(gate.begin(force: true))           // forced waiter queues the follow-up
        XCTAssertTrue(gate.pendingForcedRescore)
        gate.addWaiter { recorder.outcomes.append($0) }

        XCTAssertEqual(gate.completePass(.scored), .runFollowUp)
        XCTAssertTrue(gate.computing)
        XCTAssertTrue(recorder.outcomes.isEmpty, "waiters must wait for the queued follow-up")

        XCTAssertEqual(gate.completePass(.scored), .settled(.scored(generation: 2)))
        XCTAssertFalse(gate.computing)
        XCTAssertEqual(recorder.outcomes, Array(repeating: .scored(generation: 2), count: 3))
    }

    /// A skipped fingerprint pass settles `.unchanged` without bumping the generation.
    func testUnchangedPassSettlesUnchanged() {
        let recorder = OutcomeRecorder()
        var gate = ScoringRequestGate()
        XCTAssertTrue(gate.begin(force: false))
        gate.addWaiter { recorder.outcomes.append($0) }

        XCTAssertEqual(gate.completePass(.unchanged), .settled(.unchanged))
        XCTAssertEqual(gate.generation, 0)
        XCTAssertFalse(gate.computing)
        XCTAssertEqual(recorder.outcomes, [.unchanged])
    }

    /// A failed pass still releases the claim and settles waiters with `.failed`.
    func testFailedPassSettlesFailed() {
        let recorder = OutcomeRecorder()
        var gate = ScoringRequestGate()
        XCTAssertTrue(gate.begin(force: true))
        gate.addWaiter { recorder.outcomes.append($0) }

        XCTAssertEqual(gate.completePass(.failed), .settled(.failed))
        XCTAssertFalse(gate.computing)
        XCTAssertEqual(recorder.outcomes, [.failed])
    }

    /// A scheduler deferral maps to `.deferred`; a skipped backstop maps to `.unchanged`.
    func testDeferralReturnsDeferredOutcome() {
        XCTAssertEqual(ScoringRequestGate.outcomeWhenNotStarted(RescoreRunResult<Void>.deferred), .deferred)
        XCTAssertEqual(ScoringRequestGate.outcomeWhenNotStarted(RescoreRunResult<Void>.skipped), .unchanged)
        XCTAssertNil(ScoringRequestGate.outcomeWhenNotStarted(RescoreRunResult<Void>.ran(())))
    }
}
