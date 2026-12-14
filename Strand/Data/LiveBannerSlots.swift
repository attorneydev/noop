import Foundation

// MARK: - What the Live HR banner shows, and which slots
//
// The banner is a grid of equal-width SLOTS, one per chosen metric (`LiveBannerMetric`). The app builds each slot
// already formatted (`LiveBannerSlots.build`) because the widget extension can read neither these preferences nor
// the string catalog; the controller maps `LiveBannerSlot` 1:1 onto the ActivityKit content state (that type is
// iOS-only, and `StrandTests` runs on macOS, hence this platform-free twin).

/// The metrics a slot can show. The rawValue is the stable persisted id, and matches `KeyMetric`'s where both have one.
enum LiveBannerMetric: String, CaseIterable, Identifiable {
    case bpm, effort, charge, rest, steps, netEnergy, calories, hrv, restingHr, respiratory
    case netEnergyWeek = "netEnergy7d", netEnergyMonth = "netEnergy30d"   // raw ids are persisted; they now mean this week / this month

    var id: String { rawValue }

    /// Editor label.
    var title: String {
        self == .bpm ? String(localized: "Heart rate") : (KeyMetric(rawValue: rawValue)?.title ?? rawValue)
    }

    /// SF Symbol for an icon slot; nil for the three ring slots.
    var symbol: String? {
        switch self {
        case .bpm: return "heart.fill"
        case .effort, .charge, .rest: return nil
        case .steps: return "figure.walk"
        case .netEnergy: return "plusminus.circle.fill"
        case .calories: return "flame.fill"
        case .hrv: return "waveform.path.ecg"
        case .restingHr: return "heart.circle.fill"
        case .respiratory: return "lungs.fill"
        case .netEnergyWeek: return "calendar"
        case .netEnergyMonth: return "calendar.circle.fill"
        }
    }
}

/// A colour by token name; the widget maps each to a `StrandPalette` colour. Unknown names draw as `primary`.
enum LiveBannerTint: String {
    case critical, positive, charge, effort, rest, cyan, amber, rose, accent, primary
}

struct LiveBannerSlot: Equatable {
    var id: String
    var symbol: String?
    var value: String
    var tint: LiveBannerTint
    /// 0...1 draws a ring around the value instead of an icon.
    var ring: Double?
    var label: String
}

/// The banner's layout choice, kept in the app's UserDefaults (like `KeyMetricPrefs`).
enum LiveBannerPrefs {
    static let rowsKey = "liveActivity.rows"
    static func slotsKey(rows: Int) -> String { "liveActivity.slots.\(rows)" }

    static func limit(rows: Int) -> Int { rows == 2 ? 8 : 5 }

    static let defaults: [Int: [LiveBannerMetric]] = [
        1: [.bpm, .effort, .netEnergy, .steps],
        2: [.rest, .charge, .effort, .bpm, .steps, .netEnergy, .hrv, .calories],
    ]

    static func rows(_ d: UserDefaults = .standard) -> Int { d.integer(forKey: rowsKey) == 2 ? 2 : 1 }

    static func encode(_ metrics: [LiveBannerMetric]) -> String { metrics.map(\.rawValue).joined(separator: ",") }

    /// Unknown ids and duplicates dropped, truncated to the variant's limit; an unset, empty or all-unknown string
    /// gives that variant's default.
    static func decode(_ raw: String?, rows: Int) -> [LiveBannerMetric] {
        var seen = Set<LiveBannerMetric>()
        let list = (raw ?? "").split(separator: ",").compactMap { token -> LiveBannerMetric? in
            guard let m = LiveBannerMetric(rawValue: token.trimmingCharacters(in: .whitespaces)),
                  seen.insert(m).inserted else { return nil }
            return m
        }
        return list.isEmpty ? defaults[rows == 2 ? 2 : 1]! : Array(list.prefix(limit(rows: rows)))
    }

    static func slots(_ d: UserDefaults = .standard) -> (rows: Int, metrics: [LiveBannerMetric]) {
        let r = rows(d)
        return (r, decode(d.string(forKey: slotsKey(rows: r)), rows: r))
    }

    /// Everything that changes what the banner shows, as a string for `removeDuplicates`.
    static func signature(_ d: UserDefaults = .standard) -> String {
        "\(rows(d))|\(d.string(forKey: slotsKey(rows: 1)) ?? "")|\(d.string(forKey: slotsKey(rows: 2)) ?? "")"
    }
}

/// The raw inputs of a banner, as `TodayValues` resolves them (stored units: Effort 0-100, kg).
struct LiveBannerValues: Equatable {
    var bpm: Int?
    var effort: Double?
    var charge: Double?
    var rest: Double?
    var steps: Double?
    var calories: Double?
    var netKcal: Double?
    var hrv: Double?
    var restingHr: Double?
    var respiratory: Double?
    /// Preformatted by `TodayValues.periodText`; nil when no day was counted.
    var netWeekText: String?
    var netMonthText: String?
    var effortScale: EffortScale = .hundred
    var netPeriodUnit = "kg"
}

enum LiveBannerSlots {
    static let none = "–"

    static func build(values v: LiveBannerValues, metrics: [LiveBannerMetric]) -> [LiveBannerSlot] {
        metrics.map { slot($0, v) }
    }

    /// "8,412"; from 10,000 "12.4k", so five digits keep their column.
    static func stepsText(_ s: Double?) -> String {
        guard let s else { return none }
        return s >= 10_000 ? String(format: "%.1fk", locale: AppLanguage.activeLocale, (s / 1000 * 10).rounded(.down) / 10)
                           : TodayValues.stepsText(s)
    }

    static func tint(netKcal n: Double?) -> LiveBannerTint {
        guard let n, Int(n.rounded()) != 0 else { return .primary }
        return n > 0 ? .critical : .positive
    }

    static func fraction(_ v: Double?, over: Double = 100) -> Double? { v.map { max(0, min(1, $0 / over)) } }

    private static func int(_ v: Double?) -> String { v.map { String(Int($0.rounded())) } ?? none }

    private static func slot(_ m: LiveBannerMetric, _ v: LiveBannerValues) -> LiveBannerSlot {
        func make(_ value: String, _ tint: LiveBannerTint, ring: Double? = nil, say: String? = nil) -> LiveBannerSlot {
            LiveBannerSlot(id: m.rawValue, symbol: m.symbol, value: value, tint: tint, ring: ring,
                           label: "\(m.title) \(say ?? (value == none ? String(localized: "no data") : value))")
        }
        switch m {
        case .bpm: return make(v.bpm.map(String.init) ?? none, .critical)
        case .effort:
            return make(v.effort.map { UnitFormatter.effortDisplay($0, scale: v.effortScale) } ?? none, .effort,
                        ring: fraction(v.effort))
        case .charge: return make(int(v.charge), .charge, ring: fraction(v.charge))
        case .rest: return make(int(v.rest), .rest, ring: fraction(v.rest))
        case .steps: return make(stepsText(v.steps), .cyan, say: v.steps.map { TodayValues.stepsText($0) })
        case .netEnergy:
            let text = v.netKcal.map(TodayValues.netEnergyText) ?? none
            return make(text, tint(netKcal: v.netKcal), say: v.netKcal.map { _ in "\(text) kcal" })
        case .calories: return make(int(v.calories), .amber)
        case .hrv: return make(int(v.hrv), .cyan)
        case .restingHr: return make(int(v.restingHr), .rose)
        case .respiratory:
            return make(v.respiratory.map { String(format: "%.1f", locale: AppLanguage.activeLocale, $0) } ?? none, .accent)
        case .netEnergyWeek, .netEnergyMonth:
            let text = (m == .netEnergyWeek ? v.netWeekText : v.netMonthText) ?? none
            return make(text, text.hasPrefix("+") ? .critical : text.hasPrefix("−") ? .positive : .primary,
                        say: text == none ? nil : "\(text) \(v.netPeriodUnit)")
        }
    }
}
