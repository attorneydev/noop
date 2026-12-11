# Net energy screen (Netto fork, iOS)

## Why
The user tracks calories in vs. calories out to stay in a deficit. WHOOP was cancelled; NOOP + a WHOOP 5.0
now estimates the burn from heart rate. Food is logged in Yazio, which writes Dietary Energy to Apple Health.
Neither NOOP nor any app the user tried shows intake vs. the real daily burn side by side.

## Goals
- Per day: a **Burned** bar and an **Intake** bar side by side, plus a **Net** bar (intake − burned).
- Range picker: 7 / 14 / 30 / 90 days (W / 2W / M / 3M).
- Net coloured by sign: **deficit = `StrandPalette.statusPositive`**, **surplus = `StrandPalette.statusCritical`**
  (assumes a weight-loss goal; one place to flip).
- Period summary: average daily net over complete days that have both values.
- Same look as the rest of NOOP: design tokens only, existing components.

## Non-goals
Android twin, macOS, goals/targets, macros, writing energy back to Apple Health, a Health-tab row.

## Approaches (picked: 1)
1. **New Energy screen** — picked; the only option that shows two bars per day plus net with its own range.
2. "Net Energy" metric in Metric Explorer — less work, but Explorer draws one series; no paired bars.
3. All of it as a Today card — a 90-day chart overcrowds Today.

## Design
- **Intake source:** iOS `HealthKitBridge.sync` also reads `.dietaryEnergyConsumed` (cumulative day sum,
  NOOP-authored samples excluded like every read) and adds it to the apple-health metric series as
  key `calories_in`. Add the type to `quantityReadIds`; the existing `requestNewAuthorizationTypesIfNeeded`
  asks for the new permission once. A failed read joins `failedReads` like the others.
  Screen reads `calories_in` from `apple-health`, falling back per day to `nutrition-csv` (CSV import).
- **Burned source:** `Repository.exploreSeries(key: "energy_kcal", source: "my-whoop")` — NOOP's whole-day
  HR estimate (resting + active), with an imported WHOOP export winning per day. NOT Apple Health
  `active_kcal`, which in this user's Health holds WHOOP workout-only calories.
- **Pure math** in `Packages/StrandAnalytics` (`EnergyBalance`): merge the two series by day, net per day,
  period average; covered by `swift test`.
- **Screen** `EnergyView` (iOS): `SegmentedPillControl` over W/2W/M/3M (reuse `ExploreRange` cases),
  `StrandCard`, Swift Charts bars. Today is included and marked as in progress; excluded from the average.
- **Entry:** the Today **Calories** card routes to `EnergyView` (new route case).

## Left to the builder
Exact chart layout (grouped vs. stacked rows), labels, empty state when a range has no intake.

## Known limit
The Today Calories tile keeps showing its existing imported-first number, which can differ from the
Energy screen's Burned for today. Flag to the user; change only if they ask.
