//! City markers and names, drawn over the globe on the canvas with the
//! menu's font.
//!
//! The places are Natural Earth's populated places (tools/bake_cities.py),
//! each with the least web-map zoom level at which its cartographers show
//! it. A frame's names are chosen by greedy point-feature label placement:
//! the places are tried in order of importance, each with its name to the
//! right, to the left, above or below its marker, and one is left out if no
//! position is free. A name keeps the side it had in the last frame while
//! that still does, and fades in and out, so that the names hold still
//! while the view moves.

const std = @import("std");
const math = @import("math.zig");
const Camera = @import("camera.zig").Camera;
const canvas_zig = @import("canvas.zig");
const labels = @import("labels.zig");
const sdf_font = @import("sdf_font.zig");
const style = @import("style.zig");
const wf = @import("worldfile.zig");
const Allocator = std.mem.Allocator;
const Canvas = canvas_zig.Canvas;
const Rect = canvas_zig.Rect;

const Settings = @import("settings.zig").Settings.Cities;

pub const Kind = enum(u8) { capital, region_capital, other };

pub const City = struct {
    /// On the unit sphere.
    position: math.Vec3,
    min_zoom: f32,
    kind: Kind,
    population: u32,
    name: []const u8,
    /// The code of the country it is in (Natural Earth's `ADM0_A3`).
    country: []const u8,
};

/// The cities and how each was drawn in the last frame, which the next
/// frame goes by so that names do not jump about.
pub const Layer = struct {
    cities: []const City = &.{},
    states: []State = &.{},

    const State = struct {
        /// 0 to 1; a name fades in and out.
        opacity: f32 = 0,
        /// Which of the four sides of its marker its name was on, if it had one.
        side: ?u2 = null,
    };

    /// Parses assets/cities.tsv. The names point into `bytes`.
    pub fn load(arena: Allocator, bytes: []const u8) !Layer {
        var cities: std.ArrayList(City) = .empty;
        var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
        while (lines.next()) |line| {
            var fields = std.mem.splitScalar(u8, line, '\t');
            // A line that is not a city's is passed over; the rest are read.
            const lon = std.fmt.parseFloat(f64, fields.next() orelse continue) catch continue;
            const lat = std.fmt.parseFloat(f64, fields.next() orelse continue) catch continue;
            const min_zoom = std.fmt.parseFloat(f32, fields.next() orelse continue) catch continue;
            if (!std.math.isFinite(lon) or !std.math.isFinite(lat) or !std.math.isFinite(min_zoom)) continue;
            const kind = std.fmt.parseInt(u8, fields.next() orelse continue, 10) catch continue;
            const country = fields.next() orelse continue;
            const population = std.fmt.parseInt(i64, fields.next() orelse continue, 10) catch 0;
            const name = fields.next() orelse continue;
            try cities.append(arena, .{
                .position = wf.lonLatToUnit(lon, lat),
                .min_zoom = min_zoom,
                .kind = @enumFromInt(@min(kind, 2)),
                .population = @intCast(std.math.clamp(population, 0, std.math.maxInt(u32))),
                .name = name,
                .country = country,
            });
        }
        const states = try arena.alloc(State, cities.items.len);
        @memset(states, .{});
        return .{ .cities = try cities.toOwnedSlice(arena), .states = states };
    }
};

/// The names of countries and regions as they are on screen this frame,
/// for finding their ink.
pub const CountryNames = struct {
    /// The countries' names.
    vertices: []const labels.Vertex = &.{},
    /// The names of the entered country's regions, in as many lists as
    /// they come in.
    regions: []const []const labels.Vertex = &.{},
    /// The name of the country that has been entered gives way to its
    /// regions' names, as the label shader has it (`entered` and `ghost`
    /// in shaders.glsl): which name that is (-1 for none), the cap height
    /// of the largest name among the regions, and how much of its opacity
    /// the name keeps once it has given way.
    entered_owner: f32 = -1,
    largest_region_name: f32 = 0,
    faded_opacity: f32 = 1,
    /// The atlas the vertices' texture coordinates refer to.
    atlas: []const u8 = &.{},
    atlas_size: usize = 0,
    /// The least and greatest capital heights that are drawn, in pixels.
    smallest: f32 = 0,
    tallest: f32 = 0,
};

/// Which cells of a coarse grid over the window have country-name ink in them.
const Ink = struct {
    cells: []bool,
    across: usize,
    down: usize,
    cell: f32,

    fn covered(ink: Ink, r: Rect) usize {
        if (ink.cells.len == 0) return 0;
        const x0: usize = @intFromFloat(std.math.clamp(r.x / ink.cell, 0, @as(f32, @floatFromInt(ink.across - 1))));
        const x1: usize = @intFromFloat(std.math.clamp(r.right() / ink.cell, 0, @as(f32, @floatFromInt(ink.across - 1))));
        const y0: usize = @intFromFloat(std.math.clamp(r.y / ink.cell, 0, @as(f32, @floatFromInt(ink.down - 1))));
        const y1: usize = @intFromFloat(std.math.clamp(r.bottom() / ink.cell, 0, @as(f32, @floatFromInt(ink.down - 1))));
        var count: usize = 0;
        for (y0..y1 + 1) |y| {
            for (x0..x1 + 1) |x| count += @intFromBool(ink.cells[y * ink.across + x]);
        }
        return count;
    }
};

const Projection = struct {
    matrix: math.Mat4,
    eye: math.Vec3,
    size: [2]f32,
    /// The camera does not look at the globe's centre.
    tilted: bool = false,

    /// Where a point of the unit sphere is in the window, or null if it is
    /// over the horizon.
    fn toWindow(p: Projection, point: math.Vec3) ?[2]f32 {
        if (math.dot(point, p.eye) < 1.0) return null;
        const v: [3]f32 = math.toFloat3(point);
        const m = p.matrix;
        const x = m[0] * v[0] + m[4] * v[1] + m[8] * v[2] + m[12];
        const y = m[1] * v[0] + m[5] * v[1] + m[9] * v[2] + m[13];
        const w = m[3] * v[0] + m[7] * v[1] + m[11] * v[2] + m[15];
        if (w <= 0) return null;
        return .{ (x / w * 0.5 + 0.5) * p.size[0], (0.5 - y / w * 0.5) * p.size[1] };
    }
};

/// Marks the cells that the shown names' ink falls in: the countries'
/// names, but for those that have faded back behind their regions' names,
/// and the regions' names.
fn findInk(arena: Allocator, projection: Projection, names: CountryNames, pixels_per_radian: f32, cell: f32) !Ink {
    const across: usize = @intFromFloat(@ceil(projection.size[0] / cell));
    const down: usize = @intFromFloat(@ceil(projection.size[1] / cell));
    const ink: Ink = .{ .cells = try arena.alloc(bool, across * down), .across = across, .down = down, .cell = cell };
    @memset(ink.cells, false);
    if (names.atlas_size == 0) return ink;

    // Nothing farther than this from the point below the camera is in the
    // window: where a ray through the window's corner meets the globe, or
    // the horizon if it misses or the camera is tilted. A little is added for the land's height.
    const distance = math.length(projection.eye);
    const below = math.scale(projection.eye, 1 / distance);
    const corner_angle = std.math.atan(@tan(Camera.fov_y / 2) * std.math.hypot(1.0, @as(f64, projection.size[0] / projection.size[1])));
    const horizon = std.math.acos(1 / distance);
    const reach = distance * @sin(corner_angle);
    const in_view = if (reach < 1 and !projection.tilted) @min(std.math.asin(reach) - corner_angle, horizon) else horizon;
    const least_dot: f32 = @floatCast(@cos(@min(in_view * 1.15 + 0.01, std.math.pi)));
    const below_f: [3]f32 = math.toFloat3(below);

    markInk(ink, projection, names, names.vertices, pixels_per_radian, below_f, least_dot);
    for (names.regions) |vertices| markInk(ink, projection, names, vertices, pixels_per_radian, below_f, least_dot);
    return ink;
}

/// `findInk` for one list of names' triangles.
fn markInk(ink: Ink, projection: Projection, names: CountryNames, vertices: []const labels.Vertex, pixels_per_radian: f32, below: [3]f32, least_dot: f32) void {
    const across = ink.across;
    const down = ink.down;
    const cell = ink.cell;
    var i: usize = 0;
    while (i + 2 < vertices.len) : (i += 3) {
        const triangle = vertices[i..][0..3];
        if (triangle[0].size < 0) continue; // the lines that show the fit
        const at = triangle[0].position;
        if (at[0] * below[0] + at[1] * below[1] + at[2] * below[2] < least_dot) continue;
        // The shader's own rules for which names are drawn (label_vs).
        const first: math.Vec3 = .{ at[0], at[1], at[2] };
        const per_radian = pixels_per_radian / @as(f32, @floatCast(math.length(projection.eye - first)));
        const height = triangle[0].size * per_radian;
        if (height < names.smallest * 0.9 or height > names.tallest * 1.3) continue;
        if (triangle[0].owner >= 0 and triangle[0].owner == names.entered_owner and names.faded_opacity < 0.6) {
            const readable = (names.largest_region_name * per_radian - names.smallest) / (names.smallest * (style.name_ghost_range - 1));
            if (readable > 0.5) continue;
        }

        var corners: [3][2]f32 = undefined;
        var visible = true;
        for (triangle, &corners) |vertex, *corner| {
            corner.* = projection.toWindow(.{ vertex.position[0], vertex.position[1], vertex.position[2] }) orelse {
                visible = false;
                break;
            };
        }
        if (!visible) continue;

        const left = @min(corners[0][0], corners[1][0], corners[2][0]);
        const right = @max(corners[0][0], corners[1][0], corners[2][0]);
        const top = @min(corners[0][1], corners[1][1], corners[2][1]);
        const bottom = @max(corners[0][1], corners[1][1], corners[2][1]);
        if (right < 0 or bottom < 0 or left >= projection.size[0] or top >= projection.size[1]) continue;
        const area = (corners[1][0] - corners[0][0]) * (corners[2][1] - corners[0][1]) - (corners[2][0] - corners[0][0]) * (corners[1][1] - corners[0][1]);
        if (@abs(area) < 1e-6) continue;

        const x0: usize = @intFromFloat(@max(left / cell, 0));
        const x1: usize = @intFromFloat(@min(right / cell, @as(f32, @floatFromInt(across - 1))));
        const y0: usize = @intFromFloat(@max(top / cell, 0));
        const y1: usize = @intFromFloat(@min(bottom / cell, @as(f32, @floatFromInt(down - 1))));
        for (y0..y1 + 1) |y| {
            for (x0..x1 + 1) |x| {
                if (ink.cells[y * across + x]) continue;
                // The cell's middle, held inside the triangle, in barycentric coordinates.
                const px = (@as(f32, @floatFromInt(x)) + 0.5) * cell;
                const py = (@as(f32, @floatFromInt(y)) + 0.5) * cell;
                var b1 = ((px - corners[0][0]) * (corners[2][1] - corners[0][1]) - (corners[2][0] - corners[0][0]) * (py - corners[0][1])) / area;
                var b2 = ((corners[1][0] - corners[0][0]) * (py - corners[0][1]) - (px - corners[0][0]) * (corners[1][1] - corners[0][1])) / area;
                const slack = cell / @sqrt(@abs(area));
                if (b1 < -slack or b2 < -slack or b1 + b2 > 1 + slack) continue;
                b1 = std.math.clamp(b1, 0, 1);
                b2 = std.math.clamp(b2, 0, 1 - b1);
                const b0 = 1 - b1 - b2;
                const u = b0 * triangle[0].uv[0] + b1 * triangle[1].uv[0] + b2 * triangle[2].uv[0];
                const v = b0 * triangle[0].uv[1] + b1 * triangle[1].uv[1] + b2 * triangle[2].uv[1];
                const limit: f32 = @floatFromInt(names.atlas_size - 1);
                const ax: usize = @intFromFloat(std.math.clamp(u * @as(f32, @floatFromInt(names.atlas_size)), 0, limit));
                const ay: usize = @intFromFloat(std.math.clamp(v * @as(f32, @floatFromInt(names.atlas_size)), 0, limit));
                // A little outside the outline counts too.
                if (names.atlas[ay * names.atlas_size + ax] >= sdf_font.on_edge - 20) ink.cells[y * across + x] = true;
            }
        }
    }
}

const most_shown = 400;
/// Seconds a name takes to fade in or out.
const fade_time = 0.18;

/// Draws this frame's cities.
pub fn draw(
    arena: Allocator,
    canvas: *Canvas,
    layer: *Layer,
    settings: Settings,
    camera: Camera,
    size: [2]f32,
    dpi_scale: f32,
    dt: f32,
    names: CountryNames,
    /// The code of the country that has been entered, if one has.
    entered: ?[]const u8,
) void {
    if (layer.cities.len == 0) return;
    if (!settings.show) {
        for (layer.states) |*state| state.* = .{};
        return;
    }
    const aspect: f64 = size[0] / size[1];
    const projection: Projection = .{ .matrix = camera.viewProjection(aspect), .eye = camera.position(), .size = size, .tilted = camera.tilt != 0 };

    const half_fov = @tan(Camera.fov_y / 2);
    const zoom: f32 = @floatCast(Camera.zoomAt(camera.altitude(), size[1] / dpi_scale) + settings.sooner);

    const pixels_per_radian = size[1] / @as(f32, @floatCast(2 * half_fov));
    const ink: Ink = if (settings.over_country_names)
        .{ .cells = &.{}, .across = 0, .down = 0, .cell = 1 }
    else
        findInk(arena, projection, names, pixels_per_radian, 4 * dpi_scale) catch return;

    const least_population: u32 = switch (settings.least_population) {
        .any => 0,
        .hundred_thousand => 100_000,
        .half_million => 500_000,
        .million => 1_000_000,
        .five_million => 5_000_000,
    };
    const font = canvas.font;
    const gap = 4 * dpi_scale;
    const marker_scale = dpi_scale * @as(f32, @floatCast(settings.marker_size));
    var taken: [2 * most_shown]Rect = undefined;
    var num_taken: usize = 0;
    const fade_step = if (fade_time > 0) dt / fade_time else 1;

    for (layer.cities, layer.states) |city, *state| {
        // A place that is shown is kept a little past where it would not
        // have been taken up, so that it does not come and go at the limit.
        const was_shown = state.side != null;
        const zoom_slack: f32 = if (was_shown) 0.15 else 0;
        var wanted = city.min_zoom <= zoom + zoom_slack and city.population >= least_population and num_taken + 2 <= taken.len;
        // With a country entered, the other countries are dimmed and show
        // no cities.
        if (entered) |code| {
            if (!std.mem.eql(u8, city.country, code)) wanted = false;
        } else if (settings.only_in_entered_country) wanted = false;
        const at = projection.toWindow(city.position) orelse {
            state.* = .{};
            continue;
        };
        if (at[0] < 0 or at[1] < 0 or at[0] >= size[0] or at[1] >= size[1]) {
            state.* = .{};
            continue;
        }
        if (!wanted and state.opacity <= 0) continue;

        const radius = marker_scale * markerRadius(city, settings.size_by_population);
        const marker: Rect = .{ .x = at[0] - radius, .y = at[1] - radius, .w = 2 * radius, .h = 2 * radius };
        const width = font.measure(city.name);
        const line = font.line_height;
        const sides = [4]Rect{
            .{ .x = at[0] + radius + gap, .y = at[1] - line / 2, .w = width, .h = line },
            .{ .x = at[0] - radius - gap - width, .y = at[1] - line / 2, .w = width, .h = line },
            .{ .x = at[0] - width / 2, .y = at[1] - radius - gap * 0.5 - line, .w = width, .h = line },
            .{ .x = at[0] - width / 2, .y = at[1] + radius + gap * 0.5, .w = width, .h = line },
        };

        // Whether a city keeps clear of the others. (Country names: `ink`.)
        const crowded = !settings.over_other_cities;
        var side: ?u2 = null;
        if (wanted) {
            // A marker on a glyph: how many cells of it, before that counts.
            const marker_ink = ink.covered(marker);
            if (city.kind != .capital and marker_ink > @as(usize, if (was_shown) 1 else 0)) wanted = false;
            if (crowded and overlaps(taken[0..num_taken], marker)) wanted = false;
        }
        if (wanted) {
            // Last frame's side first, and with some ink allowed it, so
            // that the name stays where it is while it nearly fits.
            if (state.side) |last| {
                const cells = @max(sides[last].w * sides[last].h / (ink.cell * ink.cell), 1);
                const allowed: usize = @intFromFloat(cells * 0.06);
                if (!(crowded and overlaps(taken[0..num_taken], sides[last])) and ink.covered(sides[last]) <= allowed) side = last;
            }
            if (side == null) {
                var least_ink: usize = std.math.maxInt(usize);
                for (sides, 0..) |box, i| {
                    if (crowded and overlaps(taken[0..num_taken], box)) continue;
                    const covered = ink.covered(box);
                    if (covered == 0) {
                        side = @intCast(i);
                        break;
                    }
                    // Only a capital is written over a country's name.
                    if (city.kind == .capital and covered < least_ink) {
                        side = @intCast(i);
                        least_ink = covered;
                    }
                }
            }
        }

        if (side) |chosen| {
            taken[num_taken] = marker;
            taken[num_taken + 1] = sides[chosen];
            num_taken += 2;
            // A name that changes sides fades in afresh.
            if (state.side != null and state.side.? != chosen) state.opacity = 0;
            state.side = chosen;
            state.opacity = @min(state.opacity + fade_step, 1);
        } else {
            state.opacity -= fade_step;
            if (state.opacity <= 0) {
                state.* = .{};
                continue;
            }
        }
        const drawn_side = state.side orelse continue;
        const box = sides[drawn_side];
        const opacity = state.opacity;

        drawMarker(canvas, at, radius, city.kind, settings.capital_mark, dpi_scale, opacity);
        const halo: style.Color = .{ paper[0], paper[1], paper[2], @as(f32, @floatCast(settings.halo)) * opacity };
        if (halo[3] > 0.01) {
            const reach = 1.0 * dpi_scale;
            const offsets = [4][2]f32{ .{ -1, -1 }, .{ 1, -1 }, .{ -1, 1 }, .{ 1, 1 } };
            for (offsets) |offset| canvas.text(box.x + offset[0] * reach, box.y + offset[1] * reach, city.name, halo);
        }
        canvas.text(box.x, box.y, city.name, faded(text_color, opacity));
    }
}

const text_color: style.Color = .{ 0.07, 0.07, 0.09, 1 };
const paper: style.Color = .{ 1, 0.98, 0.93, 1 };

fn faded(color: style.Color, opacity: f32) style.Color {
    return .{ color[0], color[1], color[2], color[3] * opacity };
}

/// In logical pixels.
fn markerRadius(city: City, by_population: bool) f32 {
    const base: f32 = switch (city.kind) {
        .capital => 4.5,
        .region_capital => 3.5,
        .other => 2.8,
    };
    if (!by_population) return base;
    const class: f32 = if (city.population >= 5_000_000) 1.5 else if (city.population >= 1_000_000) 1.25 else if (city.population >= 100_000) 1.0 else 0.8;
    return base * class;
}

/// A city's marker, `radius` in framebuffer pixels.
pub fn drawMarker(canvas: *Canvas, at: [2]f32, radius: f32, kind: Kind, capital_mark: Settings.Mark, dpi_scale: f32, opacity: f32) void {
    const light = faded(paper, opacity);
    const dark = faded(text_color, opacity);
    const edge = 1.3 * dpi_scale;
    switch (kind) {
        .capital => switch (capital_mark) {
            .square => {
                canvas.rect(.{ .x = at[0] - radius - edge, .y = at[1] - radius - edge, .w = 2 * (radius + edge), .h = 2 * (radius + edge) }, light);
                canvas.rect(.{ .x = at[0] - radius, .y = at[1] - radius, .w = 2 * radius, .h = 2 * radius }, dark);
                canvas.rect(.{ .x = at[0] - radius * 0.4, .y = at[1] - radius * 0.4, .w = 0.8 * radius, .h = 0.8 * radius }, light);
            },
            .star => {
                star(canvas, at, 1.55 * radius + 1.6 * edge, light);
                star(canvas, at, 1.55 * radius, dark);
            },
            .ring => {
                canvas.disc(at, radius + edge, light);
                canvas.disc(at, radius, dark);
                canvas.disc(at, radius * 0.68, light);
                canvas.disc(at, radius * 0.36, dark);
            },
        },
        .region_capital => {
            canvas.disc(at, radius + edge, light);
            canvas.disc(at, radius, dark);
            canvas.disc(at, radius * 0.45, light);
        },
        .other => {
            canvas.disc(at, radius + edge, light);
            canvas.disc(at, radius, dark);
        },
    }
}

/// A five-pointed star, one point up.
fn star(canvas: *Canvas, at: [2]f32, radius: f32, color: style.Color) void {
    var corners: [10][2]f32 = undefined;
    for (&corners, 0..) |*corner, i| {
        const angle = std.math.tau * @as(f32, @floatFromInt(i)) / 10 - std.math.pi / 2.0;
        const reach = if (i % 2 == 0) radius else radius * 0.42;
        corner.* = .{ at[0] + @cos(angle) * reach, at[1] + @sin(angle) * reach };
    }
    for (corners, 0..) |corner, i| canvas.triangle(at, corner, corners[(i + 1) % corners.len], color);
}

fn overlaps(taken: []const Rect, r: Rect) bool {
    for (taken) |other| {
        const both = r.intersect(other);
        if (both.w > 0 and both.h > 0) return true;
    }
    return false;
}

test "load reads a place" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const layer = try Layer.load(arena.allocator(), "0.0000\t90.0000\t3.0\t0\tXXX\t0\tPole\n30.5\t50.45\t2.1\t1\tUKR\t2700000\tKyiv\n");
    try std.testing.expectEqual(2, layer.cities.len);
    try std.testing.expectApproxEqAbs(1.0, layer.cities[0].position[1], 1e-9);
    try std.testing.expectEqualStrings("Kyiv", layer.cities[1].name);
    try std.testing.expectEqual(Kind.region_capital, layer.cities[1].kind);
    try std.testing.expectEqual(2_700_000, layer.cities[1].population);
}
