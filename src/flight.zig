//! The camera's flight to a place that was searched for.
//!
//! `framing` works out where the camera has to be to show the place, and a
//! `Flight` is the smooth move there from wherever it is now.
//!
//! The standard treatment of that move is van Wijk, J.J., and Nuij, W.A.A.
//! (2003). Smooth and efficient zooming and panning. IEEE Symposium on
//! Information Visualization. https://doi.org/10.1109/INFVIS.2003.1249004
//! Read for the problem; `Flight` is not their optimal path.

const std = @import("std");
const math = @import("math.zig");
const camera_zig = @import("camera.zig");
const Camera = camera_zig.Camera;
const Vec3 = math.Vec3;

/// The nearest view that holds every one of `points` (on the unit sphere)
/// inside the middle of the window: `fill` is the share of the window's
/// width and height they may reach across, and `middle` is roughly where
/// they are.
pub fn framing(points: []const Vec3, middle: Vec3, aspect: f64, fill: f64) Camera {
    var camera = above(middle);

    // The middle of a place's area is seldom the middle of the room it
    // takes up in a view (Norway is mostly in its south, and reaches a
    // long way north-east). So move over the middle of what is seen, as it
    // is seen flat from above; a few rounds, because moving changes the view.
    for (0..3) |_| {
        const axes = camera.frame();
        var low: [2]f64 = @splat(std.math.inf(f64));
        var high: [2]f64 = @splat(-std.math.inf(f64));
        for (points) |point| {
            if (math.dot(point, axes.back) <= 0) continue; // round the back of the globe
            const seen = [2]f64{ math.dot(point, axes.right), math.dot(point, axes.up) };
            for (&low, &high, seen) |*l, *h, value| {
                l.* = @min(l.*, value);
                h.* = @max(h.*, value);
            }
        }
        if (low[0] > high[0]) break;
        const x = (low[0] + high[0]) / 2;
        const y = (low[1] + high[1]) / 2;
        camera = above(axes.toWorld(.{ x, y, @sqrt(@max(1 - x * x - y * y, 0)) }));
    }

    // How far to stand back. Seen from `distance`, a point that is x to
    // the right of the middle and z toward the camera appears
    // x / (distance - z) to the right, as the tangent of an angle; that
    // may be no more than the window's half-width, cut down by `fill`.
    const most_up = @tan(Camera.fov_y / 2) * fill;
    const most_right = most_up * aspect;
    const axes = camera.frame();
    var distance: f64 = Camera.min_distance;
    for (points) |point| {
        const x = math.dot(point, axes.right);
        const y = math.dot(point, axes.up);
        const z = math.dot(point, axes.back);
        // A point can only be seen at all from further than 1/z away:
        // nearer, it is over the horizon. One round the back never can be,
        // and the most of the place is in view from as far away as possible.
        const over_the_horizon = if (z > 1 / Camera.max_distance) 1 / z else Camera.max_distance;
        distance = @max(distance, z + @abs(x) / most_right, z + @abs(y) / most_up, over_the_horizon);
    }
    camera.distance = @min(distance, Camera.max_distance);
    return camera;
}

/// A camera straight above a point of the globe (or as near to that as it
/// gets to a pole).
pub fn above(point: Vec3) Camera {
    return .{
        .lon = std.math.atan2(point[0], point[2]),
        .lat = std.math.clamp(std.math.asin(std.math.clamp(point[1], -1, 1)), -Camera.max_lat, Camera.max_lat),
    };
}

/// Where the flight that opens the app starts for it to end at `to`: far
/// enough off that the globe is a few pixels in the window, and a quarter turn to
/// the east, so that the globe grows while it turns the way the Earth does.
pub fn approach(to: Camera) Camera {
    return .{ .lon = camera_zig.wrapAngle(to.lon + std.math.pi / 2.0), .lat = to.lat, .distance = approach_distance, .tilt = to.tilt, .heading = to.heading };
}

/// `Flight.turn_power` for that flight: between a constant friction's
/// abrupt stop and the zoom's own, softer one.
pub const approach_turn_power: f64 = 2.5;

/// In globe radii from its centre, from where the globe is some three
/// pixels across in a window 800 pixels high.
pub const approach_distance: f64 = 800;

/// A smooth move of the camera from one view to another.
///
/// Longitude and latitude each change steadily, the short way round, which
/// for a camera that keeps north up is the globe turning about its axis
/// while it tips toward or away from the viewer. The altitude changes
/// steadily too, as zooming goes (that is, in its logarithm), with a climb
/// in the middle of a long flight to show the ground that is crossed. All
/// of it starts and stops gently.
pub const Flight = struct {
    from: Camera,
    to: Camera,
    /// How long it takes, and how much of that has passed, in seconds.
    duration: f64,
    elapsed: f64 = 0,
    /// How much higher the camera is half-way than it would be without a
    /// climb, in the logarithm of its altitude.
    extra_height: f64,
    easing: Easing = .in_and_out,
    /// The turn about the globe's axis, if it does not go with the time as
    /// the rest of the flight does: it slows all the way to a stop, with
    /// what is left of it falling as this power of the time that is left.
    /// 2 is what a constant friction does to something spinning, which
    /// stops abruptly; 3 is `Easing.out`.
    turn_power: ?f64 = null,
    /// Whole turns of the globe about its axis on the way, besides the
    /// short way round from one longitude to the other, and the same way.
    turns: f64 = 0,

    /// How the flight's progress goes with its time.
    pub const Easing = enum {
        /// Starts slowly, is fastest half-way and slows to a stop
        /// (smoothstep): a move from one view at rest to another.
        in_and_out,
        /// Is fastest at the start and slows all the way to a stop (a
        /// cubic ease-out): an arrival. As the altitude changes in its
        /// logarithm, the globe grows by the greatest factor at first and
        /// spends most of the time settling into the view.
        out,
    };

    /// `climb` is how high a flight goes for its length: the camera rises
    /// toward `climb` globe radii for every radian it travels round the
    /// globe, if neither end of the flight is that high already.
    pub fn begin(from: Camera, to: Camera, duration: f64, climb: f64) Flight {
        const way = std.math.acos(std.math.clamp(math.dot(from.frame().back, to.frame().back), -1, 1));
        const higher_end = @max(from.altitude(), to.altitude());
        return .{
            .from = from,
            .to = to,
            .duration = duration,
            .extra_height = @log(@max(climb * way, higher_end) / higher_end),
        };
    }

    pub fn isOver(flight: Flight) bool {
        return flight.elapsed >= flight.duration;
    }

    /// Lets `dt` seconds pass and returns where the camera now is.
    pub fn advance(flight: *Flight, dt: f64) Camera {
        flight.elapsed += dt;
        return flight.at(if (flight.isOver()) 1 else flight.elapsed / flight.duration);
    }

    /// The view when `progress` of the flight's time has passed (0..1).
    pub fn at(flight: Flight, progress: f64) Camera {
        const done = doneAt(flight.easing, progress);
        const turn_done = flight.turnDoneAt(progress);
        const from = flight.from;
        const to = flight.to;
        const log_from = @log(from.altitude());
        const log_to = @log(to.altitude());
        // 4 x done x (1 - done) is an arch: 0 at both ends and 1 half-way.
        const log_altitude = log_from + (log_to - log_from) * done + flight.extra_height * 4 * done * (1 - done);
        return .{
            .lon = camera_zig.wrapAngle(from.lon + flight.longitudeWay() * turn_done),
            .lat = from.lat + (to.lat - from.lat) * done,
            .distance = 1 + @exp(log_altitude),
            .tilt = from.tilt + (to.tilt - from.tilt) * done,
            .heading = from.heading + camera_zig.wrapAngle(to.heading - from.heading) * done,
        };
    }

    /// How far the camera's longitude goes between two moments of the
    /// flight, in radians: more than half-way round, if it turns that far.
    pub fn turned(flight: Flight, from_progress: f64, to_progress: f64) f64 {
        return flight.longitudeWay() * (flight.turnDoneAt(to_progress) - flight.turnDoneAt(from_progress));
    }

    /// How much of the way is behind when `progress` of the time is.
    fn doneAt(easing: Easing, progress: f64) f64 {
        const left = 1 - progress;
        return switch (easing) {
            .in_and_out => progress * progress * (3 - 2 * progress),
            .out => 1 - left * left * left,
        };
    }

    /// How much of the turn is.
    fn turnDoneAt(flight: Flight, progress: f64) f64 {
        const power = flight.turn_power orelse return doneAt(flight.easing, progress);
        return 1 - std.math.pow(f64, 1 - progress, power);
    }

    /// The whole change of longitude, turns and all.
    fn longitudeWay(flight: Flight) f64 {
        const short_way = camera_zig.wrapAngle(flight.to.lon - flight.from.lon);
        return short_way + std.math.copysign(std.math.tau * flight.turns, short_way);
    }
};

// ---------------------------------------------------------------------------

const testing = std.testing;

test "the opening flight comes in from far off and ends at the view" {
    const to: Camera = .{ .lon = 3.0, .lat = 0.5, .distance = 2.5 };
    const from = approach(to);
    try testing.expect(from.distance > Camera.max_distance);
    try testing.expect(from.lon >= -std.math.pi and from.lon <= std.math.pi);
    var flight: Flight = .begin(from, to, 2, 0);
    flight.easing = .out;
    // Most of the way in the first half of the time, on the logarithmic
    // scale that zooming goes by.
    const half_way = @log(flight.at(0.5).altitude());
    try testing.expect(half_way < @log(to.altitude()) + 0.2 * (@log(from.altitude()) - @log(to.altitude())));
    // Nearer with every step, and never higher than it began.
    var last = from.distance;
    for (0..20) |_| {
        const now = flight.advance(0.1);
        try testing.expect(now.distance <= last + 1e-9);
        last = now.distance;
    }
    // Two turns more on the way end at the same view, and are the globe
    // turning the same way as without them.
    var spun = flight;
    spun.turns = 2;
    try testing.expectApproxEqAbs(to.lon, spun.at(1).lon, 1e-9);
    const quarter = camera_zig.wrapAngle(flight.at(0.01).lon - from.lon);
    const with_turns = camera_zig.wrapAngle(spun.at(0.01).lon - from.lon);
    try testing.expect(quarter < 0 and with_turns < quarter);
    try testing.expectApproxEqAbs(-(2 * std.math.tau + std.math.pi / 2.0), spun.turned(0, 1), 1e-9);
    // With the power 2 the turn loses speed steadily: three quarters of it
    // are behind at half time.
    spun.turn_power = 2;
    try testing.expectApproxEqAbs(0.75 * spun.turned(0, 1), spun.turned(0, 0.5), 1e-9);
    try testing.expectApproxEqAbs(to.lon, spun.at(1).lon, 1e-9);
    try testing.expect(flight.isOver());
    const end = flight.at(1);
    try testing.expectApproxEqAbs(to.lon, end.lon, 1e-9);
    try testing.expectApproxEqAbs(to.lat, end.lat, 1e-9);
    try testing.expectApproxEqAbs(to.distance, end.distance, 1e-9);
}
const wf = @import("worldfile.zig");

/// Where a point appears in a camera's view: across and up from the middle
/// of the window, as shares of its half-width and half-height.
fn seenAt(camera: Camera, point: Vec3, aspect: f64) [2]f64 {
    const axes = camera.frame();
    const depth = camera.distance - math.dot(point, axes.back);
    const half_height = @tan(Camera.fov_y / 2);
    return .{
        math.dot(point, axes.right) / depth / (half_height * aspect),
        math.dot(point, axes.up) / depth / half_height,
    };
}

/// The outline of everything between two longitudes and two latitudes.
fn testOutline(buffer: *[80]Vec3, west: f64, east: f64, south: f64, north: f64) []const Vec3 {
    for (0..20) |i| {
        const along = @as(f64, @floatFromInt(i)) / 20;
        buffer[i] = wf.lonLatToUnit(west + (east - west) * along, south);
        buffer[20 + i] = wf.lonLatToUnit(east, south + (north - south) * along);
        buffer[40 + i] = wf.lonLatToUnit(east + (west - east) * along, north);
        buffer[60 + i] = wf.lonLatToUnit(west, north + (south - north) * along);
    }
    return buffer;
}

test "a place is framed in the middle of the window, as large as it is allowed to be" {
    var buffer: [80]Vec3 = undefined;
    const shapes = [_][4]f64{
        .{ 10, 14, 44, 46 }, // small and wide
        .{ -72, -68, -50, -20 }, // tall and thin
        .{ 170, 190, -5, 10 }, // across the line where east meets west
        .{ 30, 150, 50, 75 }, // a great deal of the north
    };
    for (shapes) |shape| {
        const points = testOutline(&buffer, shape[0], shape[1], shape[2], shape[3]);
        // Told only roughly where the place is.
        const camera = framing(points, wf.lonLatToUnit(shape[0], shape[2]), 1.6, 0.7);

        var low: [2]f64 = @splat(std.math.inf(f64));
        var high: [2]f64 = @splat(-std.math.inf(f64));
        for (points) |point| {
            try testing.expect(math.dot(point, camera.frame().back) > 1 / camera.distance - 1e-9); // not over the horizon
            for (&low, &high, seenAt(camera, point, 1.6)) |*l, *h, value| {
                l.* = @min(l.*, value);
                h.* = @max(h.*, value);
            }
        }
        // Nothing reaches further than 70% of the way to an edge, and
        // something reaches just that far.
        const furthest = @max(high[0], -low[0], high[1], -low[1]);
        try testing.expectApproxEqAbs(@as(f64, 0.7), furthest, 1e-6);
        // It is as far from the left edge as from the right, more or less,
        // and the same up and down.
        try testing.expectApproxEqAbs(high[0], -low[0], 0.12);
        try testing.expectApproxEqAbs(high[1], -low[1], 0.12);
    }
}

test "a place too big to be seen whole is framed from as far away as the camera goes" {
    var buffer: [80]Vec3 = undefined;
    const points = testOutline(&buffer, -170, 170, -60, 60);
    try testing.expectEqual(Camera.max_distance, framing(points, .{ 0, 0, 1 }, 1.6, 0.7).distance);
}

fn expectSameView(expected: Camera, actual: Camera) !void {
    try testing.expectApproxEqAbs(@as(f64, 0), camera_zig.wrapAngle(expected.lon - actual.lon), 1e-9);
    try testing.expectApproxEqAbs(expected.lat, actual.lat, 1e-9);
    try testing.expectApproxEqAbs(expected.distance, actual.distance, 1e-9);
}

test "a flight goes from one view to the other, the short way round" {
    const from: Camera = .{ .lon = std.math.degreesToRadians(170.0), .lat = 0.2, .distance = 1.4 };
    const to: Camera = .{ .lon = std.math.degreesToRadians(-160.0), .lat = -0.4, .distance = 2.5 };
    var flight: Flight = .begin(from, to, 2, 0);
    try expectSameView(from, flight.at(0));
    try expectSameView(to, flight.at(1));

    // Half-way it is over the line where east meets west, not over Greenwich.
    const half_way = flight.advance(1);
    try testing.expect(!flight.isOver());
    try testing.expectApproxEqAbs(std.math.degreesToRadians(-175.0), half_way.lon, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, -0.1), half_way.lat, 1e-9);
    // With no climb the altitude stays between where it started and where it ends.
    try testing.expect(half_way.distance > from.distance and half_way.distance < to.distance);

    try expectSameView(to, flight.advance(1.5));
    try testing.expect(flight.isOver());
}

test "a long flight climbs on the way and a short one does not" {
    const from: Camera = .{ .lon = 0, .lat = 0, .distance = 1.1 };
    const far: Camera = .{ .lon = 2, .lat = 0, .distance = 1.2 };
    const near: Camera = .{ .lon = 0.1, .lat = 0, .distance = 1.2 };

    // Two radians round the globe at half a radius per radian: up to one radius, half-way.
    const long: Flight = .begin(from, far, 1, 0.5);
    try testing.expect(long.at(0.5).altitude() > 0.7 and long.at(0.5).altitude() < 1.0001);
    try expectSameView(far, long.at(1));

    const short: Flight = .begin(from, near, 1, 0.5);
    try testing.expect(short.at(0.5).altitude() < 0.2);
}

test "a flight that takes no time is over at once" {
    const to: Camera = .{ .lon = 1, .lat = 0.5, .distance = 2 };
    var flight: Flight = .begin(.{}, to, 0, 0.5);
    try expectSameView(to, flight.advance(0.016));
    try testing.expect(flight.isOver());
}
