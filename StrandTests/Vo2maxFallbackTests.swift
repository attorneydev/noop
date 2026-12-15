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

    // MARK: - One-definition VO₂max RHR median

    func testVo2RhrSleepMeanWinsWithoutFloorLeakingIn() {
        let sleepMean: [String: Double] = [
            "2026-08-01": 60, "2026-08-02": 62, "2026-08-03": 64, "2026-08-04": 66,
        ]
        let floor: [String: Double] = [
            "2026-08-01": 50, "2026-08-02": 51, "2026-08-03": 52, "2026-08-04": 53,
            "2026-08-05": 54, "2026-08-06": 55, "2026-08-07": 56,
        ]
        XCTAssertEqual(
            IntelligenceEngine.vo2RhrMedian(sleepMeanByDay: sleepMean, floorByDay: floor) ?? -1,
            63.0, accuracy: 1e-9)
    }

    func testVo2RhrFallsBackToFloorUnderFourSleepMeanNights() {
        let sleepMean: [String: Double] = ["2026-08-01": 70, "2026-08-02": 72, "2026-08-03": 74]
        let floor: [String: Double] = [
            "2026-08-01": 55, "2026-08-02": 57, "2026-08-03": 59, "2026-08-04": 61,
        ]
        XCTAssertEqual(
            IntelligenceEngine.vo2RhrMedian(sleepMeanByDay: sleepMean, floorByDay: floor) ?? -1,
            58.0, accuracy: 1e-9)
    }

    func testVo2RhrDropsImplausibleValuesBeforeCounting() {
        // Three plausible sleep-mean nights plus two implausible readings is still under four, so the
        // floor is tried; three plausible floor nights plus one implausible reading leaves nil.
        let sleepMean: [String: Double] = ["a": 70, "b": 72, "c": 74, "d": 20, "e": 140]
        let shortFloor: [String: Double] = ["a": 55, "b": 57, "c": 59, "d": 10]
        XCTAssertNil(IntelligenceEngine.vo2RhrMedian(sleepMeanByDay: sleepMean, floorByDay: shortFloor))

        // Four plausible floor nights survive the implausible ones and set the median alone.
        let floor: [String: Double] = ["a": 55, "b": 57, "c": 59, "d": 61, "e": 20, "f": 150]
        XCTAssertEqual(
            IntelligenceEngine.vo2RhrMedian(sleepMeanByDay: sleepMean, floorByDay: floor) ?? -1,
            58.0, accuracy: 1e-9)
    }

    // MARK: - Shared RHR input + HRmax override bounds

    func testNesUsesTheSameRhrInputAsUth() {
        let r = rowsAndMethod(waist: 90, .init(rhr: 66, hrmax: 190))
        XCTAssertEqual(r.method, .nes)
        let paIndex = FitnessAgeEngine.physicalActivityIndexFromStrain(activeDaysPerWeek: 7, meanActiveStrain: 50)
        let expected = FitnessAgeEngine.estimateVO2max(
            age: 40, sex: "male", waistCm: 90, restingHR: 66, paIndex: paIndex)
        let fallback = FitnessAgeEngine.estimateVO2max(
            age: 40, sex: "male", waistCm: 90, restingHR: 60, paIndex: paIndex)
        XCTAssertEqual(r.rows.first { $0.key == "vo2max_est" }?.value ?? 0, expected, accuracy: 1e-9)
        XCTAssertNotEqual(expected, fallback)
    }

    func testOutOfRangeHrmaxOverrideIsIgnoredAndFallsBackToTanaka() {
        XCTAssertNil(IntelligenceEngine.validVo2HRmax(300.0))
        XCTAssertNil(IntelligenceEngine.validVo2HRmax(119.9))
        XCTAssertEqual(IntelligenceEngine.validVo2HRmax(120.0), 120.0)
        XCTAssertEqual(IntelligenceEngine.validVo2HRmax(230.0), 230.0)

        let tanaka = 15.3 * StrainScorer.tanakaHRmax(age: 40) / 60
        for hrmax in [80.0, 300.0] {
            let r = rowsAndMethod(waist: 0, .init(rhr: 60, hrmax: hrmax))
            XCTAssertEqual(r.method, .uth)
            XCTAssertEqual(r.rows.first { $0.key == "vo2max_est" }?.value ?? 0, tanaka, accuracy: 1e-9)
        }
        let high = rowsAndMethod(waist: 0, .init(rhr: 60, hrmax: 230))
        XCTAssertEqual(high.rows.first { $0.key == "vo2max_est" }?.value ?? 0,
                       15.3 * 230 / 60, accuracy: 1e-9)
        let low = rowsAndMethod(waist: 0, .init(rhr: 60, hrmax: 120))
        XCTAssertEqual(low.rows.first { $0.key == "vo2max_est" }?.value ?? 0,
                       15.3 * 120 / 60, accuracy: 1e-9)
    }

    func testFreshAppleSampleWinsAndStaleOneDoesNot() {
        let fresh = rowsAndMethod(waist: 90, .init(appleValue: 48.2, appleAgeDays: 30))
        XCTAssertEqual(fresh.method, .apple)
        XCTAssertEqual(fresh.rows.first { $0.key == "vo2max_est" }?.value, 48.2)
        XCTAssertEqual(IntelligenceEngine.vo2MaxProvenance(points: fresh.rows, waistCm: 90, method: fresh.method).first?.sourceId, "apple")
        XCTAssertEqual(rowsAndMethod(waist: 90, .init(appleValue: 48.2, appleAgeDays: 91)).method, .nes)
    }
}
