import Foundation

/// The steps one Today pull-to-refresh runs, in order, and the line shown while each is being awaited.
/// Pure so the sequencing (which steps run given what is connected / authorized) is testable without a strap.
enum TodayRefreshPlan {
    enum Step: Equatable { case strapRequest, appleHealth, recalculate, energy }

    /// The strap step runs only when the strap can serve a history offload; Health only when authorized.
    /// Recalculation and the view reload always run, so a pull with nothing connected still refreshes.
    static func steps(strapReady: Bool, healthAuthorized: Bool) -> [Step] {
        var out: [Step] = []
        if strapReady { out.append(.strapRequest) }
        if healthAuthorized { out.append(.appleHealth) }
        return out + [.recalculate, .energy]
    }

    static func message(for step: Step) -> String {
        switch step {
        case .strapRequest: return String(localized: "Asking strap to sync…")
        case .appleHealth: return String(localized: "Reading Apple Health…")
        case .recalculate: return String(localized: "Recalculating sleep and recovery…")
        case .energy: return String(localized: "Updating energy balance…")
        }
    }

    /// "Done · updated 12:41", plus any step that was skipped or failed, so the line never overstates.
    static func doneMessage(time: String, notes: [String]) -> String {
        let base = String(localized: "Done · updated \(time)")
        return notes.isEmpty ? base : base + " · " + notes.joined(separator: ", ")
    }

    static var strapSkippedNote: String { String(localized: "strap not connected") }
    static var healthFailedNote: String { String(localized: "Apple Health not synced") }
}
