//! The air about the flag (cloth.zig): its velocity on a grid of cubic
//! cells, moved by the method of Stam's "Stable Fluids".
//!
//! The grid is a cube that is carried along with the flagpole. Each step
//! the air's velocity is carried along by itself (semi-Lagrangian
//! advection), obstacles are imposed on it, and it is then made free of
//! divergence by subtracting the gradient of a pressure (projection), so
//! that the air goes round what it cannot go through. The small eddies
//! that the advection smears out are put back by vorticity confinement,
//! which is Fedkiw, Stam and Jensen's.
//!
//! The velocities are those of the air over the ground, and the cells
//! are fixed to the pole: where the pole is carried, the air blows
//! through the grid the other way.
//!
//! At the faces of the cube the air has the velocity of the wind outside,
//! which the caller gives for each place (`Wind`).
//!
//! References:
//!   Stam, J. (1999). Stable Fluids. SIGGRAPH '99, 121-128.
//!   https://doi.org/10.1145/311535.311548
//!   Fedkiw, R., Stam, J. and Jensen, H. W. (2001). Visual Simulation of
//!   Smoke. SIGGRAPH '01, 15-22. https://doi.org/10.1145/383259.383260

const std = @import("std");
const math = @import("math.zig");
const Vec3 = math.Vec3;

/// Cells along each edge of the cube: as designed, and the fewest and
/// the most there can be.
pub const designed_size = 24;
pub const least_size = 8;
pub const most_size = 32;

const Field = [most_size * most_size * most_size]f32;

/// The wind outside the cube: its velocity at a place.
pub const Wind = struct {
    context: *const anyopaque,
    at: *const fn (context: *const anyopaque, place: Vec3) Vec3,
};

pub const Grid = struct {
    /// The air's velocity at the middle of each cell, by component.
    velocity: [3]Field,
    /// Working space of a step.
    scratch: [4]Field,
    /// The middle of the cube and the length of a cell's edge.
    centre: Vec3,
    cell: f64,
    /// Cells along each edge of the cube.
    size: usize,

    /// A cube `edge` long about `centre`, `size` cells along each edge, of
    /// air that moves as `wind`.
    pub fn init(grid: *Grid, centre: Vec3, edge: f64, size: usize, wind: Wind) void {
        grid.centre = centre;
        grid.size = std.math.clamp(size, least_size, most_size);
        grid.cell = edge / @as(f64, @floatFromInt(grid.size));
        for (0..grid.cells()) |i| grid.set(i, wind.at(wind.context, grid.place(i)));
    }

    /// As `init`, but the air goes on as it was in `was`, the cube that
    /// this one takes the place of: each cell that is inside that cube
    /// has the velocity of the air there, and only what is outside it is
    /// the wind's.
    pub fn initFrom(grid: *Grid, was: *const Grid, centre: Vec3, edge: f64, size: usize, wind: Wind) void {
        grid.init(centre, edge, size, wind);
        for (0..grid.cells()) |i| {
            const at = grid.place(i);
            if (was.cellAt(at) != null) grid.set(i, was.sample(at));
        }
    }

    pub fn cells(grid: *const Grid) usize {
        return grid.size * grid.size * grid.size;
    }

    fn index(grid: *const Grid, x: usize, y: usize, z: usize) usize {
        return (z * grid.size + y) * grid.size + x;
    }

    /// The middle of a cell.
    pub fn place(grid: *const Grid, i: usize) Vec3 {
        const size = grid.size;
        const cell: Vec3 = .{ @floatFromInt(i % size), @floatFromInt(i / size % size), @floatFromInt(i / (size * size)) };
        const half: Vec3 = @splat((@as(f64, @floatFromInt(size)) - 1) * 0.5);
        return grid.centre + math.scale(cell - half, grid.cell);
    }

    fn get(grid: *const Grid, i: usize) Vec3 {
        return .{ grid.velocity[0][i], grid.velocity[1][i], grid.velocity[2][i] };
    }

    fn set(grid: *Grid, i: usize, velocity: Vec3) void {
        inline for (0..3) |axis| grid.velocity[axis][i] = @floatCast(velocity[axis]);
    }

    /// The eight cells about a place and the share of each in it
    /// (trilinear interpolation). A place outside the cube is taken to its
    /// nearest face.
    const Corners = struct {
        cells: [8]usize,
        shares: [8]f32,
    };

    fn corners(grid: *const Grid, at: Vec3) Corners {
        const size: f64 = @floatFromInt(grid.size);
        const half: Vec3 = @splat((size - 1) * 0.5);
        const cell = math.scale(at - grid.centre, 1 / grid.cell) + half;
        var low: [3]usize = undefined;
        var along: [3]f32 = undefined;
        inline for (0..3) |axis| {
            // A place that is not a number has the air of the cube's corner.
            const clamped = if (std.math.isNan(cell[axis])) 0 else std.math.clamp(cell[axis], 0, size - 1.001);
            low[axis] = @intFromFloat(clamped);
            along[axis] = @floatCast(clamped - @floor(clamped));
        }
        var result: Corners = undefined;
        inline for (0..8) |corner| {
            const dx = corner & 1;
            const dy = corner >> 1 & 1;
            const dz = corner >> 2;
            result.cells[corner] = grid.index(low[0] + dx, low[1] + dy, low[2] + dz);
            result.shares[corner] = (if (dx == 1) along[0] else 1 - along[0]) *
                (if (dy == 1) along[1] else 1 - along[1]) *
                (if (dz == 1) along[2] else 1 - along[2]);
        }
        return result;
    }

    fn sampleField(field: *const Field, about: Corners) f32 {
        var sum: f32 = 0;
        for (about.cells, about.shares) |cell, share| sum += field[cell] * share;
        return sum;
    }

    /// The air's velocity at a place.
    pub fn sample(grid: *const Grid, at: Vec3) Vec3 {
        const about = grid.corners(at);
        return .{
            sampleField(&grid.velocity[0], about),
            sampleField(&grid.velocity[1], about),
            sampleField(&grid.velocity[2], about),
        };
    }

    /// Carries the air along by its own velocity for `seconds`, over
    /// which the grid is carried by `shift`; puts back, in the measure of
    /// `confinement`, the eddies that this smears out; and gives the
    /// cube's faces the velocity of `wind`.
    pub fn advect(grid: *Grid, seconds: f64, shift: Vec3, confinement: f64, wind: Wind) void {
        // Where the air now in each cell was.
        for (0..grid.cells()) |i| {
            const from = grid.place(i) - math.scale(grid.get(i), seconds) + shift;
            const about = grid.corners(from);
            inline for (0..3) |axis| grid.scratch[axis][i] = sampleField(&grid.velocity[axis], about);
        }
        inline for (0..3) |axis| @memcpy(grid.velocity[axis][0..grid.cells()], grid.scratch[axis][0..grid.cells()]);
        const size = grid.size;
        if (confinement > 0) grid.confine(seconds, confinement);

        for (0..size) |a| {
            for (0..size) |b| {
                for ([2]usize{ 0, size - 1 }) |face| {
                    for ([3]usize{ grid.index(face, a, b), grid.index(a, face, b), grid.index(a, b, face) }) |i| {
                        grid.set(i, wind.at(wind.context, grid.place(i)));
                    }
                }
            }
        }
    }

    /// Vorticity confinement: a push round each eddy, toward where the
    /// air turns most.
    fn confine(grid: *Grid, seconds: f64, strength: f64) void {
        const size = grid.size;
        const curl = grid.scratch[0..3];
        const turning = &grid.scratch[3];
        @memset(turning[0..grid.cells()], 0);
        inline for (0..3) |axis| @memset(curl[axis][0..grid.cells()], 0);
        const u = &grid.velocity;
        for (1..size - 1) |z| {
            for (1..size - 1) |y| {
                for (1..size - 1) |x| {
                    const i = grid.index(x, y, z);
                    // Twice a cell's edge times the curl.
                    curl[0][i] = (u[2][i + size] - u[2][i - size]) - (u[1][i + size * size] - u[1][i - size * size]);
                    curl[1][i] = (u[0][i + size * size] - u[0][i - size * size]) - (u[2][i + 1] - u[2][i - 1]);
                    curl[2][i] = (u[1][i + 1] - u[1][i - 1]) - (u[0][i + size] - u[0][i - size]);
                    turning[i] = @sqrt(curl[0][i] * curl[0][i] + curl[1][i] * curl[1][i] + curl[2][i] * curl[2][i]);
                }
            }
        }
        // The curl is twice a cell's edge too great, and the push is the
        // strength times a cell's edge: the edges cancel.
        const scale: f32 = @floatCast(strength * seconds / 2);
        for (2..size - 2) |z| {
            for (2..size - 2) |y| {
                for (2..size - 2) |x| {
                    const i = grid.index(x, y, z);
                    var toward: [3]f32 = .{
                        turning[i + 1] - turning[i - 1],
                        turning[i + size] - turning[i - size],
                        turning[i + size * size] - turning[i - size * size],
                    };
                    const steepness = @sqrt(toward[0] * toward[0] + toward[1] * toward[1] + toward[2] * toward[2]);
                    if (steepness < 1e-6) continue;
                    for (&toward) |*component| component.* /= steepness;
                    u[0][i] += scale * (toward[1] * curl[2][i] - toward[2] * curl[1][i]);
                    u[1][i] += scale * (toward[2] * curl[0][i] - toward[0] * curl[2][i]);
                    u[2][i] += scale * (toward[0] * curl[1][i] - toward[1] * curl[0][i]);
                }
            }
        }
    }

    /// A thin sheet at `at` with unit normal `normal`, which moves at
    /// `velocity`: the air about it is kept from passing through it. `hold`
    /// is the share of the air's velocity through the sheet that the sheet
    /// takes away: 1 for a sheet that the air cannot move.
    pub fn obstructSheet(grid: *Grid, at: Vec3, normal: Vec3, velocity: Vec3, hold: f64) void {
        const about = grid.corners(at);
        for (about.cells, about.shares) |cell, share| {
            const through = math.dot(grid.get(cell) - velocity, normal);
            grid.set(cell, grid.get(cell) - math.scale(normal, through * hold * @min(1, 2 * @as(f64, share))));
        }
    }

    /// A solid that fills cell `i` and moves at `velocity`.
    pub fn obstructSolid(grid: *Grid, i: usize, velocity: Vec3) void {
        grid.set(i, velocity);
    }

    /// The cell that a place is in; null outside the cube.
    pub fn cellAt(grid: *const Grid, at: Vec3) ?usize {
        const size: f64 = @floatFromInt(grid.size);
        const half: Vec3 = @splat(size * 0.5);
        const cell = math.scale(at - grid.centre, 1 / grid.cell) + half;
        // A place that is not a number is outside it too.
        inline for (0..3) |axis| if (!(cell[axis] >= 0 and cell[axis] < size)) return null;
        return grid.index(@intFromFloat(cell[0]), @intFromFloat(cell[1]), @intFromFloat(cell[2]));
    }

    /// Makes the air free of divergence, but for the cube's faces.
    pub fn project(grid: *Grid) void {
        const divergence = &grid.scratch[0];
        const pressure = &grid.scratch[1];
        @memset(pressure[0..grid.cells()], 0);
        const size = grid.size;
        const u = &grid.velocity;
        for (1..size - 1) |z| {
            for (1..size - 1) |y| {
                for (1..size - 1) |x| {
                    const i = grid.index(x, y, z);
                    divergence[i] = 0.5 * ((u[0][i + 1] - u[0][i - 1]) + (u[1][i + size] - u[1][i - size]) + (u[2][i + size * size] - u[2][i - size * size]));
                }
            }
        }
        // Gauss-Seidel relaxation of the pressure's Poisson equation, in
        // units of a cell's edge: as many relaxations as there are cells
        // along an edge, since each carries the pressure one cell on.
        for (0..size) |_| {
            for (1..size - 1) |z| {
                for (1..size - 1) |y| {
                    for (1..size - 1) |x| {
                        const i = grid.index(x, y, z);
                        pressure[i] = (pressure[i - 1] + pressure[i + 1] + pressure[i - size] + pressure[i + size] + pressure[i - size * size] + pressure[i + size * size] - divergence[i]) / 6;
                    }
                }
            }
        }
        for (1..size - 1) |z| {
            for (1..size - 1) |y| {
                for (1..size - 1) |x| {
                    const i = grid.index(x, y, z);
                    u[0][i] -= 0.5 * (pressure[i + 1] - pressure[i - 1]);
                    u[1][i] -= 0.5 * (pressure[i + size] - pressure[i - size]);
                    u[2][i] -= 0.5 * (pressure[i + size * size] - pressure[i - size * size]);
                }
            }
        }
    }
};

// ---------------------------------------------------------------------------
// Tests

const testing = std.testing;

fn steady(context: *const anyopaque, at: Vec3) Vec3 {
    _ = at;
    const wind: *const Vec3 = @ptrCast(@alignCast(context));
    return wind.*;
}

test "a steady wind stays as it is" {
    const blowing: Vec3 = .{ 50, 10, 0 };
    const wind: Wind = .{ .context = &blowing, .at = steady };
    var grid: Grid = undefined;
    grid.init(.{ 0, 0, 20 }, 84, designed_size, wind);
    for (0..30) |_| {
        grid.advect(1.0 / 120.0, .{ 0, 0, 0 }, 1, wind);
        grid.project();
    }
    const here = grid.sample(.{ 3, -7, 22 });
    try testing.expectApproxEqAbs(@as(f64, 50), here[0], 0.01);
    try testing.expectApproxEqAbs(@as(f64, 10), here[1], 0.01);
}

test "the air goes round a sheet that stands across the wind" {
    const blowing: Vec3 = .{ 60, 0, 0 };
    const wind: Wind = .{ .context = &blowing, .at = steady };
    var grid: Grid = undefined;
    grid.init(.{ 0, 0, 0 }, 84, designed_size, wind);
    for (0..120) |_| {
        grid.advect(1.0 / 120.0, .{ 0, 0, 0 }, 0, wind);
        for (0..2) |_| {
            // A sheet 20 square in the plane x = 0, at rest.
            var y: f64 = -10;
            while (y <= 10) : (y += 2) {
                var z: f64 = -10;
                while (z <= 10) : (z += 2) grid.obstructSheet(.{ 0, y, z }, .{ 1, 0, 0 }, .{ 0, 0, 0 }, 1);
            }
            grid.project();
        }
    }
    // Hardly any air passes through the middle of the sheet, and the air
    // that goes round its edge is faster than the wind.
    try testing.expect(@abs(grid.sample(.{ 0, 0, 0 })[0]) < 15);
    try testing.expect(grid.sample(.{ 0, 22, 0 })[0] > 60);
}

test "a cube that takes the place of another has its air where they overlap" {
    const Calm = struct {
        fn at(_: *const anyopaque, _: Vec3) Vec3 {
            return .{ 1, 0, 0 };
        }
    };
    const calm: Wind = .{ .context = undefined, .at = Calm.at };
    var was: Grid = undefined;
    was.init(.{ 0, 0, 0 }, 16, 16, calm);
    for (0..was.cells()) |i| was.set(i, .{ 0, 5, 0 });
    var grid: Grid = undefined;
    grid.initFrom(&was, .{ 0, 0, 4 }, 32, 16, calm);
    // Inside the old cube the air is what it was there; outside, the wind.
    try testing.expectApproxEqAbs(@as(f64, 5), grid.sample(.{ 0, 0, 0 })[1], 1e-6);
    try testing.expectApproxEqAbs(@as(f64, 0), grid.sample(.{ 0, 0, 0 })[0], 1e-6);
    try testing.expectApproxEqAbs(@as(f64, 1), grid.sample(.{ 13, 13, 17 })[0], 1e-6);
    try testing.expectApproxEqAbs(@as(f64, 0), grid.sample(.{ 13, 13, 17 })[1], 1e-6);
}
