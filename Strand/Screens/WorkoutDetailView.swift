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
//   • a header (sport displayName · date · wall-clock range) with the edit menu,
//   • an ACTIVE TIME hero, with ACTIVE KCAL and EFFORT tiles beside it,
//   • a GPS route map when the session recorded one on-device (#524) — a MapKit map of the captured
//     polyline with start/end markers, shown only when points were actually captured,
//   • an HR-curve ChartCard fed the workout's 5-min-ish HR buckets over [startTs, endTs], then avg/peak/min,
//   • an HR-zones bar — imported per-workout zones when the row carries them, else the window's raw
//     HR samples binned into age-derived %HRmax zone-minutes (honestly labelled as approximate),
//   • conditional steps, recovery, typical-comparison and Sauna sections, then About energy.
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
    /// Faded HR context in the 10-minute windows either side of the session (chart margins only).
    @State private var hrContextPoints: [TrendPoint] = []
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

    /// Netto energy split for the window (the Repository resolver), the minimum HR, the Sauna skin-temperature trace and the same-sport "typical" medians. nil/empty until loaded.
    @State private var split: NettoWorkoutCandidates.EnergySplit?
    @State private var minHr: Int?
    @State private var skinTemp: [(ts: Int, celsius: Double)] = []
    private struct Typical { let durationS: Double?; let avgHr: Double?; let strain: Double? }
    @State private var typical: Typical?
    @State private var showEditTime = false
    @State private var showSportPicker = false
    /// Typical share per zone (index 0 = Zone 1) from this sport's recent sessions; empty until loaded or below 3 sessions.
    @State private var zoneBands: [ClosedRange<Double>?] = []

    private var isSauna: Bool { row.sport == "Sauna" }
    /// Active (not wall-clock) duration in seconds; saved rows carry it, older rows fall back to their span.
    private var activeDurationS: Double {
        max(0, row.durationS ?? Double(max(0, row.endTs - row.startTs)))
    }
    /// Imported sources whose kcal column may be a total or a platform estimate, not our active split.
    private var kcalMeaningIsUnknown: Bool {
        switch WorkoutSource.classify(row.source) {
        case .whoop, .apple, .activityFile: return true
        case .manual, .detected, .lifting: return false
        }
    }
    /// Only rows the app wrote itself can be re-timed; imported history stays read-only.
    private var canEditTime: Bool {
        let c = WorkoutSource.classify(row.source)
        return c == .manual || c == .detected
    }
    /// The Apple Health write-back window is 14 days, so older workouts keep their time.
    private var tooOldToRetime: Bool { Int(Date().timeIntervalSince1970) - row.startTs > 13 * 86_400 }

    var body: some View {
        ScreenScaffold(title: nil,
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
            activeTimeHero
            energyNotes
            routeSection
            hrSection
            zonesCard
            stepsCard
            if !isSauna {
                heartRateRecoveryCard
                typicalCard
            }
            skinTempCard
            aboutEnergyCard
        }
        #if os(iOS)
        // No bar and no close button: the grabber means swipe down to close; Edit sits in the header row.
        .toolbar(.hidden, for: .navigationBar)
        .presentationDragIndicator(.visible)
        #else
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            if canEditTime { ToolbarItem(placement: .primaryAction) { editMenu } }
        }
        #endif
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
        // Same source/namespace query for the padded margins; display dates are clamped into each
        // half-open context window because SQL floors bucket timestamps.
        let beforeBuckets = await repo.workoutHrBuckets(from: row.startTs - 600, to: row.startTs - 1, source: row.source)
        let afterBuckets = await repo.workoutHrBuckets(from: row.endTs + 1, to: row.endTs + 600, source: row.source)
        let contextPoints = Self.hrContextPoints(before: beforeBuckets, startTs: row.startTs)
            + Self.hrContextPoints(after: afterBuckets, endTs: row.endTs)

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
        let lowest = await repo.workoutMinHr(from: row.startTs, to: row.endTs, source: row.source)
        let skin = isSauna ? await repo.workoutSkinTemp(from: row.startTs - 600, to: row.endTs + 600) : []
        let typ = await typicalForSport()

        await MainActor.run {
            self.split = energy
            self.minHr = lowest
            self.skinTemp = skin
            self.typical = typ
            self.route = routePoints
            self.hrPoints = points
            self.hrContextPoints = contextPoints
            self.zoneMinutes = minutes
            self.zoneBelowSeconds = below
            self.zonesFromImport = fromImport
            self.shownZoneSet = zoneSet
            self.heartRateRecovery = hrr
            self.steps = stepReadout
            self.loaded = true
        }

        // Open-page refresh: only energyKcal may follow the resolver, never duration/HR/Effort/distance.
        if let updated = Self.energyOnlyRefresh(row: row, activeKcal: energy.active, isSauna: isSauna,
                                                tooOldToRetime: tooOldToRetime) {
            await repo.updateWorkoutEnergyOnly(updated, replacing: row)
            await MainActor.run { current = updated }
            await repo.refresh()
            repo.noteWorkoutsChanged()
        }
    }

    /// What an open of the detail page may persist: only `energyKcal` (when it drifted by >= 1 kcal) on a
    /// saved manual/lifting row. Every other field is copied verbatim — an open never re-times or re-scores.
    static func energyOnlyRefresh(row: WorkoutRow, activeKcal: Double, isSauna: Bool,
                                  tooOldToRetime: Bool) -> WorkoutRow? {
        guard !isSauna, !tooOldToRetime else { return nil }
        let kind = WorkoutSource.classify(row.source)
        guard kind == .manual || kind == .lifting else { return nil }
        guard activeKcal > 0 else { return nil }
        if let have = row.energyKcal, abs(have - activeKcal) < 1 { return nil }
        return WorkoutRow(startTs: row.startTs, endTs: row.endTs, sport: row.sport, source: row.source,
                          durationS: row.durationS, energyKcal: activeKcal, avgHr: row.avgHr, maxHr: row.maxHr,
                          strain: row.strain, distanceM: row.distanceM, zonesJSON: row.zonesJSON,
                          notes: row.notes, steps: row.steps)
    }

    /// Clamp before-session context buckets (floored by SQL) into `[startTs - 600, startTs - 1]`.
    static func hrContextPoints(before buckets: [HRBucket], startTs: Int) -> [TrendPoint] {
        let lower = startTs - 600
        let upper = startTs - 1
        return buckets.map { b in
            let ts = min(max(b.ts, lower), upper)
            return TrendPoint(date: Date(timeIntervalSince1970: TimeInterval(ts)), value: b.bpm)
        }
    }

    /// Clamp after-session context buckets (floored by SQL) into `(endTs, endTs + 600]`.
    static func hrContextPoints(after buckets: [HRBucket], endTs: Int) -> [TrendPoint] {
        let lower = endTs + 1
        let upper = endTs + 600
        return buckets.map { b in
            let ts = min(max(b.ts, lower), upper)
            return TrendPoint(date: Date(timeIntervalSince1970: TimeInterval(ts)), value: b.bpm)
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
                              trailing: String(localized: "At finish \(recovery.endHR) bpm"))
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

    private var editMenu: some View {
        Menu {
            Button("Activity type") { showSportPicker = true }
            Button("Time") { showEditTime = true }.disabled(tooOldToRetime)
        } label: {
            Label("Edit", systemImage: "ellipsis")
        }
    }

    private var headerCard: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: WorkoutSource.symbol(sport: row.sport, source: row.source))
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(StrandPalette.effortColor)
                .frame(width: 44, height: 44)
                .background(StrandPalette.effortColor.opacity(0.14),
                            in: RoundedRectangle(cornerRadius: NoopMetrics.cardRadius, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(WorkoutSource.displaySport(row.sport))
                    .font(StrandFont.title2)
                    .foregroundStyle(StrandPalette.textPrimary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(dateLabel(row.startTs)) · \(timeRangeLabel(row.startTs, row.endTs))")
                    .font(StrandFont.footnote)
                    .foregroundStyle(StrandPalette.textTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if canEditTime && tooOldToRetime {
                    Text("Older workouts can't be re-timed")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textTertiary)
                }
            }
            Spacer(minLength: 0)
            #if os(iOS)
            if canEditTime {
                editMenu
                    .labelStyle(.iconOnly)
                    .menuStyle(.borderlessButton)
                    .foregroundStyle(StrandPalette.textSecondary)
                    .frame(width: 36, height: 44)
            }
            #endif
        }
        .padding(.top, 4)
    }

    // MARK: - Active time, energy, effort

    private var activeTimeHero: some View {
        let clock = ActiveWorkoutClock.clock(Int(activeDurationS))
        return VStack(alignment: .leading, spacing: NoopMetrics.gap) {
            VStack(alignment: .leading, spacing: NoopMetrics.space1) {
                Text("ACTIVE TIME").strandOverline()
                Text(clock)
                    .font(StrandFont.number(56))
                    .foregroundStyle(StrandPalette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(String(localized: "Active time \(clock)"))
            HStack(alignment: .top, spacing: NoopMetrics.gap) {
                activeKcalTile
                effortTile
            }
        }
    }

    private var activeKcalTile: some View {
        metricTile(label: kcalMeaningIsUnknown ? "Reported kcal" : "Active kcal",
                   icon: "flame.fill", iconTint: StrandPalette.metricAmber,
                   value: row.energyKcal.map { grouped($0) } ?? "–",
                   caption: totalBurn.map { String(localized: "\(grouped($0)) total · estimate") },
                   accent: row.energyKcal != nil ? StrandPalette.metricAmber : StrandPalette.textTertiary)
    }

    private var effortTile: some View {
        let strain = row.strain
        let scaleMax = effortScale == .whoop ? 21.0 : 100.0
        let caption: String? = strain.map { s in
            let value = UnitFormatter.effortValue(s, scale: effortScale)
            let state = StrainGauge.stateLabel(forFraction: max(0, min(1, value / scaleMax)))
            let scaleText = String(localized: "of \(UnitFormatter.effortScaleMax(effortScale))")
            return "\(state) · \(scaleText)"
        }
        return metricTile(label: "EFFORT", icon: "bolt.fill", iconTint: StrandPalette.effortColor,
                          value: strain.map { UnitFormatter.effortDisplay($0, scale: effortScale) } ?? "–",
                          caption: caption,
                          accent: strain != nil ? StrandPalette.effortColor : StrandPalette.textTertiary)
    }

    private func metricTile(label: LocalizedStringKey, icon: String, iconTint: Color, value: String,
                            caption: String?, accent: Color) -> some View {
        NoopCard(padding: 14, tint: accent) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: NoopMetrics.space1) {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(iconTint)
                        .accessibilityHidden(true)
                    Text(label).strandOverline()
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 4)
                Text(value)
                    .font(StrandFont.number(26))
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if let caption {
                    Text(caption)
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textTertiary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                        .padding(.top, 2)
                }
            }
        }
        .frame(minHeight: NoopMetrics.tileHeight, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Energy (Netto)

    /// The HR-based total, unless strap HR covers under half the window and the row carries its own (WHOOP's) kcal.
    private var totalBurn: Double? {
        guard let split else { return nil }
        let window = Double(max(row.endTs - row.startTs, 1))
        if Double(split.noHrSec) / window > 0.5, let kcal = row.energyKcal, kcal > 0 { return kcal }
        return split.total
    }

    /// Data-quality notes beside the energy tiles. A Sauna row names the heart-rate estimate it does not
    /// count as activity; sparse windows name their missing strap coverage.
    @ViewBuilder private var energyNotes: some View {
        if let e = split, isSauna || (e.noHrSec >= 120 && hrPoints.count > 1) {
            VStack(alignment: .leading, spacing: 4) {
                if isSauna {
                    Text("Heart-rate estimate \(grouped(e.heat)) kcal, counted as heat, not activity")
                }
                // Add-after-the-fact windows (and strap gaps) can lack heart rate: say so rather than show zeros.
                if e.noHrSec >= 120, hrPoints.count > 1 {  // else the chart placeholder says it
                    Text("No strap data for \(Int((Double(e.noHrSec) / 60).rounded())) min of this window")
                }
            }
            .font(StrandFont.footnote)
            .foregroundStyle(StrandPalette.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
        }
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

    /// The captured-route card: a MapKit map of the polyline with start/end markers, plus ONE distance
    /// and pace pair. A route needs ≥2 points; distance without a route shows the pair alone.
    @ViewBuilder private var routeSection: some View {
        if route.count >= 2 {
            VStack(alignment: .leading, spacing: NoopMetrics.gap) {
                SectionHeader("Route", overline: routeOriginLabel)
                NoopCard(padding: 0, tint: StrandPalette.effortColor) {
                    VStack(alignment: .leading, spacing: 0) {
                        WorkoutRouteMap(points: route)
                            .frame(height: 220)
                            .clipShape(RoundedRectangle(cornerRadius: NoopMetrics.cardRadius,
                                                        style: .continuous))
                            .accessibilityLabel(routeAccessibilityLabel)
                        distancePacePair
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
        } else if row.distanceM != nil {
            NoopCard {
                distancePacePair
            }
        }
    }

    private var distancePacePair: some View {
        HStack(spacing: 0) {
            routeStat(String(localized: "Distance"), distanceLabel(row.distanceM),
                      tint: StrandPalette.metricCyan)
            routeStat(String(localized: "Avg pace"), paceLabel, tint: StrandPalette.effortBright)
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
        let secs = activeDurationS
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

    // MARK: - HR curve + stats

    private var hrSection: some View {
        VStack(alignment: .leading, spacing: NoopMetrics.gap) {
            hrCurveCard
            NoopCard(tint: StrandPalette.metricRose) {
                HStack(spacing: 0) {
                    hrStat(String(localized: "AVG"), row.avgHr)
                    hrStatDivider
                    hrStat(String(localized: "PEAK"), row.maxHr)
                    hrStatDivider
                    hrStat(String(localized: "MIN"), minHr)
                }
            }
        }
    }

    private func hrStat(_ label: String, _ bpm: Int?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).strandOverline()
            Text(bpm.map { "\($0)" } ?? "–")
                .font(StrandFont.number(26))
                .foregroundStyle(bpm != nil ? StrandPalette.metricRose : StrandPalette.textTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if bpm != nil {
                Text(verbatim: "bpm")
                    .font(StrandFont.footnote)
                    .foregroundStyle(StrandPalette.textTertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var hrStatDivider: some View {
        Rectangle()
            .fill(StrandPalette.hairline)
            .frame(width: 1, height: 48)
    }

    @ViewBuilder private var hrCurveCard: some View {
        if hrPoints.count > 1 {
            let range = Self.hrChartYRange(session: hrPoints, context: hrContextPoints)
            VStack(alignment: .leading, spacing: NoopMetrics.gap) {
                ChartCard(
                    title: "HEART RATE",
                    subtitle: String(localized: "Beats per minute across the session"),
                    tint: StrandPalette.effortColor
                ) {
                    TrendChart(
                        points: hrPoints,
                        gradient: StrandPalette.effortGradient,
                        valueRange: range,
                        showsArea: true,
                        valueFormat: { String(localized: "\(Int($0.rounded())) bpm") },
                        dateFormat: { Self.tooltipTime.string(from: $0) },
                        accessibilityLabel: String(localized: "Heart rate during \(WorkoutSource.displaySport(row.sport))"),
                        workoutTimeAxis: Date(timeIntervalSince1970: TimeInterval(row.startTs - 600))...Date(timeIntervalSince1970: TimeInterval(row.endTs + 600)),
                        workoutBounds: Date(timeIntervalSince1970: TimeInterval(row.startTs))...Date(timeIntervalSince1970: TimeInterval(row.endTs)),
                        touchScrub: true,
                        contextPoints: hrContextPoints,
                        contextMaxGap: 15,
                        sessionMaxGap: Self.hrContextMaxGap(startTs: row.startTs, endTs: row.endTs)
                    )
                }
                // #18: the row's Avg HR can be EDITED on the manual sheet while the graph, zones and Effort
                // stay from the recorded session (preservingCaptured keeps the captured strain/zones). When
                // the typed average disagrees materially with this trace's own mean AND the row carries that
                // captured strain/zones, say so plainly. We do NOT re-score from the typed number.
                if let traceMean = Self.hrTraceMean(session: hrPoints, context: hrContextPoints),
                   avgHrEditedDisclosure(traceMean: traceMean) {
                    Text("The average shown was edited. The graph, zones and Effort stay from the recorded session.")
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

    /// Chart y-range covering session plus faded context margins, with 8 bpm padding and a 0 floor.
    static func hrChartYRange(session: [TrendPoint], context: [TrendPoint]) -> ClosedRange<Double> {
        let values = (session + context).map(\.value)
        let lo = max(0, (values.min() ?? 60) - 8)
        let hi = (values.max() ?? 180) + 8
        return lo...hi
    }

    /// Mean of the recorded session trace alone; context points never shift the edited-average check.
    static func hrTraceMean(session: [TrendPoint], context: [TrendPoint]) -> Double? {
        guard !session.isEmpty else { return nil }
        return session.reduce(0) { $0 + $1.value } / Double(session.count)
    }

    /// Session bucket width for gap continuity (the same 15...300 s rule as Repository.workoutHrBuckets).
    static func hrContextMaxGap(startTs: Int, endTs: Int) -> TimeInterval {
        let span = max(0, endTs - startTs)
        return TimeInterval(max(15, min(300, span / 120)))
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
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .strokeBorder(StrandPalette.textTertiary, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                                .frame(width: 14, height: 10)
                            Text("TYPICAL RANGE")
                            Spacer(minLength: 0)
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
                             : "Time in each of your heart-rate zones (from your resting and max heart rate), from the strap's heart rate over this window.")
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
        if n == 0 { return String(localized: "<\(ZoneRangeText.bounds(first, isTop: false).lower) BPM") }
        guard let z = zones.first(where: { $0.number == n }) else { return "" }
        let b = ZoneRangeText.bounds(z, isTop: z.number == last.number)
        guard let upper = b.upper else { return String(localized: "\(b.lower)+ BPM") }
        return String(localized: "\(b.lower)–\(upper) BPM")
    }

    // MARK: - Conditional sections

    @ViewBuilder private var stepsCard: some View {
        if WorkoutCatalog.isOnFoot(row.sport) {
            StatTile(label: "Steps",
                     value: steps.map { grouped(Double($0.count)) } ?? "–",
                     caption: steps.map { $0.fromStrap ? String(localized: "strap")
                                                      : String(localized: "phone") },
                     accent: steps != nil ? StrandPalette.metricCyan : StrandPalette.textTertiary)
        }
    }

    @ViewBuilder private var typicalCard: some View {
        if let line = typicalLine {
            NoopCard {
                Text(line)
                    .font(StrandFont.subhead)
                    .foregroundStyle(StrandPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var aboutEnergyCard: some View {
        NoopCard {
            VStack(alignment: .leading, spacing: NoopMetrics.space2) {
                Text("About energy").strandOverline()
                Text("Active energy is the estimated energy used above rest. Total energy includes resting energy during the workout. Estimates may update after your strap syncs.")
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

    // MARK: - Formatting (kept local, matching WorkoutsView's rhythm)

    private static let shortDateFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE d MMM"
        return f
    }()
    /// #1821: routed through AppClock so the Clock format setting reaches this label. Was a `static
    /// let`, which would have frozen the reader's choice at first use until the app relaunched.
    private static var timeFmt: DateFormatter { AppClock.hourMinuteFormatter() }
    /// #1821: routed through AppClock so the Clock format setting reaches this label. Was a `static
    /// let`, which would have frozen the reader's choice at first use until the app relaunched.
    private static var tooltipTime: DateFormatter { AppClock.hourMinuteFormatter() }

    private func dateLabel(_ ts: Int) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(ts))
        if Calendar.current.isDateInToday(date) { return String(localized: "Today") }
        if Calendar.current.isDateInYesterday(date) { return String(localized: "Yesterday") }
        return Self.shortDateFmt.string(from: date)
    }
    private func timeLabel(_ ts: Int) -> String {
        Self.timeFmt.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
    }
    private func timeRangeLabel(_ start: Int, _ end: Int) -> String {
        end > start ? "\(timeLabel(start))–\(timeLabel(end))" : timeLabel(start)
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

/// The route stroke colour as a platform colour (MapKit's renderer can't take a SwiftUI `Color`), bridged
/// from the Effort palette token so it stays in the same colour world as the rest of the screen.
private enum RoutePlatformColor {
    #if canImport(UIKit)
    static var effort: UIColor { UIColor(StrandPalette.effortColor) }
    #elseif canImport(AppKit)
    static var effort: NSColor { NSColor(StrandPalette.effortColor) }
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


/// One zone row of the workout zones card: "ZONE n", its BPM range, the h:mm:ss duration (seconds dimmer),
/// and the typical-range bar beneath.
private struct WorkoutZoneRow: View {
    let zone: Int
    let bpm: String
    let share: Double
    let seconds: Double
    let typical: ClosedRange<Double>?

    private var color: Color { zone == 0 ? StrandPalette.textTertiary : StrandPalette.hrZoneColor(zone) }

    var body: some View {
        let t = Int(seconds.rounded())
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("ZONE \(zone)")
                    .font(StrandFont.overline.weight(.bold))
                    .tracking(StrandFont.overlineTracking)
                    .foregroundStyle(StrandPalette.textPrimary)
                Text(bpm).font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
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
