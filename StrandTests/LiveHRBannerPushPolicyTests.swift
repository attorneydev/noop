import XCTest
@testable import Strand

/// When the Live HR banner is pushed: three tiers (foreground none, workout 1 bpm / 5 s / 15 s, ambient 3 bpm / 20 s /
/// 60 s), the number-to-dash edge in all of them, and a forced push as NOOP leaves the screen.
final class LiveHRBannerPushPolicyTests: XCTestCase {

    private typealias P = LiveHRBannerPushPolicy

    private func due(_ tier: P.Tier, shown: Int? = 62, next: Int? = 62, others: Bool = false, since: TimeInterval,
                     hasShown: Bool = true, forced: Bool = false) -> Bool {
        P.due(tier: tier, hasShown: hasShown, shownBpm: shown, nextBpm: next, othersChanged: others,
              sinceLastPush: since, forced: forced)
    }

    func testTheFirstPushAlwaysGoesOut() {
        for tier in [P.Tier.foreground, .workout, .ambient] {
            XCTAssertTrue(due(tier, since: 0, hasShown: false), "\(tier)")
        }
    }

    func testTheForegroundNeverPushesExceptTheDashEdge() {
        for since: TimeInterval in [0, 5, 20, 60, 600] {
            XCTAssertFalse(due(.foreground, next: 90, others: true, since: since, forced: true), "\(since) s")
        }
        XCTAssertTrue(due(.foreground, next: nil, since: 0))
        XCTAssertTrue(due(.foreground, shown: nil, next: 70, since: 0))
    }

    func testAmbientIgnoresATwoBpmMoveAndPushesThreeAfterTwentySeconds() {
        XCTAssertFalse(due(.ambient, next: 64, since: 30))
        XCTAssertFalse(due(.ambient, next: 65, since: 19))
        XCTAssertTrue(due(.ambient, next: 65, since: 20))
        XCTAssertTrue(due(.ambient, next: 59, since: 20))
    }

    func testAmbientKeepsAliveAtSixtySeconds() {
        XCTAssertFalse(due(.ambient, since: 59))
        XCTAssertTrue(due(.ambient, since: 60))
    }

    func testAWorkoutPushesAOneBpmMoveAfterFiveSeconds() {
        XCTAssertFalse(due(.workout, next: 63, since: 4.9))
        XCTAssertTrue(due(.workout, next: 63, since: 5))
        XCTAssertFalse(due(.workout, since: 14))
        XCTAssertTrue(due(.workout, since: 15))
    }

    func testASlowSlotChangeWaitsForTheSpacingThenPushesInTheBackgroundTiers() {
        for (tier, spacing) in [(P.Tier.ambient, 20.0), (.workout, 5.0)] {
            XCTAssertFalse(due(tier, others: true, since: spacing - 0.1), "\(tier)")
            XCTAssertTrue(due(tier, others: true, since: spacing), "\(tier)")
        }
    }

    /// WRIST_OFF is followed by silence, so a dash held back for spacing would never be retried.
    func testTheDashEdgeBypassesTheSpacingInEveryTier() {
        for tier in [P.Tier.foreground, .workout, .ambient] {
            XCTAssertTrue(due(tier, shown: 91, next: nil, since: 0), "number -> dash, \(tier)")
            XCTAssertTrue(due(tier, shown: nil, next: 91, since: 0), "dash -> number, \(tier)")
            XCTAssertFalse(P.due(tier: tier, hasShown: true, shownBpm: nil, nextBpm: nil, othersChanged: true,
                                 sinceLastPush: 0.5), "dash held, other slot changed, \(tier)")
        }
    }

    func testAForcedPushGoesOutInTheBackgroundDespiteSpacing() {
        XCTAssertTrue(due(.ambient, since: 0, forced: true))
        XCTAssertTrue(due(.workout, since: 0, forced: true))
    }

    func testTierFollowsTheScreenAndTheWorkout() {
        XCTAssertEqual(P.tier(appActive: true, workoutRunning: true), .foreground)
        XCTAssertEqual(P.tier(appActive: false, workoutRunning: true), .workout)
        XCTAssertEqual(P.tier(appActive: false, workoutRunning: false), .ambient)
        XCTAssertEqual(P.rules(.workout).staleAfter, 30)
        XCTAssertEqual(P.rules(.ambient).staleAfter, 120)
        XCTAssertEqual(P.rules(.foreground).staleAfter, 120)
    }

    /// An hour of a steady reading in the background: one push a minute (was 240 at the old keep-alive).
    func testAnHourOfASteadyAmbientReadingIsOnePushAMinute() {
        var lastPush = -TimeInterval.infinity
        var pushes = 0
        for second in 0..<3600 {
            let now = TimeInterval(second)
            if due(.ambient, since: now - lastPush, hasShown: lastPush > -.infinity) { pushes += 1; lastPush = now }
        }
        XCTAssertEqual(pushes, 60)
    }

    /// Before / after on a resting hour whose bpm drifts 56...64: the old rule pushed every change after 2 s (and an
    /// unchanged banner every 15 s); now only a 3 bpm move after 20 s, or the keep-alive, goes out.
    func testADriftingAmbientHourIsAFractionOfTheOldRate() {
        var shown = 60, lastPush = -TimeInterval.infinity, pushes = 0
        var oldShown = 60, oldLast = -TimeInterval.infinity, oldPushes = 0
        for second in 0..<3600 {
            let now = TimeInterval(second)
            let bpm = 60 + Int((sin(Double(second) / 40) * 4).rounded())
            if now - oldLast > 2, bpm != oldShown || now - oldLast >= 15 { oldPushes += 1; oldLast = now; oldShown = bpm }
            if due(.ambient, shown: shown, next: bpm, since: now - lastPush, hasShown: lastPush > -.infinity) {
                pushes += 1; lastPush = now; shown = bpm
            }
        }
        XCTAssertLessThan(pushes, oldPushes / 2)
        XCTAssertLessThanOrEqual(pushes, 180)
    }
}
