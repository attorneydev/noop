#if os(iOS)
import SwiftUI
import StrandDesign
import StrandAnalytics

/// Settings row that opens the Live HR banner's layout editor. `isEnabled` only dims it (the editor
/// stays reachable while the banner is off).
struct LiveBannerLayoutRow: View {
    var isEnabled = true
    @State private var open = false
    @AppStorage(LiveBannerPrefs.rowsKey) private var rowsRaw = 1
    @AppStorage(LiveBannerPrefs.slotsKey(rows: 1)) private var slots1 = ""
    @AppStorage(LiveBannerPrefs.slotsKey(rows: 2)) private var slots2 = ""

    private var summary: LocalizedStringKey {
        let rows = rowsRaw == 2 ? 2 : 1
        let n = LiveBannerPrefs.decode(rows == 2 ? slots2 : slots1, rows: rows).count
        return rows == 2 ? "2 rows · \(n) metrics" : "1 row · \(n) metrics"
    }

    var body: some View {
        Button { open = true } label: {
            HStack(spacing: NoopMetrics.space3) {
                Image(systemName: "square.grid.2x2")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(StrandPalette.accent)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: NoopMetrics.space1) {
                    Text("Customize live heart rate")
                        .font(StrandFont.subhead)
                        .foregroundStyle(StrandPalette.textPrimary)
                    Text(summary)
                        .font(StrandFont.caption)
                        .foregroundStyle(StrandPalette.textTertiary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(StrandPalette.textTertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.5)
        .sheet(isPresented: $open) { LiveBannerLayoutSheet() }
    }
}

/// Chooses the banner's variant (one row up to 5 slots, two rows up to 8) and which metrics fill it, in order. Each
/// variant keeps its own list (`LiveBannerPrefs`); an edit reaches the banner through the controller's prefs watch.
struct LiveBannerLayoutSheet: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(LiveBannerPrefs.rowsKey) private var rowsRaw = 1
    @AppStorage(LiveBannerPrefs.slotsKey(rows: 1)) private var slots1 = ""
    @AppStorage(LiveBannerPrefs.slotsKey(rows: 2)) private var slots2 = ""
    /// Today's values, resolved once on open by the resolver the banner uses; nil until then (sample numbers show).
    @State private var editMode: EditMode = .inactive
    @State private var snapshot: TodayValues.Snapshot?
    @State private var periods: (week: EnergySummary, month: EnergySummary)?

    private var rows: Int { rowsRaw == 2 ? 2 : 1 }
    private var limit: Int { LiveBannerPrefs.limit(rows: rows) }
    private var enabled: [LiveBannerMetric] { LiveBannerPrefs.decode(rows == 2 ? slots2 : slots1, rows: rows) }
    private var available: [LiveBannerMetric] { LiveBannerMetric.allCases.filter { !enabled.contains($0) } }

    private func save(_ list: [LiveBannerMetric]) {
        let raw = LiveBannerPrefs.encode(list)
        if rows == 2 { slots2 = raw } else { slots1 = raw }
    }

    /// The same `LiveBannerSlots.build` the controller feeds the banner with; sample numbers stand in until today's load.
    private var previewSlots: [LiveBannerSlotState] {
        let d = UserDefaults.standard
        let imperial = UnitSystem(rawValue: d.string(forKey: UnitPrefs.systemKey) ?? "") == .imperial
        var v = LiveBannerValues(
            bpm: model.bpm ?? model.live.heartRate,
            netWeekText: TodayValues.periodText(periods?.week, imperial: imperial),
            netMonthText: TodayValues.periodText(periods?.month, imperial: imperial),
            effortScale: UnitPrefs.resolveEffortScale(d.string(forKey: UnitPrefs.effortScaleKey) ?? ""),
            netPeriodUnit: UnitFormatter.massUnit(imperial ? .imperial : .metric))
        if let s = snapshot {
            v.effort = s.effort; v.charge = s.charge; v.rest = s.rest; v.steps = s.steps; v.calories = s.calories
            v.netKcal = s.netKcal; v.hrv = s.hrv; v.restingHr = s.restingHr; v.respiratory = s.respiratory
        } else {
            v.bpm = v.bpm ?? 72; v.effort = 45; v.charge = 70; v.rest = 80; v.steps = 6400; v.calories = 1900
            v.netKcal = -300; v.hrv = 60; v.restingHr = 55; v.respiratory = 14.5
        }
        return LiveBannerSlots.build(values: v, metrics: enabled).map {
            LiveBannerSlotState(id: $0.id, symbol: $0.symbol, value: $0.value, tint: $0.tint.rawValue, ring: $0.ring,
                                label: $0.label)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text("Layout").font(StrandFont.headline).foregroundStyle(StrandPalette.textPrimary).padding(.top, NoopMetrics.space3)
                LiveBannerGrid(slots: previewSlots, rows: rows)
                    .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(StrandPalette.surfaceBase))
                    .padding(.horizontal, NoopMetrics.space4)
                    .padding(.vertical, NoopMetrics.space3)
                    .accessibilityElement(children: .contain)
                list
            }
            .noopSheetClose()
            .task {
                let profile = model.profile.userProfile
                snapshot = await TodayValues.snapshot(repo: model.repo, profile: profile)
                let p = await model.repo.energyPeriodSummaries(profile: profile)
                periods = (p.week, p.month)
            }
        }
    }

    private var list: some View {
            List {
                Section {
                    Picker("Layout", selection: $rowsRaw) {
                        Text("One row").tag(1)
                        Text("Two rows").tag(2)
                    }
                    .pickerStyle(.segmented)
                }
                Section {
                    ForEach(enabled) { metric in
                        HStack {
                            Text(metric.title).foregroundStyle(StrandPalette.textPrimary)
                            Spacer()
                            // The last metric stays: an empty list would fall back to the defaults.
                            Button { save(enabled.filter { $0 != metric }) } label: {
                                Image(systemName: "minus.circle.fill").foregroundStyle(StrandPalette.statusCritical)
                            }
                            .buttonStyle(.plain)
                            .disabled(enabled.count <= 1)
                        }
                        .moveDisabled(false)
                    }
                    .onMove { from, to in
                        var list = enabled
                        list.move(fromOffsets: from, toOffset: to)
                        save(list)
                    }
                } header: {
                    Text("Shown")
                } footer: {
                    Text("Up to \(limit)")
                }
                Section("Add") {
                    ForEach(available) { metric in
                        Button { save(enabled + [metric]) } label: {
                            HStack {
                                Text(metric.title).foregroundStyle(StrandPalette.textPrimary)
                                Spacer()
                                Image(systemName: "plus.circle.fill").foregroundStyle(StrandPalette.statusPositive)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(enabled.count >= limit)
                    }
                }
            }
            .environment(\.editMode, $editMode)
            .onAppear { editMode = .active }
    }
}
#endif
