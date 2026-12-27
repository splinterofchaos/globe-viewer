//! stb_image, compiled from src/stb.c: decoding PNG and JPEG files.

const std = @import("std");

extern fn stbi_load_from_memory(buffer: [*]const u8, len: c_int, x: *c_int, y: *c_int, channels_in_file: *c_int, desired_channels: c_int) ?[*]u8;
extern fn stbi_load_16_from_memory(buffer: [*]const u8, len: c_int, x: *c_int, y: *c_int, channels_in_file: *c_int, desired_channels: c_int) ?[*]u16;
extern fn stbi_image_free(pixels: ?*anyopaque) void;

/// A decoded picture: rows from the top, some channels of `T` to a pixel.
pub fn Picture(comptime T: type) type {
    return struct {
        pixels: []const T,
        size: [2]u32,

        pub fn deinit(picture: @This()) void {
            stbi_image_free(@constCast(picture.pixels.ptr));
        }
    };
}

/// Decodes a PNG or JPEG to `channels` channels of 8 bits each (`u8`) or
/// of 16 (`u16`), whatever the file has.
pub fn decode(comptime T: type, file_bytes: []const u8, channels: u32) !Picture(T) {
    var width: c_int = 0;
    var height: c_int = 0;
    var channels_in_file: c_int = 0;
    const load = if (T == u8) stbi_load_from_memory else stbi_load_16_from_memory;
    const decoded = load(file_bytes.ptr, @intCast(file_bytes.len), &width, &height, &channels_in_file, @intCast(channels)) orelse
        return error.UnsupportedImage;
    const size = [2]u32{ @intCast(width), @intCast(height) };
    return .{ .pixels = decoded[0 .. @as(usize, size[0]) * size[1] * channels], .size = size };
}
