import XCTest
@testable import StrandDesign

/// Pins the pure session/context series preparation behind `TrendChart`'s faded workout margins.
final class TrendChartContextTests: XCTestCase {

    private let bounds = Date(timeIntervalSince1970: 1_000)...Date(timeIntervalSince1970: 2_000)

    private func points(_ seconds: [Double], values: [Double]? = nil) -> [TrendPoint] {
        seconds.enumerated().map { i, s in
            TrendPoint(date: Date(timeIntervalSince1970: s),
                       value: values?[i] ?? Double(100 + i))
        }
    }

    private func seconds(_ points: [TrendPoint]) -> [Double] {
        points.map(\.date.timeIntervalSince1970)
    }

    func testRegionClassifiesBeforeInsideAfterAndNilBounds() {
        XCTAssertEqual(TrendChartContextSeries.region(of: Date(timeIntervalSince1970: 999), in: bounds),
                       .beforeWorkout)
        XCTAssertEqual(TrendChartContextSeries.region(of: Date(timeIntervalSince1970: 1_000), in: bounds),
                       .inWorkout)
        XCTAssertEqual(TrendChartContextSeries.region(of: Date(timeIntervalSince1970: 1_500), in: bounds),
                       .inWorkout)
        XCTAssertEqual(TrendChartContextSeries.region(of: Date(timeIntervalSince1970: 2_000), in: bounds),
                       .inWorkout)
        XCTAssertEqual(TrendChartContextSeries.region(of: Date(timeIntervalSince1970: 2_001), in: bounds),
                       .afterWorkout)
        XCTAssertEqual(TrendChartContextSeries.region(of: Date(timeIntervalSince1970: -50), in: nil),
                       .inWorkout)
    }

    func testContextInsideBoundsIsDropped() {
        let session = points([1_100, 1_500])
        let context = points([900, 1_200, 2_200])
        let built = TrendChartContextSeries.build(session: session, context: context, bounds: bounds,
                                                  contextMaxGap: 100, sessionMaxGap: 100)
        XCTAssertEqual(seconds(built.context), [900, 2_200])
        XCTAssertEqual(seconds(built.session), [1_100, 1_500])
    }

    func testBeforeContiguousSharesSessionBoundaryVertex() {
        let session = points([1_000, 1_100], values: [150, 160])
        let context = points([900, 950], values: [100, 110])
        let built = TrendChartContextSeries.build(session: session, context: context, bounds: bounds,
                                                  contextMaxGap: 60, sessionMaxGap: 60)
        XCTAssertEqual(seconds(built.context), [900, 950, 1_000])
        XCTAssertEqual(built.context.map(\.value), [100, 110, 150])
        XCTAssertEqual(Set(built.context.map(\.segment)).count, 1)
        XCTAssertEqual(seconds(built.session), [1_000, 1_100])
    }

    func testAfterContiguousPrependsSessionBoundaryVertex() {
        let session = points([1_900, 2_000], values: [140, 130])
        let context = points([2_050, 2_100], values: [110, 100])
        let built = TrendChartContextSeries.build(session: session, context: context, bounds: bounds,
                                                  contextMaxGap: 60, sessionMaxGap: 100)
        XCTAssertEqual(seconds(built.context), [2_000, 2_050, 2_100])
        XCTAssertEqual(built.context.map(\.value), [130, 110, 100])
        XCTAssertEqual(Set(built.context.map(\.segment)).count, 1)
    }

    func testCoincidentBoundaryReusesSessionVertex() {
        let session = points([990, 1_100], values: [150, 160])
        let context = points([900, 990], values: [100, 110])
        let built = TrendChartContextSeries.build(session: session, context: context, bounds: bounds,
                                                  contextMaxGap: 100, sessionMaxGap: 100)
        XCTAssertEqual(seconds(built.context), [900, 990])
        XCTAssertEqual(built.context.last?.value, 150)
    }

    func testBoundaryGapDoesNotShareAcrossAbsence() {
        let session = points([1_000, 1_100])
        // 1_300 would sit inside the 1_000...2_000 bounds (dropped), so the after sample is past the end.
        let context = points([900, 2_300])
        let built = TrendChartContextSeries.build(session: session, context: context, bounds: bounds,
                                                  contextMaxGap: 50, sessionMaxGap: 50)
        XCTAssertEqual(seconds(built.context), [900, 2_300])
        guard built.context.count == 2 else { return }
        XCTAssertNotEqual(built.context[0].segment, built.context[1].segment)
    }

    func testContextRunsSplitAcrossGaps() {
        let session = points([1_500, 1_600])
        let context = points([100, 150, 500, 2_200, 2_250])
        let built = TrendChartContextSeries.build(session: session, context: context, bounds: bounds,
                                                  contextMaxGap: 60, sessionMaxGap: 60)
        XCTAssertEqual(built.context.count, 5)
        guard built.context.count == 5 else { return }
        XCTAssertEqual(built.context[0].segment, built.context[1].segment)
        XCTAssertNotEqual(built.context[1].segment, built.context[2].segment)
        XCTAssertNotEqual(built.context[2].segment, built.context[3].segment)
        XCTAssertEqual(built.context[3].segment, built.context[4].segment)
    }

    func testBeforeAndAfterNeverShareASegment() {
        let session = points([1_000, 2_000])
        let context = points([950, 2_050])
        let built = TrendChartContextSeries.build(session: session, context: context, bounds: bounds,
                                                  contextMaxGap: 100, sessionMaxGap: 100)
        XCTAssertEqual(seconds(built.context), [950, 1_000, 2_000, 2_050])
        XCTAssertEqual(built.context[0].segment, built.context[1].segment)
        XCTAssertEqual(built.context[2].segment, built.context[3].segment)
        XCTAssertNotEqual(built.context[1].segment, built.context[2].segment)
    }

    func testSessionGapSplitsWhenSessionMaxGapProvided() {
        let session = points([1_000, 1_050, 1_300])
        let context = points([900])
        let built = TrendChartContextSeries.build(session: session, context: context, bounds: bounds,
                                                  contextMaxGap: 50, sessionMaxGap: 100)
        XCTAssertEqual(seconds(built.context), [900, 1_000])
        XCTAssertEqual(built.session.map(\.segment), ["session-0", "session-0", "session-1"])
    }

    func testEmptyContextLeavesSessionUntouched() {
        let session = points([1_500, 1_600])
        let built = TrendChartContextSeries.build(session: session, context: [], bounds: bounds,
                                                  contextMaxGap: 15, sessionMaxGap: 30)
        XCTAssertEqual(seconds(built.session), [1_500, 1_600])
        XCTAssertEqual(built.session.map(\.segment), ["default", "default"])
        XCTAssertTrue(built.context.isEmpty)
    }
}
