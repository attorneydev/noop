import XCTest
@testable import Strand

/// `StrapSyncWaiters` bookkeeping and the pure exit-reason → outcome mapping behind
/// `BLEManager.requestSyncAndWait`. No CoreBluetooth or store required.
final class StrapSyncOutcomeTests: XCTestCase {
    func testSingleResume() {
        var waiters = StrapSyncWaiters()
        XCTAssertTrue(waiters.begin())
        var outcomes: [StrapSyncOutcome] = []
        let registration = waiters.register { outcomes.append($0) }
        XCTAssertTrue(registration.joined)

        XCTAssertEqual(waiters.finish(.completed(rowsPersisted: 3)), 1)
        XCTAssertEqual(outcomes, [.completed(rowsPersisted: 3)])

        // A second finish or a late timeout must not resume the same waiter again.
        XCTAssertEqual(waiters.finish(.failed), 0)
        XCTAssertFalse(waiters.timeout(registration.id))
        XCTAssertEqual(outcomes, [.completed(rowsPersisted: 3)])
    }

    func testJoinInFlightBurstResumesWhenBurstEnds() {
        var waiters = StrapSyncWaiters()
        XCTAssertTrue(waiters.begin())
        var first: [StrapSyncOutcome] = []
        var joined: [StrapSyncOutcome] = []
        let a = waiters.register { first.append($0) }
        let b = waiters.register { joined.append($0) }
        XCTAssertTrue(a.joined)
        XCTAssertTrue(b.joined)
        XCTAssertTrue(first.isEmpty)
        XCTAssertTrue(joined.isEmpty)

        XCTAssertEqual(waiters.finish(.completed(rowsPersisted: 12)), 2)
        XCTAssertEqual(first, [.completed(rowsPersisted: 12)])
        XCTAssertEqual(joined, [.completed(rowsPersisted: 12)])
    }

    func testRegisterBeforeBurstReportsNotJoined() {
        var waiters = StrapSyncWaiters()
        let registration = waiters.register { _ in }
        XCTAssertFalse(registration.joined)
        XCTAssertTrue(waiters.begin())
    }

    func testTimeoutResumesOnceAndLateBurstEndIsIgnored() {
        var waiters = StrapSyncWaiters()
        XCTAssertTrue(waiters.begin())
        var outcomes: [StrapSyncOutcome] = []
        let registration = waiters.register { outcomes.append($0) }

        XCTAssertTrue(waiters.timeout(registration.id))
        XCTAssertEqual(outcomes, [.timedOut])
        XCTAssertFalse(waiters.timeout(registration.id))
        XCTAssertEqual(waiters.finish(.failed), 0)
        XCTAssertEqual(outcomes, [.timedOut])
    }

    func testDisconnectMidBurstResolvesNotConnected() {
        var waiters = StrapSyncWaiters()
        XCTAssertTrue(waiters.begin())
        var outcomes: [StrapSyncOutcome] = []
        _ = waiters.register { outcomes.append($0) }

        XCTAssertEqual(waiters.finish(.notConnected), 1)
        XCTAssertEqual(outcomes, [.notConnected])
        XCTAssertFalse(waiters.isRunning)
    }

    func testEmptyHistoryResolvesNothingNew() {
        XCTAssertEqual(BLEManager.syncBurstOutcome(reason: "HISTORY_COMPLETE", rowsPersisted: 0), .nothingNew)
        XCTAssertEqual(BLEManager.syncBurstOutcome(reason: "HISTORY_COMPLETE", rowsPersisted: 4),
                       .completed(rowsPersisted: 4))
        XCTAssertEqual(BLEManager.syncBurstOutcome(reason: "HISTORY_COMPLETE", rowsPersisted: 4,
                                                   persistStalled: true), .failed)
        XCTAssertEqual(BLEManager.syncBurstOutcome(reason: "HISTORY_COMPLETE", rowsPersisted: 0,
                                                   persistStalled: true), .failed)
        XCTAssertEqual(BLEManager.syncBurstOutcome(reason: "timeout", rowsPersisted: 0), .timedOut)
        XCTAssertEqual(BLEManager.syncBurstOutcome(reason: "aborted by user", rowsPersisted: 0), .failed)

        var waiters = StrapSyncWaiters()
        XCTAssertTrue(waiters.begin())
        var outcomes: [StrapSyncOutcome] = []
        _ = waiters.register { outcomes.append($0) }
        XCTAssertEqual(waiters.finish(.nothingNew), 1)
        XCTAssertEqual(outcomes, [.nothingNew])
    }
}
