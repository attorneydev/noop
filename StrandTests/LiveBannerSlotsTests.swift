import XCTest
@testable import Strand

/// The Live HR banner's slot catalog: which metrics a layout holds, and how each value is written.
final class LiveBannerSlotsTests: XCTestCase {

    private typealias M = LiveBannerMetric

    // MARK: Prefs

    func testUnsetGivesEachVariantsDefault() {
        XCTAssertEqual(LiveBannerPrefs.decode(nil, rows: 1), [.bpm, .effort, .netEnergy, .steps])
        XCTAssertEqual(LiveBannerPrefs.decode("", rows: 2),
                       [.rest, .charge, .effort, .bpm, .steps, .netEnergy, .hrv, .calories])
    }

    func testUnknownIdsAndDuplicatesAreDropped() {
        XCTAssertEqual(LiveBannerPrefs.decode("steps, bogus,steps,hrv", rows: 1), [.steps, .hrv])
    }

    func testAnAllUnknownStringFallsBackToTheDefault() {
        XCTAssertEqual(LiveBannerPrefs.decode("x,y,,z", rows: 1), LiveBannerPrefs.defaults[1])
    }

    func testTruncatesToTheVariantLimit() {
        let all = LiveBannerPrefs.encode(M.allCases)
        XCTAssertEqual(LiveBannerPrefs.decode(all, rows: 1).count, 5)
        XCTAssertEqual(LiveBannerPrefs.decode(all, rows: 2).count, 8)
        XCTAssertEqual(LiveBannerPrefs.decode(all, rows: 1), Array(M.allCases.prefix(5)))
    }

    func testEncodeDecodeRoundTripsInOrder() {
        let list: [M] = [.hrv, .bpm, .rest]
        XCTAssertEqual(LiveBannerPrefs.decode(LiveBannerPrefs.encode(list), rows: 2), list)
    }

    func testRowsAndSlotsComeFromTheirOwnKeys() {
        let d = UserDefaults(suiteName: "LiveBannerSlotsTests")!
        d.removePersistentDomain(forName: "LiveBannerSlotsTests")
        XCTAssertEqual(LiveBannerPrefs.slots(d).rows, 1)
        d.set(2, forKey: LiveBannerPrefs.rowsKey)
        d.set("calories,bpm", forKey: LiveBannerPrefs.slotsKey(rows: 2))
        let s = LiveBannerPrefs.slots(d)
        XCTAssertEqual(s.rows, 2)
        XCTAssertEqual(s.metrics, [.calories, .bpm])
        d.set(7, forKey: LiveBannerPrefs.rowsKey)   // anything but 2 is one row
        XCTAssertEqual(LiveBannerPrefs.rows(d), 1)
    }

    // MARK: Formatters

    func testStepsText() {
        XCTAssertEqual(LiveBannerSlots.stepsText(999), TodayValues.stepsText(999))
        XCTAssertEqual(LiveBannerSlots.stepsText(8_412), TodayValues.stepsText(8_412))
        // Decimal separator follows the app locale ("12,4k" on a Dutch Mac), so normalise it.
        XCTAssertEqual(LiveBannerSlots.stepsText(12_430).replacingOccurrences(of: ",", with: "."), "12.4k")
        XCTAssertEqual(LiveBannerSlots.stepsText(nil), "–")
    }

    func testNetEnergyTextAndTint() {
        XCTAssertEqual(TodayValues.netEnergyText(-944), "-944")
        XCTAssertEqual(TodayValues.netEnergyText(120), "+120")
        XCTAssertEqual(TodayValues.netEnergyText(0.4), "0")
        XCTAssertEqual(LiveBannerSlots.tint(netKcal: -944), .positive)
        XCTAssertEqual(LiveBannerSlots.tint(netKcal: 120), .critical)
        XCTAssertEqual(LiveBannerSlots.tint(netKcal: 4), .critical)
        XCTAssertEqual(LiveBannerSlots.tint(netKcal: 0.4), .primary)
        XCTAssertEqual(LiveBannerSlots.tint(netKcal: nil), .primary)
    }

    func testRingFractionIsClamped() {
        XCTAssertEqual(LiveBannerSlots.fraction(-5), 0)
        XCTAssertEqual(LiveBannerSlots.fraction(140), 1)
        XCTAssertEqual(LiveBannerSlots.fraction(63), 0.63)
        XCTAssertNil(LiveBannerSlots.fraction(nil))
    }

    func testEffortReadsOnBothScales() {
        var v = LiveBannerValues(effort: 60)
        XCTAssertEqual(slot(.effort, v).value, "60.0")
        v.effortScale = .whoop
        XCTAssertEqual(slot(.effort, v).value, "12.6")
        XCTAssertEqual(slot(.effort, v).ring, 0.6)
    }

    func testMissingValuesAreADashAndKeepTheirPlace() {
        let slots = LiveBannerSlots.build(values: LiveBannerValues(), metrics: M.allCases)
        XCTAssertEqual(slots.count, M.allCases.count)
        XCTAssertTrue(slots.allSatisfy { $0.value == "–" })
    }

    func testPeriodNetsCarryTheirSignAndUnit() {
        var v = LiveBannerValues()
        v.netWeekText = "−0.12"
        v.netMonthText = "+0.05"
        XCTAssertEqual(slot(.netEnergyWeek, v).tint, .positive)
        XCTAssertEqual(slot(.netEnergyMonth, v).tint, .critical)
        XCTAssertTrue(slot(.netEnergyWeek, v).label.hasSuffix("−0.12 kg"))
    }

    func testBuildFollowsTheMetricOrderWithStableIds() {
        let slots = LiveBannerSlots.build(values: LiveBannerValues(bpm: 61, steps: 8_412), metrics: [.steps, .bpm, .rest])
        XCTAssertEqual(slots.map(\.id), ["steps", "bpm", "rest"])
        XCTAssertEqual(slots[1].value, "61")
        XCTAssertEqual(slots[1].symbol, "heart.fill")
        XCTAssertNil(slots[2].symbol)
    }

    private func slot(_ m: M, _ v: LiveBannerValues) -> LiveBannerSlot { LiveBannerSlots.build(values: v, metrics: [m])[0] }

    // MARK: TodayValues precedence

    func testCaloriesTakeTheNettoBurnFirst() {
        XCTAssertEqual(TodayValues.calories(netBurned: 2_300, imported: 900, onDevice: 800), 2_300)
        XCTAssertEqual(TodayValues.calories(netBurned: nil, imported: 900, onDevice: 800), 900)
        XCTAssertEqual(TodayValues.calories(netBurned: nil, imported: nil, onDevice: 800), 800)
    }
}
