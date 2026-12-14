import Foundation

/// Netto: a calendar week (Monday to Sunday) or calendar month, as inclusive "yyyy-MM-dd" day labels.
/// Days are civil dates with no time zone, so a DST change inside a period cannot move a boundary.
public struct EnergyPeriod: Equatable, Sendable {
    public enum Kind: Sendable { case week, month }

    public let kind: Kind
    /// First and last day of the whole period, even when it has not finished yet.
    public let start: String
    public let end: String

    /// The period of `kind` that contains `day`.
    public init?(containing day: String, kind: Kind) {
        guard let d = Self.parse(day) else { return nil }
        let c = Self.cal
        let first: Date, last: Date
        switch kind {
        case .week:
            let offset = (c.component(.weekday, from: d) + 5) % 7   // Monday = 0 … Sunday = 6
            first = c.date(byAdding: .day, value: -offset, to: d)!
            last = c.date(byAdding: .day, value: 6, to: first)!
        case .month:
            first = c.date(from: c.dateComponents([.year, .month], from: d))!
            last = c.date(byAdding: DateComponents(month: 1, day: -1), to: first)!
        }
        self.kind = kind; start = Self.format(first); end = Self.format(last)
    }

    /// The period immediately before this one.
    public var previous: EnergyPeriod { EnergyPeriod(containing: Self.shift(start, -1), kind: kind)! }
    /// The period immediately after this one.
    public var next: EnergyPeriod { EnergyPeriod(containing: Self.shift(end, 1), kind: kind)! }

    /// Every day label of the period, ascending.
    public var days: [String] {
        var out: [String] = [], cur = start
        while cur <= end { out.append(cur); cur = Self.shift(cur, 1) }
        return out
    }

    /// True when `day` falls inside the period.
    public func contains(_ day: String) -> Bool { day >= start && day <= end }

    private static let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.calendar = cal
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = cal.timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private static func parse(_ s: String) -> Date? { fmt.date(from: s) }
    private static func format(_ d: Date) -> String { fmt.string(from: d) }
    private static func shift(_ s: String, _ days: Int) -> String {
        format(cal.date(byAdding: .day, value: days, to: parse(s)!)!)
    }
}
