import SwiftUI
import StrandAnalytics
import StrandDesign
import WhoopStore

// MARK: - Pure model (testable)

/// What the Charge page shows for one day, derived from the same `RecoveryScorer.explain` every other
/// Charge screen reads. Nothing here scores anything itself.
enum ChargeDetailModel {
    /// `explain(...).score` must reproduce the stored day score this closely before the page decomposes it.
    static let gateTolerance = 0.05

    enum OpaqueReason: Equatable { case whoopImport, earlierBaseline }

    enum Mode {
        case decomposed(ChargeExplanation)
        case opaque(OpaqueReason)
        case noScore
    }

    /// Rebuild the engine's own call for a day from its own ("-noop") row; the SAME inputs as
    /// `IntelligenceEngine.recomputeRecovery` (sleep quality = Rest composite / 100, else efficiency).
    static func explanation(own: DailyMetric?, baselines: ChargeBaselines.Resolved?) -> ChargeExplanation? {
        guard let own, let hrv = own.avgHrv, let rhr = own.restingHr, let b = baselines else { return nil }
        let rest = AnalyticsEngine.Rest.composite(daily: own).map { $0 / 100.0 } ?? own.efficiency
        return RecoveryScorer.explain(hrv: hrv, rhr: Double(rhr), resp: own.respRateBpm,
                                      hrvBaseline: b.hrv, rhrBaseline: b.restingHR, respBaseline: b.resp,
                                      sleepPerf: rest, skinTempDev: own.skinTempDevC)
    }

    /// `stored` is the day's resolved Charge and `source` the series that supplied it.
    static func mode(stored: Double?, source: String?, own: DailyMetric?,
                     baselines: ChargeBaselines.Resolved?) -> Mode {
        guard let stored else { return .noScore }
        guard let source, source.hasSuffix("-noop") else { return .opaque(.whoopImport) }
        if let ex = explanation(own: own, baselines: baselines),
           abs(ex.score - stored) <= gateTolerance { return .decomposed(ex) }
        return .opaque(.earlierBaseline)
    }

    static func signed(_ n: Int) -> String { n > 0 ? "+\(n)" : n < 0 ? "\u{2212}\(abs(n))" : "0" }

    /// "HRV 4% below your baseline (-7)" for one factor.
    static func phrase(_ f: ChargeFactor, points: Int) -> String {
        let p = signed(points)
        let diff = f.value - (f.baseline ?? f.value)
        switch f.kind {
        case .hrv:
            let pct = max(1, Int(abs(diff / max(f.baseline ?? 1, 1e-9) * 100).rounded()))
            return diff < 0 ? String(localized: "HRV \(pct)% below your baseline (\(p))")
                            : String(localized: "HRV \(pct)% above your baseline (\(p))")
        case .restingHR:
            let n = max(1, Int(abs(diff).rounded()))
            return diff < 0 ? String(localized: "Resting HR \(n) bpm lower than usual (\(p))")
                            : String(localized: "Resting HR \(n) bpm higher than usual (\(p))")
        case .respiration:
            let n = String(format: "%.1f", locale: AppLanguage.activeLocale, abs(diff))
            return diff < 0 ? String(localized: "Respiration \(n) br/min lower than usual (\(p))")
                            : String(localized: "Respiration \(n) br/min higher than usual (\(p))")
        case .sleepQuality:
            return String(localized: "Sleep quality \(Int(f.value.rounded())) against 85 (\(p))")
        case .skinTemp:
            let t = String(format: "%.1f", locale: AppLanguage.activeLocale, abs(f.value))
            return String(localized: "Skin temperature \(t) \u{00B0}C from normal (\(p))")
        }
    }

    /// The top drag and the top helper (at least 1 point each), from the same rounded integers the rows show.
    static func summary(_ ex: ChargeExplanation) -> String {
        let pts = ex.displayPoints
        let idx = Array(ex.factors.indices)
        var parts: [String] = []
        if let d = idx.filter({ pts[$0] <= -1 }).min(by: { pts[$0] < pts[$1] }) {
            parts.append(phrase(ex.factors[d], points: pts[d]))
        }
        if let h = idx.filter({ pts[$0] >= 1 }).max(by: { pts[$0] < pts[$1] }) {
            parts.append(phrase(ex.factors[h], points: pts[h]))
        }
        return parts.joined(separator: ". ") + (parts.isEmpty ? "" : ".")
    }

    /// Shown only while imported WHOOP nights still seed the HRV baseline.
    static func baselineNote(_ b: ChargeBaselines.Resolved?) -> String? {
        guard let h = b?.hrvHistory, h.seededByImport else { return nil }
        let own = h.ownValidNights, imp = h.importedNights, handoff = Baselines.minNightsTrust
        return String(localized: "Baseline: \(own) of your own nights + \(imp) imported WHOOP nights. Own nights take over at \(handoff).")
    }

    /// "58 at your baselines, +6 from last night".
    static func caption(_ ex: ChargeExplanation, previous: Double?) -> String {
        let neutral = Int(ex.neutralScore.rounded())
        var s = String(localized: "\(neutral) at your baselines")
        if let previous {
            let d = signed(Int(ex.score.rounded()) - Int(previous.rounded()))
            s += " \u{00B7} " + String(localized: "\(d) from last night")
        }
        return s
    }
}

// MARK: - View

struct ChargeDetailView: View {
    @EnvironmentObject private var repo: Repository
    @State private var offset: Int
    @State private var stored: ResolvedMetricPoint?
    @State private var previous: Double?
    @State private var own: DailyMetric?
    @State private var loaded = false
    @State private var detailMetric: MetricDescriptor?
    /// The 7 days ending on the selected day: day key and that day's own computed row (nil = no data).
    /// `row` is the day's own NOOP row; `merged` the app-wide merged row, so imported WHOOP days still chart.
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

    private var mode: ChargeDetailModel.Mode {
        ChargeDetailModel.mode(stored: stored?.value, source: stored?.source, own: own,
                               baselines: repo.chargeBaselines)
    }

    var body: some View {
        ScreenScaffold(title: "Charge") {
            VStack(alignment: .leading, spacing: NoopMetrics.sectionGap) {
                DayNavigator(offset: $offset, maxOffset: maxOffset, haloOnText: false)
                if loaded { content } else { Color.clear.frame(height: 160) }
                if loaded { factorCharts }
                if let m = MetricCatalog.all.first(where: { $0.key == HeroRingMetric.charge }) {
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
        let day = key(offsetBack: offset), prevDay = key(offsetBack: offset + 1)
        async let res = repo.resolvedSeries(key: "recovery", source: Repository.whoopSource, from: prevDay, to: day)
        let row = await repo.computedDailyRow(day: day)
        let pts = await res.points
        own = row
        stored = pts.first { $0.day == day }
        previous = pts.first { $0.day == prevDay }?.value
        var rows: [(day: String, row: DailyMetric?, merged: DailyMetric?)] = []
        for n in stride(from: offset + 6, through: offset, by: -1) {
            let k = key(offsetBack: n)
            rows.append((k, n == offset ? row : await repo.computedDailyRow(day: k), repo.days.first { $0.day == k }))
        }
        week = rows
        loaded = true
    }

    /// The factors this day's Charge counts or could count, in a fixed order; each chart reads the SAME
    /// per-day row field the factor rows are built from (`explanation(own:)`).
    private var chartKinds: [ChargeFactorKind] {
        let kinds: Set<ChargeFactorKind>
        switch mode {
        case .decomposed(let ex): kinds = Set(ex.factors.map(\.kind)).union(ex.dropped)
        case .opaque: kinds = [.hrv, .restingHR, .respiration]
        case .noScore: kinds = []
        }
        return [.hrv, .restingHR, .respiration, .sleepQuality, .skinTemp].filter(kinds.contains)
    }

    /// The day's own row when it exists (the selected day then equals its factor row); otherwise the merged row,
    /// except skin temp, which imports store as absolute °C rather than a deviation.
    private static func chartValue(_ k: ChargeFactorKind, own: DailyMetric?, merged: DailyMetric?) -> Double? {
        value(k, own) ?? (k == .skinTemp ? nil : value(k, merged))
    }

    private static func value(_ k: ChargeFactorKind, _ r: DailyMetric?) -> Double? {
        guard let r else { return nil }
        switch k {
        case .hrv: return r.avgHrv
        case .restingHR: return r.restingHr.map(Double.init)
        case .respiration: return r.respRateBpm
        case .sleepQuality: return AnalyticsEngine.Rest.composite(daily: r) ?? r.efficiency.map { $0 * 100 }
        case .skinTemp: return r.skinTempDevC
        }
    }

    private static func catalogKey(_ k: ChargeFactorKind) -> String {
        switch k {
        case .hrv: return "hrv"
        case .restingHR: return "rhr"
        case .respiration: return "resp_rate"
        case .sleepQuality: return "sleep_performance"
        case .skinTemp: return "skin_temp"
        }
    }

    @ViewBuilder private var factorCharts: some View {
        let sel = key(offsetBack: offset)
        ForEach(chartKinds, id: \.self) { k in
            let u = ChargeFactorRowText.unit(k)
            let detail = MetricCatalog.all.first { $0.key == Self.catalogKey(k) }
            WeekMetricChart(title: ChargeFactorRowText.label(k) + (u.isEmpty ? "" : " (\(u))"),
                            format: { ChargeFactorRowText.number($0, k) },
                            points: week.map { .init(dayKey: $0.day, value: Self.chartValue(k, own: $0.row, merged: $0.merged)) },
                            selectedDayKey: sel, tint: StrandPalette.chargeColor,
                            onTap: detail.map { m in { detailMetric = m } })
        }
    }

    @ViewBuilder private var content: some View {
        switch mode {
        case .decomposed(let ex):
            header(score: ex.score, caption: ChargeDetailModel.caption(ex, previous: previous), badge: nil)
            let summary = ChargeDetailModel.summary(ex)
            if !summary.isEmpty {
                Text(summary).font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            factorRows(ex)
            if !ex.dropped.isEmpty { notCounted(ex.dropped) }
            if let note = ChargeDetailModel.baselineNote(repo.chargeBaselines) { footnote(note) }
        case .opaque(let reason):
            let badge = reason == .whoopImport ? String(localized: "Scored by WHOOP (import)")
                                               : String(localized: "Scored against an earlier baseline")
            header(score: stored?.value, caption: nil, badge: badge)
            opaqueRows
            footnote(String(localized: "WHOOP's formula is not known, so this day cannot be broken down."))
            if let note = ChargeDetailModel.baselineNote(repo.chargeBaselines) { footnote(note) }
        case .noScore:
            noScore
        }
    }

    private func header(score: Double?, caption: String?, badge: String?) -> some View {
        HStack(spacing: 16) {
            LiquidScoreGauge(score: score,
                             tint: score.map { StrandPalette.recoveryColor($0) } ?? StrandPalette.chargeColor,
                             diameter: 78, animated: true)
                .id(offset)
            VStack(alignment: .leading, spacing: 4) {
                if let caption { Text(caption).font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary) }
                if let badge {
                    Text(badge).font(StrandFont.captionNumber).foregroundStyle(StrandPalette.textSecondary)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(StrandPalette.textTertiary.opacity(0.18), in: Capsule())
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func footnote(_ text: String) -> some View {
        Text(text).font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func factorRows(_ ex: ChargeExplanation) -> some View {
        let pts = ex.displayPoints
        let order = ex.factors.indices.sorted { abs(ex.factors[$0].points) > abs(ex.factors[$1].points) }
        let maxMag = max(1.0, order.map { abs(ex.factors[$0].points) }.max() ?? 1)
        return NoopCard(padding: 18, tint: StrandPalette.chargeColor) {
            VStack(spacing: NoopMetrics.rowSpacing) {
                ForEach(order, id: \.self) { i in
                    ChargeFactorRow(factor: ex.factors[i], points: pts[i], maxMagnitude: maxMag)
                }
            }
        }
    }

    /// Value against baseline for a day we cannot break down: no points, no bars.
    @ViewBuilder private var opaqueRows: some View {
        let day = key(offsetBack: offset)
        let row = own ?? repo.days.last(where: { $0.day == day })
        let items = Self.baselineItems(row: row, baselines: repo.chargeBaselines)
        if !items.isEmpty {
            NoopCard(padding: 18, tint: StrandPalette.chargeColor) {
                VStack(spacing: NoopMetrics.rowSpacing) {
                    ForEach(items.indices, id: \.self) { i in
                        ChargeFactorRow(factor: items[i], points: nil, maxMagnitude: 1)
                    }
                }
            }
        }
    }

    static func baselineItems(row: DailyMetric?, baselines b: ChargeBaselines.Resolved?) -> [ChargeFactor] {
        guard let row, let b else { return [] }
        func item(_ k: ChargeFactorKind, _ v: Double?, _ st: BaselineState) -> ChargeFactor? {
            guard let v, st.usable else { return nil }
            return ChargeFactor(kind: k, value: v, baseline: st.baseline, sigma: 1.253 * st.spread,
                                unit: ChargeFactorRowText.unit(k), z: 0, weightShare: 0, points: 0)
        }
        return [item(.hrv, row.avgHrv, b.hrv),
                item(.restingHR, row.restingHr.map(Double.init), b.restingHR),
                item(.respiration, row.respRateBpm, b.resp)].compactMap { $0 }
    }

    private func notCounted(_ kinds: [ChargeFactorKind]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Not counted today").strandOverline()
            ForEach(kinds, id: \.self) { k in
                Text(LocalizedStringKey(ChargeFactorRowText.label(k)))
                    .font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
            }
        }
    }

    @ViewBuilder private var noScore: some View {
        header(score: nil, caption: nil, badge: nil)
        if let h = repo.chargeBaselines?.hrv, !h.usable {
            Text(ChargeBreakdownFormat.calibrationCountdown(nightsRemaining: max(1, Baselines.minNightsSeed - h.nValid)))
                .font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
        } else {
            Text("No Charge score for this day.").font(StrandFont.subhead)
                .foregroundStyle(StrandPalette.textSecondary)
        }
    }
}

// MARK: - Row

enum ChargeFactorRowText {
    static func label(_ k: ChargeFactorKind) -> String {
        switch k {
        case .hrv: return "Heart rate variability"
        case .restingHR: return "Resting heart rate"
        case .sleepQuality: return "Sleep quality"
        case .respiration: return "Respiratory rate"
        case .skinTemp: return "Skin temperature"
        }
    }
    static func unit(_ k: ChargeFactorKind) -> String {
        switch k {
        case .hrv: return "ms"
        case .restingHR: return "bpm"
        case .respiration: return "br/min"
        case .sleepQuality: return ""
        case .skinTemp: return "\u{00B0}C"
        }
    }
    static func number(_ v: Double, _ k: ChargeFactorKind) -> String {
        switch k {
        case .hrv, .respiration: return String(format: "%.1f", locale: AppLanguage.activeLocale, v)
        case .skinTemp: return String(format: "%+.1f", locale: AppLanguage.activeLocale, v)
        case .restingHR, .sleepQuality: return String(Int(v.rounded()))
        }
    }
    static func withUnit(_ v: Double, _ k: ChargeFactorKind) -> String {
        let u = unit(k)
        return number(v, k) + (u.isEmpty ? "" : " " + u)
    }
    /// The coloured value-against-baseline difference. HRV and sleep quality: higher is good; resting HR and
    /// respiration (as the engine scores them): lower is good; skin temperature: nearer zero.
    static func delta(_ f: ChargeFactor) -> MetricDelta.Result? {
        guard let b = f.baseline else { return nil }
        switch f.kind {
        case .hrv, .sleepQuality: return MetricDelta.format(current: f.value, previous: b, goodDirection: .higher)
        case .restingHR, .respiration: return MetricDelta.format(current: f.value, previous: b, goodDirection: .lower)
        case .skinTemp:
            return MetricDelta.format(current: f.value, previous: b, goodDirection: .closerTo(b),
                                      unit: "\u{00B0}C", absoluteFractionDigits: 1)
        }
    }
}

/// One factor: label + signed points chip, value with its coloured difference to baseline, the baseline and
/// normal range, and a bar scaled to the day's largest factor. `points == nil` is the no-breakdown form.
private struct ChargeFactorRow: View {
    let factor: ChargeFactor
    let points: Int?
    let maxMagnitude: Double

    private var hue: Color {
        guard let points else { return StrandPalette.textTertiary }
        return ChargeBreakdownFormat.chipColor(deltaPoints: points)
    }

    private var reference: String? {
        let k = factor.kind
        if k == .sleepQuality { return String(localized: "85 = good night") }
        guard let b = factor.baseline, k != .skinTemp else { return nil }
        var s = String(localized: "Baseline \(ChargeFactorRowText.withUnit(b, k))")
        if let sg = factor.sigma {
            let lo = ChargeFactorRowText.number(b - sg, k), hi = ChargeFactorRowText.number(b + sg, k)
            s += " \u{00B7} " + String(localized: "normal \(lo) to \(hi)")
        }
        return s
    }

    var body: some View {
        VStack(alignment: .leading, spacing: NoopMetrics.space2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(LocalizedStringKey(ChargeFactorRowText.label(factor.kind)))
                    .font(StrandFont.subhead).foregroundStyle(StrandPalette.textPrimary)
                Spacer(minLength: 8)
                if let points {
                    Text(ChargeBreakdownFormat.chipLabel(deltaPoints: points))
                        .font(StrandFont.captionNumber).foregroundStyle(hue)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(hue.opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: NoopVisualStyle.cardRadius, style: .continuous))
                }
            }
            HStack(spacing: 6) {
                Text(ChargeFactorRowText.withUnit(factor.value, factor.kind))
                    .font(StrandFont.captionNumber).foregroundStyle(StrandPalette.textSecondary)
                if let d = ChargeFactorRowText.delta(factor) {
                    Text(d.text).font(StrandFont.captionNumber).foregroundStyle(d.tone.color)
                    Text("vs baseline").font(StrandFont.caption).foregroundStyle(StrandPalette.textTertiary)
                }
                Spacer(minLength: 0)
            }
            if let reference {
                Text(reference).font(StrandFont.caption).foregroundStyle(StrandPalette.textTertiary)
            }
            if points != nil {
                PipBar(value: abs(factor.points), range: 0...maxMagnitude, segments: 16, tint: hue, height: 6)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
