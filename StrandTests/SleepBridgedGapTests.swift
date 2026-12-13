import XCTest
import WhoopStore
@testable import Strand

/// A bridged main night counts the gap between fragments as awake, so the stage card's total is
/// wake - onset and its efficiency matches the engine's (asleep / (wake - onset)).
final class SleepBridgedGapTests: XCTestCase {
    private let midnight = 1_749_513_600

    private func frag(start: Int, durationMin: Int, stages: String) -> CachedSleepSession {
        CachedSleepSession(startTs: start, endTs: start + durationMin * 60,
                           efficiency: nil, restingHr: nil, avgHrv: nil, stagesJSON: stages)
    }

    func testTwentyMinuteGapIsCountedAwake() throws {
        let a = frag(start: midnight - 3600, durationMin: 120,
                     stages: #"{"awake":10,"light":70,"deep":25,"rem":15}"#)
        let b = frag(start: a.endTs + 20 * 60, durationMin: 210,
                     stages: #"{"awake":15,"light":120,"deep":40,"rem":35}"#)
        let night = try XCTUnwrap(SleepModel.mergeDay([a, b], habitualMidsleepSec: nil, motionByStart: [:]))
        let spanMin = Double(b.endTs - a.startTs) / 60
        XCTAssertEqual(night.stages.total, spanMin, accuracy: 1e-6)
        XCTAssertEqual(night.stages.awake, 10 + 15 + 20, accuracy: 1e-6)
        XCTAssertEqual(night.session.efficiency ?? -1, night.stages.asleep / spanMin, accuracy: 1e-9)
    }
}
