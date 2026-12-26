//! A pyramid of "the highest ground hereabouts", made from the height map.
//!
//! Cast shadows are found by walking from a point of the globe toward the
//! light and checking the ground along the way (see `sunlight` in
//! shaders.glsl). Checking every pixel of the height map along a walk of a
//! thousand miles would be slow, and skipping some would miss mountains.
//! This pyramid makes long strides safe: its first level says, for each
//! pixel of the height map, how high the ground gets in that pixel and the
//! eight around it. Each further level is half as large, and every pixel of
//! it covers twice the ground. If the walk's line is above the value read
//! for a stretch of ground, nothing in that stretch can block the light,
//! and the whole stretch is crossed in one stride.
//!
//! Including the eight neighbours is what makes one read enough. The GPU
//! blends the four pixels nearest the place asked about, and with the
//! neighbours included each of those four already covers all four, so the
//! blend can never come out lower than the ground really gets there.
//!
//! References: this is the maximum mipmap of Tevs, A., Ihrke, I., and
//! Seidel, H.-P. (2008). Maximum mipmaps for fast, accurate, and scalable
//! dynamic height field rendering. Symposium on Interactive 3D Graphics and
//! Games. https://doi.org/10.1145/1342250.1342279 (the structure; the
//! traversal in shaders.glsl is not theirs). The pyramid itself: Williams,
//! L. (1983). Pyramidal parametrics. SIGGRAPH '83.
//! https://doi.org/10.1145/800059.801126

const std = @import("std");
const mipmap = @import("mipmap.zig");
const Allocator = std.mem.Allocator;

/// `heights` is one image of `size`, which wraps round from its right edge
/// to its left (it is a map of the whole globe).
pub fn build(gpa: Allocator, heights: []const u16, size: [2]u32) !mipmap.Chain(u16) {
    // First the plain pyramid: each pixel is the highest of the four under it.
    const plain = try mipmap.build(u16, 1, gpa, heights, size, .highest);
    defer plain.deinit(gpa);

    // Then every level again, each pixel taking in its eight neighbours.
    const pixels = try gpa.alloc(u16, plain.pixels.len);
    errdefer gpa.free(pixels);
    var start: usize = 0;
    for (0..plain.num_levels) |index| {
        const level = plain.level(@intCast(index));
        const width: usize = level.size[0];
        const height: usize = level.size[1];
        const source = level.pixels;
        const dest = pixels[start..][0..source.len];
        for (0..height) |y| {
            const first_row = y -| 1;
            const last_row = @min(y + 1, height - 1);
            for (0..width) |x| {
                // East and west wrap round the globe.
                const columns = [3]usize{ (x + width - 1) % width, x, (x + 1) % width };
                var highest: u16 = 0;
                for (first_row..last_row + 1) |row| {
                    for (columns) |column| highest = @max(highest, source[row * width + column]);
                }
                dest[y * width + x] = highest;
            }
        }
        start += source.len;
    }
    return .{ .pixels = pixels, .size = size, .num_levels = plain.num_levels, .channels = 1 };
}

const testing = std.testing;

test "a peak shows in its own pixel and its neighbours, at every level" {
    // A flat map, 16 by 8, with one peak, and another on the right edge.
    var heights: [16 * 8]u16 = @splat(100);
    heights[3 * 16 + 5] = 900;
    heights[6 * 16 + 15] = 700;
    const pyramid = try build(testing.allocator, &heights, .{ 16, 8 });
    defer pyramid.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, 5), pyramid.num_levels); // 16x8, 8x4, 4x2, 2x1, 1x1

    // The first level: the peak's pixel and the eight around it, no further.
    const first = pyramid.pixels[0 .. 16 * 8];
    try testing.expectEqual(@as(u16, 900), first[3 * 16 + 5]);
    try testing.expectEqual(@as(u16, 900), first[2 * 16 + 4]);
    try testing.expectEqual(@as(u16, 900), first[4 * 16 + 6]);
    try testing.expectEqual(@as(u16, 100), first[3 * 16 + 7]);
    try testing.expectEqual(@as(u16, 100), first[1 * 16 + 5]);
    // The peak on the right edge shows on the left edge too.
    try testing.expectEqual(@as(u16, 700), first[6 * 16 + 0]);
    try testing.expectEqual(@as(u16, 700), first[7 * 16 + 14]);

    // The second level, 8 by 4: the peak is in pixel (2, 1).
    const second = pyramid.pixels[16 * 8 ..][0 .. 8 * 4];
    try testing.expectEqual(@as(u16, 900), second[1 * 8 + 2]);
    try testing.expectEqual(@as(u16, 900), second[0 * 8 + 1]);
    try testing.expectEqual(@as(u16, 900), second[2 * 8 + 3]);
    try testing.expectEqual(@as(u16, 100), second[3 * 8 + 4]);

    // The last level is the highest point of the whole map.
    try testing.expectEqual(@as(u16, 900), pyramid.pixels[pyramid.pixels.len - 1]);
    // No level is ever lower than the ground it covers.
    for (pyramid.pixels) |value| try testing.expect(value >= 100);
}
