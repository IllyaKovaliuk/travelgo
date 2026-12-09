"""Find and build ~100 more curated day hikes from waymarked OSM hiking
relations. Same rules as the first 12: geometry only from real OSM ways,
elevation from a DEM, pins only from real OSM features near the track,
difficulty from tags + numbers, nothing invented in the text.

usage: python3 discover100.py            (resumable: built routes are cached in out/)
writes: batch2.json  (list of accepted slugs, region-interleaved)"""
import json, os, re, sys, traceback
from osm import query
from geo import hav
import build, classify

EXCLUDE = {8613461, 6747615}  # Lazeshchyna–Hoverla (track stops 230 m below the summit), Longs Peak (class 3, fatal falls)
EXISTING_RELATIONS = {10330801, 10355026, 8613349, 7622529, 1594931, 2442695, 177743, 6148296, 273702, 1730536}

# (label, bbox s,w,n,e, quota, extra route values)
REGIONS = [
    # ── Ukrainian Carpathians: 30 ──
    ("CHORNOHORA, UKRAINE",        (47.95, 24.20, 48.35, 24.90), 9),
    ("SVYDOVETS, UKRAINE",         (48.10, 23.90, 48.35, 24.35), 5),
    ("GORGANY, UKRAINE",           (48.30, 23.90, 48.75, 24.60), 5),
    ("BORZHAVA, UKRAINE",          (48.30, 22.60, 48.85, 23.60), 4),
    ("SKOLE BESKIDS, UKRAINE",     (48.85, 23.20, 49.20, 23.80), 4),
    ("MARMAROSH, UKRAINE",         (47.80, 24.30, 48.05, 25.20), 3),
    # ── Alps: 30 ──
    ("BERNESE OBERLAND, SWITZERLAND", (46.45, 7.70, 46.75, 8.20), 4),
    ("ZERMATT, SWITZERLAND",       (45.90, 7.60, 46.10, 7.90), 3),
    ("ENGADIN, SWITZERLAND",       (46.35, 9.70, 46.60, 10.10), 3),
    ("TYROL, AUSTRIA",             (46.95, 11.00, 47.30, 11.95), 4),
    ("SALZKAMMERGUT, AUSTRIA",     (47.50, 13.30, 47.80, 13.80), 3),
    ("DOLOMITES, ITALY",           (46.40, 11.60, 46.75, 12.30), 4),
    ("BERCHTESGADEN, GERMANY",     (47.50, 12.80, 47.70, 13.10), 3),
    ("JULIAN ALPS, SLOVENIA",      (46.25, 13.60, 46.50, 14.05), 3),
    ("CHAMONIX, FRANCE",           (45.80, 6.75, 46.05, 7.05), 3),
    # ── Rest of Europe: 20 ──
    ("HIGH TATRAS, SLOVAKIA",      (49.10, 19.90, 49.25, 20.35), 4),
    ("TATRAS, POLAND",             (49.20, 19.75, 49.30, 20.15), 3),
    ("SAXON SWITZERLAND, GERMANY", (50.85, 14.00, 51.00, 14.35), 3),
    ("KRKONOŠE, CZECHIA",          (50.65, 15.40, 50.80, 15.90), 3),
    ("LAKE DISTRICT, UK",          (54.35, -3.30, 54.65, -2.80), 3),
    ("PICOS DE EUROPA, SPAIN",     (43.10, -5.10, 43.30, -4.60), 2),
    ("SCOTTISH HIGHLANDS, UK",     (56.60, -5.30, 56.90, -4.80), 2),
    # ── United States: 20 ──
    ("YOSEMITE, CALIFORNIA",       (37.60, -119.75, 37.95, -119.30), 3),
    ("ZION, UTAH",                 (37.15, -113.10, 37.45, -112.85), 2),
    ("GRAND CANYON, ARIZONA",      (35.95, -112.30, 36.25, -111.90), 2),
    ("ROCKY MOUNTAINS, COLORADO",  (40.15, -105.85, 40.55, -105.50), 3),
    ("GLACIER NP, MONTANA",        (48.50, -114.10, 48.95, -113.40), 2),
    ("MOUNT RAINIER, WASHINGTON",  (46.70, -121.95, 47.00, -121.50), 2),
    ("GREAT SMOKY MOUNTAINS, TENNESSEE", (35.45, -83.80, 35.80, -83.10), 2),
    ("WHITE MOUNTAINS, NEW HAMPSHIRE",   (44.00, -71.60, 44.40, -71.10), 2),
    ("ACADIA, MAINE",              (44.25, -68.40, 44.45, -68.15), 2),
]

SKIP_NAME = re.compile(r"variant|varianta|alternat|spojk|connector|\blink\b|zubačk|zustieg|approach|access|přístup|"
                       r"\bski\b|nordic|winter|snowshoe|\bmtb\b|bike|radweg|cycl|velo|lehrpfad|naučn|educational|"
                       r"nature trail|stezka|школ|bus|kinder|family|barrierefrei|wheelchair|tour du|via alpina|"
                       r"e\d+\b|\bgr ?\d|international|європ|european|потребу|поновлен|needs|fixme|todo|unmarked|nicht markiert|neoznač", re.I)

def score(t):
    s = 0
    if t.get("wikidata") or t.get("wikipedia"): s += 3
    if t.get("osmc:symbol"): s += 2
    if t.get("operator"): s += 1
    if t.get("distance"): s += 1
    if t.get("description") or t.get("note"): s += 0
    if t.get("name:en"): s += 1
    if t.get("from") and t.get("to"): s += 1
    if t.get("network") in ("lwn", "rwn"): s += 1
    return s

def tag_km(t):
    try: return float(str(t.get("distance", "")).replace(",", ".").split()[0])
    except Exception: return None

def _wmt(path):
    """Waymarked Trails API (OSM-derived), cached; used when Overpass is down."""
    import hashlib, time, requests
    p = os.path.join("cache", "wmt_" + hashlib.sha1(path.encode()).hexdigest() + ".json")
    if os.path.exists(p): return json.load(open(p))
    for i in range(6):
        r = requests.get("https://hiking.waymarkedtrails.org/api/v1/" + path, headers={"User-Agent": "NomadSeedRoutes/1.0"}, timeout=60)
        if r.status_code == 200:
            d = r.json(); json.dump(d, open(p, "w")); time.sleep(0.3); return d
        time.sleep(5 * (i + 1))
    raise RuntimeError(f"waymarked {path}: {r.status_code}")

def _merc(lon, lat):
    import math
    return lon * 20037508.34 / 180, math.log(math.tan((90 + lat) * math.pi / 360)) * 6378137

def _unmerc(x, y):
    import math
    return math.degrees(2 * math.atan(math.exp(y / 6378137)) - math.pi / 2), x * 180 / 20037508.34

def wmt_elements(bbox):
    s, w, n, e = bbox
    a, b = _merc(w, s), _merc(e, n)
    els = []
    for group in ("LOC", "REG", "NAT"):
        lst = _wmt(f"list/by_area?bbox={a[0]:.0f},{a[1]:.0f},{b[0]:.0f},{b[1]:.0f}&limit=100&group={group}")["results"]
        for it in lst:
            if it.get("type") != "relation" or not it.get("name"): continue
            d = _wmt(f"details/relation/{it['id']}")
            bx = d.get("bbox")
            if not bx: continue
            la0, lo0 = _unmerc(bx[0], bx[1]); la1, lo1 = _unmerc(bx[2], bx[3])
            els.append({"id": it["id"], "tags": d.get("tags", {}), "bounds": {"minlat": la0, "minlon": lo0, "maxlat": la1, "maxlon": lo1}})
    return els

def candidates(bbox):
    s, w, n, e = bbox
    bb = f"({s},{w},{n},{e})"
    try:
        els = query(f'[out:json][timeout:120];relation["type"="route"]["route"~"^(hiking|foot)$"]["name"]{bb};out tags bb;', retries=2)["elements"]
    except RuntimeError:
        els = wmt_elements(bbox)
    out = []
    for el in els:
        t = el.get("tags", {}); b = el.get("bounds")
        if el["id"] in EXISTING_RELATIONS or el["id"] in EXCLUDE or not b or t.get("type") == "superroute": continue
        if SKIP_NAME.search(t.get("name", "") + " " + t.get("name:en", "")): continue
        if t.get("network") in ("iwn", "nwn") and (tag_km(t) or 99) > 30: continue
        diag = hav((b["minlat"], b["minlon"]), (b["maxlat"], b["maxlon"])) / 1000
        if not (0.8 <= diag <= 24): continue
        # whole route must sit inside the region box (no 200 km trails clipped by the bbox)
        if b["minlat"] < s - .05 or b["maxlat"] > n + .05 or b["minlon"] < w - .05 or b["maxlon"] > e + .05: continue
        km = tag_km(t)
        if km is not None and not (3 <= km <= 30): continue
        out.append((score(t), el["id"], t))
    out.sort(key=lambda x: (-x[0], x[1]))
    return out

def overlap(a, b, tol=60):
    """Share of a's sampled vertices within tol m of b."""
    sa = a[::max(1, len(a)//60)]; sb = b[::max(1, len(b)//400)]
    near = sum(1 for p in sa if min(hav(p, q) for q in sb) <= tol)
    return near / max(1, len(sa))

def existing_lines():
    lines = []
    for f in os.listdir("final"):
        d = json.load(open(os.path.join("final", f)))
        lines.append([(p["lat"], p["lng"]) for p in d["route"]["track_points"]])
    return lines

def main():
    groups = sys.argv[1:] or ["0-999"]
    lo, hi = map(int, groups[0].split("-"))
    regions = REGIONS[lo:hi + 1]
    tag = groups[0]
    accepted_by_region = {}
    taken_lines = existing_lines()
    for label, bbox, quota in regions:
        acc = []
        cands = None
        for attempt in range(3):
            try: cands = candidates(bbox); break
            except RuntimeError as ex:
                print(f"  candidates query failed ({attempt + 1}/3): {str(ex)[:80]}", flush=True)
                import time; time.sleep(120)
        if cands is None:
            print(f"## {label}: SKIPPED (Overpass unavailable)", flush=True); accepted_by_region[label] = []; continue
        print(f"\n## {label}: {len(cands)} candidates, quota {quota}", flush=True)
        for sc, rid, t in cands:
            if len(acc) >= quota: break
            slug = f"osm-{rid}"
            spec = {"slug": slug, "title": t.get("name"), "place": label, "mode": "foot", "relations": [rid],
                    "transport_label": "FOOT", "description": "", "_tags": t, "_score": sc}
            try:
                res, src = build.build(spec)
            except (classify.ValidationError, build.StitchError, RuntimeError, ValueError, KeyError, ZeroDivisionError) as ex:
                print(f"  skip {rid} {t.get('name')!r}: {str(ex)[:110]}", flush=True); continue
            except Exception as ex:
                print(f"  skip {rid} {t.get('name')!r}: {type(ex).__name__} {str(ex)[:100]}", flush=True); continue
            km = res["route"]["distance_km"]
            if not (3 <= km <= 30):
                print(f"  skip {rid} {t.get('name')!r}: {km} km out of range", flush=True); continue
            line = [(p["lat"], p["lng"]) for p in res["route"]["track_points"]]
            dup = next((i for i, l in enumerate(taken_lines) if overlap(line, l) > 0.6 or overlap(l, line) > 0.6), None)
            if dup is not None:
                print(f"  skip {rid} {t.get('name')!r}: duplicates an accepted route", flush=True); continue
            taken_lines.append(line)
            meta = {"rel_tags": t, "score": sc, "region": label}
            json.dump(meta, open(os.path.join("out", slug + ".meta.json"), "w"), ensure_ascii=False, indent=1)
            acc.append(slug)
            r = res["route"]
            print(f"  OK  {rid} {t.get('name')!r}: {km} km +{r['ascent_m']} m {r['difficulty']} pins={len(res['pois'])}", flush=True)
        accepted_by_region[label] = acc
        json.dump(accepted_by_region, open(f"batch2_regions_{tag}.json", "w"), ensure_ascii=False, indent=1)
    print(f"\nTOTAL {sum(len(v) for v in accepted_by_region.values())}", {k: len(v) for k, v in accepted_by_region.items()})

def merge():
    """Combine the per-group files, interleaving regions so the feed doesn't
    show nine Chornohora routes in a row."""
    import glob
    by = {}
    for f in sorted(glob.glob("batch2_regions_*.json")): by.update(json.load(open(f)))
    lists = [list(by.get(label, [])) for label, _, _ in REGIONS]
    order = []
    while any(lists):
        for l in lists:
            if l: order.append(l.pop(0))
    json.dump(order, open("batch2.json", "w"), indent=1)
    print(len(order), "routes in batch2.json")

if __name__ == "__main__":
    merge() if sys.argv[1:] == ["merge"] else main()
