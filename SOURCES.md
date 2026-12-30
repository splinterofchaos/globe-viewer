# Sources and licences

This application was created with Anthropic's AI models, but many highly
valuable sources of information were used. This section catalogues and
celebrates the accomplishments made by humans which made this vibe-coded
garbage possible.

Source code is maintained at: TODO

## Map data

### Natural Earth

All public domain map data came from Natural Earth
(<https://www.naturalearthdata.com>), and their repo at
<https://github.com/nvkelso/natural-earth-vector> which contains information
about borders, states and provinces, the locations of cities, and data about
each location.

### Wikidata

Endonyms (country names in their native tongues) are based on each country's
native language and name in that language in accordance with Wikidata
(<https://www.wikidata.org>).

Some changes from the Wikidata set were made:

- Comoros: Wikidata lists Comorian, Arabic and French as official
  languages. We chose Comorian because it is the most widely spoken of the
  three. Wikidata has no label in Comorian, so `Komori` comes from "Udzima wa
  Komori" (Union of the Comoros), which Wikidata records only as an alias.
- Palestine: We went with the Arabic label, but Wikidata didn't list an
  official language.

The list of regions is provided by Natural Earth, which gives a key into the
Wikidata entry from which we read the region's name, using the language of
that region's country. A region with no such entry or name keeps its English
name.

Where it is ambiguous which Wikidata entry a Natural Earth region matches,
the region's English name is used in lieu of a manual correction.

Where a country's name is the same in several of its official languages, the
one with the most speakers was taken for its regions (Russian for Belarus,
Swahili for Kenya and Tanzania, among others). Uruguay, for which Wikidata
lists no official language, was taken as Spanish.

## Flags

Over land the cursor is the flag of the country it points at. Each flag is
the file that the country's Wikidata item names as its flag image
(property P41), rendered as a PNG by Wikimedia Commons
(<https://commons.wikimedia.org>) and used as the picture on the flag's
cloth.

Of the 242 flags, 239 are in the public domain or under CC0; the others
are under CC BY 2.5, CC BY-SA 3.0 and Oman's Open Government Licence. The
"Flag credits" page of this dialogue lists every file with its author,
licence and revision.

In a country that has been entered, the flag of the state or province under
the cursor flies under the country's. It is found the same way, through
the Wikidata item that Natural Earth records for the region: 1,921 regions
in 121 countries have one. Of those flags, 1,220 are in the public domain
or under CC0; the others are under Creative Commons Attribution or
Attribution-ShareAlike licences, and two under the Free Art License. The
"Flag credits" page lists each of them too.

Sixteen places on the map have no flag image on their Wikidata item, among
them Palestine, Western Sahara and Antarctica. The cursor stays the
system's over those.

Over water the paper boat carries the same flagpole. It flies the flag of
the home that is chosen in the menu, as a ship flies its ensign, and under
it the flag of the country that the cursor was last over, as a ship flies
the courtesy flag of the country whose waters it is in. The home is Earth
unless another is chosen, and Earth's flag is the International Flag of
Planet Earth by Oskar Pernefeldt (2015), which is in the public domain:
<https://commons.wikimedia.org/wiki/File:International_Flag_of_Planet_Earth.svg>,
rendered by Wikimedia Commons as the other flags are. It is on the "Flag
credits" page with them.

The flagpole, the paper boat shown over water and the crab shown on the
sea floor are models made by the program itself.

The flags' sizes on the pole are those that the Flagpole Store's flag
sizing chart (<https://www.flagpolestore.com/flag-sizing-chart/>) gives a
pole of 35 feet: 5 by 8 feet, with the next size down, 4 by 6 feet, under
it. The pole narrows toward its top in the proportion that SportsEdge's
flagpole catalogue (<https://www.sportsedge.com/wp-content/uploads/Flagpoles.pdf>)
lists for a pole of that height: from 6 inches to 3 1/2. The pole itself is
drawn about half as tall as that, so that the flags are large enough to
read.

A flagpole modelled by hand is read from a Wavefront OBJ file, by the
format's description in Wavefront's Advanced Visualizer manual, appendix B1
(<https://paulbourke.net/dataformats/obj/>). Its colours are the base
colours of its materials, from the MTL file that goes with it.

## Height data

### Terrain Tiles

The shape of the land and of the sea floor comes from Terrain Tiles
(<https://registry.opendata.aws/terrain-tiles/>), a global elevation data
set assembled by Mapzen and hosted as open data on AWS. Its zoom-6 tiles
are resampled into the app's height map, which the terrain displacement,
lighting, shadows and sea floor are all computed from. Its zoom-7 tiles are
resampled into a height map twice as fine, which shades the terrain in
close views.

At zoom 6 the tiles are built from two data sets, both public domain:

- GMTED2010, U.S. Geological Survey: land elevation. Danielson, J.J., and
  Gesch, D.B. (2011). *Global multi-resolution terrain elevation data 2010
  (GMTED2010)*. USGS Open-File Report 2011–1073. doi:10.3133/ofr20111073
- ETOPO1, U.S. National Oceanic and Atmospheric Administration: sea-floor
  depth; not to be used for navigation. Amante, C., and Eakins, B.W.
  (2009). *ETOPO1 1 Arc-Minute Global Relief Model: Procedures, Data
  Sources and Analysis*. NOAA Technical Memorandum NESDIS NGDC-24.
  doi:10.7289/V5C8276M

At zoom 7 the sea floor is ETOPO1 again, and the land is GMTED2010 only
north of 60°. South of that it is:

- SRTM, the Shuttle Radar Topography Mission, of the U.S. National
  Aeronautics and Space Administration and National Geospatial-Intelligence
  Agency, distributed by the U.S. Geological Survey; public domain. Farr,
  T.G., et al. (2007). *The Shuttle Radar Topography Mission*. Reviews of
  Geophysics 45(2). doi:10.1029/2005RG000183
- In Canada, the Canadian Digital Elevation Model (CDEM), Natural Resources
  Canada, under the Open Government Licence – Canada.

Which data set each zoom level draws on is as Terrain Tiles documents it
(<https://github.com/tilezen/joerd/blob/master/docs/data-sources.md>).

### Attribution required by Terrain Tiles

Terrain Tiles asks for the following attribution wherever its tiles are
used (<https://github.com/tilezen/joerd/blob/master/docs/attribution.md>).
It covers the whole tile set, including data the app's zoom level does not
draw on:

- ArcticDEM terrain data DEM(s) were created from DigitalGlobe, Inc.,
  imagery and funded under National Science Foundation awards 1043681,
  1559691, and 1542736;
- Australia terrain data © Commonwealth of Australia (Geoscience Australia)
  2017;
- Austria terrain data © offene Daten Österreichs – Digitales Geländemodell
  (DGM) Österreich;
- Canada terrain data contains information licensed under the Open
  Government Licence – Canada;
- Europe terrain data produced using Copernicus data and information funded
  by the European Union - EU-DEM layers;
- Global ETOPO1 terrain data U.S. National Oceanic and Atmospheric
  Administration
- Mexico terrain data source: INEGI, Continental relief, 2016;
- New Zealand terrain data Copyright 2011 Crown copyright (c) Land
  Information New Zealand and the New Zealand Government (All rights
  reserved);
- Norway terrain data © Kartverket;
- United Kingdom terrain data © Environment Agency copyright and/or
  database right 2015. All rights reserved;
- United States 3DEP (formerly NED) and global GMTED2010 and SRTM terrain
  data courtesy of the U.S. Geological Survey.

## Satellite picture

The satellite map is NASA's Blue Marble of 2002, "Land Surface, Shallow
Water, and Shaded Topography": a cloud-free, true-colour mosaic of the
whole Earth at a kilometre a pixel, made from months of observations by
the MODIS instrument on the Terra satellite. It is in the public domain.

The copy used is Wikimedia Commons'
(<https://commons.wikimedia.org/wiki/File:Blue_Marble_2002.jpg>). It is
scaled down to cover the globe, and cut at full size into the tiles that
are shown close up.

Credit: NASA Goddard Space Flight Center. Image by Reto Stöckli (land
surface, shallow water, clouds); enhancements by Robert Simmon (ocean
colour, compositing, 3D globes, animation). Data and technical support:
MODIS Land Group; MODIS Science Data Support Team; MODIS Atmosphere Group;
MODIS Ocean Group. Additional data: USGS EROS Data Center (topography);
USGS Terrestrial Remote Sensing Flagstaff Field Center (Antarctica);
Defense Meteorological Satellite Program (city lights).

## Fonts

The menu and the map names are set in Noto Sans, with eighteen more Noto
fonts for other scripts, from the Noto Project
(<https://github.com/notofonts>) and, for Chinese, Japanese and Korean,
Noto Sans CJK (<https://github.com/notofonts/noto-cjk>, © Adobe). They are
under the SIL Open Font License 1.1 (<https://openfontlicense.org>) and
ship unmodified, with the licence, in `assets/fonts`. The source, version
and checksum of each file are in `assets/fonts/PROVENANCE.md`.

Fonts installed with Windows (Arial, Georgia, Segoe UI and others) can also
be chosen in the menu. They are read in place and are not distributed with
the app.

## Libraries and tools

Compiled into the app:

- Zig 0.16 and its standard library (<https://ziglang.org>), MIT licence.
- sokol, through sokol-zig, by Andre Weissflog
  (<https://github.com/floooh/sokol>), zlib licence: the window, input and
  Direct3D 11.
- HarfBuzz 15.2.0 (<https://github.com/harfbuzz/harfbuzz>), MIT-style
  licence: text shaping.
- stb_truetype 1.28 and stb_image 2.34 by Sean Barrett
  (<https://github.com/nothings/stb>), public domain or MIT: font parsing
  and rasterisation, PNG decoding. stb_truetype has one local addition,
  marked in the file: cubic Bézier outlines are converted to quadratics so
  that its distance-field generator accepts OpenType/CFF fonts.
- CDT 1.4.4 by Artem Amirkhanov and contributors
  (<https://github.com/artem-ogre/CDT>), MPL 2.0, unmodified: the Delaunay
  triangulation from which a country's medial axis is found, and the
  constrained Delaunay triangulation of the map (see "Map triangulation").
  Its geometric predicates are by William C. Lenthe, BSD 3-Clause licence,
  after Shewchuk's robust predicates
  (<https://www.cs.cmu.edu/~quake/robust.html>). It also contains a
  selection routine copied from LLVM's libc++.
- utf8proc 2.12.0 (<https://github.com/JuliaStrings/utf8proc>), by Jan
  Behrens and the Public Software Group, now maintained by the Julia
  language's developers, MIT licence: Unicode character properties. Its tables are derived from the Unicode Character Database
  18.0.0 by Unicode, Inc. (<https://www.unicode.org/ucd/>), under the
  Unicode data licence. They give the capitals of names set in uppercase,
  the case folding and decomposition by which a search ignores capitals
  and diacritics, and the grapheme cluster boundaries the search box's
  caret moves by.
- The mingw-w64 runtime (<https://www.mingw-w64.org>), Zope Public License
  2.1, and LLVM's libc++, libc++abi and libunwind
  (<https://libcxx.llvm.org>), Apache 2.0 with LLVM exceptions: the C and
  C++ runtimes Zig links.

Additional resources:

- sokol-shdc by Andre Weissflog (<https://github.com/floooh/sokol-tools>),
  MIT licence: shader cross-compilation.
- Python with NumPy and Pillow: builds the height map.

### Map triangulation

The map's polygons are triangulated ahead of time by CDT, whose
documentation cites these:

- Anglada, M.V. (1997). *An improved incremental algorithm for constructing
  restricted Delaunay triangulations*. Computers & Graphics, 21(2).
- Žalik, B., and Kolingerová, I. (2003). *An incremental construction
  algorithm for Delaunay triangulation using the nearest-point paradigm*.
  International Journal of Geographical Information Science, 17(2).
- Devillers, O., Pion, S., and Teillaud, M. (2002). *Walking in a
  triangulation*. International Journal of Foundations of Computer
  Science, 13(2).
- Liu, J., Yan, J., and Lo, S. (2013). *A new insertion sequence for
  incremental Delaunay triangulation*. Acta Mechanica Sinica, 29.

### Region colours

Each state or province is given one of the seven country colours so that
no two that share a border within a country have the same: greedy graph
colouring, taking the regions with the most neighbours first. The
countries' own colours are Natural Earth's.

- Welsh, D. J. A. and Powell, M. B. (1967). *An upper bound for the
  chromatic number of a graph and its application to timetabling problems*.
  The Computer Journal, 10(1), 85–86.

### Map projections

The height map's source tiles are in Web Mercator. They are resampled to
an equirectangular height map with the tile formula from the OpenStreetMap
wiki (<https://wiki.openstreetmap.org/wiki/Slippy_map_tilenames>).

Web Mercator ends at 85.05° of latitude, and so do the tiles. The ground
within about 5° of each pole is not measured: it is a smooth surface
interpolated from the ground around it.

### Country names

A name follows the country's medial axis, approximated by the Voronoi
vertices of points sampled along its border. The border is simplified by
Ramer–Douglas–Peucker and triangulated by CDT.

- Blum, H. (1967). *A transformation for extracting new descriptors of
  shape*. In Models for the Perception of Speech and Visual Form, MIT
  Press.
- Delaunay, B. (1934). *Sur la sphère vide*. Bulletin de l'Académie des
  Sciences de l'URSS, 6.
- Ramer, U. (1972). *An iterative procedure for the polygonal approximation
  of plane curves*. Computer Graphics and Image Processing, 1(3).
- Douglas, D., and Peucker, T. (1973). *Algorithms for the reduction of the
  number of points required to represent a digitized line or its
  caricature*. Cartographica, 10(2).
  <https://doi.org/10.3138/FM57-6770-U75U-7727>

### Text

Map names are drawn from signed distance fields, after Green. A long name
is broken into lines at a subset of the break opportunities of the Unicode
Line Breaking Algorithm.

- Green, C. (2007). *Improved Alpha-Tested Magnification for Vector
  Textures and Special Effects*. SIGGRAPH 2007 course notes.
  <https://cdn.akamai.steamstatic.com/apps/valve/2007/SIGGRAPH2007_AlphaTestedMagnification.pdf>
- Leroy, R. (ed.) (2026). *Unicode Standard Annex 14: Unicode Line Breaking
  Algorithm*, revision 57. <https://www.unicode.org/reports/tr14/>

### Terrain lighting and shadows

Slopes are shaded by Lambert's cosine law. The glossy highlight of the
globe's varnish is the Blinn-Phong lobe, weighted by Schlick's
approximation of Fresnel reflectance. Seen from far off, ground that is
rough at a scale smaller than a pixel has a wider and dimmer highlight
and softer shading: the variance of its slope is kept in a mipmap, as in
Olano and Baker's LEAN mapping, and lowers the lobe's exponent as in
Toksvig's method. Such ground is also darker, as its slopes shade one
another: by Smith's shadowing function, in the approximation of Walter,
Marschner, Li and Torrance. Cast shadows are ray marched
through the height field, skipping empty space with the maximum mipmap of
Tevs, Ihrke and Seidel, itself a mipmap pyramid after Williams (1983).
The mouse cursor's shadow is cast by shadow mapping, after Williams
(1978), and its edge is softened by Fernando's percentage-closer soft
shadows, sampled along Vogel's spiral. The motion blur of the opening
flight takes its samples at moments that differ from pixel to pixel by
Jimenez's interleaved gradient noise, and the cursor's soft shadow turns
its samples by that noise.

- Blinn, J.F. (1977). *Models of light reflection for computer synthesized
  pictures*. SIGGRAPH '77. <https://doi.org/10.1145/563858.563893>
- Fernando, R. (2005). *Percentage-closer soft shadows*. ACM SIGGRAPH 2005
  Sketches. <https://doi.org/10.1145/1187112.1187153>
- Jimenez, J. (2014). *Next generation post processing in Call of Duty:
  Advanced Warfare*. Advances in Real-Time Rendering in Games, SIGGRAPH
  2014 course. <https://www.iryoku.com/next-generation-post-processing-in-call-of-duty-advanced-warfare/>
- Lambert, J.H. (1760). *Photometria*.
- Olano, M., and Baker, D. (2010). *LEAN mapping*. Symposium on
  Interactive 3D Graphics and Games, 181-188.
  <https://doi.org/10.1145/1730804.1730834>
- Schlick, C. (1994). *An inexpensive BRDF model for physically-based
  rendering*. Computer Graphics Forum 13(3), 233-246.
  <https://doi.org/10.1111/1467-8659.1330233>
- Smith, B.G. (1967). *Geometrical shadowing of a random rough surface*.
  IEEE Transactions on Antennas and Propagation 15(5), 668-671.
  <https://doi.org/10.1109/TAP.1967.1138991>
- Tevs, A., Ihrke, I., and Seidel, H.-P. (2008). *Maximum mipmaps for
  fast, accurate, and scalable dynamic height field rendering*. Symposium
  on Interactive 3D Graphics and Games. <https://doi.org/10.1145/1342250.1342279>
- Toksvig, M. (2005). *Mipmapping normal maps*. Journal of Graphics
  Tools 10(3), 65-71. <https://doi.org/10.1080/2151237X.2005.10129203>
- Vogel, H. (1979). *A better way to construct the sunflower head*.
  Mathematical Biosciences 44(3-4), 179-189.
  <https://doi.org/10.1016/0025-5564(79)90080-4>
- Walter, B., Marschner, S.R., Li, H., and Torrance, K.E. (2007).
  *Microfacet models for refraction through rough surfaces*. Rendering
  Techniques 2007 (Eurographics Symposium on Rendering), 195-206.
  <https://doi.org/10.2312/EGWR/EGSR07/195-206>
- Williams, L. (1978). *Casting curved shadows on curved surfaces*.
  SIGGRAPH '78. <https://doi.org/10.1145/800248.807402>
- Williams, L. (1983). *Pyramidal parametrics*. SIGGRAPH '83.
  <https://doi.org/10.1145/800059.801126>

### Texture compression

The satellite picture is stored in BC1 (S3TC, DXT1), the block format
graphics cards read directly. The encoder fits each block's two colours to
the ends of the block's principal axis, the "range fit" of libsquish.

- Iourcha, K.I., Nayak, K.S., and Hong, Z. (1999). *System and method for
  fixed-rate block-based image compression with inferred pixel values*.
  U.S. Patent 5,956,431 (expired 2017).
- Brown, S. *libsquish*, an open-source DXT compression library.
  <https://sources.debian.org/src/libsquish/>

### Flag cloth

The flag is simulated cloth: a grid of point masses with the structural,
shear and flexion links of Provot's mass-spring model, moved by Verlet
integration and held together by relaxing the links, which is Jakobsen's
scheme. The flags hang on a halyard, one rope simulated the same way from
the top of the pole to the cleat. Each flag's hoist is held to the rope at
a distance along it, and a flag is hoisted or hauled down by changing that
distance. The rope is kept from stretching by long-range attachments, the
method of Kim, Chentanez and Müller-Fischer. On a modelled flagpole the
halyard's other fall, from the cleat back up to the sheave, is a rope
simulated by Jakobsen's scheme too, in the same air, and kept taut by the
same long-range attachments. It collides with the
flagpole's model face by face, by the nearest point of each triangle as
Ericson's book finds it.

The air about the flag is simulated as well: its velocity on a grid, moved
by the method of Stam's "Stable Fluids", with the vorticity confinement of
Fedkiw, Stam and Jensen keeping its eddies alive. The air goes round the
cloth and the pole, and the cloth is pushed by the air beside it. The wind's
gusts and its veering follow Perlin noise, and a flag starts and stops on the
halyard by the quintic curve of the same paper.

- Ericson, C. (2005). *Real-Time Collision Detection*. Morgan Kaufmann,
  section 5.1.5, "Closest Point on Triangle to Point".
- Fedkiw, R., Stam, J. and Jensen, H. W. (2001). *Visual Simulation of
  Smoke*. SIGGRAPH '01, 15-22. <https://doi.org/10.1145/383259.383260>
- Jakobsen, T. (2001). *Advanced Character Physics*. Game Developers
  Conference 2001.
  <https://www.gamedeveloper.com/programming/advanced-character-physics>
- Kim, T.-Y., Chentanez, N. and Müller-Fischer, M. (2012). *Long Range
  Attachments - A Method to Simulate Inextensible Clothing in Computer
  Games*. Eurographics/ACM SIGGRAPH Symposium on Computer Animation,
  305-310. <https://doi.org/10.2312/SCA/SCA12/305-310>
- Perlin, K. (2002). *Improving Noise*. ACM Transactions on Graphics 21(3),
  681-682. <https://doi.org/10.1145/566654.566636>
- Provot, X. (1995). *Deformation Constraints in a Mass-Spring Model to
  Describe Rigid Cloth Behavior*. Graphics Interface '95, 147-154.
  <https://doi.org/10.20380/GI1995.17>
- Stam, J. (1999). *Stable Fluids*. SIGGRAPH '99, 121-128.
  <https://doi.org/10.1145/311535.311548>

### Picking

The place under the cursor is found by a point-in-polygon test with the
even-odd rule.

- Shimrat, M. (1962). *Algorithm 112: Position of point relative to
  polygon*. Communications of the ACM, 5(8).
  <https://doi.org/10.1145/368637.368653>

### Camera

The flight to a searched place was written with van Wijk and Nuij's paper
as background. It does not follow their optimal path.

- van Wijk, J.J., and Nuij, W.A.A. (2003). *Smooth and efficient zooming
  and panning*. IEEE Symposium on Information Visualization.
  <https://doi.org/10.1109/INFVIS.2003.1249004>

### User interface

This text is a CommonMark subset (<https://spec.commonmark.org/>). Typing
with an input method editor goes through the
Win32 Input Method Manager
(<https://learn.microsoft.com/en-us/windows/win32/intl/input-method-manager>).

The search box moves its caret by extended grapheme clusters, which
utf8proc finds by the rules of the annex.

- Hadley, J. (ed.) (2026). *Unicode Standard Annex 29: Unicode Text
  Segmentation*, revision 49. <https://www.unicode.org/reports/tr29/>

## Additional sources

Read while the app was written or checked, but not a source of anything in
it:

- Natural Earth's terms of use and download pages.
- The Terrain Tiles registry entry and attribution document.
- The sokol-zig README.
- Red Blob Games, "Labels on Maps"
  (<https://redblobgames.com/blog/2024-08-20-labels-on-maps>) and "Map
  Typography" (<https://www.redblobgames.com/x/2428-map-typography/>), as
  background on map lettering.
- "Endonyms of the World", a map by Beth Mallory (2017), CC BY-SA 4.0
  (<https://commons.wikimedia.org/wiki/File:Endonyms_of_the_World.svg>): a
  second opinion on which name each country goes by.

## Licence texts

These licences must accompany the app. They are embedded in it and shown
below, from these files:

- HarfBuzz: `third_party/harfbuzz/COPYING`
- Zig: `licences/zig.txt`
- mingw-w64 runtime: `licences/mingw-w64.txt`
- sokol and sokol-zig: `licences/sokol.txt`, `licences/sokol-zig.txt`
- stb: `licences/stb.txt`
- utf8proc and its Unicode data: `licences/utf8proc.md`
- CDT: `third_party/CDT/LICENSE`, and for its geometric predicates
  `licences/cdt-predicates.txt`
- Noto fonts: `assets/fonts/OFL.txt`
