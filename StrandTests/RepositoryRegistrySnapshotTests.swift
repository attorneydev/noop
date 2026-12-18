import XCTest
import WhoopStore
@testable import Strand

/// The paired-device registry snapshot is keyed on active strap id + epoch so a device switch drops it.
final class RepositoryRegistrySnapshotTests: XCTestCase {

    private func device(_ id: String, model: String, status: DeviceStatus) -> PairedDevice {
        PairedDevice(id: id, brand: "WHOOP", model: model, sourceKind: .liveBLE,
                     capabilities: [.hr], status: status, addedAt: 1, lastSeenAt: 1)
    }

    func testDeviceSwitchChangesSnapshotKeyAndMissesOldCache() {
        let keyA = RepositoryRegistrySnapshotCache.key(activeDeviceId: "whoop-a", epoch: 0)
        let keyB = RepositoryRegistrySnapshotCache.key(activeDeviceId: "whoop-b", epoch: 0)
        XCTAssertNotEqual(keyA, keyB)

        let a = device("whoop-a", model: "WHOOP 5.0", status: .active)
        let b = device("whoop-b", model: "4.0", status: .active)
        var cache = RepositoryRegistrySnapshotCache()
        cache.store([a], forKey: keyA)
        XCTAssertEqual(cache.cachedDevices(forKey: keyA)?.map(\.id), ["whoop-a"])
        XCTAssertNil(cache.cachedDevices(forKey: keyB), "another active strap must not reuse the cached snapshot")

        cache.store([b], forKey: keyB)
        XCTAssertNil(cache.cachedDevices(forKey: keyA))
        cache.invalidate()
        XCTAssertNil(cache.cachedDevices(forKey: keyB))
    }

    @MainActor
    func testRepositoryInvalidatesRegistrySnapshotOnDeviceSwitch() async throws {
        let store = try await WhoopStore.inMemory()
        let registry = DeviceRegistryStore(dbQueue: store.registryWriter)
        try registry.add(device("whoop-a", model: "WHOOP 5.0", status: .active))
        let repo = Repository(deviceId: "whoop-a")
        repo.setStoreForTesting(store)

        // An async registry reader loads and caches the snapshot for whoop-a.
        _ = await repo.hrSamples(from: 0, to: 1)
        XCTAssertEqual(repo.activeDeviceDisplayName(), "WHOOP 5.0")

        // Add a second strap later, then switch to it without a refresh.
        try registry.add(device("whoop-b", model: "4.0", status: .paired))
        try registry.setActive("whoop-b")
        XCTAssertTrue(repo.adoptActiveDeviceId("whoop-b"))

        // The old snapshot is gone immediately; a cold-cache sync read falls back to the registry
        // (29821143) so the new active strap's name is already available, and the async read agrees.
        XCTAssertEqual(repo.activeDeviceDisplayName(), "WHOOP 4.0")
        _ = await repo.hrSamples(from: 0, to: 1)
        XCTAssertEqual(repo.activeDeviceDisplayName(), "WHOOP 4.0")
    }
}
