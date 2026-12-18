import Foundation
import StrandAnalytics

/// Inclusive whole-bpm range copy for one HR zone. Bands are `[lower, upper)` (top zone open-ended),
/// so the first integer in a band is `ceil(lower)` and the last is `ceil(upper) - 1`: adjacent ranges
/// then share no bpm.
enum ZoneRangeText {
    static func zoneRangeText(_ set: HRZoneSet, zone: Int) -> String {
        guard let band = set.zones.first(where: { $0.number == zone }) else { return "" }
        let b = bounds(band, isTop: zone == 5)
        guard let upper = b.upper else { return "\(b.lower)+ bpm" }
        return "\(b.lower)\u{2013}\(upper) bpm"
    }

    /// The whole-bpm bounds every zone-range readout uses (live sheet and detail page), nil upper for the top zone.
    static func bounds(_ band: HRZone, isTop: Bool) -> (lower: Int, upper: Int?) {
        (Int(ceil(band.lower)), isTop ? nil : Int(ceil(band.upper)) - 1)
    }
}
