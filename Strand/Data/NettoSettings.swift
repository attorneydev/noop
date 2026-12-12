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

    private static let dismissedHeatKey = "netto.dismissedHeatSpans"

    private static func spans(_ key: String) -> [NettoSpan] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let spans = try? JSONDecoder().decode([NettoSpan].self, from: data) else { return [] }
        return spans
    }

    private static func setSpans(_ spans: [NettoSpan], _ key: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(spans), forKey: key)
    }

    /// Spans (unix seconds) the user confirmed as sauna/heat.
    static var confirmedHeat: [NettoSpan] {
        get { spans(heatKey) }
        set { setSpans(newValue, heatKey) }
    }

    /// Spans the user said were not heat; never asked about again.
    static var dismissedHeat: [NettoSpan] {
        get { spans(dismissedHeatKey) }
        set { setSpans(newValue, dismissedHeatKey) }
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
