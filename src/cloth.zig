//! Cloth simulation: a flag flying from its pole (cursor_model.zig).
//!
//! The cloth is a rectangular grid of unit point masses joined by distance
//! constraints of three kinds, the topology of Provot's mass-spring cloth:
//! structural (each particle to its neighbours along and across the
//! grid), shear (across each cell's diagonals) and flexion (each to the
//! next but one). It is stepped by Verlet integration, and the constraints
//! are then satisfied by relaxation (Gauss-Seidel projection), which is
//! Jakobsen's scheme. One column of the grid, the hoist, is pinned to the
//! pole.
//!
//! The forces are gravity and the air. Each triangle of the grid is
//! pushed along its normal in proportion to its area and to the component
//! of the air's velocity relative to it along that normal, plus a little
//! skin friction along its surface. The air's velocity is the wind, with
//! gusts and a travelling wave across the cloth for the vortex shedding
//! that makes a real flag flutter and that this model otherwise lacks.
//!
//! Positions are relative to a moving origin (the foot of the pole). When
//! the origin moves, `advance` is told by how much, and the particles are
//! left where they were in the air: the cloth trails behind a pole that is
//! carried along.
//!
//! References:
//!   Provot, X. (1995). Deformation Constraints in a Mass-Spring Model to
//!   Describe Rigid Cloth Behavior. Graphics Interface '95, 147-154.
//!   https://doi.org/10.20380/GI1995.17
//!   Jakobsen, T. (2001). Advanced Character Physics. Game Developers
//!   Conference 2001.
//!   https://www.gamedeveloper.com/programming/advanced-character-physics

const std = @import("std");
const math = @import("math.zig");
const Vec3 = math.Vec3;

/// Particles along the fly (from the pole outward) and down the hoist.
pub const columns = 13;
pub const rows = 9;
pub const count = columns * rows;

/// The longest time step; a frame longer than this is cut into several.
const longest_step: f64 = 1.0 / 120.0;
const most_steps = 8;
const relaxations = 6;
/// The share of its error each kind of constraint corrects per relaxation.
const structural_stiffness = 1.0;
const shear_stiffness = 0.5;
const flexion_stiffness = 0.12;
/// The share of a particle's velocity that survives a second in still air
/// with no cloth around it: numerical damping, apart from the air's drag.
const velocity_kept_per_second = 0.35;
/// The acceleration of a particle per unit of area of its triangles, per
/// unit of the air's speed against them face-on, and along them.
const pressure = 0.75;
const skin_friction = 0.2;
/// How far above the ground a particle is kept, and the share of its
/// sliding speed it loses per step while it lies there.
const ground_clearance = 0.5;
const ground_friction = 0.3;

/// The two ends of the hoist, where the cloth is tied to the pole.
pub const Hoist = struct {
    top: Vec3,
    bottom: Vec3,

    fn at(hoist: Hoist, row: usize) Vec3 {
        const share = @as(f64, @floatFromInt(row)) / (rows - 1);
        return hoist.top + math.scale(hoist.bottom - hoist.top, share);
    }

    fn between(from: Hoist, to: Hoist, share: f64) Hoist {
        return .{
            .top = from.top + math.scale(to.top - from.top, share),
            .bottom = from.bottom + math.scale(to.bottom - from.bottom, share),
        };
    }
};

pub const Air = struct {
    /// The acceleration of gravity.
    gravity: Vec3,
    /// The wind's mean velocity.
    wind: Vec3,
    /// The unit normal of the ground, a plane through the origin that the
    /// cloth cannot pass; null for none.
    ground: ?Vec3 = null,
};

pub const Cloth = struct {
    /// Row by row from the top, each from the hoist outward.
    positions: [count]Vec3,
    /// Where each particle was one step ago.
    previous: [count]Vec3,
    hoist: Hoist,
    /// The length of the last step, which the velocities are measured over.
    last_step: f64 = longest_step,
    time: f64 = 0,

    /// A flat cloth `fly` long, lying from the hoist along `fly_direction`
    /// (a unit vector) and at rest.
    pub fn init(hoist: Hoist, fly_direction: Vec3, fly: f64) Cloth {
        var cloth: Cloth = .{ .positions = undefined, .previous = undefined, .hoist = hoist };
        for (0..rows) |row| {
            for (0..columns) |column| {
                const along = fly * @as(f64, @floatFromInt(column)) / (columns - 1);
                cloth.positions[row * columns + column] = hoist.at(row) + math.scale(fly_direction, along);
            }
        }
        cloth.previous = cloth.positions;
        return cloth;
    }

    /// Simulates `seconds` of time. Over it the hoist moves to `hoist`
    /// and the origin moves by `shift` through the air; `fly` is the
    /// cloth's length (the hoist's own length is its height).
    pub fn advance(cloth: *Cloth, seconds: f64, hoist: Hoist, shift: Vec3, fly: f64, air: Air) void {
        if (seconds <= 0) return;
        const steps: usize = @intFromFloat(std.math.clamp(@ceil(seconds / longest_step), 1, most_steps));
        // A frame too long for `most_steps` is simulated in slow motion.
        const step_seconds = @min(seconds / @as(f64, @floatFromInt(steps)), longest_step);
        const from = cloth.hoist;
        const step_shift = math.scale(shift, 1 / @as(f64, @floatFromInt(steps)));
        for (1..steps + 1) |nth| {
            const share = @as(f64, @floatFromInt(nth)) / @as(f64, @floatFromInt(steps));
            cloth.step(step_seconds, Hoist.between(from, hoist, share), step_shift, fly, air);
        }
        cloth.hoist = hoist;
    }

    fn step(cloth: *Cloth, seconds: f64, hoist: Hoist, shift: Vec3, fly: f64, air: Air) void {
        const positions = &cloth.positions;
        const previous = &cloth.previous;
        // The origin has moved: the same places in the air are now here.
        for (positions, previous) |*position, *was| {
            position.* -= shift;
            was.* -= shift;
        }

        var acceleration: [count]Vec3 = @splat(air.gravity);
        cloth.addAirForces(&acceleration, hoist, fly, air.wind);

        // Verlet integration, corrected for a step that differs in length
        // from the last.
        const kept = std.math.pow(f64, velocity_kept_per_second, seconds) * seconds / cloth.last_step;
        for (0..rows) |row| {
            const pinned = row * columns;
            previous[pinned] = positions[pinned];
            positions[pinned] = hoist.at(row);
            for (pinned + 1..pinned + columns) |i| {
                const moved = math.scale(positions[i] - previous[i], kept);
                previous[i] = positions[i];
                positions[i] += moved + math.scale(acceleration[i], seconds * seconds);
            }
        }

        const along = fly / (columns - 1);
        const down = math.length(hoist.top - hoist.bottom) / (rows - 1);
        const diagonal = @sqrt(along * along + down * down);
        for (0..relaxations) |_| {
            for (0..rows) |row| {
                for (0..columns) |column| {
                    const i = row * columns + column;
                    const right = column + 1 < columns;
                    const below = row + 1 < rows;
                    if (right) cloth.constrain(i, i + 1, along, structural_stiffness);
                    if (below) cloth.constrain(i, i + columns, down, structural_stiffness);
                    if (right and below) {
                        cloth.constrain(i, i + columns + 1, diagonal, shear_stiffness);
                        cloth.constrain(i + 1, i + columns, diagonal, shear_stiffness);
                    }
                    if (column + 2 < columns) cloth.constrain(i, i + 2, 2 * along, flexion_stiffness);
                    if (row + 2 < rows) cloth.constrain(i, i + 2 * columns, 2 * down, flexion_stiffness);
                }
            }
            if (air.ground) |normal| {
                for (positions, previous, 0..) |*position, *was, i| {
                    if (i % columns == 0) continue;
                    const height = math.dot(position.*, normal);
                    if (height >= ground_clearance) continue;
                    position.* += math.scale(normal, ground_clearance - height);
                    // It neither sinks further nor slides freely.
                    was.* += math.scale(normal, ground_clearance - math.dot(was.*, normal));
                    was.* += math.scale(position.* - was.*, ground_friction / @as(f64, relaxations));
                }
            }
        }

        cloth.last_step = seconds;
        cloth.time += seconds;
    }

    /// Moves two particles along the line between them until they are
    /// `rest` apart, by `stiffness` of the way. A pinned particle (the
    /// first of a row) stays, and the other moves for both.
    fn constrain(cloth: *Cloth, a: usize, b: usize, rest: f64, stiffness: f64) void {
        const between = cloth.positions[b] - cloth.positions[a];
        const distance = math.length(between);
        if (distance < 1e-9) return;
        const correction = math.scale(between, stiffness * (distance - rest) / distance);
        const a_pinned = a % columns == 0;
        const b_pinned = b % columns == 0;
        if (a_pinned and b_pinned) return;
        if (a_pinned) {
            cloth.positions[b] -= correction;
        } else if (b_pinned) {
            cloth.positions[a] += correction;
        } else {
            cloth.positions[a] += math.scale(correction, 0.5);
            cloth.positions[b] -= math.scale(correction, 0.5);
        }
    }

    /// The air's push on each triangle, shared among its corners.
    fn addAirForces(cloth: *const Cloth, acceleration: *[count]Vec3, hoist: Hoist, fly: f64, wind: Vec3) void {
        const speed = math.length(wind);
        // The gusts blow across the cloth (out of its plane when it flies
        // straight downwind) and along the pole.
        const pole = hoist.top - hoist.bottom;
        const out_of_plane = math.cross(wind, pole);
        const across: Vec3 = if (math.length(out_of_plane) > 1e-9) math.normalize(out_of_plane) else .{ 0, 0, 0 };
        const upward: Vec3 = if (math.length(pole) > 1e-9) math.normalize(pole) else .{ 0, 0, 0 };
        const t = cloth.time;
        const strength = 1 + 0.28 * @sin(0.9 * t) + 0.17 * @sin(2.3 * t + 1.3);

        for (0..rows - 1) |row| {
            for (0..columns - 1) |column| {
                // How far from the pole, for the wave that travels outward.
                const from_pole = fly * (@as(f64, @floatFromInt(column)) + 0.5) / (columns - 1);
                const wave = 0.42 * @sin(6.1 * t - 0.42 * from_pole) + 0.22 * @sin(9.7 * t - 0.85 * from_pole + 2.0);
                const lift = 0.16 * @sin(3.3 * t + 0.2 * from_pole);
                const air = math.scale(wind, strength) + math.scale(across, speed * wave) + math.scale(upward, speed * lift);

                const i = row * columns + column;
                const corners = [2][3]usize{
                    .{ i, i + 1, i + columns + 1 },
                    .{ i, i + columns + 1, i + columns },
                };
                for (corners) |triangle| {
                    const a = cloth.positions[triangle[0]];
                    const b = cloth.positions[triangle[1]];
                    const c = cloth.positions[triangle[2]];
                    const twice_area_normal = math.cross(b - a, c - a);
                    const twice_area = math.length(twice_area_normal);
                    if (twice_area < 1e-9) continue;
                    const normal = math.scale(twice_area_normal, 1 / twice_area);
                    var velocity: Vec3 = .{ 0, 0, 0 };
                    for (triangle) |corner| velocity += cloth.positions[corner] - cloth.previous[corner];
                    velocity = math.scale(velocity, 1 / (3 * cloth.last_step));
                    const relative = air - velocity;
                    const face_on = math.dot(relative, normal);
                    const push = math.scale(normal, face_on * pressure) + math.scale(relative - math.scale(normal, face_on), skin_friction);
                    const share = math.scale(push, twice_area / 2 / 3);
                    for (triangle) |corner| acceleration[corner] += share;
                }
            }
        }
    }

    /// The cloth's unit normal at a particle, from its neighbours. Which of
    /// its two sides the normal points out of is not defined.
    pub fn normalAt(cloth: *const Cloth, column: usize, row: usize) Vec3 {
        const left = row * columns + (column -| 1);
        const right = row * columns + @as(usize, @min(column + 1, columns - 1));
        const above = (row -| 1) * columns + column;
        const below = @as(usize, @min(row + 1, rows - 1)) * columns + column;
        const normal = math.cross(cloth.positions[right] - cloth.positions[left], cloth.positions[below] - cloth.positions[above]);
        const length = math.length(normal);
        return if (length < 1e-12) .{ 0, 0, 1 } else math.scale(normal, 1 / length);
    }
};

// ---------------------------------------------------------------------------
// Tests

const testing = std.testing;

const test_hoist: Hoist = .{ .top = .{ 0, 36, 0 }, .bottom = .{ 0, 18, 0 } };
const test_fly = 27.0;

fn simulate(cloth: *Cloth, seconds: f64, shift_per_second: Vec3, air: Air) void {
    const frame = 1.0 / 60.0;
    var elapsed: f64 = 0;
    while (elapsed < seconds) : (elapsed += frame) {
        cloth.advance(frame, test_hoist, math.scale(shift_per_second, frame), test_fly, air);
    }
}

/// The mean place of the fly end (the last column).
fn flyEnd(cloth: *const Cloth) Vec3 {
    var sum: Vec3 = .{ 0, 0, 0 };
    for (0..rows) |row| sum += cloth.positions[row * columns + columns - 1];
    return math.scale(sum, 1.0 / @as(f64, rows));
}

test "a flag flies downwind, stays tied to its pole and keeps its size" {
    // Started hanging straight down the pole.
    var cloth = Cloth.init(test_hoist, .{ 0, -1, 0 }, test_fly);
    const air: Air = .{ .gravity = .{ 0, 0, -110 }, .wind = .{ 130, 0, 0 } };
    simulate(&cloth, 6, .{ 0, 0, 0 }, air);

    for (cloth.positions) |position| for (@as([3]f64, position)) |component| try testing.expect(std.math.isFinite(component));
    for (0..rows) |row| try testing.expectEqual(test_hoist.at(row), cloth.positions[row * columns]);
    // Most of its length lies downwind of the pole.
    try testing.expect(flyEnd(&cloth)[0] > 0.6 * test_fly);
    // No thread of it is stretched or crumpled by much.
    const along = test_fly / @as(f64, columns - 1);
    for (0..rows) |row| {
        for (0..columns - 1) |column| {
            const i = row * columns + column;
            const length = math.length(cloth.positions[i + 1] - cloth.positions[i]);
            try testing.expect(length > 0.6 * along and length < 1.25 * along);
        }
    }
}

test "a flag trails behind a pole that is carried through still air" {
    var cloth = Cloth.init(test_hoist, .{ 0, -1, 0 }, test_fly);
    const air: Air = .{ .gravity = .{ 0, 0, -110 }, .wind = .{ 0, 0, 0 } };
    // The pole is carried toward -x: the cloth streams out toward +x.
    simulate(&cloth, 3, .{ -150, 0, 0 }, air);
    try testing.expect(flyEnd(&cloth)[0] > 0.5 * test_fly);
}

test "a flag with no wind hangs, and does not sink into the ground" {
    // A pole lying low over ground whose normal is z.
    const low: Hoist = .{ .top = .{ 0, 30, 6 }, .bottom = .{ 0, 12, 3 } };
    var cloth = Cloth.init(low, .{ 1, 0, 0 }, test_fly);
    const air: Air = .{ .gravity = .{ 0, 0, -110 }, .wind = .{ 0, 0, 0 }, .ground = .{ 0, 0, 1 } };
    for (0..240) |_| cloth.advance(1.0 / 60.0, low, .{ 0, 0, 0 }, test_fly, air);
    var lowest: f64 = std.math.inf(f64);
    for (cloth.positions, 0..) |position, i| {
        if (i % columns != 0) lowest = @min(lowest, position[2]);
    }
    try testing.expect(lowest > ground_clearance - 0.05);
    // It has come down from where it started.
    try testing.expect(flyEnd(&cloth)[2] < 2);
}

test "a long frame is cut into steps, and the normal is a unit vector" {
    var cloth = Cloth.init(test_hoist, .{ 1, 0, 0 }, test_fly);
    const air: Air = .{ .gravity = .{ 0, 0, -110 }, .wind = .{ 130, 0, 0 } };
    cloth.advance(0.5, test_hoist, .{ 0, 0, 0 }, test_fly, air);
    try testing.expectApproxEqAbs(most_steps * longest_step, cloth.time, 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 1), math.length(cloth.normalAt(0, 0)), 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 1), math.length(cloth.normalAt(columns - 1, rows - 1)), 1e-9);
}
