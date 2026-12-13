import SwiftUI
import Combine

/// The smoothed live heart rate, published on its own so a ~1 Hz tick re-renders only the views that show it
/// (via `LiveBPMScope`), not every screen that merely observes `AppModel`.
@MainActor
final class LiveBPM: ObservableObject {
    @Published var value: Int?
}

/// Re-runs `content` whenever the smoothed bpm changes; the enclosing view's own body is not invalidated.
struct LiveBPMScope<Content: View>: View {
    @ObservedObject var bpm: LiveBPM
    let content: () -> Content

    init(bpm: LiveBPM, @ViewBuilder content: @escaping () -> Content) {
        self.bpm = bpm
        self.content = content
    }

    var body: some View { content() }
}
