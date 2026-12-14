import SwiftUI
import StrandAnalytics
import StrandDesign

extension MetricDelta.Tone {
    /// Green when the change is good for the metric, red when bad, quiet when negligible.
    var color: Color {
        switch self {
        case .positive: return StrandPalette.statusPositive
        case .critical: return StrandPalette.statusCritical
        case .negligible: return StrandPalette.textTertiary
        }
    }
}
