"""Builds the pictures of the globe's satellite view: assets/downloads/satellite.png and assets/satellite_tiles.bin.

Source: NASA's Blue Marble (2002), "Land Surface, Shallow Water, and Shaded
Topography": a cloud-free, true-colour mosaic of the whole Earth from the
MODIS instrument on the Terra satellite, at a kilometre a pixel. It is in
the public domain. The copy fetched is Wikimedia Commons':

    https://commons.wikimedia.org/wiki/File:Blue_Marble_2002.jpg

Run it from the project's folder, with no arguments (`zig build satellite`
does the same):

    python tools/bake_satellite.py

It first downloads that file (43,200 by 21,600 pixels, 332 MB) into
assets/downloads/satellite, unless it is already there, and checks it against the
SHA-1 that Commons gives for it. The picture is already in the
equirectangular projection the globe uses, so it is only scaled down, to
16,384 by 8,192: the largest texture every Direct3D 11 graphics card
takes, and the height map's size.

Output: assets/downloads/satellite.png. `zig build satellite` then packs it into
assets/satellite.bin, the file the app reads (tools/pack_satellite.zig).

The picture at its full size is written too, cut into tiles, as
assets/satellite_tiles.bin: the app reads from it the tiles in view when
it is zoomed in further than the scaled-down picture is sharp.

Neither the download nor the picture made from it is kept in version
control: both can be had again from this script.

Needs Python with Pillow, and curl.
"""

import hashlib
import io
import os
import struct
import subprocess
import sys

from PIL import Image

SOURCE = "https://upload.wikimedia.org/wikipedia/commons/5/51/Blue_Marble_2002.jpg"
SHA1 = "3416651b6cf37c6f2fc87b7209c1f2e5048f44ba"
FOLDER = "assets/downloads/satellite"
OUTPUT = "assets/downloads/satellite.png"
SIZE = (16384, 8192)
TILES_OUTPUT = "assets/satellite_tiles.bin"
# 43,200 by 21,600 is 60 by 30 of these. With its gutters a tile is 736
# pixels, a multiple of 16: the app keeps three mipmap levels of a tile in
# blocks of four pixels. The gutter is two pixels of the smallest level.
TILE = 720
GUTTER = 8
TILE_QUALITY = 92
# Wikimedia asks automated clients to say what they are.
USER_AGENT = "globe-viewer-satellite-fetch/1.0"


def fetch(address, path):
    """Downloads the picture, unless it is already there."""
    if os.path.exists(path):
        return
    print(f"downloading {address}")
    # curl, which every current Windows, macOS and Linux has, and not
    # urllib: an older Python's OpenSSL takes one of the certificates in
    # Wikimedia's chain for expired. Written under another name first, so
    # that a download cut short is never mistaken for a finished one.
    subprocess.run(
        ["curl", "--fail", "--location", "--user-agent", USER_AGENT, "--output", path + ".part", address],
        check=True,
    )
    os.replace(path + ".part", path)


def sha1_of(path):
    digest = hashlib.sha1()
    with open(path, "rb") as file:
        for chunk in iter(lambda: file.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def main():
    os.makedirs(FOLDER, exist_ok=True)
    path = f"{FOLDER}/{os.path.basename(SOURCE)}"
    fetch(SOURCE, path)
    if sha1_of(path) != SHA1:
        sys.exit(f"{path} is not the file expected: delete it and run this again")

    # The picture is nearly a thousand million pixels, by design, and
    # takes 2.8 GB of memory decoded.
    Image.MAX_IMAGE_PIXELS = None
    picture = Image.open(path).convert("RGB")
    write_tiles(picture)
    print(f"scaling {picture.size[0]} by {picture.size[1]} down to {SIZE[0]} by {SIZE[1]}")
    picture.resize(SIZE, Image.LANCZOS).save(OUTPUT, compress_level=1)
    print(f"wrote {OUTPUT}")


def write_tiles(picture):
    """Writes the picture at its full size as tiles, for src/satellite_tiles.zig.

    A tile has a gutter about it: GUTTER pixels of its neighbours on every
    side (of the far side of the picture, across the 180th meridian; of
    its own edge again, at the poles), so that the GPU, which blends
    neighbouring pixels, has the right ones to blend with at a tile's edge.

    The file is a head (the magic, then five little-endian 32-bit numbers:
    columns, rows, a tile's width and height in pixels with its gutters,
    and the gutter's width), the offset in the
    file of each tile and of the file's end (64-bit, row by row from the
    north-west corner), and the tiles, each a JPEG.
    """
    width, height = picture.size
    columns, rows = width // TILE, height // TILE
    if (columns * TILE, rows * TILE) != (width, height):
        sys.exit(f"the picture is not a whole number of {TILE}-pixel tiles")
    print(f"cutting {columns} by {rows} tiles of {TILE} pixels")
    # The picture with the gutters of its outermost tiles about it.
    padded = Image.new("RGB", (width + 2 * GUTTER, height + 2 * GUTTER))
    padded.paste(picture, (GUTTER, GUTTER))
    padded.paste(picture.crop((width - GUTTER, 0, width, height)), (0, GUTTER))
    padded.paste(picture.crop((0, 0, GUTTER, height)), (width + GUTTER, GUTTER))
    for y in range(GUTTER):
        padded.paste(padded.crop((0, GUTTER, width + 2 * GUTTER, GUTTER + 1)), (0, y))
        padded.paste(padded.crop((0, height + GUTTER - 1, width + 2 * GUTTER, height + GUTTER)), (0, height + GUTTER + y))
    size = TILE + 2 * GUTTER
    tiles = []
    for row in range(rows):
        for column in range(columns):
            tile = padded.crop((column * TILE, row * TILE, column * TILE + size, row * TILE + size))
            encoded = io.BytesIO()
            tile.save(encoded, "JPEG", quality=TILE_QUALITY, subsampling=0)
            tiles.append(encoded.getvalue())
    offset = 8 + 5 * 4 + 8 * (len(tiles) + 1)
    with open(TILES_OUTPUT + ".part", "wb") as file:
        file.write(b"GlobeTil" + struct.pack("<5I", columns, rows, size, size, GUTTER))
        for tile in tiles:
            file.write(struct.pack("<Q", offset))
            offset += len(tile)
        file.write(struct.pack("<Q", offset))
        for tile in tiles:
            file.write(tile)
    os.replace(TILES_OUTPUT + ".part", TILES_OUTPUT)
    print(f"wrote {TILES_OUTPUT}: {offset / 1e6:.0f} MB")


if __name__ == "__main__":
    main()
