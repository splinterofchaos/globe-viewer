//! A camera that orbits the globe, looking at a point of it: from
//! straight above with north up, or tilted back from that and turned
//! about it.
//!
//! The globe is a unit sphere at the origin and never moves; dragging moves
//! the camera around it. +Y is the north pole, longitude 0 faces +Z.

const std = @import("std");
const math = @import("math.zig");
const Vec3 = math.Vec3;

pub const Camera = struct {
    /// The point on the globe that the camera looks at, the middle of the
    /// view, in radians.
    lon: f64 = 0,
    lat: f64 = 0,
    /// One more than the camera's distance from that point, in globe
    /// radii: its distance from the globe's centre when it is not tilted.
    distance: f64 = default_distance,
    /// How far the camera is tilted back from straight above the point,
    /// toward a view along the ground, in radians.
    tilt: f64 = 0,
    /// How far the view is turned about the point, counter-clockwise from
    /// north up, in radians.
    heading: f64 = 0,

    pub const fov_y: f64 = std.math.degreesToRadians(36.0);
    pub const default_distance: f64 = 4.0;
    pub const min_distance: f64 = 1.03; // about 190 km up
    pub const max_distance: f64 = 6.0;
    pub const max_lat: f64 = std.math.degreesToRadians(88.0);
    pub const max_tilt: f64 = std.math.degreesToRadians(75.0);

    pub const Axes = struct {
        right: Vec3,
        up: Vec3,
        back: Vec3,

        /// A point given in the camera's axes (x right, y up, z toward the
        /// camera), in the world's.
        pub fn toWorld(a: Axes, p: Vec3) Vec3 {
            return math.scale(a.right, p[0]) + math.scale(a.up, p[1]) + math.scale(a.back, p[2]);
        }
    };

    /// Height above the surface, in globe radii.
    pub fn altitude(cam: Camera) f64 {
        return cam.distance - 1;
    }

    /// The zoom level of a view from `altitude_above`, as web maps count
    /// it: the world is 256 pixels round at level 0 and doubles with each
    /// level. `height` is the window's, in logical pixels. Natural Earth
    /// says from which level each city is shown.
    pub fn zoomAt(altitude_above: f64, height: f64) f64 {
        const pixels_per_radian_below = height / (2 * altitude_above * @tan(fov_y / 2));
        return @log2(pixels_per_radian_below * std.math.tau / 256);
    }

    /// The altitude at which the view is at a zoom level: `zoomAt` inverted.
    pub fn altitudeAt(zoom: f64, height: f64) f64 {
        return height * std.math.tau / (256 * @exp2(zoom) * 2 * @tan(fov_y / 2));
    }

    /// The camera's axes among those of `frame`, which tilt and heading
    /// alone decide.
    fn stance(cam: Camera) Axes {
        const sin_heading = @sin(cam.heading);
        const cos_heading = @cos(cam.heading);
        const sin_tilt = @sin(cam.tilt);
        const cos_tilt = @cos(cam.tilt);
        return .{
            .right = .{ cos_heading, sin_heading, 0 },
            .up = .{ -sin_heading * cos_tilt, cos_heading * cos_tilt, sin_tilt },
            .back = .{ sin_heading * sin_tilt, -cos_heading * sin_tilt, cos_tilt },
        };
    }

    /// The camera's place among the axes of `frame`.
    fn stand(cam: Camera) Vec3 {
        return Vec3{ 0, 0, 1 } + math.scale(cam.stance().back, cam.altitude());
    }

    /// The globe's centre in the camera's axes (x right, y up, z toward
    /// the camera, the camera at the origin).
    fn centre(cam: Camera) Vec3 {
        const a = cam.stance();
        const from = cam.stand();
        return .{ -math.dot(from, a.right), -math.dot(from, a.up), -math.dot(from, a.back) };
    }

    /// The camera's place in its own axes, with the globe's centre at the
    /// origin.
    pub fn eye(cam: Camera) Vec3 {
        return -cam.centre();
    }

    /// The camera's axes in world space: `back` points from what it looks
    /// at to the camera, `right` to the right of the view and `up` up it.
    pub fn axes(cam: Camera) Axes {
        const f = cam.frame();
        const a = cam.stance();
        return .{ .right = f.toWorld(a.right), .up = f.toWorld(a.up), .back = f.toWorld(a.back) };
    }

    /// The axes of the point that the camera looks at: `back` points from
    /// the globe's centre to the point, `right` east and `up` north. They
    /// are the camera's own when it is neither tilted nor turned.
    pub fn frame(cam: Camera) Axes {
        const sin_lon = @sin(cam.lon);
        const cos_lon = @cos(cam.lon);
        const sin_lat = @sin(cam.lat);
        const cos_lat = @cos(cam.lat);
        return .{
            .right = .{ cos_lon, 0, -sin_lon },
            .up = .{ -sin_lat * sin_lon, cos_lat, -sin_lat * cos_lon },
            .back = .{ cos_lat * sin_lon, sin_lat, cos_lat * cos_lon },
        };
    }

    pub fn position(cam: Camera) Vec3 {
        return cam.frame().toWorld(cam.stand());
    }

    pub fn viewProjection(cam: Camera, aspect: f64) math.Mat4 {
        const a = cam.axes();
        // A tilted camera is nearer the ground than it is to what it
        // looks at.
        const from_centre = math.length(cam.stand());
        const near = (from_centre - 1) * 0.5;
        const far = from_centre + 1;
        return math.mul(
            math.perspective(fov_y, aspect, near, far),
            math.view(a.right, a.up, a.back, cam.position()),
        );
    }

    /// Where a cursor position lands on the globe, as a unit vector from the
    /// globe's centre *in camera space* (x right, y up, z toward the camera).
    ///
    /// This depends only on the cursor and the camera's distance, tilt and
    /// heading, not on where the camera is, which is what makes
    /// `moveUnderCursor` solvable.
    /// `cursor` is in normalised device coordinates: -1..1, y up.
    /// When the cursor is off the globe, returns the nearest point on its edge.
    pub fn globePointInCameraSpace(cam: Camera, cursor: [2]f64, aspect: f64) struct { point: Vec3, on_globe: bool } {
        const half_height = @tan(fov_y / 2);
        const ray = math.normalize(.{ cursor[0] * half_height * aspect, cursor[1] * half_height, -1 });
        const middle = cam.centre();

        // Solve |t * ray - middle| = 1 for the nearer intersection.
        const along = math.dot(ray, middle);
        const discriminant = along * along - (math.dot(middle, middle) - 1);
        if (discriminant < 0) {
            const closest = math.scale(ray, along) - middle;
            return .{ .point = math.normalize(closest), .on_globe = false };
        }
        const t = along - @sqrt(discriminant);
        return .{ .point = math.scale(ray, t) - middle, .on_globe = true };
    }

    /// The point of the globe under the cursor as a world-space unit vector,
    /// or null if the cursor is off the globe.
    pub fn pick(cam: Camera, cursor: [2]f64, aspect: f64) ?Vec3 {
        const hit = cam.globePointInCameraSpace(cursor, aspect);
        if (!hit.on_globe) return null;
        return cam.axes().toWorld(hit.point);
    }

    /// Orbits the camera so that `globe_point` (a world-space unit vector)
    /// appears under the cursor. This is what makes dragging feel like
    /// grabbing the globe, and what keeps the point under the cursor fixed
    /// while zooming.
    ///
    /// With h the cursor's globe point in the axes of `frame`, we need the
    /// orientation R(lon, lat) of those for which R * h = globe_point. The y component
    /// of that equation involves only lat:
    ///
    ///     h.y * cos(lat) + h.z * sin(lat) = globe_point.y
    ///
    /// and once lat is known, lon is the angle that lines up the horizontal
    /// components.
    pub fn moveUnderCursor(cam: *Camera, globe_point: Vec3, cursor: [2]f64, aspect: f64) void {
        const h = cam.stance().toWorld(cam.globePointInCameraSpace(cursor, aspect).point);

        const amplitude = @sqrt(h[1] * h[1] + h[2] * h[2]);
        if (amplitude < 1e-9) return;
        const phase = std.math.atan2(h[2], h[1]);
        const lat = phase - std.math.acos(std.math.clamp(globe_point[1] / amplitude, -1, 1));
        cam.lat = std.math.clamp(lat, -max_lat, max_lat);

        // In the frame's horizontal plane the point is `h[0]` to the right
        // and `toward` toward the camera.
        const toward = -h[1] * @sin(cam.lat) + h[2] * @cos(cam.lat);
        cam.lon = std.math.atan2(globe_point[0], globe_point[2]) - std.math.atan2(h[0], toward);
        cam.lon = wrapAngle(cam.lon);
    }

    /// Tilts the camera back and turns the view about what it looks at.
    pub fn tiltBy(cam: *Camera, delta_tilt: f64, delta_heading: f64) void {
        cam.tilt = std.math.clamp(cam.tilt + delta_tilt, 0, max_tilt);
        cam.heading = wrapAngle(cam.heading + delta_heading);
    }

    pub fn orbitBy(cam: *Camera, delta_lon: f64, delta_lat: f64) void {
        cam.lon = wrapAngle(cam.lon + delta_lon);
        cam.lat = std.math.clamp(cam.lat + delta_lat, -max_lat, max_lat);
    }
};

/// Wraps an angle into -pi..pi.
pub fn wrapAngle(angle: f64) f64 {
    return angle - std.math.tau * @round(angle / std.math.tau);
}

/// A world-space unit vector to longitude and latitude in degrees.
pub fn toLonLatDegrees(v: Vec3) [2]f64 {
    return .{
        std.math.radiansToDegrees(std.math.atan2(v[0], v[2])),
        std.math.radiansToDegrees(std.math.asin(std.math.clamp(v[1], -1, 1))),
    };
}

test "moveUnderCursor puts the grabbed point under the cursor" {
    const aspect = 1.6;
    const cursors = [_][2]f64{ .{ 0, 0 }, .{ 0.3, -0.2 }, .{ -0.25, 0.3 }, .{ 0.1, 0.35 } };
    const starts = [_]Camera{
        .{},
        .{ .lon = 2.9, .lat = 0.7, .distance = 2.2 },
        .{ .lon = -1.3, .lat = -0.9, .distance = 1.2 },
    };
    for (starts) |start| {
        for (cursors) |grab_at| {
            const grabbed = start.pick(grab_at, aspect) orelse continue;
            for (cursors) |release_at| {
                var cam = start;
                cam.moveUnderCursor(grabbed, release_at, aspect);
                const now_under_cursor = cam.pick(release_at, aspect) orelse continue;
                if (@abs(cam.lat) >= Camera.max_lat - 1e-9) continue; // clamped at a pole
                try std.testing.expectApproxEqAbs(@as(f64, 0), math.length(now_under_cursor - grabbed), 1e-9);
            }
        }
    }
}

test "a tilted and turned camera still picks what is under the cursor, and grabs it" {
    const aspect = 1.6;
    var cam: Camera = .{ .lon = 0.4, .lat = 0.3, .distance = 2.5, .tilt = 0.9, .heading = -0.7 };
    // What it looks at is in the middle of the view.
    const looked_at = cam.pick(.{ 0, 0 }, aspect).?;
    try std.testing.expectApproxEqAbs(@as(f64, 1), math.dot(looked_at, cam.frame().back), 1e-9);
    // A picked point projects to where it was picked.
    const cursor = [2]f64{ 0.3, -0.2 };
    const point = cam.pick(cursor, aspect).?;
    const m = cam.viewProjection(aspect);
    const v = math.toFloat3(point);
    const w = m[3] * v[0] + m[7] * v[1] + m[11] * v[2] + m[15];
    try std.testing.expectApproxEqAbs(cursor[0], (m[0] * v[0] + m[4] * v[1] + m[8] * v[2] + m[12]) / w, 1e-4);
    try std.testing.expectApproxEqAbs(cursor[1], (m[1] * v[0] + m[5] * v[1] + m[9] * v[2] + m[13]) / w, 1e-4);
    // Dragged elsewhere, the point is under the cursor there.
    const dragged = [2]f64{ -0.1, 0.25 };
    cam.moveUnderCursor(point, dragged, aspect);
    const again = cam.pick(dragged, aspect).?;
    try std.testing.expect(math.length(again - point) < 1e-6);
}
