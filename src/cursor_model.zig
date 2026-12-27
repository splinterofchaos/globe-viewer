//! The cursors the app draws in place of the system's while the mouse is on
//! the globe, as three-dimensional models standing on the map at the
//! pointer: a country's flag on a pole, a paper boat on water, and a crab
//! on the sea floor.
//!
//! A model is a triangle mesh, rebuilt every frame on the CPU:
//!   - the flag is cloth, simulated (cloth.zig), tied to an upright pole.
//!     The wind blows along the map toward the right of the screen, and
//!     the pole is carried through the air as the pointer moves over the
//!     globe;
//!   - the boat lies on the water, and its bow turns to the pointer's
//!     course over the globe;
//!   - the crab turns to stand across that course, and walks sideways.
//!
//! The course is the pointer's movement relative to the globe, so the
//! globe turning under a still pointer counts, and dragging the globe
//! (which moves the two together) does not.
//!
//! Everything is built in "cursor space" (`Space`): the origin is the point
//! of the map under the pointer's hot spot, x and y run across and up the
//! screen, z runs along the view ray toward the eye, and the unit is one
//! framebuffer pixel. The models keep their size on the screen however far
//! away the globe is, so the renderer draws them by parallel projection
//! along z, and casts their shadow by parallel projection along the lamp's
//! light (`cursor_light` in shaders.glsl).
//!
//! Seen along z a model standing on the map would be seen from straight
//! above, so the projection is oblique (`Oblique`): the renderer first
//! moves every vertex along the map, up the screen, in proportion to its
//! height above the map. The models themselves are not turned: what lies
//! on the map is drawn where it lies, and the shadow is that of the model
//! as it stands.
//!
//! The system's own cursor is in the same scene, for the sake of its
//! shadow: a flat cut-out with the cursor's silhouette for a texture
//! (`cutOut`).

const std = @import("std");
const math = @import("math.zig");
const cloth_zig = @import("cloth.zig");
const Camera = @import("camera.zig").Camera;
const Allocator = std.mem.Allocator;
const Vec3 = math.Vec3;

pub const Color = [4]u8;

pub const Vertex = extern struct {
    /// In cursor space.
    position: [3]f32,
    normal: [3]f32,
    /// Where in the model's texture (the flag); `untextured` or `paper`
    /// for none. What is textured is cloth, and cloth and paper are thin
    /// sheets: lit from behind, they let some of the light through.
    uv: [2]f32 = untextured,
    /// Multiplies the texture.
    color: Color,

    pub const untextured = [2]f32{ -1, -1 };
    pub const paper = [2]f32{ -2, -2 };
};

/// Cursor space for one place of the pointer.
pub const Space = struct {
    /// Its axes, as unit vectors of the world.
    x: Vec3,
    y: Vec3,
    z: Vec3,
    /// The map's normal at the origin, in cursor space. It is the smooth
    /// globe's, not the terrain's, or the models would rock as they
    /// crossed every ridge.
    up: Vec3,
    /// The direction toward the lamp, in cursor space.
    light: Vec3,
    /// Framebuffer pixels per globe radius, at the origin's distance.
    pixels_per_radius: f64,

    /// `pointer` is the hot spot in framebuffer pixels from the top-left
    /// corner of a framebuffer of `size`, and must be on the globe. `lamp`
    /// is the lamp's place in the camera's axes (lamp.zig).
    pub fn at(camera: Camera, pointer: [2]f64, size: [2]f64, lamp: Vec3) Space {
        const aspect = size[0] / size[1];
        const half_height = @tan(Camera.fov_y / 2);
        // In the camera's axes: x right, y up, z toward the eye. The view
        // ray goes through the middle of the hot spot's pixel.
        const on_screen = [2]f64{ (pointer[0] + 0.5) / size[0] * 2 - 1, 1 - (pointer[1] + 0.5) / size[1] * 2 };
        const toward_eye = -math.normalize(.{ on_screen[0] * half_height * aspect, on_screen[1] * half_height, -1 });
        const right = math.normalize(Vec3{ 1, 0, 0 } - math.scale(toward_eye, toward_eye[0]));
        const upward = math.cross(toward_eye, right);
        // The globe's centre is the origin of the camera's axes here, so
        // the place on the unit globe is also its normal there.
        const place = camera.globePointInCameraSpace(on_screen, aspect).point;
        const eye: Vec3 = .{ 0, 0, camera.distance };
        const toward_lamp = math.normalize(lamp - place);

        const axes = camera.axes();
        return .{
            .x = axes.toWorld(right),
            .y = axes.toWorld(upward),
            .z = axes.toWorld(toward_eye),
            .up = .{ math.dot(place, right), math.dot(place, upward), math.dot(place, toward_eye) },
            .light = .{ math.dot(toward_lamp, right), math.dot(toward_lamp, upward), math.dot(toward_lamp, toward_eye) },
            .pixels_per_radius = size[1] / (2 * half_height * math.length(place - eye)),
        };
    }

    /// A direction of the world, in cursor space.
    pub fn fromWorld(space: Space, v: Vec3) Vec3 {
        return .{ math.dot(v, space.x), math.dot(v, space.y), math.dot(v, space.z) };
    }

    pub fn toWorld(space: Space, v: Vec3) Vec3 {
        return math.scale(space.x, v[0]) + math.scale(space.y, v[1]) + math.scale(space.z, v[2]);
    }
};

/// The unit vector along a surface with unit normal `normal` that leans
/// furthest toward `toward`.
fn alongSurface(normal: Vec3, toward: Vec3) Vec3 {
    const flat = toward - math.scale(normal, math.dot(normal, toward));
    if (math.length(flat) > 1e-6) return math.normalize(flat);
    // `toward` is straight off the surface: any direction along it will do.
    const other: Vec3 = if (@abs(normal[2]) < 0.9) .{ 0, 0, 1 } else .{ 1, 0, 0 };
    return math.normalize(math.cross(normal, other));
}

/// `from` (a unit vector at right angles to `about`) turned about that
/// axis toward `toward`, by `share` of the angle between them.
fn turned(from: Vec3, toward: Vec3, about: Vec3, share: f64) Vec3 {
    const angle = std.math.atan2(math.dot(math.cross(from, toward), about), math.dot(from, toward)) * share;
    return math.normalize(math.scale(from, @cos(angle)) + math.scale(math.cross(about, from), @sin(angle)));
}

// ---------------------------------------------------------------------------
// Meshes

/// A triangle list being built. Shapes are given in a local frame (`pose`)
/// and stored in cursor space.
pub const Mesh = struct {
    vertices: std.ArrayList(Vertex) = .empty,
    pose: Pose = .{},

    /// What a mesh holds at most; any more triangles are left out.
    pub const most_vertices = 3 * 3000;

    pub const Pose = struct {
        origin: Vec3 = .{ 0, 0, 0 },
        x: Vec3 = .{ 1, 0, 0 },
        y: Vec3 = .{ 0, 1, 0 },
        z: Vec3 = .{ 0, 0, 1 },
        scale: f64 = 1,

        fn direction(pose: Pose, v: Vec3) Vec3 {
            return math.scale(pose.x, v[0]) + math.scale(pose.y, v[1]) + math.scale(pose.z, v[2]);
        }

        fn point(pose: Pose, p: Vec3) Vec3 {
            return pose.origin + math.scale(pose.direction(p), pose.scale);
        }
    };

    pub fn init(gpa: Allocator) !Mesh {
        var mesh: Mesh = .{};
        try mesh.vertices.ensureTotalCapacityPrecise(gpa, most_vertices);
        return mesh;
    }

    pub fn deinit(mesh: *Mesh, gpa: Allocator) void {
        mesh.vertices.deinit(gpa);
    }

    fn clear(mesh: *Mesh) void {
        mesh.vertices.clearRetainingCapacity();
        mesh.pose = .{};
    }

    /// One triangle with a normal at each corner.
    fn smoothTriangle(mesh: *Mesh, positions: [3]Vec3, normals: [3]Vec3, uvs: [3][2]f32, color: Color) void {
        if (mesh.vertices.items.len + 3 > mesh.vertices.capacity) return;
        for (positions, normals, uvs) |position, normal, uv| {
            mesh.vertices.appendAssumeCapacity(.{
                .position = math.toFloat3(mesh.pose.point(position)),
                .normal = math.toFloat3(mesh.pose.direction(normal)),
                .uv = uv,
                .color = color,
            });
        }
    }

    /// One flat triangle of paper.
    fn triangle(mesh: *Mesh, a: Vec3, b: Vec3, c: Vec3, color: Color) void {
        const across = math.cross(b - a, c - a);
        if (math.length(across) < 1e-12) return;
        mesh.smoothTriangle(.{ a, b, c }, @splat(math.normalize(across)), @splat(Vertex.paper), color);
    }

    /// A round bar from one point to another, tapering from one radius to
    /// the other, closed at its far end.
    fn tube(mesh: *Mesh, from: Vec3, to: Vec3, radius_from: f64, radius_to: f64, sides: usize, color: Color) void {
        const axis = math.normalize(to - from);
        const u = alongSurface(axis, if (@abs(axis[2]) < 0.9) .{ 0, 0, 1 } else .{ 1, 0, 0 });
        const v = math.cross(axis, u);
        const plain: [3][2]f32 = @splat(Vertex.untextured);
        for (0..sides) |side| {
            var out: [2]Vec3 = undefined;
            for (&out, 0..) |*direction, k| {
                const angle = std.math.tau * @as(f64, @floatFromInt(side + k)) / @as(f64, @floatFromInt(sides));
                direction.* = math.scale(u, @cos(angle)) + math.scale(v, @sin(angle));
            }
            const near = [2]Vec3{ from + math.scale(out[0], radius_from), from + math.scale(out[1], radius_from) };
            const far = [2]Vec3{ to + math.scale(out[0], radius_to), to + math.scale(out[1], radius_to) };
            mesh.smoothTriangle(.{ near[0], near[1], far[1] }, .{ out[0], out[1], out[1] }, plain, color);
            mesh.smoothTriangle(.{ near[0], far[1], far[0] }, .{ out[0], out[1], out[0] }, plain, color);
            mesh.smoothTriangle(.{ far[0], far[1], to }, @splat(axis), plain, color);
        }
    }

    /// An ellipsoid with its axes along the local frame's.
    fn ellipsoid(mesh: *Mesh, centre: Vec3, radii: Vec3, color: Color) void {
        const stacks = 6;
        const slices = 10;
        const plain: [3][2]f32 = @splat(Vertex.untextured);
        const corner = struct {
            fn at(c: Vec3, r: Vec3, stack: usize, slice: usize) [2]Vec3 {
                const polar = std.math.pi * @as(f64, @floatFromInt(stack)) / stacks;
                const turn = std.math.tau * @as(f64, @floatFromInt(slice)) / slices;
                const unit: Vec3 = .{ @sin(polar) * @cos(turn), @sin(polar) * @sin(turn), @cos(polar) };
                return .{ c + unit * r, math.normalize(unit / r) };
            }
        }.at;
        for (0..stacks) |stack| {
            for (0..slices) |slice| {
                const a = corner(centre, radii, stack, slice);
                const b = corner(centre, radii, stack + 1, slice);
                const c = corner(centre, radii, stack + 1, slice + 1);
                const d = corner(centre, radii, stack, slice + 1);
                if (stack + 1 < stacks) mesh.smoothTriangle(.{ a[0], b[0], c[0] }, .{ a[1], b[1], c[1] }, plain, color);
                if (stack > 0) mesh.smoothTriangle(.{ a[0], c[0], d[0] }, .{ a[1], c[1], d[1] }, plain, color);
            }
        }
    }
};

// ---------------------------------------------------------------------------
// The models. Their measures are logical pixels at size 1.

pub const Look = union(enum) {
    /// A flag whose picture is this many times as wide as it is tall.
    flag: f64,
    boat,
    crab,
};

pub const Options = struct {
    /// Framebuffer pixels per logical pixel of the models' measures.
    scale: f64 = 1,
    /// The "Wind" setting: a multiple of `wind_speed`.
    wind: f64 = 1,
    /// The "Turn speed" setting: a multiple of the turn rates.
    turn: f64 = 1,
};

const pole_length = 36.0;
const pole_radius = 1.1;
const finial_radius = 2.3;
const pole_color: Color = .{ 61, 61, 69, 255 };
const finial_color: Color = .{ 237, 194, 77, 255 };

/// Pixels a second, and a second squared.
const wind_speed = 130.0;
const gravity = 110.0;

/// A movement of the pointer longer than this in one frame is taken for a
/// jump (it left the globe and came back elsewhere), not for travel.
const farthest_step = 120.0;
/// The pointer's velocity is averaged over about this many seconds: a
/// mouse moves by whole pixels, whose direction from frame to frame is
/// noise.
const velocity_smoothing = 0.06;
/// Slower than this, in pixels a second, the pointer has no course to
/// turn to.
const slowest_steering = 14.0;
/// The share of the angle to its course a model turns through, per second
/// (as a rate: after t seconds it has 1 - exp(-rate * t) of the way), at a
/// "Turn speed" of 1. The boat answers its helm at once; the crab takes
/// its time.
const boat_turn_rate = 28.0;
const crab_turn_rate = 9.0;
/// The boat's bow is lifted by up to this many degrees, at this many
/// pixels a second or faster.
const bow_trim = 5.0;
const fastest_trim = 260.0;
/// How far the crab walks for one cycle of its legs.
const stride_length = 9.0;

const Flag = struct {
    /// Unit vectors: the pole, from its foot; the way the cloth lies at
    /// rest, at right angles to the pole; the wind.
    pole: Vec3,
    fly_direction: Vec3,
    wind: Vec3,
    hoist: cloth_zig.Hoist,
    /// The cloth's length.
    fly: f64,
};

/// The oblique projection by which the models are drawn: the plan of a
/// model is drawn as from overhead, where it lies on the map, and a point
/// a height h above the map is drawn h * cos(slant) further up the screen:
/// where the top of a pole of that height would be drawn, were the pole
/// leaned to `slant` degrees off the map. (It is the military projection
/// of technical drawing, with the heights foreshortened; the line of
/// sight it stands for is atan(1 / cos(slant)) above the map's plane.) At
/// 90 degrees the model is seen from straight above.
pub const Oblique = struct {
    /// What the renderer moves a vertex by, per pixel of its height above
    /// the map, before it projects along z: a shear along the map.
    shear: Vec3 = .{ 0, 0, 0 },
    /// The direction, in cursor space, from which the model as it stands
    /// is thereby seen: toward the eye, for telling which side of a sheet
    /// is the near one.
    toward_eye: Vec3 = .{ 0, 0, 1 },

    pub fn at(space: Space, slant_degrees: f64) Oblique {
        const slant = std.math.degreesToRadians(std.math.clamp(slant_degrees, 0, 90));
        const shear = math.scale(alongSurface(space.up, .{ 0, 1, 0 }), @cos(slant));
        // The shear is p + (p . up) shear; its inverse takes the z axis
        // to the line that one pixel is the picture of.
        const z: Vec3 = .{ 0, 0, 1 };
        return .{ .shear = shear, .toward_eye = math.normalize(z - math.scale(shear, math.dot(z, space.up))) };
    }
};

/// Moves a model along the map's normal until its lowest point is on the
/// map: a boat that rolls and pitches would otherwise dip under it.
fn restOnMap(mesh: *Mesh, up: Vec3) void {
    var lowest = std.math.inf(f64);
    for (mesh.vertices.items) |vertex| {
        lowest = @min(lowest, math.dot(Vec3{ vertex.position[0], vertex.position[1], vertex.position[2] }, up));
    }
    if (!std.math.isFinite(lowest)) return;
    const lift = math.toFloat3(math.scale(up, -lowest));
    for (mesh.vertices.items) |*vertex| {
        for (&vertex.position, lift) |*component, by| component.* += by;
    }
}

fn flagPose(space: Space, aspect: f64) Flag {
    const pole = space.up;
    const wind = alongSurface(space.up, .{ 1, 0, 0 });
    const fly_direction = alongSurface(pole, wind);

    // Flags are as tall as each other unless that would make one very
    // long (Qatar's is 11:28) or, for one taller than wide, very small.
    var fly: f64 = 18 * aspect;
    var hoist: f64 = 18;
    if (fly > 30) {
        fly = 30;
        hoist = fly / aspect;
    } else if (aspect < 1) {
        hoist = 22;
        fly = hoist * aspect;
    }
    const top = math.scale(pole, pole_length - 0.5) + math.scale(fly_direction, pole_radius);
    return .{
        .pole = pole,
        .fly_direction = fly_direction,
        .wind = wind,
        .hoist = .{ .top = top, .bottom = top - math.scale(pole, hoist) },
        .fly = fly,
    };
}

/// What a model keeps from one frame to the next.
pub const Actor = struct {
    /// The flag's cloth, in logical pixels, while the flag is the look.
    cloth: ?cloth_zig.Cloth = null,
    /// Unit vectors of the world, along the map: the way the boat's bow
    /// points, and the way the crab faces. Null until first wanted.
    heading: ?Vec3 = null,
    facing: ?Vec3 = null,
    /// The phase of the crab's walk, in radians.
    stride: f64 = 0,
    time: f64 = 0,
    /// The point of the unit globe that was under the pointer last frame.
    place: ?Vec3 = null,
    /// The pointer's velocity over the globe, smoothed: a vector of the
    /// world, in logical pixels a second.
    velocity: Vec3 = .{ 0, 0, 0 },

    /// The pointer has left the globe: wherever it comes back, it has not
    /// travelled there.
    pub fn forget(actor: *Actor) void {
        actor.place = null;
        actor.velocity = .{ 0, 0, 0 };
        actor.cloth = null;
    }

    /// Advances the model by `dt` seconds. `place` is the point of the
    /// unit globe under the pointer, in the world's axes.
    pub fn update(actor: *Actor, look: Look, space: Space, place: Vec3, dt: f64, options: Options) void {
        const seconds = std.math.clamp(dt, 1e-4, 1.0 / 15.0);
        actor.time += seconds;

        const pixels_per_radius = space.pixels_per_radius / options.scale;
        var moved: Vec3 = if (actor.place) |last| math.scale(place - last, pixels_per_radius) else .{ 0, 0, 0 };
        if (math.length(moved) > farthest_step) moved = .{ 0, 0, 0 };
        actor.place = place;
        actor.velocity += math.scale(math.scale(moved, 1 / seconds) - actor.velocity, 1 - @exp(-seconds / velocity_smoothing));

        // The directions are kept in the world's axes, so they turn with
        // the globe; here they are laid back along the map, which has
        // curved away under them.
        var heading = alongSurface(place, actor.heading orelse space.toWorld(alongSurface(space.up, .{ 1, 0, 0 })));
        var facing = alongSurface(place, actor.facing orelse space.toWorld(alongSurface(space.up, .{ 0, -1, 0 })));
        const along_map = actor.velocity - math.scale(place, math.dot(actor.velocity, place));
        const speed = math.length(along_map);
        if (speed > slowest_steering) {
            const course = math.scale(along_map, 1 / speed);
            heading = turned(heading, course, place, 1 - @exp(-seconds * boat_turn_rate * options.turn));
            // Of the two ways of standing across the course, the crab
            // takes the nearer: when the pointer doubles back it walks the
            // other way without turning round.
            var abeam = math.cross(place, course);
            if (math.dot(abeam, facing) < 0) abeam = -abeam;
            facing = turned(facing, abeam, place, 1 - @exp(-seconds * crab_turn_rate * options.turn));
        }
        actor.heading = heading;
        actor.facing = facing;
        const crab_right = math.cross(facing, place);
        actor.stride += math.dot(moved, crab_right) * std.math.tau / stride_length;

        switch (look) {
            .flag => |aspect| {
                const flag = flagPose(space, aspect);
                if (actor.cloth == null) actor.cloth = .init(flag.hoist, flag.fly_direction, flag.fly);
                actor.cloth.?.advance(seconds, flag.hoist, space.fromWorld(moved), flag.fly, .{
                    .gravity = math.scale(space.up, -gravity),
                    .wind = math.scale(flag.wind, wind_speed * options.wind),
                    .ground = space.up,
                });
            },
            .boat, .crab => actor.cloth = null,
        }
    }

    /// Builds the model as `update` left it, standing on the map: it is
    /// tall along `space.up`.
    pub fn build(actor: *const Actor, mesh: *Mesh, look: Look, space: Space, options: Options) void {
        mesh.clear();
        switch (look) {
            .flag => |aspect| {
                const flag = flagPose(space, aspect);
                mesh.pose = .{ .scale = options.scale };
                mesh.tube(.{ 0, 0, 0 }, math.scale(flag.pole, pole_length), pole_radius, pole_radius, 8, pole_color);
                mesh.ellipsoid(math.scale(flag.pole, pole_length + 0.7 * finial_radius), @splat(finial_radius), finial_color);
                if (actor.cloth) |*cloth| addCloth(mesh, cloth);
            },
            .boat => {
                // Upright on the water: its mast is the map's normal and
                // its bow is its heading.
                const mast = space.up;
                const bow = alongSurface(mast, space.fromWorld(actor.heading orelse space.x));
                const port = math.cross(mast, bow);
                // It rocks on the water: a roll about the bow, then a
                // pitch about the beam, and a little heave. Under way its
                // bow rides higher, which is also what tells bow from
                // stern: the boat is the same at both ends.
                const under_way = @min(math.length(actor.velocity) / fastest_trim, 1);
                const roll = std.math.degreesToRadians(5.0) * @sin(1.7 * actor.time);
                const pitch = std.math.degreesToRadians(3.0) * @sin(1.1 * actor.time + 0.6) + std.math.degreesToRadians(bow_trim) * under_way;
                const rolled_port = math.scale(port, @cos(roll)) + math.scale(mast, @sin(roll));
                const rolled_mast = math.cross(bow, rolled_port);
                const pitched_bow = math.scale(bow, @cos(pitch)) + math.scale(rolled_mast, @sin(pitch));
                mesh.pose = .{
                    .x = pitched_bow,
                    .y = rolled_port,
                    .z = math.cross(pitched_bow, rolled_port),
                    .scale = options.scale,
                };
                addPaperBoat(mesh);
                restOnMap(mesh, space.up);
                const heave: Vec3 = math.scale(space.up, options.scale * (0.4 + 0.4 * @sin(1.3 * actor.time)));
                for (mesh.vertices.items) |*vertex| {
                    for (&vertex.position, math.toFloat3(heave)) |*component, by| component.* += by;
                }
            },
            .crab => {
                const up = space.up;
                const forward = alongSurface(up, space.fromWorld(actor.facing orelse -space.y));
                mesh.pose = .{ .x = math.cross(forward, up), .y = forward, .z = up, .scale = options.scale };
                addCrab(mesh, actor.stride);
            },
        }
    }
};

/// Darkens the outermost pixels of a flag's picture (RGBA, `size` pixels),
/// which keeps a white flag from being lost on a pale map. Only a
/// rectangular flag gets the edge: one with a transparent corner (Nepal's)
/// is left as it is.
pub fn edgeFlag(rgba: []u8, size: [2]u32) void {
    const width: usize = size[0];
    const height: usize = size[1];
    if (width < 8 or height < 8) return;
    for ([_]usize{ 0, width - 1, (height - 1) * width, height * width - 1 }) |corner| {
        if (rgba[corner * 4 + 3] <= 200) return;
    }
    // A fortieth of the flag's height: about half a pixel of the cursor.
    const edge = @max(1, height / 40);
    for (0..height) |y| {
        for (0..width) |x| {
            if (x >= edge and y >= edge and x < width - edge and y < height - edge) continue;
            for (rgba[(y * width + x) * 4 ..][0..3]) |*channel| channel.* = @intCast(@as(u32, channel.*) * 7 / 10);
        }
    }
}

/// The flag's cloth: one sheet, seen from both sides. Its texture has the
/// hoist on the left and the top of the flag at the top.
fn addCloth(mesh: *Mesh, cloth: *const cloth_zig.Cloth) void {
    const columns = cloth_zig.columns;
    const rows = cloth_zig.rows;
    const white: Color = .{ 255, 255, 255, 255 };
    const corner = struct {
        fn at(c: *const cloth_zig.Cloth, column: usize, row: usize) struct { Vec3, Vec3, [2]f32 } {
            return .{
                c.positions[row * columns + column],
                c.normalAt(column, row),
                .{ @as(f32, @floatFromInt(column)) / (columns - 1), @as(f32, @floatFromInt(row)) / (rows - 1) },
            };
        }
    }.at;
    for (0..rows - 1) |row| {
        for (0..columns - 1) |column| {
            const a = corner(cloth, column, row);
            const b = corner(cloth, column + 1, row);
            const c = corner(cloth, column + 1, row + 1);
            const d = corner(cloth, column, row + 1);
            mesh.smoothTriangle(.{ a[0], b[0], c[0] }, .{ a[1], b[1], c[1] }, .{ a[2], b[2], c[2] }, white);
            mesh.smoothTriangle(.{ a[0], c[0], d[0] }, .{ a[1], c[1], d[1] }, .{ a[2], c[2], d[2] }, white);
        }
    }
}

/// A boat folded from one sheet of paper: a hull of two sides that meet
/// along the keel and at the pointed ends, and the peak that stands in
/// the middle of it. x is toward the bow, y to port, z up; the origin is
/// under the middle of the keel. Its sides are steeper than the oblique
/// projection's line of sight at the default slant, so that the near
/// side of the hull is seen from outside.
fn addPaperBoat(mesh: *Mesh) void {
    const paper: Color = .{ 252, 252, 247, 255 };
    const fold: Color = .{ 226, 231, 240, 255 };

    const bow: Vec3 = .{ 18, 0, 11 };
    const stern: Vec3 = .{ -18, 0, 11 };
    const keel_fore: Vec3 = .{ 9, 0, 0 };
    const keel_aft: Vec3 = .{ -9, 0, 0 };
    for ([_]f64{ 1, -1 }) |side| {
        const beam: Vec3 = .{ 0, 4.5 * side, 7.5 };
        mesh.triangle(bow, beam, keel_fore, paper);
        mesh.triangle(beam, keel_aft, keel_fore, paper);
        mesh.triangle(beam, stern, keel_aft, paper);
        // The peak: a tent over the middle of the keel.
        const apex: Vec3 = .{ 0, 0, 20 };
        const skirt: Vec3 = .{ 0, 1.7 * side, 3 };
        mesh.triangle(apex, .{ 9, 0, 3 }, skirt, fold);
        mesh.triangle(apex, skirt, .{ -9, 0, 3 }, fold);
    }
}

/// A crab. x is to its right, y the way it faces, z up; the origin is on
/// the ground under the middle of its shell. It walks along x, and
/// `stride` is the phase of its legs.
fn addCrab(mesh: *Mesh, stride: f64) void {
    const shell: Color = .{ 232, 82, 56, 255 };
    const dark: Color = .{ 153, 36, 28, 255 };
    const white: Color = .{ 255, 255, 255, 255 };
    const black: Color = .{ 20, 20, 26, 255 };

    mesh.ellipsoid(.{ 0, 0, 4.4 }, .{ 9.2, 6.6, 3.6 }, shell);
    for ([_]f64{ 1, -1 }) |side| {
        // Four walking legs of two joints. Each foot swings along the
        // crab's path and is lifted on the way forward; neighbouring legs,
        // and the two legs of a pair, are half a cycle apart.
        for (0..4) |leg| {
            const y = 3.0 - 2.2 * @as(f64, @floatFromInt(leg));
            const phase = stride + std.math.pi * @as(f64, @floatFromInt(leg + @intFromBool(side < 0)));
            const swing = 1.8 * @sin(phase);
            const hip: Vec3 = .{ side * 7.0, y, 3.4 };
            const knee: Vec3 = .{ side * 12.0 + 0.5 * swing, 1.5 * y, 6.8 };
            const foot: Vec3 = .{ side * 15.5 + swing, 2.0 * y, 0.3 + 1.4 * @max(@cos(phase), 0) };
            mesh.tube(hip, knee, 0.9, 0.75, 5, dark);
            mesh.tube(knee, foot, 0.75, 0.25, 5, dark);
        }
        // The arm, the claw's palm, and its two fingers, open to the front.
        mesh.tube(.{ side * 6.5, 4.5, 3.6 }, .{ side * 11.0, 8.5, 4.6 }, 1.3, 1.2, 6, shell);
        mesh.ellipsoid(.{ side * 11.2, 11.3, 4.8 }, .{ 2.4, 3.2, 1.9 }, shell);
        mesh.tube(.{ side * 12.2, 13.2, 4.8 }, .{ side * 10.6, 17.4, 4.6 }, 1.2, 0.15, 6, shell);
        mesh.tube(.{ side * 10.0, 13.0, 5.0 }, .{ side * 9.2, 16.4, 5.8 }, 1.0, 0.15, 6, dark);
        // An eye on its stalk.
        mesh.tube(.{ side * 3.0, 5.2, 6.0 }, .{ side * 3.3, 6.6, 9.4 }, 0.55, 0.55, 5, dark);
        mesh.ellipsoid(.{ side * 3.3, 6.8, 10.2 }, @splat(1.55), white);
        mesh.ellipsoid(.{ side * 3.3, 7.7, 10.9 }, @splat(0.85), black);
    }
}

/// The system's cursor, for its shadow.
pub const Silhouette = struct {
    /// The side of the square texture that holds its coverage, in pixels.
    side: f64,
    /// The hot spot in that square, from its top-left corner.
    hot_spot: [2]f64,
    /// The direction across the screen (y down) from the hot spot along
    /// the cursor's body; see `cursor_shape.Shape.body`.
    body: [2]f64,
};

/// The system's cursor as a flat cut-out standing on the map: its hot spot
/// (the tip of the arrow) touches the ground, and the rest of it rises off
/// the map, the higher the further from the tip along its body. Seen from
/// the eye it is exactly the cursor that the system draws. Each point of
/// it floats above the map by tan(tilt) times its distance from the tip
/// along the body, as that distance is seen on the screen. (A cut-out
/// hinged on the ground at a fixed angle would be seen edge-on somewhere
/// toward the globe's limb; this one is edge-on only at the limb itself.)
///
/// The mesh is the square of the silhouette's texture. Returns the
/// direction of the body along the cut-out, in cursor space, or null
/// where the cut-out is edge-on.
pub fn cutOut(mesh: *Mesh, silhouette: Silhouette, space: Space, tilt_degrees: f64) ?Vec3 {
    mesh.clear();
    const tilt = std.math.degreesToRadians(std.math.clamp(tilt_degrees, 0, 85));
    const body: Vec3 = .{ silhouette.body[0], -silhouette.body[1], 0 };
    const normal = math.normalize(space.up - math.scale(body, @tan(tilt)));
    if (normal[2] < 0.05) return null;
    // The point of the cut-out's plane that is seen at an offset from the
    // hot spot across the screen.
    const lifted = struct {
        fn at(n: Vec3, x: f64, y: f64) Vec3 {
            return .{ x, y, -(x * n[0] + y * n[1]) / n[2] };
        }
    }.at;

    const left = -silhouette.hot_spot[0];
    const top = silhouette.hot_spot[1];
    const corners = [4]Vec3{
        lifted(normal, left, top),
        lifted(normal, left + silhouette.side, top),
        lifted(normal, left + silhouette.side, top - silhouette.side),
        lifted(normal, left, top - silhouette.side),
    };
    const uvs = [4][2]f32{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
    const white: Color = .{ 255, 255, 255, 255 };
    mesh.smoothTriangle(.{ corners[0], corners[1], corners[2] }, @splat(normal), .{ uvs[0], uvs[1], uvs[2] }, white);
    mesh.smoothTriangle(.{ corners[0], corners[2], corners[3] }, @splat(normal), .{ uvs[0], uvs[2], uvs[3] }, white);
    return math.normalize(lifted(normal, body[0], body[1]));
}

// ---------------------------------------------------------------------------
// Tests

const testing = std.testing;

/// Cursor space at the middle of the screen, looking straight down on the
/// map: the world's axes are the screen's.
const overhead: Space = .{
    .x = .{ 1, 0, 0 },
    .y = .{ 0, 1, 0 },
    .z = .{ 0, 0, 1 },
    .up = .{ 0, 0, 1 },
    .light = .{ 0, 0, 1 },
    .pixels_per_radius = 100_000,
};
const overhead_place: Vec3 = .{ 0, 0, 1 };

fn expectVec(expected: Vec3, actual: Vec3, tolerance: f64) !void {
    const want: [3]f64 = expected;
    const got: [3]f64 = actual;
    for (want, got) |a, b| try testing.expectApproxEqAbs(a, b, tolerance);
}

/// The lowest and highest any vertex stands above the map.
fn heights(mesh: *const Mesh, up: Vec3) [2]f64 {
    var range = [2]f64{ std.math.inf(f64), -std.math.inf(f64) };
    for (mesh.vertices.items) |vertex| {
        const height = math.dot(Vec3{ vertex.position[0], vertex.position[1], vertex.position[2] }, up);
        range = .{ @min(range[0], height), @max(range[1], height) };
    }
    return range;
}

test "cursor space has the screen's axes, and the map's normal faces the eye under the pointer" {
    const camera: Camera = .{ .lon = 0.7, .lat = -0.3, .distance = 3 };
    const size = [2]f64{ 1280, 800 };
    const space = Space.at(camera, .{ 639.5, 399.5 }, size, .{ 0, 5, 0 });
    try expectVec(camera.axes().right, space.x, 1e-9);
    try expectVec(camera.axes().up, space.y, 1e-9);
    try expectVec(camera.axes().back, space.z, 1e-9);
    try expectVec(.{ 0, 0, 1 }, space.up, 1e-9);
    // The lamp is over the top of the screen, a long way off.
    try testing.expect(space.light[1] > 0.9);
    // The globe's nearest point is 2 radii away; a pixel is 2 tan(18 degrees) / 800 of that.
    try testing.expectApproxEqRel(800.0 / (2 * @tan(Camera.fov_y / 2) * 2), space.pixels_per_radius, 1e-9);

    // Off to one side the axes are still at right angles, and z is the view ray.
    const aside = Space.at(camera, .{ 900, 300 }, size, .{ 0, 5, 0 });
    try testing.expectApproxEqAbs(@as(f64, 0), math.dot(aside.x, aside.y), 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0), math.dot(aside.x, aside.z), 1e-9);
    try expectVec(aside.z, math.cross(aside.x, aside.y), 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 1), math.length(aside.up), 1e-9);
    try testing.expect(aside.up[0] > 0 and aside.up[1] > 0);
}

test "the flag's pole stands upright on the hot spot" {
    var mesh = try Mesh.init(testing.allocator);
    defer mesh.deinit(testing.allocator);
    var actor: Actor = .{};
    const look: Look = .{ .flag = 1.5 };
    const options: Options = .{ .scale = 2 };
    for (0..120) |_| actor.update(look, overhead, overhead_place, 1.0 / 60.0, options);
    actor.build(&mesh, look, overhead, options);

    // Nothing is under the map, and the finial is the highest thing.
    const range = heights(&mesh, overhead.up);
    try testing.expect(range[0] > -2 * pole_radius * 2);
    try testing.expectApproxEqAbs(2 * (pole_length + 0.7 * finial_radius + finial_radius), range[1], 0.1);
    // The cloth is there, textured, and flies to the right of the pole.
    var textured: usize = 0;
    var furthest_right: f32 = 0;
    for (mesh.vertices.items) |vertex| {
        if (vertex.uv[0] < 0) continue;
        textured += 1;
        furthest_right = @max(furthest_right, vertex.position[0]);
    }
    try testing.expectEqual(@as(usize, (cloth_zig.columns - 1) * (cloth_zig.rows - 1) * 6), textured);
    try testing.expect(furthest_right > 2 * 0.6 * 27);
}

test "the boat's bow comes round to the pointer's course" {
    var actor: Actor = .{};
    var place = overhead_place;
    // The pointer travels toward the top of the screen, 240 pixels a second.
    for (0..90) |_| {
        place = math.normalize(place + Vec3{ 0, 4.0 / overhead.pixels_per_radius, 0 });
        actor.update(.boat, overhead, place, 1.0 / 60.0, .{});
    }
    try testing.expect(actor.heading.?[1] > 0.99);
    try testing.expectApproxEqAbs(@as(f64, 0), math.dot(actor.heading.?, place), 1e-9);
    // It comes about within a fifth of a second of the pointer doubling back.
    for (0..12) |_| {
        place = math.normalize(place - Vec3{ 0, 4.0 / overhead.pixels_per_radius, 0 });
        actor.update(.boat, overhead, place, 1.0 / 60.0, .{});
    }
    try testing.expect(actor.heading.?[1] < -0.9);
    // At a "Turn speed" of 0 it does not turn at all.
    for (0..30) |_| {
        place = math.normalize(place + Vec3{ 4.0 / overhead.pixels_per_radius, 0, 0 });
        actor.update(.boat, overhead, place, 1.0 / 60.0, .{ .turn = 0 });
    }
    try testing.expect(actor.heading.?[1] < -0.9);
    for (0..90) |_| {
        place = math.normalize(place + Vec3{ 0, 4.0 / overhead.pixels_per_radius, 0 });
        actor.update(.boat, overhead, place, 1.0 / 60.0, .{});
    }
    // Standing still, it keeps its heading.
    for (0..60) |_| actor.update(.boat, overhead, place, 1.0 / 60.0, .{});
    try testing.expect(actor.heading.?[1] > 0.99);

    // It lies on the water (or just above, as it heaves) with none of it
    // under, and its bow is the vertex furthest along the heading.
    var mesh = try Mesh.init(testing.allocator);
    defer mesh.deinit(testing.allocator);
    actor.build(&mesh, .boat, overhead, .{});
    var bow: Vec3 = .{ 0, 0, 0 };
    for (mesh.vertices.items) |vertex| {
        if (vertex.position[1] > bow[1]) bow = .{ vertex.position[0], vertex.position[1], vertex.position[2] };
    }
    try testing.expect(bow[1] > 16 and @abs(bow[0]) < 2);
    const range = heights(&mesh, overhead.up);
    try testing.expect(range[0] >= -1e-4 and range[0] < 1);
}

test "the oblique projection draws heights up the screen and leaves the map where it is" {
    // From 35 degrees above the map's plane, a pixel of height is
    // cos(35 degrees) of a pixel up the screen, and the model as it stands
    // is seen from below the screen's middle.
    const cos: f64 = @cos(std.math.degreesToRadians(35.0));
    const oblique = Oblique.at(overhead, 35);
    try expectVec(.{ 0, cos, 0 }, oblique.shear, 1e-12);
    try expectVec(math.normalize(Vec3{ 0, -cos, 1 }), oblique.toward_eye, 1e-12);
    // What lies on the map is not moved at all: the shear is along the map.
    try testing.expectApproxEqAbs(@as(f64, 0), math.dot(oblique.shear, overhead.up), 1e-12);
    // From straight overhead nothing is.
    try expectVec(.{ 0, 0, 0 }, Oblique.at(overhead, 90).shear, 1e-12);
    try expectVec(.{ 0, 0, 1 }, Oblique.at(overhead, 90).toward_eye, 1e-12);
}

test "the crab stands across the pointer's course, and does not turn round when it doubles back" {
    var actor: Actor = .{};
    var place = overhead_place;
    const step: Vec3 = .{ 4.0 / overhead.pixels_per_radius, 0, 0 };
    // It starts facing the bottom of the screen; the pointer travels right.
    for (0..90) |_| {
        place = math.normalize(place + step);
        actor.update(.crab, overhead, place, 1.0 / 60.0, .{});
    }
    try testing.expect(actor.facing.?[1] < -0.99);
    try testing.expect(actor.stride != 0);
    const walked = actor.stride;
    // Back the other way: the same facing, the legs running backward.
    for (0..90) |_| {
        place = math.normalize(place - step);
        actor.update(.crab, overhead, place, 1.0 / 60.0, .{});
    }
    try testing.expect(actor.facing.?[1] < -0.99);
    try testing.expectApproxEqAbs(@as(f64, 0), actor.stride, @abs(walked) * 0.02);

    var mesh = try Mesh.init(testing.allocator);
    defer mesh.deinit(testing.allocator);
    actor.build(&mesh, .crab, overhead, .{});
    try testing.expect(mesh.vertices.items.len % 3 == 0 and mesh.vertices.items.len < Mesh.most_vertices);
    const range = heights(&mesh, overhead.up);
    try testing.expect(range[0] >= 0 and range[1] > 10);
}

test "a rectangular flag gets a dark edge, and no other does" {
    var flag: [8 * 8 * 4]u8 = @splat(255);
    edgeFlag(&flag, .{ 8, 8 });
    try testing.expectEqualSlices(u8, &.{ 178, 178, 178, 255 }, flag[0..4]);
    try testing.expectEqualSlices(u8, &.{ 255, 255, 255, 255 }, flag[(3 * 8 + 3) * 4 ..][0..4]);

    var pennant: [8 * 8 * 4]u8 = @splat(255);
    pennant[3] = 0; // a clear corner
    edgeFlag(&pennant, .{ 8, 8 });
    try testing.expectEqual(@as(u8, 255), pennant[4]);
}

test "a jump of the pointer is not travel" {
    var actor: Actor = .{};
    actor.update(.boat, overhead, overhead_place, 1.0 / 60.0, .{});
    const before = actor.heading.?;
    actor.update(.boat, overhead, math.normalize(Vec3{ 0, 0.5, 1 }), 1.0 / 60.0, .{});
    try testing.expectApproxEqAbs(@as(f64, 0), math.length(actor.velocity), 1e-12);
    try testing.expect(math.dot(before, actor.heading.?) > 0.8);
}

test "the system cursor's cut-out is seen as its bitmap, and rises along its body" {
    var mesh = try Mesh.init(testing.allocator);
    defer mesh.deinit(testing.allocator);
    // An arrow whose body hangs down and to the right of its tip.
    const silhouette: Silhouette = .{ .side = 64, .hot_spot = .{ 16, 16 }, .body = .{ std.math.sqrt1_2, std.math.sqrt1_2 } };
    const axis = cutOut(&mesh, silhouette, overhead, 35).?;
    try testing.expectEqual(@as(usize, 6), mesh.vertices.items.len);
    // Seen from the eye, the texture's corners are a square of its size about the hot spot.
    try testing.expectEqual([2]f32{ -16, 16 }, mesh.vertices.items[0].position[0..2].*);
    try testing.expectEqual([2]f32{ 48, -48 }, mesh.vertices.items[2].position[0..2].*);
    // Along the body it rises by tan(tilt) of the distance across the screen.
    try testing.expectApproxEqAbs(@tan(std.math.degreesToRadians(35.0)), axis[2] / @sqrt(axis[0] * axis[0] + axis[1] * axis[1]), 1e-9);
    try testing.expect(axis[0] > 0 and axis[1] < 0);
    // So does every corner, by how far along the body it is seen.
    for (mesh.vertices.items) |vertex| {
        const along_body = (vertex.position[0] - vertex.position[1]) * std.math.sqrt1_2;
        try testing.expectApproxEqAbs(@tan(std.math.degreesToRadians(35.0)) * along_body, vertex.position[2], 1e-3);
    }

    // A lamp-side view that would see the cut-out edge-on gets none.
    var limb = overhead;
    limb.up = .{ std.math.sqrt1_2, -std.math.sqrt1_2, 0 };
    try testing.expectEqual(@as(?Vec3, null), cutOut(&mesh, silhouette, limb, 35));
}
