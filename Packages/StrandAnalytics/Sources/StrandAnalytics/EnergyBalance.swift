import Foundation

/// One calendar day of energy balance. `net` is intake − burned: negative is a deficit.
public struct EnergyDay: Equatable, Sendable, Identifiable {
    public let day: String
    public var burned: Double?
    public let intake: Double?
    /// Hours of this day with heart rate recorded; nil when unknown. 
    public var coverageHours: Double?
    /// True when `burned` is the imported export's full-day total rather than NOOP's HR estimate.
    public var isExportTotal = false
    /// Netto breakdown behind `burned`; nil on export days and days without heart rate.
    public var netto: NettoDay?
    /// NOOP's own stored day estimate (`activeKcalEst`), shown beside the Netto figure; nil on export days.
    public var noopKcal: Double?

    public init(day: String, burned: Double?, intake: Double?, coverageHours: Double? = nil) {
        self.day = day; self.burned = burned; self.intake = intake; self.coverageHours = coverageHours
    }

    public var id: String { day }
    public var net: Double? {
        guard let burned else { return nil }
        return (intake ?? 0) - burned   // Netto: no food logged means nothing eaten
    }
}

/// Total net energy over a period and the body-mass change it implies (negative = loss).
public struct EnergySummary: Equatable, Sendable {
    public let netKcal: Double
    public let countedDays: Int
    /// Complete days left out because the strap recorded under `EnergyBalance.minCoverageHours`.
    public let lowCoverageDays: Int
    /// Always 0 since Netto counts an unlogged day as 0 eaten; kept so stored/test call sites stay stable.
    public let incompleteIntakeDays: Int
    /// Eaten and burned over the same counted days `netKcal` covers (net = eaten − burned).
    public let eatenKcal: Double
    public let burnedKcal: Double
    /// True when today (still in progress) is among the counted days, so the total reads "so far".
    public let includesToday: Bool

    public init(netKcal: Double, countedDays: Int, lowCoverageDays: Int = 0, incompleteIntakeDays: Int = 0,
                eatenKcal: Double = 0, burnedKcal: Double = 0, includesToday: Bool = false) {
        self.includesToday = includesToday
        self.netKcal = netKcal; self.countedDays = countedDays; self.lowCoverageDays = lowCoverageDays
        self.incompleteIntakeDays = incompleteIntakeDays
        self.eatenKcal = eatenKcal; self.burnedKcal = burnedKcal
    }

    public var kg: Double { netKcal / EnergyBalance.kcalPerKg }
}

/// Netto: merges NOOP's daily burn with logged intake into one row per calendar day.
public enum EnergyBalance {
    /// One `EnergyDay` per day in `from...to` (inclusive, "yyyy-MM-dd"), ascending. Intake takes the
    /// primary series' value for a day and falls back to `fallbackIntake` only where the primary has none.
    public static func days(burned: [(day: String, value: Double)],
                            intake: [(day: String, value: Double)],
                            fallbackIntake: [(day: String, value: Double)],
                            from: String, to: String) -> [EnergyDay] {
        let burnedBy = Dictionary(burned.map { ($0.day, $0.value) }, uniquingKeysWith: { _, last in last })
        var intakeBy = Dictionary(fallbackIntake.map { ($0.day, $0.value) }, uniquingKeysWith: { _, last in last })
        for p in intake { intakeBy[p.day] = p.value }
        return dayRange(from: from, to: to).map { EnergyDay(day: $0, burned: burnedBy[$0], intake: intakeBy[$0]) }
    }

    /// The common rule of thumb for the energy in one kilogram of body fat.
    public static let kcalPerKg = 7_700.0

    /// Strap days with less recorded time than this are left out of the weight estimate: the resting
    /// fill assumes rest, so a mostly unrecorded day would hide its activity.
    public static let minCoverageHours = 18.0

    /// Swaps NOOP's stored estimate for the Netto burn on days that have one. Export days (WHOOP's own
    /// full-day totals) are flagged and left exactly as imported; days without a Netto figure keep NOOP's.
    public static func applyNetto(_ days: [EnergyDay], netto: [String: NettoDay], exportDays: Set<String>) -> [EnergyDay] {
        days.map { d in
            var d = d
            if exportDays.contains(d.day) { d.isExportTotal = true; return d }
            d.noopKcal = d.burned
            guard let n = netto[d.day] else { return d }
            d.netto = n; d.burned = n.total; d.coverageHours = n.coverageHours
            return d
        }
    }

    /// Today counts once it has a Netto burn and its heart-rate coverage is at least this share of the hours elapsed.
    public static let minTodayCoverageShare = 0.75

    /// Net energy summed over days with a burn, strap days recorded under `minCoverageHours` (counted in
    /// `lowCoverageDays`) and days before the first logged intake (food logging had not started). A day with no food
    /// logged after that counts as 0 eaten. `today` (still in progress) counts only with a Netto burn and coverage of at
    /// least `minTodayCoverageShare` of `todayElapsedHours`; otherwise it is left out, and not reported as low coverage.
    /// `loggingStarted` is the first day food was ever logged when the caller knows it from a wider window;
    /// nil judges it within `days`, which leaves out unlogged days at the very start of a range.
    public static func summary(_ days: [EnergyDay], bmrPerDay: Double, today: String, todayElapsedHours: Double,
                               loggingStarted: String? = nil) -> EnergySummary {
        guard let firstLogged = loggingStarted ?? days.filter({ $0.intake != nil }).map(\.day).min() else {
            return EnergySummary(netKcal: 0, countedDays: 0)
        }
        var net = 0.0, eaten = 0.0, burned = 0.0, counted = 0, low = 0, hasToday = false
        for d in days where d.day >= firstLogged {
            guard let n = d.net, let b = d.burned else { continue }
            if d.day == today {
                guard d.netto != nil || d.isExportTotal, (d.coverageHours ?? 0) >= minTodayCoverageShare * todayElapsedHours
                else { continue }
                hasToday = true
            } else if !d.isExportTotal, let c = d.coverageHours, c < minCoverageHours { low += 1; continue }
            net += n; eaten += d.intake ?? 0; burned += b; counted += 1
        }
        return EnergySummary(netKcal: net, countedDays: counted, lowCoverageDays: low,
                             eatenKcal: eaten, burnedKcal: burned, includesToday: hasToday)
    }

    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static func dayRange(from: String, to: String) -> [String] {
        guard var cur = fmt.date(from: from), let end = fmt.date(from: to) else { return [] }
        var out: [String] = []
        while cur <= end {
            out.append(fmt.string(from: cur))
            cur = cur.addingTimeInterval(86_400)   // UTC: no DST, so a day is always 86 400 s
        }
        return out
    }
}
