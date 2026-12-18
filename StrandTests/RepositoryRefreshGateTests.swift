import XCTest
@testable import Strand

/// Pure join/supersede generation rules for `Repository.refreshAndWait`.
final class RepositoryRefreshGateTests: XCTestCase {

    func testPublishBumpsGenerationOncePerActualPublish() {
        var gate = RepositoryRefreshGate()
        XCTAssertEqual(gate.publishedGeneration, 0)

        let first = gate.begin()
        XCTAssertEqual(gate.publish(token: first), 1)
        XCTAssertEqual(gate.finish(token: first), 1)
        XCTAssertEqual(gate.publishedGeneration, 1)

        let second = gate.begin()
        XCTAssertEqual(gate.publish(token: second), 2)
        XCTAssertEqual(gate.finish(token: second), 2)
        XCTAssertEqual(gate.publishedGeneration, 2)
    }

    func testUnchangedRefreshReturnsCurrentGenerationWithoutBumping() {
        var gate = RepositoryRefreshGate()
        let first = gate.begin()
        _ = gate.publish(token: first)
        _ = gate.finish(token: first)

        let unchanged = gate.begin()
        XCTAssertNil(gate.publish(token: unchanged))
        XCTAssertEqual(gate.finish(token: unchanged), 1)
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
        XCTAssertEqual(gate.finish(token: winner), 1,
                       "waiters from the superseded call receive the winning generation")
        XCTAssertEqual(gate.publishedGeneration, 1)
    }

    func testWinnerThatChangesNothingStillSettlesSupersededCallers() {
        var gate = RepositoryRefreshGate()
        let older = gate.begin()
        let winner = gate.begin()
        XCTAssertNil(gate.finish(token: older))
        XCTAssertEqual(gate.finish(token: winner), 0,
                       "waiters settle with the still-current generation when the winner published nothing")
        XCTAssertEqual(gate.publishedGeneration, 0)
    }
}
