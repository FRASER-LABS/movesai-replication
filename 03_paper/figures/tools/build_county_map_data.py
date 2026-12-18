#!/usr/bin/env python3
"""Build figures/data/county_map_2025.json for the county CO2e map (standard library only).

Inputs
  - county geometry: --geo or CAT_COUNTY_GEOJSON
    (Census 2010-vintage cartographic boundaries; GeoJSON properties carry
    CENSUSAREA = land area in square miles)
  - county values: the published snapshot object (counties[].geoid, emissions in
    US tons per year) fetched from --snapshot-url or CAT_SNAPSHOT_URL.

Also written: "states" (one outline path per state, the union of its simplified county
polygons) and "nation" (one outline path per region: lower 48, Alaska, Hawaii, Puerto Rico),
so the page can stroke state borders and the national edge without double-drawing.

Output: counties pre-projected to an Albers USA-style layout (lower 48 conic, Alaska,
Hawaii and Puerto Rico as insets), simplified and quantised, as SVG path strings in a 1000-unit
wide viewBox. Per county: geoid, name, land area (sq mi), emissions (US tons).
The page computes density and classes (like the app) from these numbers.

Geometry/vintage gaps (3,225 snapshot counties vs 3,221 polygons):
  02270 Wade Hampton  -> drawn for 02158 Kusilvak (renamed, same territory)
  46113 Shannon       -> drawn for 46102 Oglala Lakota (renamed, same territory)
  02261 Valdez-Cordova-> split in 2019 into 02063 Chugach + 02066 Copper River;
                         no split geometry is available, so one polygon is drawn and
                         coloured by the pooled value (sum of both emissions / its area).
"""
import json, math, re, sys, urllib.request, datetime, os
from shapely.geometry import Polygon
from shapely.ops import unary_union

# Inputs are arguments (or environment variables); no machine path and no run id lives in this file.
#   --geo / CAT_COUNTY_GEOJSON      path to the county GeoJSON file
#   --snapshot-url / CAT_SNAPSHOT_URL   URL of the published county snapshot JSON (co2e/2025.json)
import argparse
_ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
_ap.add_argument("--geo", default=os.environ.get("CAT_COUNTY_GEOJSON"), help="county GeoJSON path")
_ap.add_argument("--snapshot-url", default=os.environ.get("CAT_SNAPSHOT_URL"), help="county snapshot URL")
_args = _ap.parse_args()
if not _args.geo or not _args.snapshot_url:
    _ap.error("give --geo and --snapshot-url (or set CAT_COUNTY_GEOJSON and CAT_SNAPSHOT_URL)")
GEO = _args.geo
URL = _args.snapshot_url
# sidecar provenance only (not shown in the paper): the snapshot id is read from the URL
_m = re.search(r"/snapshots/([^/]+)/", URL)
FP = _m.group(1) if _m else "unknown"
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "data", "county_map_2025.json")

W = 1000.0          # viewBox width units
BUF = 6             # closing buffer for outline dissolve, 1/Q units (0.6 viewBox units)
TOL = 0.15          # Douglas-Peucker tolerance, viewBox units
Q = 10              # quantise to 1/Q unit

RAD = math.pi / 180


def albers(lon0, lat0, lat1, lat2):
    n = (math.sin(lat1 * RAD) + math.sin(lat2 * RAD)) / 2
    c = math.cos(lat1 * RAD) ** 2 + 2 * n * math.sin(lat1 * RAD)
    rho0 = math.sqrt(c - 2 * n * math.sin(lat0 * RAD)) / n

    def f(lon, lat):
        rho = math.sqrt(c - 2 * n * math.sin(lat * RAD)) / n
        th = n * (lon - lon0) * RAD
        return rho * math.sin(th), -(rho0 - rho * math.cos(th))   # y down
    return f


P48 = albers(-96, 38, 29.5, 45.5)
PAK = albers(-154, 50, 55, 65)
PHI = albers(-157, 3, 8, 18)


def rings_of(geom):
    if geom["type"] == "Polygon":
        return geom["coordinates"]
    out = []
    for poly in geom["coordinates"]:
        out.extend(poly)
    return out


def dp(pts, tol):
    if len(pts) < 3:
        return pts
    keep = [False] * len(pts)
    keep[0] = keep[-1] = True
    stack = [(0, len(pts) - 1)]
    while stack:
        a, b = stack.pop()
        ax, ay = pts[a]; bx, by = pts[b]
        dx, dy = bx - ax, by - ay
        d2 = dx * dx + dy * dy
        best, bi = -1, -1
        for i in range(a + 1, b):
            px, py = pts[i]
            if d2 == 0:
                d = math.hypot(px - ax, py - ay)
            else:
                t = max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / d2))
                d = math.hypot(px - ax - t * dx, py - ay - t * dy)
            if d > best:
                best, bi = d, i
        if best > tol:
            keep[bi] = True
            stack.append((a, bi)); stack.append((bi, b))
    return [p for p, k in zip(pts, keep) if k]


def ring_area(r):
    s = 0
    for i in range(len(r)):
        x1, y1 = r[i]; x2, y2 = r[(i + 1) % len(r)]
        s += x1 * y2 - x2 * y1
    return abs(s) / 2


def main():
    geo = json.load(open(GEO))
    snap = json.loads(urllib.request.urlopen(URL, timeout=60).read())
    vals = {c["geoid"]: c["emissions"] for c in snap["counties"]}
    vmts = {c["geoid"]: c["vmt"] for c in snap["counties"]}

    # project every ring in raw (unscaled) coordinates, per region
    feats = {}
    for f in geo["features"]:
        p = f["properties"]
        gid = p["STATE"] + p["COUNTY"]
        st = p["STATE"]
        if gid not in vals and gid not in ("02261", "02270", "46113") and st != "72":
            continue   # not in the snapshot (other territories)
        proj = P48
        if st == "02":
            proj = PAK
        elif st == "15":
            proj = PHI
        rr = []
        for ring in rings_of(f["geometry"]):
            pts = []
            if st == "15" and sum(c[0] for c in ring) / len(ring) < -161:
                continue   # Northwestern Hawaiian Islands (Honolulu County): outside the inset
            for lon, lat in ring:
                if st == "02" and lon > 0:
                    lon -= 360
                pts.append(proj(lon, lat))
            rr.append(pts)
        feats[gid] = {"name": p["NAME"], "area": p["CENSUSAREA"], "st": st, "rings": rr}

    def bbox(ids):
        xs = [x for g in ids for r in feats[g]["rings"] for x, _ in r]
        ys = [y for g in ids for r in feats[g]["rings"] for _, y in r]
        return min(xs), min(ys), max(xs), max(ys)

    ids48 = [g for g, v in feats.items() if v["st"] not in ("02", "15", "72")]
    idspr = [g for g, v in feats.items() if v["st"] == "72"]
    idsak = [g for g, v in feats.items() if v["st"] == "02"]
    idshi = [g for g, v in feats.items() if v["st"] == "15"]
    x0, y0, x1, y1 = bbox(ids48)
    S = W / (x1 - x0)
    H48 = (y1 - y0) * S
    # inset scales: Alaska 0.35 of the lower-48 scale, Hawaii 1.0
    ax0, ay0, ax1, ay1 = bbox(idsak)
    hx0, hy0, hx1, hy1 = bbox(idshi)
    px0, py0, px1, py1 = bbox(idspr)
    SPR = S * 1.6
    SAK = S * 0.28
    SHI = S * 1.5            # Hawaii enlarged so the islands are visible
    aw, ah = (ax1 - ax0) * SAK, (ay1 - ay0) * SAK
    hw, hh = (hx1 - hx0) * SHI, (hy1 - hy0) * SHI
    # Alaska and Hawaii sit lower-left, in the clear space under the Pacific coast and
    # the Southwest (west of Texas); Puerto Rico stays lower-right under Florida.
    ak_top = 0.86 * H48
    ak_bot = ak_top + ah
    hi_top = 1.0 * H48                      # Hawaii wholly below the Texas coast
    pr_top = H48 + 0.02 * W
    placements = {
        "48": (-x0 * S, -y0 * S, S),
        "02": (0.012 * W - ax0 * SAK, ak_top - ay0 * SAK, SAK),
        "15": (0.24 * W - hx0 * SHI, hi_top - hy0 * SHI, SHI),
        "72": (0.84 * W - px0 * SPR, pr_top - py0 * SPR, SPR),
    }
    total_h = max(ak_bot, hi_top + hh, pr_top + (py1 - py0) * SPR) + 0.01 * W

    def place(gid):
        st = feats[gid]["st"]
        key = st if st in ("02", "15", "72") else "48"
        ox, oy, sc = placements[key]
        out = []
        for ring in feats[gid]["rings"]:
            out.append([(x * sc + ox, y * sc + oy) for x, y in ring])
        return out

    def simp(rings):
        """Simplified, quantised rings (1/Q units) exactly as drawn."""
        rings = [r[:-1] if len(r) > 1 and r[0] == r[-1] else r for r in rings]
        biggest = max(rings, key=ring_area)
        res = []
        for r in rings:
            if r is not biggest and ring_area(r) < 0.4:
                continue
            s = dp(r + [r[0]], TOL)[:-1]
            if len(s) < 3:
                s = r[: max(3, len(s))]
            res.append([(round(x * Q), round(y * Q)) for x, y in s])
        return res

    def path_of_rings(qrings):
        parts = []
        for q in qrings:
            d = "M%d %d" % q[0]
            px, py = q[0]
            seg = []
            for x, y in q[1:]:
                seg.append("%d %d" % (x - px, y - py)); px, py = x, y
            parts.append(d + "l" + " ".join(seg).replace(" -", "-") + "z")
        return "".join(parts)

    def to_path(rings):
        return path_of_rings(simp(rings))

    cpolys = {}    # county geoid -> list of shapely polygons (drawn geometry)
    polys = {}     # state or region key -> list of shapely polygons (drawn geometry)

    def outline_path(geoms):
        """Dissolve polygons; close simplification slivers; return one path of all rings."""
        u = unary_union(geoms).buffer(BUF, join_style=2).buffer(-BUF, join_style=2)
        u = u.simplify(0.5)
        gs = list(u.geoms) if u.geom_type == "MultiPolygon" else [u]
        rings = []
        for g in gs:
            if g.area < 40:       # drop specks (1/Q units squared)
                continue
            for r in [g.exterior] + list(g.interiors):
                pts = [(round(x), round(y)) for x, y in list(r.coords)[:-1]]
                if len(pts) >= 3:
                    rings.append(pts)
        return path_of_rings(rings)

    alias = {"02158": "02270", "46102": "46113"}   # snapshot geoid -> geometry geoid
    out = []

    def collect(gid, gg):
        for q in simp(place(gg)):
            if len(q) >= 3:
                pg = Polygon(q)
                if not pg.is_valid:
                    pg = pg.buffer(0)
                polys.setdefault(gid[:2], []).append(pg)
                cpolys.setdefault(gid, []).append(pg)

    # pooled Valdez-Cordova
    vc_ids = ["02063", "02066"]
    for gid, v in sorted(vals.items()):
        if gid in vc_ids:
            continue
        gg = alias.get(gid, gid)
        if gg not in feats:
            raise SystemExit("no geometry for " + gid)
        out.append({"geoid": gid, "name": feats[gg]["name"], "area": feats[gg]["area"],
                    "emissions": v, "vmt": vmts[gid], "d": to_path(place(gg))})
        collect(gid, gg)
    # Puerto Rico: not supported by MOVESAI (no stored numbers); drawn on the map with no value, never 0.
    for gid in sorted(g for g in feats if g.startswith("72") and g not in vals):
        out.append({"geoid": gid, "name": feats[gid]["name"], "area": feats[gid]["area"],
                    "emissions": None, "vmt": None, "not_supported": True, "d": to_path(place(gid))})
        collect(gid, gid)
    vc = feats["02261"]
    out.append({"geoid": "02261", "name": "Valdez-Cordova (Chugach + Copper River)",
                "covers": vc_ids, "area": vc["area"],
                "emissions": sum(vals[g] for g in vc_ids), "vmt": sum(vmts[g] for g in vc_ids),
                "parts": [{"geoid": g, "emissions": vals[g], "vmt": vmts[g]} for g in vc_ids],
                "d": to_path(place("02261"))})
    collect("02261", "02261")
    out.sort(key=lambda c: c["geoid"])

    states = [{"state": st, "d": outline_path(g)} for st, g in sorted(polys.items())]
    region_of = lambda st: st if st in ("02", "15", "72") else "48"
    regions = {}
    for st, g in polys.items():
        regions.setdefault(region_of(st), []).extend(g)
    nation = [{"region": k, "d": outline_path(g)} for k, g in sorted(regions.items())]

    # ---- emissions per vehicle-mile (grams per mile; 1 US ton = 907,184.74 g) ----
    G = 907184.74
    rates = sorted(vals[g] / vmts[g] * G for g in vals)       # every snapshot county, unpooled
    n = len(rates)
    q = lambda p: rates[int(math.floor(n * p))]                # nearest rank, as the app's quantiles
    def agg(key, label, gids, d):
        e = sum(vals[g] for g in gids); m = sum(vmts[g] for g in gids)
        return {"key": key, "label": label, "geoids": gids, "n": len(gids), "emissions": e, "vmt": m,
                "rate_g_per_mi": e / m * G, "d": d}
    nyc = ["36005", "36047", "36061", "36081", "36085"]
    tx = sorted(g for g in vals if g.startswith("48"))
    highlights = [
        agg("tompkins", "Tompkins County, NY", ["36109"], path_of_rings(
            [[(round(x), round(y)) for x, y in list(pg.exterior.coords)[:-1]] for pg in cpolys["36109"]])),
        agg("nyc", "New York City", nyc, outline_path([p for g in nyc for p in cpolys[g]])),
        agg("texas", "Texas", tx, outline_path(polys["48"])),
    ]
    stats = {"unit": "g/mi", "g_per_us_ton": G, "n": n,
             "national_rate_g_per_mi": sum(vals.values()) / sum(vmts.values()) * G,
             "p_lo": 0.05, "p_hi": 0.95, "min": rates[0], "p05": q(0.05), "p50": q(0.50), "p95": q(0.95), "max": rates[-1],
             "quantile_rule": "sorted county rates, element floor(n*p)",
             "aggregate_rule": "sum of emissions / sum of vmt, never a mean of county rates"}

    data = {
        "_meta": {
            "fingerprint": FP, "url": URL, "year": snap.get("year"),
            "pollutant": snap.get("pollutantKey"), "emissions_unit": "US tons per year", "vmt_unit": "vehicle-miles per year",
            "area_unit": "square miles (land), Census CENSUSAREA from the geometry file",
            "geometry_source": os.path.basename(GEO),
            "n_snapshot_counties": len(vals),
            "n_paths": len(out),
            "built_utc": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "notes": ["02158 and 46102 drawn with the geometry of their pre-rename codes 02270 and 46113",
                      "02063 and 02066 are drawn as one polygon (02261) coloured by pooled emissions / area"],
        },
        "viewBox": [0, 0, round(W * Q), round(total_h * Q)],   # path coordinates are in 1/Q units
        "counties": out,
        "states": states,
        "nation": nation,
        "highlights": highlights,
        "stats": stats,
    }
    with open(OUT, "w") as fh:
        json.dump(data, fh, separators=(",", ":"))
    meta = {"source_repo_path": "figures/tools/build_county_map_data.py", "source_git_commit": "n/a (built from public URLs)",
            "snapshot_fingerprint": FP, "synced_utc": data["_meta"]["built_utc"]}
    with open(OUT + ".meta.json", "w") as fh:
        json.dump(meta, fh, indent=1)
    print("wrote", OUT, os.path.getsize(OUT), "bytes;", len(out), "paths;", len(vals), "snapshot counties")


if __name__ == "__main__":
    main()
