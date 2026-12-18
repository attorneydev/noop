import Foundation
import StrandAnalytics

/// Inclusive whole-bpm range copy for one HR zone. Bands are `[lower, upper)` (top zone open-ended),
/// so the first integer in a band is `ceil(lower)` and the last is `ceil(upper) - 1`: adjacent ranges
/// then share no bpm.
enum ZoneRangeText {
    static func zoneRangeText(_ set: HRZoneSet, zone: Int) -> String {
        guard let band = set.zones.first(where: { $0.number == zone }) else { return "" }
        let lower = Int(ceil(band.lower))
        if zone == 5 { return "\(lower)+ bpm" }
        let upper = Int(ceil(band.upper)) - 1
        return "\(lower)\u{2013}\(upper) bpm"
    }
}
