import Foundation

/// Netto: a DISPLAY-ONLY estimate of tonight's sleep need: baseline + an Effort add + a debt add - naps taken.
/// Never fed into Rest or Charge. Only the 15.0 Effort -> +37 min point and 1:1 nap credit follow WHOOP's published
/// figures; the curve shape is inferred; the debt add is the ledger's already-discounted carry, taken whole, so the UI labels the result an estimate.
public enum NettoSleepNeedEstimate {
    public struct Breakdown: Equatable, Sendable {
        public let baselineMin: Double
        public let strainAddMin: Double
        public let debtAddMin: Double
        public let napMin: Double
        /// baseline + strain add + debt add - naps, never below 0.
        public var totalMin: Double { Swift.max(0, baselineMin + strainAddMin + debtAddMin - napMin) }
    }

    /// `strain21` is Effort on the 0...21 axis (convert a stored 0...100 value first); `debtMin` is minutes of
    /// sleep debt (positive); `napMin` is today's nap minutes.
    public static func tonight(baselineMin: Double, strain21: Double, debtMin: Double, napMin: Double) -> Breakdown {
        let s = Swift.max(0, strain21)
        return Breakdown(baselineMin: baselineMin,
                         strainAddMin: Swift.min(60, 37 * (s / 15) * (s / 15)),
                         debtAddMin: Swift.max(0, debtMin),
                         napMin: Swift.max(0, napMin))
    }
}
