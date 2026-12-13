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
        XCTAssertEqual(metrics, [.netEnergy] + KeyMetric.defaultOrder)
        XCTAssertTrue(TodayLayoutPrefs.decodeHidden(d.string(forKey: TodayLayoutPrefs.hiddenKey) ?? "").contains(.synthesis))
    }

    func testExistingEntriesArePreservedAndSecondRunDoesNothing() {
        let d = freshDefaults()
        d.set(KeyMetricPrefs.encode([.steps, .hrv]), forKey: KeyMetricPrefs.layoutKey)
        d.set(TodayLayoutPrefs.encodeHidden([.synthesis]), forKey: TodayLayoutPrefs.hiddenKey)
        NettoPrefsMigration.runOnce(d)
        XCTAssertEqual(KeyMetricPrefs.decodeEnabled(d.string(forKey: KeyMetricPrefs.layoutKey) ?? ""), [.netEnergy, .steps, .hrv])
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
        XCTAssertEqual(KeyMetricPrefs.decodeEnabled(d.string(forKey: KeyMetricPrefs.layoutKey) ?? ""), [.hrv, .netEnergy])
    }
}
