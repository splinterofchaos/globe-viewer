//! The lamp that lights the terrain: where it is, and how the menu's ball
//! moves it.
//!
//! The lamp is a point of light somewhere around the globe. Its place is
//! given as seen from the camera, not on the map: a direction out from the
//! globe's centre (x toward the right of the screen, y toward the top,
//! z toward the camera) and a height above the globe's surface. So the
//! light stays put on the screen while the globe turns under it.
//!
//! Straight under the lamp the light falls squarely on the ground; further
//! round the globe it falls more and more aslant, which is dimmer and
//! throws longer shadows; and past where the lamp sets below the horizon
//! there is only the ambient light. A lamp far away lights very nearly
//! half the globe, like the sun. A lamp close by lights a smaller cap.
//!
//! The shaders work the same light out for every pixel (`terrain_light` in
//! shaders.glsl); `brightness` here is the same rule, for drawing the
//! little ball in the menu.

const std = @import("std");
const math = @import("math.zig");
const Vec3 = math.Vec3;

/// Heights are in globe radii. The menu's height line runs between these
/// two, by equal ratios (halfway along it is their geometric mean).
pub const lowest: f64 = 0.1;
pub const highest: f64 = 100;

/// A direction as a unit vector. (A settings file can hold anything, even
/// no direction at all, which is taken as "toward the camera".)
pub fn normalized(v: Vec3) Vec3 {
    return if (math.length(v) < 1e-9) .{ 0, 0, 1 } else math.normalize(v);
}

/// Where the lamp is, in the camera's axes, with the globe's centre at
/// zero and its surface one unit away.
pub fn position(direction: Vec3, height: f64) Vec3 {
    return math.scale(normalized(direction), 1 + @max(height, 0));
}

/// Rolls the ball that the lamp stands on: `right` and `up` are how far
/// its near side is pushed across the screen, in radians. A lamp on the
/// near side moves with the push; one on the far side moves against it,
/// as on a real ball.
pub fn roll(direction: Vec3, right: f64, up: f64) Vec3 {
    const start = normalized(direction);
    // A push to the right turns the ball about its upright axis...
    const turned: Vec3 = .{
        start[0] * @cos(right) + start[2] * @sin(right),
        start[1],
        start[2] * @cos(right) - start[0] * @sin(right),
    };
    // ...and a push upward, about its level axis.
    return normalized(.{
        turned[0],
        turned[1] * @cos(up) + turned[2] * @sin(up),
        turned[2] * @cos(up) - turned[1] * @sin(up),
    });
}

/// The height for a place along the menu's height line: 0 is its bottom
/// (`lowest`), 1 its top (`highest`).
pub fn heightAlongLine(along: f64) f64 {
    return lowest * std.math.pow(f64, highest / lowest, std.math.clamp(along, 0, 1));
}

pub fn alongLineForHeight(height: f64) f64 {
    const clamped = std.math.clamp(height, lowest, highest);
    return @log(clamped / lowest) / @log(highest / lowest);
}

/// How brightly the lamp lights level ground at `place` (a point of the
/// unit globe, in the camera's axes): 1 straight under the lamp, falling
/// to `ambient` where the lamp is below the horizon. (`ambient` is one
/// minus the "Lighting intensity" setting.)
pub fn brightness(place: Vec3, direction: Vec3, height: f64, ambient: f64) f64 {
    const toward = normalized(position(direction, height) - place);
    return ambient + (1 - ambient) * @max(math.dot(place, toward), 0);
}

const testing = std.testing;

test "rolling the ball moves the lamp with the near side" {
    // A lamp facing the camera, pushed a quarter turn to the right, ends up
    // on the right-hand edge; pushed up instead, on the top edge.
    const front: Vec3 = .{ 0, 0, 1 };
    const right = roll(front, std.math.pi / 2.0, 0);
    try testing.expectApproxEqAbs(@as(f64, 1), right[0], 1e-9);
    const top = roll(front, 0, std.math.pi / 2.0);
    try testing.expectApproxEqAbs(@as(f64, 1), top[1], 1e-9);
    // A lamp on the far side moves the other way.
    const behind = roll(.{ 0, 0, -1 }, 0.1, 0);
    try testing.expect(behind[0] < 0);
    // However it is rolled, it stays on the ball.
    var d: Vec3 = .{ -0.5, 0.5, 0.7 };
    for (0..50) |i| {
        d = roll(d, 0.37, -0.21 * @as(f64, @floatFromInt(i % 3)));
        try testing.expectApproxEqAbs(@as(f64, 1), math.length(d), 1e-9);
    }
}

test "the height line and the light on level ground" {
    try testing.expectApproxEqAbs(lowest, heightAlongLine(0), 1e-12);
    try testing.expectApproxEqAbs(highest, heightAlongLine(1), 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0.3), alongLineForHeight(heightAlongLine(0.3)), 1e-9);

    const up: Vec3 = .{ 0, 0, 1 };
    // Straight under the lamp: full light. On the far side: ambient only.
    try testing.expectApproxEqAbs(@as(f64, 1), brightness(up, up, 5, 0.4), 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0.4), brightness(.{ 0, 0, -1 }, up, 5, 0.4), 1e-9);
    // A quarter of the way round, a far lamp still reaches a little; a
    // near one has set.
    const side: Vec3 = .{ 1, 0, 0 };
    try testing.expectApproxEqAbs(@as(f64, 0.4), brightness(side, up, 100, 0.4), 0.01);
    try testing.expect(brightness(.{ 0.7071, 0, 0.7071 }, up, 100, 0.4) > brightness(.{ 0.7071, 0, 0.7071 }, up, 0.1, 0.4));
}
