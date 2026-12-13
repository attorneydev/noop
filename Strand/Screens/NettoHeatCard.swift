import SwiftUI
import StrandDesign
import StrandAnalytics

// MARK: - Sauna / heat confirmation (Netto fork)
//
// One card listing every unconfirmed heat span of today and yesterday. Yes moves a span's activity to
// "Heat removed" on the Energy screen; No is final. Answers go through `Repository.answerHeat`, which bumps
// `nettoHeatSeq` so `energyDays` (the one funnel for the Energy screen and the Today tile) re-reads.

/// The card body, shared by Today and the Energy screen.
struct NettoHeatCard: View {
    let spans: [NettoSpan]
    @EnvironmentObject var repo: Repository

    /// Rounds with a short cool-down between them are one visit: one question, one confirmed span.
    private var visits: [NettoSpan] { NettoHeatVisits.group(spans) }

    var body: some View {
        if !spans.isEmpty {
            NoopCard(tint: StrandPalette.accent) {
                VStack(alignment: .leading, spacing: NoopMetrics.space3) {
                    HStack(spacing: NoopMetrics.space2) {
                        Image(systemName: "flame")
                            .font(.system(size: 18))
                            .foregroundStyle(StrandPalette.accent)
                            .accessibilityHidden(true)
                        Text("Were you in a sauna, steam room or hot bath?")
                            .font(StrandFont.headline)
                            .foregroundStyle(StrandPalette.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(visits, id: \.start) { span in
                        row(span)
                    }
                }
            }
            .accessibilityElement(children: .contain)
        }
    }

    private func row(_ span: NettoSpan) -> some View {
        VStack(alignment: .leading, spacing: NoopMetrics.space2) {
            Text(Self.rangeText(span))
                .font(StrandFont.subhead)
                .foregroundStyle(StrandPalette.textPrimary)
            Text("If yes, \(Int(span.kcal.rounded())) kcal of activity will be counted as heat instead.")
                .font(StrandFont.footnote)
                .foregroundStyle(StrandPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: NoopMetrics.space3) {
                Button { repo.answerHeat(span, wasHeat: true) } label: { Label("Yes", systemImage: "checkmark") }
                    .buttonStyle(.borderedProminent)
                    .tint(StrandPalette.accent)
                Button("No") { repo.answerHeat(span, wasHeat: false) }
                    .buttonStyle(.bordered)
                Spacer()
            }
        }
    }

    /// "17:15–17:35", prefixed with the weekday when the span is not today.
    private static func rangeText(_ s: NettoSpan) -> String {
        let f = AppClock.hourMinuteFormatter()
        let start = Date(timeIntervalSince1970: TimeInterval(s.start))
        let range = "\(f.string(from: start))–\(f.string(from: Date(timeIntervalSince1970: TimeInterval(s.end))))"
        return Calendar.current.isDateInToday(start) ? range
            : "\(start.formatted(.dateTime.weekday(.abbreviated))) \(range)"
    }
}

/// Today-screen wrapper for the viewed day: its open heat questions, so a missed sauna can be answered by
/// navigating back to that day, and one line naming strap-history gaps. Both come from `nettoDays` (the same
/// read the Energy screen uses), re-read after any answer or sync. `dayKeys` is one key, or yesterday + today.
struct NettoHeatTodayCard: View {
    let profile: UserProfile
    let dayKeys: [String]
    @EnvironmentObject var repo: Repository
    @State private var spans: [NettoSpan] = []
    @State private var gaps: [NettoSpan] = []
    @State private var launched = false

    var body: some View {
        VStack(alignment: .leading, spacing: NoopMetrics.space2) {
            NettoHeatCard(spans: spans)
            if !gaps.isEmpty {
                Text("No strap data \(Self.gapText(gaps)) — was the strap off?")
                    .font(StrandFont.footnote)
                    .foregroundStyle(StrandPalette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: "\(repo.refreshSeq)-\(repo.nettoHeatSeq)-\(dayKeys.joined(separator: ","))") {
            // Launch frame budget: the first read waits ~1.2 s; later ones (an answer, a sync) run at once.
            if !launched { try? await Task.sleep(nanoseconds: 1_200_000_000); launched = true }
            guard let from = dayKeys.min(), let to = dayKeys.max() else { return }
            let days = await repo.nettoDays(from: from, to: to, profile: profile)
            spans = days.keys.sorted().flatMap { days[$0]?.heatCandidates ?? [] }
            // Gaps only for the viewed (last) day; yesterday's belong to yesterday's own view.
            gaps = days[to]?.gaps ?? []
        }
    }

    /// "11:06–12:10, 14:00–14:20 +1": at most two ranges, then the count of the rest.
    private static func gapText(_ gaps: [NettoSpan]) -> String {
        let f = Date.FormatStyle().hour().minute()
        let shown = gaps.prefix(2).map {
            "\(Date(timeIntervalSince1970: Double($0.start)).formatted(f))–\(Date(timeIntervalSince1970: Double($0.end)).formatted(f))"
        }.joined(separator: ", ")
        return gaps.count > 2 ? "\(shown) +\(gaps.count - 2)" : shown
    }
}
