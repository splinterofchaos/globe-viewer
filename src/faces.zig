//! Font files, read and ready to take glyphs from: a chosen font and the
//! fallback fonts that lend it the glyphs it lacks, such as Japan's own
//! name in a font with no Japanese. This is "font fallback", the way
//! browsers and operating systems show text in mixed scripts.
//!
//! Both of the app's fonts are built on this: the names on the map
//! (sdf_font.zig) and the menu's text (text.zig). Which files there are to
//! fall back on is in fonts.zig.

const std = @import("std");
const Codepoint = @import("codepoints.zig").Codepoint;
const Shaper = @import("shaping.zig").Shaper;
const Allocator = std.mem.Allocator;

// stb_truetype, compiled from src/stb.c
/// stbtt_fontinfo, which this app only ever hands back to stb_truetype.
pub const FontInfo = extern struct { storage: [64]usize };
extern fn stbtt_GetFontOffsetForIndex(data: [*]const u8, index: c_int) c_int;
extern fn stbtt_InitFont(info: *FontInfo, data: [*]const u8, offset: c_int) c_int;
extern fn stbtt_ScaleForMappingEmToPixels(info: *const FontInfo, pixels: f32) f32;
extern fn stbtt_ScaleForPixelHeight(info: *const FontInfo, pixels: f32) f32;
extern fn stbtt_FindGlyphIndex(info: *const FontInfo, codepoint: c_int) c_int;
extern fn stbtt_GetCodepointBox(info: *const FontInfo, codepoint: c_int, x0: *c_int, y0: *c_int, x1: *c_int, y1: *c_int) c_int;
pub extern fn stbtt_GetCodepointHMetrics(info: *const FontInfo, codepoint: c_int, advance: *c_int, left_side_bearing: *c_int) void;
/// A glyph is one of the font's outlines, known by its index in the font.
/// Most code points map to one each, which is what the functions above look up;
/// shaping.zig says which glyphs a whole name is drawn with.
pub extern fn stbtt_GetGlyphSDF(info: *const FontInfo, scale: f32, glyph: c_int, padding: c_int, on_edge_value: u8, pixel_dist_scale: f32, width: *c_int, height: *c_int, x_offset: *c_int, y_offset: *c_int) ?[*]u8;
pub extern fn stbtt_FreeSDF(bitmap: [*]u8, userdata: ?*anyopaque) void;
pub extern fn stbtt_GetCodepointBitmapBox(info: *const FontInfo, codepoint: c_int, scale_x: f32, scale_y: f32, x0: *c_int, y0: *c_int, x1: *c_int, y1: *c_int) void;
pub extern fn stbtt_MakeCodepointBitmap(info: *const FontInfo, output: [*]u8, width: c_int, height: c_int, stride: c_int, scale_x: f32, scale_y: f32, codepoint: c_int) void;

/// How large a font's glyphs are to be: by its em (the square its
/// glyphs are designed in), or by the height of a line of its text.
pub const Size = union(enum) { em_pixels: f32, line_pixels: f32 };

/// One font file, read and ready to take glyphs from.
pub const Face = struct {
    bytes: []u8,
    info: FontInfo,
    /// From the font's own units to pixels.
    scale: f32,
    /// The font's cap height (the height of its capital H) in pixels.
    /// Measuring glyphs in these brings glyphs from different fonts to the
    /// same size.
    cap_height_pixels: f32,
    /// The same font as the text shaper holds it (shaping.zig).
    shaper: *Shaper,

    /// A font for one script (Armenian, Thai...) often has no Latin
    /// glyphs, and so no capital H to measure. Its glyphs are then sized
    /// as they would be in a line of text set in both fonts at one size:
    /// `beside` is the chosen font, and its cap height is used.
    pub fn open(gpa: Allocator, io: std.Io, path: []const u8, size: Size, beside: ?*const Face) !Face {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited);
        errdefer gpa.free(bytes);
        var info: FontInfo = undefined;
        const offset = stbtt_GetFontOffsetForIndex(bytes.ptr, 0);
        if (offset < 0 or stbtt_InitFont(&info, bytes.ptr, offset) == 0) return error.NotAFont;
        const scale = switch (size) {
            .em_pixels => |pixels| stbtt_ScaleForMappingEmToPixels(&info, pixels),
            .line_pixels => |pixels| stbtt_ScaleForPixelHeight(&info, pixels),
        };

        var x0: c_int = 0;
        var y0: c_int = 0;
        var x1: c_int = 0;
        var y1: c_int = 0;
        const has_capital = stbtt_FindGlyphIndex(&info, 'H') != 0 and stbtt_GetCodepointBox(&info, 'H', &x0, &y0, &x1, &y1) != 0 and y1 > 0;
        const cap_height_pixels = if (has_capital)
            @as(f32, @floatFromInt(y1)) * scale
        else if (beside) |other|
            other.cap_height_pixels
        else
            return error.NotAFont;
        return .{ .bytes = bytes, .info = info, .scale = scale, .cap_height_pixels = cap_height_pixels, .shaper = try .create(bytes) };
    }

    pub fn close(face: Face, gpa: Allocator) void {
        face.shaper.destroy();
        gpa.free(face.bytes);
    }

    pub fn has(face: *const Face, codepoint: Codepoint) bool {
        return stbtt_FindGlyphIndex(&face.info, codepoint) != 0;
    }

    /// The size of the font's em in pixels.
    fn emPixels(face: *const Face) f32 {
        return face.scale / stbtt_ScaleForMappingEmToPixels(&face.info, 1);
    }
};

/// The chosen font and its fallbacks. A fallback is only read from disk
/// once a code point is wanted that none of the fonts before it has, since
/// some of them are large.
pub const Faces = struct {
    gpa: Allocator,
    io: std.Io,
    chosen: Face,
    fallback_paths: []const []const u8,
    /// As many of the fallbacks as have been tried so far; null for one
    /// that could not be read.
    fallbacks: std.ArrayList(?Face) = .empty,

    /// The fallbacks are set at the same em as the chosen font.
    pub fn open(gpa: Allocator, io: std.Io, font_path: []const u8, fallback_paths: []const []const u8, size: Size) !Faces {
        var faces: Faces = .{ .gpa = gpa, .io = io, .chosen = try Face.open(gpa, io, font_path, size, null), .fallback_paths = fallback_paths };
        errdefer faces.chosen.close(gpa);
        try faces.fallbacks.ensureTotalCapacity(gpa, fallback_paths.len);
        return faces;
    }

    /// The first of the fonts that has the code point, if any has.
    pub fn withCodepoint(faces: *Faces, codepoint: Codepoint) ?*const Face {
        return faces.at(faces.indexWithCodepoint(codepoint, 0) orelse return null);
    }

    /// The same, as the font's number: 0 for the chosen font, 1 for the
    /// first fallback, and so on. The font numbered `first` is tried
    /// before all the others.
    pub fn indexWithCodepoint(faces: *Faces, codepoint: Codepoint, first: usize) ?usize {
        if (first != 0) if (faces.fallbackAt(first)) |face| if (face.has(codepoint)) return first;
        if (faces.chosen.has(codepoint)) return 0;
        for (1..faces.fallback_paths.len + 1) |index| {
            const face = faces.fallbackAt(index) orelse continue;
            if (face.has(codepoint)) return index;
        }
        return null;
    }

    /// The fallback with a number (1 for the first), read from disk with
    /// those before it if it has not been; null if it cannot be read.
    fn fallbackAt(faces: *Faces, index: usize) ?*const Face {
        if (index > faces.fallback_paths.len) return null;
        while (faces.fallbacks.items.len < index) {
            const size: Size = .{ .em_pixels = faces.chosen.emPixels() };
            const path = faces.fallback_paths[faces.fallbacks.items.len];
            faces.fallbacks.appendAssumeCapacity(Face.open(faces.gpa, faces.io, path, size, &faces.chosen) catch null);
        }
        return if (faces.fallbacks.items[index - 1]) |*face| face else null;
    }

    /// The font with a number that `indexWithCodepoint` gave.
    pub fn at(faces: *const Faces, index: usize) *const Face {
        return if (index == 0) &faces.chosen else &faces.fallbacks.items[index - 1].?;
    }

    pub fn deinit(faces: *Faces) void {
        faces.chosen.close(faces.gpa);
        for (faces.fallbacks.items) |fallback| {
            if (fallback) |face| face.close(faces.gpa);
        }
        faces.fallbacks.deinit(faces.gpa);
    }
};
