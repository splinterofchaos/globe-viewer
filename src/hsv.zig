//! Colours as hue, saturation and value, which is how the menu's colour
//! picker lays them out. A colour proper is red, green and blue, each 0 to
//! 1, as sRGB (the numbers of a "#RRGGBB").

const std = @import("std");

/// Hue as a share of the way round the colour wheel from red (0 to 1),
/// saturation and value. The hue of a grey is 0, and so is the saturation
/// of black.
pub fn fromRgb(rgb: [3]f64) [3]f32 {
    const r: f32 = @floatCast(rgb[0]);
    const g: f32 = @floatCast(rgb[1]);
    const b: f32 = @floatCast(rgb[2]);
    const most = @max(r, g, b);
    const range = most - @min(r, g, b);
    if (range <= 0) return .{ 0, 0, most };
    const sixth = if (most == r) @mod((g - b) / range, 6) else if (most == g) (b - r) / range + 2 else (r - g) / range + 4;
    return .{ sixth / 6, range / most, most };
}

pub fn toRgb(hsv: [3]f32) [3]f64 {
    const sixth = @mod(hsv[0], 1) * 6;
    var rgb: [3]f64 = undefined;
    // Each channel is a trapezium of the hue, a third of the way round
    // from the last.
    for (&rgb, [_]f32{ 0, 4, 2 }) |*channel, offset| {
        const along = @mod(sixth + offset, 6);
        const pure = std.math.clamp(@abs(along - 3) - 1, 0, 1);
        channel.* = hsv[2] * (1 - hsv[1] * (1 - pure));
    }
    return rgb;
}

/// "#RRGGBB".
pub fn hex(buffer: *[7]u8, rgb: [3]f64) []const u8 {
    var bytes: [3]u8 = undefined;
    for (&bytes, rgb) |*byte, channel| byte.* = @intFromFloat(std.math.clamp(channel, 0, 1) * 255 + 0.5);
    return std.fmt.bufPrint(buffer, "#{X:0>2}{X:0>2}{X:0>2}", .{ bytes[0], bytes[1], bytes[2] }) catch unreachable;
}

test "the six corners of the colour wheel, and greys" {
    const corners = [_][3]f64{ .{ 1, 0, 0 }, .{ 1, 1, 0 }, .{ 0, 1, 0 }, .{ 0, 1, 1 }, .{ 0, 0, 1 }, .{ 1, 0, 1 } };
    for (corners, 0..) |corner, i| {
        const hsv = fromRgb(corner);
        try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(i)) / 6, hsv[0], 1e-6);
        try std.testing.expectEqual(@as(f32, 1), hsv[1]);
        try std.testing.expectEqual(@as(f32, 1), hsv[2]);
    }
    try std.testing.expectEqual([3]f32{ 0, 0, 0.5 }, fromRgb(.{ 0.5, 0.5, 0.5 }));
    try std.testing.expectEqual([3]f32{ 0, 0, 0 }, fromRgb(.{ 0, 0, 0 }));
}

test "a colour comes back from hue, saturation and value as it went" {
    const colours = [_][3]f64{ .{ 0.357, 0.29, 0.369 }, .{ 1, 1, 1 }, .{ 0.1, 0.9, 0.4 }, .{ 0.8, 0.2, 0.75 }, .{ 0, 0, 0 } };
    for (colours) |colour| {
        const back = toRgb(fromRgb(colour));
        for (colour, back) |was, is| try std.testing.expectApproxEqAbs(was, is, 1e-6);
    }
}

test "hex" {
    var buffer: [7]u8 = undefined;
    try std.testing.expectEqualStrings("#5B4A5E", hex(&buffer, .{ 91.0 / 255.0, 74.0 / 255.0, 94.0 / 255.0 }));
    try std.testing.expectEqualStrings("#FFFFFF", hex(&buffer, .{ 1, 1.5, 1 }));
}
