#if DEBUG
import Foundation

// MARK: - DEBUG-only battery harness
//
// A companion to DemoDayHarness for the Today header's strap-battery button. `--demo-seed` and
// `--demo-hour` cannot drive that control: it reads LiveState (strap connection, battery percentage),
// which the synthetic dataset does not supply. Without a paired strap the button renders the offline
// `bolt.slash`, so the battery ring cannot be watched or captured in a simulator.
//
// `--demo-sync` closes that gap by supplying a synthetic battery reading, so the button takes the
// `.charge` path.
//
// Gating: the WHOLE file is `#if DEBUG`, so it is stripped from every Release build. At runtime nothing
// changes unless `--demo-sync` is present: `active` stays false and LiquidBatteryButton reads LiveState
// exactly as before. Everything here is SYNTHETIC; no strap is contacted.

enum DemoSyncHarness {

    /// True only when `--demo-sync` was passed (→ otherwise zero behaviour change).
    static private(set) var active = false

    /// The synthetic strap battery the control shows while the harness drives it. Mid-range and not
    /// charging, so the ring draws a partial arc.
    static let batteryPercent: Double = 72
    static let charging = false

    /// Scan the launch args for `--demo-sync`. Call ONCE at launch, beside DemoDayHarness. Safe to call
    /// always: with the flag absent `active` stays false and nothing changes. Idempotent.
    static func applyLaunchArgsIfNeeded() {
        active = CommandLine.arguments.contains("--demo-sync")
    }
}
#endif
