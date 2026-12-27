//! BC1 texture compression (also called DXT1, from S3TC): four pixels by
//! four in eight bytes, an eighth of their size as RGBA, which GPUs read
//! as they are. A block is two 16-bit colours (5 bits of red, 6 of green,
//! 5 of blue) and, for each of its pixels, two bits that pick one of four
//! colours: the two, or one of the two between them a third of the way
//! along. The satellite picture is kept this way (satellite_file.zig).
//!
//! The encoder is a range fit, as libsquish calls it: the block's colours are projected onto
//! their principal axis (found by power iteration on their covariance),
//! and the two ends of that line become the block's two colours.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Rgb = [3]u8;

/// A block from its sixteen pixels, row by row.
pub fn encodeBlock(pixels: [16]Rgb) [8]u8 {
    var mean = [3]f32{ 0, 0, 0 };
    for (pixels) |pixel| {
        for (&mean, pixel) |*m, value| m.* += @floatFromInt(value);
    }
    for (&mean) |*m| m.* /= 16;

    // The covariance of the three channels, and the direction it is
    // longest in, starting from the bounding box's diagonal.
    var covariance = [_][3]f32{.{ 0, 0, 0 }} ** 3;
    var low = pixels[0];
    var high = pixels[0];
    for (pixels) |pixel| {
        var d: [3]f32 = undefined;
        for (&d, pixel, mean, &low, &high) |*di, value, m, *l, *h| {
            di.* = @as(f32, @floatFromInt(value)) - m;
            l.* = @min(l.*, value);
            h.* = @max(h.*, value);
        }
        for (0..3) |i| {
            for (0..3) |j| covariance[i][j] += d[i] * d[j];
        }
    }
    var axis: [3]f32 = undefined;
    for (&axis, low, high) |*a, l, h| a.* = @floatFromInt(@as(i32, h) - l);
    for (0..4) |_| {
        var next: [3]f32 = undefined;
        for (&next, covariance) |*n, row| n.* = row[0] * axis[0] + row[1] * axis[1] + row[2] * axis[2];
        const length = @sqrt(next[0] * next[0] + next[1] * next[1] + next[2] * next[2]);
        if (length < 1e-6) break;
        for (&axis, next) |*a, n| a.* = n / length;
    }

    // The pixels furthest along that direction, either way.
    var least: f32 = std.math.floatMax(f32);
    var most: f32 = -std.math.floatMax(f32);
    var ends = [2]Rgb{ pixels[0], pixels[0] };
    for (pixels) |pixel| {
        var along: f32 = 0;
        for (pixel, axis) |value, a| along += @as(f32, @floatFromInt(value)) * a;
        if (along < least) {
            least = along;
            ends[1] = pixel;
        }
        if (along > most) {
            most = along;
            ends[0] = pixel;
        }
    }

    // Four colours are had only with the first the greater, as a number.
    var first = pack565(ends[0]);
    var second = pack565(ends[1]);
    if (first < second) std.mem.swap(u16, &first, &second);
    var block: [8]u8 = undefined;
    std.mem.writeInt(u16, block[0..2], first, .little);
    std.mem.writeInt(u16, block[2..4], second, .little);
    var picks: u32 = 0;
    if (first != second) {
        const colors = palette(first, second);
        for (pixels, 0..) |pixel, i| {
            var best: u32 = 0;
            var best_error: i32 = std.math.maxInt(i32);
            for (colors, 0..) |color, index| {
                var err: i32 = 0;
                for (pixel, color) |a, b| err += (@as(i32, a) - b) * (@as(i32, a) - b);
                if (err < best_error) {
                    best_error = err;
                    best = @intCast(index);
                }
            }
            picks |= best << @intCast(2 * i);
        }
    }
    std.mem.writeInt(u32, block[4..8], picks, .little);
    return block;
}

/// The sixteen pixels a block stands for.
pub fn decodeBlock(block: [8]u8) [16]Rgb {
    const first = std.mem.readInt(u16, block[0..2], .little);
    const second = std.mem.readInt(u16, block[2..4], .little);
    const colors = palette(first, second);
    const picks = std.mem.readInt(u32, block[4..8], .little);
    var pixels: [16]Rgb = undefined;
    for (&pixels, 0..) |*pixel, i| pixel.* = colors[(picks >> @intCast(2 * i)) & 3];
    return pixels;
}

/// An image of `size`, four bytes a pixel (the fourth is not read), as
/// blocks row by row. A block that reaches past the image's edge repeats
/// the pixels at the edge.
pub fn encode(gpa: Allocator, rgba: []const u8, size: [2]u32) ![]u8 {
    const across = (size[0] + 3) / 4;
    const down = (size[1] + 3) / 4;
    const blocks = try gpa.alloc(u8, @as(usize, across) * down * 8);
    for (0..down) |block_y| {
        for (0..across) |block_x| {
            var pixels: [16]Rgb = undefined;
            for (0..4) |y| {
                const row = @min(block_y * 4 + y, size[1] - 1) * size[0];
                for (0..4) |x| {
                    const at = (row + @min(block_x * 4 + x, size[0] - 1)) * 4;
                    pixels[y * 4 + x] = rgba[at..][0..3].*;
                }
            }
            blocks[(block_y * across + block_x) * 8 ..][0..8].* = encodeBlock(pixels);
        }
    }
    return blocks;
}

fn pack565(color: Rgb) u16 {
    const r: u16 = (@as(u16, color[0]) * 31 + 127) / 255;
    const g: u16 = (@as(u16, color[1]) * 63 + 127) / 255;
    const b: u16 = (@as(u16, color[2]) * 31 + 127) / 255;
    return r << 11 | g << 5 | b;
}

fn unpack565(color: u16) Rgb {
    const r: u16 = color >> 11;
    const g: u16 = (color >> 5) & 63;
    const b: u16 = color & 31;
    return .{ @intCast((r * 255 + 15) / 31), @intCast((g * 255 + 31) / 63), @intCast((b * 255 + 15) / 31) };
}

/// The four colours of a block whose first colour is the greater.
fn palette(first: u16, second: u16) [4]Rgb {
    const a = unpack565(first);
    const b = unpack565(second);
    var colors = [4]Rgb{ a, b, undefined, undefined };
    for (0..3) |i| {
        colors[2][i] = @intCast((2 * @as(u16, a[i]) + b[i] + 1) / 3);
        colors[3][i] = @intCast((@as(u16, a[i]) + 2 * @as(u16, b[i]) + 1) / 3);
    }
    return colors;
}

const testing = std.testing;

fn worstError(pixels: [16]Rgb) u32 {
    const decoded = decodeBlock(encodeBlock(pixels));
    var worst: u32 = 0;
    for (pixels, decoded) |a, b| {
        for (a, b) |x, y| worst = @max(worst, @abs(@as(i32, x) - y));
    }
    return worst;
}

test "a block of one colour comes back as near as 565 has it" {
    try testing.expect(worstError(@splat(.{ 200, 100, 50 })) <= 4);
    try testing.expect(worstError(@splat(.{ 0, 0, 0 })) == 0);
    try testing.expect(worstError(@splat(.{ 255, 255, 255 })) == 0);
}

test "two colours are both kept" {
    var pixels: [16]Rgb = undefined;
    for (&pixels, 0..) |*pixel, i| pixel.* = if (i % 3 == 0) .{ 16, 40, 120 } else .{ 230, 220, 200 };
    try testing.expect(worstError(pixels) <= 4);
}

test "a ramp between two colours stays close" {
    var pixels: [16]Rgb = undefined;
    for (&pixels, 0..) |*pixel, i| {
        const t: u32 = @intCast(i);
        pixel.* = .{ @intCast(20 + t * 10), @intCast(60 + t * 8), @intCast(200 - t * 9) };
    }
    // Four colours for sixteen steps: within a step and a half or so.
    try testing.expect(worstError(pixels) <= 28);
}

test "an image is cut into blocks, the edge repeated" {
    const gpa = testing.allocator;
    // 5 by 2: two blocks across, one down.
    var rgba: [5 * 2 * 4]u8 = undefined;
    for (0..10) |i| rgba[i * 4 ..][0..4].* = if (i % 5 == 4) .{ 255, 0, 0, 255 } else .{ 0, 0, 255, 255 };
    const blocks = try encode(gpa, &rgba, .{ 5, 2 });
    defer gpa.free(blocks);
    try testing.expectEqual(@as(usize, 16), blocks.len);
    try testing.expectEqual(Rgb{ 0, 0, 255 }, decodeBlock(blocks[0..8].*)[0]);
    // The second block is all the red of the last column.
    for (decodeBlock(blocks[8..16].*)) |pixel| try testing.expectEqual(Rgb{ 255, 0, 0 }, pixel);
}
