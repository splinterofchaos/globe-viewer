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
const labels = @import("labels.zig");
const codepoints_zig = @import("codepoints.zig");
const shaping = @import("shaping.zig");
const faces_zig = @import("faces.zig");
const Codepoint = codepoints_zig.Codepoint;
const Faces = faces_zig.Faces;
const Allocator = std.mem.Allocator;

const atlas_size = 2048;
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
    /// A glyph was wanted that there was no room left for.
    full: bool = false,

    const Key = struct { face: u8, glyph: u32 };

    /// `font_path` is the font, and `fallback_paths` the fonts that lend it
    /// the glyphs it lacks; they are read when first needed.
    pub fn init(gpa: Allocator, io: std.Io, font_path: []const u8, fallback_paths: []const []const u8) !SdfFont {
        var faces: Faces = try .open(gpa, io, font_path, fallback_paths, .{ .em_pixels = em_pixels });
        errdefer faces.deinit();
        const pixels = try gpa.alloc(u8, atlas_size * atlas_size);
        errdefer gpa.free(pixels);
        clear(pixels);

        const middle_of_block = (@as(f32, atlas_size) - solid_block / 2) / atlas_size;
        return .{
            .gpa = gpa,
            .faces = faces,
            .pixels = pixels,
            .solid_uv = .{ middle_of_block, middle_of_block },
            .texture = try texture.fromPixels(gpa, pixels, .{ atlas_size, atlas_size }, .gray),
        };
    }

    pub fn deinit(font: *SdfFont) void {
        font.pictures.deinit(font.gpa);
        font.gpa.free(font.pixels);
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
    }

    /// Sends the atlas to the GPU again if glyphs have been added to it.
    /// To be called after names have been laid out and before they are drawn.
    pub fn upload(font: *SdfFont) void {
        if (!font.out_of_date) return;
        const new = texture.fromPixels(font.gpa, font.pixels, .{ atlas_size, atlas_size }, .gray) catch return;
        font.texture.deinit();
        font.texture = new;
        font.out_of_date = false;
    }

    /// This font as labels.zig sees it. The font must stay where it is in
    /// memory for as long as the result is used.
    pub fn forLabels(font: *SdfFont) labels.Font {
        return .{ .context = font, .writeFn = write, .solid_uv = font.solid_uv };
    }

    /// Sets a name out as a line of glyphs, each with its picture. False if
    /// the fonts cannot write all of it, or the atlas has no room.
    fn write(context: *anyopaque, text: []const Codepoint, line: *labels.Line) bool {
        const font: *SdfFont = @ptrCast(@alignCast(context));
        var shaped: shaping.Line = .{};
        if (!shaping.shape(&font.faces, text, &shaped)) return false;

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
