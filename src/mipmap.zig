//! Chains of ever-smaller copies of an image ("mipmaps"): each level is
//! half the size of the one before, down to a single pixel. They are kept
//! in one block of memory, largest first, which is how GPUs take them.
//!
//! A pixel of a smaller level stands for the four under it: their average,
//! for pictures and heights that will be drawn; or the highest of them,
//! for highest_ground.zig.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const How = enum { average, highest };

pub fn Chain(comptime T: type) type {
    return struct {
        /// Every level, largest first.
        pixels: []T,
        /// The size of the first level.
        size: [2]u32,
        num_levels: u32,
        /// Values per pixel.
        channels: usize,

        pub const Level = struct { pixels: []T, size: [2]u32 };

        pub fn deinit(chain: @This(), gpa: Allocator) void {
            gpa.free(chain.pixels);
        }

        /// One level of the chain; 0 is the largest.
        pub fn level(chain: @This(), index: u32) Level {
            std.debug.assert(index < chain.num_levels);
            var start: usize = 0;
            var size = chain.size;
            for (0..index) |_| {
                start += @as(usize, size[0]) * size[1] * chain.channels;
                size = halved(size);
            }
            return .{ .pixels = chain.pixels[start..][0 .. @as(usize, size[0]) * size[1] * chain.channels], .size = size };
        }
    };
}

fn halved(size: [2]u32) [2]u32 {
    return .{ @max(1, size[0] / 2), @max(1, size[1] / 2) };
}

/// Makes the whole chain under `base`, an image of `size` with `channels`
/// values of type `T` per pixel. `base` is copied into the result.
pub fn build(comptime T: type, comptime channels: usize, gpa: Allocator, base: []const T, size: [2]u32, comptime how: How) !Chain(T) {
    std.debug.assert(base.len == @as(usize, size[0]) * size[1] * channels);

    // A full chain is a third longer than its first level (for images that
    // are not long and thin).
    var pixels: std.ArrayList(T) = try .initCapacity(gpa, base.len + base.len / 3 + 64);
    errdefer pixels.deinit(gpa);
    pixels.appendSliceAssumeCapacity(base);

    var num_levels: u32 = 1;
    var from_start: usize = 0;
    var from = size;
    while (from[0] > 1 or from[1] > 1) {
        const to = halved(from);
        const len = @as(usize, to[0]) * to[1] * channels;
        try pixels.ensureUnusedCapacity(gpa, len);
        const source = pixels.items[from_start..];
        from_start = pixels.items.len;
        const dest = pixels.addManyAsSliceAssumeCapacity(len);
        for (0..to[1]) |y| {
            // An odd-sized level's last row or column stands in for the
            // one that would lie beyond it.
            const row0 = source[@min(y * 2, from[1] - 1) * from[0] * channels ..];
            const row1 = source[@min(y * 2 + 1, from[1] - 1) * from[0] * channels ..];
            for (0..to[0]) |x| {
                const x0 = @min(x * 2, from[0] - 1) * channels;
                const x1 = @min(x * 2 + 1, from[0] - 1) * channels;
                inline for (0..channels) |channel| {
                    const four = [4]T{ row0[x0 + channel], row0[x1 + channel], row1[x0 + channel], row1[x1 + channel] };
                    dest[(y * to[0] + x) * channels + channel] = switch (how) {
                        .average => @intCast((@as(u32, four[0]) + four[1] + four[2] + four[3] + 2) / 4),
                        .highest => @max(@max(four[0], four[1]), @max(four[2], four[3])),
                    };
                }
            }
        }
        from = to;
        num_levels += 1;
    }
    return .{ .pixels = try pixels.toOwnedSlice(gpa), .size = size, .num_levels = num_levels, .channels = channels };
}

const testing = std.testing;

test "each level stands for the four pixels under it" {
    // 4 by 2, two values per pixel: the second is ten times the first.
    const base = [_]u8{ 1, 10, 3, 30, 5, 50, 7, 70, 1, 10, 3, 30, 9, 90, 7, 70 };
    const average = try build(u8, 2, testing.allocator, &base, .{ 4, 2 }, .average);
    defer average.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, 3), average.num_levels); // 4x2, 2x1, 1x1
    try testing.expectEqualSlices(u8, &base, average.level(0).pixels);
    try testing.expectEqualSlices(u8, &.{ 2, 20, 7, 70 }, average.level(1).pixels);
    try testing.expectEqual([2]u32{ 2, 1 }, average.level(1).size);
    try testing.expectEqualSlices(u8, &.{ 5, 45 }, average.level(2).pixels);

    const highest = try build(u8, 2, testing.allocator, &base, .{ 4, 2 }, .highest);
    defer highest.deinit(testing.allocator);
    try testing.expectEqualSlices(u8, &.{ 3, 30, 9, 90 }, highest.level(1).pixels);
    try testing.expectEqualSlices(u8, &.{ 9, 90 }, highest.level(2).pixels);
}
