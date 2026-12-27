//! The graticule: meridians and parallels at a fixed spacing, and the five
//! named circles of latitude (the equator, the Tropics of Cancer and
//! Capricorn, the Arctic and Antarctic Circles).
//!
//! It has no geometry. The fragment shaders that paint the globe's surface
//! (sphere, seabed and fill in shaders.glsl) lay it over their own pixels,
//! each working out its distance in degrees from the nearest line: a line
//! therefore lies on the terrain exactly, is hidden wherever the surface
//! is, has the same width in pixels at every altitude, and lies under the
//! borders and names that are drawn afterwards. This file turns the
//! settings into the parameters that the shaders' graticule block takes.

const std = @import("std");
const style = @import("style.zig");
const Settings = @import("settings.zig").Settings;

/// The parameters of the shaders' graticule block, but for the colours.
pub const Parameters = struct {
    /// x = degrees between the lines of the grid, y = their opacity,
    /// z = the obliquity of the ecliptic in degrees, w = the period of the
    /// named circles' dashes in degrees of arc.
    grid: [4]f32,
    /// x = the equator's width in grid-line widths; the opacity of y = the
    /// tropics, z = the polar circles (0 leaves one out); w = the width
    /// of those two in grid-line widths.
    named: [4]f32,
};

/// `degrees_per_pixel` is the arc that one framebuffer pixel spans on the
/// ground straight below the camera, and `dpi_scale` the framebuffer pixels
/// per logical pixel.
pub fn parameters(graticule: Settings.Graticule, degrees_per_pixel: f32, dpi_scale: f32) Parameters {
    const strength: f32 = @floatCast(std.math.clamp(graticule.strength, 0, 1));
    const named = @min(strength * style.named_circle_strength, 1);
    return .{
        .grid = .{
            graticule.spacing.degrees(),
            strength,
            style.obliquity_deg,
            style.named_circle_dash_period * dpi_scale * degrees_per_pixel,
        },
        .named = .{
            @floatCast(std.math.clamp(graticule.equator_size, 0, style.equator_size_max)),
            if (graticule.tropics) named else 0,
            if (graticule.polar_circles) named else 0,
            style.named_circle_width,
        },
    };
}

/// The opacity of the whole layer over seas and lakes, and over land: 0
/// where it is not drawn.
pub fn opacity(graticule: Settings.Graticule, over_land: bool) f32 {
    if (!graticule.show or graticule.strength <= 0) return 0;
    if (over_land) return if (graticule.over_land) style.graticule_over_land[3] else 0;
    return style.graticule[3];
}

/// The colours of the layer over seas and lakes, or over land. `lines`
/// has the opacity of the whole layer (see `opacity`); of `equator` only
/// the red, green and blue count.
pub fn colors(graticule: Settings.Graticule, over_land: bool) struct { lines: style.Color, equator: style.Color } {
    const designed = if (over_land) style.graticule_over_land else style.graticule;
    const lines = if (graticule.color) |chosen| narrow(chosen) else designed;
    const equator = if (graticule.equator_color) |chosen| narrow(chosen) else lines;
    return .{ .lines = style.withAlpha(lines, opacity(graticule, over_land)), .equator = equator };
}

fn narrow(rgb: [3]f64) style.Color {
    return .{ @floatCast(rgb[0]), @floatCast(rgb[1]), @floatCast(rgb[2]), 1 };
}

test "the named circles' latitudes come from the obliquity" {
    try std.testing.expectApproxEqAbs(@as(f32, 23.4393), style.tropic_latitude_deg, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 66.5607), style.polar_circle_latitude_deg, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 90), style.tropic_latitude_deg + style.polar_circle_latitude_deg, 1e-5);
    try std.testing.expectEqual(style.obliquity_deg, parameters(.{}, 0.1, 1).grid[2]);
}

test "each spacing divides the globe into whole cells" {
    inline for (@typeInfo(Settings.Graticule.Spacing).@"enum".fields) |field| {
        const spacing: Settings.Graticule.Spacing = @enumFromInt(field.value);
        const degrees = spacing.degrees();
        // The equator and the prime meridian are lines of every grid, and
        // so are the poles and the antimeridian.
        try std.testing.expectEqual(@as(f32, 0), @rem(90, degrees));
        try std.testing.expectEqual(degrees, parameters(.{ .spacing = spacing }, 0.1, 1).grid[0]);
    }
}

test "the dashed circles are switched singly and are more opaque than the grid" {
    const all = parameters(.{ .strength = 0.3, .tropics = true, .polar_circles = true }, 0.1, 1);
    try std.testing.expectApproxEqAbs(@as(f32, 0.3), all.grid[1], 1e-6);
    for (all.named[1..3]) |circle| try std.testing.expectApproxEqAbs(0.3 * style.named_circle_strength, circle, 1e-6);

    const tropics_only = parameters(.{ .tropics = true }, 0.1, 1);
    try std.testing.expect(tropics_only.named[1] > 0);
    try std.testing.expectEqual(@as(f32, 0), tropics_only.named[2]);

    // No line is more than opaque, whatever the settings file says.
    const strongest = parameters(.{ .strength = 7, .tropics = true }, 0.1, 1);
    try std.testing.expectEqual(@as(f32, 1), strongest.grid[1]);
    try std.testing.expectEqual(@as(f32, 1), strongest.named[1]);
}

test "the equator is a line of the grid until it is given a size or a colour" {
    try std.testing.expectEqual(@as(f32, 1), parameters(.{ .equator_size = 1 }, 0.1, 1).named[0]);
    try std.testing.expectEqual(@as(f32, 3), parameters(.{ .equator_size = 3 }, 0.1, 1).named[0]);
    try std.testing.expectEqual(@as(f32, style.equator_size_max), parameters(.{ .equator_size = 99 }, 0.1, 1).named[0]);

    // The designed colours differ over water and land, and the equator has the grid's.
    inline for (.{ false, true }) |over_land| {
        const designed = colors(.{ .show = true, .over_land = true, .strength = 0.5, .equator_color = null }, over_land);
        const of_style = if (over_land) style.graticule_over_land else style.graticule;
        try std.testing.expectEqual(of_style, designed.lines);
        try std.testing.expectEqual(of_style[0..3].*, designed.equator[0..3].*);
    }
    const red = colors(.{ .show = true, .strength = 0.5, .equator_color = .{ 1, 0, 0 } }, false);
    try std.testing.expectEqual(style.graticule, red.lines);
    try std.testing.expectEqual([3]f32{ 1, 0, 0 }, red.equator[0..3].*);
    const green = colors(.{ .show = true, .strength = 0.5, .color = .{ 0, 1, 0 }, .equator_color = null, .over_land = true }, true);
    try std.testing.expectEqual([4]f32{ 0, 1, 0, style.graticule_over_land[3] }, green.lines);
    try std.testing.expectEqual([3]f32{ 0, 1, 0 }, green.equator[0..3].*);
}

test "the dash period is a length on screen" {
    // Twice the arc to a pixel, or twice the pixels to a logical pixel:
    // twice the arc to a dash.
    const near = parameters(.{}, 0.01, 1).grid[3];
    try std.testing.expectApproxEqAbs(style.named_circle_dash_period * 0.01, near, 1e-6);
    try std.testing.expectApproxEqAbs(2 * near, parameters(.{}, 0.02, 1).grid[3], 1e-6);
    try std.testing.expectApproxEqAbs(2 * near, parameters(.{}, 0.01, 2).grid[3], 1e-6);
}

test "the layer is drawn where its switches say" {
    try std.testing.expectEqual(style.graticule[3], opacity(.{ .show = true, .over_land = false, .strength = 0.5 }, false));
    try std.testing.expectEqual(@as(f32, 0), opacity(.{ .show = true, .over_land = false, .strength = 0.5 }, true));
    try std.testing.expectEqual(style.graticule_over_land[3], opacity(.{ .show = true, .over_land = true, .strength = 0.5 }, true));
    try std.testing.expectEqual(@as(f32, 0), opacity(.{ .show = false, .over_land = true }, true));
    try std.testing.expectEqual(@as(f32, 0), opacity(.{ .show = false, .over_land = false }, false));
    try std.testing.expectEqual(@as(f32, 0), opacity(.{ .show = true, .over_land = false, .strength = 0 }, false));
}
