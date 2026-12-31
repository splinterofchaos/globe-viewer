//! Cloth simulation: a flag flying from its pole (cursor_model.zig).
//!
//! The cloth is a rectangular grid of point masses joined by constraints of
//! three kinds, the topology of Provot's mass-spring cloth: structural
//! (each particle to its neighbours along and across the grid), shear
//! (across each cell's diagonals) and flexion (each to the next but one).
//! It is stepped by Verlet integration, and the constraints are then
//! satisfied by relaxation (Gauss-Seidel projection), which is Jakobsen's
//! scheme. One column of the grid is the hoist, and no particle of the
//! cloth is fixed: it hangs on the halyard (rope.zig), one rope from where
//! it leaves the top of the pole down to the cleat. Every particle of the
//! hoist is made fast to a place on that rope, which is given by its
//! distance along the rope from the rope's upper end (`Hoist`), and a flag
//! is hoisted or hauled down by changing those distances: it slides along
//! the rope. Any number of cloths hang on the one halyard, each at its own
//! distances, and nothing joins one to another, so they may pass and
//! overlap. The halyard may have some slack, and the wind then draws it
//! and the hoists off the pole in an arc. The hoist is the flag's heading,
//! a doubled band of canvas: unlike the rest of the cloth it does not
//! shorten when pushed together, and it does not bend readily.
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
//! skin friction along its surface. The air is simulated too (air.zig):
//! its velocity on a grid about the flags, all of which fly in the one
//! air (`Atmosphere`), into which the wind blows with its gusts and
//! eddies. The air cannot pass through the cloth, the pole
//! or the ground, and goes round them; the cloth is pushed by the air a
//! little way off either of its faces.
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
//!   Perlin, K. (2002). Improving Noise. ACM Transactions on Graphics
//!   21(3), 681-682. (The wind's gusts.)
//!   https://doi.org/10.1145/566654.566636

const std = @import("std");
const math = @import("math.zig");
const air_zig = @import("air.zig");
const rope_zig = @import("rope.zig");
const Vec3 = math.Vec3;

/// The most particles along the fly (from the pole outward) and down the
/// hoist.
pub const most_columns = 61;
pub const most_rows = 61;
const most = most_columns * most_rows;
pub const Halyard = rope_zig.Halyard;
/// How many cloths one halyard carries at most.
pub const most_cloths = 8;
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
/// The share of its rest length up to which a cell's diagonal lengthens
/// freely: that of a square cell sheared by 30 degrees, sqrt(1 + sin 30).
/// A woven cloth shears with little resistance, its threads turning on
/// each other where they cross (trellising), until they are packed
/// against each other and lock. A diagonal that kept its length would be
/// a tie from the top of the hoist to the lower corner of the fly: a flag
/// that sags would be drawn up by it and squashed, narrower at the fly
/// than at the hoist, and not hang as a parallelogram.
const shear_lock = 1.2247;
/// The share of its rest length down to which a constraint shortens
/// freely. Cloth resists being stretched and does not resist being
/// pushed together: it buckles, in wrinkles finer than this grid, and so
/// here it shortens, until those wrinkles are packed and it can no more.
/// A lesser stiffness for the shorter constraint would not do: relaxed
/// step after step it holds its length against any steady load, as a
/// strut does.
const buckled = 0.6;
/// The same for the flexion constraint of a cloth folded back on itself,
/// and of a gently bent cloth of the stiffest fabric.
const fold_stiffness = 0.6;
const stiffest_bend = 0.1;
/// The same for a gentle bend of the heading, the doubled band of canvas
/// along the hoist.
const heading_bend = 0.5;
/// The same for the halyard, which is hauled taut and made fast at the
/// cleat: the tension in it draws each length of it straight between
/// the places where something pulls it aside (`rope_zig.Line.relax`).
const halyard_tension = 0.5;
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
const pressure = 1200.0;
const skin_friction = 16.0;
/// The edge of the cube of air that is simulated about the flag, in
/// lengths of the fly and hoist together.
const air_edge = 2.0;
/// The least that the cloth's weight can be to the air's density, as a
/// multiple of the designed measure: lighter cloth than this is moved as
/// this is.
const lightest = 0.25;
/// The mass of the air that meets a piece of cloth, as a multiple of
/// that piece's mass, for cloth of a "Cloth, Weight" of 1 in air of an
/// "Air density" of 1.
const air_heft = 100.0;
/// The natural logarithm of how many times its own speed the wind
/// reaches in its strongest gust (and one in that many in its deepest
/// lull), and how far the wind veers to either side, in radians, at a
/// "Wind variation" and a "Wind veer" of 1.
const gust_depth = 0.8;
const gust_veer = 0.35;

/// Perlin noise in one dimension (with the fade curve of "Improving
/// Noise"): a smooth curve between -1 and 1 that is 0 at every whole
/// number, where it has a slope of its own, and that does not repeat.
fn wander(x: f64) f64 {
    const knot = @floor(x);
    const along = x - knot;
    const from: i64 = @intFromFloat(knot);
    const fade = along * along * along * (along * (along * 6 - 15) + 10);
    const rising = slopeAt(from) * along;
    const falling = slopeAt(from + 1) * (along - 1);
    // The curve is within a half of 0 before this.
    return 2 * (rising + (falling - rising) * fade);
}

fn slopeAt(knot: i64) f64 {
    const hashed = std.hash.Wyhash.hash(0, std.mem.asBytes(&knot));
    return @as(f64, @floatFromInt(hashed >> 11)) / @as(f64, 1 << 52) - 1;
}
/// The strength of the air's vorticity confinement at a "Turbulence" of 1.
const confinement = 6.0;
/// The speed of the eddies that the wind brings with it, as a share of
/// its own, at a "Turbulence" of 1.
const eddy_speed = 0.25;

/// How many motes show the air, for how many seconds each is carried, and
/// how far from the middle of the hoist they are kept, in lengths of the
/// fly.
pub const mote_count = 700;
const mote_life = 1.5;
const mote_reach = 1.3;

/// The width of the ball that a particle is where the cloth meets itself,
/// in cells of the grid.
const thickness = 1.0;
/// A cloth folded flat on itself for this many seconds is caught in
/// itself, and two neighbouring cells are folded flat where the cosine of
/// the angle between their normals is under `flat_fold`. A cloth that
/// only lies or rubs against itself is not caught: its creases are
/// rounder than that, or do not last.
const caught_after = 1.0;
const flat_fold = -0.8;
/// A cloth is caught in itself, too, if balls of it have met without a
/// break for this many seconds in a wind of at least `breeze`: what
/// flies touches itself in passing, and what has passed through itself (a
/// flag hauled up from a bundle faster than its particles can keep out
/// of each other's way) is held there by its own balls. A cloth that is
/// caught is let through itself until none of its balls have met for
/// `clear_after` seconds: the wind blows it out, and what only comes
/// apart for a moment on its way out is not caught again at once.
///
/// In less wind a cloth lies on itself and is not caught by that. But
/// one that has been hauled since it last blew clear may have passed
/// through itself, and is caught if its balls meet as long; and while a
/// cloth is let through itself the wind blows at `burst` at the least,
/// so that it blows out in still air too, and then hangs again.
const held_after = 0.5;
const clear_after = 0.5;
const burst = 10.0;
const breeze = 3.0;
/// How far above the ground a particle is kept, and the share of its
/// sliding speed it loses per step while it lies there.
const ground_clearance = 0.5;
const ground_friction = 0.3;
/// The same share for a particle against the pole, which is smooth: a
/// cloth wrapped about it slides round it and off it when the wind
/// draws it.
const pole_friction = 0.02;

/// Where a cloth is bent on the halyard: its hoist's upper and lower
/// corners, each as its distance along the halyard from the halyard's
/// origin, the end at the top of the pole. The hoist is as tall as the
/// two are apart.
pub const Hoist = struct {
    top: f64,
    bottom: f64,

    pub fn height(hoist: Hoist) f64 {
        return hoist.bottom - hoist.top;
    }

    pub fn between(from: Hoist, to: Hoist, share: f64) Hoist {
        return .{ .top = from.top + (to.top - from.top) * share, .bottom = from.bottom + (to.bottom - from.bottom) * share };
    }

    /// How far along the halyard a row of a cloth of `rows` is.
    fn row(hoist: Hoist, nth: usize, rows: usize) f64 {
        return hoist.top + hoist.height() * @as(f64, @floatFromInt(nth)) / @as(f64, @floatFromInt(rows - 1));
    }
};

/// How the halyard runs: its two ends, the origin at the top of the pole
/// and then the cleat, how long it is between them, and its thickness.
pub const Run = struct {
    ends: [2]Vec3,
    length: f64,
    width: f64,
};

/// A cloth that flies from the halyard: where its hoist is to be on it,
/// and how long its fly is.
pub const Flown = struct {
    cloth: *Cloth,
    hoist: Hoist,
    fly: f64,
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
    /// A unit vector to where the wind blows, which it has in a calm too:
    /// the way of a burst (`burst`). Null for the way of `wind`.
    downwind: ?Vec3 = null,
    /// The unit normal of the ground, a plane through the origin that the
    /// cloth cannot pass; null for none.
    ground: ?Vec3 = null,
    /// The pole, which the cloth cannot pass either; null for none.
    pole: ?Pole = null,
    /// How turbulent the air is, as a multiple of the designed measure:
    /// the speed of the eddies that the wind brings with it, and how
    /// well the air keeps the eddies that form in it.
    turbulence: f64 = 1,
    /// The air's density, as a multiple of the designed one. Denser air
    /// pushes the cloth harder, and the cloth moves it less.
    density: f64 = 1,
    /// The air goes round the pole. The cloth cannot pass the pole either
    /// way.
    pole_obstructs: bool = true,
    /// How far the wind's speed rises and falls in its gusts and lulls,
    /// and how far it veers to either side of where it blows to, each as
    /// a multiple of the designed measure. At 0 the wind does not.
    wind_variation: f64 = 1,
    wind_veer: f64 = 1,
    /// How many cells of air there are along each edge of the cube of it
    /// that is simulated.
    cells: usize = air_zig.designed_size,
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
    /// How much longer the halyard is than the straight line from its
    /// origin to the cleat, as a share of the hoist's length of a
    /// country's flag: the slack that lets the wind draw the hoists off
    /// the pole.
    halyard_slack: f64 = 0.06,
};

pub const Cloth = struct {
    /// Particles along the fly and down the hoist.
    columns: usize,
    rows: usize,
    /// Row by row from the top, each from the hoist outward: `columns *
    /// rows` of them.
    positions: [most]Vec3,
    /// Where each particle was one step ago.
    previous: [most]Vec3,
    /// Where its hoist was on the halyard when it was last advanced.
    hoist: Hoist,
    /// The length of the last step, which the velocities are measured over.
    last_step: f64 = longest_step,
    /// For how long the cloth has been folded flat on itself somewhere
    /// (`folds`), in seconds.
    folded_for: f64 = 0,
    /// For how long balls of it have met without a break, in a breeze, in
    /// seconds, and how many pairs of them met in the last step.
    touching_for: f64 = 0,
    /// It is caught and let through itself, and for how long none of its
    /// balls have met since, in seconds.
    passing: bool = false,
    clear_for: f64 = 0,
    /// How tall it was at the last step, and whether it has been hauled
    /// since it last blew clear.
    tall: f64 = -1,
    hauled: bool = false,
    met: usize = 0,

    /// A flat cloth `fly` long, its hoist from `top` to `bottom`, lying
    /// along `fly_direction` (a unit vector) and at rest. It has `columns`
    /// particles along the fly, or as near to that as it can have, and as
    /// many down the hoist as make its cells square.
    pub fn init(hoist: Hoist, top: Vec3, bottom: Vec3, fly_direction: Vec3, fly: f64, columns: usize) Cloth {
        const across = std.math.clamp(columns, 3, most_columns);
        var cloth: Cloth = .{
            .columns = across,
            .rows = rowsFor(across, math.length(top - bottom) / fly),
            .positions = undefined,
            .previous = undefined,
            .hoist = hoist,
        };
        cloth.lay(top, bottom, fly_direction, fly);
        return cloth;
    }

    /// How many particles down the hoist make square cells of `columns`
    /// along the fly, on a cloth `tall_per_fly` times as tall as long.
    fn rowsFor(columns: usize, tall_per_fly: f64) usize {
        const cells_down = @as(f64, @floatFromInt(columns - 1)) * tall_per_fly;
        return if (cells_down == cells_down) @intFromFloat(std.math.clamp(@round(cells_down) + 1, 3, most_rows)) else 3;
    }

    /// How many particles along the fly a cloth has while it is `share`
    /// of the size it flies at, of the `full` it has at that size: half
    /// as many cells at half the size, and so on, so that a cell is never
    /// smaller than it is on the flag as it flies. A flag being hoisted is
    /// a few pixels of the screen, and is not worth the whole mesh.
    pub fn columnsAt(full: usize, share: f64) usize {
        const whole = std.math.clamp(full, 3, most_columns);
        if (!(share > 0) or share >= 1) return whole;
        const halvings: usize = @intFromFloat(@min(@floor(-@log2(share)), 16));
        return @max(((whole - 1) >> @intCast(halvings)) + 1, 3);
    }

    /// The cloth as it is and as it moves, on a mesh of `columns`
    /// particles along the fly: each particle is put where the cloth has
    /// its place now (between four of the old ones).
    pub fn remeshed(cloth: *const Cloth, columns: usize, tall_per_fly: f64) Cloth {
        var new = cloth.*;
        new.columns = std.math.clamp(columns, 3, most_columns);
        new.rows = rowsFor(new.columns, tall_per_fly);
        for (0..new.rows) |row| {
            const down = @as(f64, @floatFromInt(row * (cloth.rows - 1))) / @as(f64, @floatFromInt(new.rows - 1));
            const above = @min(@as(usize, @intFromFloat(down)), cloth.rows - 2);
            for (0..new.columns) |column| {
                const along = @as(f64, @floatFromInt(column * (cloth.columns - 1))) / @as(f64, @floatFromInt(new.columns - 1));
                const left = @min(@as(usize, @intFromFloat(along)), cloth.columns - 2);
                const from = above * cloth.columns + left;
                const to = row * new.columns + column;
                const weights = [2]f64{ along - @as(f64, @floatFromInt(left)), down - @as(f64, @floatFromInt(above)) };
                inline for (.{ "positions", "previous" }) |field| {
                    const old = &@field(cloth, field);
                    const upper = old[from] + math.scale(old[from + 1] - old[from], weights[0]);
                    const lower = old[from + cloth.columns] + math.scale(old[from + cloth.columns + 1] - old[from + cloth.columns], weights[0]);
                    @field(new, field)[to] = upper + math.scale(lower - upper, weights[1]);
                }
            }
        }
        return new;
    }

    /// Lays the cloth out flat and at rest, as `init` does.
    fn lay(cloth: *Cloth, top: Vec3, bottom: Vec3, fly_direction: Vec3, fly: f64) void {
        for (0..cloth.rows) |row| {
            const share = @as(f64, @floatFromInt(row)) / @as(f64, @floatFromInt(cloth.rows - 1));
            const on_hoist = top + math.scale(bottom - top, share);
            for (0..cloth.columns) |column| {
                const along = fly * @as(f64, @floatFromInt(column)) / @as(f64, @floatFromInt(cloth.columns - 1));
                cloth.positions[row * cloth.columns + column] = on_hoist + math.scale(fly_direction, along);
            }
        }
        cloth.previous = cloth.positions;
    }

    pub fn count(cloth: *const Cloth) usize {
        return cloth.columns * cloth.rows;
    }

    /// The cloth's lower corner on the hoist.
    fn lowerCorner(cloth: *const Cloth) usize {
        return (cloth.rows - 1) * cloth.columns;
    }

    /// The lengths and stiffnesses that a step's relaxations go by.
    const Measures = struct {
        along: f64,
        down: f64,
        diagonal: f64,
        structural_stiffness: f64,
        gentle_bend: f64,
        relaxations: usize,
    };

    /// Whether every particle has a place that is a number.
    fn sound(cloth: *const Cloth) bool {
        for (cloth.positions[0..cloth.count()], cloth.previous[0..cloth.count()]) |position, was| {
            const sum = position + was;
            if (!std.math.isFinite(sum[0] + sum[1] + sum[2])) return false;
        }
        return true;
    }

    /// Turns the cloth about the origin, with its motion: each place becomes the three dot products of it with
    /// `rows`, the rows of a rotation. For when the space the cloth is
    /// kept in turns under it and it is to stay as it is in the world.
    pub fn turn(cloth: *Cloth, rows: [3]Vec3) void {
        const turned = struct {
            fn turned(by: [3]Vec3, place: Vec3) Vec3 {
                return .{ math.dot(by[0], place), math.dot(by[1], place), math.dot(by[2], place) };
            }
        }.turned;
        for (cloth.positions[0..cloth.count()], cloth.previous[0..cloth.count()]) |*position, *was| {
            position.* = turned(rows, position.*);
            was.* = turned(rows, was.*);
        }
    }

    /// The origin has moved by `shift`: the same places in the air are
    /// now here.
    fn carry(cloth: *Cloth, shift: Vec3) void {
        for (cloth.positions[0..cloth.count()], cloth.previous[0..cloth.count()]) |*position, *was| {
            position.* -= shift;
            was.* -= shift;
        }
    }

    /// Moves the particles as the forces on them have them move, in the
    /// air of `grid`, which has been moved on by the step already. The
    /// cloth is `tall` down its hoist and `fly` long.
    fn move(cloth: *Cloth, seconds: f64, tall: f64, fly: f64, air: Air, fabric: Fabric, grid: *const air_zig.Grid) Measures {
        const columns = cloth.columns;
        const rows = cloth.rows;
        const positions = cloth.positions[0..cloth.count()];
        const previous = cloth.previous[0..cloth.count()];

        cloth.met = 0;
        if (cloth.tall >= 0 and @abs(tall - cloth.tall) > 1e-9) cloth.hauled = true;
        cloth.tall = tall;

        var acceleration: [most]Vec3 = undefined;
        @memset(acceleration[0..cloth.count()], air.gravity);
        cloth.addAirForces(&acceleration, fabric.weight / @max(air.density, 1e-6), seconds, grid);

        // Verlet integration, corrected for a step that differs in length
        // from the last.
        const kept = std.math.pow(f64, velocity_kept_per_second, seconds) * seconds / cloth.last_step;
        for (positions, previous, acceleration[0..cloth.count()]) |*position, *was, pushed| {
            const moved = math.scale(position.* - was.*, kept);
            was.* = position.*;
            position.* += moved + math.scale(pushed, seconds * seconds);
        }

        const along = fly / @as(f64, @floatFromInt(columns - 1));
        const down = @max(tall, 0) / @as(f64, @floatFromInt(rows - 1));
        const diagonal = @sqrt(along * along + down * down);
        const structural_stiffness = 1 - (1 - stretchiest) * std.math.clamp(fabric.stretch, 0, 1);
        return .{
            .along = along,
            .down = down,
            .diagonal = diagonal,
            .structural_stiffness = structural_stiffness,
            .gentle_bend = stiffest_bend * std.math.clamp(fabric.stiffness, 0, 1),
            // A correction crosses one cell in a relaxation.
            .relaxations = @max(designed_relaxations, designed_relaxations * columns / designed_columns),
        };
    }

    /// One relaxation of everything that constrains the particles but
    /// the halyard (`bendOn`).
    fn relax(cloth: *Cloth, air: Air, fabric: Fabric, measures: Measures) void {
        const columns = cloth.columns;
        const rows = cloth.rows;
        const positions = cloth.positions[0..cloth.count()];
        const previous = cloth.previous[0..cloth.count()];
        const along = measures.along;
        const down = measures.down;
        const diagonal = measures.diagonal;
        const structural_stiffness = measures.structural_stiffness;
        const gentle_bend = measures.gentle_bend;
        const relaxations = measures.relaxations;
        {
            for (0..rows) |row| {
                for (0..columns) |column| {
                    const i = row * columns + column;
                    const right = column + 1 < columns;
                    const below = row + 1 < rows;
                    if (right) cloth.constrain(i, i + 1, along, structural_stiffness);
                    if (below) cloth.constrain(i, i + columns, down, structural_stiffness);
                    if (right and below) {
                        cloth.shear(i, i + columns + 1, diagonal);
                        cloth.shear(i + 1, i + columns, diagonal);
                    }
                    if (column + 2 < columns) cloth.bend(i, i + 1, i + 2, gentle_bend);
                    if (row + 2 < rows) cloth.bend(i, i + columns, i + 2 * columns, if (column == 0) heading_bend else gentle_bend);
                    // The heading keeps its length both ways.
                    if (column == 0 and below) cloth.setApart(i, i + columns, down, 1);
                }
            }
            cloth.tetherRows(along * (1 + most_stretch * std.math.clamp(fabric.stretch, 0, 1)));
            // A cloth caught in itself is let through itself, to come
            // free.
            cloth.met = @max(cloth.met, cloth.separate(thickness * @min(along, down), cloth.folded_for < caught_after and !cloth.passing));
            if (air.pole) |pole| {
                // Particles kept this far from the axis keep the threads
                // between them, a cell's diagonal long at most, off the
                // pole.
                const reach = @sqrt(pole.radius * pole.radius + diagonal * diagonal / 4);
                const axis = pole.top - pole.foot;
                for (positions, previous, 0..) |*position, *was, i| {
                    // The hoist is on the halyard, which is itself kept
                    // off the pole.
                    if (i % columns == 0) continue;
                    const kept_out = reach;
                    const share = std.math.clamp(math.dot(position.* - pole.foot, axis) / math.dot(axis, axis), 0, 1);
                    const out = position.* - (pole.foot + math.scale(axis, share));
                    const distance = math.length(out);
                    if (distance >= kept_out or distance < 1e-9) continue;
                    const outward = math.scale(out, 1 / distance);
                    position.* += math.scale(outward, kept_out - distance);
                    // It neither moves into the pole nor springs off it,
                    // and slides along it nearly freely.
                    was.* += math.scale(outward, math.dot(position.* - was.*, outward));
                    was.* += math.scale(position.* - was.*, pole_friction / @as(f64, @floatFromInt(relaxations)));
                }
            }
            if (air.ground) |normal| {
                for (positions, previous) |*position, *was| {
                    const height = math.dot(position.*, normal);
                    if (height >= ground_clearance) continue;
                    position.* += math.scale(normal, ground_clearance - height);
                    // It neither sinks further nor slides freely.
                    was.* += math.scale(normal, ground_clearance - math.dot(was.*, normal));
                    was.* += math.scale(position.* - was.*, ground_friction / @as(f64, @floatFromInt(relaxations)));
                }
            }
        }
    }

    /// Makes every particle of the hoist fast to its place on the
    /// halyard, which is `length` long: the two are brought together,
    /// each moving by its share.
    fn bendOn(cloth: *Cloth, halyard: *Halyard, hoist: Hoist, length: f64) void {
        for (0..cloth.rows) |row| halyard.hold(length, hoist.row(row, cloth.rows), &cloth.positions[row * cloth.columns]);
    }

    /// The end of a step: the hoist is where its places on the halyard
    /// have come to.
    fn finish(cloth: *Cloth, seconds: f64, halyard: *const Halyard, hoist: Hoist, length: f64, windy: bool) void {
        for (0..cloth.rows) |row| cloth.positions[row * cloth.columns] = halyard.at(length, hoist.row(row, cloth.rows));
        cloth.folded_for = if (cloth.folds() > 0) cloth.folded_for + seconds else 0;
        if (cloth.passing) {
            cloth.clear_for = if (cloth.met == 0) cloth.clear_for + seconds else 0;
            if (cloth.clear_for >= clear_after) {
                cloth.passing = false;
                cloth.hauled = false;
                cloth.touching_for = 0;
            }
        } else if (!windy and !cloth.hauled) {
            cloth.touching_for = 0;
        } else {
            cloth.touching_for = if (cloth.met > 0) cloth.touching_for + seconds else 0;
            if (cloth.touching_for >= held_after) {
                cloth.passing = true;
                cloth.clear_for = 0;
            }
        }
        cloth.last_step = seconds;
    }

    /// What the cloth is doing about itself, for a log: how many pairs
    /// of its balls met in the last step, how many of its cells are
    /// folded flat on their neighbours, for how long balls have met and
    /// for how long none have, whether it is let through itself, and the
    /// share of its area that is spread out (a crumpled cloth has little).
    pub const State = struct { met: usize, folds: usize, touching_for: f64, clear_for: f64, passing: bool, hauled: bool, spread: f64 };

    pub fn state(cloth: *const Cloth) State {
        var area: f64 = 0;
        for (0..cloth.rows - 1) |row| {
            for (0..cloth.columns - 1) |column| area += math.length(cloth.cellNormal(row, column)) / 2;
        }
        // Its cells are square, as tall as the hoist's share of each.
        const cell = cloth.tall / @as(f64, @floatFromInt(cloth.rows - 1));
        const whole = cell * cell * @as(f64, @floatFromInt((cloth.rows - 1) * (cloth.columns - 1)));
        return .{ .met = cloth.met, .folds = cloth.folds(), .touching_for = cloth.touching_for, .clear_for = cloth.clear_for, .passing = cloth.passing, .hauled = cloth.hauled, .spread = if (whole > 0) area / whole else 0 };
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
                if (column + 2 < cloth.columns and foldedFlat(normal, cloth.cellNormal(row, column + 1))) found += 1;
                if (row + 2 < cloth.rows and foldedFlat(normal, cloth.cellNormal(row + 1, column))) found += 1;
            }
        }
        return found;
    }

    fn foldedFlat(normal: Vec3, next: Vec3) bool {
        return math.dot(normal, next) < flat_fold * math.length(normal) * math.length(next);
    }

    /// Keeps the cloth from passing through itself. Each particle is a
    /// ball as wide as a cell of the grid, so that the balls of a cell's
    /// four corners leave no way between them, and two balls that meet
    /// are moved apart and lose their speed toward each other. Those of
    /// particles within two places of each other on the grid may meet:
    /// the cloth creases there. The balls are looked up in a hashed grid
    /// of cells one ball wide.
    ///
    /// `apart` is the width of a ball. The answer is how many pairs of
    /// balls met; with `part` false they are counted and left.
    fn separate(cloth: *Cloth, apart: f64, part: bool) usize {
        const columns = cloth.columns;
        var met: usize = 0;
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
                // A particle that has flown off, or whose place is not a
                // number, is in the outermost cell and not out of range.
                var cell: Cell = undefined;
                inline for (0..3) |axis| {
                    const whole = @floor(position[axis] / size);
                    cell[axis] = if (std.math.isNan(whole)) 0 else @intFromFloat(std.math.clamp(whole, -1e9, 1e9));
                }
                return cell;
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
                    met += 1;
                    if (!part) continue;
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
        return met;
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

    /// Moves two particles along the line between them until they are
    /// `rest` apart, by `stiffness` of the way; two that are nearer than
    /// that are left, unless they are nearer than `buckled` of it, and
    /// are then moved that far apart.
    fn constrain(cloth: *Cloth, a: usize, b: usize, rest: f64, stiffness: f64) void {
        const between = cloth.positions[b] - cloth.positions[a];
        const distance = math.length(between);
        if (distance < 1e-9) return;
        const kept = if (distance < rest) rest * buckled else rest;
        if (distance < rest and distance >= kept) return;
        cloth.setApart(a, b, kept, stiffness);
    }

    /// Keeps a cell's diagonal, `rest` long in a square cell, between
    /// `buckled` and `shear_lock` of that length: the cell shears freely
    /// until its threads lock.
    fn shear(cloth: *Cloth, a: usize, b: usize, rest: f64) void {
        const distance = math.length(cloth.positions[b] - cloth.positions[a]);
        const kept = std.math.clamp(distance, rest * buckled, rest * shear_lock);
        if (kept != distance) cloth.setApart(a, b, kept, shear_stiffness);
    }

    /// Moves two particles along the line between them until they are
    /// `kept` apart, by `stiffness` of the way, whichever way that is.
    fn setApart(cloth: *Cloth, a: usize, b: usize, kept: f64, stiffness: f64) void {
        const between = cloth.positions[b] - cloth.positions[a];
        const distance = math.length(between);
        if (distance < 1e-9) return;
        const correction = math.scale(between, stiffness * (distance - kept) / distance);
        cloth.positions[a] += math.scale(correction, 0.5);
        cloth.positions[b] -= math.scale(correction, 0.5);
    }

    /// Straightens three particles in a row by drawing the middle one and
    /// the midpoint of the other two together: by `gentle` of the way
    /// where they are nearly straight, rising to `fold_stiffness` where
    /// the cloth is folded back on itself and the middle one is as far
    /// from that midpoint as from the other two. The measure is of the
    /// angle, whatever the lengths: a cloth pushed together (`buckled`)
    /// is unfolded as one at its full length is.
    fn bend(cloth: *Cloth, a: usize, middle: usize, b: usize, gentle: f64) void {
        const positions = &cloth.positions;
        const off = positions[middle] - math.scale(positions[a] + positions[b], 0.5);
        const arms = (math.length(positions[a] - positions[middle]) + math.length(positions[b] - positions[middle])) / 2;
        if (arms < 1e-9) return;
        const folded = @min(math.length(off) / arms, 1);
        // Cloth takes a sharp crease as readily as a gentle bend: only a
        // fold nearly flat on itself is resisted.
        const stiffness = gentle + (fold_stiffness - gentle) * std.math.pow(f64, folded, 8);
        positions[a] += math.scale(off, 0.25 * stiffness);
        positions[middle] -= math.scale(off, 0.5 * stiffness);
        positions[b] += math.scale(off, 0.25 * stiffness);
    }

    /// The air's push on each triangle, shared among its corners.
    fn addAirForces(cloth: *const Cloth, acceleration: *[most]Vec3, weight: f64, seconds: f64, grid: *const air_zig.Grid) void {
        // What the air does to each particle, and the rate (per second)
        // at which it brings the particle to its own velocity.
        var pushes: [most]Vec3 = @splat(.{ 0, 0, 0 });
        var rates: [most]f64 = @splat(0);
        const columns = cloth.columns;
        const rows = cloth.rows;
        // A particle's mass is that of the cloth around it, so a triangle
        // of a finer grid moves its corners as much as one of a coarser.
        const cells: f64 = @floatFromInt((columns - 1) * (rows - 1));
        const per_mass = cells / ((designed_columns - 1) * (designed_rows - 1)) / @max(weight, lightest);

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
                    // The air a little way off either face: at the cloth
                    // itself the air has been made to move with the cloth.
                    const centre = math.scale(a + b + c, 1.0 / 3.0);
                    const off = math.scale(normal, 1.5 * grid.cell);
                    const moving = math.scale(grid.sample(centre + off) + grid.sample(centre - off), 0.5);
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

/// The air about the flags of one halyard, which all of them fly in:
/// each is in the others' wake.
pub const Atmosphere = struct {
    grid: air_zig.Grid = undefined,
    /// The cube that `grid` took the place of, while its air is carried
    /// over into a cube of another size.
    replaced: air_zig.Grid = undefined,
    /// Whether the air has been set blowing: `grid` is nothing before.
    started: bool = false,
    time: f64 = 0,
    /// Motes that the air carries, to show how it moves: where each is
    /// and for how long it has been carried, in seconds.
    motes: [mote_count]Vec3 = @splat(.{ 0, 0, 0 }),
    mote_ages: [mote_count]f32 = @splat(std.math.inf(f32)),
    random: std.Random.DefaultPrng = .init(0),

    /// The wind as it comes to the cube of air: steady but for its gusts
    /// and for eddies that it carries along, which are waves in its
    /// velocity across itself.
    const Oncoming = struct {
        wind: Vec3,
        downwind: Vec3,
        across: Vec3,
        upward: Vec3,
        /// The eddies' speed, and how far the wind has carried them.
        eddies: f64,
        carried: f64,

        fn at(context: *const anyopaque, place: Vec3) Vec3 {
            const oncoming: *const Oncoming = @ptrCast(@alignCast(context));
            if (oncoming.eddies == 0) return oncoming.wind;
            const s = math.dot(place, oncoming.downwind) - oncoming.carried;
            const a = math.dot(place, oncoming.across);
            const u = math.dot(place, oncoming.upward);
            const sideways = 0.6 * @sin(0.23 * s + 0.11 * u) + 0.4 * @sin(0.41 * s - 0.19 * u + 0.13 * a + 2.0);
            const lifting = 0.5 * @sin(0.29 * s + 0.17 * a + 1.0) + 0.3 * @sin(0.53 * s - 0.23 * a + 0.07 * u);
            return oncoming.wind + math.scale(oncoming.across, oncoming.eddies * sideways) + math.scale(oncoming.upward, oncoming.eddies * lifting);
        }
    };

    /// Moves the air on by a step: the wind blows into it, and it goes
    /// round the pole, the ground and the `cloths` that fly in it. The
    /// air is about `span`, the top and the bottom of the hoists of them
    /// all, and `fly` is the longest of them.
    fn blow(atmosphere: *Atmosphere, seconds: f64, span: [2]Vec3, shift: Vec3, fly: f64, air: Air, weight: f64, cloths: []const Flown) void {
        const speed = math.length(air.wind);
        const pole = span[0] - span[1];
        const height = math.length(pole);
        const t = atmosphere.time;
        atmosphere.time += seconds;
        const upward: Vec3 = if (height > 1e-9) math.scale(pole, 1 / height) else .{ 0, 0, 1 };
        // The wind gusts and lulls, and veers to either side of where it
        // blows to, as Perlin noise in time and not by a rhythm. A gust
        // multiplies the wind's speed by as much as a lull of the same
        // depth divides it, so that no lull stills the wind.
        const strength = @exp(air.wind_variation * gust_depth * (wander(t / 6.0) + 0.5 * wander(t / 1.9 + 17)) / 1.5);
        const veer = air.wind_veer * gust_veer * (wander(t / 8.0 + 31) + 0.5 * wander(t / 2.7 + 47)) / 1.5;
        const steady = math.scale(air.wind, @cos(veer)) + math.scale(math.cross(upward, air.wind), @sin(veer));
        const sideways = math.cross(steady, upward);
        const oncoming: Oncoming = .{
            .wind = math.scale(steady, strength),
            .downwind = if (speed > 1e-9) math.scale(steady, 1 / speed) else .{ 0, 0, 0 },
            .across = if (math.length(sideways) > 1e-9) math.normalize(sideways) else .{ 0, 0, 0 },
            .upward = upward,
            .eddies = speed * eddy_speed * air.turbulence,
            .carried = speed * t,
        };
        const wind: air_zig.Wind = .{ .context = &oncoming, .at = Oncoming.at };
        const grid = &atmosphere.grid;
        const centre = math.scale(span[0] + span[1], 0.5);
        const edge = air_edge * (fly + height);
        // A cube of quite another size, as when a second flag is hoisted
        // under the first, or of other cells, is a new grid; the slack in
        // a halyard is no such change. The air goes on in it as it was:
        // air that started again as the plain wind would let every flag
        // drop and fill anew. A grid is too large to copy by way of the
        // stack.
        const cells = std.math.clamp(air.cells, air_zig.least_size, air_zig.most_size);
        const resized = @abs(grid.cell * @as(f64, @floatFromInt(grid.size)) - edge) > 0.2 * edge;
        if (!atmosphere.started) {
            grid.init(centre, edge, air.cells, wind);
            atmosphere.started = true;
        } else if (grid.size != cells or resized) {
            @memcpy(std.mem.asBytes(&atmosphere.replaced), std.mem.asBytes(grid));
            grid.initFrom(&atmosphere.replaced, centre, edge, air.cells, wind);
        }
        grid.centre = centre;
        grid.advect(seconds, shift, confinement * air.turbulence, wind);
        // Where cloth and air meet, the two share their momentum: the
        // cloth takes from the air the share that its mass is of both.
        const hold = weight / (weight + air.density * air_heft);
        obstruct(grid, cloths, seconds, shift, air, hold);
        grid.project();
        obstruct(grid, cloths, seconds, shift, air, hold);
    }

    /// Carries the motes along with the air. One that has been carried
    /// for `mote_life`, has left the air about the flag or has met the
    /// ground starts again somewhere in that air.
    fn carryMotes(atmosphere: *Atmosphere, seconds: f64, span: [2]Vec3, shift: Vec3, fly: f64, air: Air) void {
        const centre = math.scale(span[0] + span[1], 0.5);
        const reach = mote_reach * fly;
        const random = atmosphere.random.random();
        for (&atmosphere.motes, &atmosphere.mote_ages) |*mote, *age| {
            mote.* += math.scale(atmosphere.grid.sample(mote.*), seconds) - shift;
            age.* += @floatCast(seconds);
            const grounded = if (air.ground) |normal| math.dot(mote.*, normal) < 0 else false;
            if (age.* < mote_life and math.length(mote.* - centre) < reach and !grounded) continue;
            // Anywhere in a ball: a place in its cube that is in it.
            while (true) {
                const from_centre: Vec3 = .{ 2 * random.float(f64) - 1, 2 * random.float(f64) - 1, 2 * random.float(f64) - 1 };
                if (math.dot(from_centre, from_centre) > 1) continue;
                mote.* = centre + math.scale(from_centre, reach);
                break;
            }
            // Not all at once the next time.
            age.* = if (std.math.isInf(age.*)) mote_life * random.float(f32) else 0;
        }
    }

    /// The air's velocity at a place; none before the air has been set
    /// blowing.
    pub fn airAt(atmosphere: *const Atmosphere, place: Vec3) Vec3 {
        return if (atmosphere.started) atmosphere.grid.sample(place) else .{ 0, 0, 0 };
    }

    /// Turns the motes about the origin, as `Cloth.turn` turns a cloth.
    pub fn turn(atmosphere: *Atmosphere, rows: [3]Vec3) void {
        for (&atmosphere.motes) |*mote| mote.* = .{ math.dot(rows[0], mote.*), math.dot(rows[1], mote.*), math.dot(rows[2], mote.*) };
    }

    /// Imposes the pole, the ground and the cloths on the air.
    fn obstruct(grid: *air_zig.Grid, cloths: []const Flown, seconds: f64, shift: Vec3, air: Air, hold: f64) void {
        if (air.ground) |normal| {
            // The ground is at rest; the grid is carried over it.
            for (0..grid.cells()) |i| {
                if (math.dot(grid.place(i), normal) < 0) grid.obstructSolid(i, .{ 0, 0, 0 });
            }
        }
        if (air.pole) |pole| if (air.pole_obstructs) {
            const carried = math.scale(shift, 1 / seconds);
            // No more steps than cross the cube, whatever the pole and the cell are.
            const across = 4 * @as(f64, @floatFromInt(grid.size));
            const wanted = @ceil(2 * math.length(pole.top - pole.foot) / grid.cell);
            const steps: usize = @intFromFloat(if (std.math.isNan(wanted)) across else std.math.clamp(wanted, 1, across));
            for (0..steps + 1) |step_along| {
                const share = @as(f64, @floatFromInt(step_along)) / @as(f64, @floatFromInt(steps));
                if (grid.cellAt(pole.foot + math.scale(pole.top - pole.foot, share))) |i| grid.obstructSolid(i, carried);
            }
        };
        for (cloths) |flown| {
            const cloth = flown.cloth;
            const columns = cloth.columns;
            for (0..cloth.rows - 1) |row| {
                for (0..columns - 1) |column| {
                    const i = row * columns + column;
                    for ([2][3]usize{ .{ i, i + 1, i + columns + 1 }, .{ i, i + columns + 1, i + columns } }) |triangle| {
                        const a = cloth.positions[triangle[0]];
                        const b = cloth.positions[triangle[1]];
                        const c = cloth.positions[triangle[2]];
                        const area_normal = math.cross(b - a, c - a);
                        if (math.length(area_normal) < 1e-9) continue;
                        var velocity: Vec3 = .{ 0, 0, 0 };
                        for (triangle) |corner| velocity += cloth.positions[corner] - cloth.previous[corner];
                        grid.obstructSheet(math.scale(a + b + c, 1.0 / 3.0), math.normalize(area_normal), math.scale(velocity, 1 / (3 * cloth.last_step)), hold);
                    }
                }
            }
        }
    }
};

/// Simulates `seconds` of the halyard and of the cloths that fly from it,
/// in the one air. Over that time the halyard's ends move to `run.ends`,
/// each cloth's hoist slides along the halyard to where `flown` has it,
/// and the origin moves by `shift` through the air. The air is simulated
/// about `span`, where the flags' hoists reach from and to when they hang
/// straight, and `reach` is the longest fly among them. What the halyard
/// cannot pass is `shaft`: `shaft.keptOut(place, clear)` is `place`, moved
/// out of it until it is `clear` of its surface.
///
/// The halyard and the cloths are relaxed turn about, so that each
/// relaxation of one has the other where it now is. Nothing joins one
/// cloth to another.
pub fn advance(halyard: *Halyard, flown: []const Flown, atmosphere: *Atmosphere, seconds: f64, run: Run, span: [2]Vec3, reach: f64, shift: Vec3, set: Air, fabric: Fabric, shaft: anytype) void {
    if (!(seconds > 0)) return;
    const flying = flown[0..@min(flown.len, most_cloths)];
    const steps: usize = @intFromFloat(std.math.clamp(@ceil(seconds / longest_step), 1, most_steps));
    // A frame too long for `most_steps` is simulated in slow motion.
    const step_seconds = @min(seconds / @as(f64, @floatFromInt(steps)), longest_step);
    const step_shift = math.scale(shift, 1 / @as(f64, @floatFromInt(steps)));
    const ends_from = [2]Vec3{ halyard.positions[0], halyard.positions[Halyard.particles - 1] };
    var from: [most_cloths]Hoist = undefined;
    for (flying, from[0..flying.len]) |each, *was| was.* = each.cloth.hoist;
    for (1..steps + 1) |nth| {
        const share = @as(f64, @floatFromInt(nth)) / @as(f64, @floatFromInt(steps));
        const ends = [2]Vec3{ ends_from[0] + math.scale(run.ends[0] - ends_from[0], share), ends_from[1] + math.scale(run.ends[1] - ends_from[1], share) };
        // The wind, or a burst of it while a cloth is let through itself.
        var air = set;
        if (math.length(set.wind) < burst) {
            for (flying) |each| {
                if (!each.cloth.passing) continue;
                const way = set.downwind orelse if (math.length(set.wind) > 1e-9) math.normalize(set.wind) else Vec3{ 1, 0, 0 };
                air.wind = math.scale(way, burst);
                break;
            }
        }
        // A halyard or a cloth that has come to no number is laid out
        // anew, before the air meets it.
        halyard.mend(ends);
        var now: [most_cloths]Hoist = undefined;
        for (flying, 0..) |each, which| {
            now[which] = Hoist.between(from[which], each.hoist, share);
            if (each.cloth.sound()) continue;
            const top = halyard.at(run.length, now[which].top);
            const hung = halyard.at(run.length, now[which].bottom) - top;
            const downwind = air.wind - math.scale(hung, math.dot(air.wind, hung) / @max(math.dot(hung, hung), 1e-12));
            each.cloth.lay(top, top + hung, if (math.length(downwind) > 1e-9) math.normalize(downwind) else .{ 1, 0, 0 }, each.fly);
        }
        for (flying) |each| each.cloth.carry(step_shift);
        atmosphere.blow(step_seconds, span, step_shift, reach, air, fabric.weight, flying);
        atmosphere.carryMotes(step_seconds, span, step_shift, reach, air);
        halyard.begin(step_seconds, ends, step_shift, air.gravity, atmosphere);

        var measures: [most_cloths]Cloth.Measures = undefined;
        var rounds: usize = 0;
        for (flying, 0..) |each, which| {
            measures[which] = each.cloth.move(step_seconds, now[which].height(), each.fly, air, fabric, &atmosphere.grid);
            rounds = @max(rounds, measures[which].relaxations);
        }
        // A halyard that carries nothing is relaxed as a rope alone is.
        if (rounds == 0) rounds = rope_zig.relaxations_in_step;
        const of_halyard = (rope_zig.relaxations_in_step + rounds - 1) / rounds;
        for (0..rounds) |round| {
            for (0..of_halyard) |turn| halyard.relax(ends, run.length, run.width, shaft, if (turn == 0) halyard_tension else 0);
            for (flying, 0..) |each, which| {
                if (round < measures[which].relaxations) each.cloth.relax(air, fabric, measures[which]);
                each.cloth.bendOn(halyard, now[which], run.length);
            }
        }
        // The halyard keeps its length and stays off the pole whatever
        // the cloths have drawn it to, and the hoists are then on it.
        halyard.relax(ends, run.length, run.width, shaft, 0);
        halyard.finish(step_seconds, ends);
        for (flying, 0..) |each, which| each.cloth.finish(step_seconds, halyard, now[which], run.length, math.length(set.wind) >= breeze);
    }
    for (flying) |each| each.cloth.hoist = each.hoist;
}

// ---------------------------------------------------------------------------
// Tests

const testing = std.testing;

test "a cloth has fewer cells while it is small, and keeps its shape on another mesh" {
    try testing.expectEqual(@as(usize, 31), Cloth.columnsAt(31, 1));
    try testing.expectEqual(@as(usize, 31), Cloth.columnsAt(31, 0.6));
    try testing.expectEqual(@as(usize, 16), Cloth.columnsAt(31, 0.5));
    try testing.expectEqual(@as(usize, 16), Cloth.columnsAt(31, 0.3));
    try testing.expectEqual(@as(usize, 8), Cloth.columnsAt(31, 0.25));
    try testing.expectEqual(@as(usize, 3), Cloth.columnsAt(31, 0.01));
    try testing.expectEqual(@as(usize, 31), Cloth.columnsAt(31, 0));

    const fine = Cloth.init(.{ .top = 2, .bottom = 20 }, .{ 0, 0, 36 }, .{ 0, 0, 18 }, .{ 1, 0, 0 }, 27, 31);
    const coarse = fine.remeshed(16, 18.0 / 27.0);
    try testing.expectEqual(@as(usize, 16), coarse.columns);
    try testing.expectEqual(@as(usize, 11), coarse.rows);
    const again = coarse.remeshed(31, 18.0 / 27.0);
    try testing.expectEqual(fine.rows, again.rows);
    // A flat cloth is the same flat cloth on any mesh.
    for (fine.positions[0..fine.count()], again.positions[0..again.count()]) |was, is| {
        try testing.expect(math.length(was - is) < 1e-9);
    }
}

/// An upright pole on ground whose normal is z, and the wind along x: the
/// halyard from 38 up the pole down to 5, and a flag 18 tall whose upper
/// corner is 2 along it.
const test_run: Run = .{ .ends = .{ .{ 0, 0, 38 }, .{ 0, 0, 5 } }, .length = 33, .width = 0.2 };
const test_hoist: Hoist = .{ .top = 2, .bottom = 20 };
const test_fly = 27.0;
const test_air: Air = .{ .gravity = .{ 0, 0, -110 }, .wind = .{ 100, 0, 0 }, .ground = .{ 0, 0, 1 } };
const still_air: Air = .{ .gravity = .{ 0, 0, -110 }, .wind = .{ 0, 0, 0 }, .ground = .{ 0, 0, 1 } };

/// Nothing that a halyard cannot pass.
const NoShaft = struct {
    pub fn keptOut(_: NoShaft, place: Vec3, _: f64) Vec3 {
        return place;
    }
};

/// A halyard, the air about it and one cloth that flies from it.
const Rig = struct {
    halyard: Halyard,
    atmosphere: Atmosphere = .{},
    cloth: Cloth,
    run: Run = test_run,
    hoist: Hoist = test_hoist,

    fn init(fly_direction: Vec3, columns: usize) Rig {
        return .{
            .halyard = .init(test_run.ends),
            .cloth = .init(test_hoist, .{ 0, 0, 36 }, .{ 0, 0, 18 }, fly_direction, test_fly, columns),
        };
    }

    fn simulate(rig: *Rig, seconds: f64, shift_per_second: Vec3, air: Air) void {
        const tick = 1.0 / 60.0;
        var elapsed: f64 = 0;
        while (elapsed < seconds) : (elapsed += tick) rig.frame(tick, shift_per_second, air);
    }

    fn frame(rig: *Rig, seconds: f64, shift_per_second: Vec3, air: Air) void {
        const span = [2]Vec3{ rig.run.ends[0] - Vec3{ 0, 0, rig.hoist.top }, rig.run.ends[0] - Vec3{ 0, 0, rig.hoist.bottom } };
        advance(&rig.halyard, &.{.{ .cloth = &rig.cloth, .hoist = rig.hoist, .fly = test_fly }}, &rig.atmosphere, seconds, rig.run, span, test_fly, math.scale(shift_per_second, seconds), air, .{}, NoShaft{});
    }

    /// A cloth that has been flying for a while.
    fn flying(columns: usize) Rig {
        var rig: Rig = .init(.{ 1, 0, 0 }, columns);
        rig.simulate(5, .{ 0, 0, 0 }, test_air);
        return rig;
    }
};

/// The mean place of the fly end (the last column).
fn flyEnd(cloth: *const Cloth) Vec3 {
    var sum: Vec3 = .{ 0, 0, 0 };
    for (0..cloth.rows) |row| sum += cloth.positions[row * cloth.columns + cloth.columns - 1];
    return math.scale(sum, 1 / @as(f64, @floatFromInt(cloth.rows)));
}

test "a flag flies downwind, stays on its halyard and keeps its size" {
    // Started lying across the wind.
    var rig: Rig = .init(.{ 0, 1, 0 }, designed_columns);
    const cloth = &rig.cloth;
    try testing.expectEqual(@as(usize, designed_rows), cloth.rows);
    rig.simulate(6, .{ 0, 0, 0 }, test_air);

    for (cloth.positions[0..cloth.count()]) |position| for (@as([3]f64, position)) |component| try testing.expect(std.math.isFinite(component));
    // The halyard's ends are where they were made fast, and each row of
    // the hoist is at its distance along the halyard.
    try testing.expectEqual(test_run.ends[0], rig.halyard.positions[0]);
    try testing.expectEqual(test_run.ends[1], rig.halyard.positions[Halyard.particles - 1]);
    for (0..cloth.rows) |row| {
        const on_halyard = rig.halyard.at(test_run.length, test_hoist.row(row, cloth.rows));
        try testing.expect(math.length(cloth.positions[row * cloth.columns] - on_halyard) < 1e-9);
    }
    // A halyard with no slack is a straight line, and holds the hoist by
    // the pole.
    try testing.expect(math.length(cloth.positions[cloth.lowerCorner()] - Vec3{ 0, 0, 18 }) < 0.5);
    // Most of its length lies downwind of the pole, and it is not folded.
    try testing.expect(flyEnd(cloth)[0] > 0.6 * test_fly);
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
    var rig: Rig = .init(.{ 0, 1, 0 }, designed_columns);
    // The pole is carried toward -x: the cloth streams out toward +x.
    var air = still_air;
    air.ground = null;
    rig.simulate(3, .{ -150, 0, 0 }, air);
    try testing.expect(flyEnd(&rig.cloth)[0] > 0.5 * test_fly);
}

test "a flag with no wind hangs, and does not sink into the ground" {
    // A pole so short that the cloth reaches the ground.
    var rig: Rig = .init(.{ 1, 0, 0 }, designed_columns);
    rig.run = .{ .ends = .{ .{ 0, 0, 21 }, .{ 0, 0, 1 } }, .length = 20, .width = 0.2 };
    rig.hoist = .{ .top = 1, .bottom = 19 };
    rig.halyard = .init(rig.run.ends);
    rig.cloth = .init(rig.hoist, .{ 0, 0, 20 }, .{ 0, 0, 2 }, .{ 1, 0, 0 }, test_fly, designed_columns);
    const cloth = &rig.cloth;
    // A cloth that is perfectly flat cannot buckle, and would stand out
    // from the pole like a board.
    for (cloth.positions[0..cloth.count()], 0..) |*position, i| position[1] += 0.3 * @sin(@as(f64, @floatFromInt(i)));
    cloth.previous = cloth.positions;
    rig.simulate(4, .{ 0, 0, 0 }, still_air);
    var lowest: f64 = std.math.inf(f64);
    for (cloth.positions[0..cloth.count()], 0..) |position, i| {
        // The hoist is where the halyard is.
        if (i % cloth.columns != 0) lowest = @min(lowest, position[2]);
    }
    try testing.expect(lowest > ground_clearance - 0.05);
    // It has come down from where it started.
    try testing.expect(flyEnd(cloth)[2] < 8);
}

test "a long frame is cut into steps, and the normal is a unit vector" {
    var rig: Rig = .init(.{ 1, 0, 0 }, designed_columns);
    rig.frame(0.5, .{ 0, 0, 0 }, test_air);
    try testing.expectApproxEqAbs(most_steps * longest_step, rig.atmosphere.time, 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 1), math.length(rig.cloth.normalAt(0, 0)), 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 1), math.length(rig.cloth.normalAt(rig.cloth.columns - 1, rig.cloth.rows - 1)), 1e-9);
}

test "a cloth folded through itself comes unfolded" {
    const columns = designed_columns;
    const rows = designed_rows;
    // The fly end drawn back through the cloth: its last columns in
    // reverse order.
    var reversed: Rig = .flying(columns);
    for (0..rows) |row| std.mem.reverse(Vec3, reversed.cloth.positions[row * columns + 8 .. row * columns + 13]);
    // The outer half laid back on the inner half.
    var doubled: Rig = .flying(columns);
    for (0..rows) |row| {
        for (7..columns) |column| doubled.cloth.positions[row * columns + column] = doubled.cloth.positions[row * columns + 12 - column];
    }
    // The bottom corner tucked up through the middle.
    var tucked: Rig = .flying(columns);
    for (5..rows) |row| {
        for (8..columns) |column| tucked.cloth.positions[row * columns + column] = tucked.cloth.positions[(8 - row) * columns + column];
    }
    for ([_]*Rig{ &reversed, &doubled, &tucked }) |rig| {
        rig.cloth.previous = rig.cloth.positions;
        try testing.expect(rig.cloth.folds() > 0);
        rig.simulate(3, .{ 0, 0, 0 }, test_air);
        // A cloth that flies creases flat for a moment now and then; one
        // that is caught stays so.
        for (0..120) |_| {
            rig.frame(1.0 / 60.0, .{ 0, 0, 0 }, test_air);
            try testing.expect(rig.cloth.folded_for < 0.25);
        }
    }
}

test "a cloth hauled up from a bundle at the cleat flies clear of itself" {
    // In slow motion ("Simulation speed"), a hoist is few steps long.
    const tick = 0.3 / 60.0;
    const fabric: Fabric = .{ .weight = 0.1, .stiffness = 0, .stretch = 0.1 };
    const aspect = test_fly / test_hoist.height();
    const bundle: Hoist = .{ .top = test_run.length - 0.05 * test_hoist.height(), .bottom = test_run.length };
    var worst: usize = 0;
    for ([_]Vec3{ .{ 100, 0, 0 }, .{ 70, 70, 0 }, .{ 0, 100, 0 }, .{ -100, 0, 0 }, .{ 40, -90, 0 }, .{ 250, 0, 0 } }) |wind| {
        var air = test_air;
        air.wind = wind;
        air.density = 20;
        air.turbulence = 1.5;
        var halyard: Halyard = .init(test_run.ends);
        var atmosphere: Atmosphere = .{};
        var cloth: Cloth = .init(bundle, halyard.at(test_run.length, bundle.top), halyard.at(test_run.length, bundle.bottom), .{ 1, 0, 0 }, aspect * bundle.height(), 30);
        // Hauled up in a third of a second, and then left to fly.
        for (0..1200) |frame| {
            const hoist = Hoist.between(bundle, test_hoist, @min(@as(f64, @floatFromInt(frame + 1)) / 18, 1));
            const span = [2]Vec3{ test_run.ends[0] - Vec3{ 0, 0, hoist.top }, test_run.ends[0] - Vec3{ 0, 0, hoist.bottom } };
            advance(&halyard, &.{.{ .cloth = &cloth, .hoist = hoist, .fly = aspect * hoist.height() }}, &atmosphere, tick, test_run, span, test_fly, .{ 0, 0, 0 }, air, fabric, NoShaft{});
        }
        worst = @max(worst, cloth.met + cloth.folds() + @intFromBool(cloth.passing));
    }
    try testing.expectEqual(@as(usize, 0), worst);
}

test "in still air a cloth hauled up from a bundle is blown out by a burst, and then hangs" {
    const tick = 0.3 / 60.0;
    const fabric: Fabric = .{ .weight = 0.1, .stiffness = 0, .stretch = 0.1 };
    const aspect = test_fly / test_hoist.height();
    const bundle: Hoist = .{ .top = test_run.length - 0.05 * test_hoist.height(), .bottom = test_run.length };
    var halyard: Halyard = .init(test_run.ends);
    var atmosphere: Atmosphere = .{};
    var cloth: Cloth = .init(bundle, halyard.at(test_run.length, bundle.top), halyard.at(test_run.length, bundle.bottom), .{ 1, 0, 0 }, aspect * bundle.height(), 30);
    var furthest: f64 = 0;
    var bursts: usize = 0;
    for (0..4000) |frame| {
        const hoist = Hoist.between(bundle, test_hoist, @min(@as(f64, @floatFromInt(frame + 1)) / 18, 1));
        const span = [2]Vec3{ test_run.ends[0] - Vec3{ 0, 0, hoist.top }, test_run.ends[0] - Vec3{ 0, 0, hoist.bottom } };
        const was = cloth.passing;
        advance(&halyard, &.{.{ .cloth = &cloth, .hoist = hoist, .fly = aspect * hoist.height() }}, &atmosphere, tick, test_run, span, test_fly, .{ 0, 0, 0 }, still_air, fabric, NoShaft{});
        if (cloth.passing and !was) bursts += 1;
        furthest = @max(furthest, flyEnd(&cloth)[0]);
    }
    // It was caught once, blew out downwind, and hangs by the halyard
    // again with nothing to blow it.
    try testing.expectEqual(@as(usize, 1), bursts);
    try testing.expect(!cloth.passing and !cloth.hauled);
    try testing.expect(furthest > 0.6 * test_fly);
    try testing.expect(flyEnd(&cloth)[0] < 0.3 * test_fly);
}

test "a cloth crumpled into a ball at its fly end blows out flat" {
    const fabric: Fabric = .{ .weight = 0.1, .stiffness = 0, .stretch = 0.1 };
    var air = test_air;
    air.density = 20;
    air.turbulence = 1.5;
    air.wind = .{ 230, 0, 0 };
    var halyard: Halyard = .init(test_run.ends);
    var atmosphere: Atmosphere = .{};
    var cloth: Cloth = .init(test_hoist, .{ 0, 0, 36 }, .{ 0, 0, 18 }, .{ 1, 0, 0 }, test_fly, 30);
    const span = [2]Vec3{ test_run.ends[0] - Vec3{ 0, 0, test_hoist.top }, test_run.ends[0] - Vec3{ 0, 0, test_hoist.bottom } };
    const flown = [_]Flown{.{ .cloth = &cloth, .hoist = test_hoist, .fly = test_fly }};
    for (0..600) |_| advance(&halyard, &flown, &atmosphere, 0.005, test_run, span, test_fly, .{ 0, 0, 0 }, air, fabric, NoShaft{});
    // The outer half of it, every particle put somewhere in a ball two
    // cells wide.
    var random = std.Random.DefaultPrng.init(7);
    const centre = cloth.positions[(cloth.rows / 2) * cloth.columns + cloth.columns / 2];
    const cell = test_fly / @as(f64, @floatFromInt(cloth.columns - 1));
    for (0..cloth.rows) |row| {
        for (cloth.columns / 2..cloth.columns) |column| {
            const r = random.random();
            cloth.positions[row * cloth.columns + column] = centre + math.scale(Vec3{ r.float(f64) - 0.5, r.float(f64) - 0.5, r.float(f64) - 0.5 }, 2 * cell);
        }
    }
    cloth.previous = cloth.positions;
    for (0..2400) |_| advance(&halyard, &flown, &atmosphere, 0.005, test_run, span, test_fly, .{ 0, 0, 0 }, air, fabric, NoShaft{});
    // How much of its area the outer half has: a crumpled cloth has
    // little.
    var area: f64 = 0;
    for (0..cloth.rows - 1) |row| {
        for (cloth.columns / 2..cloth.columns - 1) |column| area += math.length(cloth.cellNormal(row, column)) / 2;
    }
    const whole = test_hoist.height() * cell * @as(f64, @floatFromInt(cloth.columns - 1 - cloth.columns / 2));
    try testing.expect(area > 0.8 * whole);
    try testing.expect(!cloth.passing and cloth.folds() == 0);
    try testing.expect(flyEnd(&cloth)[0] > 0.6 * test_fly);
}

test "a finer cloth flies as a coarser one does" {
    var coarse: Rig = .flying(designed_columns);
    var fine: Rig = .flying(2 * designed_columns - 1);
    try testing.expectEqual(@as(usize, 2 * designed_rows - 1), fine.cloth.rows);
    // Where their fly ends are, on average over a while.
    var apart: Vec3 = .{ 0, 0, 0 };
    const frames = 6 * 60;
    for (0..frames) |_| {
        coarse.frame(1.0 / 60.0, .{ 0, 0, 0 }, test_air);
        fine.frame(1.0 / 60.0, .{ 0, 0, 0 }, test_air);
        apart += flyEnd(&fine.cloth) - flyEnd(&coarse.cloth);
    }
    try testing.expect(math.length(apart) / frames < 0.25 * test_fly);
}

test "a cloth blown at its pole does not pass through it" {
    // The halyard is on the pole's downwind side at first; then the wind
    // turns right round.
    const pole: Pole = .{ .foot = .{ -1.1, 0, 0 }, .top = .{ -1.1, 0, 36 }, .radius = 1.1 };
    var air = test_air;
    air.pole = pole;
    var rig: Rig = .init(.{ 1, 0, 0 }, designed_columns);
    const cloth = &rig.cloth;
    rig.simulate(3, .{ 0, 0, 0 }, air);
    air.wind = .{ -100, 0, 0 };
    for (0..4 * 60) |_| {
        rig.frame(1.0 / 60.0, .{ 0, 0, 0 }, air);
        for (cloth.positions[0..cloth.count()], 0..) |position, i| {
            if (i % cloth.columns == 0) continue;
            const out = Vec3{ position[0] - pole.foot[0], position[1], 0 };
            if (position[2] <= pole.top[2]) try testing.expect(math.length(out) > pole.radius);
        }
    }
    // It has gone round the pole to fly the other way, on average.
    var downwind: f64 = 0;
    for (0..6 * 60) |_| {
        rig.frame(1.0 / 60.0, .{ 0, 0, 0 }, air);
        downwind += flyEnd(cloth)[0] / (6 * 60);
    }
    try testing.expect(downwind < -0.25 * test_fly);
}

test "a slack halyard is drawn off the pole by its flag, and no farther than its slack allows" {
    var rig: Rig = .init(.{ 1, 0, 0 }, designed_columns);
    rig.run.length = 33 + 0.06 * 18;
    var farthest: f64 = 0;
    for (0..300) |tick| {
        rig.frame(1.0 / 60.0, .{ 0, 0, 0 }, test_air);
        if (tick < 60) continue;
        for (rig.halyard.positions) |position| farthest = @max(farthest, @sqrt(position[0] * position[0] + position[1] * position[1]));
    }
    // The farthest that a line of that length can be from its chord.
    const bow = @sqrt(rig.run.length * rig.run.length - 33.0 * 33.0) / 2;
    try testing.expect(farthest > 0.2 * bow);
    try testing.expect(farthest <= bow + 1e-6);
}

test "three cloths fly from one halyard, and one slides past another" {
    // A halyard 55 long: a cloth 18 by 27 at the top, one 15 by 22 under
    // it, and a third that is hauled from the cleat up past the second to
    // the top, shrinking the first out of its way.
    const run: Run = .{ .ends = .{ .{ 0, 0, 60 }, .{ 0, 0, 5 } }, .length = 55, .width = 0.2 };
    const hoists = [3]Hoist{ .{ .top = 2, .bottom = 20 }, .{ .top = 23, .bottom = 38 }, .{ .top = 54, .bottom = 55 } };
    const flies = [3]f64{ 27, 22, 1.5 };
    var halyard: Halyard = .init(run.ends);
    var atmosphere: Atmosphere = .{};
    var cloths: [3]Cloth = undefined;
    for (&cloths, hoists, flies) |*cloth, hoist, fly| {
        cloth.* = .init(hoist, halyard.at(run.length, hoist.top), halyard.at(run.length, hoist.bottom), .{ 1, 0, 0 }, fly, designed_columns);
    }
    var air = test_air;
    air.pole = .{ .foot = .{ 0, 0, 0 }, .top = run.ends[0], .radius = 0 };
    const span = [2]Vec3{ .{ 0, 0, 58 }, .{ 0, 0, 22 } };
    const frames = 240;
    for (0..frames) |frame| {
        // The third is hauled up over the second half of the first second.
        const hauled = std.math.clamp((@as(f64, @floatFromInt(frame)) - 30) / 30, 0, 1);
        const third = Hoist.between(hoists[2], .{ .top = 2, .bottom = 17 }, hauled);
        const flown = [3]Flown{
            .{ .cloth = &cloths[0], .hoist = hoists[0], .fly = flies[0] },
            .{ .cloth = &cloths[1], .hoist = hoists[1], .fly = flies[1] },
            .{ .cloth = &cloths[2], .hoist = third, .fly = third.height() * 1.5 },
        };
        advance(&halyard, &flown, &atmosphere, 1.0 / 60.0, run, span, 27, .{ 0, 0, 0 }, air, .{}, NoShaft{});
        for (flown) |each| {
            // Every corner is where its distance along the halyard is.
            const corner = each.cloth.positions[each.cloth.lowerCorner()];
            try testing.expect(math.length(corner - halyard.at(run.length, each.hoist.bottom)) < 1e-9);
            try testing.expect(math.length(each.cloth.positions[0] - halyard.at(run.length, each.hoist.top)) < 1e-9);
        }
    }
    // The halyard is 55 long between ends 55 apart: it is by the pole.
    for (halyard.positions) |position| try testing.expect(@sqrt(position[0] * position[0] + position[1] * position[1]) < 1e-6);
    // All three fly, the third from where the first is.
    for (&cloths, [3]f64{ 27, 22, 22.5 }) |*cloth, fly| try testing.expect(flyEnd(cloth)[0] > 0.5 * fly);
    try testing.expect(@abs(cloths[2].positions[0][2] - 58) < 1e-6);
}

test "a cloth that has come to no number is laid out anew" {
    var rig: Rig = .flying(designed_columns);
    rig.cloth.positions[40] = @splat(std.math.nan(f64));
    rig.simulate(1, .{ 0, 0, 0 }, test_air);
    for (rig.cloth.positions[0..rig.cloth.count()]) |position| try testing.expect(std.math.isFinite(position[0] + position[1] + position[2]));
    for (rig.halyard.positions) |position| try testing.expect(std.math.isFinite(position[0] + position[1] + position[2]));
}
