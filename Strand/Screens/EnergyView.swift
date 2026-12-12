import Charts
import StrandAnalytics
import StrandDesign
import SwiftUI

/// The strap-link flags the screen needs. Passing these instead of observing `LiveState`/`AppModel`
/// means a 1 Hz heart-rate tick no longer re-renders the screen.
struct EnergyLinkFlags: Equatable {
    var connected: Bool
    var bonded: Bool
    var historyReady: Bool
    var backfilling: Bool
    var historySyncExperimental: Bool
}

/// Thin shell: observes the live state and the model, hands the screen only what it uses.
struct EnergyView: View {
    @EnvironmentObject var live: LiveState
    @EnvironmentObject var model: AppModel

    var body: some View {
        EnergyScreen(flags: EnergyLinkFlags(connected: live.connected, bonded: live.bonded,
                                            historyReady: live.historyReady, backfilling: live.backfilling,
                                            historySyncExperimental: live.historySyncExperimental),
                     profile: model.profile.userProfile, ble: model.ble)
    }

    fileprivate static let burnedColor = StrandPalette.metricAmber
    fileprivate static let intakeColor = StrandPalette.metricCyan

    // ≤ 0 is "not a surplus", so an exactly balanced day reads as on-target.
    fileprivate static func netColor(_ net: Double) -> Color {
        net > 0 ? StrandPalette.statusCritical : StrandPalette.statusPositive
    }

    fileprivate static func signed(_ v: Double) -> String {
        let n = Int(v.rounded())
        return n > 0 ? "+\(n)" : "\(n)"
    }

    fileprivate static let dayParser: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    fileprivate static func date(_ day: String) -> Date? { dayParser.date(from: day) }
}

/// Netto: calories burned (resting plus heart-rate activity, see `NettoBurn`) vs. calories eaten (Apple
/// Health / nutrition import) per day, the net between them, and the body-mass change that net implies.
/// Loss reads green, gain red.
private struct EnergyScreen: View {
    let flags: EnergyLinkFlags
    let profile: UserProfile
    let ble: BLEManager
    @EnvironmentObject var repo: Repository
    #if os(iOS)
    // Injected at StrandiOSApp root, so it reaches every pushed screen.
    @EnvironmentObject private var health: HealthKitBridge
    #endif

    @State private var summary = EnergySummary(netKcal: 0, countedDays: 0)
    @State private var offset = NettoSettings.offsetKcalPerDay
    @State private var range: ExploreRange = .week
    /// The whole 90-day window, loaded once; `days` slices it so switching range is instant.
    @State private var allDays: [EnergyDay] = []
    @State private var today = ""
    @State private var loaded = false
    @State private var refreshing = false

    private static let ranges: [ExploreRange] = [.week, .twoWeeks, .month, .quarter]
    private static let windowDays = 90
    /// Days on screen at once; longer ranges scroll horizontally instead of squeezing every bar in.
    private var visibleDays: Int { min(range.rawValue, 14) }

    private var days: [EnergyDay] { Array(allDays.suffix(range.rawValue)) }
    private var pastDayCount: Int { days.filter { $0.day != today }.count }
    private var hasIntake: Bool { days.contains { $0.intake != nil } }

    var body: some View {
        ScreenScaffold(title: "Energy",
                       subtitle: "Calories eaten against calories burned.",
                       onRefresh: { await refresh() },
                       topBackground: liquidScaffoldSky(),
                       trailing: { refreshButton }) {
            VStack(alignment: .leading, spacing: NoopMetrics.sectionGap) {
                SegmentedPillControl(Self.ranges, selection: $range, adaptsToAvailableWidth: true) { $0.label }
                if loaded {
                    outcomeCard
                    catchUpCard
                    calibrationCard
                    if hasIntake {
                        EnergyCharts(days: days, today: today, visibleDays: visibleDays,
                                     historyEmpty: flags.connected && flags.historySyncExperimental)
                            .id(range)   // a new range re-opens on the most recent window
                    } else {
                        Text("No calories eaten in this range yet. Log food in an app that writes Dietary Energy to Apple Health, then pull to refresh.")
                            .font(StrandFont.subhead)
                            .foregroundStyle(StrandPalette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    loadingCard
                    loadingCard
                }
                Text("Weight change uses 7,700 kcal ≈ 1 kg of body fat, a rough rule of thumb. Burned is resting energy for the whole day plus activity estimated from heart rate; days from a WHOOP export keep WHOOP's own total. Only days with both burned and eaten count; today is left out until it ends.")
                    .font(StrandFont.footnote)
                    .foregroundStyle(StrandPalette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { await reload() }
        .onChange(of: range) { _ in updateSummary() }
        .onChange(of: repo.nettoHeatSeq) { _ in Task { await reload() } }
        .onChange(of: offset) { v in
            NettoSettings.offsetKcalPerDay = v
            Task { await reload() }
        }
        // An offload that just ended may have banked old heart rate; re-read so burned catches up.
        .onChange(of: flags.backfilling) { busy in
            if !busy { Task { await repo.refresh(); await reload() } }
        }
    }

    // MARK: - Catch up from strap

    /// Same gate as the Health screen's Sync now: `historyReady`, not `bonded` alone (a 5/MG sets `bonded`
    /// from live HR before it can serve history, and the offload would then be declined silently).
    private var canCatchUp: Bool { flags.connected && flags.bonded && flags.historyReady && !flags.backfilling }

    private var catchUpCaption: String {
        if flags.backfilling { return String(localized: "Pulls heart rate the strap stored while the app wasn't listening, then recalculates burned calories.") }
        if !flags.connected { return String(localized: "Connect your strap to pull its stored heart rate.") }
        if !canCatchUp { return String(localized: "Waiting for the strap to finish connecting.") }
        return String(localized: "Pulls heart rate the strap stored while the app wasn't listening, then recalculates burned calories.")
    }

    private var catchUpCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            NoopButton(flags.backfilling ? "Syncing…" : "Catch up from strap",
                       systemImage: "arrow.triangle.2.circlepath",
                       kind: .secondary, fullWidth: true) {
                ble.syncNow()
            }
            .disabled(!canCatchUp)
            Text(catchUpCaption)
                .font(StrandFont.footnote)
                .foregroundStyle(StrandPalette.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// A personal offset in kcal/day; it will be fitted to daily weigh-ins, so it is labelled as a stopgap.
    private var calibrationCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Stepper(value: $offset, in: -1500...1500, step: 50) {
                Text("Calibration: \(Int(offset)) kcal/day")
                    .font(StrandFont.subhead)
                    .foregroundStyle(StrandPalette.textPrimary)
            }
            Text("A personal offset added to every day's burn. It is meant to be fitted to your daily weigh-ins; until then leave it at 0.")
                .font(StrandFont.footnote)
                .foregroundStyle(StrandPalette.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var refreshButton: some View {
        Group {
            if refreshing {
                ProgressView().controlSize(.small)
            } else {
                Button { Task { await refresh() } } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(StrandFont.headline)
                        .foregroundStyle(StrandPalette.accent)
                }
                .buttonStyle(.plain)
            }
        }
        .accessibilityLabel("Refresh")
        .disabled(refreshing)
    }

    private var loadingCard: some View {
        StrandCard {
            ProgressView()
                .tint(StrandPalette.accent)
                .frame(maxWidth: .infinity, minHeight: 120)
        }
    }

    // MARK: - Outcome

    private var outcomeCard: some View {
        StrandCard {
            VStack(alignment: .leading, spacing: 6) {
                Text("Last \(range.rawValue) days")
                    .font(StrandFont.subhead)
                    .foregroundStyle(StrandPalette.textSecondary)
                if summary.countedDays > 0 {
                    let color = EnergyView.netColor(summary.netKcal)
                    Text(Self.kgText(summary.kg))
                        .font(StrandFont.rounded(40, weight: .bold))
                        .foregroundStyle(color)
                    Text(summary.netKcal > 0 ? String(localized: "Estimated weight gained")
                                              : String(localized: "Estimated fat lost"))
                        .font(StrandFont.headline)
                        .foregroundStyle(color)
                    Text("\(EnergyView.signed(summary.netKcal)) kcal net · \(summary.countedDays) of \(pastDayCount) days logged")
                        .font(StrandFont.subhead)
                        .foregroundStyle(StrandPalette.textSecondary)
                    if summary.lowCoverageDays > 0 {
                        Text("Days left out: \(summary.lowCoverageDays) (under \(Int(EnergyBalance.minCoverageHours)) h recorded)")
                            .font(StrandFont.footnote)
                            .foregroundStyle(StrandPalette.textTertiary)
                    }
                    if summary.incompleteIntakeDays > 0 {
                        Text("Days left out: \(summary.incompleteIntakeDays) (food log looks incomplete)")
                            .font(StrandFont.footnote)
                            .foregroundStyle(StrandPalette.textTertiary)
                    }
                } else {
                    Text("—")
                        .font(StrandFont.rounded(40, weight: .bold))
                        .foregroundStyle(StrandPalette.textTertiary)
                    Text("No complete days yet. A day counts once it has both burned and eaten.")
                        .font(StrandFont.subhead)
                        .foregroundStyle(StrandPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Data

    /// Loads the full window once; range changes only re-slice it.
    private func reload() async {
        let now = Date()
        today = Repository.dayString(now)
        let from = Repository.dayString(now.addingTimeInterval(-Double(Self.windowDays - 1) * 86_400))
        allDays = await repo.energyDays(from: from, to: today, lookback: Self.windowDays + 1, profile: profile)
        updateSummary()
        loaded = true
    }

    private func updateSummary() {
        summary = EnergyBalance.summary(days, bmrPerDay: Calories.restingKcalPerDay(profile: profile), excluding: today)
    }

    /// Fetch fresh data (Apple Health on iOS, then the store), then reload.
    private func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        #if os(iOS)
        if health.auth == .authorized { await health.sync(days: 7) }
        #endif
        await repo.refresh()
        await reload()
        refreshing = false
    }

    private static func kgText(_ kg: Double) -> String {
        let s = String(format: "%.2f", abs(kg))
        return (kg > 0 ? "+" : kg < 0 ? "−" : "") + s + " kg"
    }
}

extension ProfileStore {
    /// The analytics-layer profile, built the same way the engine builds it for `estimateDayEnergy`.
    var userProfile: UserProfile {
        UserProfile(weightKg: weightKg, heightCm: heightCm, age: Double(age), sex: sex, stepTicksPerStep: stepTicksPerStep)
    }
}

/// Hours elapsed in the local day so far, floored at 1 so a readout never divides by ~0 at midnight.
fileprivate func elapsedHoursToday(_ now: Date = Date()) -> Double {
    max(1.0, min(24.0, now.timeIntervalSince(Calendar.current.startOfDay(for: now)) / 3600))
}

extension Repository {
    /// Netto: burned vs eaten per day — the one read both the Energy screen and the Today Net Energy tile
    /// use, so the two can never disagree. Burned is the imported WHOOP export's day total where it exists,
    /// else the Netto burn (`NettoBurn`: resting for the whole day plus heart-rate activity, via
    /// `nettoDays`); never Apple Health active energy. Days with no heart rate keep NOOP's stored estimate.
    func energyDays(from: String, to: String, lookback: Int, profile: UserProfile) async -> [EnergyDay] {
        async let burned = exploreSeries(key: "energy_kcal", source: "my-whoop", days: lookback)
        async let intake = series(key: "calories_in", source: "apple-health", days: lookback)
        async let csvIntake = series(key: "calories_in", source: "nutrition-csv", days: lookback)
        async let netto = nettoDays(from: from, to: to, profile: profile)
        let days = EnergyBalance.days(burned: await burned, intake: await intake, fallbackIntake: await csvIntake,
                                      from: from, to: to)
        return EnergyBalance.applyNetto(days, netto: await netto,
                                        exportDays: await importedMetricDays(key: "energy_kcal", from: from, to: to))
    }

    /// Netto: the last 7 and 30 days' net energy through the SAME read and `EnergyBalance.summary` the Energy
    /// screen's W and M ranges use (today left out, low-coverage and incomplete-intake days excluded), so the
    /// Today tiles and that screen cannot disagree.
    func energyPeriodSummaries(profile: UserProfile) async -> (week: EnergySummary, month: EnergySummary) {
        let now = Date(), today = Repository.dayString(now)
        let all = await energyDays(from: Repository.dayString(now.addingTimeInterval(-29 * 86_400)), to: today,
                                   lookback: 31, profile: profile)
        let bmr = Calories.restingKcalPerDay(profile: profile)
        return (EnergyBalance.summary(Array(all.suffix(ExploreRange.week.rawValue)), bmrPerDay: bmr, excluding: today),
                EnergyBalance.summary(Array(all.suffix(ExploreRange.month.rawValue)), bmrPerDay: bmr, excluding: today))
    }
}

/// The two charts, split out so scrolling and tap-selection re-render only this view, not the whole screen.
private struct EnergyCharts: View {
    private struct Point: Identifiable {
        let day: EnergyDay
        let date: Date
        var id: String { day.day }
    }

    private let points: [Point]
    private let today: String
    private let visibleDays: Int
    private let historyEmpty: Bool
    @State private var selectedDate: Date?
    @State private var scrollX: Date   // only drives the iOS 17 / macOS 14 scroll binding

    init(days: [EnergyDay], today: String, visibleDays: Int, historyEmpty: Bool) {
        self.historyEmpty = historyEmpty
        // Parse each day once, not once per mark per render.
        let pts = days.compactMap { d in EnergyView.date(d.day).map { Point(day: d, date: $0) } }
        points = pts
        self.today = today
        self.visibleDays = visibleDays
        _scrollX = State(initialValue: Self.initialX(pts, visibleDays))
    }

    /// Open on the most recent window; earlier days are a swipe to the left.
    private static func initialX(_ points: [Point], _ visibleDays: Int) -> Date {
        (points.last?.date ?? Date()).addingTimeInterval(-Double(visibleDays - 1) * 86_400)
    }

    /// The tapped day, else the latest day with any value.
    private var readoutPoint: Point? {
        if let sel = selectedDate.map(Repository.dayString), let p = points.first(where: { $0.day.day == sel }) { return p }
        return points.last { $0.day.burned != nil || $0.day.intake != nil }
    }

    var body: some View {
        StrandCard {
            VStack(alignment: .leading, spacing: 14) {
                readout
                Chart {
                    selectionRule
                    ForEach(points) { p in
                        if let b = p.day.burned {
                            BarMark(x: .value("Day", p.date, unit: .day), y: .value("kcal", b))
                                .foregroundStyle(by: .value("Series", String(localized: "Burned")))
                                .position(by: .value("Series", String(localized: "Burned")))
                        }
                        if let i = p.day.intake {
                            BarMark(x: .value("Day", p.date, unit: .day), y: .value("kcal", i))
                                .foregroundStyle(by: .value("Series", String(localized: "Eaten")))
                                .position(by: .value("Series", String(localized: "Eaten")))
                        }
                    }
                }
                .chartForegroundStyleScale([String(localized: "Burned"): EnergyView.burnedColor,
                                            String(localized: "Eaten"): EnergyView.intakeColor])
                .chartLegend(position: .top, alignment: .leading)
                .energyInteraction(selection: $selectedDate, scrollX: $scrollX,
                                   initialX: Self.initialX(points, visibleDays), visibleDays: visibleDays)
                .frame(height: 200)

                Text("Net per day")
                    .font(StrandFont.subhead)
                    .foregroundStyle(StrandPalette.textSecondary)
                Chart {
                    selectionRule
                    RuleMark(y: .value("Zero", 0))
                        .foregroundStyle(StrandPalette.textTertiary)
                    ForEach(points) { p in
                        if let n = p.day.net {
                            BarMark(x: .value("Day", p.date, unit: .day), y: .value("kcal", n))
                                .foregroundStyle(EnergyView.netColor(n))
                                .opacity(p.day.day == today ? 0.45 : 1)   // in progress
                        }
                    }
                }
                .energyInteraction(selection: $selectedDate, scrollX: $scrollX,
                                   initialX: Self.initialX(points, visibleDays), visibleDays: visibleDays)
                .frame(height: 150)

                if historyEmpty {
                    Text("Strap connected, but it is not handing over stored history, so gaps won't be recovered.")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ChartContentBuilder private var selectionRule: some ChartContent {
        if let sel = selectedDate {
            RuleMark(x: .value("Day", sel, unit: .day))
                .foregroundStyle(StrandPalette.textTertiary.opacity(0.35))
        }
    }

    /// The values behind the tapped (or latest) day.
    private var readout: some View {
        let day = readoutPoint?.day
        return VStack(alignment: .leading, spacing: 8) {
            Text(readoutPoint.map { $0.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) } ?? "—")
                .font(StrandFont.headline)
                .foregroundStyle(StrandPalette.textPrimary)
            HStack(alignment: .top, spacing: 18) {
                stat(String(localized: "Burned"), day?.burned, EnergyView.burnedColor)
                stat(String(localized: "Eaten"), day?.intake, EnergyView.intakeColor)
                stat(String(localized: "Net"), day?.net,
                     day?.net.map(EnergyView.netColor) ?? StrandPalette.textTertiary, signed: true)
            }
            if let h = day?.coverageHours, let d = day {
                // Today is compared against the hours it has HAD, not 24: at noon a fully worn strap
                // would otherwise read "12 of 24 h" and look like a half-missing day.
                let span = d.day == today ? elapsedHoursToday() : 24.0
                Text("\(String(format: "%.1f", min(h, span))) of \(String(format: "%.0f", span)) h recorded")
                    .font(StrandFont.footnote)
                    .foregroundStyle(StrandPalette.textTertiary)
            }
            if let n = day?.netto { breakdown(n, total: day?.burned) }
            if let k = day?.noopKcal {
                Text("NOOP estimate: \(Int(k.rounded())) kcal")
                    .font(StrandFont.footnote)
                    .foregroundStyle(StrandPalette.textTertiary)
            }
            if let n = day?.netto {
                ForEach(n.gaps, id: \.start) { g in
                    Text("Strap history missing \(Self.timeRange(g.start, g.end))")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textTertiary)
                }
                ForEach(n.heatCandidates, id: \.start) { c in
                    Text("Possible sauna/heat \(Self.timeRange(c.start, c.end)) — counted as activity until confirmed")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textTertiary)
                }
                // Netto: ask about today's and yesterday's open spans right here, under the note.
                if let d = day?.day, d == today || d == Repository.dayString(Date().addingTimeInterval(-86_400)) {
                    NettoHeatCard(spans: n.heatCandidates)
                }
            }
        }
    }

    /// Resting, Active, Heat removed (if any), Calibration (if any), Total.
    private func breakdown(_ n: NettoDay, total: Double?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            line(String(localized: "Resting burn"), n.resting)
            line(String(localized: "Active"), n.active)
            if n.heatRemoved > 0 { line(String(localized: "Heat removed"), n.heatRemoved) }
            if n.offset != 0 { line(String(localized: "Calibration"), n.offset, signed: true) }
            line(String(localized: "Total"), total ?? n.total, strong: true)
        }
    }

    private func line(_ label: String, _ v: Double, signed: Bool = false, strong: Bool = false) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(signed ? EnergyView.signed(v) : "\(Int(v.rounded()))")
        }
        .font(strong ? StrandFont.subhead : StrandFont.footnote)
        .foregroundStyle(strong ? StrandPalette.textPrimary : StrandPalette.textSecondary)
    }

    private static func timeRange(_ a: Int, _ b: Int) -> String {
        let f = Date.FormatStyle().hour().minute()
        return "\(Date(timeIntervalSince1970: Double(a)).formatted(f))–\(Date(timeIntervalSince1970: Double(b)).formatted(f))"
    }

    private func stat(_ label: String, _ value: Double?, _ color: Color, signed: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased())
                .font(StrandFont.overline)
                .foregroundStyle(StrandPalette.textTertiary)
            Text(value.map { signed ? EnergyView.signed($0) : "\(Int($0.rounded()))" } ?? "—")
                .font(StrandFont.number(20))
                .foregroundStyle(value == nil ? StrandPalette.textTertiary : color)
        }
    }
}

private extension View {
    /// Tap-to-inspect plus horizontal scrolling, shared by both charts.
    /// Selection/scroll need iOS 17 / macOS 14; `initialX` (no per-frame state write) needs iOS 18 / macOS 15,
    /// older systems fall back to the scroll-position binding; macOS 13 keeps a static chart.
    @ViewBuilder
    func energyInteraction(selection: Binding<Date?>, scrollX: Binding<Date>, initialX: Date,
                           visibleDays: Int) -> some View {
        if #available(iOS 18, macOS 15, *) {
            self.chartXSelection(value: selection)
                .chartScrollableAxes(.horizontal)
                .chartXVisibleDomain(length: Double(visibleDays) * 86_400)
                .chartScrollPosition(initialX: initialX)
        } else if #available(iOS 17, macOS 14, *) {
            self.chartXSelection(value: selection)
                .chartScrollableAxes(.horizontal)
                .chartXVisibleDomain(length: Double(visibleDays) * 86_400)
                .chartScrollPosition(x: scrollX)
        } else {
            self
        }
    }
}
