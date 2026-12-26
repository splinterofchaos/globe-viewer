//! The font of the menu and the name tag: pictures of its characters in an
//! atlas texture, from which canvas.zig draws text one textured quad per
//! character.
//!
//! The characters of western European languages (Latin-1) are drawn into
//! the atlas at the start. Any other is drawn the first time it is asked
//! for, from the font itself or from the first fallback font that has it
//! (faces.zig), so that a name typed in Japanese can be shown. The atlas
//! on the GPU is then out of date, until `upload` sends it again.

const std = @import("std");
const sg = @import("sokol").gfx;
const faces_zig = @import("faces.zig");
const Faces = faces_zig.Faces;
const Allocator = std.mem.Allocator;

// stb_truetype, compiled from src/stb.c
pub const BakedChar = extern struct { x0: u16, y0: u16, x1: u16, y1: u16, xoff: f32, yoff: f32, xadvance: f32 };
extern fn stbtt_BakeFontBitmap(data: [*]const u8, offset: c_int, pixel_height: f32, pixels: [*]u8, pw: c_int, ph: c_int, first_char: c_int, num_chars: c_int, chardata: [*]BakedChar) c_int;
extern fn stbtt_GetScaledFontVMetrics(data: [*]const u8, index: c_int, size: f32, ascent: *f32, descent: *f32, line_gap: *f32) void;

/// Latin-1, which is enough for every Natural Earth name.
const first_char = 32;
const num_chars = 256 - first_char;
/// The side of the solid block in the atlas's corner.
const solid_block = 4;

pub const Font = struct {
    gpa: Allocator,
    /// Latin-1.
    glyphs: [num_chars]BakedChar,
    /// The characters drawn since, by their code points. One that no font
    /// has is here too, as a question mark, so it is only looked for once.
    more_glyphs: std.AutoHashMapUnmanaged(u21, BakedChar) = .empty,
    faces: Faces,

    /// The atlas: one byte a pixel, `atlas_size` pixels each way. New
    /// characters go in rows, left to right and top to bottom, from the pen.
    pixels: []u8,
    atlas_size: f32,
    pen_x: usize = 1,
    pen_y: usize,
    row_height: usize = 0,
    /// Characters have been drawn that the atlas on the GPU does not have.
    out_of_date: bool = false,

    /// Distance from the top of a line to its baseline, in pixels.
    ascent: f32,
    line_height: f32,
    image: sg.Image,
    view: sg.View,

    /// `pixel_height` is the height of a line of text in framebuffer
    /// pixels. `fallback_paths` are the fonts that lend this one the
    /// characters it lacks; they are read when first needed.
    pub fn init(gpa: Allocator, io: std.Io, path: []const u8, fallback_paths: []const []const u8, pixel_height: f32) !Font {
        var faces: Faces = try .open(gpa, io, path, fallback_paths, .{ .line_pixels = pixel_height });
        errdefer faces.deinit();
        const ttf = faces.chosen.bytes;

        const size: usize = if (pixel_height > 40) 2048 else 1024;
        const pixels = try gpa.alloc(u8, size * size);
        errdefer gpa.free(pixels);
        @memset(pixels, 0);

        var glyphs: [num_chars]BakedChar = undefined;
        const rows_used = stbtt_BakeFontBitmap(ttf.ptr, 0, pixel_height, pixels.ptr, @intCast(size), @intCast(size), first_char, num_chars, &glyphs);
        if (rows_used <= 0 or rows_used > size - solid_block) return error.FontAtlasTooSmall;

        // A solid block in the corner, for drawing plain rectangles with the text shader.
        for (size - solid_block..size) |y| @memset(pixels[y * size + size - solid_block ..][0..solid_block], 255);

        var ascent: f32 = 0;
        var descent: f32 = 0;
        var line_gap: f32 = 0;
        stbtt_GetScaledFontVMetrics(ttf.ptr, 0, pixel_height, &ascent, &descent, &line_gap);
        var font: Font = .{
            .gpa = gpa,
            .glyphs = glyphs,
            .faces = faces,
            .pixels = pixels,
            .atlas_size = @floatFromInt(size),
            .pen_y = @intCast(rows_used + 1),
            .ascent = ascent,
            .line_height = ascent - descent + line_gap,
            .image = .{},
            .view = .{},
        };
        font.makeImage();
        return font;
    }

    fn makeImage(font: *Font) void {
        const size: i32 = @intFromFloat(font.atlas_size);
        font.image = sg.makeImage(.{
            .width = size,
            .height = size,
            .pixel_format = .R8,
            .data = sg.asRange(font.pixels),
        });
        font.view = sg.makeView(.{ .texture = .{ .image = font.image } });
    }

    /// Sends the atlas to the GPU again if characters have been added to
    /// it. To be called once a frame, after the frame's text has been laid
    /// out and before it is drawn.
    pub fn upload(font: *Font) void {
        if (!font.out_of_date) return;
        font.out_of_date = false;
        sg.destroyView(font.view);
        sg.destroyImage(font.image);
        font.makeImage();
    }

    pub fn glyph(font: *Font, codepoint: u21) BakedChar {
        const unknown = font.glyphs['?' - first_char];
        if (codepoint < 256) return if (codepoint >= first_char) font.glyphs[codepoint - first_char] else unknown;
        if (font.more_glyphs.get(codepoint)) |known| return known;
        const drawn = font.draw(codepoint) orelse unknown;
        font.more_glyphs.put(font.gpa, codepoint, drawn) catch {};
        return drawn;
    }

    /// Whether every character of the text can be shown.
    pub fn canWrite(font: *Font, string: []const u8) bool {
        var codepoints = std.unicode.Utf8View.initUnchecked(string).iterator();
        while (codepoints.nextCodepoint()) |codepoint| {
            if (codepoint >= 256 and font.faces.withCodepoint(codepoint) == null) return false;
        }
        return true;
    }

    /// Draws a character into the atlas. Null if no font has it, or the
    /// atlas is full.
    fn draw(font: *Font, codepoint: u21) ?BakedChar {
        const face = font.faces.withCodepoint(codepoint) orelse return null;
        var advance: c_int = 0;
        var bearing: c_int = 0;
        faces_zig.stbtt_GetCodepointHMetrics(&face.info, codepoint, &advance, &bearing);
        // The picture's corners relative to the pen on the baseline, y downward.
        var x0: c_int = 0;
        var y0: c_int = 0;
        var x1: c_int = 0;
        var y1: c_int = 0;
        faces_zig.stbtt_GetCodepointBitmapBox(&face.info, codepoint, face.scale, face.scale, &x0, &y0, &x1, &y1);
        const width: usize = @intCast(@max(x1 - x0, 0));
        const height: usize = @intCast(@max(y1 - y0, 0));

        const size: usize = @intFromFloat(font.atlas_size);
        if (font.pen_x + width + 1 > size) {
            font.pen_x = 1;
            font.pen_y += font.row_height + 1;
            font.row_height = 0;
        }
        // The bottom rows are kept for the solid block.
        if (width + 2 > size or font.pen_y + height + 1 > size - solid_block - 1) return null;
        if (width > 0 and height > 0) {
            faces_zig.stbtt_MakeCodepointBitmap(&face.info, font.pixels.ptr + font.pen_y * size + font.pen_x, @intCast(width), @intCast(height), @intCast(size), face.scale, face.scale, codepoint);
            font.out_of_date = true;
        }
        const drawn: BakedChar = .{
            .x0 = @intCast(font.pen_x),
            .y0 = @intCast(font.pen_y),
            .x1 = @intCast(font.pen_x + width),
            .y1 = @intCast(font.pen_y + height),
            .xoff = @floatFromInt(x0),
            .yoff = @floatFromInt(y0),
            .xadvance = @as(f32, @floatFromInt(advance)) * face.scale,
        };
        font.pen_x += width + 1;
        font.row_height = @max(font.row_height, height);
        return drawn;
    }

    /// Width of a line of UTF-8 text in pixels.
    pub fn measure(font: *Font, string: []const u8) f32 {
        var width: f32 = 0;
        var codepoints = std.unicode.Utf8View.initUnchecked(string).iterator();
        while (codepoints.nextCodepoint()) |codepoint| width += font.glyph(codepoint).xadvance;
        return width;
    }
};
