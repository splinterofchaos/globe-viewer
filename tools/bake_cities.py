"""Turns Natural Earth's populated places into assets/cities.tsv.

    python tools/bake_cities.py [ne_10m_populated_places.geojson]

Run from the project's folder (`zig build cities` does). Without an argument
it reads static_assets/ne/ne_10m_populated_places.geojson.

One place a line, most important first: longitude, latitude, the least web
map zoom level at which Natural Earth's cartographers show it, what kind of
place it is (0 a national capital, 1 a state or province capital, 2 any
other), Natural Earth's code for its country (ADM0_A3), the population and
the name.
"""

import json
import sys

KINDS = {"Admin-0 capital": 0, "Admin-0 capital alt": 0, "Admin-1 capital": 1, "Admin-1 region capital": 1, "Admin-0 region capital": 1}
SKIPPED = {"Scientific station", "Historic place", "Meteorological Station"}

places = []
source = sys.argv[1] if len(sys.argv) > 1 else "static_assets/ne/ne_10m_populated_places.geojson"
for feature in json.load(open(source, encoding="utf-8"))["features"]:
    p = feature["properties"]
    if p["FEATURECLA"] in SKIPPED:
        continue
    lon, lat = feature["geometry"]["coordinates"]
    places.append((p["MIN_ZOOM"], KINDS.get(p["FEATURECLA"], 2), -p["POP_MAX"], lon, lat, p["ADM0_A3"], p["NAME"]))
places.sort()
with open("assets/cities.tsv", "w", encoding="utf-8", newline="\n") as out:
    for zoom, kind, population, lon, lat, country, name in places:
        out.write(f"{lon:.4f}\t{lat:.4f}\t{zoom}\t{kind}\t{country}\t{-population}\t{name}\n")
print(f"wrote assets/cities.tsv: {len(places)} cities and towns, from Natural Earth's populated places")
