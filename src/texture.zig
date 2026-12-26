//! Loading image files into mipmapped GPU textures: map pictures, font
//! atlases, and the height map.

const std = @import("std");
const sg = @import("sokol").gfx;
const highest_ground = @import("highest_ground.zig");
const mipmap = @import("mipmap.zig");
const Allocator = std.mem.Allocator;

// stb_image, compiled from src/stb.c
extern fn stbi_load_from_memory(buffer: [*]const u8, len: c_int, x: *c_int, y: *c_int, channels_in_file: *c_int, desired_channels: c_int) ?[*]u8;
extern fn stbi_load_16_from_memory(buffer: [*]const u8, len: c_int, x: *c_int, y: *c_int, channels_in_file: *c_int, desired_channels: c_int) ?[*]u16;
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

/// The two textures made from the height map.
pub const HeightTextures = struct {
    /// Land heights and sea depths.
    heights: Texture,
    /// The highest ground round about each place; see highest_ground.zig.
    highest_ground: Texture,
};

/// A decoded height map with its mipmap chain, ready to upload. Decoding is
/// kept apart from uploading because it is slow enough (a second or two)
/// to be worth doing on another thread, while the GPU may only be talked
/// to from the main one.
pub const Heights = struct {
    chain: mipmap.Chain(u16),
    /// The highest ground round about each place, for cast shadows; see
    /// highest_ground.zig. It is made from mip level `highest_first_level`
    /// of the heights, the finest that shadows are worked out from.
    highest: mipmap.Chain(u16),

    /// Matches HIGHEST_FIRST_LEVEL in shaders.glsl.
    pub const highest_first_level = 3;

    /// Decodes a 16-bit greyscale PNG. Safe to call from any thread.
    pub fn decode(gpa: Allocator, file_bytes: []const u8) !Heights {
        var width: c_int = 0;
        var height: c_int = 0;
        var channels_in_file: c_int = 0;
        const decoded = stbi_load_16_from_memory(file_bytes.ptr, @intCast(file_bytes.len), &width, &height, &channels_in_file, 1) orelse
            return error.UnsupportedImage;
        defer stbi_image_free(decoded);
        const size = [2]u32{ @intCast(width), @intCast(height) };

        const chain = try mipmap.build(u16, 1, gpa, decoded[0 .. @as(usize, size[0]) * size[1]], size, .average);
        errdefer chain.deinit(gpa);
        // A height map too small to have that level is of no use anyway.
        if (chain.num_levels <= highest_first_level) return error.HeightMapTooSmall;
        const start = chain.level(highest_first_level);
        return .{ .chain = chain, .highest = try highest_ground.build(gpa, start.pixels, start.size) };
    }

    /// Main thread only.
    pub fn toTextures(heights: Heights) HeightTextures {
        return .{
            .heights = upload(u16, heights.chain, .R16),
            .highest_ground = upload(u16, heights.highest, .R16),
        };
    }

    pub fn deinit(heights: Heights, gpa: Allocator) void {
        heights.chain.deinit(gpa);
        heights.highest.deinit(gpa);
    }
};
