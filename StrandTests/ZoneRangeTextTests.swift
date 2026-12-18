import XCTest
import StrandAnalytics
@testable import Strand

/// Inclusive integer zone labels must not overlap at their shared edges (bands are `[lower, upper)`),
/// and the top zone is open-ended.
@MainActor
final class ZoneRangeTextTests: XCTestCase {
    func testInclusiveRangesFromCustomBounds() {
        let set = HRZones.zones(maxHR: 200, customLowerBounds: [106, 121, 147, 161, 174])
        XCTAssertEqual(ZoneRangeText.zoneRangeText(set, zone: 1), "106\u{2013}120 bpm")
        XCTAssertEqual(ZoneRangeText.zoneRangeText(set, zone: 2), "121\u{2013}146 bpm")
        XCTAssertEqual(ZoneRangeText.zoneRangeText(set, zone: 3), "147\u{2013}160 bpm")
        XCTAssertEqual(ZoneRangeText.zoneRangeText(set, zone: 4), "161\u{2013}173 bpm")
        XCTAssertEqual(ZoneRangeText.zoneRangeText(set, zone: 5), "174+ bpm")
    }

    func testFractionalConventionalBoundsRoundOutwardAndAlignWithZoneNumber() {
        let set = HRZones.zones(maxHR: 190)
        XCTAssertEqual(ZoneRangeText.zoneRangeText(set, zone: 1), "95\u{2013}113 bpm")
        XCTAssertEqual(ZoneRangeText.zoneRangeText(set, zone: 2), "114\u{2013}132 bpm")
        XCTAssertEqual(ZoneRangeText.zoneRangeText(set, zone: 3), "133\u{2013}151 bpm")
        XCTAssertEqual(ZoneRangeText.zoneRangeText(set, zone: 4), "152\u{2013}170 bpm")
        XCTAssertEqual(ZoneRangeText.zoneRangeText(set, zone: 5), "171+ bpm")
        var previousUpper: Int?
        for z in 1...4 {
            let text = ZoneRangeText.zoneRangeText(set, zone: z)
            let parts = text.replacingOccurrences(of: " bpm", with: "").components(separatedBy: "\u{2013}")
            let lower = Int(parts[0])!, upper = Int(parts[1])!
            XCTAssertEqual(set.zoneNumber(forBPM: Double(lower)), z)
            XCTAssertEqual(set.zoneNumber(forBPM: Double(upper)), z)
            if let previousUpper { XCTAssertEqual(lower, previousUpper + 1) }
            previousUpper = upper
        }
    }
}
