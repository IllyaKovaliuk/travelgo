"""Covers for batch 2: Wikimedia Commons photos geotagged near the route
(high point first, then start and middle), free licences only (CC0, PD,
CC BY, CC BY-SA), landscape, >= 1600x900. Writes covers2.json with up to 6
ranked candidates per slug and a contact sheet per 20 routes for review.

usage: python3 covers2.py          -> candidates + contact sheets
       python3 covers2.py fetch    -> download chosen covers, crop 3:2, 1600 px"""
import html, io, json, math, os, re, sys, time, requests
from PIL import Image, ImageDraw
UA = {"User-Agent": "NomadSeedRoutes/1.0 (contact: illyakovaliuk@gmail.com)"}
API = "https://commons.wikimedia.org/w/api.php"
OK = re.compile(r"^(cc0|pd|public domain|cc[- ]by(-sa)?[- ]\d|cc[- ]by[- ]\d)", re.I)
BAD = re.compile(r"map|karte|mapa|карта|sign|schild|tabul|табли|logo|plan\b|diagram|profile|interior|innen|altar|statue|"
                 r"memorial|grave|cemetery|bus\b|train|zug|vlak|car\b|auto|portrait|selfie|people|wedding|panorama[-_ ]?\d{3}|"
                 r"hotel|restaurant|church|kirche|kostel|костел|церкв|chapel|kaple|station|bahnhof|museum|poster|stamp|coin|"
                 r"insect|flower|blume|květ|квіт|bird|vogel|mushroom|pilz|houba|гриб|beetle|butterfly", re.I)
OUT = "covers2"
os.makedirs(OUT, exist_ok=True)

def _get(params):
    for i in range(6):
        r = requests.get(API, params={"format": "json", **params}, headers=UA, timeout=60)
        if r.status_code == 200: time.sleep(0.5); return r.json()
        time.sleep(5 * (i + 1))
    raise RuntimeError(r.status_code)

def near(lat, lon, radius=8000):
    d = _get({"action": "query", "generator": "geosearch", "ggscoord": f"{lat}|{lon}", "ggsradius": radius,
              "ggsnamespace": 6, "ggslimit": 50, "prop": "imageinfo|coordinates",
              "iiprop": "url|extmetadata|size|mime", "iiurlwidth": 480})
    out = []
    for p in (d.get("query", {}).get("pages", {}) or {}).values():
        ii = (p.get("imageinfo") or [{}])[0]; md = ii.get("extmetadata", {})
        lic = md.get("LicenseShortName", {}).get("value", "").strip()
        if not OK.match(lic) or md.get("NonFree", {}).get("value") == "true": continue
        w, h = ii.get("width", 0), ii.get("height", 0)
        if w < 1600 or h < 900 or w / h < 1.25 or w / h > 2.2 or ii.get("mime") != "image/jpeg": continue
        if BAD.search(p["title"]) or BAD.search(re.sub(r"<[^>]+>", "", md.get("ImageDescription", {}).get("value", ""))[:300]): continue
        c = (p.get("coordinates") or [{}])[0]
        dist = math.hypot((c.get("lat", lat) - lat) * 111, (c.get("lon", lon) - lon) * 111 * math.cos(math.radians(lat)))
        author = html.unescape(re.sub(r"<[^>]+>", "", md.get("Artist", {}).get("value", ""))).strip()
        out.append({"title": p["title"], "license": lic, "author": author[:120] or "Unknown", "page": ii.get("descriptionurl"),
                    "file": ii.get("url"), "thumb": ii.get("thumburl"), "w": w, "h": h, "km": round(dist, 2)})
    return sorted(out, key=lambda x: x["km"])

def candidates(slug):
    d = json.load(open(f"out/{slug}.json")); tp = d["route"]["track_points"]
    src = json.load(open(f"out/{slug}.sources.json"))
    pts = [(p["lat"], p["lng"]) for p in tp]
    # high point: from the full line + elevation profile
    prof = d["route"]["elevation_profile"]; k = prof.index(max(prof)) if prof else 0
    hi = pts[min(len(pts) - 1, round(k * (len(pts) - 1) / max(1, len(prof) - 1)))]
    seen, res = set(), []
    for lat, lon in (hi, pts[len(pts) // 2], pts[0]):
        for x in near(lat, lon):
            if x["title"] not in seen: seen.add(x["title"]); res.append(x)
        if len(res) >= 6: break
    return res[:6]

def sheet(slugs, cands, n):
    W, H, cols = 240, 160, 6
    im = Image.new("RGB", (cols * W, len(slugs) * (H + 18)), "white"); dr = ImageDraw.Draw(im)
    for r, slug in enumerate(slugs):
        dr.text((4, r * (H + 18) + 2), f"{r}: {slug}", fill="black")
        for c, x in enumerate(cands.get(slug, [])[:cols]):
            p = os.path.join(OUT, "thumb_" + re.sub(r"\W", "_", x["title"])[:80] + ".jpg")
            if not os.path.exists(p):
                b = requests.get(x["thumb"], headers=UA, timeout=60).content; open(p, "wb").write(b); time.sleep(0.2)
            try:
                t = Image.open(p).convert("RGB"); t.thumbnail((W - 4, H - 4)); im.paste(t, (c * W + 2, r * (H + 18) + 16))
            except Exception: pass
    im.save(f"{OUT}/sheet_{n}.jpg", quality=80)

def fetch(choice):
    """choice: {slug: index or None}. Crops to 3:2 and writes covers2/<slug>.jpg"""
    cands = json.load(open("covers2.json")); picked = {}
    for slug, i in choice.items():
        if i is None: continue
        x = cands[slug][i]
        url = x["file"].split("?")[0]
        thumb = re.sub(r"/commons/(\w)/(\w\w)/([^/]+)$", r"/commons/thumb/\1/\2/\3/2400px-\3", url)
        r = requests.get(thumb, headers=UA, timeout=120)
        if r.status_code != 200: r = requests.get(url, headers=UA, timeout=120)
        im = Image.open(io.BytesIO(r.content)).convert("RGB")
        w, h = im.size; tw, th = (w, round(w * 2 / 3)) if w / h < 1.5 else (round(h * 1.5), h)
        l, t = (w - tw) // 2, (h - th) // 2
        im = im.crop((l, t, l + tw, t + th)).resize((1600, 1067), Image.LANCZOS)
        im.save(f"{OUT}/{slug}.jpg", quality=85, optimize=True); picked[slug] = x; time.sleep(0.5)
    json.dump(picked, open("covers2_picked.json", "w"), ensure_ascii=False, indent=1)
    print("covers:", len(picked))

if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "fetch":
        fetch(json.load(open("covers2_choice.json")))
    else:
        slugs = json.load(open("batch2.json")); cands = {}
        for s in slugs:
            cands[s] = candidates(s); print(s, len(cands[s]), flush=True)
        json.dump(cands, open("covers2.json", "w"), ensure_ascii=False, indent=1)
        for i in range(0, len(slugs), 20): sheet(slugs[i:i + 20], cands, i // 20)
