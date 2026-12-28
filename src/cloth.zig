//! Cloth simulation: a flag flying from its pole (cursor_model.zig).
//!
//! The cloth is a rectangular grid of point masses joined by constraints of
//! three kinds, the topology of Provot's mass-spring cloth: structural
//! (each particle to its neighbours along and across the grid), shear
//! (across each cell's diagonals) and flexion (each to the next but one).
//! It is stepped by Verlet integration, and the constraints are then
//! satisfied by relaxation (Gauss-Seidel projection), which is Jakobsen's
//! scheme. One column of the grid is the hoist, and no particle of the
//! cloth is fixed: it hangs from the halyard, a rope of the same
//! particles and constraints. A short length of it runs from a hook at
//! the top of the pole to the hoist's upper corner, and a chain of links
//! from the hoist's lower corner down to a cleat. The halyard has some
//! slack, and the wind draws it and the hoist off the pole in an arc.
//!
//! The structural and shear constraints keep distances. The flexion
//! constraint does not: it draws each particle toward the midpoint of its
//! two neighbours along a row or a column, weakly where the cloth is
//! gently bent and strongly where it is folded back on itself (`bend`).
//! A constraint on the distance between the two neighbours has no
//! direction to push them apart in once they coincide, so a cloth folded
//! flat on itself would stay so. The midpoint form has one at every
//! angle, and unfolds it.
//!
//! The cloth is kept from passing through itself, through the pole and
//! through the ground by moving its particles out of what they have
//! entered (`separate`).
//!
//! The forces are gravity and the air. Each triangle of the grid is
//! pushed along its normal in proportion to its area and to the component
//! of the air's velocity relative to it along that normal, plus a little
//! skin friction along its surface. The air's velocity is the wind, which
//! gusts, and the turbulence in it, for the eddies that make a real flag
//! flutter and that this model otherwise lacks: pockets of air that the
//! wind carries past the cloth, each moving its own way (`Pocket`). A
//! pocket pushes the patch of cloth it passes, not a whole column of it.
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
//!   Kim, T.-Y., Chentanez, N. and Müller-Fischer, M. (2012). Long Range
//!   Attachments - A Method to Simulate Inextensible Clothing in Computer
//!   Games. Eurographics/ACM SIGGRAPH Symposium on Computer Animation,
//!   305-310.
//!   https://doi.org/10.2312/SCA/SCA12/305-310
//!   Jakobsen, T. (2001). Advanced Character Physics. Game Developers
//!   Conference 2001.
//!   https://www.gamedeveloper.com/programming/advanced-character-physics

const std = @import("std");
const math = @import("math.zig");
const Vec3 = math.Vec3;

/// The most particles along the fly (from the pole outward) and down the
/// hoist.
pub const most_columns = 61;
pub const most_rows = 61;
const most = most_columns * most_rows;
/// How many links the halyard below the cloth is a chain of.
const halyard_links = 8;
/// The grid the constants below were chosen for.
const designed_columns = 13;
const designed_rows = 9;

/// The longest time step; a frame longer than this is cut into several.
const longest_step: f64 = 1.0 / 120.0;
const most_steps = 8;
/// Relaxations in a step, for the designed grid; a finer one gets more.
const designed_relaxations = 6;
/// The share of its error each kind of constraint corrects per relaxation.
/// The structural one's is 1 for a fabric that does not stretch, and
/// this for one that stretches the most.
const stretchiest = 0.1;
/// By what share of its length the stretchiest fabric can be drawn out.
const most_stretch = 0.3;
const shear_stiffness = 0.08;
/// The share of those that is left where a constraint is shorter than its
/// rest length. Cloth resists being stretched and hardly resists being
/// pushed together: it buckles, in wrinkles finer than this grid, and so
/// here it shortens.
const compression = 0.1;
/// The same for the flexion constraint of a cloth folded back on itself,
/// and of a gently bent cloth of the stiffest fabric.
const fold_stiffness = 0.6;
const stiffest_bend = 0.1;
/// The share of a particle's velocity that survives a second in still air
/// with no cloth around it: numerical damping, apart from the air's drag.
const velocity_kept_per_second = 0.35;
/// The acceleration of a particle per unit of area of its triangles, per
/// unit of the air's speed against them face-on, and along them, in air
/// that passes at `drag_speed`. Face-on it is great: a flag is so light
/// for its area that it cannot push the air aside, and moves with the air
/// that is against it; along itself it slips through the air freely. The push grows as the square of the air's
/// speed, so that a lull drops the cloth and a gust snatches it up.
const drag_speed = 100.0;
const pressure = 15.0;
const skin_friction = 0.2;
/// How many pockets of air there are, upwind of the cloth and passing it.
const pocket_count = 12;
/// A pocket's speed across the wind, as a share of the wind's, at most.
const pocket_speed = 0.3;
/// A pocket's radius, as a share of the hoist's length: least and most.
const pocket_radius = [2]f64{ 0.3, 0.7 };
/// How far upwind of the pole a pocket starts, in lengths of the fly, at
/// most; and how long it lasts, in seconds, if it does not pass the cloth.
const pocket_run = 2.0;
const pocket_life = 4.0;

/// The width of the ball that a particle is where the cloth meets itself,
/// in cells of the grid.
const thickness = 1.0;
/// A cloth folded flat on itself for this many seconds is caught in
/// itself.
const caught_after = 0.5;
/// How far above the ground a particle is kept, and the share of its
/// sliding speed it loses per step while it lies there.
const ground_clearance = 0.5;
const ground_friction = 0.3;

/// Where the cloth hangs on the pole: from the halyard, a rope. A short
/// length of it runs from `hook`, at the top of the pole, to the cloth's
/// upper corner, and the rest from the cloth's lower corner down to
/// `cleat`, where it is made fast. `top` and `bottom` are where those two
/// corners are when the halyard is taut and the hoist lies straight.
pub const Hoist = struct {
    hook: Vec3,
    top: Vec3,
    bottom: Vec3,
    cleat: Vec3,

    fn between(from: Hoist, to: Hoist, share: f64) Hoist {
        return .{
            .hook = from.hook + math.scale(to.hook - from.hook, share),
            .top = from.top + math.scale(to.top - from.top, share),
            .bottom = from.bottom + math.scale(to.bottom - from.bottom, share),
            .cleat = from.cleat + math.scale(to.cleat - from.cleat, share),
        };
    }
};

/// A round pole: the two ends of its axis, and its radius.
pub const Pole = struct {
    foot: Vec3,
    top: Vec3,
    radius: f64,
};

pub const Air = struct {
    /// The acceleration of gravity.
    gravity: Vec3,
    /// The wind's mean velocity.
    wind: Vec3,
    /// The unit normal of the ground, a plane through the origin that the
    /// cloth cannot pass; null for none.
    ground: ?Vec3 = null,
    /// The pole, which the cloth cannot pass either; null for none.
    pole: ?Pole = null,
    /// How fast the pockets of air in the wind move across it, as a
    /// multiple of the designed speed. At 0 the wind only gusts.
    turbulence: f64 = 1,
};

/// What the cloth is made of.
pub const Fabric = struct {
    /// Its mass per unit of area, as a multiple of the designed one. The
    /// air moves a heavier cloth less.
    weight: f64 = 1,
    /// How much it resists a gentle bend, 0 to 1.
    stiffness: f64 = 0.2,
    /// How readily it stretches, 0 to 1. At 0 it keeps its size.
    stretch: f64 = 0,
    /// How much longer the halyard is than the straight line from the
    /// cloth's lower corner to the cleat, as a share of the hoist's
    /// length: the slack that lets the wind draw the hoist off the pole.
    halyard_slack: f64 = 0.06,
};

/// A pocket of air that moves across the wind as the wind carries it
/// along: an eddy.
const Pocket = struct {
    centre: Vec3,
    /// Its velocity apart from the wind's, at its centre. It falls off
    /// around that as a Gaussian of `radius`.
    velocity: Vec3,
    radius: f64,
    age: f64 = 0,

    fn velocityAt(pocket: Pocket, point: Vec3) Vec3 {
        const away = point - pocket.centre;
        return math.scale(pocket.velocity, @exp(-math.dot(away, away) / (pocket.radius * pocket.radius)));
    }
};

pub const Cloth = struct {
    /// Particles along the fly and down the hoist.
    columns: usize,
    rows: usize,
    /// Row by row from the top, each from the hoist outward: `columns *
    /// rows` of them.
    positions: [most + halyard_links + 1]Vec3,
    /// Where each particle was one step ago.
    previous: [most + halyard_links + 1]Vec3,
    hoist: Hoist,
    /// The length of the last step, which the velocities are measured over.
    last_step: f64 = longest_step,
    time: f64 = 0,
    /// For how long the cloth has been folded flat on itself somewhere
    /// (`folds`), in seconds.
    folded_for: f64 = 0,
    /// Null until the wind first blows.
    pockets: ?[pocket_count]Pocket = null,
    random: std.Random.DefaultPrng = .init(0),

    /// A flat cloth `fly` long, lying from the hoist along `fly_direction`
    /// (a unit vector) and at rest. It has `columns` particles along the
    /// fly, or as near to that as it can have, and as many down the hoist
    /// as make its cells square.
    pub fn init(hoist: Hoist, fly_direction: Vec3, fly: f64, columns: usize) Cloth {
        const across = std.math.clamp(columns, 3, most_columns);
        const cells_down = @as(f64, @floatFromInt(across - 1)) * math.length(hoist.top - hoist.bottom) / fly;
        var cloth: Cloth = .{
            .columns = across,
            .rows = @intFromFloat(std.math.clamp(@round(cells_down) + 1, 3, most_rows)),
            .positions = undefined,
            .previous = undefined,
            .hoist = hoist,
        };
        for (0..cloth.rows) |row| {
            for (0..cloth.columns) |column| {
                const along = fly * @as(f64, @floatFromInt(column)) / @as(f64, @floatFromInt(cloth.columns - 1));
                cloth.positions[row * cloth.columns + column] = cloth.onHoist(hoist, row) + math.scale(fly_direction, along);
            }
        }
        for (cloth.positions[cloth.count()..cloth.hook()], 1..) |*position, link| {
            position.* = hoist.bottom + math.scale(hoist.cleat - hoist.bottom, @as(f64, @floatFromInt(link)) / halyard_links);
        }
        cloth.positions[cloth.hook()] = hoist.hook;
        cloth.previous = cloth.positions;
        return cloth;
    }

    pub fn count(cloth: *const Cloth) usize {
        return cloth.columns * cloth.rows;
    }

    /// The cloth's particles and the halyard's, which follow them: the
    /// halyard's links from the cloth's lower corner down, the last at the
    /// cleat.
    fn total(cloth: *const Cloth) usize {
        return cloth.count() + halyard_links + 1;
    }

    /// The last particle of all: the hook at the top of the pole, which
    /// the cloth's upper corner hangs from by a short length of halyard.
    fn hook(cloth: *const Cloth) usize {
        return cloth.total() - 1;
    }

    /// That length of halyard: the hook, then the cloth's upper corner.
    pub fn upperHalyard(cloth: *const Cloth) [2]Vec3 {
        return .{ cloth.positions[cloth.hook()], cloth.positions[0] };
    }

    /// The cloth's lower corner on the hoist, where the halyard is tied.
    fn lowerCorner(cloth: *const Cloth) usize {
        return (cloth.rows - 1) * cloth.columns;
    }

    /// The halyard, from the cloth's lower corner to the cleat: the
    /// corner, then each link's lower end.
    pub fn halyard(cloth: *const Cloth) [halyard_links + 1]Vec3 {
        var points: [halyard_links + 1]Vec3 = undefined;
        points[0] = cloth.positions[cloth.lowerCorner()];
        @memcpy(points[1..], cloth.positions[cloth.count()..cloth.hook()]);
        return points;
    }

    /// Where a row of the cloth meets a hoist that is straight.
    fn onHoist(cloth: *const Cloth, hoist: Hoist, row: usize) Vec3 {
        const share = @as(f64, @floatFromInt(row)) / @as(f64, @floatFromInt(cloth.rows - 1));
        return hoist.top + math.scale(hoist.bottom - hoist.top, share);
    }

    /// Whether a particle is fixed to the pole: the hook, and the
    /// halyard's end at the cleat. No particle of the cloth is.
    fn tied(cloth: *const Cloth, i: usize) bool {
        return i == cloth.hook() or i == cloth.hook() - 1;
    }

    /// Simulates `seconds` of time. Over it the hoist moves to `hoist`
    /// and the origin moves by `shift` through the air; `fly` is the
    /// cloth's length (the hoist's own length is its height).
    pub fn advance(cloth: *Cloth, seconds: f64, hoist: Hoist, shift: Vec3, fly: f64, air: Air, fabric: Fabric) void {
        if (seconds <= 0) return;
        const steps: usize = @intFromFloat(std.math.clamp(@ceil(seconds / longest_step), 1, most_steps));
        // A frame too long for `most_steps` is simulated in slow motion.
        const step_seconds = @min(seconds / @as(f64, @floatFromInt(steps)), longest_step);
        const from = cloth.hoist;
        const step_shift = math.scale(shift, 1 / @as(f64, @floatFromInt(steps)));
        for (1..steps + 1) |nth| {
            const share = @as(f64, @floatFromInt(nth)) / @as(f64, @floatFromInt(steps));
            cloth.step(step_seconds, Hoist.between(from, hoist, share), step_shift, fly, air, fabric);
        }
        cloth.hoist = hoist;
    }

    fn step(cloth: *Cloth, seconds: f64, hoist: Hoist, shift: Vec3, fly: f64, air: Air, fabric: Fabric) void {
        const columns = cloth.columns;
        const rows = cloth.rows;
        const positions = cloth.positions[0..cloth.total()];
        const previous = cloth.previous[0..cloth.total()];
        // The origin has moved: the same places in the air are now here.
        for (positions, previous) |*position, *was| {
            position.* -= shift;
            was.* -= shift;
        }
        cloth.movePockets(seconds, hoist, shift, fly, air);

        var acceleration: [most + halyard_links + 1]Vec3 = undefined;
        @memset(acceleration[0..cloth.total()], air.gravity);
        cloth.addAirForces(&acceleration, air, fabric.weight, seconds);

        // Verlet integration, corrected for a step that differs in length
        // from the last.
        const kept = std.math.pow(f64, velocity_kept_per_second, seconds) * seconds / cloth.last_step;
        for (positions, previous, 0..) |*position, *was, i| {
            const moved = math.scale(position.* - was.*, kept);
            was.* = position.*;
            position.* = if (i == cloth.hook()) hoist.hook else if (cloth.tied(i)) hoist.cleat else position.* + moved + math.scale(acceleration[i], seconds * seconds);
        }

        const along = fly / @as(f64, @floatFromInt(columns - 1));
        const down = math.length(hoist.top - hoist.bottom) / @as(f64, @floatFromInt(rows - 1));
        const diagonal = @sqrt(along * along + down * down);
        const structural_stiffness = 1 - (1 - stretchiest) * std.math.clamp(fabric.stretch, 0, 1);
        const slack = std.math.clamp(fabric.halyard_slack, 0, 1) * math.length(hoist.top - hoist.bottom);
        const link = (math.length(hoist.bottom - hoist.cleat) + slack) / halyard_links;
        const gentle_bend = stiffest_bend * std.math.clamp(fabric.stiffness, 0, 1);
        // A correction crosses one cell in a relaxation.
        const relaxations = @max(designed_relaxations, designed_relaxations * columns / designed_columns);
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
                    if (column + 2 < columns) cloth.bend(i, i + 1, i + 2, along, gentle_bend);
                    if (row + 2 < rows) cloth.bend(i, i + columns, i + 2 * columns, down, gentle_bend);
                }
            }
            // The halyard: from the hook to the cloth's upper corner, and
            // a chain from its lower corner to the cleat.
            cloth.constrain(cloth.hook(), 0, math.length(hoist.hook - hoist.top), 1);
            var upper = cloth.lowerCorner();
            for (cloth.count()..cloth.hook()) |lower| {
                cloth.constrain(upper, lower, link, 1);
                upper = lower;
            }
            cloth.tether(math.length(hoist.hook - hoist.top), down, link);
            cloth.tetherRows(along * (1 + most_stretch * std.math.clamp(fabric.stretch, 0, 1)));
            // A cloth caught in itself is let through itself, to come
            // free.
            if (cloth.folded_for < caught_after) cloth.separate(@min(along, down));
            if (air.pole) |pole| {
                // Particles kept this far from the axis keep the threads
                // between them, a cell's diagonal long at most, off the
                // pole.
                const reach = @sqrt(pole.radius * pole.radius + diagonal * diagonal / 4);
                const axis = pole.top - pole.foot;
                for (positions, previous, 0..) |*position, *was, i| {
                    if (cloth.tied(i)) continue;
                    // The hoist lies along the pole's surface.
                    const kept_out = if (i % columns == 0 or i >= cloth.count()) pole.radius else reach;
                    const share = std.math.clamp(math.dot(position.* - pole.foot, axis) / math.dot(axis, axis), 0, 1);
                    const out = position.* - (pole.foot + math.scale(axis, share));
                    const distance = math.length(out);
                    if (distance >= kept_out or distance < 1e-9) continue;
                    const outward = math.scale(out, 1 / distance);
                    position.* += math.scale(outward, kept_out - distance);
                    // It neither moves into the pole nor springs off it,
                    // and does not slide freely along it.
                    was.* += math.scale(outward, math.dot(position.* - was.*, outward));
                    was.* += math.scale(position.* - was.*, ground_friction / @as(f64, @floatFromInt(relaxations)));
                }
            }
            if (air.ground) |normal| {
                for (positions, previous, 0..) |*position, *was, i| {
                    if (cloth.tied(i)) continue;
                    const height = math.dot(position.*, normal);
                    if (height >= ground_clearance) continue;
                    position.* += math.scale(normal, ground_clearance - height);
                    // It neither sinks further nor slides freely.
                    was.* += math.scale(normal, ground_clearance - math.dot(was.*, normal));
                    was.* += math.scale(position.* - was.*, ground_friction / @as(f64, @floatFromInt(relaxations)));
                }
            }
        }

        cloth.folded_for = if (cloth.folds() > 0) cloth.folded_for + seconds else 0;
        cloth.last_step = seconds;
        cloth.time += seconds;
    }

    /// Carries the pockets along with the wind, and starts those that
    /// have passed the cloth again upwind of it.
    fn movePockets(cloth: *Cloth, seconds: f64, hoist: Hoist, shift: Vec3, fly: f64, air: Air) void {
        const speed = math.length(air.wind);
        const pole = hoist.top - hoist.bottom;
        const out_of_plane = math.cross(air.wind, pole);
        if (speed < 1e-9 or math.length(out_of_plane) < 1e-9) {
            cloth.pockets = null;
            return;
        }
        const downwind = math.scale(air.wind, 1 / speed);
        const across = math.normalize(out_of_plane);
        const height = math.length(pole);
        const upward = math.scale(pole, 1 / height);
        const middle = math.scale(hoist.top + hoist.bottom, 0.5);
        const random = cloth.random.random();

        const starting = cloth.pockets == null;
        if (starting) cloth.pockets = undefined;
        for (&cloth.pockets.?) |*pocket| {
            if (!starting) {
                pocket.centre += math.scale(air.wind, seconds) - shift;
                pocket.age += seconds;
                const passed = math.dot(pocket.centre - middle, downwind) > fly + pocket.radius;
                if (!passed and pocket.age < pocket_life) continue;
            }
            const radius = height * (pocket_radius[0] + (pocket_radius[1] - pocket_radius[0]) * random.float(f64));
            // Those there from the first are spread along the whole run.
            const run = fly * pocket_run * random.float(f64) - (if (starting) fly * random.float(f64) else 0);
            const side: f64 = if (random.boolean()) 1 else -1;
            pocket.* = .{
                .centre = middle - math.scale(downwind, radius + run) +
                    math.scale(upward, height * (random.float(f64) - 0.5) * 1.2) +
                    math.scale(across, radius * (random.float(f64) - 0.5)),
                .velocity = math.scale(across, side * speed * pocket_speed * (0.4 + 0.6 * random.float(f64))) +
                    math.scale(upward, speed * pocket_speed * 0.5 * (random.float(f64) - 0.5)),
                .radius = radius,
            };
        }
    }

    fn cellNormal(cloth: *const Cloth, row: usize, column: usize) Vec3 {
        const i = row * cloth.columns + column;
        return math.cross(cloth.positions[i + cloth.columns + 1] - cloth.positions[i], cloth.positions[i + cloth.columns] - cloth.positions[i + 1]);
    }

    /// How many pairs of neighbouring cells face opposite ways: the cloth
    /// is folded flat on itself between them. A cloth that flies has
    /// none; one that has passed through itself and is caught has some
    /// for as long as it is caught.
    fn folds(cloth: *const Cloth) usize {
        var found: usize = 0;
        for (0..cloth.rows - 1) |row| {
            for (0..cloth.columns - 1) |column| {
                const normal = cloth.cellNormal(row, column);
                if (column + 2 < cloth.columns and math.dot(normal, cloth.cellNormal(row, column + 1)) < 0) found += 1;
                if (row + 2 < cloth.rows and math.dot(normal, cloth.cellNormal(row + 1, column)) < 0) found += 1;
            }
        }
        return found;
    }

    /// Keeps the cloth from passing through itself. Each particle is a
    /// ball as wide as a cell of the grid, so that the balls of a cell's
    /// four corners leave no way between them, and two balls that meet
    /// are moved apart and lose their speed toward each other. Those of
    /// particles within two places of each other on the grid may meet:
    /// the cloth creases there. The balls are looked up in a hashed grid
    /// of cells one ball wide.
    fn separate(cloth: *Cloth, spacing: f64) void {
        const columns = cloth.columns;
        const apart = thickness * spacing;
        const none = std.math.maxInt(u16);
        const buckets = 16384;
        const Cell = [3]i32;
        const bucketOf = struct {
            fn bucketOf(cell: Cell) usize {
                const hash = @as(u32, @bitCast(cell[0])) *% 73856093 ^ @as(u32, @bitCast(cell[1])) *% 19349663 ^ @as(u32, @bitCast(cell[2])) *% 83492791;
                return hash % buckets;
            }
        }.bucketOf;
        const cellOf = struct {
            fn cellOf(position: Vec3, size: f64) Cell {
                return .{ @intFromFloat(@floor(position[0] / size)), @intFromFloat(@floor(position[1] / size)), @intFromFloat(@floor(position[2] / size)) };
            }
        }.cellOf;

        // The particles of each bucket, as a linked list.
        var first: [buckets]u16 = @splat(none);
        var next: [most]u16 = undefined;
        for (0..cloth.count()) |i| {
            const bucket = bucketOf(cellOf(cloth.positions[i], apart));
            next[i] = first[bucket];
            first[bucket] = @intCast(i);
        }

        for (0..cloth.count()) |a| {
            const home = cellOf(cloth.positions[a], apart);
            var offset: usize = 0;
            while (offset < 27) : (offset += 1) {
                const cell: Cell = .{
                    home[0] + @as(i32, @intCast(offset % 3)) - 1,
                    home[1] + @as(i32, @intCast(offset / 3 % 3)) - 1,
                    home[2] + @as(i32, @intCast(offset / 9)) - 1,
                };
                var b: usize = first[bucketOf(cell)];
                while (b != none) : (b = next[b]) {
                    // Each pair once; a bucket holds other cells' too.
                    if (b <= a) continue;
                    const between = cloth.positions[b] - cloth.positions[a];
                    const square = math.dot(between, between);
                    if (square >= apart * apart or square < 1e-18) continue;
                    const columns_apart = @max(a % columns, b % columns) - @min(a % columns, b % columns);
                    if (b / columns - a / columns <= 2 and columns_apart <= 2) continue;
                    const distance = @sqrt(square);
                    const toward_b = math.scale(between, 1 / distance);
                    const push = math.scale(toward_b, (apart - distance) / 2);
                    // Moved with where they were a step ago, so that
                    // they do not spring apart.
                    cloth.positions[a] -= push;
                    cloth.previous[a] -= push;
                    cloth.positions[b] += push;
                    cloth.previous[b] += push;
                    const closing = math.dot((cloth.positions[a] - cloth.previous[a]) - (cloth.positions[b] - cloth.previous[b]), toward_b);
                    if (closing <= 0) continue;
                    cloth.previous[a] += math.scale(toward_b, closing / 2);
                    cloth.previous[b] -= math.scale(toward_b, closing / 2);
                }
            }
        }
    }

    /// Keeps the cloth from stretching along the fly, in the same way:
    /// each particle is kept no further from the hoist than the cloth is
    /// long between them, `spacing` a cell.
    fn tetherRows(cloth: *Cloth, spacing: f64) void {
        for (0..cloth.rows) |row| {
            const on_hoist = cloth.positions[row * cloth.columns];
            for (1..cloth.columns) |column| {
                const position = &cloth.positions[row * cloth.columns + column];
                const out = position.* - on_hoist;
                const reach = spacing * @as(f64, @floatFromInt(column));
                const distance = math.length(out);
                if (distance > reach) position.* = on_hoist + math.scale(out, reach / distance);
            }
        }
    }

    /// Keeps the line that the cloth hangs on from stretching: the
    /// halyard and, between its two lengths, the hoist. Each particle on
    /// it is kept no further from the hook than the line is long between
    /// them, and no further from the cleat (long-range attachments).
    /// Relaxing the links one by one leaves a line of many links
    /// stretched, and the wind then draws it far off the pole.
    fn tether(cloth: *Cloth, upper: f64, down: f64, link: f64) void {
        const hoist_length = down * @as(f64, @floatFromInt(cloth.rows - 1));
        const whole = upper + hoist_length + link * halyard_links;
        const ends = [2]Vec3{ cloth.positions[cloth.hook()], cloth.positions[cloth.hook() - 1] };
        for (0..cloth.rows + halyard_links - 1) |nth| {
            const on_hoist = nth < cloth.rows;
            const i = if (on_hoist) nth * cloth.columns else cloth.count() + nth - cloth.rows;
            const from_hook = if (on_hoist) upper + down * @as(f64, @floatFromInt(nth)) else upper + hoist_length + link * @as(f64, @floatFromInt(nth - cloth.rows + 1));
            for (ends, [2]f64{ from_hook, whole - from_hook }) |end, reach| {
                const out = cloth.positions[i] - end;
                const distance = math.length(out);
                if (distance > reach) cloth.positions[i] = end + math.scale(out, reach / distance);
            }
        }
    }

    /// Moves two particles along the line between them until they are
    /// `rest` apart, by `stiffness` of the way. A tied particle stays, and
    /// the other moves for both.
    fn constrain(cloth: *Cloth, a: usize, b: usize, rest: f64, stiffness: f64) void {
        const between = cloth.positions[b] - cloth.positions[a];
        const distance = math.length(between);
        if (distance < 1e-9) return;
        const share = if (distance < rest) stiffness * compression else stiffness;
        const correction = math.scale(between, share * (distance - rest) / distance);
        const a_tied = cloth.tied(a);
        const b_tied = cloth.tied(b);
        if (a_tied and b_tied) return;
        if (a_tied) {
            cloth.positions[b] -= correction;
        } else if (b_tied) {
            cloth.positions[a] += correction;
        } else {
            cloth.positions[a] += math.scale(correction, 0.5);
            cloth.positions[b] -= math.scale(correction, 0.5);
        }
    }

    /// Straightens three particles in a row, `spacing` apart, by drawing
    /// the middle one and the midpoint of the other two together: by
    /// `gentle` of the way where they are nearly straight, rising to
    /// `fold_stiffness` where the cloth is folded back on itself and the
    /// middle one is a whole `spacing` from that midpoint.
    fn bend(cloth: *Cloth, a: usize, middle: usize, b: usize, spacing: f64, gentle: f64) void {
        const positions = &cloth.positions;
        const off = positions[middle] - math.scale(positions[a] + positions[b], 0.5);
        const folded = @min(math.length(off) / spacing, 1);
        // Cloth takes a sharp crease as readily as a gentle bend: only a
        // fold nearly flat on itself is resisted.
        const stiffness = gentle + (fold_stiffness - gentle) * std.math.pow(f64, folded, 8);
        if (!cloth.tied(a)) positions[a] += math.scale(off, 0.25 * stiffness);
        if (!cloth.tied(middle)) positions[middle] -= math.scale(off, 0.5 * stiffness);
        if (!cloth.tied(b)) positions[b] += math.scale(off, 0.25 * stiffness);
    }

    /// The air's push on each triangle, shared among its corners.
    fn addAirForces(cloth: *const Cloth, acceleration: *[most + halyard_links + 1]Vec3, air: Air, weight: f64, seconds: f64) void {
        // What the air does to each particle, and the rate (per second)
        // at which it brings the particle to its own velocity.
        var pushes: [most]Vec3 = @splat(.{ 0, 0, 0 });
        var rates: [most]f64 = @splat(0);
        const columns = cloth.columns;
        const rows = cloth.rows;
        const wind = air.wind;
        const t = cloth.time;
        const strength = 1 + 0.28 * @sin(0.9 * t) + 0.17 * @sin(2.3 * t + 1.3);
        // A particle's mass is that of the cloth around it, so a triangle
        // of a finer grid moves its corners as much as one of a coarser.
        const cells: f64 = @floatFromInt((columns - 1) * (rows - 1));
        const per_mass = cells / ((designed_columns - 1) * (designed_rows - 1)) / @max(weight, 0.05);

        for (0..rows - 1) |row| {
            for (0..columns - 1) |column| {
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
                    var moving = math.scale(wind, strength);
                    if (cloth.pockets) |pockets| {
                        const centre = math.scale(a + b + c, 1.0 / 3.0);
                        for (pockets) |pocket| moving += math.scale(pocket.velocityAt(centre), air.turbulence);
                    }
                    const relative = moving - velocity;
                    const face_on = math.dot(relative, normal);
                    const push = math.scale(normal, face_on * pressure) + math.scale(relative - math.scale(normal, face_on), skin_friction);
                    const per_corner = math.length(relative) / drag_speed * twice_area / 2 / 3 * per_mass;
                    for (triangle) |corner| {
                        pushes[corner] += math.scale(push, per_corner);
                        rates[corner] += pressure * per_corner;
                    }
                }
            }
        }
        // The push is taken as it will be at the end of the step
        // (implicitly), not as it is now: the air brings a cloth this
        // light to its own speed in less than a step, and a push taken as
        // it is now would throw the cloth past that speed and back.
        for (0..cloth.count()) |i| acceleration[i] += math.scale(pushes[i], 1 / (1 + seconds * rates[i]));
    }

    /// The cloth's unit normal at a particle, from its neighbours. Which of
    /// its two sides the normal points out of is not defined.
    pub fn normalAt(cloth: *const Cloth, column: usize, row: usize) Vec3 {
        const columns = cloth.columns;
        const left = row * columns + (column -| 1);
        const right = row * columns + @min(column + 1, columns - 1);
        const above = (row -| 1) * columns + column;
        const below = @min(row + 1, cloth.rows - 1) * columns + column;
        const normal = math.cross(cloth.positions[right] - cloth.positions[left], cloth.positions[below] - cloth.positions[above]);
        const length = math.length(normal);
        return if (length < 1e-12) .{ 0, 0, 1 } else math.scale(normal, 1 / length);
    }
};

// ---------------------------------------------------------------------------
// Tests

const testing = std.testing;

/// An upright pole on ground whose normal is z, and the wind along x.
const test_hoist: Hoist = .{ .hook = .{ 0, 0, 38 }, .top = .{ 0, 0, 36 }, .bottom = .{ 0, 0, 18 }, .cleat = .{ 0, 0, 5 } };
const test_fly = 27.0;
const test_air: Air = .{ .gravity = .{ 0, 0, -110 }, .wind = .{ 100, 0, 0 }, .ground = .{ 0, 0, 1 } };
const still_air: Air = .{ .gravity = .{ 0, 0, -110 }, .wind = .{ 0, 0, 0 }, .ground = .{ 0, 0, 1 } };

fn simulate(cloth: *Cloth, seconds: f64, shift_per_second: Vec3, air: Air) void {
    const frame = 1.0 / 60.0;
    var elapsed: f64 = 0;
    while (elapsed < seconds) : (elapsed += frame) {
        cloth.advance(frame, test_hoist, math.scale(shift_per_second, frame), test_fly, air, .{});
    }
}

/// A cloth that has been flying for a while.
fn flying(columns: usize) Cloth {
    var cloth = Cloth.init(test_hoist, .{ 1, 0, 0 }, test_fly, columns);
    simulate(&cloth, 5, .{ 0, 0, 0 }, test_air);
    return cloth;
}

/// The mean place of the fly end (the last column).
fn flyEnd(cloth: *const Cloth) Vec3 {
    var sum: Vec3 = .{ 0, 0, 0 };
    for (0..cloth.rows) |row| sum += cloth.positions[row * cloth.columns + cloth.columns - 1];
    return math.scale(sum, 1 / @as(f64, @floatFromInt(cloth.rows)));
}

test "a flag flies downwind, stays tied to its pole and keeps its size" {
    // Started lying across the wind.
    var cloth = Cloth.init(test_hoist, .{ 0, 1, 0 }, test_fly, designed_columns);
    try testing.expectEqual(@as(usize, designed_rows), cloth.rows);
    simulate(&cloth, 6, .{ 0, 0, 0 }, test_air);

    for (cloth.positions[0..cloth.count()]) |position| for (@as([3]f64, position)) |component| try testing.expect(std.math.isFinite(component));
    try testing.expect(math.length(cloth.positions[0] - test_hoist.hook) < 1.05 * 2.0);
    try testing.expectEqual(test_hoist.cleat, cloth.halyard()[halyard_links]);
    // The halyard holds the lower corner near the pole.
    try testing.expect(math.length(cloth.positions[cloth.lowerCorner()] - test_hoist.bottom) < 0.5 * 18.0);
    // Most of its length lies downwind of the pole, and it is not folded.
    try testing.expect(flyEnd(&cloth)[0] > 0.6 * test_fly);
    try testing.expectEqual(@as(usize, 0), cloth.folds());
    // No thread of it is stretched or crumpled by much.
    const along = test_fly / @as(f64, @floatFromInt(cloth.columns - 1));
    for (0..cloth.rows) |row| {
        for (0..cloth.columns - 1) |column| {
            const i = row * cloth.columns + column;
            const length = math.length(cloth.positions[i + 1] - cloth.positions[i]);
            try testing.expect(length > 0.6 * along and length < 1.25 * along);
        }
    }
}

test "a flag trails behind a pole that is carried through still air" {
    var cloth = Cloth.init(test_hoist, .{ 0, 1, 0 }, test_fly, designed_columns);
    // The pole is carried toward -x: the cloth streams out toward +x.
    var air = still_air;
    air.ground = null;
    simulate(&cloth, 3, .{ -150, 0, 0 }, air);
    try testing.expect(flyEnd(&cloth)[0] > 0.5 * test_fly);
}

test "a flag with no wind hangs, and does not sink into the ground" {
    // A pole so short that the cloth reaches the ground.
    const low: Hoist = .{ .hook = .{ 0, 0, 21 }, .top = .{ 0, 0, 20 }, .bottom = .{ 0, 0, 2 }, .cleat = .{ 0, 0, 1 } };
    var cloth = Cloth.init(low, .{ 1, 0, 0 }, test_fly, designed_columns);
    // A cloth that is perfectly flat cannot buckle, and would stand out
    // from the pole like a board.
    for (cloth.positions[0..cloth.count()], 0..) |*position, i| position[1] += 0.3 * @sin(@as(f64, @floatFromInt(i)));
    cloth.previous = cloth.positions;
    for (0..240) |_| cloth.advance(1.0 / 60.0, low, .{ 0, 0, 0 }, test_fly, still_air, .{});
    var lowest: f64 = std.math.inf(f64);
    for (cloth.positions[0..cloth.count()]) |position| lowest = @min(lowest, position[2]);
    try testing.expect(lowest > ground_clearance - 0.05);
    // It has come down from where it started.
    try testing.expect(flyEnd(&cloth)[2] < 8);
}

test "a long frame is cut into steps, and the normal is a unit vector" {
    var cloth = Cloth.init(test_hoist, .{ 1, 0, 0 }, test_fly, designed_columns);
    cloth.advance(0.5, test_hoist, .{ 0, 0, 0 }, test_fly, test_air, .{});
    try testing.expectApproxEqAbs(most_steps * longest_step, cloth.time, 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 1), math.length(cloth.normalAt(0, 0)), 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 1), math.length(cloth.normalAt(cloth.columns - 1, cloth.rows - 1)), 1e-9);
}

test "a cloth folded through itself comes unfolded" {
    const columns = designed_columns;
    const rows = designed_rows;
    // The fly end drawn back through the cloth: its last columns in
    // reverse order.
    var reversed = flying(columns);
    for (0..rows) |row| std.mem.reverse(Vec3, reversed.positions[row * columns + 8 .. row * columns + 13]);
    // The outer half laid back on the inner half.
    var doubled = flying(columns);
    for (0..rows) |row| {
        for (7..columns) |column| doubled.positions[row * columns + column] = doubled.positions[row * columns + 12 - column];
    }
    // The bottom corner tucked up through the middle.
    var tucked = flying(columns);
    for (5..rows) |row| {
        for (8..columns) |column| tucked.positions[row * columns + column] = tucked.positions[(8 - row) * columns + column];
    }
    for ([_]*Cloth{ &reversed, &doubled, &tucked }) |cloth| {
        cloth.previous = cloth.positions;
        try testing.expect(cloth.folds() > 0);
        simulate(cloth, 3, .{ 0, 0, 0 }, test_air);
        try testing.expectEqual(@as(usize, 0), cloth.folds());
    }
}

test "a finer cloth flies as a coarser one does" {
    var coarse = flying(designed_columns);
    var fine = flying(2 * designed_columns - 1);
    try testing.expectEqual(@as(usize, 2 * designed_rows - 1), fine.rows);
    // Where their fly ends are, on average over a while.
    var apart: Vec3 = .{ 0, 0, 0 };
    const frames = 6 * 60;
    for (0..frames) |_| {
        simulate(&coarse, 1.0 / 60.0, .{ 0, 0, 0 }, test_air);
        simulate(&fine, 1.0 / 60.0, .{ 0, 0, 0 }, test_air);
        apart += flyEnd(&fine) - flyEnd(&coarse);
    }
    try testing.expect(math.length(apart) / frames < 0.25 * test_fly);
}

test "a cloth blown at its pole does not pass through it" {
    // The ties are on the pole's downwind side at first; then the wind
    // turns right round.
    const pole: Pole = .{ .foot = .{ -1.1, 0, 0 }, .top = .{ -1.1, 0, 36 }, .radius = 1.1 };
    var air = test_air;
    air.pole = pole;
    var cloth = Cloth.init(test_hoist, .{ 1, 0, 0 }, test_fly, designed_columns);
    simulate(&cloth, 3, .{ 0, 0, 0 }, air);
    air.wind = .{ -100, 0, 0 };
    for (0..4 * 60) |_| {
        simulate(&cloth, 1.0 / 60.0, .{ 0, 0, 0 }, air);
        for (cloth.positions[0..cloth.count()], 0..) |position, i| {
            if (cloth.tied(i) or i % cloth.columns == 0) continue;
            const out = Vec3{ position[0] - pole.foot[0], position[1], 0 };
            if (position[2] <= pole.top[2]) try testing.expect(math.length(out) > pole.radius);
        }
    }
    // It has gone round the pole to fly the other way, on average.
    var downwind: f64 = 0;
    for (0..6 * 60) |_| {
        simulate(&cloth, 1.0 / 60.0, .{ 0, 0, 0 }, air);
        downwind += flyEnd(&cloth)[0] / (6 * 60);
    }
    try testing.expect(downwind < -0.25 * test_fly);
}
