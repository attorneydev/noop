#if os(iOS)
import Foundation
import ActivityKit

/// Live Activity attributes for an active live-HR / workout session. Shared between the app (which
/// starts/updates the activity) and the widget extension (which renders it on the Lock Screen and in
/// the Dynamic Island).
public struct NOOPActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        public var bpm: Int?
        public var recovery: Int?
        public var bonded: Bool
        // Effort / strain on NOOP's 0–100 axis (#446) — one more stat in the Dynamic Island expanded
        // region. OPTIONAL with a nil default so an activity started by an older build still decodes.
        public var effort: Int?
        /// Effort as the app shows it on the user's chosen scale ("12.6" on 0–21, "63" on 0–100), formatted
        /// app-side (the widget cannot read the scale pref). Wins over `effort` when present. Optional, nil
        /// default: an older build's activity still decodes.
        public var effortText: String?
        /// Today's net energy so far, formatted app-side ("-938 kcal"); nil when unknown. Optional like the above.
        public var netEnergy: String?
        /// True when `netEnergy` is a surplus (drawn red), false for a deficit (green); nil with `netEnergy`.
        public var netEnergySurplus: Bool?

        public init(bpm: Int?, recovery: Int?, bonded: Bool, effort: Int? = nil, effortText: String? = nil,
                    netEnergy: String? = nil, netEnergySurplus: Bool? = nil) {
            self.bpm = bpm
            self.recovery = recovery
            self.bonded = bonded
            self.effort = effort
            self.effortText = effortText
            self.netEnergy = netEnergy
            self.netEnergySurplus = netEnergySurplus
        }
    }

    /// Static title shown for the session.
    public var title: String

    public init(title: String = "Live HR") {
        self.title = title
    }
}
#endif
