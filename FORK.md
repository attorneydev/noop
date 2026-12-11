# Netto = personal fork of NOOP

Base: [ryanbr/noop](https://github.com/ryanbr/noop) (PolyForm Noncommercial 1.0.0, personal use only).
Netto adds (iOS only):
- `StrandiOS/System/RecordingWatchdog.swift`: notification when live HR stops being recorded
  (app swiped away, or no HR for 30 min). Needed because a WHOOP 5/MG keeps no on-strap history.
- Energy screen (`Strand/Screens/EnergyView.swift`): burned vs eaten per day, net, estimated kg change
  (7700 kcal/kg) over 7/14/30/90 days. Burned = WHOOP export day total, else NOOP HR estimate; eaten =
  Apple Health Dietary Energy. Opened from the Today Calories tile/card.
- "Net Energy" Key Metrics tile (opt-in via Edit).

## Where it lives

- `attorneydev/noop` (public GitHub fork of ryanbr/noop):
  - `main` = an exact mirror of upstream. Never commit to it; it is the base for upstream PR branches.
  - `netto` = this personal build (upstream + the changes above). Build from here.
- Upstream PRs proposing these features: ryanbr/noop#2963, #2964, #2965, #2966 (drafts).

## Pull upstream updates

```sh
gh repo sync attorneydev/noop          # or "Sync fork" on GitHub: fork main = upstream main
git fetch upstream
git switch netto && git merge upstream/main   # resolve conflicts, keep our changes small
git push fork netto
```

On the Mac build checkout (`~/Documents/repos/netto`): `git pull`, `xcodegen generate`, then ⌘R in Xcode
(scheme NOOPiOS). `upstream` is fetch-only (push URL disabled).
