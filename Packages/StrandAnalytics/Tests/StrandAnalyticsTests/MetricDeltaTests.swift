import XCTest
@testable import StrandAnalytics

final class MetricDeltaTests: XCTestCase {
    func testToneFollowsGoodDirectionNotSign() {
        XCTAssertEqual(MetricDelta.format(current: 110, previous: 100, goodDirection: .higher),
                       .init(text: "▲ 10%", tone: .positive))
        XCTAssertEqual(MetricDelta.format(current: 90, previous: 100, goodDirection: .higher),
                       .init(text: "▼ 10%", tone: .critical))
        XCTAssertEqual(MetricDelta.format(current: 54, previous: 60, goodDirection: .lower),
                       .init(text: "▼ 10%", tone: .positive))
        XCTAssertEqual(MetricDelta.format(current: 66, previous: 60, goodDirection: .lower),
                       .init(text: "▲ 10%", tone: .critical))
        // closer to a target: 16.5 -> 15.5 against 15 is an improvement though it fell.
        XCTAssertEqual(MetricDelta.format(current: 15.5, previous: 16.5, goodDirection: .closerTo(15))?.tone, .positive)
        XCTAssertEqual(MetricDelta.format(current: 14.8, previous: 15.5, goodDirection: .closerTo(15))?.tone, .positive)
        XCTAssertEqual(MetricDelta.format(current: 13, previous: 14.5, goodDirection: .closerTo(15))?.tone, .critical)
    }

    func testNetEnergyMoreDeficitIsGood() {
        let r = MetricDelta.format(current: -600, previous: -400, goodDirection: .lower)!
        XCTAssertEqual(r.tone, .positive)
        XCTAssertEqual(r.text, "▼ 50%")
    }

    func testNegligibleThreshold() {
        XCTAssertEqual(MetricDelta.format(current: 101, previous: 100, goodDirection: .higher)?.tone, .negligible)
        XCTAssertEqual(MetricDelta.format(current: 102, previous: 100, goodDirection: .higher)?.tone, .positive)
        XCTAssertEqual(MetricDelta.format(current: 100, previous: 100, goodDirection: .higher),
                       .init(text: "0%", tone: .negligible))
    }

    func testSignChangeAndZeroBaseFallBackToAbsolute() {
        XCTAssertEqual(MetricDelta.format(current: 120, previous: -200, goodDirection: .lower, unit: "kcal"),
                       .init(text: "▲ 320 kcal", tone: .critical))
        XCTAssertEqual(MetricDelta.format(current: -50, previous: 0, goodDirection: .lower, unit: "kcal"),
                       .init(text: "▼ 50 kcal", tone: .positive))
        // a base near zero (within nearZero) is meaningless as a percentage too
        XCTAssertEqual(MetricDelta.format(current: -300, previous: -20, goodDirection: .lower, nearZero: 50, unit: "kcal")?.text,
                       "▼ 280 kcal")
    }

    func testNonFiniteIsNil() {
        XCTAssertNil(MetricDelta.format(current: .nan, previous: 1, goodDirection: .higher))
    }
}
