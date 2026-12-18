import SwiftUI
import StrandAnalytics
import StrandDesign
import WhoopProtocol
import WhoopStore

// MARK: - Pure model (testable)

/// What the Effort page shows for one day, from the same `StrainScorer.explain` (which calls `strain`).
enum EffortDetailModel {
    static let gateTolerance = 0.05

    enum OpaqueReason: Equatable { case whoopImport, earlierSettings }

    enum Mode {
        case decomposed(EffortExplanation)
        case opaque(OpaqueReason)
        case noScore
    }

    /// `shown` is `effectiveEffort(live, stored)`; `storedSource` the series that supplied the stored value
    /// (nil when only a live value exists, which this very recompute produced).
    static func mode(shown: Double?, storedSource: String?, ex: EffortExplanation?) -> Mode {
        guard let shown else { return .noScore }
        if let storedSource, !storedSource.hasSuffix("-noop") { return .opaque(.whoopImport) }
        if let ex, abs(ex.score - shown) <= gateTolerance { return .decomposed(ex) }
        return .opaque(.earlierSettings)
    }

    /// Integer (/100) or one-decimal (/21) shares that sum to the displayed score at display resolution.
    static func rounded(_ shares: [Double], score: Double, scale: EffortScale) -> [Double] {
        let mult = scale == .whoop ? 10.0 : 1.0
        let f = UnitFormatter.effortValue(1, scale: scale) * mult
        let ints = NettoRounding.largestRemainder(shares.map { $0 * f }, target: Int((score * f).rounded()))
        return ints.map { Double($0) / mult }
    }

    static func number(_ v: Double, scale: EffortScale) -> String {
        String(format: scale == .whoop ? "%.1f" : "%.0f", locale: AppLanguage.activeLocale, v)
    }

    /// "145-159 bpm" for zone `z` (1...5), "176+ bpm" for the top zone.
    static func bpmRange(_ ex: EffortExplanation, zone z: Int) -> String {
        let lo = ex.zoneLowBpm[z - 1]
        return z == 5 ? "\(lo)+ bpm" : "\(lo)\u{2013}\(ex.zoneLowBpm[z] - 1) bpm"
    }

    /// Zone-weighted minutes (TRIMP), minutes in zones 1-2, minutes in zones 3-5.
    static func weekValues(_ ex: EffortExplanation) -> (load: Double, low: Double, high: Double) {
        let m = ex.zoneMinutes
        return (ex.trimp, m[1] + m[2], m[3] + m[4] + m[5])
    }
}

// MARK: - View

struct EffortDetailView: View {
    @EnvironmentObject private var repo: Repository
    @EnvironmentObject private var profile: ProfileStore
    @AppStorage(UnitPrefs.effortScaleKey) private var effortScaleRaw = EffortScale.hundred.rawValue
    @AppStorage(DayCycleMode.storageKey) private var dayCycleModeRaw = DayCycleMode.sleepOnset.rawValue
    @State private var offset: Int
    @State private var stored: ResolvedMetricPoint?
    @State private var ex: EffortExplanation?
    @State private var activities: [(name: String, window: String, points: Double)] = []
    @State private var outside: Double = 0
    @State private var loaded = false
    @State private var detailMetric: MetricDescriptor?
    /// 7 days ending on the selected day; filled after the main content shows. nil value = no score that day.
    @State private var week: [(day: String, v: (load: Double, low: Double, high: Double)?)] = []

    init(dayOffset: Int) { _offset = State(initialValue: dayOffset) }

    private var scale: EffortScale { EffortScale(rawValue: effortScaleRaw) ?? .hundred }

    private var maxOffset: Int {
        LiquidTodayView.maxDayOffset(earliestDayKey: repo.freshness.earliestDay,
                                     todayKey: Repository.logicalDayKey(Date()))
    }

    private func key(offsetBack n: Int) -> String {
        if n == 0, let t = repo.today?.day { return t }
        let base = Repository.logicalDay(Date())
        return Repository.localDayKey(Calendar.current.date(byAdding: .day, value: -n, to: base) ?? base)
    }

    private var shown: Double? {
        StrainScorer.effectiveEffort(live: offset == 0 ? ex?.score : nil, stored: stored?.value)
    }

    private var mode: EffortDetailModel.Mode {
        EffortDetailModel.mode(shown: shown, storedSource: stored?.source, ex: ex)
    }

    var body: some View {
        ScreenScaffold(title: "Effort") {
            VStack(alignment: .leading, spacing: NoopMetrics.sectionGap) {
                DayNavigator(offset: $offset, maxOffset: maxOffset, haloOnText: false)
                if loaded { content } else { Color.clear.frame(height: 160) }
                if loaded { weekCharts }
                if let m = MetricCatalog.all.first(where: { $0.key == HeroRingMetric.effort }) {
                    MetricDetailView(metric: m, embedded: true)
                }
            }
        }
        .navigationDestination(isPresented: Binding(get: { detailMetric != nil }, set: { if !$0 { detailMetric = nil } })) {
            if let m = detailMetric { MetricDetailView(metric: m) }
        }
        .task(id: "\(offset)-\(repo.refreshSeq)-\(dayCycleModeRaw)") { await load() }
    }

    // MARK: Loading

    /// Same window rule as `LiquidTodayView.load`: the sleep-onset cycle when markers exist, else the calendar day.
    private func window(day: String, markers: [(day: String, value: Double)]) -> ClosedRange<Int>? {
        guard let start = NettoDayKeys.startOfDay(day) else { return nil }
        let isToday = day == key(offsetBack: 0)
        let next = NettoDayKeys.shifted(day, by: 1)
        let calFrom = Int(start.timeIntervalSince1970)
        let calTo = isToday ? Int(Date().timeIntervalSince1970)
            : Int((Calendar.current.date(byAdding: .day, value: 1, to: start) ?? start).timeIntervalSince1970)
        let from = markers.last(where: { $0.day == day }).map { Int($0.value) } ?? calFrom
        let toExclusive = markers.last(where: { $0.day == next }).map { Int($0.value) } ?? calTo
        return from...max(from, toExclusive - 1)
    }

    private func explain(day: String, markers: [(day: String, value: Double)],
                         blocks bl: [(start: Int, end: Int)]) async -> EffortExplanation? {
        guard let w = window(day: day, markers: markers) else { return nil }
        let hr = await repo.hrSamples(from: w.lowerBound, to: w.upperBound, limit: 200_000)
        let row = await repo.computedDailyRow(day: day) ?? repo.days.first { $0.day == day }
        let rhr = row?.restingHr.map(Double.init) ?? StrainScorer.defaultRestingHR
        let maxHR = profile.effortHRmax, method = PuffinExperiment.effortMethod, sex = profile.sex
        // Pure work over up to ~80k samples: off the main actor.
        return await Task.detached(priority: .utility) {
            StrainScorer.explain(hr, maxHR: maxHR, restingHR: rhr, method: method, sex: sex, blocks: bl)
        }.value
    }

    private func load() async {
        let day = key(offsetBack: offset)
        let markers = DayCycleMode.persisted(dayCycleModeRaw) == .sleepOnset
            ? await repo.exploreSeries(key: DayCycleIntelligenceIntegration.onsetKey, source: "my-whoop") : []
        stored = await repo.resolvedSeries(key: "strain", source: Repository.whoopSource, from: day, to: day)
            .points.first { $0.day == day }
        let rows = await repo.workoutRows()
        let w = window(day: day, markers: markers)
        let picked = rows.filter { r in w.map { r.endTs >= $0.lowerBound && r.startTs <= $0.upperBound } ?? false }
            .sorted { $0.startTs < $1.startTs }
        let e = await explain(day: day, markers: markers, blocks: picked.map { (start: $0.startTs, end: $0.endTs) })
        ex = e
        activities = e.map { x in picked.indices.map { i in
            (picked[i].sport, Self.windowText(picked[i]), x.blockPoints[i]) } } ?? []
        outside = e?.outsidePoints ?? 0
        loaded = true
        // The other six days, one at a time, so the top of the page never waits on them.
        var out: [(day: String, v: (load: Double, low: Double, high: Double)?)] = []
        for n in stride(from: 6, through: 1, by: -1) {
            let d = NettoDayKeys.shifted(day, by: -n)
            let x = await explain(day: d, markers: markers, blocks: [])
            out.append((d, x.map(EffortDetailModel.weekValues)))
            if Task.isCancelled { return }
        }
        out.append((day, e.map(EffortDetailModel.weekValues)))
        week = out
    }

    /// One reused `HH:mm` formatter for every activity row's window label instead of allocating a
    /// `DateFormatter` per workout. Same fixed pattern and locale behavior as the old per-call one.
    private static let windowFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    /// "HH:mm–HH:mm" window for one workout row, formatted by a caller-supplied formatter so the
    /// production path reuses `windowFormatter` and tests can pin locale behavior.
    nonisolated static func windowText(_ r: WorkoutRow, using formatter: DateFormatter) -> String {
        let start = formatter.string(from: Date(timeIntervalSince1970: Double(r.startTs)))
        let end = formatter.string(from: Date(timeIntervalSince1970: Double(r.endTs)))
        return "\(start)\u{2013}\(end)"
    }

    private static func windowText(_ r: WorkoutRow) -> String {
        windowText(r, using: windowFormatter)
    }

    // MARK: Week cards

    @ViewBuilder private var weekCharts: some View {
        if !week.isEmpty {
            let sel = key(offsetBack: offset)
            let defs: [(String, ((load: Double, low: Double, high: Double)) -> Double)] = [
                (String(localized: "Load (zone-weighted min)"), { $0.load }),
                (String(localized: "Minutes in zones 1\u{2013}2"), { $0.low }),
                (String(localized: "Minutes in zones 3\u{2013}5"), { $0.high }),
            ]
            ForEach(defs.indices, id: \.self) { i in
                WeekMetricChart(title: defs[i].0, format: { String(Int($0.rounded())) },
                                points: week.map { .init(dayKey: $0.day, value: $0.v.map(defs[i].1)) },
                                selectedDayKey: sel, tint: StrandPalette.effortColor,
                                onTap: MetricCatalog.all.first(where: { $0.key == "strain" }).map { m in { detailMetric = m } })
            }
        }
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        switch mode {
        case .decomposed(let x):
            header(score: x.score, badge: nil)
            Text("Shares of today's load. Effort zones use your resting HR and max HR, so their bpm ranges differ from the zones on the workout page.")
                .font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            zoneRows(x)
            activityRows(x)
            footnote(String(localized: "Effort zones from resting HR \(Int(x.restingHR.rounded())) and max \(Int(x.maxHR.rounded()))."))
        case .opaque(let reason):
            header(score: shown, badge: reason == .whoopImport ? String(localized: "Scored by WHOOP")
                                                               : String(localized: "Scored with earlier settings"))
            footnote(String(localized: "This day cannot be broken down into zones."))
        case .noScore:
            header(score: nil, badge: nil)
            Text("No Effort score for this day.").font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
        }
    }

    private func header(score: Double?, badge: String?) -> some View {
        HStack(spacing: 16) {
            LiquidScoreGauge(score: score.map { UnitFormatter.effortValue($0, scale: scale) },
                             tint: StrandPalette.effortColor, diameter: 78, animated: true,
                             maxValue: scale == .whoop ? 21 : 100, decimals: scale == .whoop ? 1 : 0).id(offset)
            if let badge {
                Text(badge).font(StrandFont.captionNumber).foregroundStyle(StrandPalette.textSecondary)
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(StrandPalette.textTertiary.opacity(0.18), in: Capsule())
            }
            Spacer(minLength: 0)
        }
    }

    private func footnote(_ text: String) -> some View {
        Text(text).font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func zoneRows(_ x: EffortExplanation) -> some View {
        let pts = EffortDetailModel.rounded(x.zonePoints, score: x.score, scale: scale)
        let order = (1...5).filter { x.zoneMinutes[$0] > 0 }.sorted { pts[$0 - 1] > pts[$1 - 1] }
        let maxPts = max(pts.max() ?? 1, 0.1)
        return card(title: String(localized: "Effort zones")) {
            ForEach(order, id: \.self) { z in
                line(String(localized: "Zone \(z) (\(EffortDetailModel.bpmRange(x, zone: z))) \u{00B7} \(Int(x.zoneMinutes[z].rounded())) min"),
                     value: pts[z - 1], max: maxPts)
            }
        }
    }

    @ViewBuilder private func activityRows(_ x: EffortExplanation) -> some View {
        if !activities.isEmpty {
            let all = activities.map(\.points) + [outside]
            let pts = EffortDetailModel.rounded(all, score: x.score, scale: scale)
            let maxPts = max(pts.max() ?? 1, 0.1)
            card(title: String(localized: "By activity")) {
                ForEach(activities.indices, id: \.self) { i in
                    if pts[i] > 0 {
                        line("\(activities[i].name) \(activities[i].window)", value: pts[i], max: maxPts)
                    }
                }
                line(String(localized: "Outside logged activities"), value: pts[activities.count], max: maxPts)
            }
        }
    }

    private func card<C: View>(title: String, @ViewBuilder _ rows: @escaping () -> C) -> some View {
        NoopCard(padding: 18, tint: StrandPalette.effortColor) {
            VStack(alignment: .leading, spacing: NoopMetrics.rowSpacing) {
                Text(title).strandOverline()
                rows()
            }
        }
    }

    private func line(_ label: String, value: Double, max: Double) -> some View {
        VStack(alignment: .leading, spacing: NoopMetrics.space2) {
            HStack(alignment: .firstTextBaseline) {
                Text(label).font(StrandFont.subhead).foregroundStyle(StrandPalette.textPrimary)
                Spacer(minLength: 8)
                Text(EffortDetailModel.number(value, scale: scale)).font(StrandFont.captionNumber)
                    .foregroundStyle(StrandPalette.textSecondary)
            }
            PipBar(value: value, range: 0...max, segments: 16, tint: StrandPalette.effortColor, height: 6)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}
