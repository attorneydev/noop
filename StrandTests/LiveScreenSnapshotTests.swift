import XCTest
import WhoopStore
@testable import Strand

/// The three screen snapshots must ignore ~1 Hz live-stream changes (HR, R-R, sensor metrics) and
/// change only when the slow facts they carry change, so `.equatable()` can skip the heavy bodies.
@MainActor
final class LiveScreenSnapshotTests: XCTestCase {

    private func liveSnapshot(_ live: LiveState) -> LiveScreenSnapshot {
        LiveScreenSnapshot(live: live)
    }

    func testLiveSnapshotIgnoresHeartRateAndRRChanges() {
        let live = LiveState()
        live.connected = true
        live.bonded = true
        let before = liveSnapshot(live)

        live.heartRate = 72
        live.setRRIntervals([800, 810])
        live.sensorSpeedKmh = 10.5
        live.batteryPct = 64
        let after = liveSnapshot(live)

        XCTAssertEqual(before, after)
    }

    func testLiveSnapshotChangesWhenConnectionChanges() {
        let live = LiveState()
        let before = liveSnapshot(live)

        live.connected = true
        XCTAssertNotEqual(before, liveSnapshot(live))

        let connected = liveSnapshot(live)
        live.bonded = true
        XCTAssertNotEqual(connected, liveSnapshot(live))

        let bonded = liveSnapshot(live)
        live.encryptedBond = true
        XCTAssertNotEqual(bonded, liveSnapshot(live))
    }

    func testLiveSnapshotChangesForSlowFacts() {
        let live = LiveState()
        let base = liveSnapshot(live)

        live.streamingLiveHR = true
        XCTAssertNotEqual(base, liveSnapshot(live))

        live.streamingLiveHR = false
        live.reconnectGuide = "forget and re-pair"
        XCTAssertNotEqual(base, liveSnapshot(live))

        live.reconnectGuide = nil
        live.pairingHint = "free the strap"
        XCTAssertNotEqual(base, liveSnapshot(live))

        live.pairingHint = nil
        live.standardHRMode = "standard HR profile"
        XCTAssertNotEqual(base, liveSnapshot(live))
    }

    func testLiveSnapshotChangesForDeviceAndWorkoutFacts() {
        let live = LiveState()
        let base = liveSnapshot(live)

        let whoop = PairedDevice(id: "my-whoop", brand: "WHOOP", model: "WHOOP 4.0", nickname: nil,
                                 peripheralId: nil, sourceKind: .liveBLE, capabilities: [.hr],
                                 status: .active, addedAt: 1000, lastSeenAt: 1000)
        let ring = PairedDevice(id: "oura-1", brand: "Oura", model: "Oura Ring", nickname: nil,
                                peripheralId: nil, sourceKind: .liveBLE, capabilities: [.hr],
                                status: .active, addedAt: 1000, lastSeenAt: 1000)
        let whoopSnapshot = LiveScreenSnapshot(live: live, devices: [whoop], activeDeviceId: whoop.id)
        XCTAssertNotEqual(base, whoopSnapshot)
        XCTAssertTrue(whoopSnapshot.activeIsWhoop)
        XCTAssertFalse(whoopSnapshot.activeIsOura)

        let ringSnapshot = LiveScreenSnapshot(live: live, devices: [whoop, ring], activeDeviceId: ring.id)
        XCTAssertNotEqual(whoopSnapshot, ringSnapshot)
        XCTAssertFalse(ringSnapshot.activeIsWhoop)
        XCTAssertTrue(ringSnapshot.activeIsOura)

        let running = LiveScreenSnapshot(live: live, workoutRunning: true)
        XCTAssertNotEqual(base, running)
        XCTAssertNotEqual(base, LiveScreenSnapshot(live: live, ringPhase: .authenticated))
        XCTAssertNotEqual(base, LiveScreenSnapshot(live: live, hrMax: 200))
    }

    // MARK: - DataSourcesSnapshot

    func testDataSourcesSnapshotIgnoresHeartRateChanges() {
        let live = LiveState()
        live.connected = true
        live.bonded = true
        let before = DataSourcesSnapshot(live: live, daysCount: 30, sleepsCount: 29)

        live.heartRate = 88
        live.setRRIntervals([700])
        live.sensorCadence = 90
        let after = DataSourcesSnapshot(live: live, daysCount: 30, sleepsCount: 29)

        XCTAssertEqual(before, after)
    }

    func testDataSourcesSnapshotChangesWhenConnectionOrImportChanges() {
        let live = LiveState()
        let before = DataSourcesSnapshot(live: live)

        live.connected = true
        XCTAssertNotEqual(before, DataSourcesSnapshot(live: live))

        let connected = DataSourcesSnapshot(live: live)
        live.encryptedBond = true
        XCTAssertNotEqual(connected, DataSourcesSnapshot(live: live))

        XCTAssertNotEqual(before, DataSourcesSnapshot(live: live, isImportingWhoop: true))
        XCTAssertNotEqual(before, DataSourcesSnapshot(live: live, whoopImportSummary: "Imported"))
        XCTAssertNotEqual(before, DataSourcesSnapshot(live: live, daysCount: 1))
    }

    // MARK: - TestCentreSnapshot

    func testTestCentreSnapshotIgnoresHeartRateChanges() {
        let live = LiveState()
        live.connected = true
        live.encryptedBond = true
        let before = TestCentreSnapshot(live: live, polarIdentity: "Polar H10", ouraPaired: false)

        live.heartRate = 96
        live.setRRIntervals([620])
        live.sensorPowerWatts = 240
        live.batteryPct = 55
        let after = TestCentreSnapshot(live: live, polarIdentity: "Polar H10", ouraPaired: false)

        XCTAssertEqual(before, after)
    }

    func testTestCentreSnapshotChangesWhenConnectionChanges() {
        let live = LiveState()
        let before = TestCentreSnapshot(live: live)

        live.connected = true
        XCTAssertNotEqual(before, TestCentreSnapshot(live: live))

        let connected = TestCentreSnapshot(live: live)
        live.encryptedBond = true
        XCTAssertNotEqual(connected, TestCentreSnapshot(live: live))

        let bonded = TestCentreSnapshot(live: live)
        live.worn = false
        XCTAssertNotEqual(bonded, TestCentreSnapshot(live: live))

        live.r22DisableReport = "waiting"
        XCTAssertNotEqual(before, TestCentreSnapshot(live: live))
    }
}
