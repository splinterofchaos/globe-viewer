//! A length of rope made fast at both ends, hauled nearly taut: the fall
//! of a halyard that carries no flag, from the cleat back up to the
//! sheave. It hangs under gravity, is drawn aside by the air, and cannot
//! pass the pole.
//!
//! Simulated as the cloth is, by Jakobsen's scheme: Verlet integration,
//! then relaxations of the links' lengths and of the pole's surface.
//!
//! It is kept from stretching by long-range attachments to its two ends.
//!
//! References: Thomas Jakobsen, "Advanced Character Physics", Game
//! Developers Conference 2001.
//! https://www.gamedeveloper.com/programming/advanced-character-physics
//! Tae-Yong Kim, Nuttapong Chentanez and Matthias Müller-Fischer, "Long
//! Range Attachments - A Method to Simulate Inextensible Clothing in
//! Computer Games", SCA 2012. https://doi.org/10.2312/SCA/SCA12/305-310

const std = @import("std");
const math = @import("math.zig");

const Vec3 = math.Vec3;

/// The rope's particles, its two ends among them.
pub const particles = 25;
/// The same step as the cloth's, and as many of them in a frame at most.
const longest_step: f64 = 1.0 / 120.0;
const most_steps = 8;
const relaxations = 24;
/// The share of a particle's velocity that survives a second in still
/// air: numerical damping, apart from the air's drag.
const velocity_kept_per_second = 0.35;
/// The acceleration of a particle per unit of the air's speed across the
/// rope. Along itself the rope slips through the air freely.
const drag = 0.6;
/// The share of its speed along the pole's surface that a particle on it
/// loses in a step.
const pole_friction = 0.02;

/// How many heights a pole's radius is kept at, evenly from its foot to
/// its top.
pub const profile_samples = 129;

/// A round pole on the origin, along `axis`, a unit vector: its radius
/// at each of `profile_samples` heights from 0 to `length`, whatever its
/// shape is.
pub const Pole = struct {
    axis: Vec3,
    length: f64,
    profile: [profile_samples]f64,

    /// A pole that is straight up to `shoulder` and a frustum from there
    /// to `top_radius` at its top.
    pub fn frustum(axis: Vec3, length: f64, radius: f64, top_radius: f64, shoulder: f64) Pole {
        var pole: Pole = .{ .axis = axis, .length = length, .profile = undefined };
        for (&pole.profile, 0..) |*sample, nth| {
            const height = length * @as(f64, @floatFromInt(nth)) / (profile_samples - 1);
            const along = if (height <= shoulder or length <= shoulder) 0 else @min((height - shoulder) / (length - shoulder), 1);
            sample.* = radius + (top_radius - radius) * along;
        }
        return pole;
    }

    pub fn radiusAt(pole: Pole, height: f64) f64 {
        return profileAt(&pole.profile, pole.length, height);
    }

    /// `place`, moved straight out from the axis until it is `clear` of
    /// the pole's surface; as it is if it is already, or is past either
    /// end of the pole, or is on the axis itself.
    pub fn keptOut(pole: Pole, place: Vec3, clear: f64) Vec3 {
        const height = math.dot(place, pole.axis);
        if (height < 0 or height > pole.length) return place;
        const out = place - math.scale(pole.axis, height);
        const distance = math.length(out);
        const least = pole.radiusAt(height) + clear;
        if (distance >= least or distance < 1e-9) return place;
        return place + math.scale(out, (least - distance) / distance);
    }
};

/// The radius at `height` of a pole `length` high whose radii are
/// `profile`: between two of them, by how far it is from each.
pub fn profileAt(profile: *const [profile_samples]f64, length: f64, height: f64) f64 {
    if (!(length > 0)) return profile[0];
    const place = std.math.clamp(height / length, 0, 1) * (profile_samples - 1);
    const below: usize = @intFromFloat(@floor(place));
    const above = @min(below + 1, profile_samples - 1);
    const share = place - @floor(place);
    return profile[below] + (profile[above] - profile[below]) * share;
}

pub const Rope = struct {
    positions: [particles]Vec3,
    previous: [particles]Vec3,
    last_step: f64 = longest_step,

    /// Straight from end to end, at rest.
    pub fn init(ends: [2]Vec3) Rope {
        var rope: Rope = .{ .positions = undefined, .previous = undefined };
        for (&rope.positions, &rope.previous, 0..) |*position, *was, nth| {
            const share = @as(f64, @floatFromInt(nth)) / (particles - 1);
            position.* = ends[0] + math.scale(ends[1] - ends[0], share);
            was.* = position.*;
        }
        return rope;
    }

    /// Turns the rope about the origin, with its motion: each place
    /// becomes the three dot products of it with `rows`, the rows of a
    /// rotation.
    pub fn turn(rope: *Rope, rows: [3]Vec3) void {
        for (&rope.positions, &rope.previous) |*position, *was| {
            position.* = .{ math.dot(rows[0], position.*), math.dot(rows[1], position.*), math.dot(rows[2], position.*) };
            was.* = .{ math.dot(rows[0], was.*), math.dot(rows[1], was.*), math.dot(rows[2], was.*) };
        }
    }

    /// Simulates `seconds`. `length` is the rope's, from end to end;
    /// `width` its thickness. The origin has moved by `shift`, and the
    /// air's velocity at a place is `air.airAt(place)`. What the rope
    /// cannot pass is `pole`: `pole.keptOut(place, clear)` is `place`,
    /// moved out of it until it is `clear` of its surface.
    pub fn advance(rope: *Rope, seconds: f64, ends: [2]Vec3, length: f64, width: f64, shift: Vec3, gravity: Vec3, air: anytype, pole: anytype) void {
        if (!(seconds > 0)) return;
        const steps: usize = @intFromFloat(std.math.clamp(@ceil(seconds / longest_step), 1, most_steps));
        // A frame too long for `most_steps` is simulated in slow motion.
        const step_seconds = @min(seconds / @as(f64, @floatFromInt(steps)), longest_step);
        const step_shift = math.scale(shift, 1 / @as(f64, @floatFromInt(steps)));
        const link = length / (particles - 1);
        for (0..steps) |_| {
            // A rope that has come to no number is laid out anew, before
            // the air is asked about such a place.
            for (rope.positions, rope.previous) |position, was| {
                const sum = position + was;
                if (!std.math.isFinite(sum[0] + sum[1] + sum[2])) {
                    rope.* = .init(ends);
                    break;
                }
            }
            const kept = std.math.pow(f64, velocity_kept_per_second, step_seconds) * step_seconds / rope.last_step;
            for (&rope.positions, &rope.previous, 0..) |*position, *was, nth| {
                position.* -= step_shift;
                was.* -= step_shift;
                const velocity = math.scale(position.* - was.*, 1 / rope.last_step);
                // The air's push is across the rope only.
                const next = rope.positions[@min(nth + 1, particles - 1)];
                const chord = next - rope.positions[nth -| 1];
                const along = if (math.length(chord) > 0) math.normalize(chord) else Vec3{ 0, 0, 0 };
                var relative = air.airAt(position.*) - velocity;
                relative -= math.scale(along, math.dot(relative, along));
                const acceleration = gravity + math.scale(relative, drag);
                const moved = math.scale(position.* - was.*, kept);
                was.* = position.*;
                position.* += moved + math.scale(acceleration, step_seconds * step_seconds);
            }
            for (0..relaxations) |_| {
                rope.positions[0] = ends[0];
                rope.positions[particles - 1] = ends[1];
                // Each link is no longer than its length: a rope does not
                // resist being pushed together.
                for (0..particles - 1) |nth| rope.shorten(nth, nth + 1, link);
                var nth: usize = particles - 1;
                while (nth > 0) : (nth -= 1) rope.shorten(nth, nth - 1, link);
                // No particle is farther from either end than the rope
                // is long between them: relaxing link by link lets a
                // loaded rope stretch, and this does not. These are
                // long-range attachments.
                // Within reach of both ends at once is within a lens
                // about the line between them: a particle outside it is
                // brought straight in toward that line.
                const span = math.length(ends[1] - ends[0]);
                if (span > 0) {
                    const toward = math.scale(ends[1] - ends[0], 1 / span);
                    for (rope.positions[1 .. particles - 1], 1..) |*position, at| {
                        const near = link * @as(f64, @floatFromInt(at));
                        const far = link * @as(f64, @floatFromInt(particles - 1 - at));
                        const along = std.math.clamp(math.dot(position.* - ends[0], toward), @min(span - far, near), near);
                        const foot = ends[0] + math.scale(toward, along);
                        const out = position.* - foot;
                        const off = math.length(out);
                        const most = @sqrt(@max(0, @min(near * near - along * along, far * far - (span - along) * (span - along))));
                        position.* = if (off > most) foot + math.scale(out, most / off) else foot + out;
                    }
                }
                for (rope.positions[1 .. particles - 1], rope.previous[1 .. particles - 1]) |*position, *was| {
                    const out = pole.keptOut(position.*, 0.5 * width);
                    const pushed = out - position.*;
                    const distance = math.length(pushed);
                    if (distance == 0) continue;
                    const outward = math.scale(pushed, 1 / distance);
                    position.* = out;
                    // It neither moves into the pole nor springs off it,
                    // and slides along it nearly freely.
                    was.* += math.scale(outward, math.dot(position.* - was.*, outward));
                    was.* += math.scale(position.* - was.*, pole_friction / @as(f64, relaxations));
                }
            }
            rope.positions[0] = ends[0];
            rope.positions[particles - 1] = ends[1];
            rope.last_step = step_seconds;
        }
    }

    /// Draws two particles together if they are farther apart than
    /// `link`; an end stays where it is.
    fn shorten(rope: *Rope, a: usize, b: usize, link: f64) void {
        const between = rope.positions[b] - rope.positions[a];
        const distance = math.length(between);
        if (distance <= link) return;
        const fixed_a = a == 0 or a == particles - 1;
        const fixed_b = b == 0 or b == particles - 1;
        if (fixed_a and fixed_b) return;
        const correction = math.scale(between, (distance - link) / distance);
        if (fixed_a) {
            rope.positions[b] -= correction;
        } else if (fixed_b) {
            rope.positions[a] += correction;
        } else {
            rope.positions[a] += math.scale(correction, 0.5);
            rope.positions[b] -= math.scale(correction, 0.5);
        }
    }
};

const testing = std.testing;

const StillAir = struct {
    wind: Vec3 = .{ 0, 0, 0 },
    fn airAt(air: StillAir, _: Vec3) Vec3 {
        return air.wind;
    }
};

const test_pole: Pole = .frustum(.{ 0, 0, 1 }, 100, 2, 1, 50);

test "a rope whose straight line passes through the pole lies outside it" {
    // From outside the straight part to the frustum's narrow top: the
    // line between is inside the pole about the shoulder.
    const ends = [2]Vec3{ .{ 2.05, 0, 10 }, .{ 1.1, 0, 98 } };
    var rope: Rope = .init(ends);
    for (0..240) |_| rope.advance(1.0 / 60.0, ends, math.length(ends[1] - ends[0]) * 1.0005, 0.02, .{ 0, 0, 0 }, .{ 0, 0, -110 }, StillAir{}, test_pole);
    for (rope.positions[1 .. particles - 1]) |position| {
        const out = @sqrt(position[0] * position[0] + position[1] * position[1]);
        try testing.expect(out >= test_pole.radiusAt(position[2]) + 0.01 - 1e-6);
    }
}

test "wind across a rope bows it, and its ends stay" {
    const ends = [2]Vec3{ .{ 5, 0, 10 }, .{ 5, 0, 90 } };
    var rope: Rope = .init(ends);
    // No gravity: along the rope it would draw all the slack to one end.
    for (0..240) |_| rope.advance(1.0 / 60.0, ends, 80.5, 0.02, .{ 0, 0, 0 }, .{ 0, 0, 0 }, StillAir{ .wind = .{ 0, 100, 0 } }, test_pole);
    try testing.expectEqual(ends[0], rope.positions[0]);
    try testing.expectEqual(ends[1], rope.positions[particles - 1]);
    try testing.expect(rope.positions[particles / 2][1] > 0.05);
    for (rope.positions) |position| try testing.expect(std.math.isFinite(position[1]));
}

test "a place inside the pole is kept out, and one past its top is left" {
    const kept = test_pole.keptOut(.{ 0.5, 0, 75 }, 0.1);
    try testing.expectApproxEqAbs(1.6, kept[0], 1e-9);
    const past: Vec3 = .{ 0.5, 0, 101 };
    try testing.expectEqual(past, test_pole.keptOut(past, 0.1));
}

test "a taut rope in a wind stays within the bow that its slack allows" {
    const ends = [2]Vec3{ .{ 5, 0, 10 }, .{ 5, 0, 90 } };
    var rope: Rope = .init(ends);
    const length = 80.0 * 1.00005;
    for (0..240) |_| rope.advance(1.0 / 60.0, ends, length, 0.02, .{ 0, 0, 0 }, .{ 0, 0, -110 }, StillAir{ .wind = .{ 0, 300, 0 } }, test_pole);
    // The farthest a rope of that length can be from the straight line.
    const most = @sqrt(length * length - 80.0 * 80.0) / 2.0;
    for (rope.positions) |position| try testing.expect(@abs(position[1]) <= most + 1e-6);
}
