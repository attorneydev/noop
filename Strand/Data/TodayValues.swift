import Foundation
import WhoopStore
import StrandAnalytics

/// The numbers the Today screen shows, resolved ONE way so a second surface (the Live HR banner) cannot read them
/// differently. The precedence rules below were private properties of `LiquidTodayView`; Today now calls these, and
/// `snapshot` reads the same sources the way `LiquidTodayView.load` / `loadDeferred` do for the current day.
enum TodayValues {

    // MARK: Precedence (used by Today and the banner)

    /// Measured strap count, else imported Apple Health count, else the motion estimate (#377).
    static func steps(day: DailyMetric?, imported: Int?, estimate: Double?) -> Double? {
        day?.steps.map(Double.init) ?? imported.map(Double.init) ?? estimate
    }

    /// The Netto burn first (so the Calories tile and Net Energy share one burn), then imported Apple active energy
    /// (#616), then NOOP's on-device estimate.
    static func calories(netBurned: Double?, imported: Double?, onDevice: Double?) -> Double? {
        netBurned ?? imported ?? onDevice
    }

    /// Each vital reads today's own value, else the prior day that recorded THAT vital (#1842).
    static func hrv(day: DailyMetric?, carry: DailyMetric?) -> Double? { day?.avgHrv ?? carry?.avgHrv }
    static func restingHr(day: DailyMetric?, carry: DailyMetric?) -> Double? {
        (day?.restingHr ?? carry?.restingHr).map(Double.init)
    }
    static func respiratory(day: DailyMetric?, vitals: DailyMetric?, carry: DailyMetric?) -> Double? {
        day?.respRateBpm ?? vitals?.respRateBpm ?? carry?.respRateBpm
    }

    // MARK: Text (the same strings Today draws)

    static func stepsText(_ s: Double?) -> String {
        guard let s else { return "–" }
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: Int(s))) ?? "\(Int(s))"
    }

    /// Net kcal with its sign printed: "+120", "-944", "0".
    static func netEnergyText(_ n: Double) -> String {
        let r = Int(n.rounded())
        return r > 0 ? "+\(r)" : "\(r)"
    }

    /// A period's body-mass change in the user's unit: "−0.12", "+0.05", two decimals; nil when no day was counted.
    static func periodText(_ s: EnergySummary?, imperial: Bool) -> String? {
        guard let s, s.countedDays > 0 else { return nil }
        let v = imperial ? UnitFormatter.kgToPounds(s.kg) : s.kg
        return (v > 0 ? "+" : v < 0 ? "−" : "") + String(format: "%.2f", abs(v))
    }

    // MARK: The current day, read the way Today reads it

    struct Snapshot: Equatable {
        var steps: Double?
        var calories: Double?
        var netKcal: Double?
        var hrv: Double?
        var restingHr: Double?
        var respiratory: Double?
        /// The three gauges: Charge (carried like Today's hero), Effort (the stored day row, no carry), Rest (fresh-gated).
        var charge: Double?
        var effort: Double?
        var rest: Double?
    }

    /// Names of the snapshot fields whose values differ, for the banner's slow-reload log line.
    static func changedFieldNames(from old: Snapshot, to new: Snapshot) -> [String] {
        var names: [String] = []
        if old.steps != new.steps { names.append("steps") }
        if old.calories != new.calories { names.append("calories") }
        if old.netKcal != new.netKcal { names.append("net") }
        if old.hrv != new.hrv { names.append("hrv") }
        if old.restingHr != new.restingHr { names.append("restingHr") }
        if old.respiratory != new.respiratory { names.append("respiratory") }
        if old.charge != new.charge { names.append("charge") }
        if old.effort != new.effort { names.append("effort") }
        if old.rest != new.rest { names.append("rest") }
        return names
    }

    /// Today's day key, as `LiquidTodayView.selectedDayKey` resolves it at offset 0.
    @MainActor static func dayKey(_ repo: Repository) -> String {
        repo.today?.day ?? Repository.localDayKey(Repository.logicalDay(Date()))
    }

    /// Everything but the 7/30-day nets. Steps and calories come from the day's OWN row and sources, never the widget
    /// anchor, which carries the last scored day when today has no recovery yet.
    @MainActor static func snapshot(repo: Repository, profile: UserProfile) async -> Snapshot {
        let day = repo.today
        let key = dayKey(repo)
        let apple = (await repo.appleDailyRows(days: 3)).filter { $0.day == key }
        let stepsSeries = await repo.exploreSeries(key: "steps_est", source: "my-whoop", days: 30)
        let restSeries = await repo.exploreSeries(key: "sleep_performance", source: "my-whoop", days: 30)
        let energy = await repo.energyDays(from: key, to: key, lookback: 2, profile: profile).first

        let est = stepsSeries.last(where: { $0.day == key })?.value ?? stepsSeries.last?.value
        let days = repo.days
        let hrvCarry = Repository.lastHrvDay(days: days, todayKey: key)
        let rhrCarry = Repository.lastRestingHrDay(days: days, todayKey: key)
        let vitals = Repository.lastVitalsDay(days: days, todayKey: key)
        let respCarry = Repository.lastRespDay(days: days, todayKey: key)

        let calNights = RecoveryScorer.calibrationNights(nightlyHrv: repo.chargeBaselines?.hrvHistory.values ?? [],
                                                         dayKeys: repo.chargeBaselines?.hrvHistory.dayKeys ?? [],
                                                         hasRecovery: day?.recovery != nil)
        let prior = TodayView.lastScoredRecoveryDay(days: days, selectedDayKey: key, isToday: true,
                                                    todayScored: day?.recovery != nil, isCalibrating: calNights != nil)
        let charge = LiquidTodayView.ChargeDisplay.resolve(todayRecovery: day?.recovery, priorScored: prior,
                                                           calibrationNights: calNights, todayKey: key)
        return Snapshot(
            steps: steps(day: day, imported: apple.compactMap(\.steps).max(), estimate: est),
            calories: calories(netBurned: energy?.burned, imported: apple.compactMap(\.activeKcal).max(),
                               onDevice: day?.activeKcalEst),
            netKcal: energy?.net,
            hrv: hrv(day: day, carry: hrvCarry),
            restingHr: restingHr(day: day, carry: rhrCarry),
            respiratory: respiratory(day: day, vitals: vitals, carry: respCarry),
            charge: charge.pct,
            effort: day?.strain,
            rest: TodayView.freshRestScore(todayValue: restSeries.last(where: { $0.day == key })?.value,
                                           lastDay: restSeries.last?.day, lastValue: restSeries.last?.value,
                                           isTodaySelected: true, todayKey: key))
    }
}
