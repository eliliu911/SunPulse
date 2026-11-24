#!/usr/bin/env python3
"""Which array does each panel belong to? Read-only analysis of the SunPulse database.

For every finished day with panel samples it computes, per panel:
  * the power centroid (mean solar time of production), AM/PM energy split at solar noon, peak time,
  * a shape fit against the clear-sky plane-of-array curve of each orientation (S / W / E / N),
  * shading events (below 60 % of its own fitted model while same-orientation peers are not),
and the day's clear-sky index. Per-day log-likelihoods are kept in OUT/daily/<day>.json (raw panel
samples only live 7 days in the database), then all days are combined into a posterior over
assignments with the array panel counts as a hard constraint (Metropolis swap moves).

The south arrays AR-01 / AR-02 share an orientation: they are reported combined ("S") and split by
the 4 : 3 prior unless shading tells them apart (not attempted automatically).

Usage:  python3 scripts/analysis/panel_orientation.py [--db PATH] [--out DIR] [--day YYYY-MM-DD]
Output: OUT/report-<date>.md, OUT/report-<date>.json (OUT defaults to scripts/analysis/out, gitignored).
Serial numbers appear only as their last 4 characters in the outputs.
"""
import argparse, datetime as dt, json, math, os, random, sqlite3, sys
from collections import defaultdict
from zoneinfo import ZoneInfo

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_DB = os.path.expanduser("~/Library/Application Support/SunPulse/sunpulse.sqlite")
ORIENT = ["S", "W", "E", "N"]
AZ = {"S": 180.0, "W": 270.0, "E": 90.0, "N": 0.0}
CLIP_KW = 0.30          # micro-inverter limit region: ignore samples near clipping
MIN_ELEV = 8.0          # degrees; below this diffuse light dominates and orientations look alike
N_EFF_DIV = 4.0         # 5-minute samples are autocorrelated: count ~1 in 4 as independent
CENTROID_SIGMA_MIN = 25.0


# ---------------------------------------------------------------- solar model (same as ArrayModel.swift)
def sun(ts, lat, lon):
    rad = math.pi / 180
    n = ts / 86400 + 2440587.5 - 2451545.0
    L = (280.460 + 0.9856474 * n) % 360
    g = ((357.528 + 0.9856003 * n) % 360) * rad
    lam = (L + 1.915 * math.sin(g) + 0.020 * math.sin(2 * g)) * rad
    eps = (23.439 - 0.0000004 * n) * rad
    dec = math.asin(math.sin(eps) * math.sin(lam))
    ra = math.atan2(math.cos(eps) * math.sin(lam), math.cos(lam))
    gmst = ((280.46061837 + 360.98564736629 * n) % 360) * rad
    h = gmst + lon * rad - ra
    phi = lat * rad
    el = math.asin(math.sin(phi) * math.sin(dec) + math.cos(phi) * math.cos(dec) * math.cos(h))
    az = math.atan2(-math.sin(h), math.cos(phi) * math.tan(dec) - math.sin(phi) * math.cos(h)) / rad
    return el / rad, az % 360


def poa(elev, az, tilt, plane_az):
    if elev <= 0:
        return 0.0
    rad = math.pi / 180
    zen = (90 - elev) * rad
    am = 1 / (math.cos(zen) + 0.50572 * (96.07995 - (90 - elev)) ** -1.6364)
    dni = 1353 * 0.7 ** (am ** 0.678)
    dhi = 0.1 * dni
    ghi = dni * math.cos(zen) + dhi
    b = tilt * rad
    cos_inc = math.cos(zen) * math.cos(b) + math.sin(zen) * math.sin(b) * math.cos((az - plane_az) * rad)
    return dni * max(0.0, cos_inc) + dhi * (1 + math.cos(b)) / 2 + ghi * 0.2 * (1 - math.cos(b)) / 2


def solar_noon(day_start_ts, lat, lon):
    """Time of maximum elevation (1-minute search around clock noon)."""
    best, best_t = -99, day_start_ts + 43200
    for m in range(8 * 60, 16 * 60):
        t = day_start_ts + m * 60
        e, _ = sun(t, lat, lon)
        if e > best:
            best, best_t = e, t
    return best_t


# ---------------------------------------------------------------- data
def open_ro(path):
    return sqlite3.connect(f"file:{path}?mode=ro", uri=True)


def load_site(con):
    s = dict(con.execute("select key, value from setting"))
    lat, lon = float(s["site.latitude"]), float(s["site.longitude"])
    tz = ZoneInfo(s.get("site.timeZone") or "America/Los_Angeles")
    groups = [dict(zip(("id", "name", "az", "tilt", "n"), r)) for r in
              con.execute("select id, name, azimuth, tilt, expected_count from panel_group order by position, id")]
    return lat, lon, tz, groups


def labels(serials):
    return {s: f"P{i + 1:02d}" for i, s in enumerate(sorted(serials))}


def day_bounds(day, tz):
    d = dt.date.fromisoformat(day)
    a = dt.datetime(d.year, d.month, d.day, tzinfo=tz)
    return int(a.timestamp()), int((a + dt.timedelta(days=1)).timestamp())


def samples(con, start, end):
    out = defaultdict(list)
    for serial, ts, m, kw in con.execute(
            "select serial, ts, measured_at, ac_kw from inverter_sample where ts >= ? and ts < ? order by serial, ts", (start, end)):
        out[serial].append((ts, m, kw))
    # Times: the poll time `ts` (Mac clock). The stored measurement time `measured_at` was found to run a
    # constant ~4 h 14 min behind on this gateway, so it is used only to drop repeated reports
    # (the gateway repeats a report until the panel measures again).
    for s in out:
        seen, uniq = set(), []
        for ts, m, kw in out[s]:
            key = m if m is not None else ts
            if key not in seen:
                seen.add(key); uniq.append((ts, kw))
        out[s] = uniq
    return out


# ---------------------------------------------------------------- per-day analysis
def analyze_day(con, day, lat, lon, tz, tilt, counts):
    start, end = day_bounds(day, tz)
    data = samples(con, start, end)
    if not data:
        return None
    noon = solar_noon(start, lat, lon)
    all_ts = sorted({t for v in data.values() for t, _ in v})
    first, last = all_ts[0], all_ts[-1]
    sunpos = {t: sun(t, lat, lon) for t in all_ts}
    model = {o: {t: poa(*sunpos[t], tilt, AZ[o]) for t in all_ts} for o in ORIENT}

    # Clear-sky index: site panel energy vs. a clear-sky expectation for the known array mix,
    # over the observed window only; variability = spread of the per-timestamp ratio.
    site = defaultdict(float)
    for v in data.values():
        for t, kw in v:
            site[t] += kw
    mix = {o: counts[o] for o in ORIENT}
    nominal = 0.327 * 0.9 / 1000  # kW per W/m² per panel (rough)
    ratios, num, den = [], 0.0, 0.0
    for t in all_ts:
        if sunpos[t][0] < MIN_ELEV:
            continue
        exp_kw = sum(mix[o] * model[o][t] for o in ORIENT) * nominal
        if exp_kw > 0.3:
            ratios.append(site[t] / exp_kw)
            num += site[t]; den += exp_kw
    csi = num / den if den else 0.0
    var = (sum((r - csi) ** 2 for r in ratios) / len(ratios)) ** 0.5 if ratios else 1.0
    weight = max(0.0, min(1.0, (csi - 0.45) / 0.4)) * max(0.0, 1 - var / 0.35)

    panels = {}
    for serial, v in data.items():
        pts = [(t, kw) for t, kw in v if sunpos.get(t, (0,))[0] >= MIN_ELEV and kw < CLIP_KW]
        if len(pts) < 12 or sum(kw for _, kw in pts) <= 0:
            continue
        e_tot = sum(kw for _, kw in pts)
        centroid = sum(t * kw for t, kw in pts) / e_tot
        am = sum(kw for t, kw in pts if t < noon); pm = e_tot - am
        peak_t = max(pts, key=lambda x: x[1])[0]
        fits = {}
        for o in ORIENT:
            c = [model[o][t] for t, _ in pts]
            p = [kw for _, kw in pts]
            cc = sum(x * x for x in c)
            a = sum(x * y for x, y in zip(c, p)) / cc if cc else 0.0
            sse = sum((y - a * x) ** 2 for x, y in zip(c, p))
            mp, mc = sum(p) / len(p), sum(c) / len(c)
            sp = math.sqrt(sum((y - mp) ** 2 for y in p)); sc = math.sqrt(sum((x - mc) ** 2 for x in c))
            corr = sum((x - mc) * (y - mp) for x, y in zip(c, p)) / (sp * sc) if sp and sc else 0.0
            e_c = sum(c)
            model_centroid = sum(t * x for (t, _), x in zip(pts, c)) / e_c if e_c else centroid
            fits[o] = {"scale": a, "sse": sse, "corr": corr, "centroidOffsetMin": (centroid - model_centroid) / 60}
        n_eff = max(1.0, len(pts) / N_EFF_DIV)
        # profile likelihood with unknown noise level, shared across orientations (relative values matter)
        ll = {}
        for o in ORIENT:
            f = fits[o]
            ll_shape = -0.5 * n_eff * math.log(max(f["sse"], 1e-9) / len(pts))
            ll_cent = -0.5 * (f["centroidOffsetMin"] / CENTROID_SIGMA_MIN) ** 2
            ll[o] = ll_shape + 0.5 * ll_cent  # centroid is partly redundant with the shape term
        panels[serial] = {
            "n": len(pts), "centroid": centroid, "amKWh": am * 5 / 60, "pmKWh": pm * 5 / 60,
            "amPmRatio": (am / pm) if pm > 0 else None, "peak": peak_t, "fits": fits, "ll": ll,
        }

    # Shading: a panel well below its own best-fit model while its same-orientation peers are fine.
    best = {s: max(ORIENT, key=lambda o: p["ll"][o]) for s, p in panels.items()}
    events = []
    for s, p in panels.items():
        o = best[s]; a = p["fits"][o]["scale"]
        peers = [q for q in panels if q != s and best[q] == o]
        run = []
        for t, kw in data[s]:
            m = model[o].get(t, 0)
            if sunpos[t][0] < MIN_ELEV or m <= 0 or a <= 0:
                continue
            r = kw / (a * m)
            peer_r = []
            for q in peers:
                qa = panels[q]["fits"][o]["scale"]
                qkw = dict(data[q]).get(t)
                if qkw is not None and qa > 0:
                    peer_r.append(qkw / (qa * m))
            peer_ok = len(peer_r) >= 1 and sorted(peer_r)[len(peer_r) // 2] >= 0.85
            if r < 0.6 and peer_ok:
                run.append((t, r))
            elif run:
                events.append((s, run)); run = []
        if run:
            events.append((s, run))
    shading = [{"serial": s, "from": r[0][0], "to": r[-1][0], "minRatio": round(min(x for _, x in r), 2), "samples": len(r)}
               for s, r in events if len(r) >= 2]

    return {"day": day, "dataFrom": first, "dataTo": last, "solarNoon": noon, "clearSkyIndex": round(csi, 3),
            "variability": round(var, 3), "weight": round(weight, 3), "panels": panels, "shading": shading}


# ---------------------------------------------------------------- posterior with counts
def posterior(ll, counts, iters=200_000, chains=4, seed=7):
    serials = sorted(ll)
    cls = [o for o in ORIENT for _ in range(counts[o])]
    if len(cls) != len(serials):
        raise SystemExit(f"panel count {len(serials)} != array total {len(cls)}")
    rng = random.Random(seed)
    tally = {s: defaultdict(int) for s in serials}
    best_state, best_e = None, -math.inf
    for ch in range(chains):
        # greedy start: panels sorted by their strongest preference
        state = cls[:]; rng.shuffle(state)
        assign = dict(zip(serials, state))
        e = sum(ll[s][assign[s]] for s in serials)
        for it in range(iters):
            a, b = rng.sample(serials, 2)
            oa, ob = assign[a], assign[b]
            if oa == ob:
                continue
            d = ll[a][ob] + ll[b][oa] - ll[a][oa] - ll[b][ob]
            if d >= 0 or rng.random() < math.exp(d):
                assign[a], assign[b] = ob, oa; e += d
                if e > best_e:
                    best_e, best_state = e, dict(assign)
            if it >= iters // 5:
                for s in serials:
                    tally[s][assign[s]] += 1
        if best_state is None:
            best_state, best_e = dict(assign), e
    total = sum(tally[serials[0]].values())
    marg = {s: {o: tally[s][o] / total for o in ORIENT} for s in serials}
    return marg, best_state


# ---------------------------------------------------------------- main
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--db", default=DEFAULT_DB)
    ap.add_argument("--out", default=os.path.join(HERE, "out"))
    ap.add_argument("--day", help="also analyze this (possibly unfinished) local day")
    args = ap.parse_args()
    con = open_ro(args.db)
    lat, lon, tz, groups = load_site(con)
    by_orient = defaultdict(int)
    tilt = 18.0
    for g in groups:
        o = {180.0: "S", 270.0: "W", 90.0: "E", 0.0: "N"}.get(-1.0 if g["az"] is None else float(g["az"]))
        if o and g["n"]:
            by_orient[o] += int(g["n"]); tilt = float(g["tilt"] or tilt)
    counts = {o: by_orient.get(o, 0) for o in ORIENT}

    daily_dir = os.path.join(args.out, "daily"); os.makedirs(daily_dir, exist_ok=True)
    today = dt.datetime.now(tz).date().isoformat()
    days = [r[0] for r in con.execute(
        "select distinct date(ts, 'unixepoch', ?) from inverter_sample order by 1",
        (f"{int(dt.datetime.now(tz).utcoffset().total_seconds() // 3600):+d} hours",))]
    for day in days:
        sun_up_now = sun(dt.datetime.now(tz).timestamp(), lat, lon)[0] > -1
        if (day > today or (day == today and sun_up_now)) and day != args.day:
            continue  # unfinished day (today counts once the sun has set)
        r = analyze_day(con, day, lat, lon, tz, tilt, counts)
        if r:
            with open(os.path.join(daily_dir, f"{day}.json"), "w") as f:
                json.dump(r, f, indent=1)

    stored = sorted(f[:-5] for f in os.listdir(daily_dir) if f.endswith(".json"))
    reports = [json.load(open(os.path.join(daily_dir, f"{d}.json"))) for d in stored]
    serials = sorted({s for r in reports for s in r["panels"]})
    lab = labels(serials)
    total_ll = {s: {o: 0.0 for o in ORIENT} for s in serials}
    for r in reports:
        w = max(r["weight"], 0.25)  # cloudy days still count a little (shape is weakly informative)
        for s, p in r["panels"].items():
            for o in ORIENT:
                total_ll[s][o] += w * p["ll"][o]
    marg, map_state = posterior(total_ll, counts)

    last = reports[-1]
    prev_path = sorted(f for f in os.listdir(args.out) if f.startswith("report-") and f.endswith(".json"))
    prev = json.load(open(os.path.join(args.out, prev_path[-1]))) if prev_path else None
    app_group = dict(con.execute("select serial, roof from device where type = 'inverter'"))
    gname = {str(g["id"]): g["name"] for g in groups}

    rows = []
    for s in serials:
        m = marg[s]; top = max(m, key=m.get)
        p = last["panels"].get(s)
        conf = "high" if m[top] >= 0.9 else "medium" if m[top] >= 0.7 else "low"
        def hm(ts):
            return dt.datetime.fromtimestamp(ts, tz).strftime("%H:%M") if ts else "—"
        rows.append({
            "panel": lab[s], "serial4": s[-4:], **{f"P({o})": round(m[o], 3) for o in ORIENT},
            "P(AR-01)": round(m["S"] * 4 / 7, 3), "P(AR-02)": round(m["S"] * 3 / 7, 3),
            "map": map_state[s], "confidence": conf,
            "centroid": hm(p["centroid"]) if p else "—", "amPm": round(p["amPmRatio"], 2) if p and p["amPmRatio"] is not None else None,
            "peak": hm(p["peak"]) if p else "—",
            "appGroup": gname.get(str(app_group.get(s)), "—"),
        })
    changes = []
    if prev:
        old = {r["panel"]: r for r in prev["rows"]}
        for r in rows:
            o = old.get(r["panel"])
            if o and (o["map"] != r["map"] or abs(o[f"P({r['map']})"] - r[f"P({r['map']})"]) >= 0.15):
                changes.append(f"{r['panel']}: {o['map']} {o[f'P({o['map']})']:.2f} → {r['map']} {r[f'P({r['map']})']:.2f}")
    out = {"generated": dt.datetime.now(tz).isoformat(timespec="minutes"), "counts": counts,
           "days": [{k: r[k] for k in ("day", "clearSkyIndex", "variability", "weight")} |
                    {"window": f"{dt.datetime.fromtimestamp(r['dataFrom'], tz):%H:%M}–{dt.datetime.fromtimestamp(r['dataTo'], tz):%H:%M}"}
                    for r in reports],
           "rows": rows,
           "shading": [{"panel": lab[e["serial"]], "serial4": e["serial"][-4:], "day": r["day"],
                        "from": f"{dt.datetime.fromtimestamp(e['from'], tz):%H:%M}", "to": f"{dt.datetime.fromtimestamp(e['to'], tz):%H:%M}",
                        "minRatio": e["minRatio"]} for r in reports for e in r["shading"]],
           "changes": changes}
    stamp = dt.datetime.now(tz).strftime("%Y-%m-%d")
    with open(os.path.join(args.out, f"report-{stamp}.json"), "w") as f:
        json.dump(out, f, indent=1)
    md = [f"# Panel orientation — {out['generated']}", "",
          f"Counts: S {counts['S']} (AR-01 4 + AR-02 3) · W {counts['W']} · E {counts['E']} · N {counts['N']}", "",
          "| day | window | clear-sky index | variability | weight |", "| --- | --- | --- | --- | --- |"]
    md += [f"| {d['day']} | {d['window']} | {d['clearSkyIndex']} | {d['variability']} | {d['weight']} |" for d in out["days"]]
    md += ["", "| panel | …serial | P(S) | P(W) | P(E) | P(N) | MAP | conf. | centroid | AM/PM | peak | app group |",
           "| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |"]
    md += [f"| {r['panel']} | {r['serial4']} | {r['P(S)']:.2f} | {r['P(W)']:.2f} | {r['P(E)']:.2f} | {r['P(N)']:.2f} | {r['map']} | "
           f"{r['confidence']} | {r['centroid']} | {r['amPm'] if r['amPm'] is not None else '—'} | {r['peak']} | {r['appGroup']} |" for r in rows]
    md += ["", "Shading events:" if out["shading"] else "Shading events: none"]
    md += [f"- {e['day']} {e['panel']} (…{e['serial4']}) {e['from']}–{e['to']}, down to {e['minRatio']:.0%} of model" for e in out["shading"]]
    md += ["", "Changes vs previous report:" if changes else "Changes vs previous report: none (or first report)"] + [f"- {c}" for c in changes]
    with open(os.path.join(args.out, f"report-{stamp}.md"), "w") as f:
        f.write("\n".join(md) + "\n")
    print("\n".join(md))


if __name__ == "__main__":
    main()
