import XCTest
@testable import StrandAnalytics

final class NettoBurnTests: XCTestCase {
    private let day0 = 1_800_000_000 - (1_800_000_000 % 86_400)   // a midnight-like anchor, 300 s aligned
    private let bmr = 2880.0                                      // 10 kcal per 5-minute window

    private func w(_ slot: Int, hr: Double?, still: Double? = nil, skin: Double? = nil) -> NettoWindow {
        NettoWindow(start: day0 + slot * 300, meanHR: hr, stillShare: still, skinMax: skin)
    }

    private func full(_ windows: [NettoWindow], span: Int = 86_400, offset: Double = 0,
                      confirmed: [NettoSpan] = []) -> NettoDay? {
        NettoBurn.day(dayStart: day0, spanSeconds: span, windows: windows, bmrPerDay: bmr,
                      offsetPerDay: offset, confirmedHeat: confirmed)
    }

    func testCurveIsZeroBelowThresholdAndMatchesFormulaAt120() {
        XCTAssertEqual(NettoBurn.activeKcal(meanHR: 90.6), 0, accuracy: 1e-9)
        XCTAssertEqual(NettoBurn.activeKcal(meanHR: 60), 0)
        XCTAssertEqual(NettoBurn.activeKcal(meanHR: nil), 0)
        XCTAssertEqual(NettoBurn.activeKcal(meanHR: 120), 5 * (0.193 * 120 - 17.5), accuracy: 1e-9)
        XCTAssertEqual(NettoBurn.activeKcal(meanHR: 120), 28.3, accuracy: 1e-9)
    }

    func testStillGateZeroesActiveAtEightyPercent() {
        let d = full([w(0, hr: 120, still: 0.79), w(1, hr: 120, still: 0.80), w(2, hr: 120, still: nil)])!
        XCTAssertEqual(d.active, 2 * 28.3, accuracy: 1e-9)   // slots 0 and 2 count, slot 1 is gated
    }

    func testHeatCandidateKeptAsActiveUntilConfirmed() {
        let ws = [w(10, hr: 120, still: 0.6, skin: 36.5), w(11, hr: 120, still: 0.6, skin: 36.5),
                  w(12, hr: 120, still: 0.2, skin: 33)]
        let open = full(ws)!
        XCTAssertEqual(open.active, 3 * 28.3, accuracy: 1e-9)
        XCTAssertEqual(open.heatRemoved, 0)
        XCTAssertEqual(open.heatCandidates, [NettoSpan(start: day0 + 3000, end: day0 + 3600, kcal: 2 * 28.3)])

        let confirmed = full(ws, confirmed: [NettoSpan(start: day0 + 3000, end: day0 + 3600)])!
        XCTAssertEqual(confirmed.active, 28.3, accuracy: 1e-9)
        XCTAssertEqual(confirmed.heatRemoved, 2 * 28.3, accuracy: 1e-9)
        XCTAssertTrue(confirmed.heatCandidates.isEmpty)
        XCTAssertEqual(confirmed.total, confirmed.resting + 28.3, accuracy: 1e-9)
    }

    func testNonContiguousHeatCandidatesAreSeparateSpans() {
        let d = full([w(10, hr: 120, still: 0.6, skin: 37), w(12, hr: 120, still: 0.6, skin: 37)])!
        XCTAssertEqual(d.heatCandidates.count, 2)
    }

    func testRestingCoversEveryWindowIncludingUnrecorded() {
        let d = full([w(0, hr: 70)])!
        XCTAssertEqual(d.resting, bmr, accuracy: 1e-9)   // whole day, not just the recorded window
        XCTAssertEqual(d.active, 0)
        XCTAssertEqual(d.total, bmr, accuracy: 1e-9)
    }

    func testTodayUsesElapsedSpan() {
        let d = full([w(0, hr: 70)], span: 6 * 3600)!
        XCTAssertEqual(d.resting, bmr / 4, accuracy: 1e-9)
        XCTAssertEqual(d.coverageHours, 5.0 / 60, accuracy: 1e-9)
    }

    func testWindowsOutsideSpanAreIgnoredAndNoHRGivesNil() {
        XCTAssertNil(full([w(0, hr: nil, still: 0.1)]))
        XCTAssertNil(full([w(100, hr: 120)], span: 6 * 3600))   // slot 100 is past hour 6
    }

    func testGapsAreRunsOfFiveMinutesOrMore() {
        // Threshold lowered from 10 to 5 minutes (a single missing slot now counts).
        // HR in slots 0,1, then missing 2..3 (gap), HR 4, missing 5 (5 min, now also a gap), HR 6.
        let d = full([w(0, hr: 70), w(1, hr: 70), w(4, hr: 70), w(6, hr: 70)], span: 7 * 300)!
        XCTAssertEqual(d.gaps, [NettoSpan(start: day0 + 600, end: day0 + 1200),
                                NettoSpan(start: day0 + 1500, end: day0 + 1800)])
        let tail = full([w(0, hr: 70)], span: 3 * 300)!   // trailing 10 min
        XCTAssertEqual(tail.gaps, [NettoSpan(start: day0 + 300, end: day0 + 900)])
    }

    func testTodayIgnoresTheUnsyncedTailButKeepsClosedGaps() {
        // 00:13 with the span floored to 1 h: slots after the newest data are the future, not "strap off".
        let ws = [w(0, hr: 70), w(1, hr: 70), w(2, hr: 70)]
        let today = NettoBurn.day(dayStart: day0, spanSeconds: 3600, windows: ws, bmrPerDay: bmr,
                                  offsetPerDay: 0, confirmedHeat: [], openEnded: true)!
        XCTAssertEqual(today.gaps, [])
        let closed = NettoBurn.day(dayStart: day0, spanSeconds: 3600, windows: [w(0, hr: 70), w(4, hr: 70)],
                                   bmrPerDay: bmr, offsetPerDay: 0, confirmedHeat: [], openEnded: true)!
        XCTAssertEqual(closed.gaps, [NettoSpan(start: day0 + 300, end: day0 + 1200)])
    }

    func testOffsetScalesWithSpan() {
        let past = full([w(0, hr: 70)], offset: -240)!
        XCTAssertEqual(past.offset, -240, accuracy: 1e-9)
        XCTAssertEqual(past.total, bmr - 240, accuracy: 1e-9)
        let today = full([w(0, hr: 70)], span: 6 * 3600, offset: -240)!
        XCTAssertEqual(today.offset, -60, accuracy: 1e-9)
    }
}
