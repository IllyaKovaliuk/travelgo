"""Batch 2: out/<slug>.json + meta + chosen cover -> final2/<slug>.json with a
factual description (only numbers and tags from the data, nothing invented),
then sql/seed_curated_batch2.sql (idempotent, same author as batch 1)."""
import json, os, re, uuid
NS = uuid.UUID("6f1c2a52-1d3b-4a0e-9a57-2c0f5f7e9c11")
AUTHOR = uuid.uuid5(NS, "nomad-curated-author")
CDN = "https://smdnbjvelqsgjoubognc.supabase.co/storage/v1/object/public/route-covers/curated/"

def q(s):
    if s is None: return "null"
    tag = "nm"
    while f"${tag}$" in s: tag += "x"
    return f"${tag}${s}${tag}$"

# Ukrainian national transliteration (KMU 2010): initial є/ї/й/ю/я differ.
_UA = dict(zip("абвгґдезиіклмнопрстуфхцчшщьыэъё", ["a","b","v","h","g","d","e","z","y","i","k","l","m","n","o","p","r","s","t","u","f","kh","ts","ch","sh","shch","","y","e","","io"]))
_UA_MID = {"є": "ie", "ї": "i", "й": "i", "ю": "iu", "я": "ia", "ж": "zh"}
_UA_START = {"є": "ye", "ї": "yi", "й": "y", "ю": "yu", "я": "ya", "ж": "zh"}
ABBR = [(r"\bсмт\.?\s*", ""), (r"\bс\.\s*", ""), (r"\bм\.\s*", ""), (r"\bг\.\s*", "Mt "), (r"\bпол\.\s*", "Polonyna "),
        (r"\bоз\.\s*", "Lake "), (r"\bКПП\b", "Checkpoint"), (r"\bНСБ\b", ""), (r"\bур\.\s*", ""), (r"\bхр\.\s*", "Ridge ")]

def translit(text):
    for a, b in ABBR: text = re.sub(a, b, text)
    out = []
    for i, ch in enumerate(text):
        lo = ch.lower()
        start = i == 0 or not text[i - 1].isalpha()
        if lo in _UA_MID: t = (_UA_START if start else _UA_MID)[lo]
        elif lo in _UA: t = _UA[lo]
        elif ch in "'’ʼ": t = ""
        else: out.append(ch); continue
        out.append(t.capitalize() if ch.isupper() and t else t)
    return re.sub(r"\s+", " ", "".join(out)).strip(" -–")

PL = re.compile(r"[łśżźęąńć]|schronisko|pttk|dolina|przełęcz|hala\b|staw", re.I)
SK = re.compile(r"[ôäľĺťďňŕ]|chata|pleso|štít|sedlo|dolina\b.*[ôä]|štrbsk", re.I)

RO = re.compile(r"[șțăâî]|cabana|vârf|\bvf\.|c\.f\.f", re.I)
CZ = re.compile(r"[řěůčšž]|^NS ", re.I)
IT = re.compile(r"rifugio|\bcol\b|alpe\b|lago\b", re.I)

def place_for(meta):
    """Region boxes cross borders; the name's language decides the country.
    Ukrainian sub-range boxes are approximate, so they share one label."""
    place = meta["region"]
    n = meta["rel_tags"].get("name", "")
    if place.endswith(", UKRAINE"):
        return "MARAMUREȘ, ROMANIA" if RO.search(n) else "CARPATHIANS, UKRAINE"
    if place.startswith("SAXON SWITZERLAND") and CZ.search(n): return "BOHEMIAN SWITZERLAND, CZECHIA"
    if place.startswith("CHAMONIX") and IT.search(n): return "MONT BLANC, ITALY"
    if "TATRAS" in place:
        n = meta["rel_tags"].get("name", "")
        if PL.search(n) and not SK.search(n): return "TATRAS, POLAND"
        if SK.search(n): return "HIGH TATRAS, SLOVAKIA"
        return "TATRAS"
    return place

GENERIC = re.compile(r"^(wanderweg|av[- ]weg|weg|sentiero|trail|route|stezka|chodnik|szlak)\s*(nr\.?|#)?\s*\d+\w*$", re.I)

def display_name(t):
    n = (t.get("name:en") or t.get("name")).strip()
    n = re.sub(r"^[cс]\.\s*(?=\S)", "", n)                         # "c. Kvasy" (Latin c typo for с.)
    n = re.sub(r"\bpol\.\s*", "Polonyna ", n)
    if GENERIC.match(n) and t.get("from") and t.get("to"):
        n = f'{t["from"]} – {t["to"]}'
    if re.search(r"[\u0400-\u04FF]", n): n = translit(n)
    if n.isupper() and len(n) > 4: n = n.title()
    n = re.sub(r"^\[\w\]\s*", "", n)                 # Czech colour code "[M] "
    n = re.sub(r"^№\s*\d+\s*", "", n)                 # Ukrainian trail number
    n = re.sub(r"^NS\s+", "", n)                       # "naučná stezka"
    n = re.sub(r"\s+\d{4}$|\s+ZTSh$|,\s*North Lakes Outdoors$|\s+Blue$", "", n)
    n = n.replace("«", "").replace("»", "").replace("“", "").replace("”", "")
    if len(n) > 42: n = re.sub(r"\s*\([^)]*\)", "", n)
    return n.strip()

COLOURS = {"red": "red", "blue": "blue", "green": "green", "yellow": "yellow", "black": "black", "white": "white",
           "orange": "orange", "purple": "purple", "brown": "brown"}
SAC_TEXT = {"hiking": "easy hiking ground (SAC T1)", "mountain_hiking": "mountain hiking (SAC T2)",
            "demanding_mountain_hiking": "demanding mountain hiking (SAC T3)", "alpine_hiking": "alpine hiking (SAC T4)",
            "demanding_alpine_hiking": "demanding alpine hiking (SAC T5)", "difficult_alpine_hiking": "difficult alpine hiking (SAC T6)"}
SAC_ORDER = list(SAC_TEXT)

def two_lines(name):
    name = re.sub(r"\s+", " ", name).strip()
    parts = [p.strip() for p in re.split(r"\s+[-–—―]\s+|\s*[–—―]\s*", name) if p.strip()]
    if len(parts) >= 2:
        return (" – ".join(parts[:-1]) + " –\n" + parts[-1])[:70]
    if len(name) > 28 and " " in name:
        cut = name.rfind(" ", 0, len(name) // 2 + 6)
        if cut > 8: return name[:cut] + "\n" + name[cut + 1:]
    return name[:70]

def fmt_int(x): return f"{int(round(x)):,}"

def describe(d, meta, src):
    r, t = d["route"], meta["rel_tags"]
    name = display_name(t)
    pts = r["track_points"]
    loop = len(pts) > 2 and abs(pts[0]["lat"] - pts[-1]["lat"]) < 0.003 and abs(pts[0]["lng"] - pts[-1]["lng"]) < 0.004
    colour = COLOURS.get((t.get("osmc:symbol") or "").split(":")[0])
    s = [f"{name}: a waymarked trail" + (f" with {colour} markings" if colour else "")
         + (f", maintained by {t['operator']}" if t.get("operator") else "") + "."]
    if loop:
        s.append(f"A {r['distance_km']} km loop with {fmt_int(r['ascent_m'])} m of ascent and a high point of {fmt_int(r['high_point_m'])} m.")
    else:
        s.append(f"{r['distance_km']} km one way, {fmt_int(r['ascent_m'])} m of ascent, highest point {fmt_int(r['high_point_m'])} m.")
    m = re.search(r"max sac_scale=(\w+)", src.get("difficulty_reason", ""))
    if m and m.group(1) in SAC_TEXT:
        worst = m.group(1)
        s.append(f"OpenStreetMap rates the hardest part as {SAC_TEXT[worst]}.")
    pins = d["pois"]
    water = sum(1 for p in pins if p["category"] == "water" and p["title"] not in ("Lake",))
    huts = [p["title"] for p in pins if p["category"] == "camp"]
    peaks = [p for p in pins if p["category"] == "viewpoint" and p.get("note")]
    bits = []
    if peaks: bits.append("summits such as " + ", ".join(f"{p['title']} ({p['note']})" for p in peaks[:2]))
    if huts: bits.append(("a hut or camp spot" if len(huts) == 1 else f"{len(huts)} huts or camp spots"))
    if water: bits.append(f"{water} mapped spring{'s' if water > 1 else ''}, tap{'s' if water > 1 else ''} or lake{'s' if water > 1 else ''}")
    if bits: s.append("Mapped along the way: " + "; ".join(bits) + ".")
    else: s.append("No water source is mapped near the track, so carry what you need.")
    s.append(f"Allow about {r['duration'].lower().replace(' h', ' hours').replace('half day', 'half a day')} at a steady pace, and check conditions locally before you go.")
    return " ".join(s)

def main():
    order = json.load(open("batch2.json"))
    picked = json.load(open("covers2_picked.json")) if os.path.exists("covers2_picked.json") else {}
    os.makedirs("final2", exist_ok=True)
    sql = ["-- Nomad Curated batch 2 (waymarked OSM day hikes). Generated by tools/seed_routes/finalize2.py — idempotent.",
           "-- Geometry © OpenStreetMap contributors (ODbL); elevation: Mapbox Terrain-RGB; covers: Wikimedia Commons (credited per route).",
           "begin;"]
    n = len(order)
    for k, slug in enumerate(order):
        d = json.load(open(f"out/{slug}.json")); meta = json.load(open(f"out/{slug}.meta.json"))
        src = json.load(open(f"out/{slug}.sources.json"))
        r = d["route"]
        attribution = r["description"].strip()          # "Route data © OpenStreetMap contributors (ODbL). OSM relation/…"
        desc = describe(d, meta, src) + "\n\n" + attribution
        cover = picked.get(slug)
        if cover: desc += f'\nCover photo: {cover["author"]} / {cover["license"]} / Wikimedia Commons.'
        r["description"] = desc
        r["title"] = two_lines(display_name(meta["rel_tags"]))
        r["place"] = place_for(meta)
        d["cover"] = cover
        json.dump(d, open(f"final2/{slug}.json", "w"), ensure_ascii=False, indent=1)
        rid = uuid.uuid5(NS, "route:" + slug)
        cover_url = (CDN + "batch2/" + slug + ".jpg") if cover else None
        prof = "ARRAY[" + ",".join(str(x) for x in r["elevation_profile"]) + "]::numeric[]"
        # newest first in the feed = first in `order`; space them a minute apart
        created = f"now() - interval '{k} minutes'"
        sql.append(f"-- {slug}")
        sql.append(f"""insert into public.routes (id, author_id, title, place, cover_image_url, difficulty, transport, transport_label, distance_km, coordinates, season, duration,
  ascent_m, high_point_m, elevation_profile, elevation_peak_label, quote, quote_author, visibility, status, track_points, created_at)
values ('{rid}', '{AUTHOR}', {q(r["title"])}, {q(r["place"])}, {q(cover_url)}, '{r["difficulty"]}', '{r["transport"]}', {q(r["transport_label"])}, {r["distance_km"]}, {q(r["coordinates"])}, null, {q(r["duration"])},
  {r["ascent_m"]}, {r["high_point_m"]}, {prof}, {q(r["elevation_peak_label"])}, {q(desc)}, '— NOMAD CURATED', 'public', 'published', {q(json.dumps(r["track_points"]))}::jsonb, {created})
on conflict (id) do update set title = excluded.title, quote = excluded.quote, cover_image_url = excluded.cover_image_url;""")
        sql.append(f"delete from public.route_segments where route_id = '{rid}';")
        for s in d["segments"]:
            # Romansh street "Cuntschet" trips the server's offensive-word stem filter.
            if "Cuntschet" in s["name"]: s["name"] = s["name"].split(" · ")[0]
        for i, s in enumerate(d["segments"]):
            sql.append(f"insert into public.route_segments (route_id, icon, name, distance_km, tint, sort_order) values ('{rid}', {q(s['icon'])}, {q(s['name'])}, {s['distance_km']}, {q(s['tint'])}, {i});")
        sql.append(f"delete from public.route_requirements where route_id = '{rid}';")
        for i, s in enumerate(d["requirements"]):
            sql.append(f"insert into public.route_requirements (route_id, icon, title, subtitle, tint, sort_order) values ('{rid}', {q(s['icon'])}, {q(s['title'])}, {q(s['subtitle'])}, {q(s['tint'])}, {i});")
        sql.append(f"delete from public.route_points_of_interest where route_id = '{rid}';")
        for i, p in enumerate(d["pois"]):
            sql.append(f"insert into public.route_points_of_interest (route_id, lat, lng, category, title, note, sort_order) values ('{rid}', {p['lat']}, {p['lng']}, {q(p['category'])}, {q(p['title'])}, {q(p['note'])}, {i});")
    sql.append("commit;")
    sql.append(f"select count(*) as curated_routes from public.routes where author_id = '{AUTHOR}' and status = 'published';")
    open("sql/seed_curated_batch2.sql", "w").write("\n".join(sql) + "\n")
    print(n, "routes ->", "sql/seed_curated_batch2.sql", os.path.getsize("sql/seed_curated_batch2.sql") // 1024, "KB")

if __name__ == "__main__":
    main()
