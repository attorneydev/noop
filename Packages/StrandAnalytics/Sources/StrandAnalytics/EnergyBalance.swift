import Foundation

/// One calendar day of energy balance. `net` is intake − burned: negative is a deficit.
public struct EnergyDay: Equatable, Sendable, Identifiable {
    public let day: String
    public var burned: Double?
    public let intake: Double?
    /// Hours of this day with heart rate recorded; nil when unknown. Burned counts only recorded time.
    public var coverageHours: Double?
    /// True when `burned` is the imported export's full-day total rather than NOOP's HR estimate.
    public var isExportTotal = false
    /// Resting kcal added to `burned` for unrecorded time; nil when none was added.
    public var restingFillKcal: Double?

    public init(day: String, burned: Double?, intake: Double?, coverageHours: Double? = nil) {
        self.day = day; self.burned = burned; self.intake = intake; self.coverageHours = coverageHours
    }

    public var id: String { day }
    public var net: Double? {
        guard let burned, let intake else { return nil }
        return intake - burned
    }
}

/// Total net energy over a period and the body-mass change it implies (negative = loss).
public struct EnergySummary: Equatable, Sendable {
    public let netKcal: Double
    public let countedDays: Int
    /// Complete days left out because the strap recorded under `EnergyBalance.minCoverageHours`.
    public let lowCoverageDays: Int
    /// Complete, well-covered days left out because intake was under `EnergyBalance.minIntakeFractionOfBMR`.
    public let incompleteIntakeDays: Int

    public init(netKcal: Double, countedDays: Int, lowCoverageDays: Int = 0, incompleteIntakeDays: Int = 0) {
        self.netKcal = netKcal; self.countedDays = countedDays; self.lowCoverageDays = lowCoverageDays
        self.incompleteIntakeDays = incompleteIntakeDays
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

    /// Intake under this fraction of a day's resting burn is treated as an abandoned food log.
    // why: below 60% of basal metabolism is far more likely a half-logged day than real eating, and it would read as a large false deficit.
    public static let minIntakeFractionOfBMR = 0.6

    /// Adds resting burn for unrecorded time to days whose burned value is NOOP's HR estimate (which
    /// only counts recorded intervals). Export days (full-day totals) and days without known coverage
    /// or burned are untouched. `todayElapsedHours` is the span for `today`; other days span 24 h.
    public static func fillResting(_ days: [EnergyDay], exportDays: Set<String>, bmrPerDay: Double,
                                   today: String, todayElapsedHours: Double) -> [EnergyDay] {
        days.map { d in
            var d = d
            if exportDays.contains(d.day) { d.isExportTotal = true; return d }
            guard let burned = d.burned, let cov = d.coverageHours else { return d }
            let span = d.day == today ? todayElapsedHours : 24.0
            let fill = bmrPerDay / 24.0 * max(0, span - cov)
            if fill > 0 { d.burned = burned + fill; d.restingFillKcal = fill }
            return d
        }
    }

    /// Net energy summed over days that have both values, leaving out `today` (still in progress) and
    /// strap days recorded under `minCoverageHours` (counted in `lowCoverageDays`) and days whose intake
    /// is under `minIntakeFractionOfBMR` of `bmrPerDay` (counted in `incompleteIntakeDays`).
    public static func summary(_ days: [EnergyDay], bmrPerDay: Double, excluding today: String) -> EnergySummary {
        var nets: [Double] = []
        var low = 0
        var incomplete = 0
        for d in days where d.day != today {
            guard let net = d.net, let intake = d.intake else { continue }
            // Coverage is checked first, so a day failing both gates is counted once, as low coverage.
            if !d.isExportTotal, let c = d.coverageHours, c < minCoverageHours { low += 1; continue }
            if intake < bmrPerDay * minIntakeFractionOfBMR { incomplete += 1; continue }
            nets.append(net)
        }
        return EnergySummary(netKcal: nets.reduce(0, +), countedDays: nets.count,
                             lowCoverageDays: low, incompleteIntakeDays: incomplete)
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
