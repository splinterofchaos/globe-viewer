//! Packs the satellite picture for the app: reads the PNG that
//! tools/bake_satellite.py writes, builds its mipmap chain, compresses
//! every level to BC1 and writes assets/satellite.bin in the order the app
//! reads it (src/satellite_file.zig).
//!
//!   pack_satellite <satellite.png> <satellite.bin>

const std = @import("std");
const satellite_file = @import("satellite_file");

const stb = @import("stb");

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 3) {
        std.debug.print("usage: pack_satellite <satellite.png> <satellite.bin>\n", .{});
        return error.BadArguments;
    }
    const cwd = std.Io.Dir.cwd();
    std.debug.print("packing the satellite picture\n", .{});
    const png = try cwd.readFileAlloc(init.io, args[1], arena, .unlimited);

    const decoded = try stb.decode(u8, png, 4);
    defer decoded.deinit();
    const size = decoded.size;
    const bytes = try satellite_file.pack(arena, decoded.pixels, size);
    try cwd.writeFile(init.io, .{ .sub_path = args[2], .data = bytes });
    std.debug.print("  wrote {s}: {d} by {d}, {d:.1} MB\n", .{ args[2], size[0], size[1], @as(f64, @floatFromInt(bytes.len)) / 1e6 });
}
