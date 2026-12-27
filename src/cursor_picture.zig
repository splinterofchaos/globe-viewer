//! The cursors the app draws in place of the system's while the mouse is on
//! the globe: a country's flag on a pole, a paper boat on water, and a crab
//! on the sea floor.
//!
//! Each is rasterised here on the CPU, at the size it has on screen, into
//! a `cursor_shape.Shape` with colours: the renderer draws those at the
//! pointer, and casts the cursor's shadow from their alpha channel as it
//! does from the system cursor's silhouette. The flag is a PNG from
//! assets/flags (tools/fetch_flags.py); the pole, the boat and the crab
//! are vector shapes defined below, filled by supersampling.

const std = @import("std");
const cursor_shape = @import("cursor_shape.zig");
const Allocator = std.mem.Allocator;

const Point = [2]f32;
/// Straight (not premultiplied) red, green, blue and alpha, each 0..1.
const Color = [4]f32;

/// Samples per pixel, each way, when a shape is filled.
const supersampling = 4;

// ---------------------------------------------------------------------------
// The pictures. Their coordinates are logical pixels at size 1, x to the
// right and y down, from the top-left corner of the picture.

/// A country's flag flying from a pole whose foot is the hot spot.
/// `flag_rgba` is the flag at any size, with straight alpha (Nepal's is
/// not a rectangle); `scale` is framebuffer pixels per logical pixel,
/// across and down. (The two differ for the occluder of an exaggerated
/// shadow, which is the cursor made taller.)
pub fn flag(gpa: Allocator, flag_rgba: []const u8, flag_size: [2]u32, scale: [2]f32) !cursor_shape.Shape {
    const pole_height: f32 = 36;
    const pole_width: f32 = 2.2;
    const pole_x: f32 = 3.1; // its centre line
    const finial_radius: f32 = 2.3;

    // Flags are as tall as each other unless that would make one very
    // long (Qatar's is 11:28) or, for one taller than wide, very small.
    const aspect = @as(f32, @floatFromInt(flag_size[0])) / @as(f32, @floatFromInt(flag_size[1]));
    var fly: f32 = 18 * aspect; // the flag's length
    var hoist: f32 = 18; // and its height
    if (fly > 30) {
        fly = 30;
        hoist = fly / aspect;
    } else if (aspect < 1) {
        hoist = 22;
        fly = hoist * aspect;
    }

    const flag_left = pole_x + pole_width / 2;
    const flag_top = 2 * finial_radius + 0.5;
    var painter = try Painter.init(gpa, .{ flag_left + fly + 1.5, 2 * finial_radius + pole_height }, scale);
    defer painter.deinit(gpa);

    const pole_color: Color = .{ 0.24, 0.24, 0.27, 1 };
    painter.fill(pole_color, Stroke{ .from = .{ pole_x, 2 * finial_radius }, .to = .{ pole_x, 2 * finial_radius + pole_height - pole_width / 2 }, .width = pole_width });
    painter.fill(pole_color, Disc{ .centre = .{ pole_x, finial_radius + 0.2 }, .radii = .{ finial_radius, finial_radius } });
    painter.fill(.{ 0.93, 0.76, 0.30, 1 }, Disc{ .centre = .{ pole_x, finial_radius + 0.2 }, .radii = .{ finial_radius - 0.7, finial_radius - 0.7 } });

    // The flag fills whole pixels, so that its edges stay sharp.
    const left: u32 = @intFromFloat(@round(flag_left * scale[0]));
    const top: u32 = @intFromFloat(@round(flag_top * scale[1]));
    const width: u32 = @max(1, @as(u32, @intFromFloat(@round(fly * scale[0]))));
    const height: u32 = @max(1, @as(u32, @intFromFloat(@round(hoist * scale[1]))));
    painter.blit(flag_rgba, flag_size, .{ left, top }, .{ width, height });
    // A thin dark edge keeps a white flag from being lost on a pale map.
    // Only a rectangular flag gets one.
    const corners = [_]usize{ 0, flag_size[0] - 1, (flag_size[1] - 1) * flag_size[0], flag_size[1] * flag_size[0] - 1 };
    var rectangular = true;
    for (corners) |corner| rectangular = rectangular and flag_rgba[corner * 4 + 3] > 200;
    if (rectangular) painter.frame(.{ left, top }, .{ width, height }, .{ 0, 0, 0, 0.3 });

    return painter.finish(gpa, .{ pole_x, 2 * finial_radius + pole_height });
}

/// A boat folded from paper, afloat: the hot spot is the middle of its keel.
pub fn paperBoat(gpa: Allocator, scale: [2]f32) !cursor_shape.Shape {
    var painter = try Painter.init(gpa, .{ 36, 24.5 }, scale);
    defer painter.deinit(gpa);

    const paper: Color = .{ 0.99, 0.99, 0.97, 1 };
    const shaded: Color = .{ 0.84, 0.87, 0.92, 1 };
    const edge: Color = .{ 0.27, 0.32, 0.43, 1 };
    const crease: Color = .{ 0.62, 0.67, 0.75, 1 };

    // The peak in the middle, behind the hull; its right half is the side
    // of the fold turned away from the light.
    const peak = [_]Point{ .{ 18, 1.5 }, .{ 9.5, 14 }, .{ 26.5, 14 } };
    painter.fill(paper, Polygon{ .points = &peak });
    painter.fill(shaded, Polygon{ .points = &.{ .{ 18, 1.5 }, .{ 18, 14 }, .{ 26.5, 14 } } });
    painter.outline(edge, &peak, 1);

    // The hull: two pointed ends, a dip between them where the sides fold
    // down, and a flat keel.
    const hull = [_]Point{ .{ 1.5, 10 }, .{ 18, 14.5 }, .{ 34.5, 10 }, .{ 26, 23 }, .{ 10, 23 } };
    painter.fill(paper, Polygon{ .points = &hull });
    painter.fill(shaded, Polygon{ .points = &.{ .{ 18, 14.5 }, .{ 34.5, 10 }, .{ 26, 23 }, .{ 18, 23 } } });
    painter.fill(crease, Stroke{ .from = .{ 18, 14.5 }, .to = .{ 18, 23 }, .width = 0.6 });
    painter.outline(edge, &hull, 1);

    return painter.finish(gpa, .{ 18, 23.5 });
}

/// A crab on the sea floor, claws up: the hot spot is under its body.
pub fn crab(gpa: Allocator, scale: [2]f32) !cursor_shape.Shape {
    const width: f32 = 34;
    var painter = try Painter.init(gpa, .{ width, 26 }, scale);
    defer painter.deinit(gpa);

    const shell: Color = .{ 0.91, 0.32, 0.22, 1 };
    const dark: Color = .{ 0.60, 0.14, 0.11, 1 };
    const shine: Color = .{ 0.97, 0.52, 0.40, 1 };

    // Each side is the other mirrored about the middle.
    for ([_]f32{ 1, -1 }) |side| {
        const m = struct {
            fn point(mirror: f32, x: f32, y: f32) Point {
                return .{ if (mirror > 0) x else width - x, y };
            }
        }.point;
        // Three legs of two joints.
        const legs = [_][3]Point{
            .{ m(side, 10.5, 15), m(side, 5, 16.5), m(side, 3, 20.5) },
            .{ m(side, 10.5, 17.5), m(side, 6, 19.5), m(side, 4.5, 23.5) },
            .{ m(side, 11.5, 19.5), m(side, 8.5, 21.5), m(side, 8, 24.7) },
        };
        for (legs) |leg| {
            painter.fill(dark, Stroke{ .from = leg[0], .to = leg[1], .width = 1.7 });
            painter.fill(dark, Stroke{ .from = leg[1], .to = leg[2], .width = 1.5 });
        }
        // The arm and its claw, open toward the middle.
        painter.fill(dark, Stroke{ .from = m(side, 10.5, 13.5), .to = m(side, 6.5, 9.5), .width = 3.4 });
        painter.fill(shell, Stroke{ .from = m(side, 10.5, 13.5), .to = m(side, 6.5, 9.5), .width = 2 });
        const opening: Point = .{ side * 0.5, -0.866 };
        painter.fill(dark, Claw{ .centre = m(side, 5.7, 6.3), .radius = 4.3, .opening = opening, .gape = 0.38 });
        painter.fill(shell, Claw{ .centre = m(side, 5.7, 6.3), .radius = 3.5, .opening = opening, .gape = 0.5 });
        // An eye on its stalk.
        painter.fill(dark, Stroke{ .from = m(side, 14, 11.5), .to = m(side, 13.4, 7), .width = 1.5 });
        painter.fill(dark, Disc{ .centre = m(side, 13.4, 6.2), .radii = .{ 2.8, 2.8 } });
        painter.fill(.{ 1, 1, 1, 1 }, Disc{ .centre = m(side, 13.4, 6.2), .radii = .{ 2.1, 2.1 } });
        painter.fill(.{ 0.08, 0.08, 0.1, 1 }, Disc{ .centre = m(side, 13.9, 6.4), .radii = .{ 1.1, 1.1 } });
    }
    painter.fill(dark, Disc{ .centre = .{ 17, 16.3 }, .radii = .{ 9.4, 7 } });
    painter.fill(shell, Disc{ .centre = .{ 17, 16.3 }, .radii = .{ 8.5, 6.1 } });
    painter.fill(shine, Disc{ .centre = .{ 14.2, 13.6 }, .radii = .{ 3.2, 1.5 } });

    return painter.finish(gpa, .{ 17, 23 });
}

// ---------------------------------------------------------------------------
// Shapes: each says which points it covers, and a box that holds it.

const Box = struct { min: Point, max: Point };

/// A simple polygon, filled by the even-odd rule.
const Polygon = struct {
    points: []const Point,

    fn covers(polygon: Polygon, at: Point) bool {
        var inside = false;
        var a = polygon.points[polygon.points.len - 1];
        for (polygon.points) |b| {
            if ((a[1] > at[1]) != (b[1] > at[1])) {
                if (at[0] < a[0] + (at[1] - a[1]) / (b[1] - a[1]) * (b[0] - a[0])) inside = !inside;
            }
            a = b;
        }
        return inside;
    }

    fn box(polygon: Polygon) Box {
        var bounds: Box = .{ .min = polygon.points[0], .max = polygon.points[0] };
        for (polygon.points) |point| {
            bounds.min = @min(@as(@Vector(2, f32), bounds.min), @as(@Vector(2, f32), point));
            bounds.max = @max(@as(@Vector(2, f32), bounds.max), @as(@Vector(2, f32), point));
        }
        return bounds;
    }
};

/// An ellipse with its axes along x and y.
const Disc = struct {
    centre: Point,
    radii: Point,

    fn covers(disc: Disc, at: Point) bool {
        const x = (at[0] - disc.centre[0]) / disc.radii[0];
        const y = (at[1] - disc.centre[1]) / disc.radii[1];
        return x * x + y * y <= 1;
    }

    fn box(disc: Disc) Box {
        return .{
            .min = .{ disc.centre[0] - disc.radii[0], disc.centre[1] - disc.radii[1] },
            .max = .{ disc.centre[0] + disc.radii[0], disc.centre[1] + disc.radii[1] },
        };
    }
};

/// A line segment with thickness and round ends.
const Stroke = struct {
    from: Point,
    to: Point,
    width: f32,

    fn covers(stroke: Stroke, at: Point) bool {
        const along: Point = .{ stroke.to[0] - stroke.from[0], stroke.to[1] - stroke.from[1] };
        const offset: Point = .{ at[0] - stroke.from[0], at[1] - stroke.from[1] };
        const length_squared = along[0] * along[0] + along[1] * along[1];
        const t = if (length_squared == 0) 0 else std.math.clamp((offset[0] * along[0] + offset[1] * along[1]) / length_squared, 0, 1);
        const x = offset[0] - t * along[0];
        const y = offset[1] - t * along[1];
        return x * x + y * y <= stroke.width * stroke.width / 4;
    }

    fn box(stroke: Stroke) Box {
        const half = stroke.width / 2;
        return .{
            .min = .{ @min(stroke.from[0], stroke.to[0]) - half, @min(stroke.from[1], stroke.to[1]) - half },
            .max = .{ @max(stroke.from[0], stroke.to[0]) + half, @max(stroke.from[1], stroke.to[1]) + half },
        };
    }
};

/// A circle with a wedge cut out of it: a crab's claw. The wedge opens
/// toward `opening` (a unit vector) from a point short of the centre, and
/// `gape` is the sine of half its angle.
const Claw = struct {
    centre: Point,
    radius: f32,
    opening: Point,
    gape: f32,

    fn covers(claw: Claw, at: Point) bool {
        const x = at[0] - claw.centre[0];
        const y = at[1] - claw.centre[1];
        if (x * x + y * y > claw.radius * claw.radius) return false;
        // Measured from the wedge's corner, a little behind the centre.
        const from_corner: Point = .{ x + claw.opening[0] * claw.radius * 0.25, y + claw.opening[1] * claw.radius * 0.25 };
        const forward = from_corner[0] * claw.opening[0] + from_corner[1] * claw.opening[1];
        const sideways = @abs(from_corner[0] * claw.opening[1] - from_corner[1] * claw.opening[0]);
        const in_wedge = forward > 0 and sideways < claw.gape * @sqrt(from_corner[0] * from_corner[0] + from_corner[1] * from_corner[1]);
        return !in_wedge;
    }

    fn box(claw: Claw) Box {
        return (Disc{ .centre = claw.centre, .radii = .{ claw.radius, claw.radius } }).box();
    }
};

// ---------------------------------------------------------------------------

/// A bitmap being drawn. Its pixels are premultiplied while it is worked on.
const Painter = struct {
    pixels: [][4]f32,
    size: [2]u32,
    /// Framebuffer pixels per logical pixel, across and down.
    scale: [2]f32,

    fn init(gpa: Allocator, logical_size: Point, scale: [2]f32) !Painter {
        const size = [2]u32{ @intFromFloat(@ceil(logical_size[0] * scale[0])), @intFromFloat(@ceil(logical_size[1] * scale[1])) };
        const pixels = try gpa.alloc([4]f32, @as(usize, size[0]) * size[1]);
        @memset(pixels, .{ 0, 0, 0, 0 });
        return .{ .pixels = pixels, .size = size, .scale = scale };
    }

    fn deinit(painter: Painter, gpa: Allocator) void {
        gpa.free(painter.pixels);
    }

    /// Lays `color` over one pixel, as much of it as `coverage` says.
    fn over(painter: *Painter, x: usize, y: usize, color: Color, coverage: f32) void {
        const alpha = color[3] * coverage;
        const pixel = &painter.pixels[y * painter.size[0] + x];
        for (0..3) |channel| pixel[channel] = color[channel] * alpha + pixel[channel] * (1 - alpha);
        pixel[3] = alpha + pixel[3] * (1 - alpha);
    }

    /// Fills a shape, anti-aliased by supersampling.
    fn fill(painter: *Painter, color: Color, shape: anytype) void {
        const bounds: Box = shape.box();
        const first = [2]usize{
            @intFromFloat(@max(@floor(bounds.min[0] * painter.scale[0]), 0)),
            @intFromFloat(@max(@floor(bounds.min[1] * painter.scale[1]), 0)),
        };
        const end = [2]usize{
            @min(painter.size[0], @as(usize, @intFromFloat(@max(@ceil(bounds.max[0] * painter.scale[0]), 0)))),
            @min(painter.size[1], @as(usize, @intFromFloat(@max(@ceil(bounds.max[1] * painter.scale[1]), 0)))),
        };
        for (first[1]..end[1]) |y| {
            for (first[0]..end[0]) |x| {
                var covered: f32 = 0;
                for (0..supersampling) |j| {
                    for (0..supersampling) |i| {
                        const at: Point = .{
                            (@as(f32, @floatFromInt(x)) + (@as(f32, @floatFromInt(i)) + 0.5) / supersampling) / painter.scale[0],
                            (@as(f32, @floatFromInt(y)) + (@as(f32, @floatFromInt(j)) + 0.5) / supersampling) / painter.scale[1],
                        };
                        if (shape.covers(at)) covered += 1;
                    }
                }
                if (covered > 0) painter.over(x, y, color, covered / (supersampling * supersampling));
            }
        }
    }

    /// Strokes a closed polygon's edges. `color` must be opaque: the
    /// strokes overlap at the corners.
    fn outline(painter: *Painter, color: Color, points: []const Point, width: f32) void {
        var a = points[points.len - 1];
        for (points) |b| {
            painter.fill(color, Stroke{ .from = a, .to = b, .width = width });
            a = b;
        }
    }

    /// Draws an image scaled to `size` pixels with its corner at `corner`,
    /// each pixel the average of the source pixels under it (weighted by
    /// their alpha, so that a transparent pixel lends no colour).
    fn blit(painter: *Painter, rgba: []const u8, source_size: [2]u32, corner: [2]u32, size: [2]u32) void {
        for (0..size[1]) |y| {
            if (corner[1] + y >= painter.size[1]) break;
            const y0 = y * source_size[1] / size[1];
            const y1 = @max(y0 + 1, (y + 1) * source_size[1] / size[1]);
            for (0..size[0]) |x| {
                if (corner[0] + x >= painter.size[0]) break;
                const x0 = x * source_size[0] / size[0];
                const x1 = @max(x0 + 1, (x + 1) * source_size[0] / size[0]);
                var sum: [4]f32 = .{ 0, 0, 0, 0 };
                for (y0..y1) |source_y| {
                    for (x0..x1) |source_x| {
                        const pixel = rgba[(source_y * source_size[0] + source_x) * 4 ..][0..4];
                        const alpha = @as(f32, @floatFromInt(pixel[3])) / 255;
                        for (0..3) |channel| sum[channel] += @as(f32, @floatFromInt(pixel[channel])) / 255 * alpha;
                        sum[3] += alpha;
                    }
                }
                if (sum[3] == 0) continue;
                const count: f32 = @floatFromInt((y1 - y0) * (x1 - x0));
                painter.over(corner[0] + x, corner[1] + y, .{ sum[0] / sum[3], sum[1] / sum[3], sum[2] / sum[3], 1 }, sum[3] / count);
            }
        }
    }

    /// Lays `color` over the outermost pixels of a rectangle.
    fn frame(painter: *Painter, corner: [2]u32, size: [2]u32, color: Color) void {
        for (0..size[1]) |y| {
            if (corner[1] + y >= painter.size[1]) break;
            for (0..size[0]) |x| {
                if (corner[0] + x >= painter.size[0]) break;
                const on_edge = x == 0 or y == 0 or x == size[0] - 1 or y == size[1] - 1;
                if (on_edge) painter.over(corner[0] + x, corner[1] + y, color, 1);
            }
        }
    }

    /// The finished cursor. `hot_spot` is in logical pixels.
    fn finish(painter: Painter, gpa: Allocator, hot_spot: Point) !cursor_shape.Shape {
        const rgba = try gpa.alloc(u8, painter.pixels.len * 4);
        defer gpa.free(rgba);
        for (painter.pixels, 0..) |pixel, index| {
            for (0..3) |channel| {
                const straight = if (pixel[3] > 0) pixel[channel] / pixel[3] else 0;
                rgba[index * 4 + channel] = @intFromFloat(@round(std.math.clamp(straight, 0, 1) * 255));
            }
            rgba[index * 4 + 3] = @intFromFloat(@round(std.math.clamp(pixel[3], 0, 1) * 255));
        }
        // The hot spot is a pixel of the bitmap, the lowest row included.
        const spot: Point = .{
            @min(@floor(hot_spot[0] * painter.scale[0]), @as(f32, @floatFromInt(painter.size[0] - 1))),
            @min(@floor(hot_spot[1] * painter.scale[1]), @as(f32, @floatFromInt(painter.size[1] - 1))),
        };
        return cursor_shape.fromPicture(gpa, rgba, painter.size, spot);
    }
};

// ---------------------------------------------------------------------------
// Tests

const testing = std.testing;

/// The pixel of a shape's picture at an offset from its hot spot.
fn pixelFrom(shape: cursor_shape.Shape, dx: i32, dy: i32) [4]u8 {
    const x: usize = @intCast(@as(i32, @intFromFloat(shape.hot_spot[0])) + dx);
    const y: usize = @intCast(@as(i32, @intFromFloat(shape.hot_spot[1])) + dy);
    return shape.picture.?[(y * shape.side + x) * 4 ..][0..4].*;
}

test "a flag flies to the right of a pole that stands on the hot spot" {
    // Red at the hoist, blue at the fly.
    const two_colours = [_]u8{ 255, 0, 0, 255, 0, 0, 255, 255 };
    const shape = try flag(testing.allocator, &two_colours, .{ 2, 1 }, .{ 1, 1 });
    defer shape.deinit(testing.allocator);

    // The pole: opaque and dark just above the hot spot, and nothing beside it.
    const pole = pixelFrom(shape, 0, -3);
    try testing.expectEqual(@as(u8, 255), pole[3]);
    try testing.expect(pole[0] < 100);
    try testing.expectEqual(@as(u8, 0), pixelFrom(shape, 10, -3)[3]);
    // The flag, near the top of the pole.
    try testing.expectEqual([4]u8{ 255, 0, 0, 255 }, pixelFrom(shape, 8, -28));
    try testing.expectEqual([4]u8{ 0, 0, 255, 255 }, pixelFrom(shape, 25, -28));
    // It stands upright.
    try testing.expectEqual([2]f32{ 0, -1 }, shape.body);

    // Twice as tall and no wider: the pole is the same width, the flag
    // twice as far up it.
    const tall = try flag(testing.allocator, &two_colours, .{ 2, 1 }, .{ 1, 2 });
    defer tall.deinit(testing.allocator);
    try testing.expectEqual(@as(u8, 0), pixelFrom(tall, 10, -6)[3]);
    try testing.expectEqual([4]u8{ 255, 0, 0, 255 }, pixelFrom(tall, 8, -56));
}

test "the boat and the crab stand on their hot spots, and scale with the display" {
    inline for (.{ paperBoat, crab }) |draw| {
        const small = try draw(testing.allocator, .{ 1, 1 });
        defer small.deinit(testing.allocator);
        const large = try draw(testing.allocator, .{ 2, 2 });
        defer large.deinit(testing.allocator);

        // Covered above the hot spot, clear below it.
        try testing.expectEqual(@as(u8, 255), pixelFrom(small, 0, -5)[3]);
        try testing.expectEqual(@as(u8, 0), pixelFrom(small, 0, 3)[3]);
        try testing.expectEqual(small.side * 2, large.side);
        try testing.expectEqual(@as(u8, 255), pixelFrom(large, 0, -10)[3]);
    }
}
