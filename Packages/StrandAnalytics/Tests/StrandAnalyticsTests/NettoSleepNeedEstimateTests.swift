import XCTest
@testable import StrandAnalytics

final class NettoSleepNeedEstimateTests: XCTestCase {
    func testWhoopAnchorPointAndNapCredit() {
        let b = NettoSleepNeedEstimate.tonight(baselineMin: 480, strain21: 15, debtMin: 0, napMin: 20)
        XCTAssertEqual(b.strainAddMin, 37, accuracy: 1e-9)
        XCTAssertEqual(b.totalMin, 497, accuracy: 1e-9)
    }

    func testStrainAddIsCappedAndDebtIsTakenWhole() {
        let b = NettoSleepNeedEstimate.tonight(baselineMin: 480, strain21: 21, debtMin: 400, napMin: 0)
        XCTAssertEqual(b.strainAddMin, 60, accuracy: 1e-9)
        XCTAssertEqual(b.debtAddMin, 400, accuracy: 1e-9)
        XCTAssertEqual(NettoSleepNeedEstimate.tonight(baselineMin: 480, strain21: 0, debtMin: 45, napMin: 0).debtAddMin,
                       45, accuracy: 1e-9)
        XCTAssertEqual(NettoSleepNeedEstimate.tonight(baselineMin: 480, strain21: 0, debtMin: -5, napMin: 0).debtAddMin,
                       0, accuracy: 1e-9)
    }
}
