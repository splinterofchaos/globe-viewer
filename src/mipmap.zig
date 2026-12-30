//! Chains of ever-smaller copies of an image ("mipmaps"): each level is
//! half the size of the one before, down to a single pixel. They are kept
//! in one block of memory, largest first, which is how GPUs take them.
//!
//! A pixel of a smaller level stands for the four under it: their average,
//! for pictures and heights that will be drawn; or the highest of them,
//! for highest_ground.zig.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The longest that a side of a picture or a tile in a file may be, in
/// pixels, and the most levels that a chain from one of that size has. A
/// file that claims more is not one of ours, and sizes within these are
/// worked out without overflow.
pub const longest_side = 1 << 16;
pub const most_levels = 17;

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

/// A chain as the bytes a GPU takes, whatever its pixels are made of.
pub const Pyramid = struct {
    format: Format,
    /// Every level, largest first.
    bytes: []const u8,
    /// The size of the first level, in pixels.
    size: [2]u32,
    num_levels: u32,

    pub const Format = enum {
        /// One 16-bit value a pixel.
        r16,
        /// BC1: blocks of four pixels by four, eight bytes each (bc1.zig).
        bc1,

        /// How many rows of pixels the smallest piece that can be written
        /// by itself is: a row, or a row of blocks.
        pub fn bandHeight(format: Format) u32 {
            return switch (format) {
                .r16 => 1,
                .bc1 => 4,
            };
        }

        /// The bytes from one band of a level `width` pixels wide to the next.
        pub fn pitch(format: Format, width: u32) usize {
            return switch (format) {
                .r16 => @as(usize, width) * 2,
                .bc1 => @as(usize, (width + 3) / 4) * 8,
            };
        }

        pub fn levelBytes(format: Format, size: [2]u32) usize {
            const band = format.bandHeight();
            return format.pitch(size[0]) * ((size[1] + band - 1) / band);
        }

        /// The bytes of the levels from `first` up to `end` of a chain
        /// whose level 0 is `size`.
        pub fn bytesOf(format: Format, size: [2]u32, first: u32, end: u32) usize {
            var total: usize = 0;
            var level_size = size;
            for (0..end) |index| {
                if (index >= first) total += format.levelBytes(level_size);
                level_size = halved(level_size);
            }
            return total;
        }
    };

    pub const Level = struct { bytes: []const u8, size: [2]u32 };

    /// One level of the chain; 0 is the largest.
    pub fn level(pyramid: Pyramid, index: u32) Level {
        std.debug.assert(index < pyramid.num_levels);
        var size = pyramid.size;
        for (0..index) |_| size = halved(size);
        return .{ .bytes = pyramid.bytes[pyramid.format.bytesOf(pyramid.size, 0, index)..][0..pyramid.format.levelBytes(size)], .size = size };
    }

    /// A chain of 16-bit values as one.
    pub fn of(chain: Chain(u16)) Pyramid {
        std.debug.assert(chain.channels == 1);
        return .{ .format = .r16, .bytes = std.mem.sliceAsBytes(chain.pixels), .size = chain.size, .num_levels = chain.num_levels };
    }
};

pub fn halved(size: [2]u32) [2]u32 {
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

test "a pyramid's levels are where their sizes put them" {
    const r16: Pyramid.Format = .r16;
    try testing.expectEqual(@as(usize, 16), r16.levelBytes(.{ 4, 2 }));
    // 4x2, 2x1, 1x1
    try testing.expectEqual(@as(usize, 16 + 4 + 2), r16.bytesOf(.{ 4, 2 }, 0, 3));
    try testing.expectEqual(@as(usize, 4 + 2), r16.bytesOf(.{ 4, 2 }, 1, 3));

    // BC1 keeps whole blocks: 8x4 is two, and everything smaller is one.
    const bc1: Pyramid.Format = .bc1;
    try testing.expectEqual(@as(usize, 16), bc1.levelBytes(.{ 8, 4 }));
    try testing.expectEqual(@as(usize, 8), bc1.levelBytes(.{ 2, 1 }));
    var bytes: [16 + 8 + 8 + 8]u8 = undefined;
    const pyramid: Pyramid = .{ .format = .bc1, .bytes = &bytes, .size = .{ 8, 4 }, .num_levels = 4 };
    try testing.expectEqual(@as(usize, 8), pyramid.level(1).bytes.len);
    try testing.expectEqual(&bytes[24], &pyramid.level(2).bytes[0]);
    try testing.expectEqual([2]u32{ 1, 1 }, pyramid.level(3).size);
}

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
