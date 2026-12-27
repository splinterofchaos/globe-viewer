"""Builds data/heights.png, the height map the globe's shape and lighting are made from.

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
Output: data/heights.png, a 16-bit greyscale PNG, twice as wide as tall,
in which each step is one metre and `OFFSET` (below) means sea level.
`zig build heights` then packs it into assets/heights.bin, the file the app
reads (tools/pack_heights.zig).

Web Mercator's square ends at 85.0511 degrees of latitude, and so do the
tiles. Inside the two polar caps beyond it the height map is not measured
but interpolated from the ground at the cap's edge: see fill_cap().

With the argument `fine` (`zig build height-tiles` does the same) it makes
assets/heights_tiles.bin instead: the height map at twice the size, from
zoom level 7 (128 x 128 tiles, about 700 MB, into data/terrain-tiles/7),
which is more than a texture can be and so is cut into tiles that the app
reads close up (src/satellite_tiles.zig). It needs 6 GB of memory.

Neither the tiles nor the height maps are kept in version control: all can
be had again from this script.

Needs Python with numpy and Pillow.
"""

import io
import math
import os
import struct
import sys
import urllib.request
from concurrent.futures import ThreadPoolExecutor

import numpy as np
from PIL import Image

SOURCE = "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{zoom}/{x}/{y}.png"
ZOOM = 6
TILE_FOLDER = "data/terrain-tiles"
OUTPUT = "data/heights.png"
DOWNLOADS_AT_ONCE = 16
# The height map at twice that size, which is more than a texture can be:
# the app reads it a tile at a time, close up.
FINE_ZOOM = 7
FINE_OUTPUT = "assets/heights_tiles.bin"
# A tile's own pixels, and the pixels of its neighbours on each side of it.
FINE_TILE = 512
FINE_GUTTER = 8

TILE = 256
# Added to every height so that the deepest sea floor is still positive.
# shaders.glsl only uses differences between heights, so it never needs this.
OFFSET = 12000
# Web Mercator's square, and so the tiles, end at this latitude (degrees):
# atan(sinh(pi)).
MERCATOR_LIMIT = math.degrees(math.atan(math.sinh(math.pi)))
# The fewest rows of measured ground a slope at a cap's edge is taken over.
MIN_SLOPE_ROWS = 3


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


def fill_cap(edge, outside, outside_radii, radii):
    """Heights for the rows of a polar cap, which no tile reaches.

    `edge` is the heights along the cap's edge, one per column. `outside` is
    rows of measured ground beyond the edge, nearest first, and
    `outside_radii` their distances from the pole. `radii` is each wanted
    row's distance from the pole. All distances are shares of the edge's
    (0 at the pole, 1 on the edge). Returns one row of heights per radius.

    The cap is treated as a flat disc, which a cap this small nearly is, and
    filled with the biharmonic function that meets the measured ground at
    the edge in both height and slope: the shape of a thin elastic plate
    clamped along its rim, which leaves no crease at the edge for the
    lighting to pick out. In polar coordinates it is a Fourier series round
    the pole in which the term of order n is

        (a + b * (1 - radius**2)) * radius**n

    where a is the edge's own coefficient and b is set by the slope. A
    feature on the edge so fades out over about its own width.

    The slope of each order is measured over a stretch of ground in keeping
    with that order's wavelength. Were it measured over one short stretch
    for all of them, the slope of the last few kilometres would be carried
    on across the whole cap and raise a dome or sink a bowl there.
    """
    heights = np.fft.rfft(edge)
    orders = np.arange(heights.size)
    beyond = np.fft.rfft(outside, axis=1)
    # An order's term swells by a quarter over 0.25 / n of the radius.
    stretch = np.minimum(0.25 / np.maximum(orders, 0.25), outside_radii[-1] - 1)
    row = np.clip(np.searchsorted(outside_radii, 1 + stretch), MIN_SLOPE_ROWS, len(outside_radii) - 1)
    slopes = (beyond[row, orders] - heights) / (outside_radii[row] - 1)
    # d/d radius of the term above, at radius 1, is n * a - 2 * b.
    bend = (orders * heights - slopes) / 2
    return np.stack(
        [np.fft.irfft((heights + bend * (1 - radius * radius)) * radius**orders, edge.size) for radius in radii]
    )


def equirectangular(tile_folder, zoom, whole_metres=False):
    """The height map of one zoom level: 16-bit, twice as wide as tall.

    `whole_metres` keeps the tiles' heights without their fractions of a
    metre, in half the memory: for a zoom level whose mosaic would not
    otherwise fit.
    """
    fetch_tiles(tile_folder, zoom)
    tiles_across = 2**zoom
    size = tiles_across * TILE  # the Mercator mosaic is square

    print(f"stitching {tiles_across * tiles_across} tiles...")
    mercator = np.zeros((size, size), dtype=np.int16 if whole_metres else np.float32)
    for x in range(tiles_across):
        for y in range(tiles_across):
            rgb = np.asarray(Image.open(f"{tile_folder}/{x}_{y}.png").convert("RGB"), dtype=np.float32)
            # Terrarium encoding: red and green are the whole metres, blue the fraction.
            metres = rgb[:, :, 0] * 256 + rgb[:, :, 1] + rgb[:, :, 2] / 256 - 32768
            if whole_metres:
                metres = np.rint(metres)
            mercator[y * TILE : (y + 1) * TILE, x * TILE : (x + 1) * TILE] = metres

    # Columns are evenly spaced in longitude in both projections, so only
    # the rows move. Mercator rows crowd together toward the poles; each
    # output row is the average of the Mercator rows it covers.
    width, height = size, size // 2
    print(f"re-spacing rows into {width} x {height}...")

    # A latitude's row of the mosaic: the tile formula of
    # https://wiki.openstreetmap.org/wiki/Slippy_map_tilenames
    def mercator_row(lat_degrees):
        lat = math.radians(max(min(lat_degrees, MERCATOR_LIMIT), -MERCATOR_LIMIT))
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

    # The rows whose middles lie beyond the tiles, counted from either pole,
    # are filled from the edge and from as many measured rows outside it.
    degrees_per_row = 180 / height
    cap = 90 - MERCATOR_LIMIT
    cap_rows = int(cap / degrees_per_row + 0.5)
    radii = (np.arange(2 * cap_rows) + 0.5) * degrees_per_row / cap
    inside, outside = radii[:cap_rows], radii[cap_rows:]
    print(f"filling {cap_rows} rows at each pole...")
    out[:cap_rows] = fill_cap(mercator[0], out[cap_rows : 2 * cap_rows], outside, inside)
    out[: -cap_rows - 1 : -1] = fill_cap(mercator[size - 1], out[-cap_rows - 1 : -2 * cap_rows - 1 : -1], outside, inside)

    print(f"heights from {out.min():.0f} m to {out.max():.0f} m")
    del mercator
    out += OFFSET
    np.rint(out, out=out)
    np.clip(out, 0, 65535, out=out)
    return out.astype(np.uint16)


def main(tile_folder, zoom, output_path):
    stored = equirectangular(tile_folder, zoom)
    print(f"writing {output_path}...")
    Image.fromarray(stored).save(output_path, compress_level=6)


def write_tiles(heights, output_path):
    """Writes a height map as tiles, for src/satellite_tiles.zig.

    The file is laid out as tools/bake_satellite.py lays out the satellite
    picture's, gutters and all; a tile here is a 16-bit greyscale PNG.
    """
    height, width = heights.shape
    columns, rows = width // FINE_TILE, height // FINE_TILE
    print(f"cutting {columns} by {rows} tiles of {FINE_TILE} pixels...")
    # The gutters of the outermost tiles: the far side of the map across the
    # 180th meridian, and the edge's own row again at the poles.
    padded = np.pad(heights, ((0, 0), (FINE_GUTTER, FINE_GUTTER)), mode="wrap")
    padded = np.pad(padded, ((FINE_GUTTER, FINE_GUTTER), (0, 0)), mode="edge")
    size = FINE_TILE + 2 * FINE_GUTTER
    tiles = []
    for row in range(rows):
        for column in range(columns):
            tile = padded[row * FINE_TILE : row * FINE_TILE + size, column * FINE_TILE : column * FINE_TILE + size]
            encoded = io.BytesIO()
            Image.fromarray(np.ascontiguousarray(tile)).save(encoded, "PNG", compress_level=6)
            tiles.append(encoded.getvalue())
    offset = 8 + 5 * 4 + 8 * (len(tiles) + 1)
    with open(output_path + ".part", "wb") as file:
        file.write(b"GlobeTil" + struct.pack("<5I", columns, rows, size, size, FINE_GUTTER))
        for tile in tiles:
            file.write(struct.pack("<Q", offset))
            offset += len(tile)
        file.write(struct.pack("<Q", offset))
        for tile in tiles:
            file.write(tile)
    os.replace(output_path + ".part", output_path)
    print(f"wrote {output_path}: {offset / 1e6:.0f} MB")


if __name__ == "__main__":
    # With arguments: another tile folder, zoom level and output file.
    if len(sys.argv) == 2 and sys.argv[1] == "fine":
        write_tiles(equirectangular(f"{TILE_FOLDER}/{FINE_ZOOM}", FINE_ZOOM, whole_metres=True), FINE_OUTPUT)
    elif len(sys.argv) == 4:
        main(sys.argv[1], int(sys.argv[2]), sys.argv[3])
    else:
        main(f"{TILE_FOLDER}/{ZOOM}", ZOOM, OUTPUT)
