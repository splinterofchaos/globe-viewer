//! assets/satellite.bin: the satellite picture as the app reads it, which
//! is as the GPU takes it. `zig build satellite` makes it
//! (tools/pack_satellite.zig) from the picture that
//! tools/bake_satellite.py fetches.
//!
//! After its head the file is the picture's mipmap chain in BC1 blocks
//! (bc1.zig), in two parts, in the order the app wants them: the coarse
//! levels, from `coarse_level` on, which are about a megabyte and are on
//! screen at once; then the fine levels, 0 up to `coarse_level`, which
//! fine_levels.zig brings in over the frames that follow.

const std = @import("std");
const mipmap = @import("mipmap.zig");
const bc1 = @import("bc1.zig");
const Allocator = std.mem.Allocator;
const Pyramid = mipmap.Pyramid;

/// The level that the coarse part starts at.
pub const coarse_level = 3;

pub const Head = extern struct {
    magic: [8]u8 = file_magic,
    /// The size of level 0, and how many levels there are.
    width: u32,
    height: u32,
    num_levels: u32,
    coarse_level: u32 = coarse_level,

    const file_magic = "GlobeSat".*;
    const format: Pyramid.Format = .bc1;

    pub fn isValid(head: Head) bool {
        return std.mem.eql(u8, &head.magic, &file_magic) and head.coarse_level < head.num_levels and head.num_levels <= mipmap.most_levels and
            head.width > 0 and head.height > 0 and head.width <= mipmap.longest_side and head.height <= mipmap.longest_side;
    }

    fn size(head: Head) [2]u32 {
        return .{ head.width, head.height };
    }

    fn coarseSize(head: Head) [2]u32 {
        var level_size = head.size();
        for (0..head.coarse_level) |_| level_size = mipmap.halved(level_size);
        return level_size;
    }

    pub fn fineBytes(head: Head) usize {
        return format.bytesOf(head.size(), 0, head.coarse_level);
    }

    pub fn coarseBytes(head: Head) usize {
        return format.bytesOf(head.size(), head.coarse_level, head.num_levels);
    }

    pub fn fileSize(head: Head) u64 {
        return @sizeOf(Head) + head.coarseBytes() + head.fineBytes();
    }
};

/// The file's bytes for a picture given as RGBA pixels, `size[0]` to a row.
pub fn pack(gpa: Allocator, rgba: []const u8, size: [2]u32) ![]u8 {
    const chain = try mipmap.build(u8, 4, gpa, rgba, size, .average);
    defer chain.deinit(gpa);
    const head: Head = .{ .width = size[0], .height = size[1], .num_levels = chain.num_levels };
    if (!head.isValid()) return error.PictureTooSmall;

    const bytes = try gpa.alloc(u8, @intCast(head.fileSize()));
    errdefer gpa.free(bytes);
    @memcpy(bytes[0..@sizeOf(Head)], std.mem.asBytes(&head));
    // The fine levels are written after the coarse ones.
    var fine_at: usize = @sizeOf(Head) + head.coarseBytes();
    var coarse_at: usize = @sizeOf(Head);
    for (0..chain.num_levels) |index| {
        const level = chain.level(@intCast(index));
        const blocks = try bc1.encode(gpa, level.pixels, level.size);
        defer gpa.free(blocks);
        const at = if (index < head.coarse_level) &fine_at else &coarse_at;
        @memcpy(bytes[at.*..][0..blocks.len], blocks);
        at.* += blocks.len;
    }
    return bytes;
}

/// What is read first.
pub const Coarse = struct {
    head: Head,
    /// The levels from `head.coarse_level` on.
    bytes: []u8,

    pub fn pyramid(coarse: Coarse) Pyramid {
        return .{ .format = .bc1, .bytes = coarse.bytes, .size = coarse.head.coarseSize(), .num_levels = coarse.head.num_levels - coarse.head.coarse_level };
    }

    pub fn deinit(coarse: Coarse, gpa: Allocator) void {
        gpa.free(coarse.bytes);
    }
};

pub fn readCoarse(gpa: Allocator, io: std.Io, file: std.Io.File) !Coarse {
    var head: Head = undefined;
    try readAt(io, file, std.mem.asBytes(&head), 0);
    if (!head.isValid() or try file.length(io) != head.fileSize()) return error.NotASatelliteFile;
    const bytes = try gpa.alloc(u8, head.coarseBytes());
    errdefer gpa.free(bytes);
    try readAt(io, file, bytes, @sizeOf(Head));
    return .{ .head = head, .bytes = bytes };
}

/// Every level, for fine_levels.zig.
pub const Whole = struct {
    head: Head,
    bytes: []u8,

    pub fn deinit(whole: Whole, gpa: Allocator) void {
        gpa.free(whole.bytes);
    }
};

pub fn pyramid(whole: Whole) Pyramid {
    return .{ .format = .bc1, .bytes = whole.bytes, .size = whole.head.size(), .num_levels = whole.head.num_levels };
}

/// The fine levels from the file, and the coarse ones as they were read
/// before.
pub fn readWhole(gpa: Allocator, io: std.Io, file: std.Io.File, coarse: Coarse) !Whole {
    const fine = coarse.head.fineBytes();
    const bytes = try gpa.alloc(u8, fine + coarse.bytes.len);
    errdefer gpa.free(bytes);
    try readAt(io, file, bytes[0..fine], @sizeOf(Head) + coarse.bytes.len);
    @memcpy(bytes[fine..], coarse.bytes);
    return .{ .head = coarse.head, .bytes = bytes };
}

fn readAt(io: std.Io, file: std.Io.File, buffer: []u8, offset: u64) !void {
    if (try file.readPositionalAll(io, buffer, offset) != buffer.len) return error.NotASatelliteFile;
}

test "a packed picture has its coarse levels first, each level's blocks whole" {
    const gpa = std.testing.allocator;
    // 64 by 32, the left half blue and the right half sand.
    var rgba: [64 * 32 * 4]u8 = undefined;
    for (0..64 * 32) |i| rgba[i * 4 ..][0..4].* = if (i % 64 < 32) .{ 20, 40, 160, 255 } else .{ 200, 180, 120, 255 };
    const bytes = try pack(gpa, &rgba, .{ 64, 32 });
    defer gpa.free(bytes);

    const head = std.mem.bytesToValue(Head, bytes[0..@sizeOf(Head)]);
    try std.testing.expect(head.isValid());
    try std.testing.expectEqual(@as(u32, 7), head.num_levels);
    // 8x4, 4x2, 2x1, 1x1: two blocks, then one each.
    try std.testing.expectEqual(@as(usize, (2 + 1 + 1 + 1) * 8), head.coarseBytes());
    // 64x32, 32x16, 16x8: 128, 32 and 8 blocks.
    try std.testing.expectEqual(@as(usize, (128 + 32 + 8) * 8), head.fineBytes());
    try std.testing.expectEqual(bytes.len, head.fileSize());

    // The first block of the fine part is the picture's top-left corner;
    // the first of the coarse part is its left half, both blue.
    const fine = bytes[@sizeOf(Head) + head.coarseBytes() ..];
    try std.testing.expect(bc1.decodeBlock(fine[0..8].*)[0][2] > 140);
    const coarse = bytes[@sizeOf(Head)..];
    try std.testing.expect(bc1.decodeBlock(coarse[0..8].*)[0][2] > 140);
    // And the second block of the coarse part, its right half, is sand.
    try std.testing.expect(bc1.decodeBlock(coarse[8..16].*)[0][0] > 180);
}
