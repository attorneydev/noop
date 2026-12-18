import XCTest
import StrandDesign
import WhoopStore
@testable import Strand

/// Pins the workout-detail HR chart's session/context split: context only widens the y-range and
/// demonstrates the margins, while session-only readouts keep their own trace.
final class WorkoutDetailHRContextTests: XCTestCase {

    private func point(_ ts: Int, _ value: Double) -> TrendPoint {
        TrendPoint(date: Date(timeIntervalSince1970: TimeInterval(ts)), value: value)
    }

    func testSessionTraceMeanIgnoresContextPoints() {
        let session = [point(1_000, 120), point(1_060, 140)]
        let context = [point(900, 200), point(1_100, 60)]
        let mean = WorkoutDetailView.hrTraceMean(session: session, context: context)
        XCTAssertEqual(mean ?? -1, 130, accuracy: 0.0001)
        XCTAssertNil(WorkoutDetailView.hrTraceMean(session: [], context: context))
    }

    func testChartYRangeCoversSessionAndContext() {
        let session = [point(1_000, 120), point(1_060, 160)]
        let context = [point(900, 80), point(1_100, 200)]
        let range = WorkoutDetailView.hrChartYRange(session: session, context: context)
        XCTAssertEqual(range.lowerBound, 72, accuracy: 0.0001)
        XCTAssertEqual(range.upperBound, 208, accuracy: 0.0001)
    }

    func testChartYRangeFloorsAtZero() {
        let range = WorkoutDetailView.hrChartYRange(session: [point(1_000, 60)],
                                                    context: [point(900, 5)])
        XCTAssertEqual(range.lowerBound, 0, accuracy: 0.0001)
        XCTAssertEqual(range.upperBound, 68, accuracy: 0.0001)
    }

    func testContextBucketDatesClampIntoQueryBounds() {
        let before = [
            HRBucket(ts: 390, bpm: 100, minBpm: 100, maxBpm: 100),
            HRBucket(ts: 405, bpm: 105, minBpm: 105, maxBpm: 105),
        ]
        let beforePoints = WorkoutDetailView.hrContextPoints(before: before, startTs: 1_000)
        XCTAssertEqual(beforePoints.map { Int($0.date.timeIntervalSince1970) }, [400, 405])

        let after = [
            HRBucket(ts: 2_000, bpm: 90, minBpm: 90, maxBpm: 90),
            HRBucket(ts: 2_010, bpm: 92, minBpm: 92, maxBpm: 92),
        ]
        let afterPoints = WorkoutDetailView.hrContextPoints(after: after, endTs: 2_000)
        XCTAssertEqual(afterPoints.map { Int($0.date.timeIntervalSince1970) }, [2_001, 2_010])
    }

    func testContextGapMatchesSessionBucketWidth() {
        XCTAssertEqual(WorkoutDetailView.hrContextMaxGap(startTs: 0, endTs: 1_800), 15)
        XCTAssertEqual(WorkoutDetailView.hrContextMaxGap(startTs: 0, endTs: 3_600), 30)
        XCTAssertEqual(WorkoutDetailView.hrContextMaxGap(startTs: 0, endTs: 36_000), 300)
    }
}
