//! Loading image files into mipmapped GPU textures: map pictures, font
//! atlases, and the height map.

const std = @import("std");
const builtin = @import("builtin");
const sg = @import("sokol").gfx;
const highest_ground = @import("highest_ground.zig");
const mipmap = @import("mipmap.zig");
const Allocator = std.mem.Allocator;

// stb_image, compiled from src/stb.c
extern fn stbi_load_from_memory(buffer: [*]const u8, len: c_int, x: *c_int, y: *c_int, channels_in_file: *c_int, desired_channels: c_int) ?[*]u8;
extern fn stbi_image_free(pixels: ?*anyopaque) void;

pub const Texture = struct {
    image: sg.Image,
    view: sg.View,
    width: u32,
    height: u32,

    pub fn deinit(texture: Texture) void {
        sg.destroyView(texture.view);
        sg.destroyImage(texture.image);
    }
};

pub const Format = enum(u8) {
    /// One byte per pixel, read by shaders from the red channel.
    gray = 1,
    rgba = 4,
};

/// Decodes a PNG or JPEG and uploads it with a full mipmap chain. Images
/// larger than the GPU's limit are scaled down to fit.
pub fn fromFileBytes(gpa: Allocator, file_bytes: []const u8, format: Format) !Texture {
    const channels = @intFromEnum(format);
    var width: c_int = 0;
    var height: c_int = 0;
    var channels_in_file: c_int = 0;
    const decoded = stbi_load_from_memory(file_bytes.ptr, @intCast(file_bytes.len), &width, &height, &channels_in_file, channels) orelse
        return error.UnsupportedImage;
    defer stbi_image_free(decoded);

    var size = [2]u32{ @intCast(width), @intCast(height) };
    var pixels: []const u8 = decoded[0 .. @as(usize, size[0]) * size[1] * channels];

    const limit: u32 = @intCast(@min(sg.queryLimits().max_image_size_2d, 16384));
    var shrunk: ?[]u8 = null;
    defer if (shrunk) |s| gpa.free(s);
    if (size[0] > limit or size[1] > limit) {
        const factor = @as(f64, @floatFromInt(limit)) / @as(f64, @floatFromInt(@max(size[0], size[1])));
        const new_size = [2]u32{
            @max(1, @as(u32, @intFromFloat(@as(f64, @floatFromInt(size[0])) * factor))),
            @max(1, @as(u32, @intFromFloat(@as(f64, @floatFromInt(size[1])) * factor))),
        };
        shrunk = try resize(gpa, pixels, size, new_size, channels);
        pixels = shrunk.?;
        size = new_size;
    }
    return fromPixels(gpa, pixels, size, format);
}

/// A decoded picture: RGBA with straight alpha, rows from the top.
pub const Pixels = struct {
    rgba: []u8,
    size: [2]u32,

    pub fn deinit(pixels: Pixels, gpa: Allocator) void {
        gpa.free(pixels.rgba);
    }
};

/// Decodes a PNG or JPEG without uploading it.
pub fn decode(gpa: Allocator, file_bytes: []const u8) !Pixels {
    var width: c_int = 0;
    var height: c_int = 0;
    var channels_in_file: c_int = 0;
    const decoded = stbi_load_from_memory(file_bytes.ptr, @intCast(file_bytes.len), &width, &height, &channels_in_file, 4) orelse
        return error.UnsupportedImage;
    defer stbi_image_free(decoded);
    const size = [2]u32{ @intCast(width), @intCast(height) };
    return .{ .rgba = try gpa.dupe(u8, decoded[0 .. @as(usize, size[0]) * size[1] * 4]), .size = size };
}

/// Uploads pixels with a full mipmap chain.
pub fn fromPixels(gpa: Allocator, pixels: []const u8, size: [2]u32, format: Format) !Texture {
    const chain = switch (format) {
        inline else => |known| try mipmap.build(u8, @intFromEnum(known), gpa, pixels, size, .average),
    };
    defer chain.deinit(gpa);
    return upload(u8, chain, if (format == .gray) .R8 else .RGBA8);
}

fn upload(comptime T: type, chain: mipmap.Chain(T), pixel_format: sg.PixelFormat) Texture {
    const image = sg.makeImage(.{
        .width = @intCast(chain.size[0]),
        .height = @intCast(chain.size[1]),
        .num_mipmaps = @intCast(chain.num_levels),
        .pixel_format = pixel_format,
        .data = sg.asRange(chain.pixels),
    });
    return .{
        .image = image,
        .view = sg.makeView(.{ .texture = .{ .image = image } }),
        .width = chain.size[0],
        .height = chain.size[1],
    };
}

/// Scales an image down by averaging the source pixels under each destination pixel.
fn resize(gpa: Allocator, source: []const u8, source_size: [2]u32, dest_size: [2]u32, channels: usize) ![]u8 {
    const dest = try gpa.alloc(u8, @as(usize, dest_size[0]) * dest_size[1] * channels);
    for (0..dest_size[1]) |y| {
        const y0 = y * source_size[1] / dest_size[1];
        const y1 = @max(y0 + 1, (y + 1) * source_size[1] / dest_size[1]);
        for (0..dest_size[0]) |x| {
            const x0 = x * source_size[0] / dest_size[0];
            const x1 = @max(x0 + 1, (x + 1) * source_size[0] / dest_size[0]);
            var sum = [4]u32{ 0, 0, 0, 0 };
            for (y0..y1) |sy| {
                for (x0..x1) |sx| {
                    const pixel = source[(sy * source_size[0] + sx) * channels ..][0..channels];
                    for (sum[0..channels], pixel) |*s, value| s.* += value;
                }
            }
            const count: u32 = @intCast((y1 - y0) * (x1 - x0));
            for (0..channels) |channel| dest[(y * dest_size[0] + x) * channels + channel] = @intCast((sum[channel] + count / 2) / count);
        }
    }
    return dest;
}

/// The two textures made from the height map (heights_file.zig).
pub const HeightTextures = struct {
    /// Land heights and sea depths.
    heights: Texture,
    /// The highest ground round about each place; see highest_ground.zig.
    highest_ground: Texture,
    /// How many of the height map's finest levels `heights` is without:
    /// its level 0 is the map's level `missing_levels`. Not 0 while only
    /// the coarse part of the file has been read.
    missing_levels: u32 = 0,
};

/// A chain of heights as a texture. Main thread only.
pub fn fromHeights(chain: mipmap.Chain(u16)) Texture {
    return fromPyramid(.of(chain));
}

/// A whole pyramid as a texture, at once. Main thread only.
pub fn fromPyramid(pyramid: mipmap.Pyramid) Texture {
    return adopt(pyramid, sg.makeImage(.{
        .width = @intCast(pyramid.size[0]),
        .height = @intCast(pyramid.size[1]),
        .num_mipmaps = @intCast(pyramid.num_levels),
        .pixel_format = pixelFormat(pyramid.format),
        .data = sg.asRange(pyramid.bytes),
    }));
}

/// An array texture of one white pixel, for a shader that has to be given
/// one. Main thread only.
pub fn blankArray() Texture {
    const image = sg.makeImage(.{
        .type = .ARRAY,
        .width = 1,
        .height = 1,
        .num_slices = 1,
        .pixel_format = .RGBA8,
        .data = sg.asRange(&[4]u8{ 255, 255, 255, 255 }),
    });
    return .{ .image = image, .view = sg.makeView(.{ .texture = .{ .image = image } }), .width = 1, .height = 1 };
}

fn pixelFormat(format: mipmap.Pyramid.Format) sg.PixelFormat {
    return switch (format) {
        .r16 => .R16,
        .bc1 => .BC1_RGBA,
    };
}

fn adopt(pyramid: mipmap.Pyramid, image: sg.Image) Texture {
    return .{
        .image = image,
        .view = sg.makeView(.{ .texture = .{ .image = image } }),
        .width = pyramid.size[0],
        .height = pyramid.size[1],
    };
}

extern fn globe_d3d11_texture(device: *const anyopaque, format: u32, width: u32, height: u32, num_levels: u32, slices: u32) ?*anyopaque;
extern fn globe_d3d11_write_rows(context: *const anyopaque, texture: *anyopaque, subresource: u32, top: u32, bottom: u32, width: u32, data: [*]const u8, pitch: u32) void;
extern fn globe_d3d11_release(texture: *anyopaque) void;

fn dxgiFormat(format: mipmap.Pyramid.Format) u32 {
    return switch (format) {
        .r16 => 56, // DXGI_FORMAT_R16_UNORM
        .bc1 => 71, // DXGI_FORMAT_BC1_UNORM
    };
}

/// An array of textures of one size that are written one at a time while
/// the array is in use: the tiles of satellite_tiles.zig, and the small
/// texture that says which tile is where. Only Direct3D is asked this
/// way; elsewhere `init` gives null. Main thread only.
pub const TileArray = struct {
    native: *anyopaque,
    native_slots: *anyopaque,
    context: *const anyopaque,
    /// The tiles: `slices` textures of `format`, `num_levels` levels each.
    tiles: Texture,
    /// One byte for each tile of the grid: 0, or one more than the slice
    /// the tile is in.
    slots: Texture,
    num_levels: u32,
    grid: [2]u32,
    /// How many pixels on each side of a tile are a gutter (see
    /// satellite_tiles.zig).
    gutter: u32,

    pub fn init(direct3d: anytype, format: mipmap.Pyramid.Format, size: [2]u32, num_levels: u32, slices: u32, grid: [2]u32, gutter: u32) ?TileArray {
        if (builtin.os.tag != .windows) return null;
        const device = direct3d.device orelse return null;
        const context = direct3d.device_context orelse return null;
        const native = globe_d3d11_texture(device, dxgiFormat(format), size[0], size[1], num_levels, slices) orelse return null;
        const native_slots = globe_d3d11_texture(device, 61, grid[0], grid[1], 1, 1) orelse { // DXGI_FORMAT_R8_UNORM
            globe_d3d11_release(native);
            return null;
        };
        const tiles = sg.makeImage(.{
            .type = .ARRAY,
            .width = @intCast(size[0]),
            .height = @intCast(size[1]),
            .num_slices = @intCast(slices),
            .num_mipmaps = @intCast(num_levels),
            .pixel_format = pixelFormat(format),
            .d3d11_texture = native,
        });
        const slots = sg.makeImage(.{
            .width = @intCast(grid[0]),
            .height = @intCast(grid[1]),
            .pixel_format = .R8,
            .d3d11_texture = native_slots,
        });
        return .{
            .native = native,
            .native_slots = native_slots,
            .context = context,
            .tiles = .{ .image = tiles, .view = sg.makeView(.{ .texture = .{ .image = tiles } }), .width = size[0], .height = size[1] },
            .slots = .{ .image = slots, .view = sg.makeView(.{ .texture = .{ .image = slots } }), .width = grid[0], .height = grid[1] },
            .num_levels = num_levels,
            .grid = grid,
            .gutter = gutter,
        };
    }

    pub fn deinit(array: TileArray) void {
        array.tiles.deinit();
        array.slots.deinit();
        globe_d3d11_release(array.native);
        globe_d3d11_release(array.native_slots);
    }

    /// Puts a tile, every level of it, in a slice.
    pub fn write(array: TileArray, slice: u32, pyramid: mipmap.Pyramid) void {
        std.debug.assert(pyramid.num_levels == array.num_levels);
        for (0..array.num_levels) |index| {
            const level = pyramid.level(@intCast(index));
            const subresource: u32 = @intCast(index + slice * array.num_levels);
            globe_d3d11_write_rows(array.context, array.native, subresource, 0, level.size[1], level.size[0], level.bytes.ptr, @intCast(pyramid.format.pitch(level.size[0])));
        }
    }

    /// Replaces the slots: a byte for each tile of the grid, row by row.
    pub fn writeSlots(array: TileArray, slots: []const u8) void {
        std.debug.assert(slots.len == array.grid[0] * array.grid[1]);
        globe_d3d11_write_rows(array.context, array.native_slots, 0, 0, array.grid[1], array.grid[0], slots.ptr, array.grid[0]);
    }
};

/// A pyramid on its way to the GPU a band of rows at a time, over many
/// frames: handing hundreds of megabytes to the driver in one call takes a
/// tenth of a second, a stall in the middle of whatever is moving. Only
/// Direct3D is asked this way; elsewhere there is nothing to begin (`begin`
/// gives null, and `fromPyramid` does the whole job at once).
/// Main thread only.
pub const Upload = struct {
    native: *anyopaque,
    context: *const anyopaque,
    pyramid: mipmap.Pyramid,
    /// The level being copied, and how many of its bands have been.
    level: u32 = 0,
    band: u32 = 0,

    /// `direct3d` is sokol's device and its immediate context, both null
    /// with another backend. The pyramid's bytes have to outlive the upload.
    pub fn begin(direct3d: anytype, pyramid: mipmap.Pyramid) ?Upload {
        if (builtin.os.tag != .windows) return null;
        const device = direct3d.device orelse return null;
        const context = direct3d.device_context orelse return null;
        const native = globe_d3d11_texture(device, dxgiFormat(pyramid.format), pyramid.size[0], pyramid.size[1], pyramid.num_levels, 1) orelse return null;
        return .{ .native = native, .context = context, .pyramid = pyramid };
    }

    /// Copies some `bytes` more. True once the whole pyramid is copied.
    pub fn step(upload_: *Upload, bytes: usize) bool {
        const format = upload_.pyramid.format;
        const band_height = format.bandHeight();
        var left = bytes;
        while (upload_.level < upload_.pyramid.num_levels) {
            const level = upload_.pyramid.level(upload_.level);
            const pitch = format.pitch(level.size[0]);
            const num_bands = (level.size[1] + band_height - 1) / band_height;
            const bands: u32 = @intCast(@min(@max(left / pitch, 1), num_bands - upload_.band));
            const top = upload_.band * band_height;
            // A level smaller than a block is written as the size it is.
            const bottom = @min((upload_.band + bands) * band_height, level.size[1]);
            globe_d3d11_write_rows(upload_.context, upload_.native, upload_.level, top, bottom, level.size[0], level.bytes[upload_.band * pitch ..].ptr, @intCast(pitch));
            upload_.band += bands;
            if (upload_.band == num_bands) {
                upload_.level += 1;
                upload_.band = 0;
            }
            left -|= bands * pitch;
            if (left == 0) break;
        }
        return upload_.level == upload_.pyramid.num_levels;
    }

    /// Gives the texture to sokol, which keeps it.
    pub fn toTexture(upload_: Upload) Texture {
        defer globe_d3d11_release(upload_.native);
        return adopt(upload_.pyramid, sg.makeImage(.{
            .width = @intCast(upload_.pyramid.size[0]),
            .height = @intCast(upload_.pyramid.size[1]),
            .num_mipmaps = @intCast(upload_.pyramid.num_levels),
            .pixel_format = pixelFormat(upload_.pyramid.format),
            .d3d11_texture = upload_.native,
        }));
    }
};
