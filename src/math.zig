//! The small amount of vector and matrix maths the app needs.

const std = @import("std");

pub const Vec3 = @Vector(3, f64);

pub fn dot(a: Vec3, b: Vec3) f64 {
    return @reduce(.Add, a * b);
}

pub fn cross(a: Vec3, b: Vec3) Vec3 {
    return .{
        a[1] * b[2] - a[2] * b[1],
        a[2] * b[0] - a[0] * b[2],
        a[0] * b[1] - a[1] * b[0],
    };
}

pub fn scale(v: Vec3, s: f64) Vec3 {
    return v * @as(Vec3, @splat(s));
}

pub fn length(v: Vec3) f64 {
    return @sqrt(dot(v, v));
}

pub fn normalize(v: Vec3) Vec3 {
    return scale(v, 1.0 / length(v));
}

/// Two points of the unit sphere and its centre bound a sliver of it, like
/// a slice of pie. This is that sliver as a vector: at right angles to it,
/// and as long as the arc from `a` to `b`.
///
/// Added up for every edge of an outline on the sphere, slivers give a
/// vector that points out through the middle of the area the outline
/// encloses (or into the globe there, if the outline runs the other way
/// round) and is longer the bigger that area is.
pub fn sliver(a: Vec3, b: Vec3) Vec3 {
    const across = cross(a, b);
    const sine = length(across); // of the angle between the two
    if (sine < 1e-12) return .{ 0, 0, 0 };
    return scale(across, std.math.atan2(sine, dot(a, b)) / sine);
}

/// Narrows to the 32-bit floats the GPU works with.
pub fn toFloat3(v: Vec3) [3]f32 {
    return .{ @floatCast(v[0]), @floatCast(v[1]), @floatCast(v[2]) };
}

/// The same; `w` fills the fourth slot.
pub fn toFloat4(v: Vec3, w: f32) [4]f32 {
    return .{ @floatCast(v[0]), @floatCast(v[1]), @floatCast(v[2]), w };
}

/// A 4x4 matrix in column-major order, as shaders expect.
pub const Mat4 = [16]f32;

pub fn mul(a: Mat4, b: Mat4) Mat4 {
    var out: Mat4 = undefined;
    for (0..4) |col| {
        for (0..4) |row| {
            var sum: f32 = 0;
            for (0..4) |k| sum += a[k * 4 + row] * b[col * 4 + k];
            out[col * 4 + row] = sum;
        }
    }
    return out;
}

/// Perspective projection looking down -Z, mapping depth to 0..1, which every
/// graphics API accepts.
pub fn perspective(fov_y: f64, aspect: f64, near: f64, far: f64) Mat4 {
    const f = 1.0 / @tan(fov_y / 2);
    var m: Mat4 = @splat(0);
    m[0] = @floatCast(f / aspect);
    m[5] = @floatCast(f);
    m[10] = @floatCast(far / (near - far));
    m[11] = -1;
    m[14] = @floatCast(near * far / (near - far));
    return m;
}

/// World-to-camera matrix for a camera at `eye` whose axes (in world space)
/// are `right`, `up` and `back` (the direction the camera looks away from).
pub fn view(right: Vec3, up: Vec3, back: Vec3, eye: Vec3) Mat4 {
    const axes = [3]Vec3{ right, up, back };
    var m: Mat4 = @splat(0);
    for (axes, 0..) |axis, row| {
        const components: [3]f64 = axis;
        for (components, 0..) |component, col| m[col * 4 + row] = @floatCast(component);
        m[12 + row] = @floatCast(-dot(axis, eye));
    }
    m[15] = 1;
    return m;
}
