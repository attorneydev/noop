import Foundation

/// When NOOP's Live HR banner (the Lock Screen / Dynamic Island Live Activity) is worth a push.
///
/// WHY THIS EXISTS. The banner is driven off the live heart-rate stream, which ticks about once a second while a
/// strap stays connected. Each push wakes the widget extension to re-render the Lock Screen and every Dynamic Island
/// presentation. The old rule pushed any change after 2 s and re-pushed an unchanged banner every 15 s, in the
/// foreground (where the banner cannot be seen) and for a 1 bpm wiggle in the background alike: roughly 600-1,200
/// pushes an hour at rest. Now the rate follows how closely the banner is being watched, in three tiers.
///
/// Pure and platform-free so `StrandTests` covers it: `StrandTests` runs on macOS and cannot exercise ActivityKit.
enum LiveHRBannerPushPolicy {

    enum Tier: Equatable {
        /// NOOP is on screen: its banner is hidden, so nothing is pushed.
        case foreground
        /// A recorded workout is running: as live as is practical.
        case workout
        /// Everything else in the background.
        case ambient
    }

    /// What a tier allows. `deadBand` is the smallest bpm move worth a push; `spacing` the shortest gap between
    /// pushes; `keepAlive` how long an unchanged banner may go unpushed; `staleAfter` the stale date each push carries.
    struct Rules: Equatable {
        let deadBand: Int
        let spacing: TimeInterval
        let keepAlive: TimeInterval
        let staleAfter: TimeInterval
    }

    static let workoutRules = Rules(deadBand: 1, spacing: 5, keepAlive: 15, staleAfter: 30)
    static let ambientRules = Rules(deadBand: 3, spacing: 20, keepAlive: 60, staleAfter: 120)

    /// The foreground has no pushes of its own; the banner it starts, and the push as it leaves, are ambient-fresh.
    static func rules(_ tier: Tier) -> Rules { tier == .workout ? workoutRules : ambientRules }

    static func tier(appActive: Bool, workoutRunning: Bool) -> Tier {
        appActive ? .foreground : (workoutRunning ? .workout : .ambient)
    }

    /// Whether to push now, in order:
    /// 1. nothing shown yet: push;
    /// 2. the number giving way to the dash, or coming back: push at once in every tier (a strap taken off the wrist
    ///    sends WRIST_OFF and then nothing, so no later tick would retry a push skipped for spacing);
    /// 3. `forced` (NOOP just left the screen, or the layout was edited): push, unless NOOP is on screen, where it
    ///    waits for the next time it is not;
    /// 4. foreground: no push;
    /// 5. under the tier's spacing: no push;
    /// 6. a slot other than the heart rate changed (`othersChanged`): push;
    /// 7. the heart rate moved by the dead-band: push;
    /// 8. otherwise only once the keep-alive has passed.
    static func due(tier: Tier, hasShown: Bool, shownBpm: Int?, nextBpm: Int?, othersChanged: Bool,
                    sinceLastPush: TimeInterval, forced: Bool = false) -> Bool {
        guard hasShown else { return true }
        if (shownBpm == nil) != (nextBpm == nil) { return true }
        if tier == .foreground { return false }
        if forced { return true }
        let r = rules(tier)
        guard sinceLastPush >= r.spacing else { return false }
        if othersChanged { return true }
        if let a = shownBpm, let b = nextBpm, abs(a - b) >= r.deadBand { return true }
        return sinceLastPush >= r.keepAlive
    }
}
