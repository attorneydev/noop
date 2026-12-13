import XCTest
@testable import Strand

final class NettoConsistencyScoreTests: XCTestCase {
    func testIdenticalNightsScoreHundred() {
        XCTAssertEqual(SleepModel.consistencyScore(bed: [1380, 1380, 1380], wake: [1860, 1860, 1860]), 100, accuracy: 1e-9)
    }

    /// Bed SD 60, wake SD 0: the mean SD is 30 min, so 100 x (1 - 30/120) = 75.
    func testAveragesBedAndWakeSpread() {
        XCTAssertEqual(SleepModel.consistencyScore(bed: [1320, 1440], wake: [1860, 1860]), 75, accuracy: 1e-9)
    }
}
