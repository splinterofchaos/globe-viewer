//! Country names that follow the shape of their country.
//!
//! This is the method map-making software uses for curved names:
//!
//!   1. The medial axis. Each country's largest piece of land is flattened
//!      onto a small flat map of its own (`Plane`), and its medial axis
//!      (the line down the middle of every limb) is found, together with
//!      the longest path through it: the country's spine. That is
//!      skeleton.zig's work, done once when the app starts.
//!   2. The baseline. The spine is smoothed into a gentle curve. Its ends,
//!      which run out into the country's corners, are cut back and the
//!      line carried straight on to the border instead. A compact country,
//!      of whose spine nothing useful is left, gets a straight line
//!      through its widest place along its long axis (`baselineOf`).
//!   3. The text bounds. Every stretch of the baseline is tried, with
//!      bounds reaching as far to each side as the border leaves room, and
//!      a little past it. The best stretch is the one that lets the name
//!      be both tall and long (`bestRun`, `Want.score`).
//!   4. The writing. The font sets the name out flat, as a straight line
//!      of glyphs (`Font`, `Line`; see shaping.zig for what that takes).
//!      Its letters are spread out to span the bounds, and the rectangle
//!      of text is bent along the baseline (`emitText`).
//!
//! The result is a list of triangles on the globe, drawn by the label
//! program in shaders.glsl. Nothing here touches the GPU.

const std = @import("std");
const wf = @import("worldfile.zig");
const math = @import("math.zig");
const skeleton_zig = @import("skeleton.zig");
const codepoints_zig = @import("codepoints.zig");
const Codepoint = codepoints_zig.Codepoint;
const Skeleton = skeleton_zig.Skeleton;
const Names = @import("settings.zig").Settings.Names;
const Allocator = std.mem.Allocator;

pub const Vec2 = skeleton_zig.Vec2;
const Vec3 = math.Vec3;

pub const Vertex = extern struct {
    /// On the unit sphere.
    position: [3]f32,
    uv: [2]f32,
    /// The height of the label's capital letters, in radians of arc on the
    /// globe. The shader hides labels that would be too small to read.
    /// Negative means "always draw" (the lines that show the fit).
    size: f32,
    color: [4]u8,
    /// The colour of the country the name lies on, for the halo round its
    /// glyphs. No opacity means no halo (the lines that show the fit).
    halo: [4]u8,
};

/// The picture of one glyph of a font. Lengths are in units of the font's
/// cap height; the rectangle is where the picture goes relative
/// to the pen position on the line, y upward.
pub const Glyph = struct {
    x0: f32 = 0,
    y0: f32 = 0,
    x1: f32 = 0,
    y1: f32 = 0,
    /// How far the picture reaches beyond the glyph's outline on every
    /// side: the room for the halo.
    margin: f32 = 0,
    /// Where the picture is in the font's atlas texture.
    u0: f32 = 0,
    v0: f32 = 0,
    u1: f32 = 0,
    v1: f32 = 0,
};

/// One glyph of a name that has been set out along a straight line.
pub const SetGlyph = struct {
    picture: Glyph = .{},
    /// Where the pen is when the glyph is drawn: along the line from the
    /// start of the name, and above the line. In cap heights.
    x: f32 = 0,
    y: f32 = 0,
    /// The glyph's advance (how far it moves the pen); 0 for a combining mark.
    advance: f32 = 0,
    /// How many of the name's gaps come before it (see `Line.gaps`).
    gaps_before: u16 = 0,
    /// A Chinese character, kana or hangul (`codepoints.isSquare`).
    square: bool = false,
};

/// A name as a font sets it out: its glyphs in the order they are drawn,
/// from the left, whichever way the script is read.
pub const Line = struct {
    glyphs: [most_glyphs]SetGlyph = undefined,
    count: usize = 0,
    /// From the start of the first glyph to the end of the last, in
    /// cap heights.
    length: f32 = 0,
    /// How many grapheme clusters there are (a base with its combining
    /// marks is one).
    clusters: u16 = 0,
    /// The places where the name may be pulled apart to span more of its
    /// country: between any two clusters, except in scripts whose glyphs
    /// are joined to each other (Arabic, Hindi), where it is only at the
    /// spaces between words.
    gaps: u16 = 0,

    /// Some scripts take more glyphs than code points.
    pub const most_glyphs = 2 * codepoints_zig.longest;

    pub fn slice(line: *const Line) []const SetGlyph {
        return line.glyphs[0..line.count];
    }
};

/// What laying out names needs of a font: sdf_font.zig in the app, and a
/// stand-in in the tests here.
pub const Font = struct {
    context: *anyopaque,
    /// Sets `text` (letters in the order they are read) out as a line of
    /// glyphs. False if the font cannot write all of it.
    writeFn: *const fn (context: *anyopaque, text: []const Codepoint, line: *Line) bool,
    /// A spot in the font's atlas that is solid, for drawing plain shapes.
    solid_uv: [2]f32 = .{ 0, 0 },

    pub fn write(font: Font, text: []const Codepoint, line: *Line) bool {
        return font.writeFn(font.context, text, line);
    }
};

pub const Colors = struct {
    text: [4]u8,
    /// The colours countries are filled with; `Country.color` picks one.
    country_fills: []const [4]u8 = &.{},
    /// For showing the fit.
    medial_axis: [4]u8,
    baseline: [4]u8,
    bounds: [4]u8,
};

/// How many points a country's outline is reduced to before its medial
/// axis is found. More follows narrow parts better and takes longer.
const border_points = 256;
/// Detail of the outline finer than this share of the country's size is
/// smoothed away first, so that fjords don't use up the points.
const border_tolerance = 0.004;
/// How many points a baseline is made of.
const samples = 65;
/// The longest side a patch of triangles may have before it is split up,
/// in radians of arc (0.02 is about 130 km); see `emitPatch`. Names draped
/// over the terrain need pieces as small as the land's own triangles (a
/// quarter of a degree), or they would cut through the hills.
const largest_flat_patch = 0.02;
const largest_draped_patch = 0.004;
const no_halo = [4]u8{ 0, 0, 0, 0 };

// ---------------------------------------------------------------------------
// 1. The countries and their medial axes

/// One country, ready for fitting a name to.
pub const Country = struct {
    /// In English.
    name: []const u8,
    /// In the country's own language, and that in capitals where the usual
    /// rules get them wrong; either may be empty (see worldfile.zig).
    endonym: []const u8 = "",
    endonym_capitals: []const u8 = "",
    plane: Plane,
    /// The border of the country's largest piece, on its flat map, as
    /// evenly spaced points: the outline first, then any holes in it
    /// (countries that lie inside it).
    border: []const []const Vec2,
    skeleton: Skeleton,
    /// The skeleton's longest path, as points on the flat map.
    spine: []const Vec2 = &.{},
    /// Which of the fill colours the country is painted in.
    color: u32 = 0,
};

/// Flattens every country of `world` and finds its medial axis. None of
/// this depends on any setting, so it is done once. Everything returned is
/// allocated from `arena`; `gpa` is for working memory.
pub fn prepareCountries(arena: Allocator, gpa: Allocator, world: wf.World) ![]Country {
    var countries: std.ArrayList(Country) = .empty;
    for (world.features) |feature| {
        if (feature.kind != .country) continue;
        const rings = world.rings[feature.first_ring..][0..feature.num_rings];

        // The biggest ring is the outline of the country's biggest piece.
        var outline: ?wf.Ring = null;
        var outline_area: f64 = 0;
        for (rings) |ring| {
            const area = signedArea(world, ring);
            if (@abs(area) > @abs(outline_area)) {
                outline_area = area;
                outline = ring;
            }
        }
        const outer = outline orelse continue;
        if (outer.num_points < 3) continue;
        const plane: Plane = .around(world.points[outer.first_point..][0..outer.num_points]);

        var border: std.ArrayList([]const Vec2) = .empty;
        var outline_length: f64 = 0;
        var tolerance: f64 = 0;
        // The outline is wanted first, so it gets a turn of its own.
        for ([_]bool{ true, false }) |outline_turn| {
            for (rings) |ring| {
                const is_outline = ring.first_point == outer.first_point;
                // Holes wind the opposite way to the outline round them.
                const is_hole = signedArea(world, ring) * outline_area < 0 and
                    ring.bbox[0] >= outer.bbox[0] and ring.bbox[1] >= outer.bbox[1] and
                    ring.bbox[2] <= outer.bbox[2] and ring.bbox[3] <= outer.bbox[3];
                if (is_outline != outline_turn or !(is_outline or is_hole)) continue;

                const points = world.points[ring.first_point..][0..ring.num_points];
                const flat = try gpa.alloc(Vec2, points.len);
                defer gpa.free(flat);
                var low: Vec2 = .{ std.math.inf(f64), std.math.inf(f64) };
                var high: Vec2 = .{ -std.math.inf(f64), -std.math.inf(f64) };
                for (flat, points) |*to, from| {
                    to.* = plane.flatten(wf.lonLatToUnit(from.lon, from.lat));
                    low = .{ @min(low[0], to[0]), @min(low[1], to[1]) };
                    high = .{ @max(high[0], to[0]), @max(high[1], to[1]) };
                }
                if (is_outline) tolerance = border_tolerance * std.math.hypot(high[0] - low[0], high[1] - low[1]);

                const simple = try skeleton_zig.simplify(arena, gpa, flat, tolerance);
                if (simple.len < 3) continue;
                var length: f64 = 0;
                for (simple, 0..) |a, i| {
                    const b = simple[(i + 1) % simple.len];
                    length += std.math.hypot(b[0] - a[0], b[1] - a[1]);
                }
                if (is_outline) outline_length = length;
                // Holes get points at the outline's spacing (but a few at least).
                const share = if (outline_length > 0) length / outline_length else 1;
                const count: usize = @intFromFloat(std.math.clamp(@round(border_points * share), 8, border_points));
                try border.append(arena, try skeleton_zig.resample(arena, simple, count));
            }
        }
        if (border.items.len == 0) continue;
        const skeleton = try skeleton_zig.build(arena, gpa, border.items);

        try countries.append(arena, .{
            .name = world.str(feature.name),
            .endonym = world.str(feature.endonym),
            .endonym_capitals = world.str(feature.endonym_capitals),
            .plane = plane,
            .border = border.items,
            .skeleton = skeleton,
            .spine = try spineOf(arena, skeleton),
            .color = feature.color,
        });
    }
    return countries.items;
}

fn spineOf(arena: Allocator, skeleton: Skeleton) ![]Vec2 {
    const spine = try arena.alloc(Vec2, skeleton.path.len);
    for (spine, skeleton.path) |*point, node| point.* = skeleton.nodes[node].at;
    return spine;
}

/// Twice a ring's area in square degrees, roughly; positive when it runs
/// counter-clockwise.
fn signedArea(world: wf.World, ring: wf.Ring) f64 {
    const points = world.points[ring.first_point..][0..ring.num_points];
    // Degrees of longitude shrink toward the poles.
    const narrowing = @cos(std.math.degreesToRadians(@as(f64, ring.bbox[1] + ring.bbox[3]) / 2));
    var doubled: f64 = 0;
    for (points, 0..) |p, i| {
        const q = points[(i + 1) % points.len];
        doubled += (@as(f64, p.lon) * q.lat - @as(f64, q.lon) * p.lat) * narrowing;
    }
    return doubled;
}

/// A flat map centred on one country, on which distances from the centre
/// are true (the "azimuthal equidistant" projection). Its units are radians
/// of arc on the globe; x points east and y north at the centre.
pub const Plane = struct {
    centre: Vec3,
    east: Vec3,
    north: Vec3,

    /// A map centred on the middle of the area that an outline encloses.
    pub fn around(outline: []const wf.Point) Plane {
        // The slivers of the globe under each edge of the outline, added
        // up all the way round, point out through the middle of the
        // enclosed area (see `math.sliver`). The plain average of the
        // points will not do: an intricate coast has far more points than
        // a border ruled straight across a continent, and pulls the
        // average toward itself.
        var sum: Vec3 = .{ 0, 0, 0 };
        var area: Vec3 = .{ 0, 0, 0 };
        var previous: Vec3 = if (outline.len > 0) wf.lonLatToUnit(outline[outline.len - 1].lon, outline[outline.len - 1].lat) else .{ 0, 0, 1 };
        for (outline) |p| {
            const current = wf.lonLatToUnit(p.lon, p.lat);
            defer previous = current;
            sum += current;
            area += math.sliver(previous, current);
        }
        // Which way round the outline runs decides whether that points out
        // of the globe or into it; the plain average knows which is out.
        if (math.dot(area, sum) < 0) area = math.scale(area, -1);
        const centre = if (math.length(area) > 1e-9) math.normalize(area) else if (math.length(sum) > 1e-9) math.normalize(sum) else Vec3{ 0, 0, 1 };
        var east = math.cross(.{ 0, 1, 0 }, centre);
        // At a pole every direction is south (or north); any will do for "east".
        east = if (math.length(east) > 1e-6) math.normalize(east) else .{ 1, 0, 0 };
        return .{ .centre = centre, .east = east, .north = math.cross(centre, east) };
    }

    pub fn flatten(plane: Plane, point: Vec3) Vec2 {
        const x = math.dot(point, plane.east);
        const y = math.dot(point, plane.north);
        const sideways = @sqrt(x * x + y * y);
        if (sideways < 1e-12) return .{ 0, 0 };
        const angle = std.math.acos(std.math.clamp(math.dot(point, plane.centre), -1, 1));
        return .{ x * angle / sideways, y * angle / sideways };
    }

    pub fn unflatten(plane: Plane, p: Vec2) Vec3 {
        const angle = @sqrt(p[0] * p[0] + p[1] * p[1]);
        if (angle < 1e-12) return plane.centre;
        const direction = math.scale(plane.east, p[0] / angle) + math.scale(plane.north, p[1] / angle);
        return math.scale(plane.centre, @cos(angle)) + math.scale(direction, @sin(angle));
    }

    /// Which way east is at a point of the map: an angle in radians,
    /// counted anticlockwise from the map's x direction. East is along x
    /// at the map's centre, but away from it the parallels of latitude
    /// curve. Null at a pole, where every direction is north or south.
    pub fn eastAt(plane: Plane, p: Vec2) ?f64 {
        const here = plane.unflatten(p);
        const east = math.cross(.{ 0, 1, 0 }, here);
        if (math.length(east) < 1e-6) return null;
        const a_step_east = plane.flatten(math.normalize(here + math.scale(math.normalize(east), 1e-4)));
        return std.math.atan2(a_step_east[1] - p[1], a_step_east[0] - p[0]);
    }
};

// ---------------------------------------------------------------------------
// Building the triangles

/// Rebuilds `out` with the names of all `countries`.
pub fn build(gpa: Allocator, out: *std.ArrayList(Vertex), countries: []const Country, font: Font, names: Names, colors: Colors) !void {
    out.clearRetainingCapacity();
    for (countries) |country| {
        var line: Line = .{};
        writeName(country, names, font, &line);
        const lettering: Lettering = .of(&line);
        if (lettering.natural_length <= 0) continue;

        const want: Want = .{
            .natural_length = lettering.natural_length,
            .gaps = @floatFromInt(line.gaps),
            .letters = @floatFromInt(line.clusters),
            .margin = names.margin,
            .tallest = names.tallest * 2 * country.skeleton.widest_radius,
            .max_gap = names.max_tracking,
            .span_weight = names.span_weight,
            .max_turn = std.math.degreesToRadians(names.max_turn),
            .max_turn_per_cluster = std.math.degreesToRadians(names.max_turn_per_cluster),
            .max_tilt = std.math.degreesToRadians(names.max_tilt),
            .east = country.plane.eastAt(.{ 0, 0 }) orelse 0,
        };
        const placement = placeName(country, names, want);
        if (names.show_fit) try emitFit(gpa, out, country, placement, font, colors);
        const patch: f64 = if (names.drape) largest_draped_patch else largest_flat_patch;
        const fills = colors.country_fills;
        const halo: [4]u8 = if (fills.len > 0) fills[country.color % fills.len] else .{ 255, 255, 255, 255 };
        if (placement) |found| try emitText(gpa, out, country.plane, found, lettering, want, patch, colors.text, halo);
    }
}

/// Sets out the name a country is labelled with: its endonym if those are
/// asked for and the font can write it, and otherwise its English name.
/// `line` is left empty if the font can write neither.
fn writeName(country: Country, names: Names, font: Font, line: *Line) void {
    if (names.endonyms and writeEndonym(country, names.capitals, font, line)) return;
    var buffer: [codepoints_zig.longest]Codepoint = undefined;
    if (!font.write(codepoints_zig.spell(&buffer, country.name, names.capitals), line)) line.* = .{};
}

/// Sets out a country's endonym. False if it has none or the font cannot
/// write all of it.
pub fn writeEndonym(country: Country, capitals: bool, font: Font, line: *Line) bool {
    if (country.endonym.len == 0) return false;
    var buffer: [codepoints_zig.longest]Codepoint = undefined;
    const ready_made = capitals and country.endonym_capitals.len > 0;
    const endonym = if (ready_made)
        codepoints_zig.spell(&buffer, country.endonym_capitals, false)
    else
        codepoints_zig.spell(&buffer, country.endonym, capitals);
    return font.write(endonym, line);
}

/// What makes one place for a name better than another.
pub const Want = struct {
    /// The name's length at normal letter spacing, in capital letter heights.
    natural_length: f64,
    /// How many gaps there are between its letters: the places where it
    /// may be pulled apart (`Line.gaps`).
    gaps: f64 = 0,
    /// How many letters it has, where that is not one more than the gaps:
    /// a name in joined letters has no gaps, but bends like any other.
    letters: f64 = 0,
    /// The share of the bounds' height left empty round the name (the same
    /// distance is left at each end).
    margin: f64,
    /// The tallest the letters may be.
    tallest: f64,
    /// The widest gap that may be opened between two letters to make the
    /// name span more of its country, in capital letter heights.
    max_gap: f64 = 0,
    /// How much a long name counts for against a tall one: 0 goes for the
    /// tallest letters wherever they fit, 1 for the longest span however
    /// small that makes them.
    span_weight: f64 = 0.5,
    /// The most the baseline may change direction from one end of the
    /// name to the other, in radians: this much altogether, and this much
    /// from each letter to the next. A long name can follow a bend that
    /// would pull the few letters of a short one apart.
    max_turn: f64 = std.math.pi,
    max_turn_per_cluster: f64 = std.math.pi,
    /// The steepest the name may be tilted away from level, in radians,
    /// and which way level is: the direction of east at the middle of the
    /// country's flat map, in radians anticlockwise from x.
    max_tilt: f64 = std.math.pi / 2.0,
    east: f64 = 0,

    /// The most the baseline may turn under this name.
    fn mostTurn(want: Want) f64 {
        return @min(want.max_turn, want.max_turn_per_cluster * @max(@max(want.gaps, want.letters - 1), 1));
    }

    /// Whether a name written in this direction is within `max_tilt`.
    fn allowsDirection(want: Want, angle: f64) bool {
        return @abs(want.tiltOf(angle)) <= want.max_tilt + 1e-9;
    }

    /// The direction nearest to `angle` that a name may be written in.
    fn nearestAllowed(want: Want, angle: f64) f64 {
        return want.east + std.math.clamp(want.tiltOf(angle), -want.max_tilt, want.max_tilt);
    }

    /// How far a line in this direction is tilted from level. A line at
    /// 170 degrees is tilted by -10, not by 170.
    fn tiltOf(want: Want, angle: f64) f64 {
        return std.math.atan(@tan(angle - want.east));
    }

    /// The height of the capital letters of the name written as large as
    /// bounds of this size allow.
    pub fn letterHeight(want: Want, length: f64, height: f64) f64 {
        const fits_length = length / (want.natural_length * (1 - want.margin) + want.margin);
        return @min(@min(height, fits_length) * (1 - want.margin), want.tallest);
    }

    /// How long the name is, written in bounds this long with letters this
    /// tall: spread out to span the bounds, but no further than `max_gap`
    /// allows.
    pub fn span(want: Want, length: f64, letters: f64) f64 {
        const natural = letters * want.natural_length;
        const ends = letters * want.margin / (1 - want.margin);
        return std.math.clamp(length - ends, natural, natural + letters * want.max_gap * want.gaps);
    }

    /// How good bounds of this size are (more is better), or null if no
    /// name fits in them at all. A name is better the taller its letters
    /// are and the more of its country it spans; `span_weight` sets how
    /// much each counts.
    pub fn score(want: Want, length: f64, height: f64) ?f64 {
        if (height <= 0) return null;
        const letters = want.letterHeight(length, height);
        if (letters <= 0) return null;
        // letters ^ (1 - weight) x span ^ weight, with one power to work out.
        const weight = std.math.clamp(want.span_weight, 0, 1);
        return letters * std.math.pow(f64, want.span(length, letters) / letters, weight);
    }
};

/// A line to write along, as points on a country's flat map.
pub const Baseline = struct {
    points: [samples]Vec2,
    /// How far along the line each point is.
    distance: [samples]f64,
    /// How far the text bounds may reach from the line at each point
    /// before they meet the border: [0] to the left of the way the line
    /// runs (above the glyphs), [1] to the right (below them).
    room: [2][samples]f64,
    /// The direction of the line at each point, in radians, counted on
    /// through whole turns (so that a line going round in a circle keeps
    /// adding up rather than jumping back at 180 degrees).
    heading: [samples]f64,

    /// The line's point and direction (unit length) a given distance along it.
    fn at(baseline: *const Baseline, distance: f64) struct { point: Vec2, tangent: Vec2 } {
        var i: usize = 0;
        while (i + 2 < samples and baseline.distance[i + 1] < distance) i += 1;
        const segment = baseline.distance[i + 1] - baseline.distance[i];
        const t = if (segment > 0) std.math.clamp((distance - baseline.distance[i]) / segment, 0, 1) else 0;
        const a = baseline.points[i];
        const b = baseline.points[i + 1];
        // The direction turns smoothly from one point's to the next's.
        const from = baseline.tangentAt(i);
        const to = baseline.tangentAt(i + 1);
        const tangent: Vec2 = .{ from[0] + (to[0] - from[0]) * t, from[1] + (to[1] - from[1]) * t };
        const length = std.math.hypot(tangent[0], tangent[1]);
        return .{
            .point = .{ a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t },
            .tangent = if (length > 0) .{ tangent[0] / length, tangent[1] / length } else .{ 1, 0 },
        };
    }

    /// The direction at a point: from the point before it to the one after.
    fn tangentAt(baseline: *const Baseline, i: usize) Vec2 {
        const a = baseline.points[if (i > 0) i - 1 else 0];
        const b = baseline.points[@min(i + 1, samples - 1)];
        const length = std.math.hypot(b[0] - a[0], b[1] - a[1]);
        return if (length > 0) .{ (b[0] - a[0]) / length, (b[1] - a[1]) / length } else .{ 1, 0 };
    }

    fn wholeLength(baseline: *const Baseline) f64 {
        return baseline.distance[samples - 1];
    }

    /// Works out `room` from the country's border.
    ///
    /// Each point of the border limits the room at the baseline point
    /// nearest to it, on the side it lies. So the room at a point is what
    /// the border leaves across the line there, not all round the point:
    /// along the middle of a round country the bounds can be as tall as the
    /// country is wide, well before its ends.
    ///
    /// The bounds may cross the border by `overlap`. Where the line bends,
    /// they may also be no taller than `bend_limit` times the radius of
    /// the bend: the text is bent with the line, which squeezes the
    /// glyphs on the inside of the bend and stretches them on the outside.
    fn measureRoom(baseline: *Baseline, border: []const []const Vec2, bend_limit: f64, overlap: f64) void {
        for (&baseline.room) |*side| @memset(side, std.math.inf(f64));
        for (border) |ring| {
            for (ring) |corner| {
                var nearest: usize = 0;
                var least = std.math.inf(f64); // the distance to it, squared
                for (baseline.points, 0..) |point, i| {
                    const squared = (point[0] - corner[0]) * (point[0] - corner[0]) + (point[1] - corner[1]) * (point[1] - corner[1]);
                    if (squared < least) {
                        least = squared;
                        nearest = i;
                    }
                }
                const point = baseline.points[nearest];
                const tangent = baseline.tangentAt(nearest);
                const on_the_left = tangent[0] * (corner[1] - point[1]) - tangent[1] * (corner[0] - point[0]) >= 0;
                const room = &baseline.room[if (on_the_left) 0 else 1][nearest];
                room.* = @min(room.*, @sqrt(least));
            }
        }
        for (&baseline.room) |*side| {
            // A baseline point that no border point was nearest to has
            // what its neighbours have, and the step to them.
            for (1..samples) |i| side[i] = @min(side[i], side[i - 1] + baseline.distance[i] - baseline.distance[i - 1]);
            for (1..samples) |back| {
                const i = samples - 1 - back;
                side[i] = @min(side[i], side[i + 1] + baseline.distance[i + 1] - baseline.distance[i]);
            }
        }
        for (baseline.points, 0..) |point, i| {
            // Where the line itself has left the country, there is only
            // what is left of the overlap.
            const outside = !skeleton_zig.inside(border, point);
            const left_over = if (outside) @max(overlap - skeleton_zig.distanceToBorder(border, point), 0) else 0;
            for (&baseline.room) |*side| {
                const room = &side[i];
                room.* = if (outside) left_over else room.* + overlap;
                if (i > 0 and i + 1 < samples) {
                    const turn = @abs(baseline.heading[i + 1] - baseline.heading[i - 1]);
                    const along = baseline.distance[i + 1] - baseline.distance[i - 1];
                    // `along / turn` is the bend's radius; half the height is on each side.
                    if (turn > 1e-9) room.* = @min(room.*, bend_limit * along / turn / 2);
                }
            }
        }
    }

    /// Works out `distance` and `heading` from `points`.
    fn measure(baseline: *Baseline) void {
        baseline.distance[0] = 0;
        for (1..samples) |i| {
            const a = baseline.points[i - 1];
            const b = baseline.points[i];
            baseline.distance[i] = baseline.distance[i - 1] + std.math.hypot(b[0] - a[0], b[1] - a[1]);
        }
        var before = baseline.tangentAt(0);
        baseline.heading[0] = std.math.atan2(before[1], before[0]);
        for (1..samples) |i| {
            const now = baseline.tangentAt(i);
            const change = std.math.atan2(before[0] * now[1] - before[1] * now[0], before[0] * now[0] + before[1] * now[1]);
            baseline.heading[i] = baseline.heading[i - 1] + change;
            before = now;
        }
    }
};

/// Where a name goes: a stretch of a baseline, and the text bounds round it.
pub const Placement = struct {
    baseline: Baseline,
    /// The bounds run from this point of the baseline to that one...
    first: usize,
    last: usize,
    /// ...and reach this far from it on its left (above the glyphs) and
    /// on its right (below them).
    above: f64,
    below: f64,
    score: f64,

    pub fn height(placement: *const Placement) f64 {
        return placement.above + placement.below;
    }

    /// How far to the left of the baseline the middle of the bounds is.
    fn offset(placement: *const Placement) f64 {
        return (placement.above - placement.below) / 2;
    }

    fn start(placement: *const Placement) f64 {
        return placement.baseline.distance[placement.first];
    }

    pub fn length(placement: *const Placement) f64 {
        return placement.baseline.distance[placement.last] - placement.start();
    }

    /// Bends the text rectangle along the baseline: the point of the flat
    /// map that is `along` the baseline, and `across` it to the left of
    /// the middle of the bounds.
    fn bend(placement: *const Placement, along: f64, across: f64) Vec2 {
        const baseline = &placement.baseline;
        const at = baseline.at(along);
        // Beyond either end the line carries straight on.
        const beyond = along - std.math.clamp(along, 0, baseline.wholeLength());
        const reach = across + placement.offset();
        return .{
            at.point[0] + at.tangent[0] * beyond - at.tangent[1] * reach,
            at.point[1] + at.tangent[1] * beyond + at.tangent[0] * reach,
        };
    }
};

/// Fits a name to its country: along the country's baseline, in the
/// stretch of it that scores best. Where no stretch will do (the baseline
/// may be steeper than names are allowed to be, or turn too much), the name
/// is written along a straight line through the country's widest place
/// instead, in the nearest direction that is allowed.
pub fn placeName(country: Country, names: Names, want: Want) ?Placement {
    const baseline = baselineOf(country, names) orelse return null;
    if (bestRun(&baseline, want)) |found| return found;
    const from = baseline.points[0];
    const to = baseline.points[samples - 1];
    const direction = want.nearestAllowed(std.math.atan2(to[1] - from[1], to[0] - from[0]));
    const line = straightBaseline(country, names, direction) orelse return null;
    return bestRun(&line, want);
}

// ---------------------------------------------------------------------------
// 2. The baseline

/// The line a country's name is written along.
///
/// It is made from the country's spine, smoothed. `names.smoothing` is how
/// far along the spine each point is averaged with its neighbours, as a
/// share of its length.
///
/// The ends are then cut back. A medial axis ends by running into a corner
/// of the shape, so the spine of a broad country (the United States) turns
/// toward a corner at each end, and a name written along all of it would
/// sag or hump for no reason a reader can see. An end is cut back to the
/// furthest place that is still wide for how near the end it is: where the
/// country's width is at least `1 / names.end_trim` of the distance cut
/// off. A corner goes, and so does a short limb on a broad body; a long
/// limb (Italy's) is narrow for its length all the way along, and stays.
/// From each cut the line carries straight on to the border.
///
/// A compact country (Belarus) is all corners: the cuts meet, or leave a
/// piece shorter than the country is wide, whose direction means nothing.
/// Its baseline is the straight line through its widest place along its
/// long axis (`longAxis`).
pub fn baselineOf(country: Country, names: Names) ?Baseline {
    if (country.spine.len < 2) return compactBaseline(country, names);
    const border = country.border;

    // The spine's own points are unevenly spaced; take evenly spaced ones.
    var even: [samples]Vec2 = undefined;
    if (!spaceEvenly(country.spine, &even)) return compactBaseline(country, names);

    // Smooth: each point becomes the average of its neighbours, the near
    // ones counting for more than the far ones (a bell curve of weights).
    var smooth: [samples]Vec2 = undefined;
    const spread = @max(names.smoothing * (samples - 1), 0.5);
    const reach: isize = @intFromFloat(@ceil(spread * 3));
    for (&smooth, 0..) |*point, i| {
        var sum: Vec2 = .{ 0, 0 };
        var weights: f64 = 0;
        var offset = -reach;
        while (offset <= reach) : (offset += 1) {
            // Past either end, the end point stands in.
            const neighbour: usize = @intCast(std.math.clamp(@as(isize, @intCast(i)) + offset, 0, samples - 1));
            const d = @as(f64, @floatFromInt(offset)) / spread;
            const weight = @exp(-0.5 * d * d);
            sum = .{ sum[0] + even[neighbour][0] * weight, sum[1] + even[neighbour][1] * weight };
            weights += weight;
        }
        point.* = .{ sum[0] / weights, sum[1] / weights };
    }

    // How wide the country is at each point (twice its distance to the
    // border), and how far along the line the point is.
    var width: [samples]f64 = undefined;
    var along: [samples]f64 = undefined;
    var widest: usize = 0;
    for (smooth, 0..) |point, i| {
        width[i] = if (skeleton_zig.inside(border, point)) 2 * skeleton_zig.distanceToBorder(border, point) else 0;
        along[i] = if (i == 0) 0 else along[i - 1] + distanceBetween(smooth[i - 1], point);
        if (width[i] > width[widest]) widest = i;
    }
    // Cut each end back, but not past the widest place.
    var first: usize = 0;
    for (0..widest + 1) |i| {
        if (width[i] * names.end_trim >= along[i]) first = i;
    }
    var last: usize = samples - 1;
    for (widest..samples) |i| {
        if (width[i] * names.end_trim >= along[samples - 1] - along[i]) {
            last = i;
            break;
        }
    }
    if (along[last] - along[first] < width[widest]) return compactBaseline(country, names);

    // What is left of the line, and the way straight on from each cut:
    // the way the line was heading as it came to the cut.
    var line: [samples + 2]Vec2 = undefined;
    const kept = smooth[first .. last + 1];
    const run_up = @min(kept.len - 1, samples / 16);
    const forward = directionBetween(kept[kept.len - 1 - run_up], kept[kept.len - 1]);
    const backward = directionBetween(kept[run_up], kept[0]);
    line[0] = carryOn(country, names, kept[0], backward);
    @memcpy(line[1..][0..kept.len], kept);
    line[kept.len + 1] = carryOn(country, names, kept[kept.len - 1], forward);
    return finishBaseline(country, names, line[0 .. kept.len + 2]);
}

fn compactBaseline(country: Country, names: Names) ?Baseline {
    return straightBaseline(country, names, longAxis(country.border[0]));
}

/// A straight line through the country's widest place, from border to
/// border, in a given direction (radians anticlockwise from the flat map's x).
pub fn straightBaseline(country: Country, names: Names, direction: f64) ?Baseline {
    var middle: Vec2 = .{ 0, 0 };
    var radius: f64 = 0;
    for (country.skeleton.nodes) |node| {
        if (node.radius > radius) {
            radius = node.radius;
            middle = node.at;
        }
    }
    const forward: Vec2 = .{ @cos(direction), @sin(direction) };
    const line = [3]Vec2{
        carryOn(country, names, middle, .{ -forward[0], -forward[1] }),
        middle,
        carryOn(country, names, middle, forward),
    };
    return finishBaseline(country, names, &line);
}

/// Which way a shape is longest: the direction of its principal axis, in
/// radians anticlockwise from x. That is the line through the shape's
/// middle that its area lies closest to, found from the area's second
/// moments (how far the area is spread along x, along y, and along both
/// at once).
pub fn longAxis(outline: []const Vec2) f64 {
    // Each edge of the outline, with the origin, makes a triangle; the
    // shape's area and moments are the sums of the triangles'.
    var area: f64 = 0;
    var first: Vec2 = .{ 0, 0 }; // the area's moments about the axes, once...
    var xx: f64 = 0; // ...and twice
    var yy: f64 = 0;
    var xy: f64 = 0;
    var a = outline[outline.len - 1];
    for (outline) |b| {
        defer a = b;
        const doubled = a[0] * b[1] - b[0] * a[1]; // twice the triangle's area
        area += doubled / 2;
        first = .{ first[0] + (a[0] + b[0]) * doubled / 6, first[1] + (a[1] + b[1]) * doubled / 6 };
        xx += (a[0] * a[0] + a[0] * b[0] + b[0] * b[0]) * doubled / 12;
        yy += (a[1] * a[1] + a[1] * b[1] + b[1] * b[1]) * doubled / 12;
        xy += (a[0] * b[1] + 2 * a[0] * a[1] + 2 * b[0] * b[1] + b[0] * a[1]) * doubled / 24;
    }
    if (area == 0) return 0;
    // About the shape's own middle, not the origin. (Dividing by the area
    // also puts right an outline that runs clockwise, whose sums all come
    // out negated.)
    const middle: Vec2 = .{ first[0] / area, first[1] / area };
    const spread_x = xx / area - middle[0] * middle[0];
    const spread_y = yy / area - middle[1] * middle[1];
    const spread_xy = xy / area - middle[0] * middle[1];
    return std.math.atan2(2 * spread_xy, spread_x - spread_y) / 2;
}

/// The point where a line from `from` in `direction` (unit length) has
/// left the country by as much as text bounds may overlap the border.
fn carryOn(country: Country, names: Names, from: Vec2, direction: Vec2) Vec2 {
    const border = country.border;
    if (!skeleton_zig.inside(border, from)) return from;
    // Step out until over the border, then close in on the crossing.
    const step = @max(country.skeleton.widest_radius / 8, 1e-9);
    var inner: f64 = 0;
    var outer: f64 = step;
    while (outer < 1000 * step and skeleton_zig.inside(border, .{ from[0] + direction[0] * outer, from[1] + direction[1] * outer })) {
        inner = outer;
        outer += step;
    }
    for (0..8) |_| {
        const middle = (inner + outer) / 2;
        if (skeleton_zig.inside(border, .{ from[0] + direction[0] * middle, from[1] + direction[1] * middle })) inner = middle else outer = middle;
    }
    const reach = inner + names.overlap * country.skeleton.widest_radius;
    return .{ from[0] + direction[0] * reach, from[1] + direction[1] * reach };
}

/// Makes a baseline of the line through `line`'s points: evenly spaced,
/// running eastward, and with its room measured.
fn finishBaseline(country: Country, names: Names, line: []const Vec2) ?Baseline {
    var baseline: Baseline = undefined;
    if (!spaceEvenly(line, &baseline.points)) return null;
    // Text reads from west to east, as west and east are where it is written.
    const from = baseline.points[0];
    const to = baseline.points[samples - 1];
    const east = country.plane.eastAt(baseline.points[samples / 2]) orelse 0;
    if (@cos(std.math.atan2(to[1] - from[1], to[0] - from[0]) - east) < 0) std.mem.reverse(Vec2, &baseline.points);
    baseline.measure();
    baseline.measureRoom(country.border, names.bend_limit, names.overlap * country.skeleton.widest_radius);
    return baseline;
}

/// Fills `out` with points evenly spaced along the line through `line`'s
/// points, from its first to its last. False if the line has no length.
fn spaceEvenly(line: []const Vec2, out: []Vec2) bool {
    var whole: f64 = 0;
    for (line[0 .. line.len - 1], line[1..]) |a, b| whole += distanceBetween(a, b);
    if (!(whole > 0)) return false;
    var segment: usize = 0;
    var walked: f64 = 0; // the distance along the line to the start of this segment
    for (out, 0..) |*point, i| {
        const target = whole * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(out.len - 1));
        var a = line[segment];
        var b = line[segment + 1];
        while (segment + 2 < line.len and walked + distanceBetween(a, b) < target) {
            walked += distanceBetween(a, b);
            segment += 1;
            a = b;
            b = line[segment + 1];
        }
        const length = distanceBetween(a, b);
        const t = if (length > 0) std.math.clamp((target - walked) / length, 0, 1) else 0;
        point.* = .{ a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t };
    }
    return true;
}

/// The direction from `a` to `b`, as a vector of unit length.
fn directionBetween(a: Vec2, b: Vec2) Vec2 {
    const length = distanceBetween(a, b);
    return if (length > 0) .{ (b[0] - a[0]) / length, (b[1] - a[1]) / length } else .{ 1, 0 };
}

// ---------------------------------------------------------------------------
// 3. The text bounds

/// The best bounds along a baseline. Bounds over a stretch of it can reach
/// as far to each side as the least room on that side in that stretch, so
/// every stretch is tried.
pub fn bestRun(baseline: *const Baseline, want: Want) ?Placement {
    var best: ?struct { first: usize, last: usize, above: f64, below: f64 } = null;
    var best_score: f64 = 0;
    const most_turn = want.mostTurn();
    for (0..samples) |first| {
        var above = std.math.inf(f64);
        var below = std.math.inf(f64);
        var leftmost = baseline.heading[first];
        var rightmost = baseline.heading[first];
        for (first..samples) |last| {
            above = @min(above, baseline.room[0][last]);
            below = @min(below, baseline.room[1][last]);
            leftmost = @max(leftmost, baseline.heading[last]);
            rightmost = @min(rightmost, baseline.heading[last]);
            // Out of room, or turning too far: so will every longer stretch be.
            if (above + below <= 0 or leftmost - rightmost > most_turn) break;
            // Too steep, taken from end to end.
            const from = baseline.points[first];
            const to = baseline.points[last];
            if (last > first and !want.allowsDirection(std.math.atan2(to[1] - from[1], to[0] - from[0]))) continue;
            const length = baseline.distance[last] - baseline.distance[first];
            const score = want.score(length, above + below) orelse continue;
            if (score <= best_score) continue;
            best_score = score;
            best = .{ .first = first, .last = last, .above = above, .below = below };
        }
    }
    const found = best orelse return null;
    return .{ .baseline = baseline.*, .first = found.first, .last = found.last, .above = found.above, .below = found.below, .score = best_score };
}

/// A name ready to be written: its glyphs and how they are measured.
const Lettering = struct {
    line: *const Line,
    /// The text's length at normal letter spacing, in letter heights.
    natural_length: f64 = 0,
    /// Chinese, Japanese and Korean: characters that fill a square, with no
    /// capitals among them. The letter height of such a name is the height
    /// of its tallest character, and `scale` and `foot` take a glyph's
    /// lengths (which are in the font's capital letter heights, from the
    /// line the font writes on) to that.
    square: bool = false,
    scale: f64 = 1,
    foot: f64 = 0,

    fn of(line: *const Line) Lettering {
        var lettering: Lettering = .{ .line = line };
        if (line.count == 0) return lettering;
        lettering.square = line.glyphs[0].square;
        if (lettering.square) {
            var foot = std.math.inf(f64);
            var head = -std.math.inf(f64);
            for (line.slice()) |set| {
                const glyph = set.picture;
                if (glyph.x1 <= glyph.x0) continue; // a space
                foot = @min(foot, set.y + glyph.y0 + glyph.margin);
                head = @max(head, set.y + glyph.y1 - glyph.margin);
            }
            if (head > foot) {
                lettering.scale = 1 / (head - foot);
                lettering.foot = foot;
            }
        }
        lettering.natural_length = line.length * lettering.scale;
        return lettering;
    }
};

/// Writes a name in its text bounds. The name is set out flat, as a
/// rectangle of text with its letters spread to span the bounds
/// (`Want.span`), and the rectangle is then bent along the baseline
/// (`Placement.bend`), so the letters lean and widen with the bend instead
/// of standing stiffly on it, and joined letters stay joined.
fn emitText(gpa: Allocator, out: *std.ArrayList(Vertex), plane: Plane, placement: Placement, lettering: Lettering, want: Want, largest_patch: f64, color: [4]u8, halo: [4]u8) !void {
    const line = lettering.line;
    const height = want.letterHeight(placement.length(), placement.height());
    if (height <= 0) return;
    // One of the glyphs' units, on the map.
    const unit = height * lettering.scale;

    // The letters are spread out to span the bounds, as far as they may be.
    const length = want.span(placement.length(), height);
    const gap = if (want.gaps > 0) (length - want.natural_length * height) / want.gaps else 0;

    // Chinese, Japanese and Korean are written in a row or in a column.
    // Along a baseline steeper than 45 degrees the name is a column, read
    // from the top, so that no character lies on its side.
    const middle = placement.baseline.at(placement.start() + placement.length() / 2);
    const climb = std.math.atan2(middle.tangent[1], middle.tangent[0]) - (plane.eastAt(middle.point) orelse 0);
    const column = lettering.square and @abs(@sin(climb)) > @sin(std.math.degreesToRadians(45.0));
    // A baseline runs from west to east, so the top of one that climbs is its end.
    const top_is_the_end = column and @sin(climb) > 0;
    // Which way a column's characters face: their heads toward the top.
    const facing: f64 = if (top_is_the_end) -1 else 1;

    const start = placement.start() + (placement.length() - length) / 2;
    for (line.slice()) |set| {
        const glyph = set.picture;
        if (glyph.x1 <= glyph.x0) continue; // a space
        const advance = set.advance * unit;
        // Where the pen is for this glyph, along the name from its start.
        // A column that is read from the baseline's far end is set out
        // from that end.
        const along = set.x * unit + gap * @as(f64, @floatFromInt(set.gaps_before));
        const pen = start + if (top_is_the_end) length - along - advance else along;

        // The bend is followed in strips: more of them the more the
        // baseline turns under this glyph.
        const before = placement.baseline.at(pen + @min(glyph.x0 * unit, 0)).tangent;
        const after = placement.baseline.at(pen + @max(glyph.x1 * unit, advance)).tangent;
        const turn = std.math.acos(std.math.clamp(before[0] * after[0] + before[1] * after[1], -1, 1));
        const strips: usize = @intFromFloat(std.math.clamp(@ceil(turn / std.math.degreesToRadians(2.0)), 1, 8));

        for (0..strips) |strip| {
            const cuts = [2]f64{
                @as(f64, @floatFromInt(strip)) / @as(f64, @floatFromInt(strips)),
                @as(f64, @floatFromInt(strip + 1)) / @as(f64, @floatFromInt(strips)),
            };
            var on_plane: [4]Vec2 = undefined;
            var uvs: [4][2]f32 = undefined;
            // The strip's corners, as shares of the glyph's picture from
            // its left and from its bottom. A row is cut across its
            // glyphs' width and a column across their height.
            const corners: [4][2]f64 = if (column)
                .{ .{ 0, cuts[0] }, .{ 1, cuts[0] }, .{ 1, cuts[1] }, .{ 0, cuts[1] } }
            else
                .{ .{ cuts[0], 0 }, .{ cuts[1], 0 }, .{ cuts[1], 1 }, .{ cuts[0], 1 } };
            for (&on_plane, &uvs, corners) |*point, *uv, corner| {
                const x = glyph.x0 + (glyph.x1 - glyph.x0) * corner[0];
                const y = glyph.y0 + (glyph.y1 - glyph.y0) * corner[1];
                uv.* = .{
                    @floatCast(glyph.u0 + (glyph.u1 - glyph.u0) * corner[0]),
                    @floatCast(glyph.v1 + (glyph.v0 - glyph.v1) * corner[1]),
                };
                point.* = if (column)
                    // Each character is centred in its square of the column.
                    placement.bend(
                        pen + advance / 2 - facing * (y - (glyph.y0 + glyph.y1) / 2) * unit,
                        facing * (x - set.advance / 2) * unit,
                    )
                else
                    // The letters' feet are half a letter height below the
                    // middle of the bounds.
                    placement.bend(pen + x * unit, (set.y + y - lettering.foot) * unit - height / 2);
            }
            try emitPatch(gpa, out, plane, on_plane, uvs, @floatCast(height), color, halo, largest_patch);
        }
    }
}

// ---------------------------------------------------------------------------
// Showing the fit

/// Draws a country's medial axis and, if its name was placed, the baseline
/// and text bounds, as thin lines.
fn emitFit(gpa: Allocator, out: *std.ArrayList(Vertex), country: Country, placement: ?Placement, font: Font, colors: Colors) !void {
    const plane = country.plane;
    const skeleton = country.skeleton;
    // Thicker for bigger countries, within limits (in radians of arc).
    const thickness = std.math.clamp(0.02 * skeleton.widest_radius, 0.0002, 0.0012);

    for (skeleton.edges) |edge| {
        try emitLine(gpa, out, plane, &.{ skeleton.nodes[edge[0]].at, skeleton.nodes[edge[1]].at }, thickness * 0.6, font, colors.medial_axis);
    }

    const found = placement orelse return;
    const baseline = &found.baseline;
    try emitLine(gpa, out, plane, &baseline.points, thickness, font, colors.baseline);

    // The bounds: their two long sides run beside the baseline, and their
    // ends cross it squarely.
    var sides: [2][samples]Vec2 = undefined;
    const count = found.last - found.first + 1;
    for (found.first..found.last + 1) |i| {
        const point = baseline.points[i];
        const tangent = baseline.tangentAt(i);
        const normal: Vec2 = .{ -tangent[1], tangent[0] };
        for (&sides, [_]f64{ -found.below, found.above }) |*side, reach| {
            side[i - found.first] = .{ point[0] + normal[0] * reach, point[1] + normal[1] * reach };
        }
    }
    for (&sides) |*side| try emitLine(gpa, out, plane, side[0..count], thickness, font, colors.bounds);
    for ([_]usize{ 0, count - 1 }) |end| {
        try emitLine(gpa, out, plane, &.{ sides[0][end], sides[1][end] }, thickness, font, colors.bounds);
    }
}

/// A line through `points` (on a flat map), as one thin quad per segment.
fn emitLine(gpa: Allocator, out: *std.ArrayList(Vertex), plane: Plane, points: []const Vec2, thickness: f64, font: Font, color: [4]u8) !void {
    for (points[0 .. points.len - 1], points[1..]) |a, b| {
        const d: Vec2 = .{ b[0] - a[0], b[1] - a[1] };
        const segment = @sqrt(d[0] * d[0] + d[1] * d[1]);
        if (segment < 1e-12) continue;
        const side: Vec2 = .{ -d[1] / segment * thickness / 2, d[0] / segment * thickness / 2 };
        const corners = [4]Vec2{
            .{ a[0] - side[0], a[1] - side[1] }, .{ b[0] - side[0], b[1] - side[1] },
            .{ b[0] + side[0], b[1] + side[1] }, .{ a[0] + side[0], a[1] + side[1] },
        };
        try emitPatch(gpa, out, plane, corners, @splat(font.solid_uv), -1, color, no_halo, largest_flat_patch);
    }
}

/// Appends a four-cornered patch, given by its corners on a flat map (in
/// order round it) and their places in the font atlas.
///
/// Two triangles are flat, and the globe is not: a patch the size of one
/// of Russia's glyphs would cut through the globe like a chord through a
/// circle, with its middle under the surface. So a large patch is split
/// into a grid of small ones, each of whose corners is put on the globe.
/// `largest_patch` is the longest side a piece may have.
fn emitPatch(gpa: Allocator, out: *std.ArrayList(Vertex), plane: Plane, corners: [4]Vec2, uvs: [4][2]f32, size: f32, color: [4]u8, halo: [4]u8, largest_patch: f64) !void {
    const longest_side = @max(
        @max(distanceBetween(corners[0], corners[1]), distanceBetween(corners[1], corners[2])),
        @max(distanceBetween(corners[2], corners[3]), distanceBetween(corners[3], corners[0])),
    );
    const cells: usize = @intFromFloat(std.math.clamp(@ceil(longest_side / largest_patch), 1, 64));

    try out.ensureUnusedCapacity(gpa, cells * cells * 6);
    for (0..cells) |row| {
        for (0..cells) |column| {
            var quad: [4]Vertex = undefined;
            // This cell's corners, as how far across and up the patch they are.
            const steps = [4][2]usize{ .{ column, row }, .{ column + 1, row }, .{ column + 1, row + 1 }, .{ column, row + 1 } };
            for (&quad, steps) |*vertex, step| {
                const across = @as(f64, @floatFromInt(step[0])) / @as(f64, @floatFromInt(cells));
                const up = @as(f64, @floatFromInt(step[1])) / @as(f64, @floatFromInt(cells));
                // Weights of the patch's four corners at this spot.
                const weights = [4]f64{ (1 - across) * (1 - up), across * (1 - up), across * up, (1 - across) * up };
                var point: Vec2 = .{ 0, 0 };
                var uv: [2]f64 = .{ 0, 0 };
                for (weights, corners, uvs) |weight, corner, corner_uv| {
                    point = .{ point[0] + weight * corner[0], point[1] + weight * corner[1] };
                    uv = .{ uv[0] + weight * corner_uv[0], uv[1] + weight * corner_uv[1] };
                }
                vertex.* = .{
                    .position = math.toFloat3(plane.unflatten(point)),
                    .uv = .{ @floatCast(uv[0]), @floatCast(uv[1]) },
                    .size = size,
                    .color = color,
                    .halo = halo,
                };
            }
            out.appendSliceAssumeCapacity(&.{ quad[0], quad[1], quad[2], quad[0], quad[2], quad[3] });
        }
    }
}

// ---------------------------------------------------------------------------
// Small things

fn distanceBetween(a: Vec2, b: Vec2) f64 {
    return std.math.hypot(b[0] - a[0], b[1] - a[1]);
}

// ---------------------------------------------------------------------------
// Tests

const testing = std.testing;
/// A country made of one outline, for the tests. Allocates from `arena`.
fn testCountry(arena: Allocator, outline: []const Vec2) !Country {
    return testCountryOn(arena, .around(&.{.{ .lon = 0, .lat = 0 }}), outline);
}

/// The same, with the outline given on a flat map of your choosing.
fn testCountryOn(arena: Allocator, plane: Plane, outline: []const Vec2) !Country {
    const border = try arena.alloc([]const Vec2, 1);
    border[0] = try skeleton_zig.resample(arena, outline, border_points);
    const skeleton = try skeleton_zig.build(arena, testing.allocator, border);
    return .{
        .name = "Test",
        .plane = plane,
        .border = border,
        .skeleton = skeleton,
        .spine = try spineOf(arena, skeleton),
    };
}

fn latitudeOf(place: Vec3) f64 {
    return std.math.radiansToDegrees(std.math.asin(place[1]));
}

fn longitudeOf(place: Vec3) f64 {
    return std.math.radiansToDegrees(std.math.atan2(place[0], place[2]));
}

test "a flat map and back" {
    const points = [_]wf.Point{ .{ .lon = 10, .lat = 40 }, .{ .lon = 20, .lat = 40 }, .{ .lon = 15, .lat = 50 } };
    const plane: Plane = .around(&points);
    const place = wf.lonLatToUnit(12, 47);
    const back = plane.unflatten(plane.flatten(place));
    try testing.expectApproxEqAbs(@as(f64, 0), math.length(back - @as(Vec3, place)), 1e-12);
    // North of the centre is up, east of it is right.
    try testing.expect(plane.flatten(wf.lonLatToUnit(15, 60))[1] > 0);
    try testing.expect(plane.flatten(wf.lonLatToUnit(30, 43))[0] > 0);
}

test "a flat map is centred on the area, not on where the outline's points crowd" {
    // A box from 0 to 20 degrees east on the equator, with a hundred extra
    // points along its east side (an intricate coast).
    var outline: [103]wf.Point = undefined;
    outline[0] = .{ .lon = 0, .lat = 5 };
    outline[1] = .{ .lon = 0, .lat = -5 };
    for (outline[2..], 0..) |*point, i| point.* = .{ .lon = 20, .lat = -5 + @as(f32, @floatFromInt(i)) * 0.1 };
    const plane: Plane = .around(&outline);
    try testing.expectApproxEqAbs(@as(f64, 10), longitudeOf(plane.centre), 0.1);
    try testing.expectApproxEqAbs(@as(f64, 0), latitudeOf(plane.centre), 0.1);
}

test "east on a flat map follows the parallels" {
    const plane: Plane = .around(&.{.{ .lon = 0, .lat = 50 }});
    try testing.expectApproxEqAbs(@as(f64, 0), plane.eastAt(.{ 0, 0 }).?, 1e-4);
    try testing.expectApproxEqAbs(@as(f64, 0), plane.eastAt(.{ 0, 0.2 }).?, 1e-4);
    // East of the centre, the parallels curve up toward the pole.
    const east_there = plane.eastAt(plane.flatten(wf.lonLatToUnit(30, 50))).?;
    try testing.expect(east_there > std.math.degreesToRadians(15.0));
    // At a pole there is no east.
    try testing.expect(plane.eastAt(plane.flatten(.{ 0, 1, 0 })) == null);
}

test "letters are as large as their bounds allow" {
    const want: Want = .{ .natural_length = 4, .margin = 0.25, .tallest = 1 };
    // Long bounds: the letters fill the height, less the margin.
    try testing.expectApproxEqAbs(@as(f64, 0.75), want.letterHeight(100, 1), 1e-12);
    // Short bounds: the name's length (4 x 0.75 = 3) plus the end margins
    // (0.25) has to fit.
    try testing.expectApproxEqAbs(@as(f64, 0.75), want.letterHeight(3.25, 2), 1e-12);
    // And never taller than the limit.
    try testing.expectApproxEqAbs(@as(f64, 1), want.letterHeight(100, 8), 1e-12);
}

test "letters are spread out to span their bounds, up to a limit" {
    // Five letters, so four gaps, each of which may open by one letter height.
    var want: Want = .{ .natural_length = 4, .gaps = 4, .margin = 0, .tallest = 1, .max_gap = 1 };
    try testing.expectApproxEqAbs(@as(f64, 4), want.span(4, 1), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 6), want.span(6, 1), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 8), want.span(20, 1), 1e-12);

    // Long low bounds against short tall ones: which is better depends on
    // how much the span counts for.
    want.tallest = 10;
    want.max_gap = 4;
    want.span_weight = 0;
    try testing.expect(want.score(4, 1).? > want.score(8, 0.5).?);
    want.span_weight = 1;
    try testing.expect(want.score(4, 1).? < want.score(8, 0.5).?);
}

test "a rectangular country gets a name along its middle that fills it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    // 10 by 2.
    const country = try testCountry(arena_state.allocator(), &.{ .{ -5, -1 }, .{ 5, -1 }, .{ 5, 1 }, .{ -5, 1 } });
    const want: Want = .{ .natural_length = 3, .margin = 0, .tallest = 10 };
    const placement = placeName(country, .{ .overlap = 0 }, want).?;
    try testing.expect(placement.height() > 1.8);
    try testing.expect(placement.height() < 2.01);
    try testing.expectApproxEqAbs(@as(f64, 0), placement.baseline.points[samples / 2][1], 0.01);
    try testing.expect(want.letterHeight(placement.length(), placement.height()) > 1.8);

    // Allowed to overlap the border, the bounds are taller by that much
    // on each side (the widest radius here is 1).
    const over = placeName(country, .{ .overlap = 0.1 }, want).?;
    try testing.expect(over.height() > placement.height() + 0.15);
    try testing.expect(over.height() < 2.21);
}

test "the baseline of a rectangular country does not turn into its corners" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    // 6 by 2: its medial axis is a line along the middle with a branch to
    // each corner, and its spine runs from one corner to another.
    const country = try testCountry(arena_state.allocator(), &.{ .{ -3, -1 }, .{ 3, -1 }, .{ 3, 1 }, .{ -3, 1 } });
    const untrimmed = baselineOf(country, .{ .smoothing = 0.03, .end_trim = 0, .overlap = 0 }).?;
    try testing.expect(@abs(untrimmed.points[0][1]) > 0.5);

    const baseline = baselineOf(country, .{ .smoothing = 0.03, .overlap = 0 }).?;
    for (baseline.points) |point| try testing.expectApproxEqAbs(@as(f64, 0), point[1], 0.05);
    // It runs from border to border.
    try testing.expectApproxEqAbs(@as(f64, -3), baseline.points[0][0], 0.05);
    try testing.expectApproxEqAbs(@as(f64, 3), baseline.points[samples - 1][0], 0.05);
}

test "the long axis of a shape" {
    // A 4 by 2 box turned by 30 degrees, well away from the origin, and
    // the same run round the other way.
    const angle = std.math.degreesToRadians(30.0);
    var box = [_]Vec2{ .{ -2, -1 }, .{ 2, -1 }, .{ 2, 1 }, .{ -2, 1 } };
    for (&box) |*p| {
        const flat = p.*;
        p.* = .{ 7 + flat[0] * @cos(angle) - flat[1] * @sin(angle), -3 + flat[0] * @sin(angle) + flat[1] * @cos(angle) };
    }
    try testing.expectApproxEqAbs(angle, longAxis(&box), 1e-9);
    std.mem.reverse(Vec2, &box);
    try testing.expectApproxEqAbs(angle, longAxis(&box), 1e-9);
}

test "a short name turns less than a long one" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    // A band one unit wide following the parabola y = x * x / 8: from end
    // to end it turns through more than 100 degrees.
    var outline: [42]Vec2 = undefined;
    for (0..21) |i| {
        const x = @as(f64, @floatFromInt(i)) / 2 - 5;
        outline[i] = .{ x, x * x / 8 - 0.5 };
        outline[41 - i] = .{ x, x * x / 8 + 0.5 };
    }
    const country = try testCountry(arena_state.allocator(), &outline);
    const ten_degrees = std.math.degreesToRadians(10.0);
    var want: Want = .{ .natural_length = 4, .margin = 0, .tallest = 10, .max_gap = 4, .span_weight = 1, .max_turn_per_cluster = ten_degrees };
    for ([_]f64{ 3, 9 }) |gaps| {
        want.gaps = gaps;
        const placement = placeName(country, .{ .smoothing = 0.03 }, want).?;
        const heading = placement.baseline.heading;
        const turn = @abs(heading[placement.last] - heading[placement.first]);
        try testing.expect(turn <= gaps * ten_degrees + 1e-9);
        try testing.expect(turn > (gaps - 1) * ten_degrees);
    }
}

test "a compact country gets a straight name along its long axis" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    // 3 by 2: its spine is two corner branches and little between them.
    const country = try testCountry(arena_state.allocator(), &.{ .{ -1.5, -1 }, .{ 1.5, -1 }, .{ 1.5, 1 }, .{ -1.5, 1 } });
    const baseline = baselineOf(country, .{ .overlap = 0 }).?;
    for (baseline.points) |point| try testing.expectApproxEqAbs(@as(f64, 0), point[1], 0.05);
    try testing.expectApproxEqAbs(@as(f64, -1.5), baseline.points[0][0], 0.05);
    try testing.expectApproxEqAbs(@as(f64, 1.5), baseline.points[samples - 1][0], 0.05);
}

test "a slanted country gets a name along its length" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    // 10 by 2 hundredths of a radian, turned 40 degrees.
    const angle = std.math.degreesToRadians(40.0);
    var outline = [_]Vec2{ .{ -0.05, -0.01 }, .{ 0.05, -0.01 }, .{ 0.05, 0.01 }, .{ -0.05, 0.01 } };
    for (&outline) |*p| {
        const flat = p.*;
        p.* = .{ flat[0] * @cos(angle) - flat[1] * @sin(angle), flat[0] * @sin(angle) + flat[1] * @cos(angle) };
    }
    const country = try testCountry(arena_state.allocator(), &outline);

    const want: Want = .{ .natural_length = 3, .margin = 0, .tallest = 10 };
    const placement = placeName(country, .{ .overlap = 0 }, want).?;
    // Nearly the full height of the country, written along its length.
    try testing.expect(placement.height() > 0.018);
    const middle = placement.baseline.at(placement.baseline.wholeLength() / 2);
    try testing.expectApproxEqAbs(@cos(angle), middle.tangent[0], 0.02);
    try testing.expectApproxEqAbs(@sin(angle), middle.tangent[1], 0.02);
}

test "a name is no steeper than it is allowed to be" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    // 2 by 10 hundredths of a radian, standing on end.
    const country = try testCountry(arena_state.allocator(), &.{ .{ -0.01, -0.05 }, .{ 0.01, -0.05 }, .{ 0.01, 0.05 }, .{ -0.01, 0.05 } });
    var want: Want = .{ .natural_length = 3, .margin = 0, .tallest = 10 };
    const free = placeName(country, .{}, want).?;
    try testing.expect(@abs(@sin(free.baseline.heading[samples / 2])) > 0.99);

    // Held to 30 degrees, it is written straight across at that tilt.
    want.max_tilt = std.math.degreesToRadians(30.0);
    const held = placeName(country, .{}, want).?;
    try testing.expectApproxEqAbs(@as(f64, 0.5), @abs(@sin(held.baseline.heading[samples / 2])), 0.01);
    try testing.expect(held.score < free.score);
}

test "a name reads eastward, wherever east is on its flat map" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    // A band of latitude (48 to 52 degrees north, 20 to 50 east) on a flat
    // map centred well to the west of it, where the map's own x direction
    // is not the band's east.
    const plane: Plane = .around(&.{.{ .lon = 0, .lat = 50 }});
    var outline: [62]Vec2 = undefined;
    for (0..31) |i| {
        const lon = 20 + @as(f64, @floatFromInt(i));
        outline[i] = plane.flatten(wf.lonLatToUnit(lon, 48));
        outline[61 - i] = plane.flatten(wf.lonLatToUnit(lon, 52));
    }
    const country = try testCountryOn(arena_state.allocator(), plane, &outline);
    const want: Want = .{ .natural_length = 6, .margin = 0, .tallest = 10 };
    const placement = placeName(country, .{}, want).?;

    // The name runs along the band, so its ends are at much the same
    // latitude, and it reads eastward.
    const start = plane.unflatten(placement.baseline.points[placement.first]);
    const finish = plane.unflatten(placement.baseline.points[placement.last]);
    try testing.expectApproxEqAbs(latitudeOf(start), latitudeOf(finish), 1);
    try testing.expect(longitudeOf(finish) > longitudeOf(start));
    // On the map that is a good way off its x direction.
    try testing.expect(placement.baseline.heading[samples / 2] > std.math.degreesToRadians(15.0));
}

test "an arc-shaped country gets a curved name" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    // A band one unit wide following the parabola y = x * x / 8.
    var outline: [42]Vec2 = undefined;
    for (0..21) |i| {
        const x = @as(f64, @floatFromInt(i)) / 2 - 5;
        outline[i] = .{ x, x * x / 8 - 0.5 };
        outline[41 - i] = .{ x, x * x / 8 + 0.5 };
    }
    const country = try testCountry(arena_state.allocator(), &outline);
    const names: Names = .{ .smoothing = 0.03, .overlap = 0 };
    const want: Want = .{ .natural_length = 8, .margin = 0, .tallest = 10 };

    const straight = bestRun(&straightBaseline(country, names, 0).?, want).?;
    const curved = placeName(country, names, want).?;
    // A straight name soon runs into the borders; one along the spine can
    // be longer, and so bigger.
    try testing.expect(curved.length() > straight.length() * 1.4);
    try testing.expect(curved.score > straight.score * 1.4);
    // The baseline stays on the parabola.
    for (curved.first..curved.last + 1) |i| {
        const p = curved.baseline.points[i];
        try testing.expectApproxEqAbs(p[0] * p[0] / 8, p[1], 0.15);
    }
}

test "a large glyph is split up so that it stays on the globe" {
    var out: std.ArrayList(Vertex) = .empty;
    defer out.deinit(testing.allocator);
    const plane: Plane = .around(&.{.{ .lon = 100, .lat = 60 }});
    // A patch 0.3 radians (1900 km) square: as two flat triangles its middle
    // would be 0.011 globe radii (70 km) under the surface.
    const corners = [4]Vec2{ .{ -0.15, -0.15 }, .{ 0.15, -0.15 }, .{ 0.15, 0.15 }, .{ -0.15, 0.15 } };
    try emitPatch(testing.allocator, &out, plane, corners, @splat(.{ 0, 0 }), 0.3, .{ 0, 0, 0, 255 }, no_halo, largest_flat_patch);
    try testing.expectEqual(@as(usize, 15 * 15 * 6), out.items.len);
    var i: usize = 0;
    while (i < out.items.len) : (i += 3) {
        // The middle of every triangle is within a hair of the surface.
        var middle: Vec3 = .{ 0, 0, 0 };
        for (out.items[i..][0..3]) |vertex| middle += Vec3{ vertex.position[0] / 3.0, vertex.position[1] / 3.0, vertex.position[2] / 3.0 };
        try testing.expect(math.length(middle) > 1 - 1e-4);
    }
    // A small patch is left as two triangles.
    out.clearRetainingCapacity();
    const small = [4]Vec2{ .{ 0, 0 }, .{ 0.01, 0 }, .{ 0.01, 0.01 }, .{ 0, 0.01 } };
    try emitPatch(testing.allocator, &out, plane, small, @splat(.{ 0, 0 }), 0.01, .{ 0, 0, 0, 255 }, no_halo, largest_flat_patch);
    try testing.expectEqual(@as(usize, 6), out.items.len);
}

/// A stand-in for a font, which can write the letters it is given and no
/// others, one glyph a letter. It leaves each letter in its glyph's `x`.
const TestFont = struct {
    letters: []const Codepoint,

    fn font(test_font: *TestFont) Font {
        return .{ .context = test_font, .writeFn = write };
    }

    fn write(context: *anyopaque, text: []const Codepoint, line: *Line) bool {
        const test_font: *const TestFont = @ptrCast(@alignCast(context));
        line.* = .{};
        for (text) |letter| {
            if (std.mem.indexOfScalar(Codepoint, test_font.letters, letter) == null) return false;
            line.glyphs[line.count] = .{ .x = @floatFromInt(letter), .advance = 1 };
            line.count += 1;
        }
        return true;
    }

    fn expectWritten(expected: []const Codepoint, line: *const Line) !void {
        try testing.expectEqual(expected.len, line.count);
        for (expected, line.slice()) |letter, glyph| try testing.expectEqual(@as(f32, @floatFromInt(letter)), glyph.x);
    }
};

test "a country is given its endonym only if the font can write all of it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var test_font: TestFont = .{ .letters = &.{ 'J', 'A', 'P', 'N', 0xDC } };

    var country = try testCountry(arena_state.allocator(), &.{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } });
    country.name = "Japan";
    country.endonym = "日本";
    var line: Line = .{};
    writeName(country, .{ .endonyms = true }, test_font.font(), &line);
    try TestFont.expectWritten(&.{ 'J', 'A', 'P', 'A', 'N' }, &line);

    test_font.letters = &.{ 'J', 'A', 'P', 'N', 0xDC, '日', '本' };
    writeName(country, .{ .endonyms = true }, test_font.font(), &line);
    try TestFont.expectWritten(&.{ '日', '本' }, &line);
    writeName(country, .{ .endonyms = false }, test_font.font(), &line);
    try TestFont.expectWritten(&.{ 'J', 'A', 'P', 'A', 'N' }, &line);

    // Capitals that are given ready-made are used as they are.
    country.endonym = "N\u{fc}";
    country.endonym_capitals = "NAP\u{dc}";
    writeName(country, .{ .endonyms = true }, test_font.font(), &line);
    try TestFont.expectWritten(&.{ 'N', 'A', 'P', 0xDC }, &line);

    // A name the font can write in neither language is left out.
    country.name = "Xyz";
    country.endonym = "";
    writeName(country, .{ .endonyms = true }, test_font.font(), &line);
    try testing.expectEqual(@as(usize, 0), line.count);
}
