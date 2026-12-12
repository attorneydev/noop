#!/usr/bin/env python3
"""Reference for NOOP's fork-only Netto burn (Packages/StrandAnalytics/.../NettoBurn.swift).

Recomputes the per-day breakdown (resting, active, heat candidates, gaps, total) straight from a NOOP
sqlite file, read-only, with the same constants and SQL as the app, so the phone can be checked against it.

    python3 Tools/netto_burn_reference.py whoop.sqlite [--day 2026-12-12 ...] [--offset 0]
                                          [--weight 85 --height 188 --age 28 --sex male]
Days are local to the machine running this script. Stdlib only.
"""
import argparse
import sqlite3
import sys
import time
from datetime import datetime, timedelta

W = 300
SLOPE, INTERCEPT = 0.193, 17.50
STILL_GATE, HEAT_C, HEAT_STILL = 0.80, 36.0, 0.50
GAP_MIN, STILL_G = 600, 0.05
COEFFS = {  # alpha, weight, height(m), age -- Calories.resolveCoeffs (Harris-Benedict)
    "male": (88.362, 13.397, 479.9, 5.677),
    "female": (447.593, 9.247, 309.8, 4.33),
    "nonbinary": (267.9775, 11.322, 394.85, 5.0035),
}


def bmr_per_day(weight, height_cm, age, sex):
    a, w, h, g = COEFFS[sex]
    return max(0.0, a + w * weight + h * height_cm / 100 - g * age)


def active_kcal(hr):
    return 0.0 if hr is None else W / 60 * max(0.0, SLOPE * hr - INTERCEPT)


def skin_c(raw, family):
    return raw / 100.0 if family == "whoop5" else 33.0 + (raw - 826.0) * 0.05


def slots(db, dev, lo, hi, family):
    out = {}
    for s, m, n in db.execute("SELECT ts/?, AVG(bpm), COUNT(*) FROM hrSample WHERE deviceId=? AND ts>=? AND ts<? GROUP BY 1",
                              (W, dev, lo, hi)):
        out[s] = {"hr": m if n else None, "still": None, "skin": None}
    for s, v in db.execute("""SELECT ts/?, AVG(d<?) FROM (SELECT ts,
        sqrt((x-LAG(x) OVER w)*(x-LAG(x) OVER w)+(y-LAG(y) OVER w)*(y-LAG(y) OVER w)+(z-LAG(z) OVER w)*(z-LAG(z) OVER w)) AS d
        FROM gravitySample WHERE deviceId=? AND ts>=? AND ts<? WINDOW w AS (ORDER BY ts))
        WHERE d IS NOT NULL GROUP BY 1""", (W, STILL_G, dev, lo, hi)):
        out.setdefault(s, {"hr": None, "still": None, "skin": None})["still"] = v
    for s, v in db.execute("SELECT ts/?, MAX(raw) FROM skinTempSample WHERE deviceId=? AND ts>=? AND ts<? GROUP BY 1",
                           (W, dev, lo, hi)):
        out.setdefault(s, {"hr": None, "still": None, "skin": None})["skin"] = skin_c(v, family)
    return out


def hhmm(ts):
    return datetime.fromtimestamp(ts).strftime("%H:%M")


def day_report(db, devs, family, day, bmr, offset, now):
    start = datetime.strptime(day, "%Y-%m-%d")
    lo = int(start.timestamp())
    hi = int((start + timedelta(days=1)).timestamp())
    span = max(3600, min(hi - lo, now - lo)) if lo <= now < hi else hi - lo
    merged = {}
    for dev in devs:
        for s, a in slots(db, dev, lo, hi, family).items():
            m = merged.setdefault(s, dict(a))
            for k in ("hr", "still", "skin"):
                if m[k] is None:
                    m[k] = a[k]
    active, cands, open_ = 0.0, [], None
    hr_slots = set()
    for s in sorted(merged):
        t = s * W
        if not (lo <= t < lo + span):
            continue
        a = merged[s]
        if a["hr"] is not None:
            hr_slots.add(s)
        k = active_kcal(a["hr"])
        if a["still"] is not None and a["still"] >= STILL_GATE:
            k = 0.0
        active += k
        cand = a["skin"] is not None and a["still"] is not None and a["skin"] >= HEAT_C and a["still"] >= HEAT_STILL
        if cand and open_ and open_[1] == t:
            open_ = [open_[0], t + W, open_[2] + k]
        else:
            if open_:
                cands.append(open_)
                open_ = None
            if cand:
                open_ = [t, t + W, k]
    if open_:
        cands.append(open_)
    if not hr_slots:
        return None
    first, last = lo // W, (lo + span - 1) // W
    gaps, run = [], None
    for s in range(first, last + 2):
        miss = s <= last and s not in hr_slots
        if miss and run is None:
            run = s
        elif not miss and run is not None:
            a, b = max(lo, run * W), min(lo + span, s * W)
            if b - a >= GAP_MIN:
                gaps.append((a, b))
            run = None
    resting = bmr * span / 86400
    off = offset * span / 86400
    return {"day": day, "span_h": span / 3600, "resting": resting, "active": active, "offset": off,
            "total": resting + active + off,
            "coverage_h": len([s for s in hr_slots if first <= s <= last]) * W / 3600,
            "heat": [(a, b, k) for a, b, k in cands if k >= 1], "gaps": gaps}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("db")
    ap.add_argument("--day", action="append")
    ap.add_argument("--now", type=int, help="unix time treated as now (today spans midnight..now); default the clock")
    ap.add_argument("--offset", type=float, default=0.0)
    ap.add_argument("--weight", type=float, default=85)
    ap.add_argument("--height", type=float, default=188)
    ap.add_argument("--age", type=float, default=28)
    ap.add_argument("--sex", default="male", choices=list(COEFFS))
    ap.add_argument("--family", default="whoop5", choices=["whoop4", "whoop5"], help="skin-temp scale")
    ap.add_argument("--last", type=int, default=3, help="days to print when --day is not given")
    a = ap.parse_args()
    db = sqlite3.connect("file:%s?mode=ro" % a.db, uri=True)
    devs = [r[0] for r in db.execute("SELECT deviceId FROM hrSample GROUP BY deviceId ORDER BY COUNT(*) DESC")]
    bmr = bmr_per_day(a.weight, a.height, a.age, a.sex)
    days = a.day or [(datetime.now() - timedelta(days=i)).strftime("%Y-%m-%d") for i in range(a.last - 1, -1, -1)]
    print("deviceIds (first wins a shared slot): %s   bmr/day=%.1f offset/day=%.1f" % (devs, bmr, a.offset))
    for d in days:
        r = day_report(db, devs, a.family, d, bmr, a.offset, a.now or int(time.time()))
        if r is None:
            print(d, "no heart rate")
            continue
        print("%s span=%.2fh coverage=%.2fh resting=%.1f active=%.1f offset=%.1f total=%.1f" % (
            d, r["span_h"], r["coverage_h"], r["resting"], r["active"], r["offset"], r["total"]))
        for s, e, k in r["heat"]:
            print("  heat candidate %s-%s credited %.1f kcal" % (hhmm(s), hhmm(e), k))
        for s, e in r["gaps"]:
            print("  gap %s-%s" % (hhmm(s), hhmm(e)))


if __name__ == "__main__":
    sys.exit(main())
