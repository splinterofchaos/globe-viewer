//! A camera that orbits the globe with north always up.
//!
//! The globe is a unit sphere at the origin and never moves; dragging moves
//! the camera around it. +Y is the north pole, longitude 0 faces +Z.

const std = @import("std");
const math = @import("math.zig");
const Vec3 = math.Vec3;

pub const Camera = struct {
    /// The point on the globe directly below the camera, in radians.
    lon: f64 = 0,
    lat: f64 = 0,
    /// Distance from the globe's centre, in globe radii.
    distance: f64 = default_distance,

    pub const fov_y: f64 = std.math.degreesToRadians(36.0);
    pub const default_distance: f64 = 4.0;
    pub const min_distance: f64 = 1.03; // about 190 km up
    pub const max_distance: f64 = 6.0;
    pub const max_lat: f64 = std.math.degreesToRadians(88.0);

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

    /// The camera's axes in world space: `back` points from the globe's
    /// centre to the camera, `right` points east and `up` points north.
    pub fn axes(cam: Camera) Axes {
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
        return math.scale(cam.axes().back, cam.distance);
    }

    pub fn viewProjection(cam: Camera, aspect: f64) math.Mat4 {
        const a = cam.axes();
        const near = cam.altitude() * 0.5;
        const far = cam.distance + 1;
        return math.mul(
            math.perspective(fov_y, aspect, near, far),
            math.view(a.right, a.up, a.back, cam.position()),
        );
    }

    /// Where a cursor position lands on the globe, as a unit vector from the
    /// globe's centre *in camera space* (x right, y up, z toward the camera).
    ///
    /// This depends only on the cursor and the camera's distance, not on
    /// where the camera is, which is what makes `moveUnderCursor` solvable.
    /// `cursor` is in normalised device coordinates: -1..1, y up.
    /// When the cursor is off the globe, returns the nearest point on its edge.
    pub fn globePointInCameraSpace(cam: Camera, cursor: [2]f64, aspect: f64) struct { point: Vec3, on_globe: bool } {
        const half_height = @tan(fov_y / 2);
        const ray = math.normalize(.{ cursor[0] * half_height * aspect, cursor[1] * half_height, -1 });
        const centre: Vec3 = .{ 0, 0, -cam.distance };

        // Solve |t * ray - centre| = 1 for the nearer intersection.
        const along = math.dot(ray, centre);
        const discriminant = along * along - (cam.distance * cam.distance - 1);
        if (discriminant < 0) {
            const closest = math.scale(ray, along) - centre;
            return .{ .point = math.normalize(closest), .on_globe = false };
        }
        const t = along - @sqrt(discriminant);
        return .{ .point = math.scale(ray, t) - centre, .on_globe = true };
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
    /// With h the cursor's globe point in camera space, we need the camera
    /// orientation R(lon, lat) for which R * h = globe_point. The y component
    /// of that equation involves only lat:
    ///
    ///     h.y * cos(lat) + h.z * sin(lat) = globe_point.y
    ///
    /// and once lat is known, lon is the angle that lines up the horizontal
    /// components.
    pub fn moveUnderCursor(cam: *Camera, globe_point: Vec3, cursor: [2]f64, aspect: f64) void {
        const h = cam.globePointInCameraSpace(cursor, aspect).point;

        const amplitude = @sqrt(h[1] * h[1] + h[2] * h[2]);
        if (amplitude < 1e-9) return;
        const phase = std.math.atan2(h[2], h[1]);
        const lat = phase - std.math.acos(std.math.clamp(globe_point[1] / amplitude, -1, 1));
        cam.lat = std.math.clamp(lat, -max_lat, max_lat);

        // In the camera's horizontal plane the point is `h[0]` to the right
        // and `toward` toward the camera.
        const toward = -h[1] * @sin(cam.lat) + h[2] * @cos(cam.lat);
        cam.lon = std.math.atan2(globe_point[0], globe_point[2]) - std.math.atan2(h[0], toward);
        cam.lon = wrapAngle(cam.lon);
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
