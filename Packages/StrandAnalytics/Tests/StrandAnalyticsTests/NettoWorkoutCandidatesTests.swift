import XCTest
@testable import StrandAnalytics

/// Netto fork: floor, heat masking, gap splitting and ranking in front of the unchanged `AutoWorkoutDetector`.
final class NettoWorkoutCandidatesTests: XCTestCase {
    /// A multiple of 300 so heat windows line up with the series.
    private let t0 = 1_000_000_200

    /// 1 Hz series from consecutive `(minutes, bpm)` blocks, starting at `t0` plus `at` seconds.
    private func series(_ blocks: [(min: Int, bpm: Int)], at: Int = 0) -> [(ts: Int, bpm: Int)] {
        var out: [(ts: Int, bpm: Int)] = []
        var t = t0 + at
        for b in blocks { for _ in 0..<(b.min * 60) { out.append((t, b.bpm)); t += 1 } }
        return out
    }

    private func heat(fromMin: Int, minutes: Int) -> [NettoWindow] {
        (0..<(minutes / 5)).map {
            NettoWindow(start: t0 + (fromMin + $0 * 5) * 60, meanHR: 120, stillShare: 0.6, skinMax: 37.0)
        }
    }

    private func detect(_ hr: [(ts: Int, bpm: Int)], rest: Int = 44, max: Int = 188,
                        windows: [NettoWindow] = []) -> [DetectedWorkout] {
        NettoWorkoutCandidates.detect(hr: hr, restingBpm: rest, hrMax: max, windows: windows)
    }

    func testFloor() {
        XCTAssertEqual(NettoWorkoutCandidates.floorBpm(restingBpm: 44, hrMax: 188), 102)
        XCTAssertEqual(NettoWorkoutCandidates.floorBpm(restingBpm: 60, hrMax: 190), 112)
        XCTAssertEqual(NettoWorkoutCandidates.floorBpm(restingBpm: 80, hrMax: 150), 110, "rest + 30 guard")
        XCTAssertEqual(NettoWorkoutCandidates.floorBpm(restingBpm: 44, hrMax: nil), 74)
    }

    func testBelowFloorTwoHoursFindsNothing() {
        XCTAssertTrue(detect(series([(120, 95)])).isEmpty)
    }

    func testOnlyBlocksAtOrAboveFloorSurvive() {
        let rest = (min: 20, bpm: 80)
        let hr = series([(20, 100), rest, (20, 104), rest, (20, 110), rest, (20, 150)])
        let starts = detect(hr).map(\.startSec).sorted()
        XCTAssertEqual(starts, [t0 + 40 * 60, t0 + 80 * 60, t0 + 120 * 60])
        XCTAssertEqual(detect(hr, rest: 60, max: 190).map(\.startSec), [t0 + 120 * 60], "floor 112 keeps only the 150 block")
    }

    func testWindowEndsAtHeatStartAndHeatAloneIsNothing() {
        let hr = series([(30, 130), (15, 120)])
        let out = detect(hr, windows: heat(fromMin: 30, minutes: 15))
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out.first?.startSec, t0)
        XCTAssertEqual(out.first?.endSec, t0 + 30 * 60 - 1)
        XCTAssertTrue(detect(series([(15, 120)]), windows: heat(fromMin: 0, minutes: 15)).isEmpty)
    }

    func testSavedSpanOverlappingStartKeepsTheRemainder() {
        // 60 min at 130; the first 30 are a saved workout. The detector alone would drop the whole span.
        let hr = series([(60, 130)])
        let saved = [SavedWorkoutSpan(startSec: t0 - 600, endSec: t0 + 30 * 60)]
        let out = NettoWorkoutCandidates.detect(hr: hr, restingBpm: 44, hrMax: 188, windows: [], savedSpans: saved)
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out.first?.startSec, t0 + 30 * 60)
        XCTAssertGreaterThanOrEqual(out.first?.durationMin ?? 0, 29)
    }

    func testBriefSavedIntervalInsideBoutLeavesNoOverlappingCandidate() {
        let hr = series([(30, 130)])
        let saved = [SavedWorkoutSpan(startSec: t0 + 10 * 60, endSec: t0 + 11 * 60)]
        let out = NettoWorkoutCandidates.detect(hr: hr, restingBpm: 44, hrMax: 188, windows: [], savedSpans: saved)
        XCTAssertFalse(out.contains { $0.startSec < saved[0].endSec && saved[0].startSec < $0.endSec })
        XCTAssertEqual(out.map(\.startSec), [t0 + 11 * 60])
    }

    func testSavedWorkoutIsNotBridgedAcrossByNearbyBouts() {
        // 20 min bout, 2 min rest, 1 min saved workout, 20 min bout. The 3 min gap would merge the
        // two kept spans without the saved boundary splitting the run.
        let hr = series([(20, 130), (2, 80), (1, 130), (20, 130)])
        let saved = [SavedWorkoutSpan(startSec: t0 + 22 * 60, endSec: t0 + 23 * 60)]
        let out = NettoWorkoutCandidates.detect(hr: hr, restingBpm: 44, hrMax: 188, windows: [], savedSpans: saved)
        XCTAssertEqual(out.map(\.startSec).sorted(), [t0, t0 + 23 * 60])
        XCTAssertFalse(out.contains { $0.startSec < saved[0].endSec && saved[0].startSec < $0.endSec })
        XCTAssertEqual(out.first(where: { $0.startSec == t0 })?.endSec, t0 + 20 * 60 - 1)
    }

    func testLongTailAfterSavedWorkoutStillSuggested() {
        let hr = series([(20, 130), (20, 130)])
        let saved = [SavedWorkoutSpan(startSec: t0, endSec: t0 + 20 * 60)]
        let out = NettoWorkoutCandidates.detect(hr: hr, restingBpm: 44, hrMax: 188, windows: [], savedSpans: saved)
        XCTAssertEqual(out.map(\.startSec), [t0 + 20 * 60])
        XCTAssertGreaterThanOrEqual(out.first?.durationMin ?? 0, 19)
    }

    func testAdjacentUnrelatedSessionUnchanged() {
        let hr = series([(20, 130), (30, 80), (20, 130)])
        let saved = [SavedWorkoutSpan(startSec: t0, endSec: t0 + 20 * 60)]
        let out = NettoWorkoutCandidates.detect(hr: hr, restingBpm: 44, hrMax: 188, windows: [], savedSpans: saved)
        let all = detect(hr)
        XCTAssertEqual(out, all.filter { $0.startSec == t0 + 50 * 60 })
    }

    func testNoSavedSpansMatchesDefaultOutput() {
        let hr = series([(20, 130), (5, 80), (20, 130)])
        let withEmpty = NettoWorkoutCandidates.detect(hr: hr, restingBpm: 44, hrMax: 188, windows: [],
                                                      extraMasked: [], savedSpans: [])
        let without = detect(hr)
        XCTAssertEqual(withEmpty, without)
        XCTAssertEqual(without.map(\.startSec).sorted(), [t0, t0 + 25 * 60])
    }

    func testHeatVisitAndRecoveryAfterItYieldNoCandidate() {
        // Two rounds (min 0-15, 30-45) with a 15 min cool-down between, then 20 min of HR 130 after the visit.
        let hr = series([(65, 130)])
        let ws = heat(fromMin: 0, minutes: 15) + heat(fromMin: 30, minutes: 15)
        XCTAssertTrue(detect(hr, windows: ws).isEmpty, "cool-down between rounds and 25 min after are masked")
        // The same series 30 min after the visit ends is a real session again.
        let late = detect(series([(45, 130), (60, 130)]), windows: ws)
        XCTAssertEqual(late.count, 1)
        XCTAssertGreaterThan(late.first?.startSec ?? 0, t0 + 69 * 60)
        // A confirmed (extraMasked) visit is treated the same.
        XCTAssertTrue(NettoWorkoutCandidates.detect(hr: series([(65, 130)]), restingBpm: 44, hrMax: 188, windows: [],
                      extraMasked: [NettoSpan(start: t0, end: t0 + 45 * 60)]).isEmpty)
    }

    func testShortDipDoesNotSplit() {
        var s = series([(10, 130)])
        s += (0..<80).map { (ts: t0 + 600 + $0, bpm: 80) }
        s += (0..<600).map { (ts: t0 + 680 + $0, bpm: 130) }
        XCTAssertEqual(detect(s).count, 1)
    }

    func testDataHoleIsNotBridged() {
        let hr = series([(10, 130)]) + series([(10, 130)], at: 80 * 60)
        XCTAssertTrue(detect(hr).isEmpty)
    }

    func testRankingPrefersLongSolidSessionOverShortLightOne() {
        let big = DetectedWorkout(startSec: 0, endSec: 6420, avgBpm: 132, peakBpm: 170, durationMin: 107)
        let small = DetectedWorkout(startSec: 9000, endSec: 9960, avgBpm: 104, peakBpm: 110, durationMin: 16)
        XCTAssertEqual(NettoWorkoutCandidates.rank([small, big], floorBpm: 102), [big, small])
    }

    func testActiveKcalWeightsOverlapAndSkipsStillWindows() {
        let moving = NettoWindow(start: t0, meanHR: 120, stillShare: 0.1, skinMax: nil)
        let still = NettoWindow(start: t0 + 300, meanHR: 120, stillShare: 0.9, skinMax: nil)
        let full = NettoBurn.activeKcal(meanHR: 120)
        XCTAssertEqual(NettoWorkoutCandidates.activeKcal(windows: [moving, still], start: t0, end: t0 + 600), full, accuracy: 1e-9)
        XCTAssertEqual(NettoWorkoutCandidates.activeKcal(windows: [moving], start: t0 + 150, end: t0 + 900), full / 2, accuracy: 1e-9)
    }

    func testEnergySplitPartsSumAndAdjacentWorkoutsAddUp() {
        let a = NettoWindow(start: t0, meanHR: 130, stillShare: 0.1, skinMax: nil)
        let b = NettoWindow(start: t0 + 300, meanHR: 120, stillShare: 0.9, skinMax: nil)   // still
        let c = NettoWindow(start: t0 + 600, meanHR: 140, stillShare: 0.1, skinMax: 36.5)  // heat
        let ws = [a, b, c]
        let heat = [NettoSpan(start: t0 + 600, end: t0 + 900)]
        let s = NettoWorkoutCandidates.energySplit(windows: ws, start: t0 + 120, end: t0 + 780, bmrPerDay: 1_728,
                                                   confirmedHeat: heat)
        let unsplit = NettoWorkoutCandidates.activeKcal(windows: ws, start: t0 + 120, end: t0 + 780)
        XCTAssertEqual(s.resting + s.active, s.total, accuracy: 1e-9)
        XCTAssertEqual(s.active + s.heat, unsplit, accuracy: 1e-9)
        XCTAssertEqual(s.resting, 1_728 * 660 / 86_400, accuracy: 1e-9)
        XCTAssertGreaterThan(s.heat, 0)
        XCTAssertEqual(s.creditedSec + s.stillSec + s.lowHrSec + s.noHrSec, 660)
        XCTAssertEqual(s.stillSec, 300)
        XCTAssertEqual(s.creditedSec, 180 + 180)
        let first = NettoWorkoutCandidates.activeKcal(windows: ws, start: t0 + 120, end: t0 + 400, confirmedHeat: heat)
        let second = NettoWorkoutCandidates.activeKcal(windows: ws, start: t0 + 400, end: t0 + 780, confirmedHeat: heat)
        XCTAssertEqual(first + second, s.active, accuracy: 1e-9)
    }

    func testLiveEnergyStates() {
        let empty = NettoWorkoutCandidates.energySplit(windows: [], start: t0, end: t0 + 600,
                                                       bmrPerDay: 1_728)
        XCTAssertEqual(NettoWorkoutCandidates.liveEnergyState(empty, isHeatSport: false), .waiting)
        XCTAssertEqual(NettoWorkoutCandidates.liveEnergyState(empty, isHeatSport: true), .heat)

        let moving = NettoWindow(start: t0, meanHR: 130, stillShare: 0.1, skinMax: nil)
        let hr = NettoWorkoutCandidates.energySplit(windows: [moving], start: t0, end: t0 + 600,
                                                    bmrPerDay: 1_728)
        XCTAssertEqual(NettoWorkoutCandidates.liveEnergyState(hr, isHeatSport: false),
                       .counting(active: Int(hr.active.rounded()), total: Int(hr.total.rounded())))
        XCTAssertGreaterThan(hr.active, 0)

        let low = NettoWorkoutCandidates.energySplit(
            windows: [NettoWindow(start: t0, meanHR: 80, stillShare: 0.1, skinMax: nil)],
            start: t0, end: t0 + 600, bmrPerDay: 1_728)
        XCTAssertEqual(NettoWorkoutCandidates.liveEnergyState(low, isHeatSport: false),
                       .counting(active: 0, total: Int(low.total.rounded())))
        XCTAssertGreaterThan(low.total, 0)

        let stored = NettoWorkoutCandidates.activeKcal(windows: [moving], start: t0, end: t0 + 600)
        XCTAssertEqual(NettoWorkoutCandidates.liveEnergyState(hr, isHeatSport: false),
                       .counting(active: Int(stored.rounded()), total: Int(hr.total.rounded())))
    }
}

final class NettoHeatVisitsTests: XCTestCase {
    func testRoundsWithinTwentyMinutesBecomeOneVisit() {
        let a = NettoSpan(start: 0, end: 900, kcal: 10)
        let b = NettoSpan(start: 900 + 1200, end: 3300, kcal: 5)      // gap exactly 20 min: merged
        let c = NettoSpan(start: 3300 + 1201, end: 5000, kcal: 2)     // gap 20 min + 1 s: separate
        let v = NettoHeatVisits.group([c, b, a])
        XCTAssertEqual(v, [NettoSpan(start: 0, end: 3300, kcal: 15), c])
        XCTAssertTrue(NettoHeatVisits.group([]).isEmpty)
    }
}
