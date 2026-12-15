import XCTest
@testable import Strand
import StrandAnalytics
import WhoopStore

/// #1391: VO₂max is offered even WITHOUT a waist. `fitnessAgeRows` persists `vo2max_est` = the Nes 2011
/// waist-based estimate when a waist is set, else falls back to the Uth 2004 HR-ratio estimate
/// (15.3·HRmax/RHR, HRmax = Tanaka(age)) — so a user past the age+RHR fitness-age gate gets a VO₂max
/// instead of a blank. Twin of the Android Vo2maxFallbackTest.
///
/// `@MainActor`: `IntelligenceEngine.fitnessAgeRows` is main-actor-isolated, so the whole fixture
/// runs on the main actor to call it from a synchronous test context.
@MainActor
final class Vo2maxFallbackTests: XCTestCase {

    /// ≥ minCoverageDays (4) RHR nights + strain so the fitness-age gate can compute.
    private func gate(_ rhr: Int) -> [DailyMetric] {
        (0..<7).map { i in
            DailyMetric(day: String(format: "2026-08-%02d", 9 + i), totalSleepMin: nil, efficiency: nil,
                        deepMin: nil, remMin: nil, lightMin: nil, disturbances: nil, restingHr: rhr,
                        avgHrv: nil, recovery: nil, strain: 50, exerciseCount: nil)
        }
    }

    private func vo2maxEst(waistCm: Double) -> Double? {
        IntelligenceEngine.fitnessAgeRows(
            gateDays: gate(60), age: 40, sex: "male", waistCm: waistCm, heightCm: 175, weightKg: 80,
            computedId: "my-whoop-noop", satKey: "2026-08-15"
        ).first { $0.key == "vo2max_est" }?.value
    }

    func testNoWaistFallsBackToUthHrRatioEstimate() {
        let vo2 = vo2maxEst(waistCm: 0)   // no waist → Nes value is nil
        XCTAssertNotNil(vo2, "without a waist, VO₂max must still be offered via the Uth fallback")
        // Uth: 15.3 × Tanaka(40)=180 / RHR 60 = 45.9
        XCTAssertEqual(vo2!, 15.3 * StrainScorer.tanakaHRmax(age: 40) / 60.0, accuracy: 1e-6)
    }

    func testWaistSetUsesTheNesWaistBasedEstimate() {
        let uth = vo2maxEst(waistCm: 0)!
        let nes = vo2maxEst(waistCm: 90)!
        let paIndex = FitnessAgeEngine.physicalActivityIndexFromStrain(activeDaysPerWeek: 7, meanActiveStrain: 50)
        // With a waist the persisted value is the Nes waist-based estimate…
        XCTAssertEqual(nes, FitnessAgeEngine.estimateVO2max(age: 40, sex: "male", waistCm: 90,
                                                            restingHR: 60, paIndex: paIndex), accuracy: 1e-6)
        // …and it differs from the Uth HR-ratio fallback.
        XCTAssertGreaterThan(abs(nes - uth), 0.01)
    }

    func testNewlyComputedPointRecordsTheEstimatorUsedAtComputeTime() {
        let uthRows = IntelligenceEngine.fitnessAgeRows(
            gateDays: gate(60), age: 40, sex: "male", waistCm: 0, heightCm: 175, weightKg: 80,
            computedId: "my-whoop-noop", satKey: "2026-08-15")
        let nesRows = IntelligenceEngine.fitnessAgeRows(
            gateDays: gate(60), age: 40, sex: "male", waistCm: 90, heightCm: 175, weightKg: 80,
            computedId: "my-whoop-noop", satKey: "2026-08-22")

        let uth = IntelligenceEngine.vo2MaxProvenance(points: uthRows, waistCm: 0).first
        let nes = IntelligenceEngine.vo2MaxProvenance(points: nesRows, waistCm: 90).first
        XCTAssertEqual(uth?.sourceId, Vo2MaxEstimator.uth.rawValue)
        XCTAssertEqual(uth?.day, "2026-08-15")
        XCTAssertEqual(uth?.key, "vo2max_est")
        XCTAssertEqual(nes?.sourceId, Vo2MaxEstimator.nes.rawValue)
        XCTAssertNil(Vo2MaxEstimator(rawValue: "my-whoop"))
    }

    private func rowsAndMethod(waist: Double, _ v: IntelligenceEngine.Vo2Inputs) -> (rows: [MetricPoint], method: Vo2MaxEstimator?) {
        IntelligenceEngine.fitnessAgeRowsAndMethod(
            gateDays: gate(60), age: 40, sex: "male", waistCm: waist, heightCm: 175, weightKg: 80,
            computedId: "my-whoop-noop", satKey: "2026-08-15", vo2: v)
    }

    /// Netto: the Uth branch reads the sleep-mean RHR and the HRmax override, not the 5-min-floor median.
    func testUthUsesSleepMeanRhrAndHrmaxOverride() {
        let r = rowsAndMethod(waist: 0, .init(rhr: 66, hrmax: 190))
        XCTAssertEqual(r.method, .uth)
        XCTAssertEqual(r.rows.first { $0.key == "vo2max_est" }?.value ?? 0, 15.3 * 190 / 66, accuracy: 1e-9)
    }

    func testFreshAppleSampleWinsAndStaleOneDoesNot() {
        let fresh = rowsAndMethod(waist: 90, .init(appleValue: 48.2, appleAgeDays: 30))
        XCTAssertEqual(fresh.method, .apple)
        XCTAssertEqual(fresh.rows.first { $0.key == "vo2max_est" }?.value, 48.2)
        XCTAssertEqual(IntelligenceEngine.vo2MaxProvenance(points: fresh.rows, waistCm: 90, method: fresh.method).first?.sourceId, "apple")
        XCTAssertEqual(rowsAndMethod(waist: 90, .init(appleValue: 48.2, appleAgeDays: 91)).method, .nes)
    }

    // MARK: - One-definition VO₂max RHR median

    func testVo2RHRMedianPrefersSleepMeanWithoutFloorLeakage() {
        let sleepMean = ["d1": 55.0, "d2": 60.0, "d3": 65.0, "d4": 70.0]
        // All floor nights are plausible and would pull the median down if the two definitions mixed.
        let floor = ["d1": 35.0, "d2": 36.0, "d3": 37.0, "d4": 38.0]
        XCTAssertEqual(IntelligenceEngine.vo2RHRMedian(sleepMeanByDay: sleepMean, floorByDay: floor), 62.5)
    }

    func testVo2RHRMedianFallsBackToFloorUnderFourSleepMeanNights() {
        let sleepMean = ["d1": 55.0, "d2": 60.0, "d3": 65.0]
        let floor = ["d1": 50.0, "d2": 54.0, "d3": 58.0, "d4": 62.0]
        XCTAssertEqual(IntelligenceEngine.vo2RHRMedian(sleepMeanByDay: sleepMean, floorByDay: floor), 56.0)
    }

    func testVo2RHRMedianDropsImplausibleValuesBeforeCounting() {
        // Only two plausible sleep-mean nights; the out-of-range nights must not make it look like 4.
        let sleepMean = ["d1": 55.0, "d2": 60.0, "d3": 34.0, "d4": 101.0]
        let floor = ["d1": 50.0, "d2": 54.0, "d3": 58.0, "d4": 62.0, "d5": 180.0]
        XCTAssertEqual(IntelligenceEngine.vo2RHRMedian(sleepMeanByDay: sleepMean, floorByDay: floor), 56.0)

        // Implausible values are excluded from the median itself, not just the count.
        let floorWithOutlier = ["d1": 35.0, "d2": 54.0, "d3": 58.0, "d4": 62.0, "d5": 250.0]
        XCTAssertEqual(IntelligenceEngine.vo2RHRMedian(sleepMeanByDay: [:], floorByDay: floorWithOutlier), 56.0)

        // Neither definition reaches 4 plausible nights -> nil, never a mixed median.
        XCTAssertNil(IntelligenceEngine.vo2RHRMedian(sleepMeanByDay: sleepMean,
                                                       floorByDay: ["d1": 34.0, "d2": 50.0, "d3": 101.0]))
    }

    func testVO2HRmaxOverrideRangeFallsBackToTanaka() {
        XCTAssertNil(IntelligenceEngine.validVO2HRmaxOverride(nil))
        XCTAssertNil(IntelligenceEngine.validVO2HRmaxOverride(119.0))
        XCTAssertEqual(IntelligenceEngine.validVO2HRmaxOverride(120.0), 120.0)
        XCTAssertEqual(IntelligenceEngine.validVO2HRmaxOverride(230.0), 230.0)
        XCTAssertNil(IntelligenceEngine.validVO2HRmaxOverride(231.0))

        let invalidOverride = rowsAndMethod(waist: 0, .init(rhr: 66, hrmax: 250))
        let expected = 15.3 * StrainScorer.estimateHRmax([], age: 40).0 / 66
        XCTAssertEqual(invalidOverride.method, .uth)
        XCTAssertEqual(invalidOverride.rows.first { $0.key == "vo2max_est" }?.value ?? 0, expected, accuracy: 1e-9)
    }

    func testNesAndUthReceiveTheSameRHRInput() {
        let uth = rowsAndMethod(waist: 0, .init(rhr: 66, hrmax: 190))
        let nes = rowsAndMethod(waist: 90, .init(rhr: 66, hrmax: 190))
        let paIndex = FitnessAgeEngine.physicalActivityIndexFromStrain(activeDaysPerWeek: 7, meanActiveStrain: 50)
        let expectedNes = FitnessAgeEngine.estimateVO2max(
            age: 40, sex: "male", waistCm: 90, restingHR: 66, paIndex: paIndex)
        XCTAssertEqual(uth.method, .uth)
        XCTAssertEqual(nes.method, .nes)
        XCTAssertEqual(nes.rows.first { $0.key == "vo2max_est" }?.value ?? 0, expectedNes, accuracy: 1e-9)
    }
}
