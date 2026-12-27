//! Packs the height map for the app: reads the 16-bit greyscale PNG that
//! tools/bake_heights.py writes, builds the mipmap chain of the heights and
//! the highest-ground chain, and writes them as assets/heights.bin in the
//! order the app reads them (src/heights_file.zig).
//!
//!   pack_heights <heights.png> <heights.bin>

const std = @import("std");
const heights_file = @import("heights_file");

const stb = @import("stb");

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

    const decoded = try stb.decode(u16, png, 1);
    defer decoded.deinit();
    const size = decoded.size;
    const bytes = try heights_file.packPixels(arena, decoded.pixels, size);
    try cwd.writeFile(init.io, .{ .sub_path = args[2], .data = bytes });
    std.debug.print("  wrote {s}: {d} by {d}, {d:.1} MB\n", .{ args[2], size[0], size[1], @as(f64, @floatFromInt(bytes.len)) / 1e6 });
}
