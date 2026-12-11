# Net Energy Screen Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An Energy screen showing per-day Burned vs Intake bars plus a coloured Net bar over 7/14/30/90 days.

**Architecture:** iOS HealthKit sync also reads Dietary Energy into the apple-health metric series
(`calories_in`). A pure `EnergyBalance` helper in StrandAnalytics merges burned (`energy_kcal`/`my-whoop`
via `Repository.exploreSeries`) with intake and computes net + period average. `EnergyView` renders it with
existing design-system parts and is reached from Today's Calories card.

**Tech Stack:** Swift 5 mode, SwiftUI, Swift Charts, HealthKit, GRDB metric-series store, XcodeGen.

**Spec:** `docs/superpowers/specs/2026-12-11-net-energy-design.md`

## Global Constraints
- Design tokens only: `StrandPalette`, `StrandFont`, `NoopMetrics`, `StrandCard`, `SegmentedPillControl`, `ScreenScaffold`.
- Deficit (net < 0) = `StrandPalette.statusPositive`; surplus (net > 0) = `StrandPalette.statusCritical`.
- Ranges: `ExploreRange` `.week, .twoWeeks, .month, .quarter` (7/14/30/90).
- Burned = `repo.exploreSeries(key: "energy_kcal", source: "my-whoop", days:)`. Never apple-health `active_kcal`.
- Intake = `repo.series(key: "calories_in", source: "apple-health")`, per-day fallback `source: "nutrition-csv"`.
- Shared files (`Strand/`) must compile for macOS (`Strand` scheme) and iOS (`NOOPiOS`).
- English UI strings via `String(localized:)`; no new migration.

## Review Focus
- Day with burned but no intake (Yazio not opened): show the burned bar, no net, excluded from average.
- Today (partial day): shown, flagged in progress, excluded from average.
- Range with no intake at all: empty-state line instead of a blank chart.
- Net exactly 0: neutral, neither colour → treat as deficit colour (≤ 0 is "not surplus").
- Intake read fails in HealthKit: whole sync held (existing `failedReads` rule), no stale zero written.

---

### Task 1: `EnergyBalance` pure helper

**Files:**
- Create: `Packages/StrandAnalytics/Sources/StrandAnalytics/EnergyBalance.swift`
- Test: `Packages/StrandAnalytics/Tests/StrandAnalyticsTests/EnergyBalanceTests.swift`

**Interfaces:**
- Produces:
  - `public struct EnergyDay: Equatable, Sendable { day: String; burned: Double?; intake: Double?; var net: Double? { intake − burned when both } }`
  - `public enum EnergyBalance { static func days(burned: [(day: String, value: Double)], intake: [(day: String, value: Double)], fallbackIntake: [(day: String, value: Double)], from: String, to: String) -> [EnergyDay]; static func averageNet(_ days: [EnergyDay], excluding today: String) -> Double? }`
  - `days` returns one entry per calendar day `from...to` inclusive (yyyy-MM-dd), ascending; intake prefers `intake` over `fallbackIntake` per day.

- [ ] Step 1: tests — `testNetIsIntakeMinusBurned` (burned 2500, intake 2000 → net −500); `testMissingIntakeHasNoNet`; `testPrimaryIntakeWinsOverFallback` (1800 vs 2200 → 1800); `testFillsEveryDayInRange` (from 2026-12-01 to 2026-12-03, data only on 02 → 3 days, 01/03 all nil); `testAverageSkipsTodayAndIncomplete` (nets −500, +300, today −1000, one nil → average −100).
- [ ] Step 2: `swift test --filter EnergyBalanceTests` in `Packages/StrandAnalytics` on the Mac → FAIL (undefined).
- [ ] Step 3: implement.
- [ ] Step 4: same command → PASS.
- [ ] Step 5: commit `feat(energy): EnergyBalance day merge and net average`.

### Task 2: Read Dietary Energy from Apple Health (iOS)

**Files:** Modify `StrandiOS/Health/HealthKitBridge.swift` (`quantityReadIds`, `sync`, `DayAgg`).

- [ ] Step 1: add `.dietaryEnergyConsumed` to `quantityReadIds` (comment: READ-ONLY, Netto).
- [ ] Step 2: in `sync`, `collect(.dietaryEnergyConsumed, unit: .kilocalorie(), op: .cumulativeSum)` into `DayAgg.dietaryKcal`, `note(..., "dietaryEnergyConsumed")`.
- [ ] Step 3: append `MetricPoint(day:, key: "calories_in", value:)` for each day with `dietaryKcal` to `points` before the upsert.
- [ ] Step 4: verified by the Task 3 device build + on-phone check (no strap-free test harness exists for HealthKitBridge).

### Task 3: `EnergyView` + route + entry, build, install

**Files:**
- Create: `Strand/Screens/EnergyView.swift`
- Modify: `Strand/App/TabRoute.swift` (add `case energy`, destination `EnergyView()`), `Strand/Liquid/LiquidTodayView.swift:1077` (Calories card → `.energy`).

**Interfaces:** Consumes Task 1 `EnergyBalance.days`, `averageNet`; `Repository.exploreSeries`, `Repository.series`, `Repository.dayString`.

- [ ] Step 1: `EnergyView`: `ScreenScaffold(title: "Energy")`, `SegmentedPillControl` over the four ranges, a summary `StrandCard` (average net, deficit/surplus word, coloured), a chart `StrandCard` with per-day grouped `BarMark`s Burned (`metricAmber`) / Intake (`textSecondary`) and a Net chart (coloured by sign), footnote on HR-estimate accuracy. Empty state when no day has intake.
- [ ] Step 2: route + Calories card.
- [ ] Step 3: build `Strand` (macOS) and `NOOPiOS` on the Mac; fix errors.
- [ ] Step 4: install on the phone (`xcrun devicectl device install app`), confirm launch.
- [ ] Step 5: commit `feat(energy): Energy screen with burned/intake/net bars`.
