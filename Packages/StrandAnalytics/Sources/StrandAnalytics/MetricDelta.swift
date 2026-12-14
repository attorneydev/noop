import Foundation

/// The DIFFERENCE between two readings of one metric, as a percentage, toned by whether the change is
/// GOOD for that metric rather than by its sign (lower resting HR is green, a bigger deficit is green).
/// Pure; the app maps `Tone` to palette tokens. iOS-only, no Kotlin twin.
public enum MetricDelta {
    public enum GoodDirection: Equatable, Sendable {
        case higher
        case lower
        /// Better the nearer the reading is to this target.
        case closerTo(Double)
    }

    public enum Tone: Equatable, Sendable { case positive, critical, negligible }

    public struct Result: Equatable, Sendable {
        public let text: String
        public let tone: Tone
    }

    /// Changes under this many percent read as noise.
    public static let negligiblePercent = 2.0

    /// "▼ 12%" with its tone. When the percentage is meaningless (base zero, within `nearZero` of zero, or
    /// the sign flips) it falls back to the signed absolute difference "▲ 120 kcal". nil when either value
    /// is not finite.
    public static func format(current: Double, previous: Double, goodDirection: GoodDirection,
                              nearZero: Double = 0, unit: String = "",
                              absoluteFractionDigits: Int = 0) -> Result? {
        guard current.isFinite, previous.isFinite else { return nil }
        let diff = current - previous
        let good: Bool? = {
            switch goodDirection {
            case .higher: return diff == 0 ? nil : diff > 0
            case .lower: return diff == 0 ? nil : diff < 0
            case .closerTo(let t):
                let a = abs(current - t), b = abs(previous - t)
                return a == b ? nil : a < b
            }
        }()
        func tone(_ negligible: Bool) -> Tone {
            guard !negligible, let good else { return .negligible }
            return good ? .positive : .critical
        }
        let arrow = diff > 0 ? "▲ " : diff < 0 ? "▼ " : ""
        let flips = current * previous < 0
        if abs(previous) <= max(nearZero, 1e-9) || flips {
            let mag = String(format: "%.\(absoluteFractionDigits)f", locale: Locale(identifier: "en_US_POSIX"),
                             abs(diff))
            let text = arrow + mag + (unit.isEmpty ? "" : " " + unit)
            return Result(text: text, tone: tone(diff == 0))
        }
        let pct = diff / abs(previous) * 100
        let shown = Int(abs(pct).rounded())
        return Result(text: (shown == 0 ? "" : arrow) + "\(shown)%",
                      tone: tone(abs(pct) < negligiblePercent))
    }
}
