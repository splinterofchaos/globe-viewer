//! Shaping: from the code points of a name to the glyphs it is drawn with, and
//! where each one goes along the line.
//!
//! A font holds outlines (glyphs), and for many scripts the mapping from
//! code points to glyphs is not one to one. An Arabic character has up to
//! four joining forms (isolated, initial, medial, final), depending on its
//! neighbours, and the line runs from right to left. In Hindi a vowel may be written
//! before the consonant it follows, and consonants stack into one sign.
//! Combining marks sit above or below their base glyph and have no advance.
//! Even in English, "AV" is set closer together than "AH" (kerning). The
//! rules for all of this are tables inside each font, and reading them is
//! the work of a "shaper". The app uses HarfBuzz, the shaper of browsers
//! and operating systems (third_party/harfbuzz).
//!
//! What is done here around it:
//!
//!   1. Font fallback. Each code point is given the first font that has a
//!      glyph for it (faces.zig); spaces, combining marks and joiners stay
//!      with the font of the code point before them. Neighbours with the same font make a "run".
//!   2. Each run is shaped by HarfBuzz, which also finds its script and
//!      turns a right-to-left run round, so that the glyphs always come
//!      out in visual order: as they are drawn, from the left.
//!   3. The runs are put side by side: from the left, or from the right if
//!      the name starts in a right-to-left script.
//!
//! Every name goes through this, English ones too.

const std = @import("std");
const faces_zig = @import("faces.zig");
const codepoints_zig = @import("codepoints.zig");
const Faces = faces_zig.Faces;
const Codepoint = codepoints_zig.Codepoint;

/// A font as HarfBuzz holds it. Every `faces.Face` has one.
pub const Shaper = opaque {
    /// `bytes` is a font file's contents, which must outlive the shaper.
    pub fn create(bytes: []const u8) !*Shaper {
        const blob = hb_blob_create(bytes.ptr, @intCast(bytes.len), memory_mode_readonly, null, null);
        defer hb_blob_destroy(blob);
        const face = hb_face_create(blob, 0);
        defer hb_face_destroy(face);
        // (HarfBuzz counts references: the font keeps the face, and the
        // face the blob, after these are let go.)
        return hb_font_create(face) orelse error.OutOfMemory;
    }

    pub fn destroy(shaper: *Shaper) void {
        hb_font_destroy(shaper);
    }
};

pub const most_glyphs = codepoints_zig.most_glyphs;

/// One glyph of a shaped name. Lengths are in units of the cap height
/// (the height of a capital H) of the font the name is set in.
pub const Glyph = struct {
    /// Which font: 0 is the chosen one, 1 its first fallback, and so on
    /// (`Faces.at`).
    face: u8,
    /// Which of that font's glyphs.
    index: u32,
    /// Where the pen is when the glyph is drawn: along the line from the
    /// start of the name, and above the line.
    x: f32,
    y: f32,
    /// The glyph's advance (how far it moves the pen); 0 for a combining mark.
    advance: f32,
    /// The glyph's cluster: the index in the text of the first code point
    /// of the grapheme cluster it is drawn for (a base with its combining
    /// marks, or a conjunct). A cluster may take several code points and
    /// several glyphs.
    cluster: u16,
    /// How many of the name's gaps come before it (see `Line.gaps`).
    gaps_before: u16,
};

/// A shaped name: its glyphs in the order they are drawn, from the left.
pub const Line = struct {
    glyphs: [most_glyphs]Glyph = undefined,
    count: usize = 0,
    /// From the start of the first glyph to the end of the last.
    length: f32 = 0,
    /// How many grapheme clusters there are: a base with its combining
    /// marks, or a conjunct of consonants, is one.
    clusters: u16 = 0,
    /// The places where the name may be pulled apart to span more of its
    /// country: between any two clusters, except in scripts whose glyphs
    /// are joined to each other, where it is only at the spaces between
    /// words.
    gaps: u16 = 0,

    pub fn slice(line: *const Line) []const Glyph {
        return line.glyphs[0..line.count];
    }
};

/// Shapes `text` (in logical order) into `line`. False if no font has a
/// glyph for one of its code points, or it is too long; `line` is then worthless.
/// The font numbered `preferred` is tried before the chosen one and the rest.
pub fn shape(faces: *Faces, text: []const Codepoint, preferred: usize, line: *Line) bool {
    line.* = .{};
    if (text.len == 0) return true;
    if (text.len > codepoints_zig.longest) return false;
    const unicode = hb_unicode_funcs_get_default();

    // 1. Which font has each code point.
    var face_of: [codepoints_zig.longest]u8 = undefined;
    var codepoints: [codepoints_zig.longest]u32 = undefined;
    for (text, 0..) |codepoint, i| {
        codepoints[i] = codepoint;
        const script = hb_unicode_script(unicode, codepoint);
        const belongs_to_no_script = script == script_common or script == script_inherited;
        // Joiners and the like are instructions to the shaper, not pictures.
        const is_invisible = hb_unicode_general_category(unicode, codepoint) == category_format;
        if (i > 0 and belongs_to_no_script) {
            const before = face_of[i - 1];
            if (is_invisible or faces.at(before).has(codepoint)) {
                face_of[i] = before;
                continue;
            }
        }
        face_of[i] = @intCast(faces.indexWithCodepoint(codepoint, preferred) orelse return false);
    }

    // 2. and 3. The runs, shaped and put side by side.
    const buffer = hb_buffer_create() orelse return false;
    defer hb_buffer_destroy(buffer);
    const leftward = startsRightToLeft(text);
    var joined = false;
    var remaining = text.len;
    while (remaining > 0) {
        // A name that starts in a right-to-left script has its first run
        // at the right, so its runs are taken from the last to the first.
        var first: usize = undefined;
        var end: usize = undefined;
        if (leftward) {
            end = remaining;
            first = end - 1;
            while (first > 0 and face_of[first - 1] == face_of[end - 1]) first -= 1;
        } else {
            first = text.len - remaining;
            end = first + 1;
            while (end < text.len and face_of[end] == face_of[first]) end += 1;
        }
        remaining -= end - first;

        const face = faces.at(face_of[first]);
        hb_buffer_clear_contents(buffer);
        // The whole text is handed over, with the run marked in it, so
        // that the shaper sees what the run's neighbours are.
        hb_buffer_add_codepoints(buffer, &codepoints, @intCast(text.len), @intCast(first), @intCast(end - first));
        hb_buffer_guess_segment_properties(buffer);
        const script = hb_buffer_get_script(buffer);
        const run_is_joined = for (joined_scripts) |one| {
            if (script == one) break true;
        } else false;
        joined = joined or run_is_joined;
        // Glyphs that are tracked apart are not also tied into ligatures ("fi").
        const features: []const Feature = if (run_is_joined) &.{} else &no_ligatures;
        hb_shape(face.shaper, buffer, features.ptr, @intCast(features.len));

        var count: c_uint = 0;
        const infos = hb_buffer_get_glyph_infos(buffer, &count);
        const positions = hb_buffer_get_glyph_positions(buffer, &count);
        // HarfBuzz measures in the font's own units.
        const unit = face.scale / face.cap_height_pixels;
        for (infos[0..count], positions[0..count]) |info, position| {
            // Glyph 0 is .notdef, the font's box for a code point it lacks.
            if (info.codepoint == 0 or line.count == most_glyphs) return false;
            line.glyphs[line.count] = .{
                .face = face_of[first],
                .index = info.codepoint,
                .x = line.length + @as(f32, @floatFromInt(position.x_offset)) * unit,
                .y = @as(f32, @floatFromInt(position.y_offset)) * unit,
                .advance = @as(f32, @floatFromInt(position.x_advance)) * unit,
                .cluster = @intCast(info.cluster),
                .gaps_before = 0,
            };
            line.length += line.glyphs[line.count].advance;
            line.count += 1;
        }
    }

    // The clusters and the gaps. HarfBuzz gives the glyphs of one grapheme
    // cluster the same `cluster`.
    for (line.glyphs[0..line.count], 0..) |*glyph, i| {
        const starts_a_cluster = i == 0 or glyph.cluster != line.glyphs[i - 1].cluster;
        if (starts_a_cluster) line.clusters += 1;
        const is_a_gap = if (joined) text[glyph.cluster] == ' ' else starts_a_cluster;
        if (i > 0 and is_a_gap) line.gaps += 1;
        glyph.gaps_before = line.gaps;
    }
    return true;
}

/// Scripts whose glyphs touch their neighbours: Arabic is cursive, and
/// Devanagari and Bengali glyphs hang from one headline.
const joined_scripts = [_]u32{ tag("Arab"), tag("Deva"), tag("Beng") };

/// Whether the first code point that belongs to a script is of one written
/// from right to left (Arabic, Hebrew, Thaana).
fn startsRightToLeft(text: []const Codepoint) bool {
    const unicode = hb_unicode_funcs_get_default();
    for (text) |codepoint| {
        const script = hb_unicode_script(unicode, codepoint);
        if (script == script_common or script == script_inherited) continue;
        return hb_script_get_horizontal_direction(script) == direction_rtl;
    }
    return false;
}

// ---------------------------------------------------------------------------
// HarfBuzz, compiled from third_party/harfbuzz (see build.zig)

const Blob = opaque {};
const HbFace = opaque {};
const Buffer = opaque {};
const UnicodeFuncs = opaque {};
/// hb_glyph_info_t. After shaping, `codepoint` is the glyph's index in the
/// font and `cluster` the place in the text it came from.
const GlyphInfo = extern struct { codepoint: u32, mask: u32, cluster: u32, var1: u32, var2: u32 };
/// hb_glyph_position_t
const GlyphPosition = extern struct { x_advance: i32, y_advance: i32, x_offset: i32, y_offset: i32, var1: u32 };
/// hb_feature_t: an OpenType feature switched on or off for part of the text.
const Feature = extern struct { tag: u32, value: u32, start: c_uint = 0, end: c_uint = std.math.maxInt(c_uint) };

extern fn hb_blob_create(data: [*]const u8, length: c_uint, mode: c_int, user_data: ?*anyopaque, destroy: ?*const fn (?*anyopaque) callconv(.c) void) ?*Blob;
extern fn hb_blob_destroy(blob: ?*Blob) void;
extern fn hb_face_create(blob: ?*Blob, index: c_uint) ?*HbFace;
extern fn hb_face_destroy(face: ?*HbFace) void;
extern fn hb_font_create(face: ?*HbFace) ?*Shaper;
extern fn hb_font_destroy(font: ?*Shaper) void;
extern fn hb_buffer_create() ?*Buffer;
extern fn hb_buffer_destroy(buffer: *Buffer) void;
extern fn hb_buffer_clear_contents(buffer: *Buffer) void;
extern fn hb_buffer_add_codepoints(buffer: *Buffer, text: [*]const u32, text_length: c_int, item_offset: c_uint, item_length: c_int) void;
extern fn hb_buffer_guess_segment_properties(buffer: *Buffer) void;
extern fn hb_buffer_get_script(buffer: *const Buffer) u32;
extern fn hb_shape(font: *Shaper, buffer: *Buffer, features: [*]const Feature, num_features: c_uint) void;
extern fn hb_buffer_get_glyph_infos(buffer: *Buffer, length: *c_uint) [*]GlyphInfo;
extern fn hb_buffer_get_glyph_positions(buffer: *Buffer, length: *c_uint) [*]GlyphPosition;
extern fn hb_unicode_funcs_get_default() *UnicodeFuncs;
extern fn hb_unicode_script(funcs: *UnicodeFuncs, code_point: u32) u32;
extern fn hb_unicode_general_category(funcs: *UnicodeFuncs, code_point: u32) c_int;
extern fn hb_script_get_horizontal_direction(script: u32) c_int;

/// HB_MEMORY_MODE_READONLY
const memory_mode_readonly = 1;
/// HB_DIRECTION_RTL
const direction_rtl = 5;
/// HB_UNICODE_GENERAL_CATEGORY_FORMAT
const category_format = 1;
/// An OpenType tag, HarfBuzz's name for a script or feature: four ASCII
/// bytes packed into a number.
fn tag(comptime name: *const [4]u8) u32 {
    return std.mem.readInt(u32, name, .big);
}
/// Code points that every script uses (spaces, digits, punctuation), and
/// combining marks, which take the script of their base.
const script_common = tag("Zyyy");
const script_inherited = tag("Zinh");
const no_ligatures = [_]Feature{ .{ .tag = tag("liga"), .value = 0 }, .{ .tag = tag("clig"), .value = 0 } };

// ---------------------------------------------------------------------------
// Tests. They shape real names with the app's own fonts (assets/fonts), so
// they are run from the project's folder: `zig build test` does that.

const testing = std.testing;

fn testFaces() !Faces {
    const fallbacks = [_][]const u8{
        "static_assets/fonts/scripts/NotoSansHebrew-Medium.ttf",
        "static_assets/fonts/scripts/NotoSansTC-Medium.otf",
        "static_assets/fonts/scripts/NotoSansArabic-Medium.ttf",
        "static_assets/fonts/scripts/NotoSansDevanagari-Medium.ttf",
        "static_assets/fonts/scripts/NotoSansThaana-Medium.ttf",
    };
    return Faces.open(testing.allocator, testing.io, "static_assets/fonts/NotoSans-Medium.ttf", &fallbacks, .{ .em_pixels = 64 });
}

fn testShape(faces: *Faces, name: []const u8, line: *Line) !void {
    var buffer: [codepoints_zig.longest]Codepoint = undefined;
    try testing.expect(shape(faces, codepoints_zig.spell(&buffer, name, false), 0, line));
}

test "an English name is one glyph a code point, in visual order, with a gap between each two" {
    var faces = try testFaces();
    defer faces.deinit();
    var line: Line = .{};
    try testShape(&faces, "CHAD", &line);
    try testing.expectEqual(@as(usize, 4), line.count);
    try testing.expectEqual(@as(u16, 4), line.clusters);
    try testing.expectEqual(@as(u16, 3), line.gaps);
    for (line.slice(), 0..) |glyph, i| {
        try testing.expectEqual(@as(u8, 0), glyph.face);
        try testing.expectEqual(@as(u16, @intCast(i)), glyph.cluster);
        try testing.expectEqual(@as(u16, @intCast(i)), glyph.gaps_before);
        if (i > 0) try testing.expect(glyph.x > line.glyphs[i - 1].x);
    }
    // Capitals are about as wide as the cap height.
    try testing.expect(line.length > 2.5 and line.length < 4.5);
}

test "glyphs are kerned: AV is set closer than A and V apart" {
    var faces = try testFaces();
    defer faces.deinit();
    var together: Line = .{};
    var a: Line = .{};
    var v: Line = .{};
    try testShape(&faces, "AV", &together);
    try testShape(&faces, "A", &a);
    try testShape(&faces, "V", &v);
    try testing.expect(together.length < a.length + v.length - 0.01);
}

test "a code point the chosen font lacks comes from a fallback" {
    var faces = try testFaces();
    defer faces.deinit();
    var line: Line = .{};
    try testShape(&faces, "日本", &line);
    try testing.expectEqual(@as(usize, 2), line.count);
    try testing.expectEqual(@as(u8, 2), line.glyphs[0].face);
    // And a name no font here can write is refused.
    var buffer: [codepoints_zig.longest]Codepoint = undefined;
    try testing.expect(!shape(&faces, codepoints_zig.spell(&buffer, "ไทย", false), 0, &line));
}

test "Arabic runs from the right, and its glyphs are the joining forms" {
    var faces = try testFaces();
    defer faces.deinit();
    // Egypt: mim, sad, ra.
    var line: Line = .{};
    try testShape(&faces, "مصر", &line);
    try testing.expectEqual(@as(usize, 3), line.count);
    // The first code point in logical order is drawn last, at the right.
    try testing.expectEqual(@as(u16, 2), line.glyphs[0].cluster);
    try testing.expectEqual(@as(u16, 0), line.glyphs[2].cluster);
    // Joined glyphs are not tracked apart.
    try testing.expectEqual(@as(u16, 3), line.clusters);
    try testing.expectEqual(@as(u16, 0), line.gaps);

    // A mim at the start of a word is not the glyph of a mim on its own.
    var alone: Line = .{};
    try testShape(&faces, "م", &alone);
    try testing.expect(line.glyphs[2].index != alone.glyphs[0].index);

    // Two words have one gap, at the space between them.
    try testShape(&faces, "الصحراء الغربية", &line);
    try testing.expectEqual(@as(u16, 1), line.gaps);
}

test "an Arabic vowel mark sits on its base and has no advance" {
    var faces = try testFaces();
    defer faces.deinit();
    // Oman, with the mark that tells it from Amman.
    var marked: Line = .{};
    var plain: Line = .{};
    try testShape(&faces, "عُمان", &marked);
    try testShape(&faces, "عمان", &plain);
    try testing.expectEqual(plain.count + 1, marked.count);
    try testing.expectApproxEqAbs(plain.length, marked.length, 0.01);
    try testing.expectEqual(plain.clusters, marked.clusters);
}

test "Hebrew is turned round by the shaper" {
    var faces = try testFaces();
    defer faces.deinit();
    var line: Line = .{};
    try testShape(&faces, "ישראל", &line);
    try testing.expectEqual(@as(usize, 5), line.count);
    for (line.slice(), 0..) |glyph, i| try testing.expectEqual(@as(u16, @intCast(4 - i)), glyph.cluster);
    // Hebrew glyphs do not join, so they may be tracked apart.
    try testing.expectEqual(@as(u16, 4), line.gaps);
}

test "Hindi: a vowel sign is one cluster with its consonant" {
    var faces = try testFaces();
    defer faces.deinit();
    // Nepal: na + e, pa + aa, la. Five code points, three clusters.
    var line: Line = .{};
    try testShape(&faces, "नेपाल", &line);
    try testing.expectEqual(@as(u16, 3), line.clusters);
    try testing.expectEqual(@as(u16, 0), line.gaps);
}

test "Thaana runs from the right, each vowel sign one cluster with its consonant" {
    var faces = try testFaces();
    defer faces.deinit();
    // The Maldives, whose islands are too small for a name on the map:
    // six consonants, each with a sign above or below it.
    var line: Line = .{};
    try testShape(&faces, "ދިވެހިރާއްޖެ", &line);
    try testing.expectEqual(@as(u16, 6), line.clusters);
    try testing.expectEqual(@as(u16, 5), line.gaps);
    // The leftmost glyph belongs to the last consonant, the eleventh code point.
    try testing.expectEqual(@as(u16, 10), line.slice()[0].cluster);
}
