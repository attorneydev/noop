import XCTest
@testable import Strand

final class NettoPrefsMigrationTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        UserDefaults(suiteName: "netto-prefs-\(UUID().uuidString)")!
    }

    func testFreshInstallGetsWhoopScaleNetEnergyAndHiddenSynthesis() {
        let d = freshDefaults()
        NettoPrefsMigration.runOnce(d)
        XCTAssertEqual(d.string(forKey: UnitPrefs.effortScaleKey), EffortScale.whoop.rawValue)
        let metrics = KeyMetricPrefs.decodeEnabled(d.string(forKey: KeyMetricPrefs.layoutKey) ?? "")
        XCTAssertEqual(metrics, [.netEnergy, .netEnergyWeek, .netEnergyMonth] + KeyMetric.defaultOrder)
        XCTAssertTrue(TodayLayoutPrefs.decodeHidden(d.string(forKey: TodayLayoutPrefs.hiddenKey) ?? "").contains(.synthesis))
    }

    func testExistingEntriesArePreservedAndSecondRunDoesNothing() {
        let d = freshDefaults()
        d.set(KeyMetricPrefs.encode([.steps, .hrv]), forKey: KeyMetricPrefs.layoutKey)
        d.set(TodayLayoutPrefs.encodeHidden([.synthesis]), forKey: TodayLayoutPrefs.hiddenKey)
        NettoPrefsMigration.runOnce(d)
        XCTAssertEqual(KeyMetricPrefs.decodeEnabled(d.string(forKey: KeyMetricPrefs.layoutKey) ?? ""), [.netEnergy, .netEnergyWeek, .netEnergyMonth, .steps, .hrv, .vo2max])
        XCTAssertEqual(TodayLayoutPrefs.decodeHidden(d.string(forKey: TodayLayoutPrefs.hiddenKey) ?? ""), [.synthesis])
        // The user removes the tile afterwards; a second run must not put it back or duplicate it.
        d.set(KeyMetricPrefs.encode([.steps]), forKey: KeyMetricPrefs.layoutKey)
        NettoPrefsMigration.runOnce(d)
        XCTAssertEqual(KeyMetricPrefs.decodeEnabled(d.string(forKey: KeyMetricPrefs.layoutKey) ?? ""), [.steps])
    }

    func testUnflaggedRunDoesNotDuplicateNetEnergy() {
        let d = freshDefaults()
        d.set(KeyMetricPrefs.encode([.hrv, .netEnergy]), forKey: KeyMetricPrefs.layoutKey)
        NettoPrefsMigration.runOnce(d)
        XCTAssertEqual(KeyMetricPrefs.decodeEnabled(d.string(forKey: KeyMetricPrefs.layoutKey) ?? ""), [.hrv, .netEnergy, .netEnergyWeek, .netEnergyMonth, .vo2max])
    }

    func testV2InsertsWeekAndMonthOnceAfterNetEnergyForV1Users() {
        let d = freshDefaults()
        d.set(true, forKey: NettoPrefsMigration.flagKey)
        d.set(KeyMetricPrefs.encode([.hrv, .netEnergy, .steps, .netEnergyMonth]), forKey: KeyMetricPrefs.layoutKey)
        NettoPrefsMigration.runOnce(d)
        XCTAssertEqual(KeyMetricPrefs.decodeEnabled(d.string(forKey: KeyMetricPrefs.layoutKey) ?? ""),
                       [.hrv, .netEnergy, .netEnergyWeek, .steps, .netEnergyMonth, .vo2max])
        d.set(KeyMetricPrefs.encode([.hrv]), forKey: KeyMetricPrefs.layoutKey)
        NettoPrefsMigration.runOnce(d)
        XCTAssertEqual(KeyMetricPrefs.decodeEnabled(d.string(forKey: KeyMetricPrefs.layoutKey) ?? ""), [.hrv])
    }

    func testV3AppendsVo2maxOnceToASavedLayoutAndNeverReAddsIt() {
        let d = freshDefaults()
        d.set(true, forKey: NettoPrefsMigration.flagKey)
        d.set(true, forKey: NettoPrefsMigration.flagKeyV2)
        d.set(KeyMetricPrefs.encode([.hrv, .steps]), forKey: KeyMetricPrefs.layoutKey)
        NettoPrefsMigration.runOnce(d)
        XCTAssertEqual(KeyMetricPrefs.decodeEnabled(d.string(forKey: KeyMetricPrefs.layoutKey) ?? ""), [.hrv, .steps, .vo2max])
        d.set(KeyMetricPrefs.encode([.hrv]), forKey: KeyMetricPrefs.layoutKey)
        NettoPrefsMigration.runOnce(d)
        XCTAssertEqual(KeyMetricPrefs.decodeEnabled(d.string(forKey: KeyMetricPrefs.layoutKey) ?? ""), [.hrv])
    }
}
