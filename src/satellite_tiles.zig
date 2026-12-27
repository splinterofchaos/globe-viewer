//! The satellite picture at its full size, which is larger than a texture
//! can be: assets/satellite_tiles.bin (tools/bake_satellite.py) holds it
//! cut into a grid of tiles, each a JPEG with a gutter of its neighbours'
//! pixels about it, and the tiles in view are read
//! from it when the camera is close enough for the scaled-down picture
//! (satellite_file.zig) to be magnified.
//!
//! The tiles in use are the slices of one array texture
//! (texture.TileArray), with a small texture that says which slice each
//! tile of the grid is in, for the shader to look up. A tile is read,
//! decoded and compressed to BC1 on a thread of its own, one at a time,
//! nearest the middle of the view first; it takes the slice of the tile
//! that has gone longest unwanted.

const std = @import("std");
const mipmap = @import("mipmap.zig");
const bc1 = @import("bc1.zig");
const texture = @import("texture.zig");
const Allocator = std.mem.Allocator;

extern fn stbi_load_from_memory(buffer: [*]const u8, len: c_int, x: *c_int, y: *c_int, channels_in_file: *c_int, desired_channels: c_int) ?[*]u8;
extern fn stbi_load_16_from_memory(buffer: [*]const u8, len: c_int, x: *c_int, y: *c_int, channels_in_file: *c_int, desired_channels: c_int) ?[*]u16;
extern fn stbi_image_free(pixels: ?*anyopaque) void;

/// What a file of tiles holds. The height map at its full size is kept the
/// same way as the picture (tools/bake_heights.py): its tiles are 16-bit
/// PNGs, and go to the GPU as they are.
pub const Kind = enum {
    picture,
    heights,

    fn format(kind: Kind) mipmap.Pyramid.Format {
        return switch (kind) {
            .picture => .bc1,
            .heights => .r16,
        };
    }
};

/// How many tiles are kept on the GPU.
pub const slices = 64;
/// How many mipmap levels of a tile are kept. Further away than they
/// cover, the scaled-down picture is as sharp.
pub const num_levels = 3;
/// The tiles are wanted once a pixel of the scaled-down picture covers
/// more than this fraction of a pixel of the screen, and are all that is
/// drawn once it covers a whole one. The shader fades between (see
/// picture_color() in shaders.glsl, which has the same numbers).
pub const wanted_from = 1.0 / 1.5;

pub const Head = extern struct {
    magic: [8]u8,
    columns: u32,
    rows: u32,
    /// A tile's size with its gutters.
    tile_width: u32,
    tile_height: u32,
    /// How many pixels on each side of a tile are its neighbours': what
    /// the GPU blends a tile's outermost pixels with.
    gutter: u32,

    const file_magic = "GlobeTil".*;

    fn isValid(head: Head) bool {
        return std.mem.eql(u8, &head.magic, &file_magic) and head.columns > 0 and head.rows > 0 and
            head.columns * head.rows <= max_tiles and head.gutter * 2 < head.tile_width and
            // Whole BC1 blocks at every level.
            head.tile_width % (4 << (num_levels - 1)) == 0 and head.tile_height % (4 << (num_levels - 1)) == 0;
    }
};

const max_tiles = 1 << 14;

/// What the camera sees, as far as the tiles are concerned.
pub const View = struct {
    /// The place in the middle of the screen, in degrees.
    lon: f64,
    lat: f64,
    /// How much of the globe a pixel in the middle of the screen covers.
    degrees_per_pixel: f64,
    /// The size of the screen, in pixels.
    size: [2]f64,
};

/// The tiles of a `grid` (columns, rows; the first tile is the north-west
/// corner, at longitude -180) that a view wants, nearest its middle first,
/// when the scaled-down picture has `base_degrees_per_texel`. `buffer`
/// holds the answer.
pub fn wanted(view: View, grid: [2]u32, base_degrees_per_texel: f64, buffer: *[slices]u32) []u32 {
    if (view.degrees_per_pixel * wanted_from > base_degrees_per_texel) return buffer[0..0];
    // The globe curves away from the middle of the screen, where a pixel
    // covers more.
    const margin = 1.3;
    const half_lat = view.degrees_per_pixel * view.size[1] / 2 * margin;
    const furthest_lat = @min(@abs(view.lat) + half_lat, 89);
    const half_lon = @min(view.degrees_per_pixel * view.size[0] / 2 * margin / @cos(std.math.degreesToRadians(furthest_lat)), 180);

    const columns: f64 = @floatFromInt(grid[0]);
    const rows: f64 = @floatFromInt(grid[1]);
    const middle = [2]f64{ (view.lon + 180) / 360 * columns, (90 - view.lat) / 180 * rows };
    const reach = [2]f64{ half_lon / 360 * columns, half_lat / 180 * rows };

    const Candidate = struct { tile: u32, distance: f64 };
    var candidates: [slices]Candidate = undefined;
    var count: usize = 0;
    const first_row: i64 = @intFromFloat(@floor(@max(middle[1] - reach[1], 0)));
    const last_row: i64 = @intFromFloat(@floor(@min(middle[1] + reach[1], rows - 1)));
    const first_column: i64 = @intFromFloat(@floor(middle[0] - reach[0]));
    const column_count: i64 = @min(@as(i64, @intFromFloat(@floor(middle[0] + reach[0]))) - first_column + 1, @as(i64, grid[0]));
    var row = first_row;
    while (row <= last_row) : (row += 1) {
        var step: i64 = 0;
        while (step < column_count) : (step += 1) {
            const unwrapped = first_column + step;
            const column = @mod(unwrapped, @as(i64, grid[0]));
            const dx = @as(f64, @floatFromInt(unwrapped)) + 0.5 - middle[0];
            const dy = @as(f64, @floatFromInt(row)) + 0.5 - middle[1];
            const candidate: Candidate = .{ .tile = @intCast(row * grid[0] + column), .distance = dx * dx + dy * dy };
            // Kept in order, the furthest falling off the end.
            var at = count;
            while (at > 0 and candidates[at - 1].distance > candidate.distance) : (at -= 1) {}
            if (at == slices) continue;
            if (count < slices) count += 1;
            std.mem.copyBackwards(Candidate, candidates[at + 1 .. count], candidates[at .. count - 1]);
            candidates[at] = candidate;
        }
    }
    for (buffer[0..count], candidates[0..count]) |*tile, candidate| tile.* = candidate.tile;
    return buffer[0..count];
}

/// One tile being read, on its own thread.
const Loading = struct {
    gpa: Allocator,
    io: std.Io,
    file: std.Io.File,
    offset: u64,
    len: usize,
    size: [2]u32,
    tile: u32,
    kind: Kind,
    thread: std.Thread = undefined,
    done: std.atomic.Value(bool) = .init(false),
    /// The tile's levels in BC1, largest first; null if it could not be read.
    bytes: ?[]u8 = null,

    fn run(loading: *Loading) void {
        defer loading.done.store(true, .release);
        loading.bytes = loading.read() catch null;
    }

    fn read(loading: *Loading) ![]u8 {
        const gpa = loading.gpa;
        const encoded = try gpa.alloc(u8, loading.len);
        defer gpa.free(encoded);
        if (try loading.file.readPositionalAll(loading.io, encoded, loading.offset) != encoded.len) return error.NotATilesFile;
        return switch (loading.kind) {
            .picture => compress(gpa, encoded, loading.size),
            .heights => heightLevels(gpa, encoded, loading.size),
        };
    }
};

/// A 16-bit PNG of `size` as the levels of a tile of heights.
fn heightLevels(gpa: Allocator, png: []const u8, size: [2]u32) ![]u8 {
    var width: c_int = 0;
    var height: c_int = 0;
    var channels_in_file: c_int = 0;
    const decoded = stbi_load_16_from_memory(png.ptr, @intCast(png.len), &width, &height, &channels_in_file, 1) orelse return error.NotATilesFile;
    defer stbi_image_free(decoded);
    if (width != size[0] or height != size[1]) return error.NotATilesFile;
    return heightsAsLevels(gpa, decoded[0 .. @as(usize, size[0]) * size[1]], size);
}

/// The heights of a tile of `size`, and under them its smaller levels, as
/// the GPU takes them.
fn heightsAsLevels(gpa: Allocator, heights: []const u16, size: [2]u32) ![]u8 {
    const chain = try mipmap.build(u16, 1, gpa, heights, size, .average);
    defer chain.deinit(gpa);
    // The chain's levels are one after another, largest first.
    const format: mipmap.Pyramid.Format = .r16;
    return gpa.dupe(u8, std.mem.sliceAsBytes(chain.pixels)[0..format.bytesOf(size, 0, num_levels)]);
}

/// A JPEG of `size` as the levels of a tile in BC1.
fn compress(gpa: Allocator, jpeg: []const u8, size: [2]u32) ![]u8 {
    var width: c_int = 0;
    var height: c_int = 0;
    var channels_in_file: c_int = 0;
    const decoded = stbi_load_from_memory(jpeg.ptr, @intCast(jpeg.len), &width, &height, &channels_in_file, 4) orelse return error.NotATilesFile;
    defer stbi_image_free(decoded);
    if (width != size[0] or height != size[1]) return error.NotATilesFile;
    const chain = try mipmap.build(u8, 4, gpa, decoded[0 .. @as(usize, size[0]) * size[1] * 4], size, .average);
    defer chain.deinit(gpa);

    const format: mipmap.Pyramid.Format = .bc1;
    const bytes = try gpa.alloc(u8, format.bytesOf(size, 0, num_levels));
    errdefer gpa.free(bytes);
    var at: usize = 0;
    for (0..num_levels) |index| {
        const level = chain.level(@intCast(index));
        const blocks = try bc1.encode(gpa, level.pixels, level.size);
        defer gpa.free(blocks);
        @memcpy(bytes[at..][0..blocks.len], blocks);
        at += blocks.len;
    }
    return bytes;
}

pub const Tiles = struct {
    gpa: Allocator,
    io: std.Io,
    file: std.Io.File,
    kind: Kind,
    head: Head,
    /// Where in the file each tile starts, and where the last ends.
    offsets: []u64,
    array: texture.TileArray,
    /// For each tile: 0, or one more than the slice it is in. The GPU has
    /// a copy (`array.slots`).
    slots: []u8,
    /// Tiles that could not be read, which are not asked for twice.
    unreadable: []bool,
    slice_tile: [slices]?u32 = @splat(null),
    /// The update each slice's tile was last wanted in.
    slice_wanted: [slices]u64 = @splat(0),
    updates: u64 = 0,
    loading: ?*Loading = null,

    /// Takes the file, and closes it at the end. Null where there is no
    /// way to keep the tiles (see texture.TileArray).
    pub fn open(gpa: Allocator, io: std.Io, file: std.Io.File, direct3d: anytype, kind: Kind) !?Tiles {
        var head: Head = undefined;
        if (try file.readPositionalAll(io, std.mem.asBytes(&head), 0) != @sizeOf(Head) or !head.isValid()) return error.NotATilesFile;
        const count = head.columns * head.rows;
        const offsets = try gpa.alloc(u64, count + 1);
        errdefer gpa.free(offsets);
        if (try file.readPositionalAll(io, std.mem.sliceAsBytes(offsets), @sizeOf(Head)) != offsets.len * 8) return error.NotATilesFile;
        const length = try file.length(io);
        for (offsets[0..count], offsets[1..]) |from, to| {
            if (from > to or to > length) return error.NotATilesFile;
        }
        const slots = try gpa.alloc(u8, count);
        errdefer gpa.free(slots);
        @memset(slots, 0);
        const unreadable = try gpa.alloc(bool, count);
        errdefer gpa.free(unreadable);
        @memset(unreadable, false);

        const array = texture.TileArray.init(direct3d, kind.format(), .{ head.tile_width, head.tile_height }, num_levels, slices, .{ head.columns, head.rows }, head.gutter) orelse {
            gpa.free(offsets);
            gpa.free(slots);
            gpa.free(unreadable);
            return null;
        };
        array.writeSlots(slots);
        return .{ .gpa = gpa, .io = io, .file = file, .kind = kind, .head = head, .offsets = offsets, .array = array, .slots = slots, .unreadable = unreadable };
    }

    pub fn deinit(tiles: *Tiles) void {
        if (tiles.loading) |loading| {
            loading.thread.join();
            if (loading.bytes) |bytes| tiles.gpa.free(bytes);
            tiles.gpa.destroy(loading);
        }
        tiles.array.deinit();
        tiles.file.close(tiles.io);
        tiles.gpa.free(tiles.offsets);
        tiles.gpa.free(tiles.slots);
        tiles.gpa.free(tiles.unreadable);
    }

    /// To be called every frame the tiles are drawn in, on the main
    /// thread: takes the tile that has been read, and has the next one
    /// that the view wants read.
    pub fn update(tiles: *Tiles, view: View, base_degrees_per_texel: f64) void {
        tiles.updates += 1;
        var buffer: [slices]u32 = undefined;
        const want = wanted(view, .{ tiles.head.columns, tiles.head.rows }, base_degrees_per_texel, &buffer);
        for (want) |tile| {
            if (tiles.slots[tile] != 0) tiles.slice_wanted[tiles.slots[tile] - 1] = tiles.updates;
        }

        if (tiles.loading) |loading| {
            if (!loading.done.load(.acquire)) return;
            loading.thread.join();
            tiles.loading = null;
            defer tiles.gpa.destroy(loading);
            if (loading.bytes) |bytes| {
                defer tiles.gpa.free(bytes);
                if (tiles.spareSlice()) |slice| tiles.put(loading.tile, slice, bytes);
            } else {
                tiles.unreadable[loading.tile] = true;
            }
        }

        if (tiles.spareSlice() == null) return;
        for (want) |tile| {
            if (tiles.slots[tile] != 0 or tiles.unreadable[tile]) continue;
            const loading = tiles.gpa.create(Loading) catch return;
            loading.* = .{
                .gpa = tiles.gpa,
                .io = tiles.io,
                .file = tiles.file,
                .offset = tiles.offsets[tile],
                .len = @intCast(tiles.offsets[tile + 1] - tiles.offsets[tile]),
                .size = .{ tiles.head.tile_width, tiles.head.tile_height },
                .tile = tile,
                .kind = tiles.kind,
            };
            loading.thread = std.Thread.spawn(.{}, Loading.run, .{loading}) catch return tiles.gpa.destroy(loading);
            tiles.loading = loading;
            return;
        }
    }

    /// An empty slice, or the one whose tile has gone longest unwanted;
    /// null while every tile kept is wanted.
    fn spareSlice(tiles: *const Tiles) ?u32 {
        var best: ?u32 = null;
        for (tiles.slice_tile, tiles.slice_wanted, 0..) |tile, last_wanted, slice| {
            if (tile == null) return @intCast(slice);
            if (last_wanted == tiles.updates) continue;
            if (best == null or last_wanted < tiles.slice_wanted[best.?]) best = @intCast(slice);
        }
        return best;
    }

    fn put(tiles: *Tiles, tile: u32, slice: u32, bytes: []const u8) void {
        if (tiles.slice_tile[slice]) |old| tiles.slots[old] = 0;
        tiles.array.write(slice, .{ .format = tiles.kind.format(), .bytes = bytes, .size = .{ tiles.head.tile_width, tiles.head.tile_height }, .num_levels = num_levels });
        tiles.slice_tile[slice] = tile;
        tiles.slice_wanted[slice] = tiles.updates;
        tiles.slots[tile] = @intCast(slice + 1);
        tiles.array.writeSlots(tiles.slots);
    }
};

const testing = std.testing;

test "from far off no tile is wanted; close up, the ones about the middle of the view, nearest first" {
    var buffer: [slices]u32 = undefined;
    const grid = [2]u32{ 60, 30 };
    const base = 360.0 / 16384.0;
    // A pixel of the screen covers three of the picture's.
    try testing.expectEqual(@as(usize, 0), wanted(.{ .lon = 10, .lat = 46, .degrees_per_pixel = base * 3, .size = .{ 1500, 1000 } }, grid, base, &buffer).len);

    // Over the Alps, 2 degrees of the globe across the screen: the tile
    // they are in (6 degrees a tile: column 31, row 7), and no more than
    // its neighbours.
    const alps = wanted(.{ .lon = 10, .lat = 46, .degrees_per_pixel = 2.0 / 1500.0, .size = .{ 1500, 1000 } }, grid, base, &buffer);
    try testing.expectEqual(@as(u32, 7 * 60 + 31), alps[0]);
    try testing.expect(alps.len <= 4);
}

test "a view across the 180th meridian wants tiles from both edges of the grid" {
    var buffer: [slices]u32 = undefined;
    const tiles = wanted(.{ .lon = 179.9, .lat = 0.5, .degrees_per_pixel = 10.0 / 1500.0, .size = .{ 1500, 1000 } }, .{ 60, 30 }, 360.0 / 16384.0, &buffer);
    try testing.expectEqual(@as(u32, 14 * 60 + 59), tiles[0]);
    var has_first_column = false;
    for (tiles) |tile| has_first_column = has_first_column or tile % 60 == 0;
    try testing.expect(has_first_column);
}

test "near a pole the view wants no more tiles than there are slices, the nearest ones" {
    var buffer: [slices]u32 = undefined;
    const tiles = wanted(.{ .lon = 3, .lat = 88, .degrees_per_pixel = 20.0 / 1500.0, .size = .{ 1500, 1000 } }, .{ 60, 30 }, 360.0 / 16384.0, &buffer);
    try testing.expectEqual(@as(usize, slices), tiles.len);
    // The first is in the top row, under the camera.
    try testing.expectEqual(@as(u32, 30), tiles[0]);
}

test "a tile of heights goes to the GPU as it is, with two smaller levels that average it" {
    const size = [2]u32{ 16, 16 };
    var heights: [16 * 16]u16 = undefined;
    for (&heights, 0..) |*height, i| height.* = @intCast(12000 + (i % 16) * 100);
    const bytes = try heightsAsLevels(testing.allocator, &heights, size);
    defer testing.allocator.free(bytes);
    try testing.expectEqual(@as(usize, (16 * 16 + 8 * 8 + 4 * 4) * 2), bytes.len);
    try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(&heights), bytes[0 .. 16 * 16 * 2]);
    // The second level's first pixel: the average of 12000 and 12100, twice.
    try testing.expectEqual(@as(u16, 12050), std.mem.readInt(u16, bytes[16 * 16 * 2 ..][0..2], .little));
}
