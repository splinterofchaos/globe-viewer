"""Builds assets/heights.png, the height map the globe's shape and lighting are made from.

Source: the "Terrain Tiles" open data set (Mapzen/Tilezen's blend of SRTM,
GMTED, ETOPO1 and others; land heights and sea-floor depths), in its
"terrarium" PNG form:

    https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{zoom}/{x}/{y}.png

Run it from the project's folder, with no arguments (`zig build heights`
does the same):

    python tools/bake_heights.py

It first downloads every tile of zoom level 6 (64 x 64 tiles, about
210 MB) into data/terrain-tiles/6 as {x}_{y}.png. Tiles already there are
not fetched again, so a run that was interrupted picks up where it stopped.

The tiles are in the web Mercator projection; this stitches them together
and re-spaces the rows into the equirectangular projection the globe uses.
Output: assets/heights.png, a 16-bit greyscale PNG, twice as wide as tall,
in which each step is one metre and `OFFSET` (below) means sea level.

Neither the tiles nor the height map are kept in version control: both can
be had again from this script.

Needs Python with numpy and Pillow.
"""

import math
import os
import sys
import urllib.request
from concurrent.futures import ThreadPoolExecutor

import numpy as np
from PIL import Image

SOURCE = "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{zoom}/{x}/{y}.png"
ZOOM = 6
TILE_FOLDER = "data/terrain-tiles"
OUTPUT = "assets/heights.png"
DOWNLOADS_AT_ONCE = 16

TILE = 256
# Added to every height so that the deepest sea floor is still positive.
# shaders.glsl only uses differences between heights, so it never needs this.
OFFSET = 12000


def fetch_tile(address, path):
    """Downloads one tile, unless it is already there."""
    if os.path.exists(path):
        return
    for attempt in range(4):
        try:
            with urllib.request.urlopen(address, timeout=60) as response:
                data = response.read()
            break
        except OSError:
            if attempt == 3:
                raise
    # Written under another name first, so that a download cut short is
    # never mistaken for a finished tile.
    with open(path + ".part", "wb") as file:
        file.write(data)
    os.replace(path + ".part", path)


def fetch_tiles(tile_folder, zoom):
    """Downloads every tile of one zoom level into `tile_folder` as {x}_{y}.png."""
    os.makedirs(tile_folder, exist_ok=True)
    tiles_across = 2**zoom
    wanted = [
        (SOURCE.format(zoom=zoom, x=x, y=y), f"{tile_folder}/{x}_{y}.png")
        for x in range(tiles_across)
        for y in range(tiles_across)
    ]
    missing = [tile for tile in wanted if not os.path.exists(tile[1])]
    if not missing:
        return
    print(f"downloading {len(missing)} of {len(wanted)} tiles into {tile_folder}...")
    with ThreadPoolExecutor(DOWNLOADS_AT_ONCE) as downloads:
        # Asking for each result passes on any download's error.
        for _ in downloads.map(lambda tile: fetch_tile(*tile), missing):
            pass


def main(tile_folder, zoom, output_path):
    fetch_tiles(tile_folder, zoom)
    tiles_across = 2**zoom
    size = tiles_across * TILE  # the Mercator mosaic is square

    print(f"stitching {tiles_across * tiles_across} tiles...")
    mercator = np.zeros((size, size), dtype=np.float32)
    for x in range(tiles_across):
        for y in range(tiles_across):
            rgb = np.asarray(Image.open(f"{tile_folder}/{x}_{y}.png").convert("RGB"), dtype=np.float32)
            # Terrarium encoding: red and green are the whole metres, blue the fraction.
            metres = rgb[:, :, 0] * 256 + rgb[:, :, 1] + rgb[:, :, 2] / 256 - 32768
            mercator[y * TILE : (y + 1) * TILE, x * TILE : (x + 1) * TILE] = metres

    # Columns are evenly spaced in longitude in both projections, so only
    # the rows move. Mercator rows crowd together toward the poles; each
    # output row is the average of the Mercator rows it covers.
    width, height = size, size // 2
    print(f"re-spacing rows into {width} x {height}...")

    # A latitude's row of the mosaic: the tile formula of
    # https://wiki.openstreetmap.org/wiki/Slippy_map_tilenames
    def mercator_row(lat_degrees):
        lat = math.radians(max(min(lat_degrees, 85.0511), -85.0511))  # the tiles stop here
        return (0.5 - math.log(math.tan(math.pi / 4 + lat / 2)) / (2 * math.pi)) * size

    out = np.zeros((height, width), dtype=np.float32)
    for row in range(height):
        top = mercator_row(90 - row * 180 / height)
        bottom = mercator_row(90 - (row + 1) * 180 / height)
        first = min(int(top), size - 1)
        last = min(max(int(math.ceil(bottom)), first + 1), size)
        if last - first == 1:
            # Near the equator rows map one to one; blend with the neighbour
            # for the part of a row that is left over.
            centre = (top + bottom) / 2 - 0.5
            lower = min(max(int(math.floor(centre)), 0), size - 2)
            blend = min(max(centre - lower, 0.0), 1.0)
            out[row] = mercator[lower] * (1 - blend) + mercator[lower + 1] * blend
        else:
            out[row] = mercator[first:last].mean(axis=0)

    print(f"heights from {out.min():.0f} m to {out.max():.0f} m")
    stored = np.clip(np.rint(out + OFFSET), 0, 65535).astype(np.uint16)
    print(f"writing {output_path}...")
    Image.fromarray(stored).save(output_path, compress_level=6)


if __name__ == "__main__":
    # With arguments: another tile folder, zoom level and output file.
    if len(sys.argv) == 4:
        main(sys.argv[1], int(sys.argv[2]), sys.argv[3])
    else:
        main(f"{TILE_FOLDER}/{ZOOM}", ZOOM, OUTPUT)
