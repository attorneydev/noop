import Foundation

/// The words and phase the strap-sync Live Activity shows, resolved here — platform-neutral, no
/// ActivityKit — so the mapping is covered by `StrandTests` (which runs on the macOS leg only). The iOS
/// controller turns a `Line` into the activity's content state; the widget renders the strings as-is.
///
/// Same honesty rules as `SyncChipState.resolve`: a chunk COUNT rather than a percent (the strap never
/// says how much is pending), a zero backlog dropped rather than rendered, and "interrupted" only when
/// `LiveState.lastSyncError` says the idle watchdog ended the offload — every other end completed.
enum SyncActivityCopy {
    enum Phase: String {
        case connecting, syncing, done, interrupted
    }

    struct Line: Equatable {
        let phase: Phase
        let chunks: Int
        let status: String
        let detail: String?
    }

    static func connecting() -> Line {
        Line(phase: .connecting, chunks: 0, status: String(localized: "Connecting…"), detail: nil)
    }

    /// "Catching up · data up to 03:40" and, once at least an hour behind (rounded), "5 h behind". Nil when the
    /// newest stored sample is unknown or lies in the future, so callers fall back to the chunk wording rather
    /// than claim a time the data does not support. The one source of this sentence for the Today line and the
    /// sync Live Activity.
    static func catchUp(dataUpTo: Date?, now: Date) -> (status: String, behind: String?)? {
        guard let ts = dataUpTo, ts <= now.addingTimeInterval(60) else { return nil }
        let clock = ts.formatted(date: .omitted, time: .shortened)
        let hours = Int((now.timeIntervalSince(ts) / 3600).rounded())
        return (String(localized: "Catching up · data up to \(clock)"),
                hours >= 1 ? String(localized: "\(hours) h behind") : nil)
    }

    static func syncing(chunks: Int, pagesBehind: Int?, dataUpTo: Date? = nil, now: Date = Date()) -> Line {
        let behind = pagesBehind.flatMap { $0 > 0 ? $0 : nil }
        if let up = catchUp(dataUpTo: dataUpTo, now: now) {
            let parts = [up.behind, chunks > 0 ? String(localized: "\(chunks) chunks") : nil,
                         behind.map { String(localized: "\($0) pages behind at connect") }].compactMap { $0 }
            return Line(phase: .syncing, chunks: chunks, status: up.status,
                        detail: parts.isEmpty ? nil : parts.joined(separator: " · "))
        }
        return Line(phase: .syncing, chunks: chunks,
                    status: chunks > 0 ? String(localized: "Syncing… \(chunks) chunks") : String(localized: "Syncing…"),
                    detail: behind.map { String(localized: "\($0) pages behind at connect") })
    }

    static func final(lastSyncError: String?, chunks: Int, now: Date = Date()) -> Line {
        if lastSyncError != nil {
            return Line(phase: .interrupted, chunks: chunks,
                        status: String(localized: "Sync interrupted"),
                        detail: chunks > 0 ? String(localized: "\(chunks) chunks pulled") : nil)
        }
        // The same "Up to date · HH:mm" the Today line ends on.
        return Line(phase: .done, chunks: chunks,
                    status: String(localized: "Up to date · \(now.formatted(date: .omitted, time: .shortened))"),
                    detail: chunks > 0 ? String(localized: "\(chunks) chunks") : nil)
    }

    static func notStarted() -> Line {
        Line(phase: .interrupted, chunks: 0, status: String(localized: "Sync didn't start"), detail: nil)
    }
}
