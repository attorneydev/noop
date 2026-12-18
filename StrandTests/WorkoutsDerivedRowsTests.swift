import XCTest
import WhoopStore
@testable import Strand

/// Pins the pure filter/sort derivations behind the Workouts derived-rows memo against the exact
/// inline logic they replaced, plus the reused EffortDetailView window formatter across locales.
final class WorkoutsDerivedRowsTests: XCTestCase {

    private func row(_ startTs: Int, endTs: Int? = nil, sport: String = "Running",
                     source: String = "manual") -> WorkoutRow {
        WorkoutRow(startTs: startTs, endTs: endTs ?? (startTs + 600), sport: sport, source: source,
                   durationS: 600, energyKcal: 100, avgHr: 120, maxHr: 150, strain: 8,
                   distanceM: nil, zonesJSON: nil, notes: nil, steps: nil)
    }

    private func legacySessions(rows: [WorkoutRow], latestTs: Int?, range: WorkoutsView.Range,
                                filter: WorkoutFilter) -> [WorkoutRow] {
        let windowed: [WorkoutRow]
        if let days = range.days {
            guard let last = latestTs else { return [] }
            let cutoff = last - days * 86_400
            windowed = rows.filter { $0.startTs >= cutoff }
        } else {
            windowed = rows
        }
        return filter.apply(windowed)
    }

    private func legacyResolvedRange(rows: [WorkoutRow], latestTs: Int?, selected: WorkoutsView.Range,
                                     filter: WorkoutFilter) -> WorkoutsView.Range {
        guard !rows.isEmpty else { return selected }
        for r in selected.widening
        where !legacySessions(rows: rows, latestTs: latestTs, range: r, filter: filter).isEmpty {
            return r
        }
        return .all
    }

    func testSessionsMatchesLegacyWindowAndFilter() {
        let latest = 1_700_000_000
        let rows: [WorkoutRow] = [
            row(latest, sport: "Running", source: "manual"),
            row(latest - 2 * 86_400, sport: "Cycling", source: "whoop"),
            row(latest - 10 * 86_400, sport: "Running", source: "whoop"),
            row(latest - 40 * 86_400, sport: "Running", source: "manual"),
            row(latest - 100 * 86_400, sport: "Cycling", source: "manual"),
            row(latest - 400 * 86_400, sport: "Running", source: "apple_health"),
        ]
        let filters = [
            WorkoutFilter(),
            WorkoutFilter(sport: "Running"),
            WorkoutFilter(sourceClass: .manual),
            WorkoutFilter(search: "cyc"),
            WorkoutFilter(sport: "Running", sourceClass: .whoop, search: "run"),
        ]
        for range in WorkoutsView.Range.allCases {
            for filter in filters {
                XCTAssertEqual(
                    WorkoutsView.sessions(rows: rows, latestTs: latest, range: range, filter: filter),
                    legacySessions(rows: rows, latestTs: latest, range: range, filter: filter),
                    "range=\(range) filter=\(filter)")
            }
        }
        // No loaded rows: dated windows are empty; `.all` still applies the filter to the empty list.
        for range in WorkoutsView.Range.allCases {
            let got = WorkoutsView.sessions(rows: [], latestTs: nil, range: range, filter: WorkoutFilter())
            let expected = legacySessions(rows: [], latestTs: nil, range: range, filter: WorkoutFilter())
            XCTAssertEqual(got, expected, "range=\(range)")
        }
        XCTAssertEqual(
            WorkoutsView.sessions(rows: rows, latestTs: nil, range: .all,
                                  filter: WorkoutFilter(sourceClass: .manual)).map(\.startTs),
            legacySessions(rows: rows, latestTs: nil, range: .all,
                           filter: WorkoutFilter(sourceClass: .manual)).map(\.startTs))
    }

    func testResolvedRangeMatchesLegacyWideningLoop() {
        let latest = 1_700_000_000
        let rows: [WorkoutRow] = [
            row(latest, sport: "Running", source: "manual"),
            row(latest - 5 * 86_400, sport: "Cycling", source: "whoop"),
            row(latest - 20 * 86_400, sport: "Running", source: "whoop"),
            row(latest - 45 * 86_400, sport: "Running", source: "manual"),
            row(latest - 200 * 86_400, sport: "Cycling", source: "manual"),
        ]
        let filters = [
            WorkoutFilter(),
            WorkoutFilter(sport: "Running"),
            WorkoutFilter(sourceClass: .whoop),
            WorkoutFilter(search: "exercise-that-matches-nothing"),
        ]
        for selected in WorkoutsView.Range.allCases {
            for filter in filters {
                XCTAssertEqual(
                    WorkoutsView.resolvedRange(rows: rows, latestTs: latest,
                                               selected: selected, filter: filter),
                    legacyResolvedRange(rows: rows, latestTs: latest,
                                        selected: selected, filter: filter),
                    "selected=\(selected) filter=\(filter)")
            }
        }
        XCTAssertEqual(
            WorkoutsView.resolvedRange(rows: [], latestTs: nil, selected: .week, filter: WorkoutFilter()),
            legacyResolvedRange(rows: [], latestTs: nil, selected: .week, filter: WorkoutFilter()))
    }

    func testRecoveryTrendRowsMatchesLegacyFilterSort() {
        let latest = 1_700_000_000
        let unscoped: [WorkoutRow] = [
            row(latest - 5 * 86_400),
            row(latest - 100 * 86_400),
            row(latest - 90 * 86_400),
            row(latest - 10 * 86_400),
            row(latest),
            row(latest - 95 * 86_400),
        ]
        let got = WorkoutsView.recoveryTrendRows(from: unscoped, latestTs: latest)
        let cutoff = latest - 90 * 86_400
        let expected = unscoped.filter { $0.startTs >= cutoff }.sorted { $0.startTs < $1.startTs }
        XCTAssertEqual(got.map(\.startTs), expected.map(\.startTs))
        XCTAssertTrue(WorkoutsView.recoveryTrendRows(from: unscoped, latestTs: nil).isEmpty)
    }

    func testAvailableSportsMatchesLegacyFrequencyOrder() {
        let rows: [WorkoutRow] = [
            row(10, sport: "Running"), row(20, sport: "Cycling"), row(30, sport: "Running"),
            row(40, sport: "Cycling"), row(50, sport: "Yoga"), row(60, sport: "Cycling"),
        ]
        var counts: [String: Int] = [:]
        for r in rows { counts[WorkoutSource.displaySport(r.sport), default: 0] += 1 }
        let expected = counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
        XCTAssertEqual(WorkoutsView.availableSports(from: rows), expected)
    }

    func testEffortWindowTextMatchesLegacyFormatterInTwoLocales() {
        let startTs = 1_700_000_000
        let endTs = startTs + 3_600
        let r = row(startTs, endTs: endTs)
        let utc = TimeZone(secondsFromGMT: 0)!
        for localeID in ["en_US_POSIX", "fr_FR"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: localeID)
            formatter.timeZone = utc
            formatter.dateFormat = "HH:mm"

            let got = EffortDetailView.windowText(r, using: formatter)
            let legacy = DateFormatter()
            legacy.locale = Locale(identifier: localeID)
            legacy.timeZone = utc
            legacy.dateFormat = "HH:mm"
            let expected = "\(legacy.string(from: Date(timeIntervalSince1970: Double(startTs))))\u{2013}\(legacy.string(from: Date(timeIntervalSince1970: Double(endTs))))"
            XCTAssertEqual(got, expected, "locale=\(localeID)")
            XCTAssertEqual(got, "22:13\u{2013}23:13", "locale=\(localeID)")
        }
    }
}
