import XCTest
@testable import Strand

/// Pure join/supersede generation rules for `Repository.refreshAndWait`.
final class RepositoryRefreshGateTests: XCTestCase {

    func testPublishBumpsGenerationOncePerActualPublish() {
        var gate = RepositoryRefreshGate()
        XCTAssertEqual(gate.publishedGeneration, 0)

        let first = gate.begin()
        XCTAssertEqual(gate.publish(token: first), 1)
        XCTAssertEqual(gate.finish(token: first)?.generation, 1)
        XCTAssertEqual(gate.publishedGeneration, 1)

        let second = gate.begin()
        XCTAssertEqual(gate.publish(token: second), 2)
        XCTAssertEqual(gate.finish(token: second)?.generation, 2)
        XCTAssertEqual(gate.publishedGeneration, 2)
    }

    func testUnchangedRefreshReturnsCurrentGenerationWithoutBumping() {
        var gate = RepositoryRefreshGate()
        let first = gate.begin()
        _ = gate.publish(token: first)
        _ = gate.finish(token: first)

        let unchanged = gate.begin()
        // An unchanged refresh skips `publish`; finishing still settles with the current generation.
        XCTAssertEqual(gate.finish(token: unchanged)?.generation, 1)
        XCTAssertEqual(gate.publishedGeneration, 1)
    }

    func testSupersededRefreshCannotPublishAndCallerGetsWinningGeneration() {
        var gate = RepositoryRefreshGate()
        let older = gate.begin()
        let winner = gate.begin()
        XCTAssertFalse(gate.isCurrent(older))
        XCTAssertTrue(gate.isCurrent(winner))

        XCTAssertNil(gate.publish(token: older))
        XCTAssertNil(gate.finish(token: older), "a superseded token must not resolve waiters")

        XCTAssertEqual(gate.publish(token: winner), 1)
        XCTAssertEqual(gate.finish(token: winner)?.generation, 1,
                       "waiters from the superseded call receive the winning generation")
        XCTAssertEqual(gate.publishedGeneration, 1)
    }

    func testWinnerThatChangesNothingStillSettlesSupersededCallers() {
        var gate = RepositoryRefreshGate()
        let older = gate.begin()
        let winner = gate.begin()
        XCTAssertNil(gate.finish(token: older))
        XCTAssertEqual(gate.finish(token: winner)?.generation, 0,
                       "waiters settle with the still-current generation when the winner published nothing")
        XCTAssertEqual(gate.publishedGeneration, 0)
    }

    func testWaitersAreSettledByWinningTokenAndStayPendingForNewerTokens() {
        var gate = RepositoryRefreshGate()
        let older = gate.begin()
        let olderWaiter = gate.addWaiter(minToken: older)
        let winner = gate.begin()
        let winnerWaiter = gate.addWaiter(minToken: winner)

        // The older token is superseded: it must not drain either waiter.
        XCTAssertNil(gate.finish(token: older))

        let settlement = gate.finish(token: winner)
        XCTAssertEqual(settlement?.generation, 0)
        XCTAssertEqual(settlement?.waiterIDs, [olderWaiter, winnerWaiter],
                       "a refresh at or above each waiter's minimum token settles it")
    }

    func testWaiterForALaterTokenIsNotSettledByAnEarlierFinish() {
        var gate = RepositoryRefreshGate()
        let first = gate.begin()
        let futureWaiter = gate.addWaiter(minToken: first + 1)

        let firstSettlement = gate.finish(token: first)
        XCTAssertEqual(firstSettlement?.waiterIDs, [],
                       "an earlier token must not resume a waiter awaiting a later refresh")

        let next = gate.begin()
        _ = gate.publish(token: next)
        let nextSettlement = gate.finish(token: next)
        XCTAssertEqual(nextSettlement?.generation, 1)
        XCTAssertEqual(nextSettlement?.waiterIDs, [futureWaiter])
    }
}
