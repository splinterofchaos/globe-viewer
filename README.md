# Globe

A political-map globe you turn with the mouse, in the style of a classroom
wall map: every country a different colour, blue seas, and mountains shaded
from a height map.

- **Drag** to turn the globe; let go while moving and it keeps spinning
  at its mean angular velocity over the last 0.1 s of the drag, decaying
  exponentially with the "Spin half-life" (0.1 s unless changed). A
  pointer at rest for part of those 0.1 s gives a slower spin, and one at
  rest for all of them gives none.
- **Scroll** to zoom toward the cursor.
- Countries have their names written on them, curved along the country
  where that suits its shape.
- With the tooltip switched on (the menu's Tooltip section; it starts off),
  whatever is under the cursor is named: a country, sea, gulf or lake.
- **Click** a country to enter it: its states or provinces are each painted
  in a colour of their own, with their borders and names, and the land of
  every other country is dimmed and greyed. Only that country's cities are shown, and
  the tooltip names the region too. A click anywhere else, a right click
  or `Esc` leaves it; a click on another country only leaves, and a second
  click enters that one.
- Over the globe the cursor is a model standing on the map: the flag of the
  country it points at, flying from a pole; a paper boat on water, its bow
  to the way the pointer is going; a crab on the sea floor, walking
  sideways.
- The **gear** in the top-left corner opens the settings.
- Type a name in the **search box** beside the gear and the globe turns to
  that country, state or province, city, continent, sea, ocean or lake (and
  enters the country it is, or is in). Empty, the box is shut to a
  magnifying glass: a click on it, `/` or `Ctrl`+`F` opens it, and the cross
  at its end empties and shuts it. A country's name can be
  typed in its own language, with an input method editor (IME) where that
  is how the language is typed: 日本 finds Japan.

- The **keyboard** button beside those two lists the keys below.

| Key | |
| --- | --- |
| `W` `A` `S` `D` or the arrow keys | turn the globe |
| `F11` | full screen |
| `/` or `Ctrl`+`F` | type in the search box |
| `+` or `Ctrl`+`V` | paste the clipboard into the search box (`+` is vim's `"+` register) |
| `T` | terrain lighting on/off |
| `B` | borders and coastlines on/off |
| Right click | leave the country that was entered |
| `Esc` | close the sources dialogue, else the settings, else leave the country that was entered, else quit |

While a name is being typed the keys belong to the search box: `Enter` goes
to the first match in its list, the up and down arrows choose another, and
`Esc` or a click on the globe gives the keys back. The text itself is a
single-line edit control:

| | |
|---|---|
| `Left`, `Right`, `Home`, `End` | move the caret; with `Ctrl`, `Left` and `Right` go by words; with `Shift`, any of them selects |
| `Backspace`, `Delete` | erase the selection, or else the grapheme cluster before or after the caret; with `Ctrl`, the word |
| `Ctrl`+`A` | select all |
| `Ctrl`+`C` or `Ctrl`+`Insert` | copy the selection |
| `Ctrl`+`X` or `Shift`+`Delete` | cut the selection |
| `Ctrl`+`V` or `Shift`+`Insert` | paste in place of the selection |
| `Ctrl`+`Z` | undo |
| `Ctrl`+`Y` or `Ctrl`+`Shift`+`Z` | redo |
| click, `Shift`+click, drag | put the caret, extend the selection, select |
| double click, triple click | select the word, select all; a drag that follows a double click selects by words |

After the globe has gone to a place, its name stays in the box, selected, so
that typing replaces it; `/` and `Ctrl`+`F` likewise select what was left in
the box. A grapheme cluster is the extended grapheme cluster of UAX #29,
as utf8proc finds it.

## Settings

The gear drops down five sections; click one to open it.

- **Display**: how the globe is drawn, in seven subsections that open and
  shut on their own.
  - **Map**: a slider from the satellite map (NASA's Blue Marble, with the
    borders and names over it) to the political one, which between the two
    washes the countries' colours (and an entered country's regions') over
    the picture that strongly; borders and coastlines; whether countries
    have their names on them, and the display name: English, or endonyms
    (each country's name in its own language, and each region's in its
    country's); and, for the political map, the map picture if one was
    dropped on the window.
  - **Regions**: for a country that has been entered, how bright and how
    coloured the unselected countries stay beside it; whether its regions
    have names; how much of its opacity the country's own name keeps behind
    theirs; and whether the tooltip names the region.
  - **Cities**: one switch for markers and names; the capital's marker (a
    square, a star or a ring, picked from the three drawn in a row);
    whether cities wait until a country is entered; how many zoom levels
    sooner than Natural Earth's cartographers they appear; the minimum
    population; whether a city is included even where it overlaps a
    country's name, or another city; the markers' size, how much of it
    goes by population, and the names' halo.
  - **Calligraphy**: all capitals ("ALLCAPS"), opacity, halo and smallest size of the
    names, whether they are draped over the terrain, how each is fitted to
    its country (see "Country names" below), and their font.
  - **Terrain**: how far mountains stand up, and whether the sea shows its
    floor (and how far that sinks) or is plain water.
  - **Graticule**: one switch for the meridians and parallels, drawn every
    5°, 10°, 15° or 30°; whether they cross the land as well as the seas
    and lakes; their line strength and colour (a colour is picked from a
    square of saturation and value and a strip of hues, and "Default"
    goes back to white over water and the borders' colour over land); the
    equator's size, as a multiple of a grid line's width, and its colour;
    and a switch each for the Tropics of Cancer and Capricorn and the
    Arctic and Antarctic Circles, which are dashed and drawn wider and
    more opaque.
    The tropics lie at the obliquity of the ecliptic, 23.44°, and the
    polar circles that far from the poles. A map picture hides the
    graticule.
  - **Graphics**: brightness, colour strength, terrain lighting (one
    switch; with it, how intense the lighting is, and a ball with a lamp on
    it for placing the light), line width, glow.
- **Cursor**: whether the app draws the cursor itself over the globe (a
  flag, a paper boat or a crab), at what size, how hard the wind blows on
  the flag, and how fast the boat and the crab turn to the pointer's
  course; the slant at which the cursor is seen off the map; whether the cursor casts a
  shadow, and how many times taller the shadow makes it out to be; and how
  far the pointer travels before the boat and the crab take a new course.
- **Tooltip**: the name tag at the cursor: on or off, and its second line.
- **Search**: how the camera flies to a place that was searched for (how
  long it takes, how high it climbs on the way, what becomes of the zoom),
  and which kinds of place are found (see "Searching for a place" below).
- **Config**: zoom speed, hiding the gear and the search button until the
  cursor nears their corner ("Hide UI"), spinning and its half-life,
  starting where you left off, the opening flight's length, the closest
  altitude, a frames-per-second readout, capping the
  frame rate at the display's refresh rate, reset, and the "Sources and
  licences" dialogue (credits, provenance and licence texts; see "Credits"
  below).

Every number is a drag field: drag left or right anywhere on its row to
lower or raise it (faster the larger the number is), or click its box and
type one. Enter, Tab or a click elsewhere takes what was typed, within the
setting's limits; Escape discards it.

Changes are saved as you make them, in `settings.json` next to the program
(`zig-out/bin/settings.json`), and loaded at the next start. The file is
plain JSON and can be edited by hand; delete it to go back to the defaults.

The signed distance fields of the country names' glyphs take most of a
second to make, so each name font's atlas is kept in a `cache` folder next
to the program (about 4 MB a font) and loaded at the next start. The folder
can be deleted at any time; it is made again.

The app opens with a flight: the globe comes in from far off to the view
it starts at, while the names and the height map's fine levels arrive.
The cities wait for it to land.
"Opening flight time" under Config sets its length; 0 starts at the view,
as does a view given with `--view`.

## Running it on another computer

    zig build package

makes `zig-out/globe-windows-x64.zip` (about 340 MB): `globe.exe` and the
`assets` folder, in a folder of the zip's name. Unzip it anywhere; nothing
needs installing. It needs 64-bit Windows 10 or 11 and a graphics card that
does Direct3D 11.

The package's `globe.exe` is compiled for any x86-64 processor, where an
ordinary build is tuned to the one it was built on and may not start on an
older one. Your own settings (`settings.json`), the `cache` folder and the
debugging information (`globe.pdb`) are left out. The attribution and
licence notices that binary redistribution requires travel in it:
`globe.exe` embeds SOURCES.md and the licence texts (shown by "Sources and
licences"), and the fonts' licence is in `assets/fonts`.

## Building

Needs [Zig](https://ziglang.org) 0.16.

```
zig build run
```

The first build downloads the two dependencies (sokol and utf8proc) and
takes a minute or so. The finished program is `zig-out/bin/globe.exe`, with its `assets` folder
beside it; those two together are the whole app and can be copied anywhere.

Assets that are made from other data are not kept in version control, only
what makes them. In a fresh copy of the project:

- The map files (`assets/world_*.bin`) and the states and provinces
  (`assets/regions.bin`) are baked from the Natural Earth data in `data/ne`
  and the regions' endonyms in `data/wikidata` by the first build;
  `zig build bake` does it again.
- The cities (`assets/cities.tsv`) are made from Natural Earth's populated
  places, also in `data/ne`, by the first build; `zig build cities` does it
  again. It needs Python.
- The height map (`assets/heights.bin`, about 360 MB) has to be asked for
  once, with `zig build heights`. It downloads the Terrain Tiles it is made
  from (about 210 MB, into `data/terrain-tiles`), stitches them into
  `data/heights.png` and packs that for the app; it needs Python with numpy
  and Pillow. Until it is there, the build stops and says so.
  `zig build pack-heights` packs the PNG again without the download.
- The height map at twice that size (`assets/heights_tiles.bin`, about
  430 MB) is extra, and asked for with `zig build height-tiles`. It
  downloads the next zoom level of the Terrain Tiles (about 700 MB, also
  into `data/terrain-tiles`) and cuts the height map made from them into 64
  by 32 tiles, which the app reads the tiles in view from when the camera
  is close. It needs 6 GB of memory. Without the file the terrain's
  shading is less sharp close up.
- The satellite picture is asked for the same way, with
  `zig build satellite`. It downloads NASA's Blue Marble from Wikimedia
  Commons (332 MB, into `data/satellite`) and makes two files of it:
  `assets/satellite.bin` (about 90 MB), the picture scaled down to
  16,384 by 8,192 (by way of `data/satellite.png`), which covers the globe;
  and `assets/satellite_tiles.bin` (about 190 MB), the picture at its full
  43,200 by 21,600 cut into 60 by 30 tiles, which the app reads the tiles
  in view from when the camera is close enough for the first to be
  magnified. It needs Python with Pillow (and 3 GB of memory), and curl.
  Without the first file the app has the political map only; without the
  second the satellite map is less sharp close up.
  `zig build pack-satellite` packs the PNG again without the download.

Other steps: `zig build test` runs the unit tests.

## Using a different map picture

The built-in map is drawn from vector data, but any image that covers the
whole world in the *equirectangular* projection (twice as wide as tall,
longitude and latitude evenly spaced, Greenwich in the middle) can be wrapped
around the globe instead:

```
zig build run -- --map path/to/map.jpg
```

or drop the image file onto the window. The picture replaces the country
colours and is remembered in the settings; Map (under Display) has a button
to go back to the built-in map, and a switch to put the borders on top of
the picture.

Maps drawn in other projections (Robinson, Equal Earth, Winkel Tripel: most
printed wall maps) have to be re-projected first or they will not line up.

## How it is put together

| | |
| --- | --- |
| `src/main.zig` | the window, mouse and keyboard, and what happens each frame |
| `src/camera.zig` | the orbiting camera and the "grab the globe" maths |
| `src/picking.zig` | which country, sea or lake is at a longitude and latitude |
| `src/renderer.zig` | all the drawing |
| `src/shaders.glsl` | the GPU side of the drawing |
| `src/settings.zig` | everything the menu can change, and its file |
| `src/menu.zig` | the gear menu and what is in each section |
| `src/ui.zig` | the menu's controls: switches, number fields, dropdowns, buttons, collapsible subsections, hover hints |
| `src/sources.zig` | the "Sources and licences" dialogue: table of contents, scrolling page, links |
| `src/documents.zig` | SOURCES.md and the licence texts, embedded at build time |
| `src/markdown.zig` | parser for the CommonMark subset SOURCES.md is written in |
| `src/word_wrap.zig` | greedy line breaking, for the dialogue and the menu's notes |
| `src/search_box.zig` | the search box and its list of matches |
| `src/shortcuts.zig` | the keyboard button and the list of shortcuts it opens |
| `src/text_field.zig` | the search box's text as a single-line edit control: caret, selection, word boundaries, undo |
| `src/ime.zig` | typing into it with an input method editor (IME), as Japanese is typed |
| `src/places.zig` | which places a typed name fits, and where on the globe a place is |
| `src/flight.zig` | the view that shows a place, and the camera's smooth move to it |
| `src/spin.zig` | the angular velocity the globe keeps when a drag is released, and its decay |
| `src/frame_pacing.zig` | one frame a refresh of the display, where the swap chain's vertical sync lets more through |
| `src/graticule.zig` | the graticule's settings as the parameters of the shaders that draw it |
| `src/labels.zig` | country names: where each goes, and its glyphs as triangles |
| `src/cities.zig` | city markers and names: which are drawn in a view, and where each name goes |
| `src/regions.zig` | the names of the entered country's states and provinces, laid out a few in each frame |
| `src/skeleton.zig` | a country's medial axis (Voronoi vertices of a Delaunay triangulation, longest path) |
| `src/delaunay.cpp` | C entry point to CDT's Delaunay triangulation, for the above |
| `src/lamp.zig` | where the lamp that lights the terrain is, and how the menu's ball moves it |
| `src/cursor_shape.zig` | the mouse cursor's silhouette, read from Windows, for the shadow it casts |
| `src/cursor_model.zig` | the cursors the app draws itself, as triangle meshes: a flag on a pole, a paper boat, a crab; how they turn to the pointer's course |
| `src/cloth.zig` | the flag's cloth: a mass-spring grid stepped by Verlet integration |
| `src/texture.zig`, `src/mipmap.zig` | pictures and the height map as GPU textures, with their smaller copies |
| `src/stb.zig`, `src/stb.c` | PNG and JPEG decoding by stb_image; the C file compiles it and stb_truetype |
| `src/heights_file.zig` | the height map's file: its mipmap chains ready for the GPU, coarse levels first |
| `src/satellite_file.zig`, `src/bc1.zig` | the satellite picture's file, laid out the same way, and the BC1 texture compression it is stored in |
| `src/satellite_tiles.zig` | the satellite picture, and the height map, at their full size: which tiles a view wants, and a cache of them on the GPU that a thread fills, one tile at a time |
| `src/fine_levels.zig` | brings in the fine levels of those two after their coarse ones are on screen: read on a second thread, sent to the GPU over many frames |
| `src/d3d11_texture.c` | a Direct3D texture filled a piece at a time: a band of rows for those two, one tile of an array for the satellite tiles |
| `src/first_paint.zig` | fills the new window with the sky's colour until the first frame, where Windows would show white |
| `src/highest_ground.zig` | the highest ground round about each place, which lets cast shadows be traced quickly |
| `src/line_breaks.zig` | where a name may be broken into lines (a subset of UAX #14), and the balanced breaks for a given number of lines |
| `src/codepoints.zig` | a name's UTF-8 text as Unicode code points, in capitals if asked |
| `src/unicode.zig` | Unicode character properties from utf8proc: case mapping, general category, case folding with NFKD, grapheme cluster boundaries |
| `src/shaping.zig` | a name's code points as a font's glyphs and where each sits: font fallback, kerning, joining forms, conjuncts, right-to-left (HarfBuzz) |
| `src/sdf_font.zig`, `src/fonts.zig` | the names' font at any size, the list of fonts on offer, and the fonts that fill in for other scripts |
| `src/canvas.zig`, `src/text.zig` | text and flat shapes drawn over the globe, and their font |
| `src/faces.zig` | font files read with stb_truetype: a font and the fallbacks that lend it glyphs, for both of the above |
| `src/style.zig` | every colour and line width, in one place |
| `src/hsv.zig` | the colour picker's hue, saturation and value |
| `src/math.zig` | vectors and matrices |
| `src/worldfile.zig` | the format of the baked map files |
| `tools/bake.zig`, `tools/triangulate.cpp`, `tools/endonyms.zig`, `tools/region_endonyms.zig` | turns Natural Earth data into `assets/world_*.bin` and `assets/regions.bin`; its C entry point to CDT's constrained triangulation; the table of the countries' endonyms; the join of the regions' endonyms |
| `tools/fetch_region_endonyms.py` | fetches the regions' endonyms from Wikidata into `data/wikidata/region_endonyms.tsv` |
| `tools/check_endonyms.py` | compares the table of the countries' endonyms with Wikidata's labels |
| `tools/fetch_fonts.py` | fetches the app's fonts into `assets/fonts`, checked against recorded SHA-256 sums |
| `tools/bake_cities.py` | turns Natural Earth's populated places into `assets/cities.tsv` |
| `tools/bake_heights.py`, `tools/pack_heights.zig` | turns elevation tiles into `data/heights.png`, or into the tiles of `assets/heights_tiles.bin`; packs the first into `assets/heights.bin` |
| `tools/bake_satellite.py`, `tools/pack_satellite.zig` | fetches the Blue Marble, cuts it into `assets/satellite_tiles.bin` and scales it into `data/satellite.png`; packs that into `assets/satellite.bin` |
| `tools/fetch_flags.py` | fetches each country's flag from Wikimedia Commons into `assets/flags`, with its credits |
| `SOURCES.md`, `licences/` | credits and provenance; verbatim licence texts of Zig, mingw-w64, sokol, stb, utf8proc and CDT's predicates (HarfBuzz's and the fonts' stay beside their files) |

The globe itself is not a mesh: one full-screen triangle ray-traces a perfect
sphere, which gives the ocean and the sky glow. Countries and
lakes are triangle meshes lying on that sphere, and borders are thin quads.
The graticule is no geometry of its own: the fragment shaders of the sea
and of the land each work out, for a pixel, its distance in degrees from
the nearest meridian, parallel or named circle (`graticule.zig`, and the
graticule block of `shaders.glsl`). A line therefore lies on the terrain
exactly, keeps its width in pixels at every altitude, and is under the
borders and the names.
Finding what is under the cursor is done on the CPU with a point-in-polygon
test, so it is exact at any zoom.

Each frame the land is drawn first and the sea after it, so that the depth
buffer keeps the sea from being worked out where land already covers it:
lighting a pixel is the costly part of the frame.

The terrain is one surface, described by `assets/heights.bin`: the height
of the land and the depth of the sea floor, one metre per step. The file
holds the mipmap chains as the GPU takes them, so nothing is decoded at
the start; its coarse levels (a few megabytes) are read before the first
frame and the rest by a second thread, and then copied to the GPU a few
megabytes a frame, so that no frame waits for it: for the first two
thirds of a second the terrain is at the coarse levels' detail. The tiles
it is made from stop at 85.05° of latitude; `tools/bake_heights.py` fills
each polar cap beyond with a smooth surface that meets the measured ground
at the cap's edge in height and slope. It is used for two things, the shape
and the light.

**The shape.** The land's vertices are moved outward by their height (times
the "Mountain height" setting), so mountain ranges stand up at the globe's
edge and hide what is behind them; the land mesh has a point every quarter
of a degree for this. The sea floor is sunk by "Sea floor depth" times the
real depth, as a mesh of its own: a grid over the whole globe, built at
startup, with a point every quarter of a degree.

**The light.** One light shines on that surface, and "Terrain lighting"
switches it on and off. Everything that gives the map its relief follows
from it, worked out per pixel by one function (`terrain_light` in
`shaders.glsl`):

- A slope is bright or dark according to how squarely it faces the light.
  The slope is that of the surface as drawn, exaggeration included, but
  read from the height map at the screen's own detail, so it shows what is
  too fine for the mesh. That detail runs out at about 2.4 km; closer
  than that the slope is read from the tiles of `assets/heights_tiles.bin`,
  where that file is there, whose detail runs out at about 1.2 km. (The
  shape and the shadows are the height map's at any distance.) It is measured over the same
  distance on the ground east to west as north to south, although the
  height map's pixels narrow toward the poles, and straight across a pole.
- Ground that has a mountain between it and the light is in shadow. This is
  found by ray tracing through the height map: the shader walks from the
  pixel's point toward the light and checks whether the ground anywhere
  stands above the line walked. With a low light that line is long (a
  shadow can be twenty times as long as its mountain is high), so the walk
  takes fine steps only where something might be in the way and crosses the
  rest in long strides. A second texture, made when the height map is
  loaded, tells it which is which: the highest the ground gets around each
  place, at every scale (`highest_ground.zig`).
- Whatever the light does not reach, for either reason, is left with the
  ambient light, which comes from everywhere and is a little cooler.
  "Lighting intensity" sets the balance: at 0 all the light is ambient and
  the map is in flat colours; at 1 there is none, and what the lamp does
  not reach is black.

So a slope facing away from the light and ground in a cast shadow are
equally dark, and making the mountains taller makes their slopes stand out
more and their shadows longer, all together. The sea floor, when shown, is
part of the same surface; without it the sea is a level sheet that the
land's shadows fall on.

The light is a lamp at a place (`lamp.zig`): a point of light at some
height above the globe. Its place is kept as the camera sees it, so it
stays put on the screen while the globe turns under it. Straight under the
lamp the map is in exactly its own colours; further round the globe the
light falls more aslant, which is dimmer and throws longer shadows; and
where the lamp has set below the horizon there is only the ambient light.

Over the globe the system's cursor is hidden and the app draws its own
("Model cursor"), chosen by a point-in-polygon test under the pointer: the
flag of the country there, a paper boat on a sea or lake, a crab when "Sea
floor" is on. Each is a triangle mesh rebuilt every frame on the CPU
(`cursor_model.zig`) in *cursor space*: the origin is the ground under the
hot spot, x and y run across and up the screen, z runs along the view ray
toward the eye, and the unit is a pixel. A model keeps its size on the
screen whatever the zoom, so it is drawn by parallel projection along z,
over the globe and its names, and lit by the lamp with Lambert's law. A
country with no flag file keeps the system's cursor.

- **The flag** is cloth (`cloth.zig`): a 13 by 9 grid of point masses
  joined by structural, shear and flexion distance constraints, stepped by
  Verlet integration at 120 Hz or finer and relaxed six times a step
  (Gauss-Seidel). The hoist is pinned to an upright pole. Each triangle is pushed along its normal in
  proportion to its area and to the air's velocity relative to it along
  that normal, with a little skin friction. The air is a wind along the
  map toward the right of the screen ("Wind" scales it), gusting, plus a
  wave that travels out from the pole and stands in for vortex shedding.
  The pole is carried through that air as the pointer moves over the
  globe, so the flag trails behind a moving pointer. The cloth collides
  with the map's plane and with nothing else. Its texture is the flag's
  PNG from `assets/flags`.
- **The boat** turns its bow to the pointer's course, and **the crab**
  turns to stand across it, taking whichever of the two ways is nearer, so
  that it walks back the way it came without turning round. The course is
  the way to the pointer from a point that trails it over the globe, as if
  on a tow line "Travel before turning" pixels long (a mouse moves by whole
  pixels, so one frame's step has no steady direction; a tow has, however
  slowly the pointer goes): the globe turning under a still pointer counts,
  and dragging the globe does not. Each frame a model turns through a
  share 1 - exp(-rate * dt) of the angle left, where the rate is 28 a
  second for the boat and 9 for the crab, times "Turn speed". The boat
  floats at a draught of 3 pixels (at a "Size" of 1), heaving 1.3 either
  way as it rolls and pitches. The water about it is an occluder: the
  map's plane with the hull's waterplane (its section by that plane) cut
  out, drawn to the depth buffer alone before the boat, so that the hull
  is hidden below the waterline from outside and seen whole from inside.
  The crab's legs cycle with the distance it has walked.

Projected along z, a model that stands on the map would be seen from
straight above: a pole as a dot, the boat as its plan. So the projection
is oblique ("Slant off the map"): the vertex shader moves each vertex
along the map, toward the top of the screen, by its height above the map
times the cosine of the slant, and then projects along z. What lies on
the map is drawn where it lies, and heights are drawn up the screen (at
90 degrees not at all, which is the view from overhead). The
models are not themselves turned or leaned: they are lit, and they cast
their shadow, as they stand.

The cursor stands in the lamp's light ("Cast a shadow"). Its shadow is
shadow mapping (`cursor_light` in `shaders.glsl`): each frame the mesh is
drawn once more as the lamp sees it, by parallel projection along the
lamp's rays, into a 128-pixel RG16F texture that holds the cursor's
coverage of each ray and the height at which it covers it. The land and
sea shaders find their pixel's ground in that texture, and the ground is
shaded where the cursor is on its ray and above it. The edge is softened
by percentage-closer soft shadows: 25 samples estimate the cursor's mean
height above the ground, and 32 more over a disc of the width that height
gives (at the rate the mountains' shadows soften) give the shade. Both
sets are a Vogel spiral.

The system's cursor is in the same scene when it is the one showing: a
quad textured with its silhouette, read from Windows (`cursor_shape.zig`),
whose tip touches the map and whose body rises off it at the slant's angle, and
which from the eye looks exactly like the cursor the system draws. Only
its shadow is drawn.

"Shadow exaggeration" casts the shadow from the mesh made taller, the
cursor as drawn staying the size it is: in the lamp's pass the vertices
are stretched from the hot spot along the model's height (the pole, the
mast, the crab's vertical, the arrow's body), and no wider. At 3 the
shadow is that of a flag on a pole three times as high, and it still
starts at the foot of the pole that is drawn. The shadow map's axes are
laid along and across that height as the lamp sees it, so the stretch
lengthens one side of the map and a pole stays as many of its pixels
wide.

The flags are not in the repository. `zig build flags` fetches them: the
file each country's Wikidata item names as its flag image, as Wikimedia
Commons renders it 250 pixels wide, and a `CREDITS.md` with each file's
author and licence, which the "Sources and licences" dialogue shows as a
page of its own. The map files name each country's flag by its Natural
Earth code (`ADM0_A3`).

In the menu the lamp is placed with a ball: the ball is the globe as the
camera sees it, with the lamp standing on it, lit as the globe will be.
Drag to roll the ball and the lamp with it, round to the far side if you
like. The upright line beside it is the lamp's height: a lamp far away
lights nearly half the globe evenly, like the sun, and a lamp close by
lights a small cap of it.

### Country names

Names are placed the way map-making software places curved labels, by the
country's medial axis: the line down the middle of every limb of its shape.

1. Points are put evenly along the country's border and joined into a
   Delaunay triangulation. The centres of the triangles' circles that fall
   inside the country are points of the medial axis, and each circle's
   radius is the distance from there to the border.
2. The longest path through the medial axis (counting wide parts for more
   than narrow ones) is the country's spine. Smoothed, it becomes the
   *baseline* the name is written along.
3. The baseline's ends are cut back. A medial axis ends by running into a
   corner of the shape, so the spine of a broad country turns toward a
   corner at each end (in the United States, up to Washington state and up
   to Maine), and a name along all of it would sag for no visible reason.
   Each end is cut back to where the country is wide for how near the end
   it is, and the line carries straight on from there to the border. A
   long limb, like Italy's, is narrow for its length and is kept.
4. A compact country (Belarus, France) is all corners, and nothing useful
   is left of its spine. Its baseline is a straight line through its
   widest place, along its long axis (the principal axis of its area).
5. Every stretch of the baseline is tried as the name's place. Its *text
   bounds* reach as far to each side as the border leaves room, and a
   little past it, so they need not be centred on the baseline. Where the
   baseline bends, the bounds are also kept from being too tall for the
   bend. The stretch chosen is the one where the name is both tall and
   long: its score is the cap height times the length the name spans,
   each weighted as the menu sets.
6. The name is set out flat, as a rectangle of text, tracked out (its
   grapheme clusters spaced apart) to span the bounds, up to a limit. The
   rectangle is then bent along the baseline, so the glyphs lean and widen
   with the bend.
7. A name may be broken into lines (`src/line_breaks.zig`): at spaces,
   after hyphens, and between any two ideographs, kana or hangul syllables.
   For a given number of lines the breaks are those that leave the widest
   line narrowest. The lines are fitted as one block by steps 5 and 6,
   along the spine or along a level line through the widest place, and are
   kept nearer level than a single line has to be. Every number of lines is
   tried and the best-scoring kept, each line after the first costing a
   penalty, so "République démocratique du Congo" is stacked and "Tchad"
   is not. Thai and Lao get no break opportunities: finding them takes a
   dictionary.

Each country is fitted on a flat map of its own, centred on the middle of
its area (not the average of its border points, which crowd along intricate
coasts and would drag the centre toward them).

The Calligraphy subsection of the menu sets how this is done:

- Baseline smoothing, and how far its ends are cut back.
- How far a baseline may turn along one name, altogether and for each
  grapheme cluster (a short name is pulled apart by a bend that a long one follows
  easily), and how steeply a name may be tilted away from level.
- How tall the bounds may be on a bend, how far they may cross the border,
  and the margin inside them.
- The greatest cap height, how much a long span counts against cap
  height, and the most tracking.
- The most lines a name may be broken into, the penalty for each line
  added, the gap between lines, and the steepest a name of several lines
  may be tilted.

"Show medial axes and
bounds" draws the medial axis (grey), baseline (blue) and text bounds (red)
of every country.

Names normally lie on a smoothed version of the raised land and are drawn
over everything, which keeps the glyphs even. "Drape over the terrain"
lays them on the land itself instead: they follow every rise, and
mountains in front of them hide them.

The glyphs are drawn from a signed-distance-field atlas, so one texture stays
sharp from a few pixels tall to hundreds. Any `.ttf` or `.otf` put in
`assets/fonts` appears in the menu's font list, after which come the common
Windows fonts found on the computer.

**Endonyms.** With the display name set to "Endonyms", a country is labelled with its
name in its own language: 日本, Türkiye, Deutschland, Россия, مصر, भारत. The names are
a table in `tools/endonyms.zig` (the everyday short form, in the language
most of the country speaks), baked into the map files beside the English
ones.

The states and provinces follow the same setting and the same rule: a
region is labelled with Wikidata's label for it in the language its
country's endonym is in, verbatim (Bayern, Pyrénées-Atlantiques, 北海道, Псковская
область, उत्तर प्रदेश). The labels are
`data/wikidata/region_endonyms.tsv`, joined to Natural Earth's regions by
the Wikidata item each carries, never by name, and baked into
`assets/regions.bin` in the fields the countries' endonyms have in the map
files, so layout, font fallback and search treat both alike. A region
keeps its English name where Natural Earth gives it no item, where the
item has no label in that language, and in a country written in English.

The chosen font rarely has every script, so a code point it lacks is taken
from the first of a list of fonts that has a glyph for it (`fonts.zig`). First in the
list are the app's own, in `assets/fonts/scripts`: Noto fonts for Armenian,
Georgian, Hebrew, Ethiopic, Thai, Lao, Chinese, Korean, Arabic, Devanagari,
Bengali, Sinhala, Thaana, Tibetan, Khmer and Burmese, in the weight of the
app's Noto Sans. After them come some that Windows has. This is font
fallback, the way a browser shows mixed scripts. A font for one script has
no Latin capitals to measure, so its glyphs are sized as they would be
beside the chosen font's in a line of text.

Every name, English ones too, is shaped: turned from code points into the
font's glyphs and the position of each (`shaping.zig`). This is what kerns
"AV", picks Arabic's joining forms and runs them from the right, and
reorders and stacks the parts of a syllable in the scripts of India and its
neighbours. The rules
are in the fonts; [HarfBuzz](https://github.com/harfbuzz/harfbuzz), the
shaper that browsers use, follows them. The shaped line is then bent along
the country's baseline as one piece, so joined glyphs stay joined round a
curve. Scripts whose glyphs do not join are tracked out to fill a long
country; Arabic, Devanagari and Bengali are only spaced between words,
since tracking would break the strokes that join their glyphs.

A country or region keeps its English name when the fonts lack a glyph for any code point of
its endonym.

Where every font came from (the exact file, its version, licence and
SHA-256) is recorded in `assets/fonts/PROVENANCE.md`.
`python tools/fetch_fonts.py` checks the files against that record, fetches
any that are missing, and writes the record again.

Chinese, Japanese and Korean names
follow the baseline like any other, as a row of characters, or as a column
read from the top where the baseline is steeper than 45 degrees, so that
no character lies on its side. What stands for their cap height is the height of the
glyphs themselves, since they have no capitals. The tooltip stays in English, so
pointing at a country or a region translates its label.

### Searching for a place

What can be found is every country, sea and lake in the detailed map file,
its continents and oceans, the states and provinces, and the cities
(`places.zig`).

1. **Matching.** Names are compared folded: in lowercase with
   diacritics removed and punctuation dropped, so `cote divoire`
   finds Côte d'Ivoire. A name that *is* what was typed comes first, then
   names that start with it, then names with a later word that starts with
   it, then names that merely contain it; countries come before seas, and
   shorter names before longer. A country or a region is also found by
   its endonym (`deutsch` finds Germany, `bayern` Bavaria).
2. **Where the place is.** Not the box around all of it: France's would
   reach to South America, for French Guiana, and the United States' half
   way round the world. The place's pieces (a country's islands, a
   continent's countries) are taken nearest its middle first until they
   make up a share of its area (80%), and the rest are left out. So the
   United States is the forty-eight states, while Indonesia and New
   Zealand keep all their islands.
3. **The view.** The camera goes over the middle of those pieces as they
   are seen from above, at the nearest altitude that keeps every point of
   their outlines inside a share of the window (70% of its width and of
   its height), and from which none is over the horizon (`flight.zig`).
4. **The flight.** Longitude and latitude change steadily, the short way
   round (the camera keeps north up, so this is the globe turning on its
   axis while it tips), and so does the altitude, as zooming goes. A long
   flight climbs in the middle. All of it starts and stops gently, and a
   drag or the scroll wheel calls it off.

The Search section of the menu sets:

- **Flight time**: seconds from here to there; 0 jumps.
- **Mid-flight climb**: how high a flight goes for its length. At 50% a
  flight a quarter of the way round the globe (10,000 km) climbs toward
  5,000 km, unless it starts or ends higher than that.
- **Zoom on arrival**: fit the place to the window; or keep the present
  zoom and only zoom out if the place does not fit; or keep the zoom
  whatever happens.
- **Share of the window a place fills** and **share of a place's area
  kept in view**: the two shares in steps 3 and 2.
- **Minimum** and **maximum altitude on arrival**: the limits on fitting.
  Luxembourg would otherwise bring the camera down to 200 km, and the
  Pacific send it as far off as it goes.
- What is found: countries, continents, seas, oceans, lakes, states and
  provinces, cities, and countries and regions by their endonyms; and how
  many matches are listed.

The box takes any script. The menu's font has Latin, Greek and Cyrillic;
the glyphs of any other code points are rasterised the first time they are
wanted, from the same fallback fonts the names on the map use (`text.zig`,
`faces.zig`). Names in other scripts are compared without regard to
capitals, like Latin ones (`росс` finds Россия), and what an IME types at
full width (`Ｎｅｗ`) counts as its ASCII equivalent.

Typing with an IME (`ime.zig`, Windows only): sokol's window does not
handle one, so the app puts its own window procedure in front of sokol's.

- Keys the IME takes for itself are kept from the app, so the `Enter` that
  accepts a candidate does not also start a flight.
- The text being composed is shown in the box, underlined, after what has
  been typed, in place of the small window Windows would put up for it;
  the list of matches goes by the settled text only.
- The IME's list of candidates is put beside that text.
- The IME is on only while the box has the keyboard, so the shortcut keys
  work whatever the input language.

To add a setting: a field with its default in `settings.zig`, one line for
its control in `menu.zig`, and a use of the value where it applies.

Windowing and graphics go through [sokol](https://github.com/floooh/sokol-zig),
which uses Direct3D 11 on Windows.

### Changing the map data

`zig build bake` reads the GeoJSON files in `data/ne` and writes
`assets/world_50m.bin` (far views) and `assets/world_10m.bin` (close views),
and `assets/regions.bin`: the states and provinces of every country that has
more than one, each given one of the seven country colours so that no two
that share a border within a country have the same.
The decisions a map-maker has to make are tables near the top of
`tools/bake.zig`: which continent an overseas territory belongs to, where
Russia is divided between Europe and Asia, and which seas belong to which
ocean.

The endonyms are a table too, in `tools/endonyms.zig`: change a name or add
a country there and bake again.
`python tools/check_endonyms.py` grades every entry against Wikidata.

The regions' endonyms are not a table to edit: Wikidata is the authority,
so a wrong one is put right there. `python -I tools/fetch_region_endonyms.py
<cache folder> [report.txt]` then fetches them again (the labels of some
4,300 items, in batches of 50 a second apart) and rewrites
`data/wikidata/region_endonyms.tsv`, which is kept in version control as
the Natural Earth files are; bake again after it. The script's one table,
`LANGUAGE`, names the language of a country whose name does not settle it
(Canada, Belarus), and its report lists every region that keeps its
English name, with the reason.

`zig build heights` rebuilds the height map with `tools/bake_heights.py`
(how it is made is described at the top of that file) and packs it with
`tools/pack_heights.zig`.

## Credits

[SOURCES.md](SOURCES.md) is the full list: every data set, font, library
and published method the app depends on, with its author, licence, the
provenance of this project's copy and how it is used. The app embeds that
file and shows it, with the licence texts that must accompany the binary,
under Config, "Sources and licences".
