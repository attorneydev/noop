import SwiftUI
import StrandDesign

/// #459: "Start Workout" used to live ONLY on the Live screen, so a user reaching Workouts (via the
/// Quick-action FAB or the tab) had no way to begin one from the obvious place. This button starts a live
/// session and presents the in-exercise view directly.
///
/// PERF (chart-invalidation): this is the ONE place `WorkoutsView` needs live `AppModel` state
/// (`activeWorkout`) — everything else it needs (`hrMax`, `analyzeRecent()`) lives on sub-objects that
/// don't publish at live-tick frequency. `AppModel` publishes `bpm` at ~1 Hz (AppModel.swift:202), and
/// `@EnvironmentObject` subscribes to the WHOLE object's `objectWillChange`, so if `WorkoutsView` itself
/// held `model: AppModel`, every tick would re-evaluate its entire ~1900-line body (chart + grids +
/// sorting) even though only this button's label and its two sheets read `model`. Isolating it here
/// (mirroring `HealthView`'s live-observing-leaf pattern, HealthView.swift:17-22, 44-46) means a tick
/// re-renders only this small leaf. Owns its own sheet-presentation state so nothing about it needs to
/// live on the parent either.
struct WorkoutStartControl: View {
    let hidesWhileActive: Bool
    @EnvironmentObject var model: AppModel
    @State private var showLiveWorkout = false
    @State private var showStartSport = false
    @State private var pendingSport: String?

    init(hidesWhileActive: Bool = false) {
        self.hidesWhileActive = hidesWhileActive
    }

    var body: some View {
        content
            // #459: the in-exercise view, presented when Start Workout is tapped here (same screen LiveView
            // shows). activeWorkout is global on AppModel, so ending it from either surface stays in sync.
            .sheet(isPresented: $showLiveWorkout) {
                LiveWorkoutView(onClose: { showLiveWorkout = false })
                    // Inject the shared live snapshot so the in-exercise sensor readout (speed/cadence/power)
                    // resolves here too, matching how LiveView presents the same screen.
                    .environmentObject(model.live)
            }
            // #519: name the sport before a live session starts, then open the in-exercise view after the
            // picker has finished dismissing so the two presentations cannot race.
            .workoutSelectionCover(isPresented: $showStartSport, onDismiss: startPendingWorkout) {
                StartWorkoutSheet { name in pendingSport = name }
            }
    }

    @ViewBuilder private var content: some View {
        if !(hidesWhileActive && model.activeWorkout != nil) {
            NoopButton(model.activeWorkout == nil ? "Start workout" : "View active workout",
                       systemImage: model.activeWorkout == nil ? "figure.run" : "timer",
                       kind: .lightAccent,
                       fullWidth: true) {
                // No active session → pick a named sport first (#519), then begin it and open the
                // in-exercise view. Already active → jump straight back into the live view.
                if model.activeWorkout == nil { showStartSport = true }
                else { showLiveWorkout = true }
            }
            .accessibilityLabel(model.activeWorkout == nil ? "Start a workout" : "View the active workout")
        }
    }

    private func startPendingWorkout() {
        guard let name = pendingSport else { return }
        pendingSport = nil
        guard model.activeWorkout == nil else {
            showLiveWorkout = true
            return
        }
        model.startWorkout(sport: name)
        showLiveWorkout = true
    }
}
