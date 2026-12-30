import Foundation
import GRDB

extension WhoopStore {
    public func setCursor(_ name: String, _ value: Int) async throws {
        try syncWrite { db in
            try db.execute(sql: """
                INSERT INTO cursors (name, value) VALUES (?, ?)
                ON CONFLICT(name) DO UPDATE SET value = excluded.value
                """, arguments: [name, value])
        }
    }
    public func cursor(_ name: String) async throws -> Int? {
        try syncRead { db in
            try Int.fetchOne(db, sql: "SELECT value FROM cursors WHERE name = ?", arguments: [name])
        }
    }
    public func setHighwater(_ stream: String, _ ts: Int) async throws { try await setCursor("highwater:" + stream, ts) }
    public func highwater(_ stream: String) async throws -> Int? { try await cursor("highwater:" + stream) }

    // MARK: - Read highwater (server-pull cursor)
    // A DISTINCT "read:" prefix so the pull cursor never collides with the upload "highwater:"
    // cursor for the same stream. Tracks the max server ts pulled-and-upserted per stream so
    // pulls are incremental.
    public func setReadHighwater(_ stream: String, _ ts: Int) async throws { try await setCursor("read:" + stream, ts) }
    public func readHighwater(_ stream: String) async throws -> Int? { try await cursor("read:" + stream) }

    /// Monotonic counter bumped on every destructive or schema-wide mutation (delete, re-key, future
    /// quarantine) to raw scoring tables so `rawStreamDelta(since:)` knows when it must fall back to a
    /// full per-window SQLite fingerprint scan.
    static let rawMutationEpochCursorKey = "rawMutationEpoch"

    /// Monotonic counter + fixed 16-slot ring buffer in `cursors` recording the exact `[lo, hi]`
    /// timestamp span of in-place `rrInterval` promotions / 500 ms fill-flag updates. WHOOP 5.0
    /// offloads routinely promote today's live standard-HR beats to historical; scoping those updates
    /// keeps old nights, 60-day gravity fingerprints, and closed HR/step cycles cached.
    static let rrUpdateEpochCursorKey = "rrUpdateEpoch"
    static let rrUpdateRingSlots = 16

    static func bumpRawMutationEpoch(in db: Database) throws {
        try db.execute(sql: """
            INSERT INTO cursors (name, value) VALUES (?, 1)
            ON CONFLICT(name) DO UPDATE SET value = value + 1
            """, arguments: [rawMutationEpochCursorKey])
    }

    static func recordRrInPlaceUpdate(in db: Database, minTs: Int, maxTs: Int) throws {
        try db.execute(sql: """
            INSERT INTO cursors (name, value) VALUES (?, 1)
            ON CONFLICT(name) DO UPDATE SET value = value + 1
            """, arguments: [rrUpdateEpochCursorKey])
        let epoch = try Int.fetchOne(db, sql: "SELECT value FROM cursors WHERE name = ?",
                                     arguments: [rrUpdateEpochCursorKey]) ?? 1
        let slot = epoch % rrUpdateRingSlots
        let entries: [(String, Int)] = [
            ("rrUpd:\(slot):ep", epoch),
            ("rrUpd:\(slot):lo", minTs),
            ("rrUpd:\(slot):hi", maxTs),
        ]
        for (name, val) in entries {
            try db.execute(sql: """
                INSERT INTO cursors (name, value) VALUES (?, ?)
                ON CONFLICT(name) DO UPDATE SET value = excluded.value
                """, arguments: [name, val])
        }
    }
}
