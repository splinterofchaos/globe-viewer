//! The app's icon for its window: static_assets/icon.png, which the build
//! also links into the program's file for Windows to show (build.zig), at
//! the sizes a title bar, a taskbar and a window switcher ask for.

const std = @import("std");
const sokol = @import("sokol");
const stb = @import("stb.zig");

/// Each size is the one before it over a whole number, so that a pixel of
/// it is the mean of a square of the picture's pixels.
const sizes = [_]u32{ 256, 64, 32, 16 };

/// The icon as sokol takes it, or sokol's own if the picture is not one of
/// 256 pixels square. The pixels are allocated from `arena` and have to
/// outlive the window.
pub fn desc(arena: std.mem.Allocator) sokol.app.IconDesc {
    return load(arena) catch .{ .sokol_default = true };
}

fn load(arena: std.mem.Allocator) !sokol.app.IconDesc {
    const picture = try stb.decode(u8, @embedFile("icon_png"), 4);
    defer picture.deinit();
    if (picture.size[0] != sizes[0] or picture.size[1] != sizes[0]) return error.UnsupportedImage;

    var icon: sokol.app.IconDesc = .{};
    for (sizes, 0..) |size, index| {
        const pixels = try arena.alloc(u8, size * size * 4);
        const step = sizes[0] / size;
        for (0..size) |y| for (0..size) |x| {
            // Colour is weighted by coverage, so that the transparent
            // pixels round the picture do not darken its edge.
            var sum: [4]u32 = @splat(0);
            for (0..step) |dy| for (0..step) |dx| {
                const from = picture.pixels[((y * step + dy) * sizes[0] + x * step + dx) * 4 ..][0..4];
                for (0..3) |channel| sum[channel] += @as(u32, from[channel]) * from[3];
                sum[3] += from[3];
            };
            const to = pixels[(y * size + x) * 4 ..][0..4];
            for (0..3) |channel| to[channel] = if (sum[3] == 0) 0 else @intCast(sum[channel] / sum[3]);
            to[3] = @intCast(sum[3] / (step * step));
        };
        icon.images[index] = .{ .width = @intCast(size), .height = @intCast(size), .pixels = .{ .ptr = pixels.ptr, .size = pixels.len } };
    }
    return icon;
}
