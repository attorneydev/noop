# Netto = personal fork of NOOP

Base: [ryanbr/noop](https://github.com/ryanbr/noop) (PolyForm Noncommercial 1.0.0, personal use only).
Netto adds: daily active/resting energy write-back to Apple Health, so net energy (in − out) works.

## Pull upstream updates

```sh
git fetch upstream
git merge upstream/main     # resolve conflicts, keep our changes small and isolated
git push origin main
```

`upstream` is fetch-only (push URL disabled). GitHub Actions are disabled on this repo
(upstream workflows would burn private-repo minutes, and prune-stale-branches deletes branches).
