#!/usr/bin/env python3
"""Build figures/data/tompkins_tracts_geo.json: Tompkins County, NY (36109) census tracts as SVG paths.

Geometry only. No number in this file is ever printed by a figure; the figures read every value
from neighborhood.json and use this file for tract outlines, keyed by GEOID.

Input: the Census cartographic boundary file (2023, 1:500,000, keyless), e.g.
  https://www2.census.gov/geo/tiger/GENZ2023/shp/cb_2023_36_tract_500k.zip
Download it into a NEW, EMPTY folder (it is untrusted data), run this script with `python -I`,
then delete the download:

  python -I figures/tools/build_tract_geo.py <path-to>/cb_2023_36_tract_500k.zip

Output: figures/data/tompkins_tracts_geo.json
  { source, vintage, county, n_tracts, viewBox: [w, h], tracts: [ {geoid, path, cx, cy} ] }
Coordinates are an equirectangular projection scaled by cos(mid latitude), y down, simplified
(Douglas-Peucker) and quantised to 0.1 unit in a viewBox 1000 units wide. cx, cy is a label point
(representative point inside the tract) in the same units.
"""
import json
import math
import os
import sys

import geopandas as gpd

COUNTY = "36109"
W = 1000.0        # viewBox width, units
TOL = 0.12        # simplification tolerance, viewBox units
Q = 10            # quantise to 1/Q unit
MAX_BYTES = 200 * 1024

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "data", "tompkins_tracts_geo.json")


def ring_path(coords, fx, fy):
    pts = []
    last = None
    for x, y in coords:
        p = (round(fx(x) * Q), round(fy(y) * Q))
        if p != last:
            pts.append(p)
            last = p
    if len(pts) > 1 and pts[0] == pts[-1]:
        pts.pop()
    if len(pts) < 3:
        return ""
    d = "M%s,%s" % (pts[0][0] / Q, pts[0][1] / Q)
    d += "".join("L%s,%s" % (x / Q, y / Q) for x, y in pts[1:])
    return d + "Z"


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    zip_path = os.path.abspath(sys.argv[1])
    gdf = gpd.read_file("zip://" + zip_path)
    gdf = gdf[gdf["GEOID"].str.startswith(COUNTY)].to_crs(4326)
    if gdf.empty:
        sys.exit("no tracts for county %s in %s" % (COUNTY, zip_path))
    gdf = gdf.sort_values("GEOID").reset_index(drop=True)

    minx, miny, maxx, maxy = gdf.total_bounds
    k = math.cos(math.radians((miny + maxy) / 2))
    scale = W / ((maxx - minx) * k)
    fx = lambda x: (x - minx) * k * scale
    fy = lambda y: (maxy - y) * scale
    H = (maxy - miny) * scale

    tol_deg = TOL / scale
    tracts = []
    for _, r in gdf.iterrows():
        g = r.geometry.simplify(tol_deg / max(k, 1e-9), preserve_topology=True)
        polys = list(g.geoms) if g.geom_type == "MultiPolygon" else [g]
        d = ""
        for p in polys:
            d += ring_path(p.exterior.coords, fx, fy)
            for hole in p.interiors:
                d += ring_path(hole.coords, fx, fy)
        c = r.geometry.representative_point()
        tracts.append({"geoid": r["GEOID"], "path": d,
                       "cx": round(fx(c.x), 1), "cy": round(fy(c.y), 1)})

    out = {
        "source": "US Census Bureau cartographic boundary file, census tracts, New York, 1:500,000",
        "vintage": 2023,
        "county": COUNTY,
        "n_tracts": len(tracts),
        "viewBox": [round(W, 1), round(H, 1)],
        "tracts": tracts,
    }
    txt = json.dumps(out, separators=(",", ":"))
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w", encoding="utf-8") as f:
        f.write(txt)
    print("wrote %s: %d tracts, %d bytes" % (os.path.normpath(OUT), len(tracts), len(txt.encode())))
    if len(txt.encode()) > MAX_BYTES:
        sys.exit("over %d bytes: raise TOL" % MAX_BYTES)


if __name__ == "__main__":
    main()
