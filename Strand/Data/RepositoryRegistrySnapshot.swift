import Foundation
import WhoopStore

/// Cached paired-device registry snapshot keyed by active strap id + read-cache epoch.
///
/// The registry read happens off the main actor; callers on the main actor read this memo. A device switch
/// or an explicit invalidation bumps the key, so a stale snapshot is never reused after the registry moves.
struct RepositoryRegistrySnapshotCache {
    private(set) var key: String?
    private(set) var devices: [PairedDevice] = []

    /// Stable cache key: active strap id plus the repository's read-cache epoch.
    static func key(activeDeviceId: String, epoch: Int) -> String {
        "\(activeDeviceId)|\(epoch)"
    }

    /// Cached devices only when the stored snapshot matches `key`; nil on a miss.
    func cachedDevices(forKey key: String) -> [PairedDevice]? {
        guard self.key == key else { return nil }
        return devices
    }

    /// Store a freshly loaded snapshot under `key`, replacing any previous device list.
    mutating func store(_ devices: [PairedDevice], forKey key: String) {
        self.key = key
        self.devices = devices
    }

    /// Drop the snapshot so the next read must load a fresh one.
    mutating func invalidate() {
        key = nil
        devices = []
    }
}
