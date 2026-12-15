import SwiftUI
import StrandAnalytics
import StrandDesign
import WhoopStore

// MARK: - Pure model (testable)

/// What the Rest page shows for one day, from the same `Rest.explain` the stored `sleep_performance` is
/// built with. Nothing here scores anything itself.
enum RestDetailModel {
    static let gateTolerance = 0.05

    enum OpaqueReason: Equatable { case whoopImport, earlierScoring }

    enum Mode {
        case decomposed(RestExplanation)
        case opaque(OpaqueReason)
        case noScore
    }

    static func mode(stored: Double?, source: String?, own: DailyMetric?) -> Mode {
        guard let stored else { return .noScore }
        guard let source, source.hasSuffix("-noop") else { return .opaque(.whoopImport) }
        if let own, let ex = AnalyticsEngine.Rest.explain(daily: own), abs(ex.score - stored) <= gateTolerance {
            return .decomposed(ex)
        }
        return .opaque(.earlierScoring)
    }

    /// Scored terms by points lost, largest first; consistency is never ranked (it is a fixed 5 of 10).
    static func rankedScored(_ ex: RestExplanation) -> [Int] {
        ex.factors.indices.filter { ex.factors[$0].kind != .consistency }
            .sorted { ex.factors[$0].lost > ex.factors[$1].lost }
    }

    static func label(_ k: RestFactorKind) -> String {
        switch k {
        case .duration: return String(localized: "Time asleep")
        case .efficiency: return String(localized: "Efficiency")
        case .restorative: return String(localized: "Restorative sleep")
        case .consistency: return String(localized: "Consistency")
        }
    }

    /// "7:55" from minutes.
    static func hm(_ minutes: Double) -> String {
        let m = Int(minutes.rounded())
        return String(format: "%d:%02d", m / 60, m % 60)
    }

    static func pct(_ share: Double) -> String { "\(Int((share * 100).rounded()))%" }

    /// The top drag by points lost (at least 1 whole point), from the same integers the rows show.
    /// Never names consistency.
    static func summary(_ ex: RestExplanation) -> String {
        let pts = ex.displayPoints
        for i in rankedScored(ex) {
            let lostPts = Int((ex.factors[i].weight * 100).rounded()) - pts[i]
            if lostPts >= 1 { return String(localized: "\(label(ex.factors[i].kind)) cost \(lostPts).") }
        }
        return String(localized: "No scored term lost a point.")
    }
}

// MARK: - View

struct RestDetailView: View {
    @EnvironmentObject private var repo: Repository
    @State private var offset: Int
    @State private var stored: ResolvedMetricPoint?
    /// The day the score belongs to: the selected day, or last night when today has no row yet (like the hero).
    @State private var shownDay = ""
    @State private var own: DailyMetric?
    @State private var imported: [(label: String, text: String)] = []
    @State private var loaded = false
    @State private var detailMetric: MetricDescriptor?
    @State private var week: [(day: String, row: DailyMetric?, merged: DailyMetric?)] = []

    init(dayOffset: Int) { _offset = State(initialValue: dayOffset) }

    private var maxOffset: Int {
        LiquidTodayView.maxDayOffset(earliestDayKey: repo.freshness.earliestDay,
                                     todayKey: Repository.logicalDayKey(Date()))
    }

    private func key(offsetBack n: Int) -> String {
        if n == 0, let t = repo.today?.day { return t }
        let base = Repository.logicalDay(Date())
        return Repository.localDayKey(Calendar.current.date(byAdding: .day, value: -n, to: base) ?? base)
    }

    private var mode: RestDetailModel.Mode {
        RestDetailModel.mode(stored: stored?.value, source: stored?.source, own: own)
    }

    var body: some View {
        ScreenScaffold(title: "Rest") {
            VStack(alignment: .leading, spacing: NoopMetrics.sectionGap) {
                DayNavigator(offset: $offset, maxOffset: maxOffset, haloOnText: false)
                if loaded { content } else { Color.clear.frame(height: 160) }
                if loaded { weekCharts }
                if let m = MetricCatalog.all.first(where: { $0.key == HeroRingMetric.rest }) {
                    MetricDetailView(metric: m, embedded: true)
                }
            }
        }
        .navigationDestination(isPresented: Binding(get: { detailMetric != nil }, set: { if !$0 { detailMetric = nil } })) {
            if let m = detailMetric { MetricDetailView(metric: m) }
        }
        .task(id: "\(offset)-\(repo.refreshSeq)") { await load() }
    }

    private func load() async {
        let day = key(offsetBack: offset)
        let from = NettoDayKeys.shifted(day, by: -8)
        let pts = await repo.resolvedSeries(key: "sleep_performance", source: Repository.whoopSource,
                                            from: from, to: day).points
        var point = pts.first { $0.day == day }
        // The Today hero carries last night's Rest while today has no row; resolve the same way.
        if point == nil, offset == 0, let last = pts.last,
           TodayView.freshRestScore(todayValue: nil, lastDay: last.day, lastValue: last.value,
                                    isTodaySelected: true, todayKey: day) != nil { point = last }
        shownDay = point?.day ?? day
        stored = point
        own = await repo.computedDailyRow(day: shownDay)
        var inputs: [(label: String, text: String)] = []
        if case .opaque = mode {
            func one(_ k: String) async -> Double? {
                await repo.resolvedSeries(key: k, source: Repository.whoopSource, from: shownDay, to: shownDay)
                    .points.first { $0.day == shownDay }?.value
            }
            if let v = await one("sleep_total_min") { inputs.append((String(localized: "Time asleep"), RestDetailModel.hm(v))) }
            if let v = await one("sleep_need_min") { inputs.append((String(localized: "Sleep need (WHOOP)"), RestDetailModel.hm(v))) }
            if let v = await one("sleep_efficiency") { inputs.append((String(localized: "Efficiency"), "\(Int((v <= 1.5 ? v * 100 : v).rounded()))%")) }
            if let v = await one("restorative_pct") { inputs.append((String(localized: "Restorative sleep"), "\(Int(v.rounded()))%")) }
            if let v = await one("sleep_consistency") { inputs.append((String(localized: "Consistency"), "\(Int(v.rounded()))%")) }
        }
        imported = inputs
        var rows: [(day: String, row: DailyMetric?, merged: DailyMetric?)] = []
        for n in stride(from: 6, through: 0, by: -1) {
            let k = NettoDayKeys.shifted(shownDay, by: -n)
            rows.append((k, n == 0 ? own : await repo.computedDailyRow(day: k), repo.days.first { $0.day == k }))
        }
        week = rows
        loaded = true
    }

    // MARK: Week cards

    private enum Term: CaseIterable { case asleep, efficiency, restorative }

    /// Own row first, else the merged `repo.days` row (as the Charge page's `chartValue`).
    private static func value(_ t: Term, own: DailyMetric?, merged: DailyMetric?) -> Double? {
        func v(_ r: DailyMetric?) -> Double? {
            guard let r, let tst = r.totalSleepMin, tst > 0 else { return nil }
            switch t {
            case .asleep: return tst / 60
            case .efficiency: return r.efficiency.map { $0 * 100 }
            case .restorative:
                return r.deepMin == nil && r.remMin == nil ? nil : ((r.deepMin ?? 0) + (r.remMin ?? 0)) / tst * 100
            }
        }
        return v(own) ?? v(merged)
    }

    @ViewBuilder private var weekCharts: some View {
        ForEach(Term.allCases, id: \.self) { t in
            WeekMetricChart(title: Self.title(t),
                            format: { t == .asleep ? RestDetailModel.hm($0 * 60) : String(Int($0.rounded())) },
                            points: week.map { .init(dayKey: $0.day, value: Self.value(t, own: $0.row, merged: $0.merged)) },
                            selectedDayKey: shownDay, tint: StrandPalette.restColor,
                            onTap: MetricCatalog.all.first(where: { $0.key == "sleep_performance" }).map { m in { detailMetric = m } })
        }
    }

    private static func title(_ t: Term) -> String {
        switch t {
        case .asleep: return String(localized: "Time asleep (h:mm)")
        case .efficiency: return String(localized: "Efficiency (%)")
        case .restorative: return String(localized: "Restorative share (%)")
        }
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        switch mode {
        case .decomposed(let ex):
            header(score: ex.score, badge: nil)
            Text(RestDetailModel.summary(ex)).font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Best possible today: \(Int(ex.bestPossible.rounded()))")
                .font(StrandFont.captionNumber).foregroundStyle(StrandPalette.textSecondary)
            factorRows(ex)
            if let o = own, let asleep = o.totalSleepMin, SleepView.isStagingLowConfidence(
                asleepMin: asleep, deepMin: o.deepMin ?? 0, remMin: o.remMin ?? 0, efficiency: o.efficiency ?? 0) {
                footnote(String(localized: "Stage split flagged low confidence: high efficiency with very little deep or REM. The restorative term may be an estimate miss."))
            }
        case .opaque(let reason):
            header(score: stored?.value, badge: reason == .whoopImport ? String(localized: "Scored by WHOOP")
                                                                        : String(localized: "Scored with earlier settings"))
            if !imported.isEmpty {
                NoopCard(padding: 18, tint: StrandPalette.restColor) {
                    VStack(spacing: NoopMetrics.rowSpacing) {
                        ForEach(imported.indices, id: \.self) { i in
                            HStack {
                                Text(imported[i].label).font(StrandFont.subhead).foregroundStyle(StrandPalette.textPrimary)
                                Spacer()
                                Text(imported[i].text).font(StrandFont.captionNumber).foregroundStyle(StrandPalette.textSecondary)
                            }
                        }
                    }
                }
            }
            footnote(String(localized: "This day cannot be broken down into points."))
        case .noScore:
            header(score: nil, badge: nil)
            Text("No Rest score for this day.").font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
        }
    }

    private func header(score: Double?, badge: String?) -> some View {
        HStack(spacing: 16) {
            LiquidScoreGauge(score: score, tint: StrandPalette.restColor, diameter: 78, animated: true).id(offset)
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

    private func factorRows(_ ex: RestExplanation) -> some View {
        let pts = ex.displayPoints
        let order = RestDetailModel.rankedScored(ex) + ex.factors.indices.filter { ex.factors[$0].kind == .consistency }
        return NoopCard(padding: 18, tint: StrandPalette.restColor) {
            VStack(spacing: NoopMetrics.rowSpacing) {
                ForEach(order, id: \.self) { i in RestFactorRow(factor: ex.factors[i], points: pts[i]) }
            }
        }
    }
}

/// One term: label and "earned / max" chip, the value against its target, and a bar of earned over max.
private struct RestFactorRow: View {
    let factor: RestFactor
    let points: Int

    private var maxPts: Int { Int((factor.weight * 100).rounded()) }   // consistency shows its real 10; "best possible" carries the 95
    private var scored: Bool { factor.kind != .consistency }

    private var valueLine: String {
        switch factor.kind {
        case .duration:
            return String(localized: "\(RestDetailModel.hm(factor.value)) of \(RestDetailModel.hm(factor.target ?? 480)) (Rest's target)")
        case .efficiency:
            return String(localized: "\(RestDetailModel.pct(factor.value)) of time in bed asleep")
        case .restorative:
            return String(localized: "Deep + REM \(RestDetailModel.pct(factor.value)) vs 50%") + " \u{00B7} "
                + String(localized: "deep \(RestDetailModel.pct(factor.deepShare ?? 0)) vs 13%")
        case .consistency:
            return String(localized: "Not scored, fixed 5 of 10")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: NoopMetrics.space2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(RestDetailModel.label(factor.kind)).font(StrandFont.subhead)
                    .foregroundStyle(scored ? StrandPalette.textPrimary : StrandPalette.textTertiary)
                Spacer(minLength: 8)
                Text("\(points) / \(maxPts)").font(StrandFont.captionNumber)
                    .foregroundStyle(scored ? StrandPalette.textSecondary : StrandPalette.textTertiary)
            }
            Text(valueLine).font(StrandFont.caption).foregroundStyle(StrandPalette.textTertiary)
            if scored {
                PipBar(value: factor.earned, range: 0...max(1, factor.weight * 100), segments: 16,
                       tint: StrandPalette.restColor, height: 6).accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Day-key arithmetic shared by the Rest and Effort pages.
enum NettoDayKeys {
    private static let parser: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func shifted(_ day: String, by days: Int) -> String {
        guard let d = parser.date(from: day),
              let s = Calendar.current.date(byAdding: .day, value: days, to: d) else { return day }
        return Repository.localDayKey(s)
    }

    static func startOfDay(_ day: String) -> Date? { parser.date(from: day).map { Calendar.current.startOfDay(for: $0) } }
}
