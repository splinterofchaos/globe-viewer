//! assets/heights.bin: the height map as the app reads it, which is as the
//! GPU takes it. `zig build heights` makes it (tools/pack_heights.zig) from
//! the PNG that tools/bake_heights.py writes, so that starting the app
//! costs neither the two seconds of inflating that PNG nor the building of
//! the mipmap chains.
//!
//! The file is in three parts after its head, in the order the app wants
//! them:
//!
//!   1. the highest-ground chain (highest_ground.zig), which is small;
//!   2. the coarse levels of the heights' chain, from `coarse_level` on;
//!   3. the fine levels, 0 up to `coarse_level`.
//!
//! The first two are a few megabytes and are read before the first frame,
//! which therefore has the terrain's shape, light and shadows at the
//! detail of level `coarse_level`. The third is hundreds of megabytes and
//! comes in from another thread. Every value is a little-endian u16.

const std = @import("std");
const mipmap = @import("mipmap.zig");
const highest_ground = @import("highest_ground.zig");
const slope_variance = @import("slope_variance.zig");
const Allocator = std.mem.Allocator;
const Chain = mipmap.Chain(u16);

/// The level of the heights that the coarse part starts at, and that the
/// highest-ground chain is made from: the finest that shadows are worked
/// out from.
pub const coarse_level = 3;

pub const Head = extern struct {
    magic: [8]u8 = file_magic,
    /// The size of level 0 of the heights, and how many levels there are.
    width: u32,
    height: u32,
    num_levels: u32,
    coarse_level: u32 = coarse_level,
    highest_num_levels: u32,
    reserved: u32 = 0,

    const file_magic = "GlobeHt1".*;

    pub fn isValid(head: Head) bool {
        return std.mem.eql(u8, &head.magic, &file_magic) and head.coarse_level < head.num_levels and
            head.width > 0 and head.height > 0 and head.highest_num_levels > 0;
    }

    /// The size of a level of the heights.
    pub fn levelSize(head: Head, level: u32) [2]u32 {
        var size = [2]u32{ head.width, head.height };
        for (0..level) |_| size = mipmap.halved(size);
        return size;
    }

    /// Where each part is in the file, and how long, in bytes.
    pub fn parts(head: Head) Parts {
        const format: mipmap.Pyramid.Format = .r16;
        const size = head.levelSize(0);
        const highest: Part = .{ .at = @sizeOf(Head), .len = format.bytesOf(head.levelSize(head.coarse_level), 0, head.highest_num_levels) };
        const coarse: Part = .{ .at = highest.at + highest.len, .len = format.bytesOf(size, head.coarse_level, head.num_levels) };
        const fine: Part = .{ .at = coarse.at + coarse.len, .len = format.bytesOf(size, 0, head.coarse_level) };
        return .{ .highest = highest, .coarse = coarse, .fine = fine };
    }
};

pub const Part = struct { at: u64, len: usize };
pub const Parts = struct {
    highest: Part,
    coarse: Part,
    fine: Part,

    pub fn fileSize(parts: Parts) u64 {
        return parts.fine.at + parts.fine.len;
    }
};

/// The file's bytes for a height map's chain and the highest-ground chain
/// made from level `coarse_level` of it.
pub fn pack(gpa: Allocator, heights: Chain, highest: Chain) ![]u8 {
    const head: Head = .{ .width = heights.size[0], .height = heights.size[1], .num_levels = heights.num_levels, .highest_num_levels = highest.num_levels };
    if (!head.isValid()) return error.HeightMapTooSmall;
    const parts = head.parts();
    const fine_pixels = parts.fine.len / 2;
    std.debug.assert(highest.pixels.len * 2 == parts.highest.len and heights.pixels.len == fine_pixels + parts.coarse.len / 2);

    const bytes = try gpa.alloc(u8, @intCast(parts.fileSize()));
    @memcpy(bytes[0..@sizeOf(Head)], std.mem.asBytes(&head));
    @memcpy(bytes[@intCast(parts.highest.at)..][0..parts.highest.len], std.mem.sliceAsBytes(highest.pixels));
    @memcpy(bytes[@intCast(parts.coarse.at)..][0..parts.coarse.len], std.mem.sliceAsBytes(heights.pixels[fine_pixels..]));
    @memcpy(bytes[@intCast(parts.fine.at)..][0..parts.fine.len], std.mem.sliceAsBytes(heights.pixels[0..fine_pixels]));
    return bytes;
}

/// The file's bytes for a height map given as its pixels, `size[0]` to a row.
pub fn packPixels(gpa: Allocator, pixels: []const u16, size: [2]u32) ![]u8 {
    const heights = try mipmap.build(u16, 1, gpa, pixels, size, .average);
    defer heights.deinit(gpa);
    // A height map too small to have that level is of no use anyway.
    if (heights.num_levels <= coarse_level) return error.HeightMapTooSmall;
    const start = heights.level(coarse_level);
    const highest = try highest_ground.build(gpa, start.pixels, start.size);
    defer highest.deinit(gpa);
    return pack(gpa, heights, highest);
}

/// What is read before the first frame.
pub const Coarse = struct {
    head: Head,
    /// The heights from level `head.coarse_level` on.
    heights: Chain,
    highest: Chain,

    pub fn deinit(coarse: Coarse, gpa: Allocator) void {
        coarse.heights.deinit(gpa);
        coarse.highest.deinit(gpa);
    }
};

pub fn readCoarse(gpa: Allocator, io: std.Io, file: std.Io.File) !Coarse {
    var head: Head = undefined;
    try readAt(io, file, std.mem.asBytes(&head), 0);
    if (!head.isValid()) return error.NotAHeightsFile;
    const parts = head.parts();
    if (try file.length(io) != parts.fileSize()) return error.NotAHeightsFile;

    const highest = try gpa.alloc(u16, parts.highest.len / 2);
    errdefer gpa.free(highest);
    try readAt(io, file, std.mem.sliceAsBytes(highest), parts.highest.at);
    const heights = try gpa.alloc(u16, parts.coarse.len / 2);
    errdefer gpa.free(heights);
    try readAt(io, file, std.mem.sliceAsBytes(heights), parts.coarse.at);

    const coarse_size = head.levelSize(head.coarse_level);
    return .{
        .head = head,
        .heights = .{ .pixels = heights, .size = coarse_size, .num_levels = head.num_levels - head.coarse_level, .channels = 1 },
        .highest = .{ .pixels = highest, .size = coarse_size, .num_levels = head.highest_num_levels, .channels = 1 },
    };
}

/// The globe's radius in the heights' unit, which is a metre.
const radius = 6_371_000.0;

/// The whole chain of the heights, for fine_levels.zig, and what is made
/// from all of it.
pub const Whole = struct {
    heights: Chain,
    /// How rough the ground is, from level `coarse_level` of the heights
    /// on (slope_variance.zig). Whoever takes it sets this to null.
    slope_variance: ?Chain,

    pub fn deinit(whole: Whole, gpa: Allocator) void {
        whole.heights.deinit(gpa);
        if (whole.slope_variance) |chain| chain.deinit(gpa);
    }
};

pub fn pyramid(whole: Whole) mipmap.Pyramid {
    return .of(whole.heights);
}

/// The whole chain of the heights: the fine levels from the file, and the
/// coarse ones as they were read before.
pub fn readWhole(gpa: Allocator, io: std.Io, file: std.Io.File, coarse: Coarse) !Whole {
    const parts = coarse.head.parts();
    const fine_pixels = parts.fine.len / 2;
    const pixels = try gpa.alloc(u16, fine_pixels + coarse.heights.pixels.len);
    errdefer gpa.free(pixels);
    try readAt(io, file, std.mem.sliceAsBytes(pixels[0..fine_pixels]), parts.fine.at);
    @memcpy(pixels[fine_pixels..], coarse.heights.pixels);
    const heights: Chain = .{ .pixels = pixels, .size = .{ coarse.head.width, coarse.head.height }, .num_levels = coarse.head.num_levels, .channels = 1 };
    // Without it the ground is lit as if it were smooth.
    return .{ .heights = heights, .slope_variance = slope_variance.build(gpa, heights, coarse.head.coarse_level, radius) catch null };
}

fn readAt(io: std.Io, file: std.Io.File, buffer: []u8, offset: u64) !void {
    if (try file.readPositionalAll(io, buffer, offset) != buffer.len) return error.NotAHeightsFile;
}

test "the parts lie end to end, coarse levels before fine" {
    const head: Head = .{ .width = 64, .height = 32, .num_levels = 7, .highest_num_levels = 4 };
    try std.testing.expect(head.isValid());
    try std.testing.expectEqual([2]u32{ 8, 4 }, head.levelSize(3));
    const parts = head.parts();
    // 8x4, 4x2, 2x1, 1x1 of highest ground, then the same of the heights.
    try std.testing.expectEqual(Part{ .at = 32, .len = (32 + 8 + 2 + 1) * 2 }, parts.highest);
    try std.testing.expectEqual(Part{ .at = 32 + 86, .len = (32 + 8 + 2 + 1) * 2 }, parts.coarse);
    try std.testing.expectEqual(Part{ .at = 32 + 172, .len = (64 * 32 + 32 * 16 + 16 * 8) * 2 }, parts.fine);
    try std.testing.expectEqual(@as(u64, 32 + 172 + 5376), parts.fileSize());
}

test "a packed chain comes back level for level" {
    const gpa = std.testing.allocator;
    var base: [64 * 32]u16 = undefined;
    for (&base, 0..) |*pixel, i| pixel.* = @intCast((i * 37) % 60000);
    const heights = try mipmap.build(u16, 1, gpa, &base, .{ 64, 32 }, .average);
    defer heights.deinit(gpa);
    const start = heights.level(coarse_level);
    const highest = try mipmap.build(u16, 1, gpa, start.pixels, start.size, .highest);
    defer highest.deinit(gpa);

    const bytes = try pack(gpa, heights, highest);
    defer gpa.free(bytes);
    const head = std.mem.bytesToValue(Head, bytes[0..@sizeOf(Head)]);
    try std.testing.expect(head.isValid());
    const parts = head.parts();
    try std.testing.expectEqual(bytes.len, parts.fileSize());
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(highest.pixels), bytes[@intCast(parts.highest.at)..][0..parts.highest.len]);
    // The coarse part begins with level 3 and the fine part with level 0.
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(start.pixels), bytes[@intCast(parts.coarse.at)..][0 .. start.pixels.len * 2]);
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(&base), bytes[@intCast(parts.fine.at)..][0 .. base.len * 2]);
}

test "a file with another head is refused" {
    var head: Head = .{ .width = 64, .height = 32, .num_levels = 7, .highest_num_levels = 4 };
    head.magic[0] = 'X';
    try std.testing.expect(!head.isValid());
    const too_small: Head = .{ .width = 4, .height = 2, .num_levels = 3, .highest_num_levels = 1 };
    try std.testing.expect(!too_small.isValid());
}
