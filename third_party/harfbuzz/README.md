# HarfBuzz

The text shaper: it turns a run of text in one font into the glyphs to draw
and where to put them (Arabic joining forms, Indic conjuncts and reordering,
kerning, right-to-left order). The app calls it from `src/shaping.zig`.

- Version: 15.2.0
- Source: <https://github.com/harfbuzz/harfbuzz/releases/download/15.2.0/harfbuzz-15.2.0.tar.xz>
- SHA-256 of that archive: `e2ec49090744383cdbe7df808c1cedaafba06a97be8dc4211fe546ba585f12cb`
- Retrieved: 2026-12-26
- Licence: the "Old MIT" licence, in `COPYING`.

What is here is the archive's `COPYING` and, from its `src` folder, the
library's own `.cc`, `.hh` and `.h` files, unaltered. Left out: the tests,
tools and build scripts, and the `rust`, `wasm` and `ms-use` folders.

The build compiles one file, `src/harfbuzz.cc`, which includes all the
others (see `build.zig`). To update: unpack a newer archive's `src` over
this one and change the lines above.

It is vendored like this, rather than fetched by `zig build`, because the
archive contains a symbolic link, which Zig cannot unpack on Windows
without administrator rights.
