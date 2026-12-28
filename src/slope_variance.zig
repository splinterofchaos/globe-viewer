//! A pyramid of "how rough the ground is hereabouts", made from the height
//! map: for each pixel of a level of the heights, the variance of the
//! ground's slope inside that pixel about the slope the level itself has
//! there.
//!
//! A level of the heights is the average of the level under it, so its
//! slopes are the average slopes: the ridges and valleys smaller than its
//! pixels are gone from it. Lit by its slope alone, ground seen from far
//! off is as smooth as a billiard ball, and mirrors the lamp as one. What
//! went is kept here as a statistic. The shaders take the missing slopes
//! for normally distributed about the mean one, with this variance, which
//! widens and dims the varnish's highlight over rough ground and softens
//! the edge between its lit and unlit slopes (`terrain_light` in
//! shaders.glsl).
//!
//! The slopes are the true ground's, as rise over run; the shaders scale
//! them by the relief's exaggeration. A pixel holds the root of the
//! variance (the standard deviation of the slope), as a share of `span`.
//!
//! The variance of a level is the mean of the squared slopes of the map's
//! finest level over each pixel, less the squared slope of the level
//! itself. The first is a second moment and averages linearly, which is
//! what LEAN mapping keeps in its mipmaps; here the difference is taken
//! once, as the pyramid is made, and kept instead, so that a shader reads
//! one value.
//!
//! References: Olano, M., and Baker, D. (2010). LEAN mapping. Symposium on
//! Interactive 3D Graphics and Games.
//! https://doi.org/10.1145/1730804.1730834 (the moments of the slope kept
//! in a mipmap, and their use as the width of the highlight's lobe).
//! Toksvig, M. (2005). Mipmapping normal maps. Journal of Graphics Tools
//! 10(3), 65-71. https://doi.org/10.1080/2151237X.2005.10129203 (a
//! Blinn-Phong exponent lowered by the variance of the normal).

const std = @import("std");
const mipmap = @import("mipmap.zig");
const Allocator = std.mem.Allocator;
const Chain = mipmap.Chain(u16);

/// The standard deviation of the slope that the largest value stands for.
pub const span = 2.0;

/// The pyramid for `heights`, the whole chain of a map of the globe
/// (equirectangular, wrapping round from its right edge to its left), from
/// its level `first_level` on. `radius` is the globe's, in the heights'
/// own unit.
pub fn build(gpa: Allocator, heights: Chain, first_level: u32, radius: f64) !Chain {
    std.debug.assert(first_level < heights.num_levels and heights.channels == 1);
    const base = heights.level(0);
    const first_size = heights.level(first_level).size;
    const num_levels = heights.num_levels - first_level;

    var total: usize = 0;
    for (first_level..heights.num_levels) |index| total += heights.level(@intCast(index)).pixels.len;
    // The mean of the finest level's squared slopes over each pixel, level
    // by level: sums at first, for the first level.
    const moments = try gpa.alloc(f32, total);
    defer gpa.free(moments);
    @memset(moments, 0);

    const first_width: usize = first_size[0];
    const counts = try gpa.alloc(u32, first_width * first_size[1]);
    defer gpa.free(counts);
    @memset(counts, 0);
    const row_slopes = try gpa.alloc(f32, base.size[0]);
    defer gpa.free(row_slopes);
    for (0..base.size[1]) |y| {
        squaredSlopes(row_slopes, base.pixels, base.size, y, radius);
        const row = @min(y >> @intCast(first_level), first_size[1] - 1);
        for (row_slopes, 0..) |squared, x| {
            const bin = row * first_width + @min(x >> @intCast(first_level), first_width - 1);
            moments[bin] += squared;
            counts[bin] += 1;
        }
    }
    for (moments[0..counts.len], counts) |*moment, count| moment.* /= @floatFromInt(count);

    // Each further level is the average of the one before.
    var from: []const f32 = moments[0..counts.len];
    var from_size = first_size;
    var start = counts.len;
    for (1..num_levels) |_| {
        const to_size = mipmap.halved(from_size);
        const to = moments[start..][0 .. @as(usize, to_size[0]) * to_size[1]];
        for (0..to_size[1]) |y| {
            const rows = [2]usize{ @min(y * 2, from_size[1] - 1), @min(y * 2 + 1, from_size[1] - 1) };
            for (0..to_size[0]) |x| {
                const columns = [2]usize{ @min(x * 2, from_size[0] - 1), @min(x * 2 + 1, from_size[0] - 1) };
                var sum: f32 = 0;
                for (rows) |r| {
                    for (columns) |c| sum += from[r * from_size[0] + c];
                }
                to[y * to_size[0] + x] = sum / 4;
            }
        }
        from = to;
        from_size = to_size;
        start += to.len;
    }

    // Less the squared slope of each level itself.
    const pixels = try gpa.alloc(u16, total);
    errdefer gpa.free(pixels);
    start = 0;
    for (first_level..heights.num_levels) |index| {
        const level = heights.level(@intCast(index));
        for (0..level.size[1]) |y| {
            const out = pixels[start + y * level.size[0] ..][0..level.size[0]];
            squaredSlopes(row_slopes[0..level.size[0]], level.pixels, level.size, y, radius);
            for (out, row_slopes[0..level.size[0]], moments[start + y * level.size[0] ..][0..level.size[0]]) |*pixel, mean_squared, moment| {
                const deviation = @sqrt(@max(moment - mean_squared, 0));
                pixel.* = @intFromFloat(@min(deviation / span, 1) * 65535);
            }
        }
        start += level.pixels.len;
    }
    return .{ .pixels = pixels, .size = first_size, .num_levels = num_levels, .channels = 1 };
}

/// The squared slope of the ground at each pixel of row `y` of a level of
/// `size`: by central differences, a pixel either way to north and south,
/// and to east and west as many pixels as are as far apart on the ground
/// (toward the poles the map's pixels are squeezed together from east to
/// west).
fn squaredSlopes(out: []f32, pixels: []const u16, size: [2]u32, y: usize, radius: f64) void {
    const width: usize = size[0];
    const height: usize = size[1];
    const pixel = std.math.pi * radius / @as(f64, @floatFromInt(height));
    const latitude = (0.5 - (@as(f64, @floatFromInt(y)) + 0.5) / @as(f64, @floatFromInt(height))) * std.math.pi;
    const parallel = @max(@cos(latitude), 1e-6);
    const east: usize = @intFromFloat(std.math.clamp(@round(1 / parallel), 1, @as(f64, @floatFromInt(@max(width / 4, 1)))));
    const north = pixels[(y -| 1) * width ..][0..width];
    const south = pixels[@min(y + 1, height - 1) * width ..][0..width];
    const row = pixels[y * width ..][0..width];
    // A map of one row or one column has no slope that way.
    const run_north: f32 = @floatCast(2 * pixel);
    const run_east: f32 = @floatCast(2 * @as(f64, @floatFromInt(east)) * pixel * parallel);
    for (out, 0..) |*squared, x| {
        const rise_east = @as(f32, @floatFromInt(row[(x + east) % width])) - @as(f32, @floatFromInt(row[(x + width - east % width) % width]));
        const rise_north = @as(f32, @floatFromInt(north[x])) - @as(f32, @floatFromInt(south[x]));
        const slope = [2]f32{ rise_east / run_east, rise_north / run_north };
        squared.* = slope[0] * slope[0] + slope[1] * slope[1];
    }
}

const testing = std.testing;

fn deviationAt(chain: Chain, level: u32, x: usize, y: usize) f64 {
    const pixels = chain.level(level);
    return @as(f64, @floatFromInt(pixels.pixels[y * pixels.size[0] + x])) / 65535 * span;
}

test "a plane has no roughness, and a ripple smaller than a pixel is all roughness" {
    const gpa = testing.allocator;
    const size = [2]u32{ 64, 32 };
    // Near the equator a pixel is this long, on a globe of this radius.
    const radius = 32.0 / std.math.pi * 100.0;

    // A slope to the north alone: every level has it whole.
    var plane: [64 * 32]u16 = undefined;
    for (&plane, 0..) |*pixel, i| pixel.* = @intCast(1000 + 40 * (31 - i / 64));
    const sloping = try mipmap.build(u16, 1, gpa, &plane, size, .average);
    defer sloping.deinit(gpa);
    const smooth = try build(gpa, sloping, 2, radius);
    defer smooth.deinit(gpa);
    try testing.expectEqual(@as(u32, 5), smooth.num_levels); // 16x8, 8x4, 4x2, 2x1, 1x1
    try testing.expectEqual([2]u32{ 16, 8 }, smooth.size);
    try testing.expect(deviationAt(smooth, 0, 5, 4) < 0.01);
    try testing.expect(deviationAt(smooth, 1, 3, 2) < 0.01);

    // Columns that rise and fall by 100 with a period of four pixels: gone
    // from the level four times smaller, whose pixels are level.
    var ripple: [64 * 32]u16 = undefined;
    for (&ripple, 0..) |*pixel, i| pixel.* = if ((i % 64) % 4 < 2) 1000 else 1100;
    const rippled = try mipmap.build(u16, 1, gpa, &ripple, size, .average);
    defer rippled.deinit(gpa);
    const rough = try build(gpa, rippled, 2, radius);
    defer rough.deinit(gpa);
    // The slope east is 100 over two pixels of 100 wherever the two
    // pixels beside one differ, which is everywhere: a rise or a fall of
    // a half on the equator, and a little more on the rows beside it,
    // which are shorter.
    try testing.expectApproxEqAbs(@as(f64, 0.51), deviationAt(rough, 0, 5, 4), 0.02);
    try testing.expectApproxEqAbs(@as(f64, 0.54), deviationAt(rough, 1, 3, 2), 0.03);
    // Away from the equator the same columns are closer together on the
    // ground, and steeper.
    try testing.expect(deviationAt(rough, 0, 5, 2) > 0.55);
}
