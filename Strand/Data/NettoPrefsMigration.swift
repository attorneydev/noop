import Foundation

/// Netto: one-time pass over this fork's display prefs — Net Energy as a Key-Metrics tile, the Synthesis
/// section hidden, and Effort on the 0–21 scale. Guarded by a flag so later user edits are never overwritten.
enum NettoPrefsMigration {
    static let flagKey = "netto.prefsMigration.v1"

    static func runOnce(_ d: UserDefaults = .standard) {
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
