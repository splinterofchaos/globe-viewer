//! A font for the names on the map, which have to stay sharp from a few
//! pixels tall to hundreds.
//!
//! The menu's font (text.zig) is a picture of each character at one size,
//! and turns blurry when magnified. Here each glyph is stored as a
//! "distance field" instead: every pixel of its picture holds how far that
//! spot is from the glyph's outline (above half inside it, below half
//! outside). The label shader draws the glyph by asking "is this pixel
//! inside the outline?", which gives a crisp edge at any size, and a soft
//! halo round the glyphs for free.
//!
//! Which glyphs a name is drawn with is the shaper's business
//! (shaping.zig). A glyph's picture is made the first time a name needs
//! it, and kept in the atlas from then on. The atlas on the GPU is then
//! out of date, until `upload` sends it again.
//!
//! Reference: Green, C. (2007). Improved Alpha-Tested Magnification for
//! Vector Textures and Special Effects. SIGGRAPH 2007 course notes.
//! https://cdn.akamai.steamstatic.com/apps/valve/2007/SIGGRAPH2007_AlphaTestedMagnification.pdf

const std = @import("std");
const texture = @import("texture.zig");
const mipmap = @import("mipmap.zig");
const labels = @import("labels.zig");
const codepoints_zig = @import("codepoints.zig");
const shaping = @import("shaping.zig");
const faces_zig = @import("faces.zig");
const Codepoint = codepoints_zig.Codepoint;
const Faces = faces_zig.Faces;
const Allocator = std.mem.Allocator;

const atlas_size = 4096;
/// The size the glyphs are drawn at in the atlas.
const em_pixels = 64;
/// How many pixels beyond a glyph's outline its picture extends, which is
/// as far as the halo can reach: a quarter of the em.
const padding = 16;
/// The value stored exactly on the outline.
pub const on_edge = 128;
/// The side of the solid block in the atlas's corner.
const solid_block = 32;

pub const SdfFont = struct {
    gpa: Allocator,
    /// The font and the fallback fonts that lend it glyphs.
    faces: Faces,

    /// The atlas: one byte a pixel, `atlas_size` pixels each way. Glyphs
    /// go in rows, left to right and top to bottom, from the pen.
    pixels: []u8,
    pen_x: usize = 1,
    pen_y: usize = 1,
    row_height: usize = 0,
    /// The glyphs drawn so far, by font and by number in that font.
    pictures: std.AutoHashMapUnmanaged(Key, labels.Glyph) = .empty,
    /// A spot in the atlas that is solid, for drawing plain shapes.
    solid_uv: [2]f32,

    texture: texture.Texture,
    /// Glyphs have been drawn that the atlas on the GPU does not have.
    out_of_date: bool = false,
    /// The atlas with its mipmaps, as the GPU takes it, made ahead of
    /// `upload` by `prepareUpload`; and whether glyphs have been drawn
    /// since, which it does not have.
    prepared: ?mipmap.Chain(u8) = null,
    prepared_is_stale: bool = false,
    /// A glyph was wanted that there was no room left for.
    full: bool = false,

    io: std.Io,
    /// The file the atlas is kept in between runs (`save`), if any.
    kept_path: ?[]const u8,
    /// The countries whose names are set in a font of their own before
    /// the chosen one: that font's number among the fallbacks.
    country_faces: []const CountryFace = &.{},
    /// Glyphs have been drawn that the file does not have.
    unsaved: bool = false,

    const Key = struct { face: u8, glyph: u32 };

    /// `font_path` is the font, and `fallback_paths` the fonts that lend it
    /// the glyphs it lacks; they are read when first needed. `kept_path`,
    /// which must outlive the font, is where its atlas is kept between
    /// runs: making a glyph's distance field is slow, and the glyphs of
    /// one run are mostly those of the last.
    pub const CountryFace = struct { country: [4]u8, face: u8 };

    pub fn init(gpa: Allocator, io: std.Io, font_path: []const u8, fallback_paths: []const []const u8, kept_path: ?[]const u8) !SdfFont {
        var faces: Faces = try .open(gpa, io, font_path, fallback_paths, .{ .em_pixels = em_pixels });
        errdefer faces.deinit();
        const pixels = try gpa.alloc(u8, atlas_size * atlas_size);
        errdefer gpa.free(pixels);
        clear(pixels);

        const middle_of_block = (@as(f32, atlas_size) - solid_block / 2) / atlas_size;
        var font: SdfFont = .{
            .gpa = gpa,
            .faces = faces,
            .pixels = pixels,
            .solid_uv = .{ middle_of_block, middle_of_block },
            .texture = try texture.fromPixels(gpa, pixels, .{ atlas_size, atlas_size }, .gray),
            .io = io,
            .kept_path = kept_path,
        };
        font.loadKept() catch font.startAgain();
        font.unsaved = false;
        return font;
    }

    /// The head of the file an atlas is kept in. After it come
    /// `glyph_count` of `KeptGlyph`, then the atlas's pixels.
    const Kept = extern struct {
        magic: [8]u8 = kept_magic,
        /// Of the fonts, and of everything else the pictures depend on.
        fingerprint: u64,
        pen_x: u32,
        pen_y: u32,
        row_height: u32,
        glyph_count: u32,
    };
    const kept_magic = "GlobeSDF".*;
    const KeptGlyph = extern struct {
        face: u32,
        glyph: u32,
        /// `labels.Glyph`'s fields, in their order.
        picture: [9]f32,
    };

    /// Changes whenever a kept atlas would no longer be right: another
    /// font file, other fallback fonts or another order of them (a glyph
    /// is known by its font's number), or other sizes of picture.
    fn fingerprint(font: *const SdfFont) u64 {
        var hash: std.hash.Wyhash = .init(atlas_size ^ (em_pixels << 16) ^ (padding << 32) ^ (on_edge << 40));
        hash.update(font.faces.chosen.bytes);
        for (font.faces.fallback_paths) |path| {
            hash.update(std.fs.path.basename(path));
            const size: u64 = if (std.Io.Dir.cwd().statFile(font.io, path, .{})) |stat| stat.size else |_| 0;
            hash.update(std.mem.asBytes(&size));
        }
        return hash.final();
    }

    /// Takes the atlas and its glyphs from the file of an earlier run.
    fn loadKept(font: *SdfFont) !void {
        const path = font.kept_path orelse return;
        const bytes = std.Io.Dir.cwd().readFileAllocOptions(font.io, path, font.gpa, .unlimited, .of(Kept), null) catch |err| switch (err) {
            error.FileNotFound => return,
            else => return err,
        };
        defer font.gpa.free(bytes);
        if (bytes.len < @sizeOf(Kept)) return error.NotAKeptAtlas;
        const head: *const Kept = @ptrCast(bytes.ptr);
        if (!std.mem.eql(u8, &head.magic, &kept_magic) or head.fingerprint != font.fingerprint()) return error.NotAKeptAtlas;
        const glyph_bytes = @as(usize, head.glyph_count) * @sizeOf(KeptGlyph);
        if (bytes.len != @sizeOf(Kept) + glyph_bytes + font.pixels.len) return error.NotAKeptAtlas;

        const glyphs: []const KeptGlyph = @alignCast(std.mem.bytesAsSlice(KeptGlyph, bytes[@sizeOf(Kept)..][0..glyph_bytes]));
        try font.pictures.ensureTotalCapacity(font.gpa, head.glyph_count);
        for (glyphs) |kept| {
            const p = kept.picture;
            font.pictures.putAssumeCapacity(.{ .face = @intCast(kept.face), .glyph = kept.glyph }, .{ .x0 = p[0], .y0 = p[1], .x1 = p[2], .y1 = p[3], .margin = p[4], .u0 = p[5], .v0 = p[6], .u1 = p[7], .v1 = p[8] });
        }
        @memcpy(font.pixels, bytes[@sizeOf(Kept) + glyph_bytes ..]);
        font.pen_x = head.pen_x;
        font.pen_y = head.pen_y;
        font.row_height = head.row_height;
        font.out_of_date = true;
        font.prepared_is_stale = true;
    }

    /// Keeps the atlas for the next run, if it has glyphs the file lacks.
    /// A failure only costs the next run its time.
    pub fn save(font: *SdfFont) void {
        if (!font.unsaved) return;
        font.writeKept() catch |err| std.log.warn("could not keep the names' glyphs for next time: {s}", .{@errorName(err)});
    }

    fn writeKept(font: *SdfFont) !void {
        const path = font.kept_path orelse return;
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(font.gpa);
        try bytes.ensureTotalCapacity(font.gpa, @sizeOf(Kept) + font.pictures.count() * @sizeOf(KeptGlyph) + font.pixels.len);
        const head: Kept = .{
            .fingerprint = font.fingerprint(),
            .pen_x = @intCast(font.pen_x),
            .pen_y = @intCast(font.pen_y),
            .row_height = @intCast(font.row_height),
            .glyph_count = font.pictures.count(),
        };
        bytes.appendSliceAssumeCapacity(std.mem.asBytes(&head));
        var pictures = font.pictures.iterator();
        while (pictures.next()) |entry| {
            const g = entry.value_ptr.*;
            const kept: KeptGlyph = .{ .face = entry.key_ptr.face, .glyph = entry.key_ptr.glyph, .picture = .{ g.x0, g.y0, g.x1, g.y1, g.margin, g.u0, g.v0, g.u1, g.v1 } };
            bytes.appendSliceAssumeCapacity(std.mem.asBytes(&kept));
        }
        bytes.appendSliceAssumeCapacity(font.pixels);

        const cwd = std.Io.Dir.cwd();
        if (std.fs.path.dirname(path)) |folder| try cwd.createDirPath(font.io, folder);
        try cwd.writeFile(font.io, .{ .sub_path = path, .data = bytes.items });
        font.unsaved = false;
    }

    pub fn deinit(font: *SdfFont) void {
        font.pictures.deinit(font.gpa);
        font.gpa.free(font.pixels);
        if (font.prepared) |chain| chain.deinit(font.gpa);
        font.faces.deinit();
        font.texture.deinit();
    }

    /// An empty atlas, but for a solid block in the corner ("deep inside a
    /// glyph"), for drawing plain lines with the label shader.
    fn clear(pixels: []u8) void {
        @memset(pixels, 0);
        for (atlas_size - solid_block..atlas_size) |y| @memset(pixels[y * atlas_size + atlas_size - solid_block ..][0..solid_block], 255);
    }

    /// Forgets every glyph drawn so far, to make room when the atlas is
    /// full. Names laid out before this have to be laid out again.
    pub fn startAgain(font: *SdfFont) void {
        font.pictures.clearRetainingCapacity();
        clear(font.pixels);
        font.pen_x = 1;
        font.pen_y = 1;
        font.row_height = 0;
        font.full = false;
        font.out_of_date = true;
        font.prepared_is_stale = true;
        font.unsaved = true;
    }

    /// Sends the atlas to the GPU again if glyphs have been added to it.
    /// To be called after names have been laid out and before they are drawn.
    pub fn upload(font: *SdfFont) void {
        if (!font.out_of_date) return;
        if (font.prepared == null or font.prepared_is_stale) font.prepareUpload();
        const chain = font.prepared orelse return;
        font.prepared = null;
        defer chain.deinit(font.gpa);
        const new = texture.fromGrayChain(chain);
        font.texture.deinit();
        font.texture = new;
        font.out_of_date = false;
    }

    /// Makes the atlas's mipmaps, which takes tens of milliseconds: for
    /// the thread that drew the glyphs to call when it is done, so that
    /// `upload` has only to hand them over.
    pub fn prepareUpload(font: *SdfFont) void {
        if (font.prepared) |old| old.deinit(font.gpa);
        font.prepared = mipmap.build(u8, 1, font.gpa, font.pixels, .{ atlas_size, atlas_size }, .average) catch null;
        font.prepared_is_stale = false;
    }

    /// This font as labels.zig sees it. The font must stay where it is in
    /// memory for as long as the result is used.
    pub fn forLabels(font: *SdfFont) labels.Font {
        return .{ .context = font, .writeFn = write, .solid_uv = font.solid_uv };
    }

    /// Sets a name out as a line of glyphs, each with its picture. False if
    /// the fonts cannot write all of it, or the atlas has no room.
    fn write(context: *anyopaque, country: [4]u8, text: []const Codepoint, line: *labels.Line) bool {
        const font: *SdfFont = @ptrCast(@alignCast(context));
        const first: usize = for (font.country_faces) |own| {
            if (std.mem.eql(u8, &own.country, &country)) break own.face;
        } else 0;
        var shaped: shaping.Line = .{};
        if (!shaping.shape(&font.faces, text, first, &shaped)) return false;

        line.* = .{ .length = shaped.length, .clusters = shaped.clusters, .gaps = shaped.gaps };
        for (shaped.slice()) |glyph| {
            line.glyphs[line.count] = .{
                .picture = font.picture(glyph.face, glyph.index) catch return false,
                .x = glyph.x,
                .y = glyph.y,
                .advance = glyph.advance,
                .gaps_before = glyph.gaps_before,
                .square = codepoints_zig.isSquare(text[glyph.cluster]),
            };
            line.count += 1;
        }
        return true;
    }

    /// A glyph's picture, drawn into the atlas if it is not there yet.
    fn picture(font: *SdfFont, face_index: u8, glyph_index: u32) !labels.Glyph {
        const key: Key = .{ .face = face_index, .glyph = glyph_index };
        if (font.pictures.get(key)) |known| return known;

        const face = font.faces.at(face_index);
        var glyph: labels.Glyph = .{};
        var w: c_int = 0;
        var h: c_int = 0;
        var x_offset: c_int = 0;
        var y_offset: c_int = 0;
        // A space has no picture.
        if (faces_zig.stbtt_GetGlyphSDF(&face.info, face.scale, @intCast(glyph_index), padding, on_edge, @as(f32, on_edge) / padding, &w, &h, &x_offset, &y_offset)) |sdf| {
            defer faces_zig.stbtt_FreeSDF(sdf, null);
            const width: usize = @intCast(w);
            const height: usize = @intCast(h);

            if (font.pen_x + width + 1 > atlas_size) {
                font.pen_x = 1;
                font.pen_y += font.row_height + 1;
                font.row_height = 0;
            }
            // The bottom rows are kept for the solid block.
            if (width + 2 > atlas_size or font.pen_y + height + 1 > atlas_size - solid_block - 1) {
                font.full = true;
                return error.FontAtlasFull;
            }
            for (0..height) |row| @memcpy(font.pixels[(font.pen_y + row) * atlas_size + font.pen_x ..][0..width], sdf[row * width ..][0..width]);
            font.out_of_date = true;
            font.prepared_is_stale = true;
            font.unsaved = true;

            // stb gives the picture's top-left corner relative to the pen, y downward.
            glyph.x0 = @as(f32, @floatFromInt(x_offset)) / face.cap_height_pixels;
            glyph.x1 = @as(f32, @floatFromInt(x_offset + w)) / face.cap_height_pixels;
            glyph.y1 = -@as(f32, @floatFromInt(y_offset)) / face.cap_height_pixels;
            glyph.y0 = -@as(f32, @floatFromInt(y_offset + h)) / face.cap_height_pixels;
            glyph.margin = padding / face.cap_height_pixels;
            glyph.u0 = @as(f32, @floatFromInt(font.pen_x)) / atlas_size;
            glyph.u1 = @as(f32, @floatFromInt(font.pen_x + width)) / atlas_size;
            glyph.v0 = @as(f32, @floatFromInt(font.pen_y)) / atlas_size;
            glyph.v1 = @as(f32, @floatFromInt(font.pen_y + height)) / atlas_size;

            font.pen_x += width + 1;
            font.row_height = @max(font.row_height, height);
        }
        try font.pictures.put(font.gpa, key, glyph);
        return glyph;
    }
};
