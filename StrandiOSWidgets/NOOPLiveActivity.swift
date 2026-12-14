import WidgetKit
import SwiftUI
import ActivityKit
import StrandDesign

/// Live Activity for an active live-HR session — shown on the Lock Screen and in the Dynamic Island.
///
/// The banner is a grid of equal-width slots (`LiveBannerGrid`) the app chose and formatted (`ContentState.slots`).
/// No labels and no units: an icon or a ring says what a number is, so every column lines up.
struct NOOPLiveActivity: Widget {
    typealias Slot = NOOPActivityAttributes.ContentState.Slot

    /// The heart rate to draw: none once iOS has marked the banner stale. Each push is fresh for `staleAfter`
    /// (`LiveHRBannerPushPolicy`, 30 s in a workout, 120 s otherwise) and NOOP re-pushes a steady number well inside
    /// that, so a stale banner means the readings stopped — the strap off the wrist, or out of reach — even while NOOP
    /// itself is asleep and cannot say so: iOS redraws the banner at the stale date on its own.
    static func shownBpm(_ context: ActivityViewContext<NOOPActivityAttributes>) -> Int? {
        context.isStale ? nil : context.state.bpm
    }

    /// The slots to draw: the app's, or — for a banner an older build started — the legacy fields in one row.
    /// A stale banner blanks the heart-rate slot.
    static func slots(_ context: ActivityViewContext<NOOPActivityAttributes>) -> [Slot] {
        let state = context.state
        var slots = state.slots ?? legacySlots(state)
        if context.isStale, let i = slots.firstIndex(where: { $0.id == "bpm" }) { slots[i].value = "–" }
        return slots
    }

    static func legacySlots(_ s: NOOPActivityAttributes.ContentState) -> [Slot] {
        var out = [Slot(id: "bpm", symbol: "heart.fill", value: s.bpm.map(String.init) ?? "–", tint: "critical",
                        ring: nil, label: "Heart rate")]
        if let r = s.recovery {
            out.append(Slot(id: "charge", symbol: nil, value: "\(r)", tint: "charge", ring: Double(r) / 100, label: "Charge"))
        }
        if let e = s.effortText ?? s.effort.map(String.init) {
            out.append(Slot(id: "effort", symbol: nil, value: e, tint: "effort", ring: s.effort.map { Double($0) / 100 },
                            label: "Effort"))
        }
        if let n = s.netEnergy {
            out.append(Slot(id: "netEnergy", symbol: "plusminus.circle.fill", value: n,
                            tint: s.netEnergySurplus == true ? "critical" : "positive", ring: nil, label: "Net energy"))
        }
        return out
    }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NOOPActivityAttributes.self) { context in
            LiveBannerGrid(slots: Self.slots(context), rows: context.state.rows ?? 1)
                .activityBackgroundTint(StrandPalette.surfaceBase)
                .activitySystemActionForegroundColor(StrandPalette.textPrimary)
        } dynamicIsland: { context in
            let bpm = Self.shownBpm(context)
            return DynamicIsland {
                // The same grid as the Lock Screen; leading / trailing / centre stay empty, since anything beside the
                // camera would repeat a number already on the grid and cannot share its columns.
                DynamicIslandExpandedRegion(.bottom) {
                    LiveBannerGrid(slots: Self.slots(context), rows: context.state.rows ?? 1)
                }
            } compactLeading: {
                Image(systemName: "heart.fill").font(.system(size: 14))
                    .foregroundStyle(StrandPalette.statusCritical)
            } compactTrailing: {
                // The hidden "000" fixes the width for three digits, so the island does not resize between 99 and 100.
                Text("000").hidden().overlay(alignment: .trailing) { Text(bpm.map(String.init) ?? "–") }
                    .font(StrandFont.number(15))
            } minimal: {
                if let bpm {
                    Text("\(bpm)").font(StrandFont.number(13)).foregroundStyle(StrandPalette.statusCritical)
                } else {
                    Image(systemName: "heart.fill").foregroundStyle(StrandPalette.statusCritical)
                }
            }
        }
    }
}
