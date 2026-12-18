import XCTest
@testable import StrandDesign

final class TrendChartSelectionTests: XCTestCase {
    private func dates(_ seconds: [Double]) -> [Date] {
        seconds.map { Date(timeIntervalSince1970: $0) }
    }

    func testEmptySeriesReturnsNil() {
        XCTAssertNil(TrendChartSelection.nearestIndex(in: [], to: Date(timeIntervalSince1970: 0)))
    }

    func testFirstAndLastBoundariesClamp() {
        let series = dates([0, 10, 20])
        XCTAssertEqual(TrendChartSelection.nearestIndex(in: series, to: Date(timeIntervalSince1970: -100)), 0)
        XCTAssertEqual(TrendChartSelection.nearestIndex(in: series, to: Date(timeIntervalSince1970: 100)), 2)
    }

    func testExactHitReturnsThatIndex() {
        let series = dates([0, 10, 20])
        XCTAssertEqual(TrendChartSelection.nearestIndex(in: series, to: Date(timeIntervalSince1970: 0)), 0)
        XCTAssertEqual(TrendChartSelection.nearestIndex(in: series, to: Date(timeIntervalSince1970: 10)), 1)
        XCTAssertEqual(TrendChartSelection.nearestIndex(in: series, to: Date(timeIntervalSince1970: 20)), 2)
    }

    func testMidpointTieChoosesEarlierPoint() {
        let series = dates([0, 10, 20])
        XCTAssertEqual(TrendChartSelection.nearestIndex(in: series, to: Date(timeIntervalSince1970: 5)), 0)
        XCTAssertEqual(TrendChartSelection.nearestIndex(in: series, to: Date(timeIntervalSince1970: 15)), 1)
        XCTAssertEqual(TrendChartSelection.nearestIndex(in: series, to: Date(timeIntervalSince1970: 4.9)), 0)
        XCTAssertEqual(TrendChartSelection.nearestIndex(in: series, to: Date(timeIntervalSince1970: 5.1)), 1)
    }

    func testNearestIndexMatchesLinearLookupAcrossGaps() {
        let seconds = [0.0, 2, 10, 18, 100, 102]
        let series = dates(seconds)
        for tick in -4...212 {
            let date = Date(timeIntervalSince1970: Double(tick) / 2)
            let expected = series.min {
                abs($0.timeIntervalSince(date)) < abs($1.timeIntervalSince(date))
            }
            let index = TrendChartSelection.nearestIndex(in: series, to: date)
            XCTAssertEqual(index.map { series[$0] }, expected)
        }
    }
}
