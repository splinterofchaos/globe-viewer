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
//! particles and constraints, which is one line from a hook at the top of
//! the pole down to a cleat. The line runs beside the hoist, and the hoist
//! is made fast to it at its two corners (`hoist_ties`); the hoist is
//! free of it between them. The halyard has some slack, and the wind
//! draws it and the hoist off the pole in an arc. The hoist is the
//! flag's heading, a doubled band of canvas: unlike the rest of the cloth
//! it does not shorten when pushed together, and it does not bend
//! readily. Its corners so stay as far apart as the line between them is
//! long, and that length of the line is not left slack.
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
//! its velocity on a grid about the flag, into which the wind blows with
//! its gusts and eddies. The air cannot pass through the cloth, the pole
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
const Vec3 = math.Vec3;

/// The most particles along the fly (from the pole outward) and down the
/// hoist.
pub const most_columns = 61;
pub const most_rows = 61;
const most = most_columns * most_rows;
/// How many links the halyard below the cloth is a chain of.
const halyard_links = 8;
/// The places at which the hoist is made fast to the halyard, spread
/// evenly from its upper corner to its lower one.
const hoist_ties = 2;
/// The cloth's particles and the halyard's: a particle of the halyard
/// beside each row of the cloth but the first and the last, where the
/// cloth's corner is that particle; the links below; and the hook.
const most_particles = most + (most_rows - 2) + halyard_links + 1;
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
/// the places where something pulls it aside (the cloth's corners).
/// Its links only keep their lengths, which leaves a line of them as
/// ready to lie crooked as straight, so the tension is given here.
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
/// that piece's mass, for cloth of a "Cloth weight" of 1 in air of an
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
/// How far above the ground a particle is kept, and the share of its
/// sliding speed it loses per step while it lies there.
const ground_clearance = 0.5;
const ground_friction = 0.3;
/// The same share for a particle against the pole, which is smooth: a
/// cloth wrapped about it slides round it and off it when the wind
/// draws it.
const pole_friction = 0.02;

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
    /// The length of the halyard from the cloth's lower corner to the
    /// cleat, for a halyard that carries something on the way and so does
    /// not run straight there; null for one that does.
    rope: ?f64 = null,
    /// Where the halyard goes on to past the hook, and past the cleat,
    /// when what are the hook and the cleat to this cloth are places on a
    /// longer halyard that carries another cloth too.
    above: ?Onward = null,
    below: ?Onward = null,

    /// The end of a halyard that goes on, and how long it is from there
    /// to this cloth's end of it.
    pub const Onward = struct { end: Vec3, length: f64 };

    fn between(from: Hoist, to: Hoist, share: f64) Hoist {
        return .{
            .hook = from.hook + math.scale(to.hook - from.hook, share),
            .top = from.top + math.scale(to.top - from.top, share),
            .bottom = from.bottom + math.scale(to.bottom - from.bottom, share),
            .cleat = from.cleat + math.scale(to.cleat - from.cleat, share),
            .rope = to.rope,
            .above = to.above,
            .below = to.below,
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
    /// How much longer the halyard is than the straight line from the
    /// cloth's lower corner to the cleat, as a share of the hoist's
    /// length: the slack that lets the wind draw the hoist off the pole.
    halyard_slack: f64 = 0.06,
};

pub const Cloth = struct {
    /// Particles along the fly and down the hoist.
    columns: usize,
    rows: usize,
    /// Row by row from the top, each from the hoist outward: `columns *
    /// rows` of them.
    positions: [most_particles]Vec3,
    /// Where each particle was one step ago.
    previous: [most_particles]Vec3,
    hoist: Hoist,
    /// The length of the last step, which the velocities are measured over.
    last_step: f64 = longest_step,
    time: f64 = 0,
    /// For how long the cloth has been folded flat on itself somewhere
    /// (`folds`), in seconds.
    folded_for: f64 = 0,
    /// The air about the flag, once it has been set blowing. Of two
    /// cloths on one halyard only the upper one's is in use
    /// (`advanceTogether`).
    air: air_zig.Grid = undefined,
    air_started: bool = false,
    /// Motes that the air carries, to show how it moves: where each is
    /// and for how long it has been carried, in seconds.
    motes: [mote_count]Vec3 = @splat(.{ 0, 0, 0 }),
    mote_ages: [mote_count]f32 = @splat(std.math.inf(f32)),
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
        for (1..cloth.rows - 1) |row| cloth.positions[cloth.rope(row)] = cloth.onHoist(hoist, row);
        for (cloth.positions[cloth.links()..cloth.hook()], 1..) |*position, link| {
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
    /// halyard beside the hoist (`rope`), its links from the cloth's lower
    /// corner down, the last at the cleat, and the hook.
    fn total(cloth: *const Cloth) usize {
        return cloth.links() + halyard_links + 1;
    }

    /// The halyard's particle beside a row of the cloth. At the first row
    /// and the last it is the cloth's own corner.
    fn rope(cloth: *const Cloth, row: usize) usize {
        if (row == 0) return 0;
        if (row == cloth.rows - 1) return cloth.lowerCorner();
        return cloth.count() + row - 1;
    }

    /// The first of the halyard's links below the cloth.
    fn links(cloth: *const Cloth) usize {
        return cloth.count() + cloth.rows - 2;
    }

    /// The halyard where it runs beside the hoist, from the cloth's upper
    /// corner to its lower one: `rows` points, in `points`.
    pub fn hoistRope(cloth: *const Cloth, points: *[most_rows]Vec3) []const Vec3 {
        for (0..cloth.rows) |row| points[row] = cloth.positions[cloth.rope(row)];
        return points[0..cloth.rows];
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
        @memcpy(points[1..], cloth.positions[cloth.links()..cloth.hook()]);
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

    /// Simulates `seconds` of two cloths on one halyard, `lower` under
    /// `upper`: the halyard goes from `upper`'s lower corner on to
    /// `lower`'s upper corner and from `lower`'s lower corner to the
    /// cleat. To each cloth the other's corner is the end of its own
    /// length of the halyard (its cleat to `upper`, its hook to `lower`),
    /// and the two are relaxed together, turn about, so that each
    /// relaxation of one has the other's corner where it now is. Both fly
    /// in one air, which is `upper`'s and is about the two of them: each
    /// is in the other's wake, and `upper`'s motes show the air of both.
    pub fn advanceTogether(upper: *Cloth, lower: *Cloth, seconds: f64, hoists: [2]Hoist, shift: Vec3, flies: [2]f64, air: Air, fabric: Fabric) void {
        if (seconds <= 0) return;
        const steps: usize = @intFromFloat(std.math.clamp(@ceil(seconds / longest_step), 1, most_steps));
        const step_seconds = @min(seconds / @as(f64, @floatFromInt(steps)), longest_step);
        const cloths = [2]*Cloth{ upper, lower };
        const from = [2]Hoist{ upper.hoist, lower.hoist };
        const step_shift = math.scale(shift, 1 / @as(f64, @floatFromInt(steps)));
        for (1..steps + 1) |nth| {
            const share = @as(f64, @floatFromInt(nth)) / @as(f64, @floatFromInt(steps));
            var now: [2]Hoist = undefined;
            var measures: [2]Measures = undefined;
            for (cloths, 0..) |cloth, which| {
                now[which] = Hoist.between(from[which], hoists[which], share);
                cloth.carry(step_shift);
            }
            // The air's cube is about where the two hoists hang at rest:
            // the lower one's own place swings with the upper cloth's
            // corner, and a cube centred by it would carry all its air
            // about with that corner.
            const down = now[0].bottom - now[0].top;
            const under = math.length(now[1].hook - now[1].top) + math.length(now[1].top - now[1].bottom);
            const span = [2]Vec3{ now[0].top, now[0].bottom + math.scale(down, under / @max(math.length(down), 1e-9)) };
            const fly = @max(flies[0], flies[1]);
            upper.blow(step_seconds, span, step_shift, fly, air, fabric.weight, &.{ upper, lower });
            upper.carryMotes(step_seconds, span, step_shift, fly, air);
            for (cloths, 0..) |cloth, which| {
                measures[which] = cloth.move(step_seconds, now[which], flies[which], air, fabric, &upper.air);
            }
            for (0..@max(measures[0].relaxations, measures[1].relaxations)) |_| {
                upper.positions[upper.hook() - 1] = lower.positions[0];
                upper.relax(now[0], air, fabric, measures[0]);
                lower.positions[lower.hook()] = upper.positions[upper.lowerCorner()];
                lower.relax(now[1], air, fabric, measures[1]);
            }
            // The two cloths' ends of the length of halyard between them
            // are where the other cloth's corner now is: the last
            // relaxation of each moved its corner after the other's end
            // had been put there.
            upper.positions[upper.hook() - 1] = lower.positions[0];
            lower.positions[lower.hook()] = upper.positions[upper.lowerCorner()];
            for (cloths) |cloth| cloth.finish(step_seconds);
        }
        upper.hoist = hoists[0];
        lower.hoist = hoists[1];
    }

    fn step(cloth: *Cloth, seconds: f64, hoist: Hoist, shift: Vec3, fly: f64, air: Air, fabric: Fabric) void {
        const measures = cloth.begin(seconds, hoist, shift, fly, air, fabric);
        for (0..measures.relaxations) |_| cloth.relax(hoist, air, fabric, measures);
        cloth.finish(seconds);
    }

    /// The lengths and stiffnesses that a step's relaxations go by.
    const Measures = struct {
        along: f64,
        down: f64,
        diagonal: f64,
        link: f64,
        structural_stiffness: f64,
        gentle_bend: f64,
        relaxations: usize,
    };

    /// The start of a step: the air moves on, and the particles move as
    /// the forces on them have them move.
    fn begin(cloth: *Cloth, seconds: f64, hoist: Hoist, shift: Vec3, fly: f64, air: Air, fabric: Fabric) Measures {
        cloth.carry(shift);
        const span = [2]Vec3{ hoist.top, hoist.bottom };
        cloth.blow(seconds, span, shift, fly, air, fabric.weight, &.{cloth});
        cloth.carryMotes(seconds, span, shift, fly, air);
        return cloth.move(seconds, hoist, fly, air, fabric, &cloth.air);
    }

    /// The origin has moved by `shift`: the same places in the air are
    /// now here.
    /// Makes the air and the motes of `other` this cloth's own, as they
    /// are: for a cloth that takes the place of `other` as the one whose
    /// air it is.
    pub fn takeAir(cloth: *Cloth, other: *const Cloth) void {
        @memcpy(std.mem.asBytes(&cloth.air), std.mem.asBytes(&other.air));
        cloth.air_started = other.air_started;
        @memcpy(&cloth.motes, &other.motes);
        @memcpy(&cloth.mote_ages, &other.mote_ages);
    }

    /// Turns the cloth about the origin, with its motion and the hoist it
    /// last hung on: each place becomes the three dot products of it with
    /// `rows`, the rows of a rotation. For when the space the cloth is
    /// kept in turns under it and it is to stay as it is in the world.
    pub fn turn(cloth: *Cloth, rows: [3]Vec3) void {
        const turned = struct {
            fn turned(by: [3]Vec3, place: Vec3) Vec3 {
                return .{ math.dot(by[0], place), math.dot(by[1], place), math.dot(by[2], place) };
            }
        }.turned;
        for (cloth.positions[0..cloth.total()], cloth.previous[0..cloth.total()]) |*position, *was| {
            position.* = turned(rows, position.*);
            was.* = turned(rows, was.*);
        }
        for (&cloth.motes) |*mote| mote.* = turned(rows, mote.*);
        cloth.hoist.hook = turned(rows, cloth.hoist.hook);
        cloth.hoist.top = turned(rows, cloth.hoist.top);
        cloth.hoist.bottom = turned(rows, cloth.hoist.bottom);
        cloth.hoist.cleat = turned(rows, cloth.hoist.cleat);
    }

    fn carry(cloth: *Cloth, shift: Vec3) void {
        for (cloth.positions[0..cloth.total()], cloth.previous[0..cloth.total()]) |*position, *was| {
            position.* -= shift;
            was.* -= shift;
        }
    }

    /// Moves the particles as the forces on them have them move, in the
    /// air of `grid`, which has been moved on by the step already.
    fn move(cloth: *Cloth, seconds: f64, hoist: Hoist, fly: f64, air: Air, fabric: Fabric, grid: *const air_zig.Grid) Measures {
        const columns = cloth.columns;
        const rows = cloth.rows;
        const positions = cloth.positions[0..cloth.total()];
        const previous = cloth.previous[0..cloth.total()];

        var acceleration: [most_particles]Vec3 = undefined;
        @memset(acceleration[0..cloth.total()], air.gravity);
        cloth.addAirForces(&acceleration, fabric.weight / @max(air.density, 1e-6), seconds, grid);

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
        const link = (hoist.rope orelse math.length(hoist.bottom - hoist.cleat) + slack) / halyard_links;
        return .{
            .along = along,
            .down = down,
            .diagonal = diagonal,
            .link = link,
            .structural_stiffness = structural_stiffness,
            .gentle_bend = stiffest_bend * std.math.clamp(fabric.stiffness, 0, 1),
            // A correction crosses one cell in a relaxation.
            .relaxations = @max(designed_relaxations, designed_relaxations * columns / designed_columns),
        };
    }

    /// One relaxation of everything that constrains the particles.
    fn relax(cloth: *Cloth, hoist: Hoist, air: Air, fabric: Fabric, measures: Measures) void {
        const columns = cloth.columns;
        const rows = cloth.rows;
        const positions = cloth.positions[0..cloth.total()];
        const previous = cloth.previous[0..cloth.total()];
        const along = measures.along;
        const down = measures.down;
        const diagonal = measures.diagonal;
        const link = measures.link;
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
                        cloth.constrain(i, i + columns + 1, diagonal, shear_stiffness);
                        cloth.constrain(i + 1, i + columns, diagonal, shear_stiffness);
                    }
                    if (column + 2 < columns) cloth.bend(i, i + 1, i + 2, gentle_bend);
                    if (row + 2 < rows) cloth.bend(i, i + columns, i + 2 * columns, if (column == 0) heading_bend else gentle_bend);
                    // The heading keeps its length both ways.
                    if (column == 0 and below) cloth.setApart(i, i + columns, down, 1);
                }
            }
            // The halyard: from the hook to the cloth's upper corner,
            // beside the hoist, which is made fast to it at the ties, and
            // a chain from the cloth's lower corner to the cleat.
            cloth.constrain(cloth.hook(), 0, math.length(hoist.hook - hoist.top), 1);
            for (0..rows - 1) |row| cloth.constrain(cloth.rope(row), cloth.rope(row + 1), down, 1);
            for (1..hoist_ties - 1) |tie| {
                const row = tie * (rows - 1) / (hoist_ties - 1);
                if (row == 0 or row == rows - 1) continue;
                cloth.constrain(cloth.rope(row), row * columns, 0, 1);
            }
            var upper = cloth.lowerCorner();
            for (cloth.links()..cloth.hook()) |lower| {
                cloth.constrain(upper, lower, link, 1);
                upper = lower;
            }
            // Taut between the corners, and from the lower one down.
            for (0..rows - 2) |row| cloth.bend(cloth.rope(row), cloth.rope(row + 1), cloth.rope(row + 2), halyard_tension);
            for (0..halyard_links - 1) |nth| {
                const first = if (nth == 0) cloth.lowerCorner() else cloth.links() + nth - 1;
                cloth.bend(first, cloth.links() + nth, cloth.links() + nth + 1, halyard_tension);
            }
            cloth.tether(math.length(hoist.hook - hoist.top), down, link, hoist.above, hoist.below);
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
                    // and slides along it nearly freely.
                    was.* += math.scale(outward, math.dot(position.* - was.*, outward));
                    was.* += math.scale(position.* - was.*, pole_friction / @as(f64, @floatFromInt(relaxations)));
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
    }

    /// The end of a step.
    fn finish(cloth: *Cloth, seconds: f64) void {
        cloth.folded_for = if (cloth.folds() > 0) cloth.folded_for + seconds else 0;
        cloth.last_step = seconds;
        cloth.time += seconds;
    }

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

    /// Moves this cloth's air on by a step: the wind blows into it, and it
    /// goes round the pole, the ground and the `cloths` that fly in it.
    /// The air is about `span`, the top and the bottom of the hoists of
    /// them all, and `fly` is the longest of them.
    fn blow(cloth: *Cloth, seconds: f64, span: [2]Vec3, shift: Vec3, fly: f64, air: Air, weight: f64, cloths: []const *const Cloth) void {
        const speed = math.length(air.wind);
        const pole = span[0] - span[1];
        const height = math.length(pole);
        const t = cloth.time;
        const upward = math.scale(pole, 1 / height);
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
        const grid = &cloth.air;
        const centre = math.scale(span[0] + span[1], 0.5);
        const edge = air_edge * (fly + height);
        // Anew for a cube of quite another size, as when a second flag is
        // hoisted under this one; the slack in a halyard is no such change.
        const cells = std.math.clamp(air.cells, air_zig.least_size, air_zig.most_size);
        const resized = cloth.air_started and @abs(grid.cell * @as(f64, @floatFromInt(grid.size)) - edge) > 0.2 * edge;
        if (!cloth.air_started or grid.size != cells or resized) {
            grid.init(centre, edge, air.cells, wind);
            cloth.air_started = true;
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
    fn carryMotes(cloth: *Cloth, seconds: f64, span: [2]Vec3, shift: Vec3, fly: f64, air: Air) void {
        const centre = math.scale(span[0] + span[1], 0.5);
        const reach = mote_reach * fly;
        const random = cloth.random.random();
        for (&cloth.motes, &cloth.mote_ages) |*mote, *age| {
            mote.* += math.scale(cloth.air.sample(mote.*), seconds) - shift;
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

    /// The air's velocity at a place.
    pub fn airAt(cloth: *const Cloth, place: Vec3) Vec3 {
        return cloth.air.sample(place);
    }

    /// Imposes the pole, the ground and the cloths on the air.
    fn obstruct(grid: *air_zig.Grid, cloths: []const *const Cloth, seconds: f64, shift: Vec3, air: Air, hold: f64) void {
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
        for (cloths) |cloth| {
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
    /// halyard, from the hook past the hoist to the cleat. Each particle on
    /// it is kept no further from the hook than the line is long between
    /// them, and no further from the cleat (long-range attachments).
    /// Relaxing the links one by one leaves a line of many links
    /// stretched, and the wind then draws it far off the pole.
    fn tether(cloth: *Cloth, upper: f64, down: f64, link: f64, above: ?Hoist.Onward, below: ?Hoist.Onward) void {
        const hoist_length = down * @as(f64, @floatFromInt(cloth.rows - 1));
        const whole = upper + hoist_length + link * halyard_links;
        const ends = [2]Vec3{ cloth.positions[cloth.hook()], cloth.positions[cloth.hook() - 1] };
        // On a halyard that goes on past this cloth's ends, its true ends
        // hold the line as well.
        for ([2]?Hoist.Onward{ above, below }, 0..) |onward, which| {
            const past = onward orelse continue;
            for (0..cloth.rows + halyard_links - 1) |nth| {
                const on_hoist = nth < cloth.rows;
                const i = if (on_hoist) cloth.rope(nth) else cloth.links() + nth - cloth.rows;
                const from_hook = if (on_hoist) upper + down * @as(f64, @floatFromInt(nth)) else upper + hoist_length + link * @as(f64, @floatFromInt(nth - cloth.rows + 1));
                const reach = past.length + (if (which == 0) from_hook else whole - from_hook);
                const out = cloth.positions[i] - past.end;
                const distance = math.length(out);
                if (distance > reach) cloth.positions[i] = past.end + math.scale(out, reach / distance);
            }
        }
        for (0..cloth.rows + halyard_links - 1) |nth| {
            const on_hoist = nth < cloth.rows;
            const i = if (on_hoist) cloth.rope(nth) else cloth.links() + nth - cloth.rows;
            const from_hook = if (on_hoist) upper + down * @as(f64, @floatFromInt(nth)) else upper + hoist_length + link * @as(f64, @floatFromInt(nth - cloth.rows + 1));
            for (ends, [2]f64{ from_hook, whole - from_hook }) |end, reach| {
                const out = cloth.positions[i] - end;
                const distance = math.length(out);
                if (distance > reach) cloth.positions[i] = end + math.scale(out, reach / distance);
            }
        }
    }

    /// Moves two particles along the line between them until they are
    /// `rest` apart, by `stiffness` of the way; two that are nearer than
    /// that are left, unless they are nearer than `buckled` of it, and
    /// are then moved that far apart. A tied particle stays, and the
    /// other moves for both.
    fn constrain(cloth: *Cloth, a: usize, b: usize, rest: f64, stiffness: f64) void {
        const between = cloth.positions[b] - cloth.positions[a];
        const distance = math.length(between);
        if (distance < 1e-9) return;
        const kept = if (distance < rest) rest * buckled else rest;
        if (distance < rest and distance >= kept) return;
        cloth.setApart(a, b, kept, stiffness);
    }

    /// Moves two particles along the line between them until they are
    /// `kept` apart, by `stiffness` of the way, whichever way that is.
    fn setApart(cloth: *Cloth, a: usize, b: usize, kept: f64, stiffness: f64) void {
        const between = cloth.positions[b] - cloth.positions[a];
        const distance = math.length(between);
        if (distance < 1e-9) return;
        const correction = math.scale(between, stiffness * (distance - kept) / distance);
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
        if (!cloth.tied(a)) positions[a] += math.scale(off, 0.25 * stiffness);
        if (!cloth.tied(middle)) positions[middle] -= math.scale(off, 0.5 * stiffness);
        if (!cloth.tied(b)) positions[b] += math.scale(off, 0.25 * stiffness);
    }

    /// The air's push on each triangle, shared among its corners.
    fn addAirForces(cloth: *const Cloth, acceleration: *[most_particles]Vec3, weight: f64, seconds: f64, grid: *const air_zig.Grid) void {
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
        // A cloth that flies creases flat for a moment now and then; one
        // that is caught stays so.
        for (0..120) |_| {
            simulate(cloth, 1.0 / 60.0, .{ 0, 0, 0 }, test_air);
            try testing.expect(cloth.folded_for < 0.25);
        }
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

test "two cloths on one halyard stay joined, and the halyard stays by the pole" {
    // A pole 60 tall: a cloth 18 by 27 under the hook, and one 15 by 22
    // under that, 3 lower.
    const gap = 3.0;
    const hook: Vec3 = .{ 0, 0, 60 };
    const cleat: Vec3 = .{ 0, 0, 5 };
    const upper_hoist: Hoist = .{ .hook = hook, .top = .{ 0, 0, 58 }, .bottom = .{ 0, 0, 40 }, .cleat = .{ 0, 0, 37 }, .rope = gap, .below = .{ .end = cleat, .length = 15 + 17 } };
    const lower_hoist: Hoist = .{ .hook = .{ 0, 0, 40 }, .top = .{ 0, 0, 37 }, .bottom = .{ 0, 0, 22 }, .cleat = cleat, .rope = 17, .above = .{ .end = hook, .length = 2 + 18 } };
    var upper = Cloth.init(upper_hoist, .{ 1, 0, 0 }, 27, designed_columns);
    var lower = Cloth.init(lower_hoist, .{ 1, 0, 0 }, 22, designed_columns);
    var air = test_air;
    air.pole = .{ .foot = .{ 0, 0, 0 }, .top = hook, .radius = 1.1 };
    var widest_join: f64 = 0;
    var furthest: f64 = 0;
    for (0..240) |frame| {
        Cloth.advanceTogether(&upper, &lower, 1.0 / 60.0, .{ upper_hoist, lower_hoist }, .{ 0, 0, 0 }, .{ 27, 22 }, air, .{});
        if (frame < 60) continue;
        const corner = upper.positions[upper.lowerCorner()];
        const top = lower.positions[0];
        widest_join = @max(widest_join, math.length(corner - top));
        for ([2]Vec3{ corner, top }) |on_line| furthest = @max(furthest, @sqrt(on_line[0] * on_line[0] + on_line[1] * on_line[1]));
    }
    // The halyard is 55 long between ends 55 apart, but for the slack.
    try testing.expect(widest_join < gap * 1.1);
    try testing.expect(furthest < 6);
    // Both fly.
    try testing.expect(flyEnd(&upper)[0] > 0.5 * 27);
    try testing.expect(flyEnd(&lower)[0] > 0.5 * 22);
}
