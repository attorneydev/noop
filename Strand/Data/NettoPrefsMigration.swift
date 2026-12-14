import Foundation

/// Netto: one-time pass over this fork's display prefs — Net Energy as a Key-Metrics tile, the Synthesis
/// section hidden, and Effort on the 0–21 scale. Guarded by a flag so later user edits are never overwritten.
enum NettoPrefsMigration {
    static let flagKey = "netto.prefsMigration.v1"
    /// v2: the 7- and 30-day net-energy tiles (kg) join the list, right after Net Energy.
    static let flagKeyV2 = "netto.prefsMigration.v2"
    /// v3: the VO₂ Max tile joins the saved list (appended; a fresh install already has it in the defaults).
    static let flagKeyV3 = "netto.prefsMigration.v3"

    static func runOnce(_ d: UserDefaults = .standard) {
        runV1(d)
        runV2(d)
        runV3(d)
    }

    private static func runV3(_ d: UserDefaults) {
        guard !d.bool(forKey: flagKeyV3) else { return }
        var metrics = KeyMetricPrefs.decodeEnabled(d.string(forKey: KeyMetricPrefs.layoutKey) ?? "")
        if !metrics.contains(.vo2max) { metrics.append(.vo2max) }
        d.set(KeyMetricPrefs.encode(metrics), forKey: KeyMetricPrefs.layoutKey)
        d.set(true, forKey: flagKeyV3)
    }

    private static func runV2(_ d: UserDefaults) {
        guard !d.bool(forKey: flagKeyV2) else { return }
        var metrics = KeyMetricPrefs.decodeEnabled(d.string(forKey: KeyMetricPrefs.layoutKey) ?? "")
        var at = (metrics.firstIndex(of: .netEnergy) ?? -1) + 1
        for m in [KeyMetric.netEnergyWeek, .netEnergyMonth] where !metrics.contains(m) {
            metrics.insert(m, at: at); at += 1
        }
        d.set(KeyMetricPrefs.encode(metrics), forKey: KeyMetricPrefs.layoutKey)
        d.set(true, forKey: flagKeyV2)
    }

    private static func runV1(_ d: UserDefaults) {
        guard !d.bool(forKey: flagKey) else { return }
        d.set(EffortScale.whoop.rawValue, forKey: UnitPrefs.effortScaleKey)

        // decodeEnabled returns the default order for an empty/unset value, so unset starts from the defaults.
        var metrics = KeyMetricPrefs.decodeEnabled(d.string(forKey: KeyMetricPrefs.layoutKey) ?? "")
        if !metrics.contains(.netEnergy) { metrics.insert(.netEnergy, at: 0) }
        d.set(KeyMetricPrefs.encode(metrics), forKey: KeyMetricPrefs.layoutKey)

        var hidden = TodayLayoutPrefs.decodeHidden(d.string(forKey: TodayLayoutPrefs.hiddenKey) ?? "")
        if !hidden.contains(.synthesis) { hidden.append(.synthesis) }
        d.set(TodayLayoutPrefs.encodeHidden(hidden), forKey: TodayLayoutPrefs.hiddenKey)

        d.set(true, forKey: flagKey)
    }
}
