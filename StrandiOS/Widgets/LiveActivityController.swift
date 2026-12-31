#if os(iOS)
import Foundation
import ActivityKit
import Combine
import UIKit
import StrandAnalytics

/// Starts, updates, and ends the live-HR Live Activity on the Lock Screen and in the Dynamic Island: the heart rate
/// while the strap measures it, the dash while it does not. It follows the strap from process start (`follow`).
@MainActor
final class LiveActivityController {
    private var activity: Activity<NOOPActivityAttributes>?
    /// What the banner reads — the live heart rate, the link, the day's values — set once by `follow`.
    private weak var model: AppModel?
    /// Whether the Lift Log banner is on screen, which the heart rate banner makes room for.
    private var standsAside: () -> Bool = { false }
    private var cancellables: Set<AnyCancellable> = []
    private var lastPush: Date = .distantPast
    /// What the banner was last pushed with, so an unchanged banner is not pushed again
    /// (`LiveHRBannerPushPolicy`). Nil until this controller pushes, and again once it ends the activity.
    private var shownState: NOOPActivityAttributes.ContentState?
    /// Cached `ActivityAuthorizationInfo` — `update` runs at ~1 Hz off the live HR stream, and
    /// instantiating this system bridge per tick is needless allocation. ActivityKit's auth status
    /// only changes via Settings, so caching for the controller's lifetime is safe.
    private let authInfo = ActivityAuthorizationInfo()
    /// Synchronous gate against concurrent `Activity.request` calls. The `else` branch below is
    /// re-entered while the first request is still in flight (it hasn't assigned `self.activity`
    /// yet), so without this guard two close-together HR samples could both fire `Activity.request`
    /// and create duplicate Live Activities.
    private var isStarting = false
    /// When the banner being fed was started, for iOS's eight-hour limit (`LiveHRBannerLifecycle.renewAfter`). Kept in
    /// the defaults with the banner's id, because a banner outlives the run that started it. Nil when unknown.
    private var startedAt: Date?
    private static let startedKey = "liveActivity.hr.startedAt"
    /// An end is in flight, so the ticks that arrive meanwhile neither end it again nor log it twice.
    private var isEnding = false
    /// iOS refused a start, and it was logged: once, not on every tick while NOOP is on screen.
    private var refusalLogged = false
    /// Banners NOOP has asked iOS to remove (`removeLeftovers`), so a tick that arrives before iOS has dropped one from
    /// its list neither asks again nor logs it twice.
    private var removing: Set<String> = []
    /// The slow values the slots read (steps, calories, net energy, vitals, the three gauges), resolved by the SAME
    /// `TodayValues` Today uses so the banner cannot disagree with it. Loaded off the heart-rate path (`loadSlowIfDue`)
    /// and dropped once their day is not today's.
    private var slow: (day: String, values: TodayValues.Snapshot)?
    private var slowLoadedAt: Date = .distantPast
    private var slowLoadedSeq = -1
    private var slowLoadedIntakeSeq = -1
    private var dayCheckedAt: Date = .distantPast
    /// Last background today-only Effort refresh started, and whether one is still in flight.
    private var lastEffortRefreshAt: Date?
    private var effortRefreshRunning = false
    private static let slowEvery: TimeInterval = 300
    /// A rescore (a sync landing) reloads sooner than `slowEvery`, but never more often than this.
    private static let slowFloor: TimeInterval = 30
    /// The 7 / 30-day nets, read hourly and only while a slot shows one: each is a month of energy rows.
    private var periods: (week: EnergySummary, month: EnergySummary)?
    private var periodsLoadedAt: Date = .distantPast
    private static let periodsEvery: TimeInterval = 3600
    /// A push is owed that no tick would otherwise make: NOOP just left the screen (its banner is now visible, and
    /// was not pushed to while on screen), or the layout was edited. Cleared by the push.
    private var needsPush = false
    /// Pushes since `pushWindowStart`, logged once an hour so the real rate can be read off the strap log.
    private var pushCount = 0
    private var pushWindowStart = Date()

    /// Follow the strap from process start, not from a screen. iOS starts NOOP in the background — the strap
    /// reconnecting, a sync, the Sync Strap shortcut — and a process started that way need not build any screen (the
    /// shortcut's never does), while a banner the previous run left on the Lock Screen is there to be picked up and
    /// fed from the first reading. Called once, from the app's `init`, like the Lift Log's own resume.
    func follow(_ model: AppModel, standsAside: @escaping () -> Bool) {
        self.model = model
        self.standsAside = standsAside
        // Refreshed once a change has landed, never from inside it (`LiveHRBannerInputs`). AppModel's median (`bpm`)
        // is an input in its own right: it moves on the R-R alone, and a clear that reached it that way refreshed
        // nothing, so the banner kept the last number until iOS's stale date drew the dash.
        LiveHRBannerInputs.settled([model.live.$heartRate.map { _ in () }.eraseToAnyPublisher(),
                                    model.live.$connected.map { _ in () }.eraseToAnyPublisher(),
                                    model.liveBPM.$value.map { _ in () }.eraseToAnyPublisher()])
            .sink { [weak self] in self?.refreshBanner() }
            .store(in: &cancellables)
        // The switch is the one way to be rid of the banner, so it acts at once — not at the next heart-rate tick,
        // which a strap off the wrist may not send for hours.
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .map { _ in Self.prefsKey() }
            .prepend(Self.prefsKey())
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                // A new layout or unit pushes at once (the next time NOOP is off screen), and reloads what it needs.
                self?.needsPush = true
                self?.slowLoadedAt = .distantPast
                self?.refreshBanner()
            }
            .store(in: &cancellables)
        // The banner is not pushed to while NOOP is on screen, so it is stale on the Lock Screen at the moment it
        // can be seen again: one push as NOOP leaves. `applicationState` still reads active inside this
        // notification, hence the explicit flag.
        NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
            .sink { [weak self] _ in
                self?.needsPush = true
                self?.refreshBanner(appActive: false)
            }
            .store(in: &cancellables)
    }

    /// What changes the banner besides the live values: the switch, the Effort scale, the weight unit, the layout.
    private static func prefsKey() -> String {
        let d = UserDefaults.standard
        return "\(UnitPrefs.liveActivityEnabled())|\(d.string(forKey: UnitPrefs.effortScaleKey) ?? "")|"
            + "\(d.string(forKey: UnitPrefs.systemKey) ?? "")|\(LiveBannerPrefs.signature(d))"
    }

    /// NOOP came on screen, the only time iOS lets it start the banner: offered now rather than at the next heart-rate
    /// change, which a strap off the wrist may not bring for a long while. Said by the caller, from the scene phase,
    /// because `applicationState` can still read inactive while the scene turns active.
    func appBecameActive() {
        refreshBanner(appActive: true)
    }

    /// What the banner reads: the live heart rate and link per tick, everything else from `slow` (`TodayValues`, the
    /// same resolver Today uses). Cheap per tick: two defaults reads and a slot build.
    private func refreshBanner(appActive: Bool? = nil) {
        guard let model else { return }
        logPushCountIfDue(at: Date())
        let connected = model.live.connected
        let layout = LiveBannerPrefs.slots()
        let foreground = appActive ?? (UIApplication.shared.applicationState == .active)
        loadSlowIfDue(model, needsPeriods: layout.metrics.contains { $0 == .netEnergyWeek || $0 == .netEnergyMonth })
        refreshBackgroundEffortIfDue(model, isBackground: !foreground)
        let d = UserDefaults.standard
        let imperial = UnitSystem(rawValue: d.string(forKey: UnitPrefs.systemKey) ?? "") == .imperial
        dropSlowOnANewDay()
        let v = slow?.values
        let values = LiveBannerValues(
            bpm: connected ? (model.bpm ?? model.live.heartRate) : nil,
            effort: v?.effort, charge: v?.charge, rest: v?.rest, steps: v?.steps, calories: v?.calories,
            netKcal: v?.netKcal, hrv: v?.hrv, restingHr: v?.restingHr, respiratory: v?.respiratory,
            netWeekText: TodayValues.periodText(periods?.week, imperial: imperial),
            netMonthText: TodayValues.periodText(periods?.month, imperial: imperial),
            effortScale: UnitPrefs.resolveEffortScale(d.string(forKey: UnitPrefs.effortScaleKey) ?? ""),
            netPeriodUnit: UnitFormatter.massUnit(imperial ? .imperial : .metric))
        let slots = LiveBannerSlots.build(values: values, metrics: layout.metrics).map {
            NOOPActivityAttributes.ContentState.Slot(id: $0.id, symbol: $0.symbol, value: $0.value, tint: $0.tint.rawValue,
                                                     ring: $0.ring, label: $0.label)
        }
        update(bpm: values.bpm, connected: connected, standsAside: standsAside(),
               appActive: foreground, slots: slots, rows: layout.rows)
    }

    /// Keeps the stored Effort of the current day moving while NOOP runs in the background with the
    /// strap streaming, at most once per `BackgroundEffortRefreshPolicy.interval` and never during an
    /// offload or a full re-score. A changed strain bumps `repo.refreshSeq`, which reloads the slow values.
    private func refreshBackgroundEffortIfDue(_ model: AppModel, isBackground: Bool) {
        let now = Date()
        guard !effortRefreshRunning,
              BackgroundEffortRefreshPolicy.shouldRefresh(
                isBackground: isBackground,
                connected: model.live.connected,
                streaming: model.live.heartRate != nil,
                strapSyncing: model.live.backfilling,
                rescoreRunning: model.intelligence.computing,
                lastRefreshAt: lastEffortRefreshAt, now: now) else { return }
        lastEffortRefreshAt = now
        effortRefreshRunning = true
        Task { [weak self, weak model] in
            defer { self?.effortRefreshRunning = false }
            guard let model else { return }
            await model.intelligence.refreshTodayStrain()
        }
    }

    /// The slow values belong to one day: once it is not today's (the rollover), drop them and read again. Checked
    /// twice a minute, not per tick: the day keys format dates.
    private func dropSlowOnANewDay() {
        let now = Date()
        guard let slow, now.timeIntervalSince(dayCheckedAt) >= 30 else { return }
        dayCheckedAt = now
        if slow.day != Repository.logicalDayKey(now), slow.day != Repository.localDayKey(now) {
            self.slow = nil
            slowLoadedAt = .distantPast
        }
    }

    /// Reads the slow values in the background every `slowEvery` (sooner after a rescore, `slowFloor`) and the 7 / 30-day
    /// nets hourly; a change reaches the banner through `refreshBanner`, so the push policy applies.
    private func loadSlowIfDue(_ model: AppModel, needsPeriods: Bool) {
        let now = Date(), age = now.timeIntervalSince(slowLoadedAt)
        let seqMoved = model.repo.refreshSeq != slowLoadedSeq
            || model.repo.energyIntakeSeq != slowLoadedIntakeSeq
        let rescored = seqMoved && age >= Self.slowFloor
        let wantsPeriods = needsPeriods && now.timeIntervalSince(periodsLoadedAt) >= Self.periodsEvery
        guard age >= Self.slowEvery || rescored || wantsPeriods else { return }
        slowLoadedAt = now
        slowLoadedSeq = model.repo.refreshSeq
        slowLoadedIntakeSeq = model.repo.energyIntakeSeq
        if wantsPeriods { periodsLoadedAt = now }
        Task { [weak self, weak model] in
            guard let model else { return }
            let profile = model.profile.userProfile
            let day = TodayValues.dayKey(model.repo)
            let values = await TodayValues.snapshot(repo: model.repo, profile: profile)
            let p = wantsPeriods ? await model.repo.energyPeriodSummaries(profile: profile) : nil
            guard let self else { return }
            let previous = self.slow
            let changed = previous?.values != values || previous?.day != day
                || (p != nil && (self.periods?.week != p?.week || self.periods?.month != p?.month))
            self.slow = (day, values)
            if let p { self.periods = (p.week, p.month) }
            if changed {
                if let previous, previous.values != values {
                    let names = TodayValues.changedFieldNames(from: previous.values, to: values)
                    if !names.isEmpty { self.log("slow values changed: \(names.joined(separator: ", "))") }
                }
                self.refreshBanner()
            }
        }
    }

    /// Drive the activity from the latest live values (`LiveHRBannerLifecycle` decides start / push / end). Starts
    /// only in the foreground (`appActive`), with the strap CONNECTED (the live link, not the sticky "paired" flag),
    /// before a heart rate arrives if need be; a running banner shows the dash through a dropped link or a strap
    /// that is not measuring, and ends only when its switch is off or the Lift Log banner takes the screen
    /// (`standsAside`). Pushed when what it shows changes, and often enough to stay fresh (`LiveHRBannerPushPolicy`,
    /// `staleAfter`).
    private func update(bpm: Int?, connected: Bool, standsAside: Bool, appActive: Bool,
                        slots: [NOOPActivityAttributes.ContentState.Slot], rows: Int) {
        guard authInfo.areActivitiesEnabled else { return }

        // A banner iOS ended (after about eight hours) or the user swiped away is gone: forget it, so the next time
        // NOOP is on screen it starts one again rather than pushing to nothing. (One NOOP is ending is not gone yet.)
        if !isEnding, let activity, !Self.isShowing(activity) {
            self.activity = nil
            shownState = nil
            startedAt = nil
            log((Self.listed(activity) == .ended ? "ended by iOS" : "gone from the Lock Screen (dismissed)")
                + "; started again when NOOP is next on screen")
        }
        // Re-adopt an activity that outlived a previous app session. ActivityKit keeps Live Activities
        // alive across launches/relaunches, but a fresh controller starts with `activity == nil`, so
        // without recovering the handle here we can neither update nor END an already-showing activity
        // — which made the #336 opt-out a no-op (#341: toggle off, heart stays) and risked spawning a
        // duplicate on the start path below. Done on the HR tick rather than in `init` because
        // `Activity.activities` isn't reliably hydrated at the instant of process launch. A banner iOS ended is
        // removed here too, whichever run fed it: it can only show its last number.
        if activity == nil {
            let listed = Activity<NOOPActivityAttributes>.activities
            removeLeftovers(listed, beside: nil)
            if let adopted = listed.first(where: Self.isShowing) {
                activity = adopted
                startedAt = (UserDefaults.standard.dictionary(forKey: Self.startedKey)?[adopted.id] as? Double)
                    .map(Date.init(timeIntervalSince1970:))
                log("picked up the one already on the Lock Screen")
            }
        }

        // The switch (#336) and the gym banner on screen end it; nothing that passes does (`LiveHRBannerLifecycle`).
        let now = Date()
        let switchOn = UnitPrefs.liveActivityEnabled()
        let age = startedAt.map { now.timeIntervalSince($0) }
        let step = LiveHRBannerLifecycle.step(
            switchOn: switchOn, standsAside: standsAside, linkUp: connected,
            showing: activity != nil, age: age, appActive: appActive)
        switch step {
        case .nothing: return
        case .end:
            guard !isEnding else { return }
            isEnding = true
            log(switchOn ? "ended: the Lift Log banner takes its place" : "ended: its switch is off")
            Task { await end() }
            return
        case .start, .push, .renew: break
        }

        // Link down: the dash, never the last number (`bonded` stays true across a disconnect, and keying off it once
        // left a fabricated "live" HR standing). No timed end: a timer in a suspended app fires at its next wake,
        // which is typically the strap coming back — exactly when the banner should stay.
        let state = NOOPActivityAttributes.ContentState(bpm: connected ? bpm : nil, recovery: nil, bonded: connected,
                                                        slots: slots, rows: rows)
        let tier = LiveHRBannerPushPolicy.tier(appActive: appActive, workoutRunning: model?.activeWorkout != nil)
        let staleAfter = LiveHRBannerPushPolicy.rules(tier).staleAfter

        if step == .renew, activity != nil {
            // The fresh banner first, then the old one goes, so the Lock Screen is never without one; if iOS refuses
            // the fresh one, the old one stays.
            if start(state, at: now) {
                log("renewed after \(age.map { "\(Int($0 / 60)) min" } ?? "an unknown time"), "
                    + "so iOS's eight-hour limit starts again")
                removeLeftovers(Activity<NOOPActivityAttributes>.activities, beside: activity)
            }
        } else if let activity {
            // The number giving way to the dash (the strap off the wrist, the link dropping) is pushed at once: no
            // tick follows it, so a push skipped for spacing would leave the last number standing.
            guard LiveHRBannerPushPolicy.due(tier: tier, hasShown: shownState != nil, shownBpm: shownState?.bpm,
                                             nextBpm: state.bpm,
                                             othersChanged: shownState.map { Self.differsBeyondBpm($0, state) } ?? true,
                                             sinceLastPush: now.timeIntervalSince(lastPush),
                                             forced: needsPush) else { return }
            if let shown = shownState, (shown.bpm == nil) != (state.bpm == nil) { logReading(state) }
            lastPush = now
            shownState = state
            needsPush = false
            pushCount += 1
            let staleDate = now.addingTimeInterval(staleAfter)
            Task { await activity.update(ActivityContent(state: state, staleDate: staleDate)) }
        } else if start(state, at: now) {
            log(state.bpm == nil ? "started, showing – until a heart rate arrives" : "started")
            removeLeftovers(Activity<NOOPActivityAttributes>.activities, beside: activity)
        }
    }

    /// Removes at once each banner in `listed` that `LiveHRBannerLifecycle.removes` says goes: one iOS has ended, which
    /// stays on the Lock Screen frozen on its last number and takes no update, and — once NOOP has started `fresh` —
    /// any other one still showing. Each removal of an ended one leaves a line: it is what a second banner beside the
    /// live one would have been.
    private func removeLeftovers(_ listed: [Activity<NOOPActivityAttributes>],
                                 beside fresh: Activity<NOOPActivityAttributes>?) {
        for act in listed where act.id != fresh?.id {
            let state = Self.listed(act)
            guard LiveHRBannerLifecycle.removes(state, besideFresh: fresh != nil),
                  removing.insert(act.id).inserted else { continue }
            if state == .ended { log("removed one iOS had ended, which could only show its last number") }
            Task { await act.end(nil, dismissalPolicy: .immediate) }
        }
    }

    /// Ask iOS for a new banner, which it grants only while NOOP is on screen. Returns whether it did.
    @discardableResult
    private func start(_ state: NOOPActivityAttributes.ContentState, at now: Date) -> Bool {
        // Set the start gate SYNCHRONOUSLY before any await so a second `update` arriving on the
        // main actor while `Activity.request` is still in flight bails here instead of issuing a
        // second request. The 2-second throttle above only guards the update path.
        guard !isStarting else { return false }
        isStarting = true
        defer { isStarting = false }
        do {
            let started = try Activity.request(
                attributes: NOOPActivityAttributes(title: String(localized: "Live HR")),
                content: ActivityContent(state: state, staleDate: now.addingTimeInterval(LiveHRBannerPushPolicy.ambientRules.staleAfter)),
                pushType: nil
            )
            activity = started
            startedAt = now
            UserDefaults.standard.set([started.id: now.timeIntervalSince1970], forKey: Self.startedKey)
            lastPush = now
            shownState = state
            needsPush = false
            refusalLogged = false
            return true
        } catch {
            if !refusalLogged {
                refusalLogged = true
                log("iOS did not start it: \(error.localizedDescription)")
            }
            return false
        }
    }

    /// Whether anything but the heart-rate number differs: the other slots, the layout, the link. (The heart-rate slot's
    /// text is blanked first, since it moves with every number; a number to the dash is the policy's own edge.)
    private static func differsBeyondBpm(_ a: NOOPActivityAttributes.ContentState,
                                         _ b: NOOPActivityAttributes.ContentState) -> Bool {
        func stripped(_ s: NOOPActivityAttributes.ContentState) -> NOOPActivityAttributes.ContentState {
            var s = s
            s.bpm = nil
            s.slots = s.slots?.map { slot in var slot = slot; if slot.id == "bpm" { slot.value = "" }; return slot }
            return s
        }
        return stripped(a) != stripped(b)
    }

    /// Once an hour, the pushes made in it go to the strap log (always on: it is what replaces the estimate of the
    /// banner's cost with a measurement). Checked on every tick, so an hour with no pushes still reports its zero.
    private func logPushCountIfDue(at now: Date) {
        guard now.timeIntervalSince(pushWindowStart) >= 3600 else { return }
        model?.live.append(log: AppModel.stamped("Live Activity: \(pushCount) pushes this hour"))
        pushCount = 0
        pushWindowStart = now
    }

    /// The banner turning to the dash, or back to a number: pushed at once (`LiveHRBannerPushPolicy`), and logged.
    private func logReading(_ state: NOOPActivityAttributes.ContentState) {
        if state.bpm != nil {
            log("heart rate again")
        } else {
            log(state.bonded ? "– (strap connected, no heart rate)" : "– (strap not connected)")
        }
    }

    /// One line in NOOP's strap log for each thing that happens to the banner: started, picked up, renewed, ended,
    /// gone, and each turn to the dash and back. Rare, so always on. A tester's banner once showed the dash for a
    /// strap he was wearing, and a log without a word about the banner could not say why (24 Sep 2026).
    private func log(_ line: String) {
        model?.live.append(log: AppModel.stamped("Live HR banner: " + line))
    }

    /// Still on the Lock Screen and able to take an update: not ended by iOS, the user or NOOP.
    var isShowing: Bool {
        Activity<NOOPActivityAttributes>.activities.contains(where: Self.isShowing)
    }

    private static func isShowing(_ activity: Activity<NOOPActivityAttributes>) -> Bool {
        listed(activity) == .showing
    }

    /// The banner's state in `LiveHRBannerLifecycle`'s terms. `pending` (a start iOS 26 schedules) never comes from
    /// NOOP, which only starts banners at once, so it counts as gone: not NOOP's to feed or remove.
    private static func listed(_ activity: Activity<NOOPActivityAttributes>) -> LiveHRBannerLifecycle.Listed {
        switch activity.activityState {
        case .active, .stale: return .showing
        case .ended: return .ended
        default: return .gone
        }
    }

    private func end() async {
        // End every NOOP Live Activity, not just our cached handle — covers a straggler from a prior
        // session we never re-adopted (#341) and any rare duplicate. Iterating the live list is the
        // only way to reach activities this controller instance never started.
        for act in Activity<NOOPActivityAttributes>.activities {
            await act.end(nil, dismissalPolicy: .immediate)
        }
        self.activity = nil
        shownState = nil
        startedAt = nil
        isEnding = false
    }
}
#endif
