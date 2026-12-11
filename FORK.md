# Netto = personal fork of NOOP

Base: [ryanbr/noop](https://github.com/ryanbr/noop) (PolyForm Noncommercial 1.0.0, personal use only).
Netto adds (iOS only):
- `StrandiOS/System/RecordingWatchdog.swift`: notification when live HR stops being recorded
  (app swiped away, or no HR for 30 min). Needed because a WHOOP 5/MG keeps no on-strap history.
- Energy screen (`Strand/Screens/EnergyView.swift`): burned vs eaten per day, net, estimated kg change
  (7700 kcal/kg) over 7/14/30/90 days. Burned = WHOOP export day total, else NOOP HR estimate; eaten =
  Apple Health Dietary Energy. Opened from the Today Calories tile/card.
- "Net Energy" Key Metrics tile (opt-in via Edit).

## Pull upstream updates

```sh
git fetch upstream
git merge upstream/main     # resolve conflicts, keep our changes small and isolated
git push origin main
```

`upstream` is fetch-only (push URL disabled). GitHub Actions are disabled on this repo
(upstream workflows would burn private-repo minutes, and prune-stale-branches deletes branches).
