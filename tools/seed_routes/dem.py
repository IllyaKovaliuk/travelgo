"""Elevation from Mapbox Terrain-RGB tiles (zoom 13), cached on disk."""
import json, os, hashlib, time, requests
from geo import resample, cumdist, hav

CACHE = os.path.join(os.path.dirname(__file__), "cache")

TOKEN = None
Z = 13   # ~13 m/px at 47°N — finer than the old 90 m grid

def _token():
    global TOKEN
    if TOKEN is None:
        import re
        y = open(os.path.join(os.path.dirname(__file__), "../../NomadTerminal/project.yml")).read()
        TOKEN = re.search(r'MBXAccessToken: "([^"]+)"', y).group(1)
    return TOKEN

_tiles = {}
def _tile(x, y):
    from PIL import Image
    if (x, y) in _tiles: return _tiles[(x, y)]
    path = os.path.join(CACHE, f"trgb_{Z}_{x}_{y}.png")
    if not os.path.exists(path):
        url = f"https://api.mapbox.com/v4/mapbox.terrain-rgb/{Z}/{x}/{y}.pngraw?access_token={_token()}"
        for attempt in range(6):
            r = requests.get(url, headers={"User-Agent": "NomadSeedRoutes/1.0"}, timeout=60)
            if r.status_code == 200: open(path, "wb").write(r.content); break
            time.sleep(3*(attempt+1))
        else: raise RuntimeError(f"terrain tile {x},{y}: {r.status_code}")
    im = Image.open(path).convert("RGB"); _tiles[(x, y)] = im
    return im

def elevations(points):
    """Mapbox Terrain-RGB (commercial use allowed under the Mapbox account),
    bilinear sample per point."""
    import math
    out = []
    n = 2 ** Z
    for lat, lon in points:
        fx = (lon + 180) / 360 * n * 256
        fy = (1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * n * 256
        def h(px, py):
            im = _tile(int(px // 256), int(py // 256))
            r, g, b = im.getpixel((int(px % 256), int(py % 256)))
            return -10000 + (r * 65536 + g * 256 + b) * 0.1
        x0, y0 = math.floor(fx - .5), math.floor(fy - .5); tx, ty = fx - .5 - x0, fy - .5 - y0
        v = (h(x0, y0)*(1-tx)*(1-ty) + h(x0+1, y0)*tx*(1-ty) + h(x0, y0+1)*(1-tx)*ty + h(x0+1, y0+1)*tx*ty)
        out.append(v)
    return out

def profile(line, step_m=100.0):
    from geo import length
    step_m = max(step_m, length(line)/1500)
    pts = resample(line, step_m)
    el = elevations(pts)
    # light smoothing (3-pt moving avg) — DEM is 90 m grid, so single-sample noise is expected
    sm = [el[0]] + [(el[i-1]+el[i]+el[i+1])/3 for i in range(1, len(el)-1)] + [el[-1]]
    asc = desc = 0.0; ref = sm[0]
    TH = 8.0   # hysteresis (m): ignore wiggles below DEM noise
    for e in sm[1:]:
        if e - ref >= TH: asc += e - ref; ref = e
        elif ref - e >= TH: desc += ref - e; ref = e
    return {"pts": pts, "elev": sm, "ascent": asc, "descent": desc, "high": max(sm), "low": min(sm)}
