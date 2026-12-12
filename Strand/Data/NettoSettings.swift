import Foundation
import StrandAnalytics

/// Netto: the two user inputs to the burn estimate, kept in UserDefaults (nothing here enters `.noopbak`).
enum NettoSettings {
    private static let offsetKey = "netto.burnOffsetKcalPerDay"
    private static let heatKey = "netto.confirmedHeatSpans"

    /// Personal calibration in kcal/day, added to every day's burn (scaled by elapsed span for today).
    static var offsetKcalPerDay: Double {
        get { UserDefaults.standard.double(forKey: offsetKey) }
        set { UserDefaults.standard.set(newValue, forKey: offsetKey) }
    }

    /// Spans (unix seconds) the user confirmed as sauna/heat.
    static var confirmedHeat: [NettoSpan] {
        get {
            guard let data = UserDefaults.standard.data(forKey: heatKey),
                  let spans = try? JSONDecoder().decode([NettoSpan].self, from: data) else { return [] }
            return spans
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: heatKey) }
    }
}

/// Per-day cache of the 5-minute windows, keyed by day and the HR fingerprint of that day, so a screen
/// open re-reads only today and days whose heart rate changed.
actor NettoWindowCache {
    static let shared = NettoWindowCache()
    private var entries: [String: (fingerprint: String, windows: [NettoWindow])] = [:]

    func windows(day: String, fingerprint: String) -> [NettoWindow]? {
        entries[day].flatMap { $0.fingerprint == fingerprint ? $0.windows : nil }
    }

    func store(day: String, fingerprint: String, windows: [NettoWindow]) {
        entries[day] = (fingerprint, windows)
    }
}
