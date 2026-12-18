import SwiftUI
import StrandDesign
import StrandAnalytics
import WhoopStore

/// Live workout mode (#238) — the in-exercise screen: a big live heart rate, the current HR zone,
/// elapsed time, and live effort building, all from the SAME live feed and scorers the rest of the
/// app uses (no invented numbers). Presented while a manual workout is active, entered from the
/// Start-workout control on Live. End stops the workout and dismisses.
///
/// Live HR is the smoothed `AppModel.bpm`; the zone is derived from the user's HR-max via the shared
/// `HRZones` model; elapsed time ticks from the workout's start (a TimelineView, no manual Timer);
/// effort is the running `ActiveWorkout.liveStrain` (StrainScorer over the captured window).
struct LiveWorkoutView: View {
    @EnvironmentObject private var model: AppModel
    // PERF (scroll/recompose): this screen deliberately does NOT observe `LiveState` directly. A connected
    // strap publishes `LiveState` ~1 Hz (HR + each R-R packet, plus sensor frames), and an
    // `@EnvironmentObject live` here would invalidate the WHOLE body on every tick. The only region that
    // genuinely needs `live` is the additive sensor readout (speed / cadence / power), so it's extracted
    // into the small `SensorRowIfPresent` leaf below that owns its OWN `@EnvironmentObject live`. A sensor/
    // R-R packet now re-renders just that row, not the hero.
    let onClose: () -> Void

    /// Effort display scale (#268) — routes the live Effort read-out through the shared helper so it
    /// matches every other surface. Display-only; the captured value stays stored 0–100.
    @AppStorage(UnitPrefs.effortScaleKey) private var effortScaleRaw = EffortScale.hundred.rawValue
    private var effortScale: EffortScale { UnitPrefs.resolveEffortScale(effortScaleRaw) }

    /// Keep the screen awake while recording (#703). Opt-in, default off; the toggle lives in Settings.
    /// Read here so we can hold the idle timer off only while this in-exercise screen is up and release it
    /// the moment it leaves, which is exactly the bounded usage Apple asks for. iOS-only (no-op on Mac).
    @AppStorage("workoutKeepScreenOn") private var keepScreenOn = false

    /// Guards the destructive End action behind a confirm (#517) — a stray tap on the compact exit
    /// control must not end the workout instantly with no way back.
    @State private var showEndConfirm = false
    @State private var showDeleteConfirm = false

    private static let bottomControlDiameter: CGFloat = 56
    private static let dockBarInset: CGFloat = 4
    private static let dockBarHeight: CGFloat = 64
    private static let zoneTrackHeight: CGFloat = 40

    /// After End the sheet stays up to show the save outcome; the detail page replaces it on "View details".
    @State private var showSaved = false
    @State private var savedDetail: WorkoutRow?

    var body: some View {
        if let row = savedDetail {
            NavigationStack { WorkoutDetailView(row: row).environmentObject(model.repo) }
        } else if showSaved {
            WorkoutSavedView(outcome: model.workoutSaveOutcome ?? .saving(sport: ""),
                             onViewDetails: { savedDetail = $0; model.clearWorkoutSaveOutcome() },
                             onDone: { model.clearWorkoutSaveOutcome(); onClose() },
                             onRetry: { model.retrySaveLastWorkout() })
        } else {
            recordingBody
        }
    }

    private var recordingBody: some View {
        scrollColumn
            .safeAreaInset(edge: .top, spacing: 0) { header }
            .safeAreaInset(edge: .bottom, spacing: 0) { dock }
            #if os(iOS)
            .presentationDragIndicator(.visible)
            #endif
            // A scenic Effort-tinted backdrop behind the whole in-exercise screen, fading to the base — the
            // live workout reads as an Effort-world hero, not a flat panel.
            .background {
                ScenicHeroBackground(domain: .effort)
                    .ignoresSafeArea()
            }
            // If the workout ended elsewhere (process restart cleared it), close the screen.
            .onChangeCompat(of: model.activeWorkout == nil) { gone in if gone && !showSaved { onClose() } }
            // Arm the realtime HR stream while the in-exercise screen is up (#681). On a WHOOP 5/MG live HR
            // only flows while the puffin realtime stream is armed; previously only the Live tab armed it, so
            // starting a manual workout straight from Workouts (Live never opened) left `model.bpm == nil` —
            // captureWorkoutSample bailed on every sample and endWorkout silently discarded the empty
            // session. Ref-counted in AppModel, so when this sheet sits over an already-armed Live tab the
            // two balance and neither disarms the other (mirrors Android LiveWorkoutScreen's DisposableEffect
            // requestRealtimeHr/releaseRealtimeHr). Balanced: one start on appear, one stop on disappear.
            .onAppear {
                model.startRealtimeHR()
                // Hold the display awake for the session only if the user opted in (#703).
                if keepScreenOn { ScreenIdle.keepAwake(true) }
            }
            .onDisappear {
                model.stopRealtimeHR()
                // Always release on the way out so the system idle timer resumes. Even if the toggle was
                // flipped off mid-workout, this clears any hold we placed.
                ScreenIdle.keepAwake(false)
            }
            // Confirm before ending (#517): ending still requires an explicit confirm so a stray tap on the
            // compact exit control cannot discard the in-progress recording with no way back.
            .alert("End this workout?",
                   isPresented: $showEndConfirm) {
                Button("Cancel", role: .cancel) { }
                Button("End", role: .destructive) {
                    showSaved = true
                    model.endWorkout()
                }
            } message: {
                switch model.activeWorkoutSaveBlocker {
                case .tooShort?: Text("Shorter than a minute, so it won't be saved.")
                case .noData?: Text("No heart rate or route was captured, so it won't be saved.")
                case nil: Text("This stops recording and saves what's captured so far. It can't be resumed.")
                }
            }
            .confirmationDialog("Delete", isPresented: $showDeleteConfirm,
                                titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    model.discardWorkout()
                    onClose()
                }
                Button("Cancel", role: .cancel) { }
            }
    }

    // MARK: - Scroll column

    private var scrollColumn: some View {
        LiveBPMScope(bpm: model.liveBPM) {
            GeometryReader { geo in
                let zoneSet = model.zoneSet
                let zone = model.bpm.map { zoneSet.zoneNumber(forBPM: Double($0)) } ?? 0
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Spacer(minLength: NoopMetrics.space2)
                        hero(zone: zone, zoneSet: zoneSet)
                        Spacer(minLength: NoopMetrics.space6)
                        DistancePaceRowIfPresent(recorder: model.gpsRecorder)
                        SensorRowIfPresent()
                        zoneCard(zone: zone, zoneSet: zoneSet)
                    }
                    .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .top)
                    .screenPadding()
                }
                #if os(iOS)
                .scrollBounceBehavior(.basedOnSize)
                #endif
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        let workout = model.activeWorkout
        let paused = workout?.isPaused == true
        let sport = workout?.sport ?? WorkoutCatalog.defaultSportName
        let statusColor = paused ? StrandPalette.statusWarning : StrandPalette.metricRose
        return HStack(alignment: .center, spacing: NoopMetrics.space2) {
            Button { onClose() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(StrandPalette.textPrimary)
                    .frame(width: NoopMetrics.compactControlSize, height: NoopMetrics.compactControlSize)
                    .contentShape(Circle())
            }
            .nativeLiquidGlassWorkoutControl()
            .accessibilityLabel(Text("Minimize workout"))
            .accessibilityHint(Text("Recording continues"))

            Spacer(minLength: 0)

            HStack(alignment: .center, spacing: NoopMetrics.space2) {
                WorkoutTypeIcon(workoutType: sport, size: 16, color: StrandPalette.effortColor)
                VStack(alignment: .leading, spacing: 0) {
                    Text(sport)
                        .font(StrandFont.headline)
                        .foregroundStyle(StrandPalette.textPrimary)
                        .lineLimit(1)
                    HStack(spacing: NoopMetrics.space1) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 7, height: 7)
                        Group {
                            if paused { Text("Paused") }
                            else { Text("Recording") }
                        }
                        .font(StrandFont.overline).tracking(StrandFont.overlineTracking)
                        .textCase(.uppercase)
                        .foregroundStyle(statusColor)
                    }
                }
            }

            Spacer(minLength: 0)

            Button { showDeleteConfirm = true } label: {
                Image(systemName: "trash")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(StrandPalette.statusCritical)
                    .frame(width: NoopMetrics.compactControlSize, height: NoopMetrics.compactControlSize)
                    .contentShape(Circle())
            }
            .nativeLiquidGlassWorkoutControl()
            .accessibilityLabel(Text("Delete workout"))
        }
        .frame(height: 44)
        .screenPadding()
    }

    // MARK: - Hero

    private func hero(zone: Int, zoneSet: HRZoneSet) -> some View {
        VStack(spacing: NoopMetrics.space1) {
            if let bpm = model.bpm {
                CountUpText(value: Double(bpm),
                            format: { "\(Int($0.rounded()))" },
                            font: StrandFont.display(104),
                            color: zone >= 1 ? StrandPalette.hrZoneColor(zone) : StrandPalette.textPrimary)
                    .tracking(StrandFont.displayTracking(104))
            } else {
                Text("—")
                    .font(StrandFont.display(104))
                    .foregroundStyle(StrandPalette.textTertiary)
            }
            HStack(spacing: NoopMetrics.space1) {
                Image(systemName: "heart.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(StrandPalette.textSecondary)
                    .accessibilityHidden(true)
                Text("bpm")
                    .font(StrandFont.subhead)
                    .foregroundStyle(StrandPalette.textSecondary)
            }
            if model.bpm == nil {
                Text("Waiting for heart rate")
                    .font(StrandFont.subhead)
                    .foregroundStyle(StrandPalette.textSecondary)
            } else {
                zoneLine(zone: zone, zoneSet: zoneSet)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func zoneLine(zone: Int, zoneSet: HRZoneSet) -> some View {
        let title = zone >= 1 ? String(localized: "Zone \(zone) · \(Self.zoneName(zone))")
                              : String(localized: "Below Zone 1")
        let range = zone >= 1 ? ZoneRangeText.zoneRangeText(zoneSet, zone: zone)
                              : Self.belowZone1Range(zoneSet)
        let titleColor = zone >= 1 ? StrandPalette.hrZoneColor(zone) : StrandPalette.textPrimary
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: NoopMetrics.space2) {
                Text(title)
                    .font(StrandFont.headline)
                    .foregroundStyle(titleColor)
                Text(range)
                    .font(StrandFont.subhead)
                    .foregroundStyle(StrandPalette.textSecondary)
            }
            VStack(spacing: NoopMetrics.spaceHalf) {
                Text(title)
                    .font(StrandFont.headline)
                    .foregroundStyle(titleColor)
                Text(range)
                    .font(StrandFont.subhead)
                    .foregroundStyle(StrandPalette.textSecondary)
            }
        }
    }

    // MARK: - Zone card

    private func zoneCard(zone: Int, zoneSet: HRZoneSet) -> some View {
        // shortcut: sorts every second, fine to ~3 h at 1 Hz, make incremental if profiled
        let tiz = HRZones.timeInZone(model.activeWorkout?.samples ?? [], zoneSet: zoneSet)
        let maxSeconds = tiz.seconds.max() ?? 0
        let workout = model.activeWorkout
        let avg = workout?.avgHr ?? 0
        let peak = workout?.peakHr ?? 0
        return NoopCard(padding: NoopMetrics.cardInnerPadding) {
            VStack(alignment: .leading, spacing: NoopMetrics.space3) {
                Text("TIME IN ZONES")
                    .font(StrandFont.overline).tracking(StrandFont.overlineTracking)
                    .foregroundStyle(StrandPalette.textSecondary)
                HStack(alignment: .top, spacing: NoopMetrics.space2) {
                    ForEach(1...5, id: \.self) { z in
                        let active = z == zone
                        let color = StrandPalette.hrZoneColor(z)
                        let seconds = tiz.seconds(inZone: z)
                        let fraction = maxSeconds > 0 ? seconds / maxSeconds : 0
                        VStack(spacing: NoopMetrics.space1) {
                            ZStack(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: NoopMetrics.space1, style: .continuous)
                                    .fill(color.opacity(0.14))
                                RoundedRectangle(cornerRadius: NoopMetrics.space1, style: .continuous)
                                    .fill(color.opacity(active ? 1 : 0.55))
                                    .frame(height: Self.zoneTrackHeight * CGFloat(fraction))
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: Self.zoneTrackHeight)
                            .overlay(
                                RoundedRectangle(cornerRadius: NoopMetrics.space1, style: .continuous)
                                    .strokeBorder(active ? color : StrandPalette.hairline,
                                                  lineWidth: active ? 1.5 : 1)
                            )
                            Text("Z\(z)")
                                .font(StrandFont.overline).tracking(StrandFont.overlineTracking)
                                .foregroundStyle(active ? color : StrandPalette.textTertiary)
                            Text(ActiveWorkoutClock.clock(Int(seconds.rounded())))
                                .font(StrandFont.captionNumber)
                                .foregroundStyle(active ? StrandPalette.textPrimary : StrandPalette.textSecondary)
                                .lineLimit(1).minimumScaleFactor(0.6)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                if tiz.belowZone1 >= 60 {
                    Text("Below Zone 1 · \(ActiveWorkoutClock.clock(Int(tiz.belowZone1.rounded())))")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textSecondary)
                }
                Rectangle()
                    .fill(StrandPalette.hairline)
                    .frame(height: NoopMetrics.hairlineWidth)
                HStack(spacing: 0) {
                    zoneStat(String(localized: "AVG"),
                             value: avg > 0 ? "\(avg)" : "—",
                             showsUnit: avg > 0)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Rectangle()
                        .fill(StrandPalette.hairline)
                        .frame(width: NoopMetrics.hairlineWidth, height: 28)
                        .padding(.horizontal, NoopMetrics.space3)
                    zoneStat(String(localized: "PEAK"),
                             value: peak > 0 ? "\(peak)" : "—",
                             showsUnit: peak > 0)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func zoneStat(_ label: String, value: String, showsUnit: Bool) -> some View {
        VStack(alignment: .leading, spacing: NoopMetrics.spaceHalf) {
            Text(label)
                .font(StrandFont.overline).tracking(StrandFont.overlineTracking)
                .foregroundStyle(StrandPalette.textSecondary)
            HStack(alignment: .firstTextBaseline, spacing: NoopMetrics.space1) {
                Text(value)
                    .font(StrandFont.number(22))
                    .foregroundStyle(StrandPalette.textPrimary)
                if showsUnit {
                    Text("bpm")
                        .font(StrandFont.caption)
                        .foregroundStyle(StrandPalette.textTertiary)
                }
            }
        }
    }

    // MARK: - Dock

    private var dock: some View {
        let workout = model.activeWorkout
        let paused = workout?.isPaused == true
        let startTs = workout.map { Int($0.start.timeIntervalSince1970) } ?? Int(Date().timeIntervalSince1970)
        let sport = workout?.sport ?? WorkoutCatalog.defaultSportName
        let hasEffortScore = !(workout?.samples.isEmpty ?? true)
        let strain = workout?.liveStrain ?? 0
        let displayEffort = UnitFormatter.effortValue(strain, scale: effortScale)
        let maxValue = effortScale == .whoop ? 21.0 : 100.0
        let fraction = min(max(displayEffort / maxValue, 0), 1)
        let effortState = StrainGauge.stateLabel(forFraction: fraction)
        let scaleCaption = String(localized: "of \(UnitFormatter.effortScaleMax(effortScale))")
        let effortValue = hasEffortScore ? UnitFormatter.effortDisplay(strain, scale: effortScale) : "—"
        let effortCaption = "\(effortState) \(scaleCaption)"
        let effortA11y = "\(effortValue) \(effortState) \(scaleCaption)"
        return VStack(spacing: NoopMetrics.space2) {
            HStack(alignment: .top, spacing: NoopMetrics.space3) {
                LiveEnergyTile(repo: model.repo, startTs: startTs, sport: sport, isPaused: paused)
                EffortTile(value: effortValue, caption: effortCaption, accessibilityValue: effortA11y)
            }
            controlBar(paused: paused)
        }
        .padding(.horizontal, NoopMetrics.space4)
        .padding(.top, NoopMetrics.space2)
        .padding(.bottom, NoopMetrics.space3)
    }

    private func controlBar(paused: Bool) -> some View {
        HStack(spacing: 0) {
            pauseWorkoutGlassButton(paused: paused)
            Spacer(minLength: NoopMetrics.space2)
            bottomElapsedTimer(paused: paused)
                .allowsHitTesting(false)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Spacer(minLength: NoopMetrics.space2)
            endWorkoutGlassButton
        }
        .padding(Self.dockBarInset)
        .frame(height: Self.dockBarHeight)
        .background {
            NoopPanelSurface(cornerRadius: NoopVisualStyle.pillRadius, elevated: true)
        }
    }

    private func bottomElapsedTimer(paused: Bool) -> some View {
        Group {
            if let workout = model.activeWorkout {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(Self.elapsed(seconds: workout.elapsed()))
                        .font(StrandFont.number(40)).monospacedDigit()
                        .foregroundStyle(paused ? StrandPalette.textSecondary : StrandPalette.textPrimary)
                        .contentTransition(.numericText())
                }
                .accessibilityLabel(Text("Elapsed time"))
                .accessibilityValue(Text(Self.elapsed(seconds: workout.elapsed())))
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var endWorkoutGlassButton: some View {
        Button { showEndConfirm = true } label: {
            Image(systemName: "stop.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(StrandPalette.statusCritical)
                .frame(width: Self.bottomControlDiameter, height: Self.bottomControlDiameter)
                .contentShape(Circle())
        }
        .nativeLiquidGlassWorkoutControl()
        .accessibilityLabel(Text("End workout"))
        .accessibilityHint(Text("Stops recording and saves what's captured so far"))
    }

    private func pauseWorkoutGlassButton(paused: Bool) -> some View {
        Button { model.toggleWorkoutPause() } label: {
            Image(systemName: paused ? "play.fill" : "pause.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(paused ? StrandPalette.accent : StrandPalette.textPrimary)
                .frame(width: Self.bottomControlDiameter, height: Self.bottomControlDiameter)
                .contentShape(Circle())
        }
        .nativeLiquidGlassWorkoutControl()
        .accessibilityLabel(Text(paused ? "Resume" : "Pause"))
    }

    // MARK: - Helpers

    /// Delegates to the shared clock. This carried its own `%d:%02d` with NO hour roll-over, so a
    /// 90-minute session read "90:00" here while Android's live workout screen read "1:30:00" — and,
    /// after the card fix, while the iOS card that opens THIS screen read "1:30:00" too. The math was
    /// already pause-aware (`workout.elapsed()`); only the formatting was the odd one out.
    private static func elapsed(seconds: TimeInterval) -> String {
        ActiveWorkoutClock.clock(Int(seconds))
    }

    private static func zoneName(_ zone: Int) -> String {
        switch zone {
        case 1: return String(localized: "Recovery")
        case 2: return String(localized: "Fat burn")
        case 3: return String(localized: "Aerobic")
        case 4: return String(localized: "Threshold")
        case 5: return String(localized: "Maximum")
        default: return ""
        }
    }

    private static func belowZone1Range(_ set: HRZoneSet) -> String {
        guard let lower = set.zones.first?.lower else { return "" }
        return String(localized: "under \(Int(lower.rounded(.up))) bpm")
    }
}

// MARK: - Native Liquid Glass workout controls

private extension View {
    /// Platform-owned circular chrome for the live-workout bottom controls. iOS 26 uses the interactive
    /// Liquid Glass button material; macOS and older iOS keep the same circular geometry with the
    /// same native-system material fallback the Home header buttons already use.
    @ViewBuilder
    func nativeLiquidGlassWorkoutControl() -> some View {
        self.nativeLiquidGlassButtonChrome(controlSize: .large) {
            self
                .buttonStyle(LiquidPressStyle())
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.8))
        }
    }
}

// MARK: - Dock tiles

/// Live active calories tile. Polls the same repository energy resolver the saved workout uses, on a
/// 30 s cadence (10 s while waiting for the first heart-rate-backed window) only while the scene is active.
private struct LiveEnergyTile: View {
    let repo: Repository
    let startTs: Int
    let sport: String
    let isPaused: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var state: LiveEnergyState?

    private static let groupedFmt: NumberFormatter = {
        let f = NumberFormatter(); f.numberStyle = .decimal; f.maximumFractionDigits = 0; return f
    }()

    var body: some View {
        NoopCard(padding: 14) {
            VStack(alignment: .leading, spacing: NoopMetrics.space1) {
                HStack(spacing: NoopMetrics.space1) {
                    Image(systemName: "flame.fill")
                        .font(StrandFont.overline)
                        .foregroundStyle(StrandPalette.metricAmber)
                        .accessibilityHidden(true)
                    Text("ACTIVE KCAL")
                        .font(StrandFont.overline).tracking(StrandFont.overlineTracking)
                        .foregroundStyle(StrandPalette.textSecondary)
                }
                Text(valueText)
                    .font(StrandFont.number(40))
                    .foregroundStyle(StrandPalette.textPrimary)
                    .lineLimit(1).minimumScaleFactor(0.6)
                if let captionText = captionText {
                    Text(captionText)
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                let nowTs = Int(Date().timeIntervalSince1970)
                let split = await repo.nettoWorkoutEnergy(start: startTs, end: max(nowTs, startTs))
                let next = NettoWorkoutCandidates.liveEnergyState(split, isHeatSport: sport == "Sauna")
                state = next
                let seconds: UInt64
                if case .waiting = next { seconds = 10 } else { seconds = 30 }
                do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) }
                catch { return }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Active calories"))
        .accessibilityValue(Text(accessibilityValue))
    }

    private var valueText: String {
        switch state {
        case .some(.counting(let active, _)): return grouped(active)
        case .some(.waiting), .some(.heat), .none: return "—"
        }
    }

    private var captionText: String? {
        switch state {
        case .none:
            return nil
        case .some(.waiting):
            return String(localized: "First reading in ~1 min")
        case .some(.heat):
            return String(localized: "Heat is not counted as activity")
        case .some(.counting(_, let total)):
            if isPaused { return String(localized: "Counts through pauses") }
            return String(localized: "\(grouped(total)) total · estimate")
        }
    }

    private var accessibilityValue: String {
        switch state {
        case .some(.counting(let active, let total)):
            return String(localized: "\(grouped(active)) kilocalories, estimate, \(grouped(total)) in total")
        case .some(.waiting):
            return String(localized: "First reading in ~1 min")
        case .some(.heat):
            return String(localized: "Heat is not counted as activity")
        case .none:
            return "—"
        }
    }

    private func grouped(_ value: Int) -> String {
        Self.groupedFmt.string(from: NSNumber(value: value)) ?? "\(value)"
    }
}

/// Live Effort tile: same Effort display scale and `StrainGauge` state word as the rest of the app.
private struct EffortTile: View {
    let value: String
    let caption: String
    let accessibilityValue: String

    var body: some View {
        NoopCard(padding: 14) {
            VStack(alignment: .leading, spacing: NoopMetrics.space1) {
                HStack(spacing: NoopMetrics.space1) {
                    Image(systemName: "bolt.fill")
                        .font(StrandFont.overline)
                        .foregroundStyle(StrandPalette.effortColor)
                        .accessibilityHidden(true)
                    Text("EFFORT")
                        .font(StrandFont.overline).tracking(StrandFont.overlineTracking)
                        .foregroundStyle(StrandPalette.textSecondary)
                }
                Text(value)
                    .font(StrandFont.number(40))
                    .foregroundStyle(StrandPalette.textPrimary)
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text(caption)
                    .font(StrandFont.footnote)
                    .foregroundStyle(StrandPalette.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Effort"))
        .accessibilityValue(Text(accessibilityValue))
    }
}

// MARK: - Live-observing leaf (scroll-stutter isolation)

/// Additive readout for a connected standard fitness sensor (a footpod / bike speed-cadence sensor /
/// power meter) feeding RSC/CSC/CPS ALONGSIDE heart rate. Only the fields the sensor actually sent
/// render — each metric is dropped when its value is absent, and the WHOLE block is hidden when nothing
/// is present (`live.hasSensorMetrics`), so a plain HR-only workout looks exactly as before. Speed follows
/// the exercise-distance preference; cadence stays per-minute and power in watts.
///
/// This is a standalone leaf that owns its OWN `@EnvironmentObject live` (the parent `LiveWorkoutView`
/// no longer observes `LiveState`), so an incoming sensor / R-R packet re-renders only this row, not the
/// HR hero / effort gauge / zone rail above.
private struct SensorRowIfPresent: View {
    @EnvironmentObject private var live: LiveState
    @AppStorage(UnitPrefs.systemKey) private var unitSystemRaw = UnitSystem.metric.rawValue
    @AppStorage(UnitPrefs.distanceSystemKey) private var distanceSystemRaw = ""
    private var distanceUnitSystem: UnitSystem {
        UnitPrefs.resolveDistance(
            system: UnitSystem(rawValue: unitSystemRaw) ?? .metric,
            override: distanceSystemRaw)
    }

    var body: some View {
        if live.hasSensorMetrics {
            let speed = UnitFormatter.speedFromKilometersPerHour(
                live.sensorSpeedKmh, system: distanceUnitSystem)
            let cadence = LiveState.formatCadence(live.sensorCadence)
            let power = LiveState.formatPowerWatts(live.sensorPowerWatts)
            NoopCard(padding: NoopMetrics.cardInnerPadding) {
                VStack(alignment: .leading, spacing: NoopMetrics.space3) {
                    Text("SENSOR")
                        .font(StrandFont.overline).tracking(StrandFont.overlineTracking)
                        .foregroundStyle(StrandPalette.textSecondary)
                    HStack(spacing: NoopMetrics.gap) {
                        if let speed { stat(String(localized: "SPEED"), speed) }
                        if let cadence { stat(String(localized: "CADENCE"), "\(cadence)/min") }
                        if let power { stat(String(localized: "POWER"), "\(power) W") }
                    }
                }
            }
            .padding(.bottom, NoopMetrics.gap)
        }
    }

    /// Compact sensor value used inside this leaf's shared panel, keeping its high-frequency updates
    /// isolated from the rest of the workout screen.
    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: NoopMetrics.space1) {
            Text(title)
                .font(StrandFont.overline).tracking(StrandFont.overlineTracking)
                .foregroundStyle(StrandPalette.textSecondary)
            Text(value)
                .font(StrandFont.number(34))
                .foregroundStyle(StrandPalette.textPrimary)
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Live GPS distance + average pace on the active-workout screen, for distance sports (#1195). The main
/// gap this closes: the recorder already computes and publishes `distanceM` / `paceSecPerKm` on every
/// accepted fix, but they were only ever shown in the post-workout detail view — never live.
///
/// A standalone leaf that owns its OWN `@ObservedObject` on the recorder (the parent `LiveWorkoutView`
/// does not observe it), so a GPS fix re-renders only this card — not the HR hero / effort gauge above,
/// the same scroll-stutter isolation as `SensorRowIfPresent`. Self-gates to nothing until two accepted
/// fixes, so a denied-permission or GPS-less (Mac) session shows no empty card. Mirrors Android's
/// gated distance/pace row in `LiveWorkoutScreen`.
private struct DistancePaceRowIfPresent: View {
    @ObservedObject var recorder: GpsWorkoutRecorder
    @AppStorage(UnitPrefs.systemKey) private var unitSystemRaw = UnitSystem.metric.rawValue
    @AppStorage(UnitPrefs.distanceSystemKey) private var distanceSystemRaw = ""
    private var distanceUnitSystem: UnitSystem {
        UnitPrefs.resolveDistance(
            system: UnitSystem(rawValue: unitSystemRaw) ?? .metric,
            override: distanceSystemRaw)
    }

    var body: some View {
        // `isRecording` is essential, not just `pointCount`: the recorder is a single long-lived object
        // and `stop()` leaves `pointCount`/`distanceM` intact (only `start()` resets them, and it runs
        // solely for distance sports). Without the `isRecording` guard a non-GPS workout started after a
        // GPS one would show the previous session's stale distance. Together they mean "a GPS recording
        // is live AND has at least two accepted fixes" — the Android `gpsEnabled && track` twin.
        if recorder.isRecording, recorder.pointCount >= 2 {
            NoopCard(padding: NoopMetrics.cardInnerPadding) {
                HStack(spacing: 0) {
                    // Labels are reused from the detail view; uppercased for the caps stat grid.
                    stat(String(localized: "Distance").uppercased(),
                         UnitFormatter.distanceFromMeters(recorder.distanceM, system: distanceUnitSystem))
                    if recorder.distanceM > 0 {
                        statDivider
                        stat(String(localized: "Avg pace").uppercased(),
                             UnitFormatter.paceFromSecPerKm(recorder.paceSecPerKm, system: distanceUnitSystem))
                    }
                }
            }
            .padding(.bottom, NoopMetrics.gap)
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(spacing: NoopMetrics.space1) {
            Text(title)
                .font(StrandFont.overline).tracking(StrandFont.overlineTracking)
                .foregroundStyle(StrandPalette.textSecondary)
            Text(value)
                .font(StrandFont.number(34))
                .foregroundStyle(StrandPalette.textPrimary)
                .lineLimit(1).minimumScaleFactor(0.5)
        }
        .frame(maxWidth: .infinity)
    }

    private var statDivider: some View {
        Rectangle().fill(StrandPalette.hairline).frame(width: 1, height: 48)
    }
}
