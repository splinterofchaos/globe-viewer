//! Packs the height map for the app: reads the 16-bit greyscale PNG that
//! tools/bake_heights.py writes, builds the mipmap chain of the heights and
//! the highest-ground chain, and writes them as assets/heights.bin in the
//! order the app reads them (src/heights_file.zig).
//!
//!   pack_heights <heights.png> <heights.bin>

const std = @import("std");
const heights_file = @import("heights_file");

extern fn stbi_load_16_from_memory(buffer: [*]const u8, len: c_int, x: *c_int, y: *c_int, channels_in_file: *c_int, desired_channels: c_int) ?[*]u16;
extern fn stbi_image_free(pixels: ?*anyopaque) void;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 3) {
        std.debug.print("usage: pack_heights <heights.png> <heights.bin>\n", .{});
        return error.BadArguments;
    }
    const cwd = std.Io.Dir.cwd();
    std.debug.print("packing the height map\n", .{});
    const png = try cwd.readFileAlloc(init.io, args[1], arena, .unlimited);

    var width: c_int = 0;
    var height: c_int = 0;
    var channels_in_file: c_int = 0;
    const decoded = stbi_load_16_from_memory(png.ptr, @intCast(png.len), &width, &height, &channels_in_file, 1) orelse return error.UnsupportedImage;
    defer stbi_image_free(decoded);
    const size = [2]u32{ @intCast(width), @intCast(height) };

    const bytes = try heights_file.packPixels(arena, decoded[0 .. @as(usize, size[0]) * size[1]], size);
    try cwd.writeFile(init.io, .{ .sub_path = args[2], .data = bytes });
    std.debug.print("  wrote {s}: {d} by {d}, {d:.1} MB\n", .{ args[2], size[0], size[1], @as(f64, @floatFromInt(bytes.len)) / 1e6 });
}
