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
    return upload(u16, chain, .R16);
}

/// A chain of heights on its way to the GPU a band of rows at a time, over
/// many frames: handing hundreds of megabytes to the driver in one call
/// takes a tenth of a second, a stall in the middle of whatever is moving.
/// Only Direct3D is asked this way; elsewhere there is nothing to begin
/// (`begin` gives null, and `fromHeights` does the whole job at once).
/// Main thread only.
pub const HeightsUpload = struct {
    native: *anyopaque,
    context: *const anyopaque,
    chain: mipmap.Chain(u16),
    /// The level being copied, and how many of its rows have been.
    level: u32 = 0,
    row: u32 = 0,

    extern fn globe_d3d11_r16_texture(device: *const anyopaque, width: u32, height: u32, num_levels: u32) ?*anyopaque;
    extern fn globe_d3d11_write_rows(context: *const anyopaque, texture: *anyopaque, level: u32, y: u32, rows: u32, width: u32, pixels: [*]const u16) void;
    extern fn globe_d3d11_release(texture: *anyopaque) void;

    /// `direct3d` is sokol's device and its immediate context, both null
    /// with another backend. `chain` has to outlive the upload.
    pub fn begin(direct3d: anytype, chain: mipmap.Chain(u16)) ?HeightsUpload {
        if (builtin.os.tag != .windows) return null;
        const device = direct3d.device orelse return null;
        const context = direct3d.device_context orelse return null;
        const native = globe_d3d11_r16_texture(device, chain.size[0], chain.size[1], chain.num_levels) orelse return null;
        return .{ .native = native, .context = context, .chain = chain };
    }

    /// Copies some `bytes` more. True once the whole chain is copied.
    pub fn step(upload_: *HeightsUpload, bytes: usize) bool {
        var left = bytes;
        while (upload_.level < upload_.chain.num_levels) {
            const level = upload_.chain.level(upload_.level);
            const row_bytes = @as(usize, level.size[0]) * 2;
            const rows: u32 = @intCast(@min(@max(left / row_bytes, 1), level.size[1] - upload_.row));
            const from = level.pixels[@as(usize, upload_.row) * level.size[0] ..];
            globe_d3d11_write_rows(upload_.context, upload_.native, upload_.level, upload_.row, rows, level.size[0], from.ptr);
            upload_.row += rows;
            if (upload_.row == level.size[1]) {
                upload_.level += 1;
                upload_.row = 0;
            }
            left -|= rows * row_bytes;
            if (left == 0) break;
        }
        return upload_.level == upload_.chain.num_levels;
    }

    /// Gives the texture to sokol, which keeps it.
    pub fn toTexture(upload_: HeightsUpload) Texture {
        defer globe_d3d11_release(upload_.native);
        const image = sg.makeImage(.{
            .width = @intCast(upload_.chain.size[0]),
            .height = @intCast(upload_.chain.size[1]),
            .num_mipmaps = @intCast(upload_.chain.num_levels),
            .pixel_format = .R16,
            .d3d11_texture = upload_.native,
        });
        return .{
            .image = image,
            .view = sg.makeView(.{ .texture = .{ .image = image } }),
            .width = upload_.chain.size[0],
            .height = upload_.chain.size[1],
        };
    }
};
