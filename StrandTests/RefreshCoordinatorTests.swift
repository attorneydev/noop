import XCTest
@testable import Strand

@MainActor
final class RefreshCoordinatorTests: XCTestCase {

    // MARK: - Pure join/follow-up gate

    func testForegroundAndPullOverlapJoinsInFlightRun() {
        var gate = RefreshRunGate()
        XCTAssertEqual(gate.admit(needsStrapSync: RefreshCoordinator.Reason.foreground.needsStrapSync),
                       .startRun)
        XCTAssertEqual(gate.admit(needsStrapSync: RefreshCoordinator.Reason.pull.needsStrapSync),
                       .joinRun)
        XCTAssertFalse(gate.followUpQueued)
    }

    func testPullAfterStrapStepQueuesExactlyOneFollowUp() {
        var gate = RefreshRunGate()
        XCTAssertEqual(gate.admit(needsStrapSync: true), .startRun)
        gate.markStrapStepPassed()

        XCTAssertEqual(gate.admit(needsStrapSync: true), .queueFollowUp)
        XCTAssertEqual(gate.admit(needsStrapSync: true), .queueFollowUp)
        XCTAssertTrue(gate.followUpQueued)

        // The first finish keeps the chain active for the single follow-up and must not settle yet.
        XCTAssertTrue(gate.finishRun(repositoryGeneration: 4))
        XCTAssertNil(gate.settledGeneration)
        XCTAssertTrue(gate.isRunning)
        XCTAssertFalse(gate.followUpQueued)
        XCTAssertFalse(gate.hasPassedStrapStep)

        // No second follow-up was queued, so the follow-up settles the chain.
        XCTAssertFalse(gate.finishRun(repositoryGeneration: 5))
        XCTAssertEqual(gate.settledGeneration, 5)
        XCTAssertFalse(gate.isRunning)
    }

    func testPostOffloadRunDoesNotNeedAStrapSync() {
        XCTAssertFalse(RefreshCoordinator.Reason.afterOffload.needsStrapSync)
        XCTAssertTrue(RefreshCoordinator.Reason.foreground.needsStrapSync)
        XCTAssertTrue(RefreshCoordinator.Reason.pull.needsStrapSync)
    }

    // MARK: - Coordinator completion

    func testNotConnectedStrapStillCompletesTheRun() async {
        let coordinator = RefreshCoordinator()
        var events: [String] = []
        coordinator.isStrapConnected = { false }
        coordinator.requestStrapSync = { _ in
            events.append("strap")
            return .failed
        }
        coordinator.isHealthAuthorized = { false }
        coordinator.score = { _ in
            events.append("score")
            return .unchanged
        }
        coordinator.refreshRepository = {
            events.append("refresh")
            return 7
        }

        let outcome = await coordinator.refresh(reason: .foreground)

        XCTAssertEqual(outcome.strap, .notConnected)
        XCTAssertEqual(outcome.health, .notAuthorized)
        XCTAssertEqual(outcome.scoring, .unchanged)
        XCTAssertEqual(outcome.repositoryGeneration, 7)
        XCTAssertEqual(coordinator.settledGeneration, 7)
        XCTAssertEqual(coordinator.phase, .idle)
        XCTAssertEqual(coordinator.lastOutcome, outcome)
        XCTAssertEqual(events, ["score", "refresh"], "a missing strap skips only the strap step")
    }

    func testFailedStrapStillCompletesTheRun() async {
        let coordinator = RefreshCoordinator()
        var events: [String] = []
        coordinator.isStrapConnected = { true }
        coordinator.requestStrapSync = { reason in
            XCTAssertEqual(reason, .foreground)
            if case .foreground = reason.backfillTrigger {} else {
                XCTFail("foreground must keep the foreground throttle")
            }
            events.append("strap")
            return .failed
        }
        coordinator.isHealthAuthorized = { false }
        coordinator.score = { _ in
            events.append("score")
            return .deferred
        }
        coordinator.refreshRepository = {
            events.append("refresh")
            return 9
        }

        let outcome = await coordinator.refresh(reason: .foreground)

        XCTAssertEqual(outcome.strap, .failed)
        XCTAssertEqual(outcome.scoring, .deferred)
        XCTAssertTrue(outcome.scoringDeferred)
        XCTAssertEqual(coordinator.settledGeneration, 9)
        XCTAssertEqual(coordinator.phase, .idle)
        XCTAssertEqual(events, ["strap", "score", "refresh"])
    }

    func testSettledGenerationOnlyAdvancesWhenRunCompletes() async {
        let coordinator = RefreshCoordinator()
        coordinator.isStrapConnected = { false }
        coordinator.isHealthAuthorized = { false }
        let box = ContinuationBox()
        coordinator.score = { _ in
            await withCheckedContinuation { continuation in
                box.continuation = continuation
            }
        }
        coordinator.refreshRepository = { 11 }

        let task = Task { await coordinator.refresh(reason: .pull) }
        while box.continuation == nil { await Task.yield() }

        XCTAssertEqual(coordinator.settledGeneration, 0, "an in-flight run must not settle early")
        XCTAssertEqual(coordinator.phase, .calculating)

        box.continuation?.resume(returning: .scored(generation: 1))
        let outcome = await task.value

        XCTAssertEqual(outcome.repositoryGeneration, 11)
        XCTAssertEqual(coordinator.settledGeneration, 11)
        XCTAssertEqual(coordinator.phase, .idle)
    }

    private final class ContinuationBox {
        var continuation: CheckedContinuation<ScoringOutcome, Never>?
    }
}
