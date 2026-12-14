import SwiftUI
import StrandDesign
import StrandAnalytics
import StrandImport
import WhoopStore
import Foundation
#if canImport(MapKit)
import MapKit
#endif

// MARK: - Workout detail (#410)
//
// A READ-ONLY drill-down for one tapped session, built ONLY from the locked Noop component system
// (NoopCard / ChartCard / SectionHeader / StatTile / SegmentBar idiom) so it sits in the same
// instrument-grade, Effort-amber colour world as the Workouts list it opens from.
//
//   • a header (sport displayName · date · duration) with the source badge,
//   • a 3-up StatTile strip (avg HR · max HR · calories / distance),
//   • a GPS route map when the session recorded one on-device (#524) — a MapKit map of the captured
//     polyline with start/end markers, shown only when points were actually captured,
//   • an HR-curve ChartCard fed the workout's 5-min-ish HR buckets over [startTs, endTs],
//   • an HR-zones bar — imported per-workout zones when the row carries them, else the window's raw
//     HR samples binned into age-derived %HRmax zone-minutes (honestly labelled as approximate),
//   • the session's Effort/strain contribution when one was captured.
//
// Presented as a `.sheet` wrapped in a NavigationStack by WorkoutsView — these screens aren't hosted in
// a per-screen NavigationStack, so a sheet is the in-app drill-down idiom (mirrors HealthView opening
// MetricDetailView, StressView opening Breathe).

struct WorkoutDetailView: View {
    /// The row being shown; replaced after an "Edit time" or a silent energy refresh so the whole page reloads.
    @State private var current: WorkoutRow
    private var row: WorkoutRow { current }

    init(row: WorkoutRow) { _current = State(initialValue: row) }

    @EnvironmentObject private var repo: Repository
    @StateObject private var profile = ProfileStore()
    @Environment(\.dismiss) private var dismiss

    @AppStorage(UnitPrefs.systemKey) private var unitSystemRaw = UnitSystem.metric.rawValue
    @AppStorage(UnitPrefs.distanceSystemKey) private var distanceSystemRaw = ""
    private var distanceUnitSystem: UnitSystem {
        UnitPrefs.resolveDistance(
            system: UnitSystem(rawValue: unitSystemRaw) ?? .metric,
            override: distanceSystemRaw)
    }

    @AppStorage(UnitPrefs.effortScaleKey) private var effortScaleRaw = EffortScale.hundred.rawValue
    private var effortScale: EffortScale { UnitPrefs.resolveEffortScale(effortScaleRaw) }

    /// Loaded HR curve over the session window (5-min-ish bucket means). Empty until loaded.
    @State private var hrPoints: [TrendPoint] = []
    /// Per-zone MINUTES for the zones bar: imported zones (duration-weighted) when present, else the
    /// window's raw HR samples binned into age-derived %HRmax zones. nil = no zone split to show.
    @State private var zoneMinutes: [Double]? = nil
    /// Seconds below Zone 1 (Zone 0) for the zones card; 0 when unknown.
    @State private var zoneBelowSeconds: Double = 0
    /// True when the zones bar came from imported WHOOP percentages (vs derived from raw strap HR).
    @State private var zonesFromImport = false
    /// Netto: the personal zone set the split was binned with (as of the workout's day); its BPM edges label the rows.
    @State private var shownZoneSet: HRZoneSet?
    @State private var loaded = false
    /// #516: computed from the recorded workout-end + post-workout HR window. nil when the workout was
    /// not intense enough or the strap did not record enough post-workout coverage.
    @State private var heartRateRecovery: HeartRateRecovery.Result?

    /// The GPS route captured for this session on-device (#524), if any. Decoded from `RouteStore` by the
    /// row's natural key. nil = no route was recorded (honest — the map only shows when points exist).
    @State private var route: [RouteMath.LatLng] = []

    /// Drives the GPX/FIT export chooser for the recorded route.
    @State private var showRouteExport = false

    /// Steps over the session window for an on-foot sport (#398): the count plus whether it came from the
    /// strap's own counter (MG/5.0) or the phone pedometer (fallback for WHOOP 4.0 / not-yet-synced / CSV
    /// import). nil = not an on-foot sport, or no step source had data for the window.
    private struct StepReadout { let count: Int; let fromStrap: Bool }
    @State private var steps: StepReadout?

    /// Netto energy split for the window (the Repository resolver), the day's active burn for the share caption,
    /// the minimum HR, the Sauna skin-temperature trace and the same-sport "typical" medians. nil/empty until loaded.
    @State private var split: NettoWorkoutCandidates.EnergySplit?
    @State private var dayActive: Double?
    @State private var minHr: Int?
    @State private var skinTemp: [(ts: Int, celsius: Double)] = []
    private struct Typical { let durationS: Double?; let avgHr: Double?; let strain: Double? }
    @State private var typical: Typical?
    @State private var showEditTime = false
    @State private var showSportPicker = false
    /// Typical share per zone (index 0 = Zone 1) from this sport's recent sessions; empty until loaded or below 3 sessions.
    @State private var zoneBands: [ClosedRange<Double>?] = []

    private var isSauna: Bool { row.sport == "Sauna" }
    /// Only rows the app wrote itself can be re-timed; imported history stays read-only.
    private var canEditTime: Bool {
        let c = WorkoutSource.classify(row.source)
        return c == .manual || c == .detected
    }
    /// The Apple Health write-back window is 14 days, so older workouts keep their time.
    private var tooOldToRetime: Bool { Int(Date().timeIntervalSince1970) - row.startTs > 13 * 86_400 }

    var body: some View {
        ScreenScaffold(title: "\(WorkoutSource.displaySport(row.sport))",
                       subtitle: "\(dateLabel(row.startTs))",
                       // PERF: chart/map-heavy column (a MapKit route map, the session HR curve, the
                       // zone-split chart and the effort card). The LazyVStack path builds the off-screen
                       // ones on demand — byte-identical layout — so a tall detail doesn't materialise the
                       // map + both charts before the header is even on screen.
                       lazy: true,
                       // The day-of-sky liquid backdrop, matching the Workouts list this detail opens from
                       // and every other liquid screen. Fixed and full-bleed; it does not scroll. This
                       // screen is presented in a sheet wrapped in a NavigationStack by WorkoutsView, so it
                       // needs no extra macOS NavigationStack of its own.
                       topBackground: liquidScaffoldSky()) {
            headerCard
            energyCard
            statStrip
            hrCurveCard
            zonesCard
            skinTempCard
            if !isSauna {
                heartRateRecoveryCard
                if let strain = row.strain {
                    effortCard(strain: strain)
                }
            }
            routeCard
        }
        .toolbar {
            // A Done affordance for the sheet on both platforms (iOS gets the grabber too).
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") { dismiss() }
            }
            if canEditTime {
                ToolbarItem(placement: .primaryAction) {
                    Menu("Edit") {
                        Button("Activity type") { showSportPicker = true }
                        Button("Time") { showEditTime = true }.disabled(tooOldToRetime)
                    }
                }
            }
        }
        .workoutSelectionCover(isPresented: $showSportPicker) {
            StartWorkoutSheet(title: String(localized: "Activity type"),
                              subtitle: String(localized: "Pick the activity this session was."),
                              actionVerb: String(localized: "Save")) { name in setSport(name) }
        }
        .sheet(isPresented: $showEditTime) {
            WorkoutEditTimeSheet(start: Date(timeIntervalSince1970: TimeInterval(row.startTs)),
                                 end: Date(timeIntervalSince1970: TimeInterval(row.endTs))) { s, e in
                Task {
                    if let new = await repo.recomputeWorkout(row, start: Int(s.timeIntervalSince1970),
                                                             end: Int(e.timeIntervalSince1970)) {
                        current = new
                        await repo.refresh()
                        repo.noteWorkoutsChanged()
                    }
                }
            }
        }
        .task(id: "\(current.startTs)-\(current.endTs)-\(current.sport)") { await load() }
        // After first paint: this sport's typical zone split (reads up to 10 other sessions' HR).
        .task(id: "\(loaded)-\(current.sport)-\(current.startTs)") { if loaded { await loadZoneBands() } }
    }

    /// Netto: re-label a saved / detected session. Goes through `recomputeWorkout` with a full copy of the row, so notes,
    /// distance and the window are kept and Effort / kcal are rebuilt for the new sport.
    private func setSport(_ sport: String) {
        // Sauna is heat bookkeeping (confirmed spans), not a plain label.
        guard sport != "Sauna", !isSauna else { return }
        let edited = WorkoutRow(startTs: row.startTs, endTs: row.endTs, sport: sport, source: row.source,
                                durationS: row.durationS, energyKcal: row.energyKcal, avgHr: row.avgHr, maxHr: row.maxHr,
                                strain: row.strain, distanceM: row.distanceM, zonesJSON: row.zonesJSON,
                                notes: row.notes, steps: row.steps)
        Task {
            if let new = await repo.recomputeWorkout(row, start: row.startTs, end: row.endTs, edited: edited) {
                current = new
                await repo.refresh()
                repo.noteWorkoutsChanged()
            }
        }
    }

    /// p25-p75 of each zone's share over the newest 10 same-sport, strap-derived sessions of the last 90 days (needs 3).
    private func loadZoneBands() async {
        let key = WorkoutSource.sportKey(row.sport)
        let strapDerived: [WorkoutSource] = [.manual, .detected, .lifting]
        let others = await repo.workoutRows(days: 90).filter {
            $0.startTs != row.startTs && WorkoutSource.sportKey($0.sport) == key
                && strapDerived.contains(WorkoutSource.classify($0.source))
        }.prefix(10)
        var shares: [[Double]] = []
        for o in others {
            guard let z = await repo.workoutZoneMinutes(from: o.startTs, to: o.endTs, zoneSet: shownZoneSet ?? profile.hrZoneSet,
                                                        source: o.source), z.count == 5 else { continue }
            let t = z.reduce(0, +)
            if t > 0 { shares.append(z.map { $0 / t }) }
        }
        guard shares.count >= 3 else { zoneBands = []; return }
        zoneBands = (0..<5).map { i in
            let v = shares.map { $0[i] }.sorted()
            func pct(_ p: Double) -> Double {
                let idx = p * Double(v.count - 1)
                let l = Int(idx.rounded(.down)), u = Int(idx.rounded(.up))
                return v[l] * (1 - (idx - Double(l))) + v[u] * (idx - Double(l))
            }
            return pct(0.25)...pct(0.75)
        }
    }

    // MARK: - Load

    private func load() async {
        // #524: the GPS route, if this session recorded one on-device. A cheap UserDefaults read keyed
        // by the row's natural key (startTs + sport); decoded to points only when ≥2 were captured so the
        // map only ever draws a real route.
        let routePoints: [RouteMath.LatLng] = {
            guard let r = RouteStore.load(startTs: row.startTs, sport: row.sport) else { return [] }
            let pts = RouteMath.decode(r.polyline)
            return pts.count >= 2 ? pts : []
        }()

        // HR curve over the exact session window — a finer bucket than the 24h chart so a short run
        // still reads as a curve, not a handful of points.
        let buckets = await repo.workoutHrBuckets(from: row.startTs, to: row.endTs, source: row.source)
        let points = buckets.map { TrendPoint(date: Date(timeIntervalSince1970: TimeInterval($0.ts)), value: $0.bpm) }

        // Zones: prefer the imported per-workout percentages (a WHOOP-computed split), and only fall
        // back to deriving zone-minutes from the strap's own raw HR when the row has none — so we
        // never overwrite a real imported split with an on-device approximation.
        var minutes: [Double]?
        var below = 0.0
        var fromImport = false
        let zoneSet = await repo.zoneSet(
            asOfDay: Repository.localDayKey(Date(timeIntervalSince1970: TimeInterval(row.startTs))), profile: profile)
        if let pct = WorkoutZones.percents(row.zonesJSON) {
            let durMin = (row.durationS ?? Double(row.endTs - row.startTs)) / 60.0
            if durMin > 0 {
                minutes = pct.map { durMin * $0 / 100.0 }
                // Zone 0: an explicit z0 key when present, else whatever the five zones leave over.
                below = WorkoutZones.zone0Percent(row.zonesJSON).map { durMin * 60 * $0 / 100.0 }
                    ?? max(0, durMin * 60 * (1 - pct.reduce(0, +) / 100.0))
                fromImport = true
            }
        }
        if minutes == nil, let tiz = await repo.workoutTimeInZone(from: row.startTs, to: row.endTs,
                                                                  zoneSet: zoneSet, source: row.source) {
            minutes = tiz.seconds.map { $0 / 60.0 }
            below = tiz.belowZone1
        }

        let hrr = await repo.workoutHeartRateRecovery(
            from: row.startTs, to: row.endTs, maxHR: zoneSet.maxHR, source: row.source)

        // Steps for an on-foot session (#398), computed at display time over the exact window so it
        // "fills in after sync": prefer the strap's own counter (MG/5.0) once it has offloaded the window,
        // else the phone pedometer (any strap, incl. WHOOP 4.0 / CSV-import). Never shown for non-foot
        // sports (cycling/rowing/… have no footfalls). Both sources return nil for "no data", so an empty
        // window stays "–" rather than a fabricated 0.
        var stepReadout: StepReadout? = nil
        if WorkoutCatalog.isOnFoot(row.sport) {
            if let ticks = await repo.strapStepTicks(from: row.startTs, to: row.endTs) {
                // Same per-user ticks-per-step calibration the daily total applies (#139), floor 0.5.
                let scaled = Int((Double(ticks) / max(profile.stepTicksPerStep, 0.5)).rounded())
                if scaled > 0 { stepReadout = StepReadout(count: scaled, fromStrap: true) }
            }
            if stepReadout == nil,
               let ped = await WorkoutPedometer.steps(fromSec: row.startTs, toSec: row.endTs), ped > 0 {
                stepReadout = StepReadout(count: ped, fromStrap: false)
            }
        }

        // Netto energy, minimum HR, Sauna skin temperature and the same-sport medians.
        let energy = await repo.nettoWorkoutEnergy(start: row.startTs, end: row.endTs)
        let dayKey = Repository.dayString(Date(timeIntervalSince1970: TimeInterval(row.startTs)))
        let activeOfDay = await repo.nettoDays(from: dayKey, to: dayKey, profile: profile.userProfile)[dayKey]?.active
        let lowest = await repo.workoutMinHr(from: row.startTs, to: row.endTs, source: row.source)
        let skin = isSauna ? await repo.workoutSkinTemp(from: row.startTs - 600, to: row.endTs + 600) : []
        let typ = await typicalForSport()

        await MainActor.run {
            self.split = energy
            self.dayActive = activeOfDay
            self.minHr = lowest
            self.skinTemp = skin
            self.typical = typ
            self.route = routePoints
            self.hrPoints = points
            self.zoneMinutes = minutes
            self.zoneBelowSeconds = below
            self.zonesFromImport = fromImport
            self.shownZoneSet = zoneSet
            self.heartRateRecovery = hrr
            self.steps = stepReadout
            self.loaded = true
        }

        // Keep the stored row in step with the resolver: persist silently when its kcal drifted (>= 1 kcal, or
        // present vs absent). Saved (manual) rows and imported lifting rows (enriched in place from the strap HR;
        // a re-import resets them and this restores them); Sauna rows carry no kcal on purpose.
        let kind = WorkoutSource.classify(row.source)
        if kind == .manual || kind == .lifting, !isSauna, !tooOldToRetime {
            let want = energy.active > 0 ? energy.active : nil
            let have = row.energyKcal
            let drifted = want != nil && (have == nil || abs((have ?? 0) - (want ?? 0)) >= 1)
            let unscored = kind == .lifting && row.strain == nil && lowest != nil
            if drifted || unscored, let new = await repo.recomputeWorkout(row, start: row.startTs, end: row.endTs) {
                await MainActor.run { current = new }
                await repo.refresh()
                repo.noteWorkoutsChanged()
            }
        }
    }

    /// Median duration / avg HR / Effort of the same sport over the last 90 days (needs at least 3 other rows).
    private func typicalForSport() async -> Typical? {
        let others = await repo.workoutRows(days: 90).filter { $0.sport == row.sport && $0.startTs != row.startTs }
        guard others.count >= 3 else { return nil }
        func med(_ xs: [Double]) -> Double? { xs.isEmpty ? nil : IntelligenceEngine.medianOf(xs) }
        return Typical(durationS: med(others.compactMap { $0.durationS }),
                       avgHr: med(others.compactMap { $0.avgHr.map(Double.init) }),
                       strain: med(others.compactMap { $0.strain }))
    }

    // MARK: - Heart-rate recovery (#516)

    @ViewBuilder private var heartRateRecoveryCard: some View {
        if let recovery = heartRateRecovery {
            VStack(alignment: .leading, spacing: NoopMetrics.gap) {
                SectionHeader("Heart Rate Recovery", overline: "After high-intensity effort",
                              trailing: String(localized: "Peak \(recovery.endHR) bpm"))
                NoopCard(tint: StrandPalette.metricRose) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 0) {
                            recoveryStat(String(localized: "1 min"), value: recovery.after1Minute)
                            recoveryStat(String(localized: "2 min"), value: recovery.after2Minutes)
                            recoveryStat(String(localized: "5 min"), value: recovery.after5Minutes)
                        }
                        Divider().overlay(StrandPalette.hairline)
                        Text("The change from your heart rate at the end of exercise. Positive values mean your heart rate fell; a dash means the strap did not record enough data around that minute.")
                            .font(StrandFont.footnote)
                            .foregroundStyle(StrandPalette.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func recoveryStat(_ label: String, value: Int?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).strandOverline()
            Text(value.map { "\($0)" } ?? "–")
                .font(StrandFont.number(24))
                .foregroundStyle(value.map { $0 >= 0 ? StrandPalette.statusPositive
                                                     : StrandPalette.statusWarning }
                                 ?? StrandPalette.textTertiary)
            Text("bpm")
                .font(StrandFont.footnote)
                .foregroundStyle(StrandPalette.textTertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(value.map { String(localized: "Heart rate recovery at \(label), \($0) beats per minute") }
                            ?? String(localized: "Heart rate recovery at \(label), not available"))
    }

    // MARK: - Header

    private var headerCard: some View {
        NoopCard(tint: StrandPalette.effortColor) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: WorkoutSource.symbol(sport: row.sport, source: row.source))
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(StrandPalette.effortColor)
                    .frame(width: 44, height: 44)
                    .background(StrandPalette.effortColor.opacity(0.14),
                                in: RoundedRectangle(cornerRadius: NoopMetrics.cardRadius, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(WorkoutSource.displaySport(row.sport))
                        .font(StrandFont.title2)
                        .foregroundStyle(StrandPalette.textPrimary)
                        .lineLimit(1)
                    Text("\(dateLabel(row.startTs)) · \(timeRangeLabel(row.startTs, row.endTs))")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textTertiary)
                    if canEditTime && tooOldToRetime {
                        Text("Older workouts can't be re-timed")
                            .font(StrandFont.footnote)
                            .foregroundStyle(StrandPalette.textTertiary)
                    }
                }
                Spacer(minLength: 0)
                if let strain = row.strain {
                    HStack(spacing: 3) {
                        Image(systemName: "bolt.fill").accessibilityHidden(true)
                        Text(verbatim: UnitFormatter.effortDisplay(strain, scale: effortScale))
                    }
                    .font(StrandFont.number(15))
                    .foregroundStyle(StrandPalette.effortColor)
                }
                sourceBadge(row.source)
            }
        }
    }

    // MARK: - Stat strip

    @ViewBuilder private var statStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: NoopMetrics.gap) {
            StatTile(label: "Duration",
                     value: durationLabel(row.durationS),
                     caption: String(localized: "active"),
                     accent: StrandPalette.effortColor)
                .frame(width: 132)
            StatTile(label: "Avg HR",
                     value: row.avgHr.map { "\($0)" } ?? "–",
                     caption: row.avgHr != nil ? "bpm" : nil,
                     accent: row.avgHr != nil ? StrandPalette.metricRose : StrandPalette.textTertiary)
                .frame(width: 132)
            StatTile(label: "Max HR",
                     value: row.maxHr.map { "\($0)" } ?? "–",
                     caption: row.maxHr != nil ? "bpm" : nil,
                     accent: row.maxHr != nil ? StrandPalette.metricRose : StrandPalette.textTertiary)
                .frame(width: 132)
            StatTile(label: "Min HR",
                     value: minHr.map { "\($0)" } ?? "–",
                     caption: minHr != nil ? "bpm" : nil,
                     accent: minHr != nil ? StrandPalette.metricRose : StrandPalette.textTertiary)
                .frame(width: 132)
            if row.distanceM != nil {
                StatTile(label: "Distance",
                         value: distanceLabel(row.distanceM),
                         caption: String(localized: "covered"),
                         accent: StrandPalette.metricCyan)
                .frame(width: 132)
            }
            // Steps for an on-foot sport (#398). Shown for the on-foot set even before the value lands, so
            // the tile doesn't pop in; "–" until a source has data. Caption is honest about the source.
            if WorkoutCatalog.isOnFoot(row.sport) {
                StatTile(label: "Steps",
                         value: steps.map { grouped(Double($0.count)) } ?? "–",
                         caption: steps.map { $0.fromStrap ? String(localized: "strap")
                                                          : String(localized: "phone") },
                         accent: steps != nil ? StrandPalette.metricCyan : StrandPalette.textTertiary)
                .frame(width: 132)
            }
        }
        }
    }

    // MARK: - Energy (Netto)

    /// Resting + Active = Total for the workout window, from the one Repository resolver. A Sauna row shows only
    /// Resting plus the heart-rate estimate it deliberately does not count as activity.
    @ViewBuilder private var energyCard: some View {
        if let e = split {
            VStack(alignment: .leading, spacing: NoopMetrics.gap) {
                SectionHeader("Energy", overline: "This session")
                NoopCard(tint: StrandPalette.metricAmber) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 0) {
                            energyStat("Resting burn", e.resting)
                            if !isSauna {
                                energyStat("Active burn", e.active)
                                energyStat("Total burn", e.total)
                            }
                        }
                        if isSauna {
                            Text("Heart-rate estimate \(grouped(e.heat)) kcal, counted as heat, not activity")
                                .font(StrandFont.footnote)
                                .foregroundStyle(StrandPalette.textTertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Divider().overlay(StrandPalette.hairline)
                            energyCaptions(e)
                        }
                    }
                }
                // Add-after-the-fact windows (and strap gaps) can lack heart rate: say so rather than show zeros.
                if e.noHrSec >= 120 {
                    Text("No strap data for \(Int((Double(e.noHrSec) / 60).rounded())) min of this window")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textTertiary)
                }
            }
        }
    }

    private func energyStat(_ label: LocalizedStringKey, _ kcal: Double) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).strandOverline()
            Text(grouped(kcal))
                .font(StrandFont.number(24))
                .foregroundStyle(StrandPalette.textPrimary)
            Text(verbatim: "kcal")
                .font(StrandFont.footnote)
                .foregroundStyle(StrandPalette.textTertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func energyCaptions(_ e: NettoWorkoutCandidates.EnergySplit) -> some View {
        let minutes = max(1.0, Double(row.endTs - row.startTs) / 60)
        let perMin = String(format: "%.1f", e.active / minutes)
        let creditedMin = Int((Double(e.creditedSec) / 60).rounded())
        let totalMin = Int(minutes.rounded())
        VStack(alignment: .leading, spacing: 4) {
            Text("\(perMin) kcal/min active")
            if let day = dayActive, day > 0 {
                Text("\(Int((e.active / day * 100).rounded()))% of the day's active burn")
            }
            Text("Active credit in \(creditedMin) of \(totalMin) min · \(Int((Double(e.stillSec) / 60).rounded())) min still · \(Int((Double(e.lowHrSec) / 60).rounded())) min below \(Int(NettoBurn.zeroBpm.rounded())) bpm")
        }
        .font(StrandFont.footnote)
        .foregroundStyle(StrandPalette.textTertiary)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Skin temperature (Sauna)

    /// Wrist skin temperature over the window padded 10 min each side, with a rule at the heat threshold.
    @ViewBuilder private var skinTempCard: some View {
        if isSauna, skinTemp.count > 1 {
            let heat = NettoBurn.heatSkinC
            let temps = skinTemp.map(\.celsius)
            let peak = temps.max() ?? heat
            let hotMin = hotSeconds(above: heat) / 60
            VStack(alignment: .leading, spacing: NoopMetrics.gap) {
                ChartCard(title: "SKIN TEMPERATURE", subtitle: String(localized: "Skin temperature at the wrist"),
                          tint: StrandPalette.effortColor) {
                    TrendChart(
                        points: skinTemp.map { TrendPoint(date: Date(timeIntervalSince1970: TimeInterval($0.ts)), value: $0.celsius) },
                        gradient: StrandPalette.effortGradient,
                        valueRange: (min(temps.min() ?? heat, heat) - 0.5)...(max(peak, heat) + 0.5),
                        showsArea: false,
                        baselineValue: heat,
                        valueFormat: { String(format: "%.1f °C", $0) },
                        dateFormat: { Self.tooltipTime.string(from: $0) },
                        accessibilityLabel: String(localized: "Skin temperature at the wrist"),
                        workoutTimeAxis: Date(timeIntervalSince1970: TimeInterval(row.startTs - 600))...Date(timeIntervalSince1970: TimeInterval(row.endTs + 600)),
                        workoutBounds: Date(timeIntervalSince1970: TimeInterval(row.startTs))...Date(timeIntervalSince1970: TimeInterval(row.endTs)),
                        touchScrub: true)
                }
                Text("Peak \(String(format: "%.1f", peak)) °C · \(hotMin) min at or above \(Int(heat)) °C")
                    .font(StrandFont.footnote)
                    .foregroundStyle(StrandPalette.textTertiary)
            }
        }
    }

    /// Seconds the skin trace spent at or above `threshold`; gaps over 5 min are not counted.
    private func hotSeconds(above threshold: Double) -> Int {
        zip(skinTemp, skinTemp.dropFirst()).reduce(0) { sum, p in
            p.0.celsius >= threshold && p.1.ts - p.0.ts <= 300 ? sum + p.1.ts - p.0.ts : sum
        }
    }

    // MARK: - GPS route (#524)

    /// The captured-route card: a MapKit map of the polyline with start/end markers, plus distance and
    /// pace read off the route. Shown ONLY when ≥2 points were captured — honest "no map" otherwise (a
    /// Mac with no GPS, denied permission, or a non-distance sport never produce a route).
    @ViewBuilder private var routeCard: some View {
        if route.count >= 2 {
            VStack(alignment: .leading, spacing: NoopMetrics.gap) {
                SectionHeader("Route", overline: routeOriginLabel,
                              trailing: distanceLabel(row.distanceM))
                NoopCard(padding: 0, tint: StrandPalette.effortColor) {
                    VStack(alignment: .leading, spacing: 0) {
                        WorkoutRouteMap(points: route)
                            .frame(height: 220)
                            .clipShape(RoundedRectangle(cornerRadius: NoopMetrics.cardRadius,
                                                        style: .continuous))
                            .accessibilityLabel(routeAccessibilityLabel)
                        HStack(spacing: 0) {
                            routeStat(String(localized: "Distance"), distanceLabel(row.distanceM),
                                      tint: StrandPalette.metricCyan)
                            routeStat(String(localized: "Avg pace"), paceLabel, tint: StrandPalette.effortBright)
                            routeStat(String(localized: "Points"), "\(route.count)", tint: StrandPalette.textSecondary)
                        }
                        .padding(NoopMetrics.cardPadding)
                    }
                }
                Text(routeDescription)
                    .font(StrandFont.footnote)
                    .foregroundStyle(StrandPalette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    showRouteExport = true
                } label: {
                    Label("Export route", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(NoopButtonStyle(.secondary, fullWidth: true))
                .confirmationDialog("Export route", isPresented: $showRouteExport, titleVisibility: .visible) {
                    Button("GPX — Strava, Garmin, most apps") { exportRoute(.gpx) }
                    Button("FIT — Garmin Connect") { exportRoute(.fit) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Save this route as a standard file you can import into Strava, Garmin Connect, and other apps.")
                }
            }
        }
    }

    /// Write the route to a GPX/FIT file and hand it to the system share sheet (or a Save panel on macOS).
    /// Points are decoded lat/lon only (the stored polyline), so the exporter interpolates per-point times
    /// across the session window and carries the workout's summary (sport, distance, calories, HR).
    ///
    /// The build + disk write run OFF the main actor (a long route is a non-trivial encode, and blocking
    /// file IO must never stall the UI); only the share-sheet present hops back to the main actor.
    @MainActor private func exportRoute(_ format: RouteExporter.Format) {
        guard route.count >= 2 else { return }
        let points = route.map { RoutePoint(lat: $0.lat, lon: $0.lon) }
        // Name the file by the workout's start (not export time) so it's stable + matches the Android twin.
        let name = "noop-route-\(row.startTs).\(format.ext)"
        let startTs = row.startTs, endTs = row.endTs, sport = row.sport
        let distanceM = row.distanceM, energyKcal = row.energyKcal, avgHr = row.avgHr, maxHr = row.maxHr
        Task.detached(priority: .userInitiated) {
            let data = RouteExporter.render(
                format, route: points, startTs: startTs, endTs: endTs, sport: sport,
                distanceM: distanceM, energyKcal: energyKcal, avgHr: avgHr, maxHr: maxHr)
            let url = NoopScratch.file(name)
            do { try data.write(to: url) } catch { return }
            await MainActor.run { FileExport.exportFile(at: url, suggestedName: name) }
        }
    }

    private func routeStat(_ title: String, _ value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title.uppercased()).strandOverline()
            Text(value)
                .font(StrandFont.number(15))
                .foregroundStyle(tint)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Avg pace from the row's GPS distance + duration, in the user's unit system: "m:ss /km" (metric) or
    /// "m:ss /mi" (imperial). "–" when distance or duration is missing/zero (pace undefined — honest).
    private var paceLabel: String {
        guard let m = row.distanceM, m > 0 else { return "–" }
        let secs = row.durationS ?? Double(row.endTs - row.startTs)
        guard secs > 0 else { return "–" }
        let km = m / 1000.0
        return UnitFormatter.paceFromSecPerKm(secs / km, system: distanceUnitSystem)
    }

    private var routeAccessibilityLabel: String {
        let dist = distanceLabel(row.distanceM)
        return String(localized: "Map of your \(WorkoutSource.displaySport(row.sport)) route, \(dist).")
    }

    /// #1205: the route card's overline and description must be honest about where the route came
    /// from. An on-device recorded route says "Recorded on device"; an imported route (Apple Health
    /// or Health Connect) says "Imported from Apple Health" / "Imported" so the user is not told
    /// their phone recorded GPS data that actually came from another app.
    private var routeOriginLabel: LocalizedStringKey {
        switch WorkoutSource.classify(row.source) {
        // "Imported" rather than naming the app: every string here is one the catalog already carries in
        // all nine locales, so the honesty fix ships translated on day one. A source-specific variant
        // ("Imported from Apple Health") would be a NEW key, and nothing catches a missing entry: the i18n
        // audit checks locale coverage OF catalog entries, not that a `String(localized:)` literal has one.
        // It would have read English on every non-English device while the gate stayed green.
        case .apple, .whoop, .lifting, .activityFile: return "Imported"
        case .detected, .manual: return "Recorded on device"
        }
    }

    private var routeDescription: String {
        switch WorkoutSource.classify(row.source) {
        // Same rule as the overline: both of these are existing catalog keys with all nine locales. The
        // imported line carries the privacy claim without the "recorded on your device" the original
        // string opens with, which is the part that was untrue for a route another app collected.
        case .apple, .whoop, .lifting, .activityFile:
            return String(localized: "This stays on your device. It is never uploaded, never synced, never shared.")
        case .detected, .manual:
            return String(localized: "Your GPS route for this session, recorded and stored on your device. Nothing leaves your phone.")
        }
    }

    // MARK: - HR curve

    @ViewBuilder private var hrCurveCard: some View {
        if hrPoints.count > 1 {
            let values = hrPoints.map(\.value)
            let lo = max(0, (values.min() ?? 60) - 8)
            let hi = (values.max() ?? 180) + 8
            VStack(alignment: .leading, spacing: NoopMetrics.gap) {
                ChartCard(
                    title: "HEART RATE",
                    subtitle: String(localized: "Beats per minute across the session"),
                    trailing: row.avgHr.map { String(localized: "avg \($0)") },
                    tint: StrandPalette.effortColor
                ) {
                    TrendChart(
                        points: hrPoints,
                        gradient: StrandPalette.effortGradient,
                        valueRange: lo...hi,
                        showsArea: true,
                        valueFormat: { String(localized: "\(Int($0.rounded())) bpm") },
                        dateFormat: { Self.tooltipTime.string(from: $0) },
                        accessibilityLabel: String(localized: "Heart rate during \(WorkoutSource.displaySport(row.sport))"),
                        workoutTimeAxis: Date(timeIntervalSince1970: TimeInterval(row.startTs - 600))...Date(timeIntervalSince1970: TimeInterval(row.endTs + 600)),
                        workoutBounds: Date(timeIntervalSince1970: TimeInterval(row.startTs))...Date(timeIntervalSince1970: TimeInterval(row.endTs)),
                        touchScrub: true
                    )
                    .padding(.bottom, 18) // room for the start/end clock times under the dashed rules
                } footer: {
                    ChartFooter([
                        ("Avg", row.avgHr.map { String(localized: "\($0) bpm") } ?? "–"),
                        ("Peak", row.maxHr.map { String(localized: "\($0) bpm") } ?? String(localized: "\(Int((values.max() ?? 0).rounded())) bpm")),
                        ("Low", String(localized: "\(Int((values.min() ?? 0).rounded())) bpm")),
                    ])
                }
                // #18: the row's Avg HR can be EDITED on the manual sheet while the graph, zones and Effort
                // stay from the recorded session (preservingCaptured keeps the captured strain/zones). When
                // the typed average disagrees materially with this trace's own mean AND the row carries that
                // captured strain/zones, say so plainly. We do NOT re-score from the typed number.
                if avgHrEditedDisclosure(traceMean: values.reduce(0, +) / Double(values.count)) {
                    Text("The average above was edited. The graph, zones and Effort stay from the recorded session.")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else if loaded {
            NoopCard {
                emptyNote("No heart-rate samples were recorded over this session's window.")
            }
        }
    }

    /// #18: whether the displayed Avg HR was edited away from what this HR trace implies. True only when the
    /// row carries CAPTURED strain or zones (so the graph/zones/Effort are from a real recording, not the
    /// typed value) AND the row's avgHr differs from the trace mean by more than a small tolerance. The
    /// tolerance absorbs ordinary rounding/bucketing drift so an unedited session never trips the note.
    private func avgHrEditedDisclosure(traceMean: Double) -> Bool {
        guard let avg = row.avgHr, row.strain != nil || row.zonesJSON != nil else { return false }
        return abs(Double(avg) - traceMean) > 3
    }

    // MARK: - HR zones

    @ViewBuilder private var zonesCard: some View {
        if let z = zoneMinutes, z.reduce(0, +) > 0 {
            // Seconds per zone, index 0 = Zone 0 (below Zone 1) … 5 = Zone 5.
            let secs = [zoneBelowSeconds] + z.map { $0 * 60 }
            let total = max(secs.reduce(0, +), 0.001)
            let zones = (shownZoneSet ?? profile.hrZoneSet).zones
            VStack(alignment: .leading, spacing: NoopMetrics.gap) {
                SectionHeader("HR Zones")
                NoopCard(tint: StrandPalette.effortColor) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            HStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .strokeBorder(StrandPalette.textTertiary, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                                    .frame(width: 14, height: 10)
                                Text("TYPICAL RANGE")
                            }
                            Spacer()
                            Text("DURATION \(Self.clock(row.durationS ?? Double(row.endTs - row.startTs)))")
                        }
                        .font(StrandFont.overline)
                        .tracking(StrandFont.overlineTracking)
                        .foregroundStyle(StrandPalette.textSecondary)
                        // Netto: one WHOOP-style row per zone (Zone 5 on top, Zone 0 last); the hatch is your
                        // typical share for this sport once at least 3 comparable sessions exist.
                        ForEach([5, 4, 3, 2, 1, 0], id: \.self) { n in
                            let share = secs[n] / total
                            let range = Self.bpmRange(zone: n, zones: zones)
                            WorkoutZoneRow(zone: n, bpm: range, share: share, seconds: secs[n],
                                           typical: n > 0 && zoneBands.count == 5 ? zoneBands[n - 1] : nil)
                        }
                        Text(zonesFromImport
                             ? "WHOOP's imported per-zone split for this session."
                             : "Time in each %HRmax zone, derived from the strap's heart rate over this window (approximate).")
                            .font(StrandFont.footnote)
                            .foregroundStyle(StrandPalette.textTertiary)
                    }
                }
            }
        }
    }

    /// "160–173 BPM", "174+ BPM" for the top zone, "<106 BPM" for Zone 0; read from the zone set in use.
    private static func bpmRange(zone n: Int, zones: [HRZone]) -> String {
        guard let first = zones.first, let last = zones.last else { return "" }
        if n == 0 { return String(localized: "<\(Int(first.lower.rounded())) BPM") }
        guard let z = zones.first(where: { $0.number == n }) else { return "" }
        if z.number == last.number { return String(localized: "\(Int(z.lower.rounded()))+ BPM") }
        return String(localized: "\(Int(z.lower.rounded()))–\(Int((z.upper - 1).rounded())) BPM")
    }

    /// h:mm:ss clock string.
    fileprivate static func clock(_ s: Double) -> String {
        let t = Int(s.rounded())
        return String(format: "%d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60)
    }

    // MARK: - Effort contribution

    private func effortCard(strain: Double) -> some View {
        // The session's Effort as the signature liquid gauge: a `LiquidVessel` tinted Effort, filled to the
        // session's contribution on the user's selected scale, with the value counting up over it — the
        // same hero language as the Workouts list's Typical Effort gauge and the Sleep Rest hero. The
        // explanatory sentence keeps its place beside the gauge.
        let displayValue = UnitFormatter.effortValue(strain, scale: effortScale)
        let scaleMax: Double = effortScale == .whoop ? 21 : 100
        let fraction = max(0, min(1, displayValue / scaleMax))
        return VStack(alignment: .leading, spacing: NoopMetrics.gap) {
            SectionHeader("Effort", overline: "This session")
            NoopCard(tint: StrandPalette.effortColor) {
                HStack(alignment: .center, spacing: 18) {
                    ZStack {
                        // Static (posed) vessel — a compact liquid gauge inside a card, so it costs a single
                        // cached frame rather than a live canvas (same call as Trends' pip vessels).
                        LiquidVessel(value: fraction, tint: StrandPalette.effortColor, animated: false)
                            .frame(width: 88, height: 88)
                        VStack(spacing: 0) {
                            // The session's Effort contribution ticks up to its value — the NOOP signature.
                            CountUpText(value: displayValue,
                                        format: { String(format: "%.1f", $0) },
                                        font: StrandFont.rounded(28),
                                        color: StrandPalette.textPrimary)
                                .shadow(color: .black.opacity(0.5), radius: 5, y: 1)
                            Text(effortScale == .whoop ? "of 21" : "of 100")
                                .font(StrandFont.caption)
                                .foregroundStyle(StrandPalette.textSecondary)
                        }
                        .allowsHitTesting(false)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(String(localized: "Effort \(UnitFormatter.effortDisplay(strain, scale: effortScale)) \(effortScale == .whoop ? "of 21" : "of 100")"))
                    Spacer(minLength: 0)
                    Text("This session's contribution to the day's Effort, as captured during the workout.")
                        .font(StrandFont.subhead)
                        .foregroundStyle(StrandPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 240, alignment: .leading)
                }
            }
            if let line = typicalLine {
                Text(line)
                    .font(StrandFont.footnote)
                    .foregroundStyle(StrandPalette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// "Typical for you: 45m · 128 bpm · Effort 42.0": medians of the same sport over 90 days. Never kcal.
    private var typicalLine: String? {
        guard let t = typical else { return nil }
        var parts: [String] = []
        if let d = t.durationS, d > 0 { parts.append(durationLabel(d)) }
        if let h = t.avgHr { parts.append(String(localized: "\(Int(h.rounded())) bpm")) }
        if let e = t.strain { parts.append(String(localized: "Effort \(UnitFormatter.effortDisplay(e, scale: effortScale))")) }
        return parts.isEmpty ? nil : String(localized: "Typical for you: \(parts.joined(separator: " · "))")
    }

    // MARK: - Bits

    private func emptyNote(_ text: String) -> some View {
        Text(text)
            .font(StrandFont.subhead)
            .foregroundStyle(StrandPalette.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func sourceBadge(_ source: String) -> some View {
        let (label, tint): (String, Color) = {
            switch WorkoutSource.classify(source) {
            case .whoop:    return (String(localized: "Whoop"), StrandPalette.accent)
            case .apple:    return (String(localized: "Apple"), StrandPalette.metricCyan)
            case .detected: return (String(localized: "Detected"), StrandPalette.metricPurple)
            case .manual:   return (String(localized: "Manual"), StrandPalette.statusWarning)
            case .lifting:  return (String(localized: "Lifting"), StrandPalette.zone2)
            case .activityFile: return (String(localized: "File"), StrandPalette.metricAmber)
            }
        }()
        return SourceBadge("\(label)", tint: tint)
    }

    // MARK: - Formatting (kept local, matching WorkoutsView's rhythm)

    private static let dateFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEEE d MMM yyyy"
        return f
    }()
    /// #1821: routed through AppClock so the Clock format setting reaches this label. Was a `static
    /// let`, which would have frozen the reader's choice at first use until the app relaunched.
    private static var timeFmt: DateFormatter { AppClock.hourMinuteFormatter() }
    /// #1821: routed through AppClock so the Clock format setting reaches this label. Was a `static
    /// let`, which would have frozen the reader's choice at first use until the app relaunched.
    private static var tooltipTime: DateFormatter { AppClock.hourMinuteFormatter() }

    private func dateLabel(_ ts: Int) -> String {
        Self.dateFmt.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
    }
    private func timeLabel(_ ts: Int) -> String {
        Self.timeFmt.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
    }
    private func timeRangeLabel(_ start: Int, _ end: Int) -> String {
        end > start ? "\(timeLabel(start))-\(timeLabel(end))" : timeLabel(start)
    }
    private func durationLabel(_ s: Double?) -> String {
        guard let s, s > 0 else { return "–" }
        let total = Int(s.rounded())
        let h = total / 3600, m = (total % 3600) / 60
        if h > 0 { return String(localized: "\(h)h \(m)m") }
        return String(localized: "\(m)m")
    }
    private func distanceLabel(_ m: Double?) -> String {
        guard let m, m > 0 else { return "–" }
        return UnitFormatter.distanceFromMeters(m, system: distanceUnitSystem)
    }
    private func grouped(_ v: Double) -> String {
        Self.intFmt.string(from: NSNumber(value: Int(v.rounded()))) ?? "\(Int(v.rounded()))"
    }
    private static let intFmt: NumberFormatter = {
        let f = NumberFormatter(); f.numberStyle = .decimal; f.maximumFractionDigits = 0; return f
    }()
}

// MARK: - Edit time

/// Two date pickers for a saved workout's start and end, validated like the manual sheet's span builder
/// (60 s to 24 h, not in the future). Save hands the dates back; the caller runs `Repository.recomputeWorkout`.
private struct WorkoutEditTimeSheet: View {
    @State var start: Date
    @State var end: Date
    let onSave: (Date, Date) -> Void
    @Environment(\.dismiss) private var dismiss

    private var valid: Bool {
        WorkoutSource.buildManualRowFromSpan(start: start, end: end, sport: "x", avgHr: nil, energyKcal: nil) != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("Start", selection: $start, in: ...Date())
                DatePicker("End", selection: $end, in: ...Date())
                if !valid {
                    Text("Choose a span of 1 minute to 24 hours that has already ended.")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.statusWarning)
                }
            }
            .navigationTitle("Edit time")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { onSave(start, end); dismiss() }.disabled(!valid)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 240)
        #endif
    }
}

// MARK: - Route map (#524)
//
// A MapKit map of the captured route polyline, drawn with start (green) + end (red) markers — the Apple
// analogue of Android's `RouteCanvas`, but on real map tiles. Built as a platform-bridged representable
// around `MKMapView` so it runs on BOTH iOS 17 and macOS 13 (SwiftUI's newer `Map { MapPolyline }` needs
// iOS 17 / macOS 14, and the macOS deployment target is 13). The map is offline-capable: MapKit caches
// tiles locally and the route itself is on-device — NOOP never sends the route anywhere.

#if canImport(MapKit) && canImport(UIKit)
import UIKit
typealias RouteMapRepresentable = UIViewRepresentable
#elseif canImport(MapKit) && canImport(AppKit)
import AppKit
typealias RouteMapRepresentable = NSViewRepresentable
#endif

#if canImport(MapKit)
struct WorkoutRouteMap: RouteMapRepresentable {
    let points: [RouteMath.LatLng]

    private var coordinates: [CLLocationCoordinate2D] {
        points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    private func makeMap(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        map.showsUserLocation = false
        configure(map, coordinator: context.coordinator)
        return map
    }

    /// Draw the polyline + start/end pins and frame the route. Replaces any existing overlays so a
    /// re-render doesn't stack them.
    private func configure(_ map: MKMapView, coordinator: Coordinator) {
        // PERF: SwiftUI calls updateUIView on every parent re-render; rebuilding the overlay and re-framing
        // the rect each time re-rasterises tiles and janks scrolling. Only redo it when the route changed.
        guard coordinator.drawn != points else { return }
        coordinator.drawn = points
        map.removeOverlays(map.overlays)
        map.removeAnnotations(map.annotations)
        let coords = coordinates
        guard coords.count >= 2 else { return }
        let line = MKPolyline(coordinates: coords, count: coords.count)
        map.addOverlay(line)

        let start = MKPointAnnotation(); start.coordinate = coords.first!; start.title = String(localized: "Start")
        let end = MKPointAnnotation(); end.coordinate = coords.last!; end.title = String(localized: "Finish")
        map.addAnnotations([start, end])

        // Frame the whole route with a little padding so the line isn't flush to the edges.
        let rect = line.boundingMapRect
        let inset = UIEdgeInsetsLikePadding
        map.setVisibleMapRect(rect, edgePadding: inset, animated: false)
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var drawn: [RouteMath.LatLng] = []
        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let line = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let r = MKPolylineRenderer(polyline: line)
            // Effort-amber world, matching the rest of the workout detail. A platform colour (the
            // renderer needs a UIColor/NSColor, not a SwiftUI Color); kept close to the Effort accent.
            r.strokeColor = RoutePlatformColor.effort
            r.lineWidth = 4
            r.lineJoin = .round
            r.lineCap = .round
            return r
        }
    }

    #if canImport(UIKit)
    private var UIEdgeInsetsLikePadding: UIEdgeInsets { UIEdgeInsets(top: 24, left: 24, bottom: 24, right: 24) }
    func makeUIView(context: Context) -> MKMapView { makeMap(context: context) }
    func updateUIView(_ map: MKMapView, context: Context) { configure(map, coordinator: context.coordinator) }
    #elseif canImport(AppKit)
    private var UIEdgeInsetsLikePadding: NSEdgeInsets { NSEdgeInsets(top: 24, left: 24, bottom: 24, right: 24) }
    func makeNSView(context: Context) -> MKMapView { makeMap(context: context) }
    func updateNSView(_ map: MKMapView, context: Context) { configure(map, coordinator: context.coordinator) }
    #endif
}

/// The route stroke colour as a platform colour (MapKit's renderer can't take a SwiftUI `Color`). A fixed
/// Effort-amber so it reads in the same colour world as the rest of the screen on both platforms.
private enum RoutePlatformColor {
    #if canImport(UIKit)
    static let effort = UIColor(red: 0.98, green: 0.62, blue: 0.16, alpha: 1.0)
    #elseif canImport(AppKit)
    static let effort = NSColor(red: 0.98, green: 0.62, blue: 0.16, alpha: 1.0)
    #endif
}
#else
/// Platforms without MapKit (none we ship, but keeps the type resolvable): no route map.
struct WorkoutRouteMap: View {
    let points: [RouteMath.LatLng]
    var body: some View { Color.clear }
}
#endif

#if DEBUG
#Preview("Workout Detail") {
    NavigationStack {
        WorkoutDetailView(row: WorkoutRow(
            startTs: Int(Date().timeIntervalSince1970) - 3600,
            endTs: Int(Date().timeIntervalSince1970),
            sport: "Running", source: "whoop", durationS: 3600, energyKcal: 712,
            avgHr: 152, maxHr: 178, strain: 14.2, distanceM: 10_400,
            zonesJSON: #"{"z1":12.5,"z2":28.0,"z3":33.5,"z4":18.0,"z5":6.0}"#, notes: nil, steps: nil))
            .environmentObject(Repository(deviceId: "preview"))
    }
    .frame(width: 1040, height: 940)
    .preferredColorScheme(.dark)
}
#endif


/// One zone row of the workout zones card: "ZONE n", its BPM range, the share in the zone colour, the
/// h:mm:ss duration (seconds dimmer), and the typical-range bar beneath.
private struct WorkoutZoneRow: View {
    let zone: Int
    let bpm: String
    let share: Double
    let seconds: Double
    let typical: ClosedRange<Double>?

    private var color: Color { zone == 0 ? StrandPalette.textTertiary : StrandPalette.hrZoneColor(zone) }
    private var pct: String {
        if seconds <= 0 { return "0%" }
        return share < 0.01 ? "<1%" : "\(Int((share * 100).rounded()))%"
    }

    var body: some View {
        let t = Int(seconds.rounded())
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("ZONE \(zone)")
                    .font(StrandFont.overline.weight(.bold))
                    .tracking(StrandFont.overlineTracking)
                    .foregroundStyle(StrandPalette.textPrimary)
                Text(bpm).font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
                Text(pct).font(StrandFont.captionNumber).foregroundStyle(color)
                Spacer()
                (Text(String(format: "%d:%02d", t / 3600, (t % 3600) / 60)).foregroundColor(StrandPalette.textPrimary)
                 + Text(String(format: ":%02d", t % 60)).font(StrandFont.caption).foregroundColor(StrandPalette.textTertiary))
                    .font(StrandFont.bodyNumber)
            }
            TypicalRangeBar(value: share, typical: typical, color: color)
        }
        .accessibilityElement(children: .combine)
    }
}
