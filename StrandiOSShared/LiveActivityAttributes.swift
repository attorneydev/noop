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

        /// One cell of the banner grid, formatted app-side (the widget has neither the prefs nor the string catalog).
        public struct Slot: Codable, Hashable {
            /// Catalog id; "bpm" is the one the widget blanks when the banner is stale.
            public var id: String
            /// SF Symbol; nil for a ring.
            public var symbol: String?
            /// Formatted value, "–" when unknown.
            public var value: String
            /// Token name: critical, positive, charge, effort, rest, cyan, amber, rose, accent, primary.
            public var tint: String
            /// 0...1 draws a ring instead of an icon.
            public var ring: Double?
            /// Localized accessibility label.
            public var label: String

            public init(id: String, symbol: String?, value: String, tint: String, ring: Double?, label: String) {
                self.id = id; self.symbol = symbol; self.value = value; self.tint = tint; self.ring = ring
                self.label = label
            }
        }
        /// The chosen slots in display order, and 1 or 2 rows. Both OPTIONAL: a banner started by an older build has
        /// neither and is drawn from the legacy fields above. A new build sends those nil.
        public var slots: [Slot]?
        public var rows: Int?

        public init(bpm: Int?, recovery: Int?, bonded: Bool, effort: Int? = nil, effortText: String? = nil,
                    netEnergy: String? = nil, netEnergySurplus: Bool? = nil, slots: [Slot]? = nil, rows: Int? = nil) {
            self.slots = slots
            self.rows = rows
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
