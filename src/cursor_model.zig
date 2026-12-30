//! The cursors the app draws in place of the system's while the mouse is on
//! the globe, as three-dimensional models standing on the map at the
//! pointer: a country's flag on a pole, a paper boat on water, and a crab
//! on the sea floor.
//!
//! A model is a triangle mesh, rebuilt every frame on the CPU:
//!   - the flag is cloth, simulated (cloth.zig), on the halyard of an
//!     upright pole: one rope (rope.zig) from the top of the pole to the
//!     cleat, on which every flag has its place by its distance along the
//!     rope, and along which it slides when it is hoisted or hauled down
//!     (`Actor.update`). The wind blows along the map toward the right of the screen, and
//!     the pole is carried through the air as the pointer moves over the
//!     globe;
//!   - the boat floats in the water, heaving, with the foot of its hull
//!     under the surface (which is an occluder with the hull's waterplane
//!     cut out of it: `addMapSurface`), and its bow turns to the pointer's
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
const obj_model = @import("obj_model.zig");
const rope_zig = @import("rope.zig");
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

    /// The `uv` of what is untextured and glossy: `gloss` is from 0,
    /// matte, to 1, and the glossier the brighter and the narrower the
    /// highlight of the lamp on it (`cursor_fs` in shaders.glsl).
    pub fn glossy(gloss: f64) [2]f32 {
        return .{ -1, @floatCast(std.math.clamp(gloss, 0, 1)) };
    }

    fn at(vertex: Vertex) Vec3 {
        return .{ vertex.position[0], vertex.position[1], vertex.position[2] };
    }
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
        const eye = camera.eye();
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
    /// The model's triangles, and after them the map's surface where the
    /// model is sunk in it (`surface_from`).
    vertices: std.ArrayList(Vertex) = .empty,
    pose: Pose = .{},
    /// How glossy the tubes and the ellipsoids that are added are
    /// (`Vertex.glossy`).
    gloss: f64 = 0,
    /// Where in `vertices` the map's surface begins, if the model has one:
    /// the water about the boat's hull. It is an occluder, not part of the
    /// model: the renderer draws it to the depth buffer alone, before the
    /// model, where it hides what of the model is under the map; it casts
    /// no shadow.
    surface_from: ?usize = null,

    /// What a mesh holds at most; any more triangles are left out.
    pub const most_vertices = 3 * 30000;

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
        mesh.gloss = 0;
        mesh.surface_from = null;
    }

    /// How many of `vertices`, from the first, are the model's.
    pub fn modelCount(mesh: Mesh) usize {
        return mesh.surface_from orelse mesh.vertices.items.len;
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
        const plain: [3][2]f32 = @splat(Vertex.glossy(mesh.gloss));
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

    /// A rope through `points`: a Catmull-Rom spline, so that it bends
    /// smoothly where the points are few, drawn as short tubes, `pieces`
    /// of them from each point to the next.
    fn rope(mesh: *Mesh, points: []const Vec3, radius: f64, pieces: usize, color: Color) void {
        if (points.len < 2) return;
        for (0..points.len - 1) |span| {
            const p1 = points[span];
            const p2 = points[span + 1];
            const p0 = if (span > 0) points[span - 1] else p1 + (p1 - p2);
            const p3 = if (span + 2 < points.len) points[span + 2] else p2 + (p2 - p1);
            var from = p1;
            for (1..pieces + 1) |piece| {
                const t = @as(f64, @floatFromInt(piece)) / @as(f64, @floatFromInt(pieces));
                const to = math.scale(math.scale(p1, 2) + math.scale(p2 - p0, t) +
                    math.scale(math.scale(p0, 2) - math.scale(p1, 5) + math.scale(p2, 4) - p3, t * t) +
                    math.scale(math.scale(p1 - p2, 3) + p3 - p0, t * t * t), 0.5);
                if (math.length(to - from) > 1e-6) mesh.tube(from, to, radius, radius, 6, color);
                from = to;
            }
        }
    }

    /// An ellipsoid with its axes along the local frame's.
    fn ellipsoid(mesh: *Mesh, centre: Vec3, radii: Vec3, color: Color) void {
        const stacks = 6;
        const slices = 10;
        const plain: [3][2]f32 = @splat(Vertex.glossy(mesh.gloss));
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

/// A flag's picture: how many times as wide as it is tall it is, and
/// where it is in the cursor's texture (left, top, right, bottom).
pub const Picture = struct {
    aspect: f64,
    uv: [4]f32 = .{ 0, 0, 1, 1 },
    /// Which flag it is a picture of: two pictures of one name are of one
    /// flag.
    name: Name = @splat(0),
};
/// The name of a flag, padded with zeros.
pub const Name = [40]u8;
/// The most flags that one halyard carries, those on their way up and
/// down among them: a bound on how many cloths are simulated, however
/// fast the pointer crosses borders.
pub const most_flags = cloth_zig.most_cloths;

/// What a flag is flown as. The roles are in the order of their places on
/// the halyard, from the top.
pub const Role = enum {
    /// A boat's ensign: the flag of its home, flown over a courtesy flag.
    ensign,
    /// A country's flag: that of the country that the pointer is on, and on
    /// a boat the courtesy flag, that of the country last pointed at. A
    /// boat with no courtesy flag to fly flies its home's flag as this.
    country,
    /// The flag of the region that the pointer is on.
    region,
};
pub const roles: comptime_int = @typeInfo(Role).@"enum".fields.len;

/// The flags of one halyard.
pub const Flags = struct {
    /// The picture of every flag that is to fly, and of every one that is
    /// still on the halyard, which is hauled down under its picture here.
    pictures: [most_flags]?Picture = @splat(null),
    /// Which of `pictures` each role flies; null for a role that flies
    /// no flag.
    flown: [roles]?usize = @splat(null),

    /// These flags, and `picture` flying as `role`.
    pub fn with(flags: Flags, role: Role, picture: Picture) Flags {
        var more = flags;
        more.flown[@intFromEnum(role)] = more.add(picture);
        return more;
    }

    /// These flags, and the picture of a flag that is not to fly.
    pub fn keeping(flags: Flags, picture: Picture) Flags {
        var more = flags;
        _ = more.add(picture);
        return more;
    }

    /// These flags, with none flying as `role`. The picture stays.
    pub fn without(flags: Flags, role: Role) Flags {
        var fewer = flags;
        fewer.flown[@intFromEnum(role)] = null;
        return fewer;
    }

    /// Where the picture is among `pictures`, put there if no picture of
    /// its name is; null if there is no room for it.
    fn add(flags: *Flags, picture: Picture) ?usize {
        for (&flags.pictures, 0..) |*held, nth| {
            if (held.*) |had| if (!std.mem.eql(u8, &had.name, &picture.name)) continue;
            held.* = picture;
            return nth;
        }
        return null;
    }

    /// The picture that a role flies.
    fn of(flags: *const Flags, role: usize) ?Picture {
        return flags.pictures[flags.flown[role] orelse return null];
    }

    /// The picture of the flag of a name.
    fn named(flags: *const Flags, name: Name) ?Picture {
        for (flags.pictures) |held| if (held) |picture| if (std.mem.eql(u8, &picture.name, &name)) return picture;
        return null;
    }
};

pub const Look = union(enum) {
    flag: Flags,
    /// The boat carries the same flagpole, on the same halyard; null if
    /// there is no picture of any flag for it.
    boat: ?Flags,
    crab,
};

pub const Options = struct {
    /// Framebuffer pixels per logical pixel of the models' measures.
    scale: f64 = 1,
    /// The "Wind" setting: a multiple of `wind_speed`.
    wind: f64 = 4,
    /// The "Wind direction" setting: where the wind blows to, in degrees
    /// clockwise from the top of the screen.
    wind_direction: f64 = 90,
    /// The "Halyard (rope), Side" setting: the side of the pole that its halyard
    /// and its cleat are on, in degrees clockwise from the top of the
    /// screen.
    halyard_side: f64 = 90,
    /// The "Show the air" setting.
    show_air: bool = false,
    /// The "Wind variation" and "Wind veer" settings.
    wind_variation: f64 = 1,
    wind_veer: f64 = 1,
    /// The "Gravity" and "Simulation speed" settings.
    gravity: f64 = 1,
    simulation_speed: f64 = 1,
    /// How long a flag takes to be hoisted to its place, to slide from
    /// one place to another and to be hauled down, in seconds of the
    /// user's time: `simulation_speed` does not change it.
    hoist_time: f64 = 0.3,
    /// The "Turbulence" setting.
    turbulence: f64 = 1,
    /// The "Air density" setting.
    air_density: f64 = 1,
    /// The "Air grid cells" setting.
    air_cells: usize = 24,
    /// The "Pole obstructs the air" setting.
    pole_obstructs_air: bool = false,
    /// The "Halyard (rope), Cleat height" setting: how far up the pole the halyard
    /// is made fast, as a share of the pole. The halyard is as long as
    /// reaches there, and the "Halyard (rope), Slack" longer.
    cleat_height: f64 = 0.1,
    /// The pole as a model, in metres, standing on the origin along z with
    /// its halyard's side toward y. It is drawn at its own size in place of
    /// the shaft and the finial that the pole's settings describe. The
    /// halyard's route is its object named "Halyard".
    pole_model: ?*const obj_model.Model = null,
    /// The "Pole, Height" setting, in feet, and the "Pole, Diameter"
    /// setting, in inches.
    pole_height: f64 = 18.5,
    pole_diameter: f64 = 3,
    /// The "Pole, Top diameter percentage" setting, as a share of the
    /// pole's diameter, and the "Pole, Taper length percentage" setting,
    /// the share of the pole's height that narrows to it. A catalogue's
    /// pole of 35 feet goes from 6 to 3 1/2 inches.
    pole_top_diameter: f64 = 0.58,
    pole_taper: f64 = 0.54,
    /// The "Finial diameter percentage" setting, in diameters of the
    /// pole, so that the ball keeps its proportion to whatever pole it
    /// tops.
    finial_diameter: f64 = 1.3,
    /// The "Finial" setting: whether the pole has one.
    finial: bool = true,
    /// The "Halyard (rope), Diameter" setting, in inches.
    halyard_diameter: f64 = 0.25,
    /// The "Cloth, Mesh columns" setting.
    cloth_columns: usize = 13,
    /// The "Cloth, Weight" and "Cloth, Bending stiffness" settings.
    fabric: cloth_zig.Fabric = .{},
    /// The "Turn speed" setting: a multiple of the turn rates.
    turn: f64 = 1,
    /// The "Travel before turning" setting, in pixels: how far the
    /// pointer has to go from where a model last took its course before
    /// it takes another.
    tow: f64 = 6,
    /// Whether nothing is simulated: the pole stands bare, its halyard
    /// straight, and no air moves. For while the globe is coming in.
    still: bool = false,
};

/// The model's units to a foot and to an inch. The flags are those of a
/// pole of 35 feet: a flag maker's sizing chart gives such a pole a flag
/// of 5 by 8 feet, and the flag under it is the next size down, 4 by 6
/// feet. By default the pole itself is about half that tall, so that the flags
/// are large enough to read.
const feet = 50.0 / 17.5;
const inch = feet / 12.0;
/// The "Pole, Height" setting's range, in feet: no shorter than holds both
/// flags.
pub const pole_heights = [2]f64{ 12, 40 };
/// The "Pole, Diameter" setting's range, in inches.
pub const pole_diameters = [2]f64{ 0.5, 24 };
/// The "Finial diameter percentage" setting's range, in diameters of the pole.
pub const finial_diameters = [2]f64{ 0.5, 4 };
/// The "Halyard (rope), Diameter" setting's range, in inches.
pub const halyard_diameters = [2]f64{ 0.25, 4 };

/// The most points that a model's halyard can have.
const most_route = 32;

/// A model's halyard as a loop: its path without the last point, where
/// that is the first again.
fn loopOf(path: []const Vec3) []const Vec3 {
    if (path.len > 1 and math.length(path[path.len - 1] - path[0]) == 0) return path[0 .. path.len - 1];
    return path;
}

/// The two long spans of a model's halyard, each by the place of its
/// first point in the loop: the fall that carries the flags, which is the
/// one that the halyard's origin is the upper end of, and the fall that
/// returns. The origin is the first vertex of the model's object, where
/// the halyard leaves the top of the pole.
const Falls = struct {
    carrying: usize,
    returning: usize,
    /// The place in the loop of the origin, an end of the carrying fall.
    origin: usize,

    const Fault = error{
        /// The loop does not have exactly two spans that are half as long
        /// as its longest or longer, or has two neighbours in one place.
        Spans,
        /// The object's first vertex is not the upper end of one of them.
        Origin,
    };

    fn of(path: []const Vec3, first: ?Vec3) Fault!Falls {
        const points = loopOf(path);
        if (points.len < 3 or points.len > most_route) return error.Spans;
        var longest: f64 = 0;
        for (points, 0..) |from, nth| {
            const long = math.length(points[(nth + 1) % points.len] - from);
            if (!(long > 0)) return error.Spans;
            longest = @max(longest, long);
        }
        var found: [2]usize = undefined;
        var count: usize = 0;
        for (points, 0..) |from, nth| {
            const to = points[(nth + 1) % points.len];
            if (math.length(to - from) < 0.5 * longest) continue;
            if (count == 2) return error.Spans;
            found[count] = nth;
            count += 1;
        }
        if (count != 2) return error.Spans;
        const start = first orelse return error.Origin;
        // Of two falls that both hang from the origin, the one farther
        // from the pole's axis carries the flags.
        var falls: ?Falls = null;
        var farthest: f64 = -1;
        for (found, 0..) |span, which| {
            const ends = [2]usize{ span, (span + 1) % points.len };
            for (ends, 0..) |end, nth| {
                const other = points[ends[1 - nth]];
                if (math.length(points[end] - start) != 0 or !(points[end][2] > other[2])) continue;
                const middle = math.scale(points[end] + other, 0.5);
                const out = @sqrt(middle[0] * middle[0] + middle[1] * middle[1]);
                if (!(out > farthest)) continue;
                farthest = out;
                falls = .{ .carrying = span, .returning = found[1 - which], .origin = end };
            }
        }
        return falls orelse error.Origin;
    }

    /// The place in the loop of the carrying fall's lower end, where the
    /// halyard comes to the cleat.
    fn cleat(falls: Falls, points: usize) usize {
        return if (falls.origin == falls.carrying) (falls.carrying + 1) % points else falls.carrying;
    }
};

/// The requirement of a flagpole's model that `model` does not meet, in
/// words for the log; null if it meets them all. The requirements are
/// those of "The flagpole model", the document beside the model's file.
pub fn poleModelFault(model: *const obj_model.Model) ?[]const u8 {
    const shaft = model.object("pole") orelse return "it has no object named Pole";
    if (shaft.count == 0) return "its Pole has no faces";
    const size = shaft.bounds.greatest - shaft.bounds.least;
    if (!(size[2] > 2 * @max(size[0], size[1]))) return "its Pole does not stand along Z";
    const middle = shaft.bounds.middle();
    if (@abs(middle[0]) > 0.05 * size[0] or @abs(middle[1]) > 0.05 * size[1]) return "its Pole's axis is not the Z axis";
    // The ground is the model's lowest point, whatever part that is of: a
    // base plate may be under the shaft.
    if (@abs(model.least[2]) > 0.01 * size[2]) return "its lowest point is not at z = 0";
    const halyard = model.object("halyard") orelse return "it has no object named Halyard";
    if (halyard.path.len < 3) return "its Halyard is not one chain of loose edges";
    if (loopOf(halyard.path).len > most_route) return "its Halyard has more than 32 points";
    const falls = Falls.of(halyard.path, halyard.origin) catch |fault| return switch (fault) {
        error.Spans => "its Halyard does not have two long spans, or has two points in one place",
        error.Origin => "its Halyard's first vertex is not the upper end of one of its two long spans",
    };
    const origin = loopOf(halyard.path)[falls.origin];
    if (!(origin[1] > @abs(origin[0]))) return "its Halyard is not on the +Y side of the Pole";
    return null;
}

/// A pole's model as what a rope cannot pass: its triangles, every part
/// of it, standing in the cursor's space as it is drawn there.
const Solid = struct {
    model: *const obj_model.Model,
    /// Unit vectors of the cursor's space along the model's axes.
    x: Vec3,
    y: Vec3,
    z: Vec3,

    /// How far behind a face a place can be and still be brought back out
    /// through it, in metres: a place farther in than that is past the
    /// face's own part of the model.
    const depth = 0.03;

    /// `place`, moved off the model's nearest face until it is `clear`
    /// of it; as it is if it is already.
    pub fn keptOut(solid: Solid, place: Vec3, clear: f64) Vec3 {
        const own: Vec3 = math.scale(.{ math.dot(place, solid.x), math.dot(place, solid.y), math.dot(place, solid.z) }, 1.0 / metre);
        const least = clear / metre;
        var nearest: f64 = @max(least, depth);
        var found: ?struct { on: Vec3, normal: Vec3 } = null;
        for (solid.model.triangles) |triangle| {
            if (math.length(own - triangle.centre) - triangle.reach >= nearest) continue;
            const on = triangle.nearest(own);
            const distance = math.length(own - on);
            if (distance >= nearest) continue;
            nearest = distance;
            found = .{ .on = on, .normal = math.normalize(triangle.normals[0] + triangle.normals[1] + triangle.normals[2]) };
        }
        const face = found orelse return place;
        const off = own - face.on;
        const moved = if (math.dot(off, face.normal) < 0 or nearest < 1e-9)
            face.on + math.scale(face.normal, least)
        else if (nearest < least)
            face.on + math.scale(off, least / nearest)
        else
            return place;
        if (!std.math.isFinite(moved[0] + moved[1] + moved[2])) return place;
        return math.scale(math.scale(solid.x, moved[0]) + math.scale(solid.y, moved[1]) + math.scale(solid.z, moved[2]), metre);
    }
};

/// The pole's measures in the model's units.
const Pole = struct {
    length: f64,
    radius: f64,
    finial: f64,
    halyard: f64,
    /// The shaft's radius at its top, and the height at which it starts
    /// to narrow to that: straight below, a frustum above.
    top_radius: f64,
    shoulder: f64,
    /// A model's shaft as it is made: its radius at each of these many
    /// heights, evenly from 0 to `length`. Null for the built pole, which
    /// is as `shoulder` and `top_radius` have it.
    profile: ?[rope_zig.profile_samples]f64 = null,
    /// Where the halyard leaves the top of the pole, which is its origin,
    /// and where it is made fast, each as how far it is to the side of the
    /// pole's axis, how far out toward the halyard's side, and how high;
    /// null for the top of the shaft, and for the "Halyard (rope), Cleat height"
    /// setting.
    hook: ?Vec3 = null,
    cleat: ?Vec3 = null,
    /// The halyard's path in the model's own coordinates, and which of
    /// its spans carries the flags: that one is simulated, and the rest,
    /// round the cleat and the sheave and back up the pole, are drawn as
    /// they are.
    route: [most_route]Vec3 = undefined,
    route_len: usize = 0,
    carrying: usize = 0,
    /// The span that is the halyard's other fall, back up from the cleat
    /// to the sheave: a rope of its own, simulated between its two ends.
    /// Null if the path has no second long span.
    returning: ?usize = null,

    /// The halyard's route: a loop, whose last point goes on to its first.
    fn path(pole: *const Pole) []const Vec3 {
        return pole.route[0..pole.route_len];
    }

    /// The shaft's radius at a height.
    fn radiusAt(pole: Pole, height: f64) f64 {
        if (pole.profile) |*profile| return rope_zig.profileAt(profile, pole.length, height);
        if (height <= pole.shoulder or pole.length <= pole.shoulder) return pole.radius;
        const along = @min((height - pole.shoulder) / (pole.length - pole.shoulder), 1);
        return pole.radius + (pole.top_radius - pole.radius) * along;
    }

    fn of(options: Options) Pole {
        var radius = 0.5 * inch * std.math.clamp(options.pole_diameter, pole_diameters[0], pole_diameters[1]);
        var length = feet * std.math.clamp(options.pole_height, pole_heights[0], pole_heights[1]);
        var hook: ?Vec3 = null;
        var cleat: ?Vec3 = null;
        var route: [most_route]Vec3 = undefined;
        var route_len: usize = 0;
        var carrying: usize = 0;
        var returning: ?usize = null;
        var profile: ?[rope_zig.profile_samples]f64 = null;
        const rope_width = @max(0.5 * inch * std.math.clamp(options.halyard_diameter, halyard_diameters[0], halyard_diameters[1]), 0.75 / options.scale);
        if (options.pole_model) |model| {
            // Its fittings are on the y side, so x measures the shaft.
            radius = 0.5 * metre * (model.greatest[0] - model.least[0]);
            length = metre * model.greatest[2];
            // The shaft's own shape, where the model names it: at each
            // height its radius is the farthest from the axis that an
            // edge of it is there. A part of it that is wider, such as a
            // base plate, is so only at its own heights.
            if (model.object("pole")) |shaft| if (shaft.count > 0) {
                const top = shaft.bounds.greatest[2];
                var made: [rope_zig.profile_samples]f64 = @splat(0);
                for (model.trianglesOf(shaft)) |triangle| for (0..3) |corner| {
                    const from = triangle.positions[corner];
                    const to = triangle.positions[(corner + 1) % 3];
                    const low = @min(from[2], to[2]);
                    const high = @max(from[2], to[2]);
                    if (!(top > 0) or !(high >= 0) or !(low <= top)) continue;
                    const scale_to = (rope_zig.profile_samples - 1) / top;
                    const first: usize = @intFromFloat(@ceil(@max(low, 0) * scale_to - 1e-9));
                    const last: usize = @intFromFloat(@floor(@min(high, top) * scale_to + 1e-9));
                    var nth = first;
                    while (nth <= last and nth < rope_zig.profile_samples) : (nth += 1) {
                        const height = @as(f64, @floatFromInt(nth)) / scale_to;
                        const share = if (high > low) std.math.clamp((height - from[2]) / (to[2] - from[2]), 0, 1) else 0;
                        const at = from + math.scale(to - from, share);
                        made[nth] = @max(made[nth], @sqrt(at[0] * at[0] + at[1] * at[1]));
                        // A level edge is all at this height.
                        if (!(high > low)) made[nth] = @max(made[nth], @sqrt(to[0] * to[0] + to[1] * to[1]));
                    }
                };
                for (&made) |*sample| sample.* *= metre;
                length = metre * top;
                radius = rope_zig.profileAt(&made, length, 0.5 * length);
                profile = made;
            };
            // The halyard's path is drawn in the model: a loop over the
            // sheave, down, round the cleat and back up. Its two long
            // spans are its falls, and the flags hang on the one that
            // the object's first vertex is the upper end of: the
            // halyard's origin, with that span's lower end where the
            // halyard comes to the cleat.
            if (model.object("halyard")) |halyard| if (Falls.of(halyard.path, halyard.origin)) |falls| {
                const points = loopOf(halyard.path);
                carrying = falls.carrying;
                returning = falls.returning;
                // The model's points are on what the rope goes round. A
                // rope has its thickness, so its middle is half of that
                // out from each: away from the inside of the bend that
                // the route makes there, and clear of the shaft.
                const clear = 0.5 * rope_width / metre;
                // The shaft in the model's own measure.
                var own: rope_zig.Pole = if (profile) |made| .{ .axis = .{ 0, 0, 1 }, .length = length / metre, .profile = made } else .frustum(.{ 0, 0, 1 }, length / metre, radius / metre, radius / metre, length / metre);
                if (profile != null) for (&own.profile) |*sample| {
                    sample.* /= metre;
                };
                route_len = points.len;
                for (route[0..route_len], points, 0..) |*point, at, nth| {
                    const before = points[(nth + points.len - 1) % points.len];
                    const after = points[(nth + 1) % points.len];
                    const outward = math.normalize(at - before) + math.normalize(at - after);
                    point.* = at;
                    if (math.length(outward) > 1e-6) point.* += math.scale(math.normalize(outward), clear);
                    point.* = own.keptOut(point.*, clear);
                }
                hook = math.scale(route[falls.origin], metre);
                cleat = math.scale(route[falls.cleat(route_len)], metre);
                // The shaft's radius, for all that takes it as one
                // measure, is its radius where the halyard is made fast.
                if (profile) |*made| radius = rope_zig.profileAt(made, length, cleat.?[2]);
            } else |_| {};
        }
        return .{
            .hook = hook,
            .cleat = cleat,
            .route = route,
            .route_len = route_len,
            .carrying = carrying,
            .returning = returning,
            .top_radius = radius * std.math.clamp(options.pole_top_diameter, 0.1, 1),
            .shoulder = length * (1 - std.math.clamp(options.pole_taper, 0, 1)),
            .profile = profile,
            .length = length,
            .radius = radius,
            .finial = radius * std.math.clamp(options.finial_diameter, finial_diameters[0], finial_diameters[1]),
            // Never under 1.5 pixels across: a thinner tube falls between
            // the samples of some pixels and is drawn in steps.
            .halyard = rope_width,
        };
    }

    /// The shaft as the rope meets it, standing along `axis`.
    fn shape(pole: Pole, axis: Vec3) rope_zig.Pole {
        if (pole.profile) |profile| return .{ .axis = axis, .length = pole.length, .profile = profile };
        return .frustum(axis, pole.length, pole.radius, pole.top_radius, pole.shoulder);
    }

    /// The two ends of the halyard's returning fall, in the cursor's
    /// measure, on a pole that stands as `flag` has it; null if the
    /// halyard has none.
    fn returningEnds(pole: Pole, flag: Flag) ?[2]Vec3 {
        const span = pole.returning orelse return null;
        const side = math.cross(flag.halyard_side, flag.pole);
        var ends: [2]Vec3 = undefined;
        for (&ends, [2]Vec3{ pole.route[span], pole.route[(span + 1) % pole.route_len] }) |*end, point| {
            end.* = math.scale(math.scale(side, point[0]) + math.scale(flag.halyard_side, point[1]) + math.scale(flag.pole, point[2]), metre);
            end.* = pole.shape(flag.pole).keptOut(end.*, 0.5 * pole.halyard);
        }
        return ends;
    }
};
const metre = feet / 0.3048;
const country_hoist = 5 * feet;
const region_hoist = 4 * feet;
/// The cleat stays under a region's flag.
pub const highest_cleat = 0.2;
/// How far along the halyard from its origin the uppermost flag's upper
/// corner is.
const hook_drop = 2.0;
/// The length of halyard between one flag and the next under it.
const flag_gap = 3.0;
/// The size that a flag is bent on at, by the cleat, and that it is hauled
/// down to, as a share of its own.
const bent_on_size = 0.05;
/// The least and the most seconds that hoisting a flag can be set to take.
pub const hoist_times = [2]f64{ 0.1, 10 };
/// How much longer the halyard's returning fall is than the straight line
/// from the cleat to the sheave, as a share of that: it is hauled taut.
const fall_slack = 0.00005;
const halyard_color: Color = .{ 226, 222, 208, 255 };
const pole_color: Color = .{ 61, 61, 69, 255 };

/// A linear colour, as a model's material has its base colour, in sRGB.
fn encoded(linear: [3]f32) Color {
    var color: Color = .{ 0, 0, 0, 255 };
    for (color[0..3], linear) |*channel, value| {
        const light = std.math.clamp(value, 0, 1);
        const curved = if (light <= 0.0031308) 12.92 * light else 1.055 * std.math.pow(f32, light, 1.0 / 2.4) - 0.055;
        channel.* = @intFromFloat(@round(255 * curved));
    }
    return color;
}
const finial_color: Color = .{ 237, 194, 77, 255 };
/// How glossy the built pole's paint is and the finial's gilding
/// (`Vertex.glossy`). A model's pole is as glossy as its materials are.
const pole_gloss = 0.5;
const finial_gloss = 0.85;

/// Pixels a second, and a second squared.
const wind_speed = 10.0;
const gravity = 110.0;

/// A movement of the pointer longer than this in one frame is taken for a
/// jump (it left the globe and came back elsewhere), not for travel.
const farthest_step = 120.0;
/// The pointer's velocity is averaged over about this many seconds: a
/// mouse moves by whole pixels, whose direction from frame to frame is
/// noise.
const velocity_smoothing = 0.06;
/// The models are steered as if towed: the pointer's course is the way to
/// it from a point that trails it by `Options.tow` pixels. However slowly
/// the pointer moves, that is a steady direction, which the direction of
/// one frame's whole-pixel step is not. This is the shortest tow there is.
const shortest_tow = 0.5;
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
/// The boat's draught: how far under the water its keel is, at the middle
/// of its heave and at the heave's two ends. In the boat's own units, of
/// which its hull is 7.5 high amidships.
const draught = 3.0;
const heave = 1.3;
/// How far from the middle of the boat's waterplane the water's surface
/// (`addMapSurface`) reaches, in the boat's units: far past the hull,
/// which is 36 long, so that the surface still hides the keel where it
/// is seen nearly edge on, at the globe's limb.
const water_reach = 2000.0;
/// How far the crab walks for one cycle of its legs.
const stride_length = 9.0;

const Flag = struct {
    /// Unit vectors: the pole, from its foot; the way the cloth lies at
    /// rest, at right angles to the pole; the wind; the side of the pole
    /// that its halyard is on.
    pole: Vec3,
    fly_direction: Vec3,
    halyard_side: Vec3,
    wind: Vec3,
    /// The halyard's fall that carries the flags: from its origin at the
    /// top of the pole to the cleat.
    run: cloth_zig.Run,
};

/// How long and how tall a flag of `aspect` is, where most flags are
/// `tall`: flags are as tall as each other unless that would make one
/// very long (Qatar's is 11:28) or, for one taller than wide, very small.
fn flagSize(aspect: f64, tall: f64) struct { fly: f64, hoist: f64 } {
    const longest = tall * 30.0 / 18.0;
    if (tall * aspect > longest) return .{ .fly = longest, .hoist = longest / aspect };
    if (aspect < 1) return .{ .fly = tall * 22.0 / 18.0 * aspect, .hoist = tall * 22.0 / 18.0 };
    return .{ .fly = tall * aspect, .hoist = tall };
}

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

/// How the pole stands and where its halyard runs. `mast` is the way the
/// pole stands where it does not stand upright on the map: in the boat,
/// which rocks.
fn flagPose(space: Space, options: Options, mast: ?Vec3) Flag {
    const shaft: Pole = .of(options);
    const pole = mast orelse space.up;
    // Where the wind blows to, in degrees clockwise from the top of the
    // screen.
    const bearing = std.math.degreesToRadians(options.wind_direction);
    const wind = alongSurface(space.up, .{ @sin(bearing), @cos(bearing), 0 });
    const fly_direction = alongSurface(pole, wind);
    const side_bearing = std.math.degreesToRadians(options.halyard_side);
    const halyard_side = alongSurface(pole, alongSurface(space.up, .{ @sin(side_bearing), @cos(side_bearing), 0 }));
    const side = math.cross(halyard_side, pole);

    // The built pole's halyard lies on its shaft: from the top of it to
    // the cleat's height.
    const cleat_height = shaft.length * std.math.clamp(options.cleat_height, 0, highest_cleat);
    var ends: [2]Vec3 = undefined;
    for (&ends, [2]Vec3{
        shaft.hook orelse .{ 0, shaft.radiusAt(shaft.length) + 0.5 * shaft.halyard, shaft.length },
        shaft.cleat orelse .{ 0, shaft.radiusAt(cleat_height) + 0.5 * shaft.halyard, cleat_height },
    }) |*end, own| end.* = math.scale(side, own[0]) + math.scale(halyard_side, own[1]) + math.scale(pole, own[2]);
    return .{
        .pole = pole,
        .fly_direction = fly_direction,
        .halyard_side = halyard_side,
        .wind = wind,
        .run = .{
            .ends = ends,
            // As long as reaches the cleat, and the "Halyard (rope), Slack" longer.
            .length = math.length(ends[1] - ends[0]) + std.math.clamp(options.fabric.halyard_slack, 0, 1) * country_hoist,
            .width = shaft.halyard,
        },
    };
}

/// A flag's place on the halyard where it flies, and how many times as
/// long as its hoist its fly is.
const Station = struct {
    hoist: cloth_zig.Hoist,
    fly_per_hoist: f64,
};

/// Where each of `flags` that is to fly has its place, on a halyard
/// `length` long: one under another from the top in the order of their
/// roles, `flag_gap` apart. The uppermost is the size of a country's flag
/// and the others that of a region's. The pole has room under a country's
/// flag for a region's, so that the country's is the same with and
/// without one. A halyard too short for them all holds what is past its
/// end at its end.
fn stations(flags: Flags, length: f64) [roles]?Station {
    var found: [roles]?Station = @splat(null);
    var top: f64 = hook_drop;
    var tall: f64 = country_hoist;
    for (&found, 0..) |*station, role| {
        const picture = flags.of(role) orelse continue;
        const size = flagSize(if (picture.aspect > 0) picture.aspect else 1.5, tall);
        const bottom = @min(top + size.hoist, length);
        station.* = .{
            .hoist = .{ .top = std.math.clamp(top, 0, @max(bottom - bent_on_size * size.hoist, 0)), .bottom = bottom },
            .fly_per_hoist = size.fly / size.hoist,
        };
        top += size.hoist + flag_gap;
        tall = region_hoist;
    }
    return found;
}

/// A share of a way, 0 to 1, eased at both ends by Perlin's quintic
/// (smootherstep): it starts and stops with no velocity and no
/// acceleration, where the cubic stops with its greatest deceleration,
/// which jerks a cloth that is carried by it.
///   Perlin, K. (2002). Improving Noise. ACM Transactions on Graphics
///   21(3), 681-682. https://doi.org/10.1145/566654.566636
fn eased(share: f64) f64 {
    const t = std.math.clamp(share, 0, 1);
    return t * t * t * (t * (6 * t - 15) + 10);
}

/// A flag's travel along the halyard: from one place on it to another,
/// eased at both ends. Each corner of the hoist goes its own way, so a
/// flag that is hoisted from the cleat, where it is bent on small, grows
/// as it rises.
const Haul = struct {
    from: cloth_zig.Hoist = .{ .top = 0, .bottom = 0 },
    to: cloth_zig.Hoist = .{ .top = 0, .bottom = 0 },
    /// How much of the way it has gone, 0 to 1.
    share: f64 = 1,
    /// Whether it is being hauled down: its flag is gone when it is down.
    struck: bool = false,
    /// How tall its flag is where it flies, and how many times as long as
    /// that its fly is.
    full: f64 = 0,
    fly_per_hoist: f64 = 1.5,

    /// Standing at `station`.
    fn at(station: Station) Haul {
        return .{ .from = station.hoist, .to = station.hoist, .full = station.hoist.height(), .fly_per_hoist = station.fly_per_hoist };
    }

    /// Where the hoist is now.
    fn now(haul: Haul) cloth_zig.Hoist {
        return .between(haul.from, haul.to, eased(haul.share));
    }

    /// Where the flag is bent on and comes down to: its lower corner at
    /// the cleat, the end of a halyard `length` long.
    fn bentOn(haul: Haul, length: f64) cloth_zig.Hoist {
        return .{ .top = length - bent_on_size * haul.full, .bottom = length };
    }

    /// Sets it going to `to` from where it is now. Sent back to where it
    /// came from, it goes back the way it came.
    fn aim(haul: *Haul, to: cloth_zig.Hoist) void {
        if (same(to, haul.to)) return;
        if (same(to, haul.from)) {
            std.mem.swap(cloth_zig.Hoist, &haul.from, &haul.to);
            haul.share = 1 - haul.share;
            return;
        }
        haul.from = haul.now();
        haul.to = to;
        haul.share = 0;
    }

    fn same(a: cloth_zig.Hoist, b: cloth_zig.Hoist) bool {
        return @abs(a.top - b.top) < 1e-6 and @abs(a.bottom - b.bottom) < 1e-6;
    }
};

/// How the boat floats: where the point under the middle of its keel is,
/// in the cursor's measure, and unit vectors toward its bow, to its port
/// side and up its mast.
const BoatFrame = struct {
    origin: Vec3,
    x: Vec3,
    y: Vec3,
    z: Vec3,

    fn at(frame: BoatFrame, point: Vec3) Vec3 {
        return frame.origin + math.scale(frame.x, point[0]) + math.scale(frame.y, point[1]) + math.scale(frame.z, point[2]);
    }
};

fn boatFrame(actor: *const Actor, space: Space) BoatFrame {
    // Upright in the water: its mast is the map's normal and its bow is
    // its heading.
    const mast = space.up;
    const bow = alongSurface(mast, space.fromWorld(actor.heading orelse space.x));
    const port = math.cross(mast, bow);
    // It rocks in the water: a roll about the bow, then a pitch about the
    // beam, and a heave about its draught, the keel always under the
    // surface. Under way its bow rides higher, which is also what tells
    // bow from stern: the boat is the same at both ends.
    const under_way = @min(math.length(actor.velocity) / fastest_trim, 1);
    const roll = std.math.degreesToRadians(5.0) * @sin(1.7 * actor.time);
    const pitch = std.math.degreesToRadians(3.0) * @sin(1.1 * actor.time + 0.6) + std.math.degreesToRadians(bow_trim) * under_way;
    const rolled_port = math.scale(port, @cos(roll)) + math.scale(mast, @sin(roll));
    const rolled_mast = math.cross(bow, rolled_port);
    const pitched_bow = math.scale(bow, @cos(pitch)) + math.scale(rolled_mast, @sin(pitch));
    return .{
        .origin = math.scale(mast, heave * @sin(1.3 * actor.time) - draught),
        .x = pitched_bow,
        .y = rolled_port,
        .z = math.cross(pitched_bow, rolled_port),
    };
}

/// How much of the foot of a pole's model is left out where the pole
/// stands in the boat: what is lower than this, which is inside the
/// boat's peak.
const hidden_afloat = 10.0;

/// A flag on the halyard: flying, or on its way up or down.
const Hoisted = struct {
    name: Name,
    /// Its cloth, in logical pixels, and how far it has been hauled.
    cloth: cloth_zig.Cloth,
    haul: Haul,
    /// How many flags had come to the halyard before it.
    arrival: u64,
};

/// What a model keeps from one frame to the next.
pub const Actor = struct {
    /// The flags on the halyard (they keep their pose while a crab is the
    /// look), and how many have ever come to it.
    hoisted: [most_flags]?Hoisted = @splat(null),
    arrivals: u64 = 0,
    /// The halyard's fall that carries them, and the air that they all
    /// fly in.
    halyard: ?cloth_zig.Halyard = null,
    air: cloth_zig.Atmosphere = .{},
    /// How far the pole has taken on the boat's rocking, from upright on
    /// the map (0) to standing as the boat's mast (1).
    rocking: f64 = 0,
    /// How far above the map the pole's foot was a frame ago.
    lifted: f64 = 0,
    /// The halyard's returning fall, where the pole's model has one.
    fall: ?rope_zig.Rope = null,
    /// The cursor's space as it was a frame ago, which the cloths and the
    /// falls are still in.
    axes: ?Space = null,
    /// Unit vectors of the world, along the map: the way the boat's bow
    /// points, and the way the crab faces. Null until first wanted.
    heading: ?Vec3 = null,
    facing: ?Vec3 = null,
    /// The phase of the crab's walk, in radians.
    stride: f64 = 0,
    time: f64 = 0,
    /// The point of the unit globe that was under the pointer last frame.
    place: ?Vec3 = null,
    /// The point that trails the pointer by up to `Options.tow`.
    trail: ?Vec3 = null,
    /// The pointer's velocity over the globe, smoothed: a vector of the
    /// world, in logical pixels a second.
    velocity: Vec3 = .{ 0, 0, 0 },

    /// The way the pole stands where it does not stand upright on the
    /// map: between upright and the boat's mast, as far as it has taken
    /// on the boat's rocking.
    fn poleAxis(actor: *const Actor, space: Space) ?Vec3 {
        if (actor.rocking <= 0) return null;
        return math.normalize(space.up + math.scale(boatFrame(actor, space).z - space.up, actor.howAfloat()));
    }

    /// How far afloat the pole is, eased at both ends: 0 ashore and 1 in
    /// the boat. It is the boat's size, as a share of its own, and how
    /// much of the boat's rocking the pole has taken on: the boat grows
    /// under the pole from nothing as the pole comes to rock with it.
    fn howAfloat(actor: *const Actor) f64 {
        return eased(actor.rocking);
    }

    /// How far above the map the pole's foot is: the boat's heave, as
    /// far as the pole has taken on the boat's rocking.
    fn poleLift(actor: *const Actor) f64 {
        return actor.howAfloat() * heave * @sin(1.3 * actor.time);
    }

    /// The names of the flags on the halyard, the last to come first.
    pub fn onHalyard(actor: *const Actor, names: *[most_flags]Name) []const Name {
        var arrivals: [most_flags]u64 = undefined;
        var count: usize = 0;
        for (&actor.hoisted) |*slot| {
            const flag = if (slot.*) |*flag| flag else continue;
            var at = count;
            while (at > 0 and arrivals[at - 1] < flag.arrival) : (at -= 1) {
                arrivals[at] = arrivals[at - 1];
                names[at] = names[at - 1];
            }
            arrivals[at] = flag.arrival;
            names[at] = flag.name;
            count += 1;
        }
        return names[0..count];
    }

    /// The flag of a name, if it is on the halyard.
    fn flagNamed(actor: *Actor, name: Name) ?*Hoisted {
        for (&actor.hoisted) |*slot| if (slot.*) |*flag| if (std.mem.eql(u8, &flag.name, &name)) return flag;
        return null;
    }

    /// A place for one more flag on the halyard. From a full one, the
    /// first to have come of the flags that are being hauled down is
    /// taken off, wherever it is on its way. Null if every flag on a full
    /// halyard is to fly.
    fn room(actor: *Actor) ?*?Hoisted {
        var first: ?*?Hoisted = null;
        for (&actor.hoisted) |*slot| {
            const flag = if (slot.*) |*flag| flag else return slot;
            if (!flag.haul.struck) continue;
            if (first) |found| if (found.*.?.arrival < flag.arrival) continue;
            first = slot;
        }
        const taken = first orelse return null;
        taken.* = null;
        return taken;
    }

    /// The pointer has left the globe: wherever it comes back, it has not
    /// travelled there.
    pub fn forget(actor: *Actor) void {
        actor.place = null;
        actor.trail = null;
        actor.velocity = .{ 0, 0, 0 };
        for (&actor.hoisted) |*slot| slot.* = null;
        actor.halyard = null;
        actor.air.started = false;
        actor.fall = null;
        actor.axes = null;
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
        // A jump of the pointer leaves the trail behind with the travel.
        if (math.length(moved) == 0 and actor.trail != null and math.length(place - actor.trail.?) * pixels_per_radius > farthest_step) actor.trail = null;
        const towed = place - (actor.trail orelse place);
        const along_map = towed - math.scale(place, math.dot(towed, place));
        const tow = math.length(along_map) * pixels_per_radius;
        if (actor.trail == null) actor.trail = place;
        const tow_length = @max(options.tow, shortest_tow);
        if (tow > tow_length) {
            const course = math.scale(along_map, pixels_per_radius / tow);
            actor.trail = place - math.scale(course, tow_length / pixels_per_radius);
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

        // The boat carries the flagpole, and its cloths go on as they are.
        const carried: ?Flags = switch (look) {
            .flag => |flags| flags,
            .boat => |flags| flags,
            .crab => null,
        };
        // The cloths are kept in the cursor's space, which turns against
        // the world as the globe is turned under the pointer and as the
        // pointer crosses the window. They stay as they are in the world:
        // a pole that is carried round with the globe takes its flags
        // with it whole, and does not swing them.
        if (actor.axes) |was| {
            const rows = [3]Vec3{ was.fromWorld(space.x), was.fromWorld(space.y), was.fromWorld(space.z) };
            for (&actor.hoisted) |*slot| if (slot.*) |*flag| flag.cloth.turn(rows);
            if (actor.halyard) |*halyard| halyard.turn(rows);
            actor.air.turn(rows);
            if (actor.fall) |*fall| fall.turn(rows);
        }
        actor.axes = space;
        if (look == .crab) return;
        const afloat = look == .boat;
        // Whether the pole was there a frame ago, with flags or bare.
        const standing = actor.halyard != null;
        // The pole takes on the boat's rocking, and gives it up on land,
        // over the time that a flag is hoisted in.
        if (!standing) actor.rocking = if (afloat) 1 else 0;
        // In the user's time, as the setting is, whatever the cloth's is.
        const hauled = seconds / std.math.clamp(options.hoist_time, hoist_times[0], hoist_times[1]);
        actor.rocking = std.math.clamp(actor.rocking + if (afloat) hauled else -hauled, 0, 1);
        const given = carried orelse return;
        // The cloths are kept about the pole's foot, which the pointer
        // carries over the map and the boat's heave lifts.
        const lifted = actor.poleLift();
        const carried_by = space.fromWorld(moved) + math.scale(space.up, lifted - actor.lifted);
        actor.lifted = lifted;

        const shaft: Pole = .of(options);
        const flag = flagPose(space, options, actor.poleAxis(space));
        const run = flag.run;
        if (options.still) {
            actor.halyard = .init(run.ends);
            actor.fall = if (shaft.returningEnds(flag)) |ends| .init(ends) else null;
            return;
        }
        if (actor.halyard == null) actor.halyard = .init(run.ends);
        const halyard = &actor.halyard.?;

        // The one rule for every flag: it has a place on the halyard
        // while it is to fly, which is its role's station; it comes to
        // the halyard at the cleat, bent on small, and leaves it there;
        // and it slides to wherever its place now is. A flag is its own
        // cloth: where a role's flag gives way to another, the one is
        // hauled down as the other is hoisted. No flag's travel has to do
        // with another's, and two may pass. On a pole that was not there
        // a frame ago, the flags are in their places from the start; to
        // one that stood bare, a flag is hoisted like any other.
        const wanted = stations(given, run.length);
        for (&actor.hoisted) |*slot| {
            const hoisted = if (slot.*) |*hoisted| hoisted else continue;
            const haul = &hoisted.haul;
            const station: ?Station = for (wanted, 0..) |station, role| {
                if (given.of(role)) |picture| if (std.mem.eql(u8, &picture.name, &hoisted.name)) break station;
            } else null;
            if (station) |berth| {
                haul.aim(berth.hoist);
                haul.full = berth.hoist.height();
                haul.fly_per_hoist = berth.fly_per_hoist;
                haul.struck = false;
            } else if (!haul.struck) {
                haul.aim(haul.bentOn(run.length));
                haul.struck = true;
            }
            haul.share = @min(haul.share + hauled, 1);
            if (haul.struck and haul.share >= 1) slot.* = null;
        }
        for (wanted, 0..) |station, role| {
            const berth = station orelse continue;
            const name = given.of(role).?.name;
            if (actor.flagNamed(name) != null) continue;
            const slot = actor.room() orelse continue;
            var haul: Haul = .at(berth);
            if (standing) {
                haul.from = haul.bentOn(run.length);
                haul.share = 0;
            }
            const hoist = haul.now();
            slot.* = .{
                .name = name,
                .cloth = .init(hoist, halyard.at(run.length, hoist.top), halyard.at(run.length, hoist.bottom), flag.fly_direction, hoist.height() * haul.fly_per_hoist, options.cloth_columns),
                .haul = haul,
                .arrival = actor.arrivals,
            };
            actor.arrivals += 1;
        }
        var flown: [most_flags]cloth_zig.Flown = undefined;
        var count: usize = 0;
        for (&actor.hoisted) |*slot| {
            const hoisted = if (slot.*) |*hoisted| hoisted else continue;
            const hoist = hoisted.haul.now();
            const fly = hoist.height() * hoisted.haul.fly_per_hoist;
            // A flag on its way up or down has as much of the mesh as it
            // has of its size.
            const columns = cloth_zig.Cloth.columnsAt(options.cloth_columns, hoist.height() / hoisted.haul.full);
            if (hoisted.cloth.columns != columns) hoisted.cloth = hoisted.cloth.remeshed(columns, 1 / hoisted.haul.fly_per_hoist);
            flown[count] = .{ .cloth = &hoisted.cloth, .hoist = hoist, .fly = fly };
            count += 1;
        }

        // The air is about the flags where they fly, hanging straight:
        // from the uppermost station's top to the lowest one's bottom.
        var reach: [2]f64 = .{ std.math.inf(f64), -std.math.inf(f64) };
        var longest: f64 = 0;
        for (wanted) |station| if (station) |berth| {
            reach = .{ @min(reach[0], berth.hoist.top), @max(reach[1], berth.hoist.bottom) };
            longest = @max(longest, berth.hoist.height() * berth.fly_per_hoist);
        };
        if (!(reach[1] > reach[0])) {
            reach = .{ hook_drop, hook_drop + country_hoist };
            longest = country_hoist * 1.5;
        }
        const down = math.normalize(run.ends[1] - run.ends[0]);
        const span = [2]Vec3{ run.ends[0] + math.scale(down, reach[0]), run.ends[0] + math.scale(down, reach[1]) };

        // The cloth's time; the pole is carried in the user's.
        const cloth_seconds = seconds * options.simulation_speed;
        const air: cloth_zig.Air = .{
            .gravity = math.scale(space.up, -gravity * options.gravity),
            .wind = math.scale(flag.wind, wind_speed * options.wind),
            .downwind = flag.wind,
            // No ground: a flag is not to lie on it. Cloth that hangs
            // lower than the pole's foot passes the map and is drawn over
            // it, as all of the model is.
            .ground = null,
            .pole = .{ .foot = .{ 0, 0, 0 }, .top = math.scale(flag.pole, shaft.length), .radius = shaft.radius },
            .turbulence = options.turbulence,
            .wind_variation = options.wind_variation,
            .wind_veer = options.wind_veer,
            .density = options.air_density,
            .cells = options.air_cells,
            .pole_obstructs = options.pole_obstructs_air,
        };
        cloth_zig.advance(halyard, flown[0..count], &actor.air, cloth_seconds, run, span, longest, carried_by, air, options.fabric, shaft.shape(flag.pole));

        // The returning fall is in the flags' air.
        if (shaft.returningEnds(flag)) |ends| {
            if (actor.fall == null) actor.fall = .init(ends);
            // It cannot pass the model, any part of it.
            const solid: Solid = .{ .model = options.pole_model.?, .x = math.cross(flag.halyard_side, flag.pole), .y = flag.halyard_side, .z = flag.pole };
            actor.fall.?.advance(cloth_seconds, ends, math.length(ends[1] - ends[0]) * (1 + fall_slack), shaft.halyard, carried_by, air.gravity, &actor.air, solid);
        } else actor.fall = null;
    }

    /// Builds the model as `update` left it, standing on the map: it is
    /// tall along `space.up`, and the map is the plane through the origin.
    pub fn build(actor: *const Actor, mesh: *Mesh, look: Look, space: Space, options: Options) void {
        mesh.clear();
        switch (look) {
            .flag, .boat => {
                const flown: ?Flags = switch (look) {
                    .flag => |given| given,
                    .boat => |given| given,
                    .crab => unreachable,
                };
                // The boat is under the pole while the pole is at all
                // afloat, at the size that goes with that.
                const size = actor.howAfloat();
                var hull_count: usize = 0;
                if (size > 0) {
                    const frame = boatFrame(actor, space);
                    mesh.pose = .{ .origin = math.scale(frame.origin, options.scale * size), .x = frame.x, .y = frame.y, .z = frame.z, .scale = options.scale * size };
                    hull_count = addPaperBoat(mesh);
                }
                // The flagpole stands in it where it stands on the map,
                // and rocks with it.
                if (flown) |given| actor.buildFlags(mesh, given, space, options, hidden_afloat * size);
                mesh.pose = .{};
                if (hull_count > 0) addMapSurface(mesh, mesh.vertices.items[0..hull_count], space.up, water_reach * options.scale);
            },
            .crab => {
                const up = space.up;
                const forward = alongSurface(up, space.fromWorld(actor.facing orelse -space.y));
                mesh.pose = .{ .x = math.cross(forward, up), .y = forward, .z = up, .scale = options.scale };
                addCrab(mesh, actor.stride);
            },
        }
    }

    /// Adds the flagpole and its flags to the mesh. What of the pole's
    /// model is lower than `hidden` is left out: its foot, which is inside
    /// the peak of the boat that it stands in.
    fn buildFlags(actor: *const Actor, mesh: *Mesh, given: Flags, space: Space, options: Options, hidden: f64) void {
        {
            {
                const flag = flagPose(space, options, actor.poleAxis(space));
                // Its foot rises and falls with the boat.
                const lift = math.scale(space.up, actor.poleLift() * options.scale);
                mesh.pose = .{ .origin = lift, .scale = options.scale };
                const pole: Pole = .of(options);
                if (options.pole_model) |model| {
                    // Its truck and cleat are on the halyard's side.
                    mesh.pose = .{ .origin = lift, .x = math.cross(flag.halyard_side, flag.pole), .y = flag.halyard_side, .z = flag.pole, .scale = options.scale * metre };
                    // A model's finial stands with its foot on the place
                    // that the model marks, and its bolt, which joins it
                    // to the truck, is there only with the finial.
                    const base = model.object("finial_base");
                    const finial = options.finial and base != null;
                    const bolt = model.object("finial_bolt");
                    for (model.triangles, 0..) |triangle, nth| {
                        if (!finial) if (bolt) |part| if (nth >= part.first and nth < part.first + part.count) continue;
                        if (@max(triangle.positions[0][2], triangle.positions[1][2], triangle.positions[2][2]) * metre < hidden) continue;
                        mesh.smoothTriangle(triangle.positions, triangle.normals, @splat(Vertex.glossy(triangle.gloss)), if (triangle.color) |paint| encoded(paint) else pole_color);
                    }
                    // The spans of halyard that carry no flag, as the
                    // model has them. The rope's width is in the cursor's
                    // measure, not the model's.
                    // Straight from point to point: a spline through spans
                    // as unequal as a pole's height and a cleat's width
                    // swings far wide of the short ones.
                    const width = pole.halyard / metre;
                    for (pole.path(), 0..) |from, span| {
                        if (span == pole.carrying or (span == pole.returning and actor.fall != null)) continue;
                        mesh.tube(from, pole.path()[(span + 1) % pole.route_len], width, width, 8, halyard_color);
                    }
                    mesh.pose = .{ .origin = lift, .scale = options.scale };
                    if (actor.fall) |*fall| mesh.rope(&fall.positions, pole.halyard, 4, halyard_color);
                    if (finial) if (base) |marked| {
                        const foot = marked.bounds.middle();
                        if (std.math.isFinite(foot[0] + foot[1] + foot[2])) {
                            const side = math.cross(flag.halyard_side, flag.pole);
                            const place = math.scale(math.scale(side, foot[0]) + math.scale(flag.halyard_side, foot[1]) + math.scale(flag.pole, foot[2]), metre);
                            mesh.gloss = finial_gloss;
                            mesh.ellipsoid(place + math.scale(flag.pole, pole.finial), @splat(pole.finial), finial_color);
                            mesh.gloss = 0;
                        }
                    };
                } else {
                    const shoulder = math.scale(flag.pole, pole.shoulder);
                    mesh.gloss = pole_gloss;
                    if (pole.shoulder > 0) mesh.tube(.{ 0, 0, 0 }, shoulder, pole.radius, pole.radius, 32, pole_color);
                    if (pole.length > pole.shoulder) mesh.tube(shoulder, math.scale(flag.pole, pole.length), pole.radius, pole.top_radius, 32, pole_color);
                    mesh.gloss = finial_gloss;
                    if (options.finial) mesh.ellipsoid(math.scale(flag.pole, pole.length + 0.7 * pole.finial), @splat(pole.finial), finial_color);
                    mesh.gloss = 0;
                }
                // The fall that carries the flags is one line, from its
                // origin to the cleat. Its particles are near enough to
                // each other to be joined by straight pieces.
                if (actor.halyard) |*halyard| mesh.rope(&halyard.positions, pole.halyard, 1, halyard_color);
                for (&actor.hoisted) |*slot| {
                    const hoisted = if (slot.*) |*hoisted| hoisted else continue;
                    addCloth(mesh, &hoisted.cloth, (given.named(hoisted.name) orelse continue).uv);
                }
                if (options.show_air) addAir(mesh, &actor.air);
                mesh.pose = .{ .scale = options.scale };
            }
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

/// The air about the flag: each mote that it carries, drawn as a streak
/// along the air's velocity there, as long as the air goes in
/// `streak_seconds`. Still air is blue and air at `fast_air` or more is
/// red.
fn addAir(mesh: *Mesh, air: *const cloth_zig.Atmosphere) void {
    const streak_seconds = 0.04;
    const fast_air = 10 * wind_speed;
    const still: [3]f64 = .{ 70, 150, 255 };
    const fast: [3]f64 = .{ 255, 70, 50 };
    for (air.motes) |mote| {
        const velocity = air.airAt(mote);
        const speed = math.length(velocity);
        const warmth = @min(speed / fast_air, 1);
        var color: Color = .{ 0, 0, 0, 255 };
        for (0..3) |channel| color[channel] = @intFromFloat(still[channel] + (fast[channel] - still[channel]) * warmth);
        // A mote in still air is a dot.
        const along: Vec3 = if (speed * streak_seconds > 0.4) math.scale(velocity, streak_seconds) else .{ 0.4, 0, 0 };
        mesh.tube(mote, mote + along, 0.28, 0.08, 3, color);
    }
}

/// The flag's cloth: one sheet, seen from both sides. Its texture has the
/// hoist on the left and the top of the flag at the top.
fn addCloth(mesh: *Mesh, cloth: *const cloth_zig.Cloth, uv: [4]f32) void {
    const columns = cloth.columns;
    const rows = cloth.rows;
    const white: Color = .{ 255, 255, 255, 255 };
    const corner = struct {
        fn at(c: *const cloth_zig.Cloth, column: usize, row: usize, within: [4]f32) struct { Vec3, Vec3, [2]f32 } {
            const along = @as(f32, @floatFromInt(column)) / @as(f32, @floatFromInt(c.columns - 1));
            const down = @as(f32, @floatFromInt(row)) / @as(f32, @floatFromInt(c.rows - 1));
            return .{
                c.positions[row * c.columns + column],
                c.normalAt(column, row),
                .{ within[0] + (within[2] - within[0]) * along, within[1] + (within[3] - within[1]) * down },
            };
        }
    }.at;
    for (0..rows - 1) |row| {
        for (0..columns - 1) |column| {
            const a = corner(cloth, column, row, uv);
            const b = corner(cloth, column + 1, row, uv);
            const c = corner(cloth, column + 1, row + 1, uv);
            const d = corner(cloth, column, row + 1, uv);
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
/// side of the hull is seen from outside. The hull's triangles go into the
/// mesh first; returned is how many vertices they are.
fn addPaperBoat(mesh: *Mesh) usize {
    const paper: Color = .{ 252, 252, 247, 255 };
    const fold: Color = .{ 226, 231, 240, 255 };

    const first = mesh.vertices.items.len;
    const bow: Vec3 = .{ 18, 0, 11 };
    const stern: Vec3 = .{ -18, 0, 11 };
    const keel_fore: Vec3 = .{ 9, 0, 0 };
    const keel_aft: Vec3 = .{ -9, 0, 0 };
    for ([_]f64{ 1, -1 }) |side| {
        const beam: Vec3 = .{ 0, 4.5 * side, 7.5 };
        mesh.triangle(bow, beam, keel_fore, paper);
        mesh.triangle(beam, keel_aft, keel_fore, paper);
        mesh.triangle(beam, stern, keel_aft, paper);
    }
    const hull_count = mesh.vertices.items.len - first;
    // The peak: a tent over the middle of the keel, inside the hull.
    for ([_]f64{ 1, -1 }) |side| {
        const apex: Vec3 = .{ 0, 0, 20 };
        const skirt: Vec3 = .{ 0, 1.7 * side, 3 };
        mesh.triangle(apex, .{ 9, 0, 3 }, skirt, fold);
        mesh.triangle(apex, skirt, .{ -9, 0, 3 }, fold);
    }
    return hull_count;
}

/// The map's surface about a hull that is sunk in it, appended to the mesh
/// as its occluder (`Mesh.surface_from`): the plane through the origin
/// with normal `up`, out to `reach` from the middle of the hull's
/// waterplane, less that waterplane (the hull's section by the plane).
/// Seen through it are the hull's inside and whatever stands in it; hidden
/// by it is the hull's outside below the waterline.
///
/// `hull` is the hull's triangles in cursor space. The waterplane has to
/// be star-shaped about its middle, which the section of a convex hull is.
fn addMapSurface(mesh: *Mesh, hull: []const Vertex, up: Vec3, reach: f64) void {
    mesh.surface_from = mesh.vertices.items.len;

    // The waterline: the segment in which each triangle of the hull
    // crosses the plane. An edge that two triangles share is crossed at
    // one and the same point, because the crossing is worked out from the
    // lower end whichever triangle it is met in.
    var waterline: [32][2]Vec3 = undefined;
    var count: usize = 0;
    var middle: Vec3 = .{ 0, 0, 0 };
    var corner: usize = 0;
    while (corner + 3 <= hull.len and count < waterline.len) : (corner += 3) {
        var crossings: [2]Vec3 = undefined;
        var found: usize = 0;
        for (0..3) |k| {
            var low = hull[corner + k].at();
            var high = hull[corner + (k + 1) % 3].at();
            if (math.dot(low, up) > math.dot(high, up)) std.mem.swap(Vec3, &low, &high);
            const below = -math.dot(low, up);
            const above = math.dot(high, up);
            if (below <= 0 or above < 0 or found == 2) continue;
            crossings[found] = low + math.scale(high - low, below / (below + above));
            found += 1;
        }
        if (found < 2) continue;
        waterline[count] = crossings;
        count += 1;
        middle += crossings[0] + crossings[1];
    }
    if (count == 0) return;
    middle = math.scale(middle, 0.5 / @as(f64, @floatFromInt(count)));

    // From each piece of the waterline outward, a quadrilateral to the
    // circle of radius `reach`. The pieces are short, so that the chords
    // of that circle stay near it.
    const pieces = 8;
    const plain: [3][2]f32 = @splat(Vertex.untextured);
    const color: Color = .{ 0, 0, 0, 255 };
    for (waterline[0..count]) |segment| {
        for (0..pieces) |piece| {
            var near: [2]Vec3 = undefined;
            var far: [2]Vec3 = undefined;
            for (&near, &far, 0..) |*on_line, *on_circle, end| {
                const share = @as(f64, @floatFromInt(piece + end)) / pieces;
                on_line.* = segment[0] + math.scale(segment[1] - segment[0], share);
                on_circle.* = middle + math.scale(alongSurface(up, on_line.* - middle), reach);
            }
            mesh.smoothTriangle(.{ near[0], near[1], far[1] }, @splat(up), plain, color);
            mesh.smoothTriangle(.{ near[0], far[1], far[0] }, @splat(up), plain, color);
        }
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
fn heights(vertices: []const Vertex, up: Vec3) [2]f64 {
    var range = [2]f64{ std.math.inf(f64), -std.math.inf(f64) };
    for (vertices) |vertex| {
        const height = math.dot(vertex.at(), up);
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
    const look: Look = .{ .flag = (Flags{}).with(.country, .{ .aspect = 1.5 }) };
    const options: Options = .{ .scale = 2 };
    for (0..120) |_| actor.update(look, overhead, overhead_place, 1.0 / 60.0, options);
    actor.build(&mesh, look, overhead, options);

    // Nothing is under the map, and the finial is the highest thing.
    const range = heights(mesh.vertices.items, overhead.up);
    const pole: Pole = .of(options);
    try testing.expect(range[0] > -2 * pole.radius * 2);
    try testing.expectApproxEqAbs(2 * (pole.length + 0.7 * pole.finial + pole.finial), range[1], 0.1);
    // The cloth is there, textured, and flies to the right of the pole.
    var textured: usize = 0;
    var furthest_right: f32 = 0;
    for (mesh.vertices.items) |vertex| {
        if (vertex.uv[0] < 0) continue;
        textured += 1;
        furthest_right = @max(furthest_right, vertex.position[0]);
    }
    const cloth = &actor.hoisted[0].?.cloth;
    try testing.expectEqual((cloth.columns - 1) * (cloth.rows - 1) * 6, textured);
    try testing.expect(furthest_right > 2 * 0.6 * 1.5 * country_hoist);
}

test "the boat's bow comes round to the pointer's course" {
    var actor: Actor = .{};
    var place = overhead_place;
    // The pointer travels toward the top of the screen, 240 pixels a second.
    for (0..90) |_| {
        place = math.normalize(place + Vec3{ 0, 4.0 / overhead.pixels_per_radius, 0 });
        actor.update(.{ .boat = null }, overhead, place, 1.0 / 60.0, .{});
    }
    try testing.expect(actor.heading.?[1] > 0.99);
    try testing.expectApproxEqAbs(@as(f64, 0), math.dot(actor.heading.?, place), 1e-9);
    // It comes about within a fifth of a second of the pointer doubling back.
    for (0..12) |_| {
        place = math.normalize(place - Vec3{ 0, 4.0 / overhead.pixels_per_radius, 0 });
        actor.update(.{ .boat = null }, overhead, place, 1.0 / 60.0, .{});
    }
    try testing.expect(actor.heading.?[1] < -0.9);
    // At a "Turn speed" of 0 it does not turn at all.
    for (0..30) |_| {
        place = math.normalize(place + Vec3{ 4.0 / overhead.pixels_per_radius, 0, 0 });
        actor.update(.{ .boat = null }, overhead, place, 1.0 / 60.0, .{ .turn = 0 });
    }
    try testing.expect(actor.heading.?[1] < -0.9);
    for (0..90) |_| {
        place = math.normalize(place + Vec3{ 0, 4.0 / overhead.pixels_per_radius, 0 });
        actor.update(.{ .boat = null }, overhead, place, 1.0 / 60.0, .{});
    }
    // Standing still, it keeps its heading.
    for (0..60) |_| actor.update(.{ .boat = null }, overhead, place, 1.0 / 60.0, .{});
    try testing.expect(actor.heading.?[1] > 0.99);

    // Its bow is the vertex furthest along the heading.
    var mesh = try Mesh.init(testing.allocator);
    defer mesh.deinit(testing.allocator);
    actor.build(&mesh, .{ .boat = null }, overhead, .{});
    var bow: Vec3 = .{ 0, 0, 0 };
    for (mesh.vertices.items[0..mesh.modelCount()]) |vertex| {
        if (vertex.position[1] > bow[1]) bow = vertex.at();
    }
    try testing.expect(bow[1] > 16 and @abs(bow[0]) < 2);
}

test "the boat floats with its keel under the water and its gunwale above, all through its heave" {
    var actor: Actor = .{};
    var mesh = try Mesh.init(testing.allocator);
    defer mesh.deinit(testing.allocator);
    var deepest: f64 = 0;
    var shallowest: f64 = -std.math.inf(f64);
    // Ten seconds at rest: two periods of the heave and more.
    for (0..600) |_| {
        actor.update(.{ .boat = null }, overhead, overhead_place, 1.0 / 60.0, .{});
        actor.build(&mesh, .{ .boat = null }, overhead, .{});
        const range = heights(mesh.vertices.items[0..mesh.modelCount()], overhead.up);
        // The keel is under by a pixel or more; the ends of the hull and
        // the peak stand clear.
        try testing.expect(range[0] < -1);
        try testing.expect(range[1] > 12);
        deepest = @min(deepest, range[0]);
        shallowest = @max(shallowest, range[0]);
    }
    // It heaves: the keel's depth changes by most of twice `heave`.
    try testing.expect(shallowest - deepest > 1.5 * heave);
    // The gunwale amidships, 7.5 above the keel, is never awash.
    try testing.expect(deepest > -6);
}

test "the water about the boat is the map's plane with the hull's waterplane cut out" {
    var actor: Actor = .{};
    var mesh = try Mesh.init(testing.allocator);
    defer mesh.deinit(testing.allocator);
    // Seen from overhead the map's plane is the screen's, so whether the
    // surface covers a point of the plane is a test in x and y.
    const covers = struct {
        fn covers(surface: []const Vertex, x: f64, y: f64) bool {
            var corner: usize = 0;
            while (corner + 3 <= surface.len) : (corner += 3) {
                var inside = true;
                var turn: f64 = 0;
                for (0..3) |k| {
                    const a = surface[corner + k].at();
                    const b = surface[corner + (k + 1) % 3].at();
                    const side = (b[0] - a[0]) * (y - a[1]) - (b[1] - a[1]) * (x - a[0]);
                    if (side * turn < 0) inside = false;
                    if (side != 0) turn = side;
                }
                if (inside) return true;
            }
            return false;
        }
    }.covers;
    for (0..300) |_| {
        actor.update(.{ .boat = null }, overhead, overhead_place, 1.0 / 60.0, .{});
        actor.build(&mesh, .{ .boat = null }, overhead, .{});
        const surface = mesh.vertices.items[mesh.modelCount()..];
        try testing.expect(surface.len > 0 and surface.len % 3 == 0);
        const range = heights(surface, overhead.up);
        try testing.expect(range[0] > -1e-3 and range[1] < 1e-3);
        // At rest the bow is to the right. The middle of the boat and its
        // keel line near the middle are inside the hull; abeam of the
        // hull, and ahead and astern of it, is water.
        try testing.expect(!covers(surface, 0, 0));
        try testing.expect(!covers(surface, 6, 0) and !covers(surface, -6, 0));
        for ([_][2]f64{ .{ 0, 6 }, .{ 0, -6 }, .{ 20, 0 }, .{ -20, 0 }, .{ 12, 5 }, .{ -20, -20 } }) |water| {
            try testing.expect(covers(surface, water[0], water[1]));
        }
    }
    // A model that stands on the map has no such surface.
    actor.build(&mesh, .crab, overhead, .{});
    try testing.expectEqual(mesh.vertices.items.len, mesh.modelCount());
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
    const range = heights(mesh.vertices.items, overhead.up);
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

test "the boat comes round however slowly the pointer travels, once it has gone the tow's length" {
    var actor: Actor = .{};
    var place = overhead_place;
    actor.update(.{ .boat = null }, overhead, place, 1.0 / 60.0, .{});
    const before = actor.heading.?;
    // Three pixels a second toward the top of the screen: after a second
    // the pointer has not gone the six pixels, and nothing has turned.
    for (0..60) |_| {
        place = math.normalize(place + Vec3{ 0, 0.05 / overhead.pixels_per_radius, 0 });
        actor.update(.{ .boat = null }, overhead, place, 1.0 / 60.0, .{});
    }
    try testing.expectApproxEqAbs(@as(f64, 1), math.dot(before, actor.heading.?), 1e-9);
    // After three more it has, and the bow is on the course.
    for (0..180) |_| {
        place = math.normalize(place + Vec3{ 0, 0.05 / overhead.pixels_per_radius, 0 });
        actor.update(.{ .boat = null }, overhead, place, 1.0 / 60.0, .{});
    }
    try testing.expect(actor.heading.?[1] > 0.99);
    // With no travel asked for, a second is enough.
    var eager: Actor = .{};
    place = overhead_place;
    for (0..60) |_| {
        place = math.normalize(place + Vec3{ 0, 0.05 / overhead.pixels_per_radius, 0 });
        eager.update(.{ .boat = null }, overhead, place, 1.0 / 60.0, .{ .tow = 0 });
    }
    try testing.expect(eager.heading.?[1] > 0.99);
}

test "a jump of the pointer is not travel" {
    var actor: Actor = .{};
    actor.update(.{ .boat = null }, overhead, overhead_place, 1.0 / 60.0, .{});
    const before = actor.heading.?;
    actor.update(.{ .boat = null }, overhead, math.normalize(Vec3{ 0, 0.5, 1 }), 1.0 / 60.0, .{});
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

const conforming_pole =
    \\o Pole
    \\v -0.5 -0.5 0
    \\v 0.5 -0.5 0
    \\v 0.5 0.5 0
    \\v -0.5 0.5 0
    \\v -0.5 -0.5 10
    \\v 0.5 -0.5 10
    \\v 0.5 0.5 10
    \\v -0.5 0.5 10
    \\f 1 2 6 5
    \\f 2 3 7 6
    \\f 3 4 8 7
    \\f 4 1 5 8
    \\o Halyard
    \\v 0 0.8 9.8
    \\v 0 0.6 2
    \\v 0 0.55 2.2
    \\v 0 0.52 9.8
    \\l 9 10
    \\l 10 11
    \\l 11 12
;

test "a flagpole's model that meets the requirements has no fault, and the fall under its halyard's first vertex carries the flags" {
    var model = try obj_model.parse(testing.allocator, conforming_pole);
    defer model.deinit(testing.allocator);
    try testing.expectEqual(@as(?[]const u8, null), poleModelFault(&model));
    const halyard = model.object("halyard").?;
    const falls = try Falls.of(halyard.path, halyard.origin);
    try testing.expectEqual(@as(usize, 0), falls.carrying);
    try testing.expectEqual(@as(usize, 2), falls.returning);
    try testing.expectEqual(@as(usize, 0), falls.origin);
    try testing.expectEqual(@as(usize, 1), falls.cleat(4));
    // The halyard runs from that vertex to the fall's other end.
    const run = flagPose(overhead, .{ .pole_model = &model, .fabric = .{ .halyard_slack = 0 } }, null).run;
    try testing.expectApproxEqAbs(9.8 * metre, run.ends[0][2], 0.5);
    try testing.expectApproxEqAbs(2 * metre, run.ends[1][2], 0.5);
    try testing.expectApproxEqAbs(math.length(run.ends[1] - run.ends[0]), run.length, 1e-9);
    // The route is clear of the shaft by half the rope's width.
    const pole: Pole = .of(.{ .pole_model = &model });
    try testing.expectEqual(@as(usize, 4), pole.path().len);
    for (pole.path()) |point| try testing.expect(@sqrt(point[0] * point[0] + point[1] * point[1]) >= pole.radius / metre);
}

test "a flagpole's model that lies along Y, or has no halyard, has a fault" {
    const lying =
        \\o Pole
        \\v -0.5 0 -0.5
        \\v 0.5 0 -0.5
        \\v 0.5 0 0.5
        \\v -0.5 10 -0.5
        \\v 0.5 10 0.5
        \\f 1 2 3
        \\f 1 4 5
    ;
    var model = try obj_model.parse(testing.allocator, lying);
    defer model.deinit(testing.allocator);
    try testing.expect(poleModelFault(&model) != null);

    const end = std.mem.indexOf(u8, conforming_pole, "o Halyard").?;
    var bare = try obj_model.parse(testing.allocator, conforming_pole[0..end]);
    defer bare.deinit(testing.allocator);
    try testing.expectEqualStrings("it has no object named Halyard", poleModelFault(&bare).?);
}

test "the halyard's first vertex says which fall carries the flags, whatever order its edges are in" {
    // The same route with its first vertex at the top of the inner fall,
    // and its edges listed from the other end.
    const inner =
        \\o Pole
        \\v 0 0 0
        \\v 1 0 0
        \\v 0 0 10
        \\f 1 2 3
        \\o Halyard
        \\v 0 0.52 9.8
        \\v 0 0.55 2.2
        \\v 0 0.6 2
        \\v 0 0.8 9.8
        \\l 6 7
        \\l 5 6
        \\l 4 5
    ;
    var model = try obj_model.parse(testing.allocator, inner);
    defer model.deinit(testing.allocator);
    const halyard = model.object("halyard").?;
    const points = loopOf(halyard.path);
    const falls = try Falls.of(halyard.path, halyard.origin);
    try testing.expectEqual(Vec3{ 0, 0.52, 9.8 }, points[falls.origin]);
    try testing.expectEqual(Vec3{ 0, 0.55, 2.2 }, points[falls.cleat(points.len)]);
    try testing.expectEqual(Vec3{ 0, 0.6, 2 }, @min(points[falls.returning], points[(falls.returning + 1) % points.len]));

    // A first vertex at the foot of a fall, or on neither, is a fault.
    try testing.expectError(error.Origin, Falls.of(halyard.path, Vec3{ 0, 0.55, 2.2 }));
    try testing.expectError(error.Origin, Falls.of(halyard.path, Vec3{ 1, 1, 1 }));
    try testing.expectError(error.Origin, Falls.of(halyard.path, null));
}

/// A picture of the flag of a name, for a test.
fn pictureOf(name: []const u8, aspect: f64) Picture {
    var picture: Picture = .{ .aspect = aspect };
    @memcpy(picture.name[0..name.len], name);
    return picture;
}

/// The top and the bottom of a flag's hoist, as distances along the
/// halyard; null if the flag is not on the halyard.
fn hoistOf(actor: *Actor, name: []const u8) ?cloth_zig.Hoist {
    return (actor.flagNamed(pictureOf(name, 1).name) orelse return null).haul.now();
}

fn flies(actor: *Actor, name: []const u8) bool {
    return hoistOf(actor, name) != null;
}

test "a region's flag is hoisted from the cleat and hauled down to it, in the user's time" {
    var actor: Actor = .{};
    const options: Options = .{ .hoist_time = 0.5, .simulation_speed = 0.25 };
    const country = (Flags{}).with(.country, pictureOf("land", 1.5));
    const both = country.with(.region, pictureOf("shire", 1.5));
    const rope = flagPose(overhead, options, null).run.length;
    const frame = 1.0 / 60.0;
    for (0..30) |_| actor.update(.{ .flag = country }, overhead, overhead_place, frame, options);
    // The country's flag is in its place from the start.
    const top = hoistOf(&actor, "land").?;
    try testing.expectApproxEqAbs(hook_drop, top.top, 1e-9);
    try testing.expectApproxEqAbs(country_hoist, top.height(), 1e-9);
    try testing.expect(!flies(&actor, "shire"));

    // The region's comes to the halyard by the cleat, small.
    actor.update(.{ .flag = both }, overhead, overhead_place, frame, options);
    const bent = hoistOf(&actor, "shire").?;
    try testing.expect(bent.bottom > rope - 0.5 and bent.height() < 0.1 * region_hoist);
    // After the hoist time it flies under the country's, which has not moved.
    for (0..30) |_| actor.update(.{ .flag = both }, overhead, overhead_place, frame, options);
    const under = hoistOf(&actor, "shire").?;
    try testing.expectApproxEqAbs(hook_drop + country_hoist + flag_gap, under.top, 1e-9);
    try testing.expectApproxEqAbs(region_hoist, under.height(), 1e-9);
    try testing.expectEqual(top, hoistOf(&actor, "land").?);
    // Its cloth is where the halyard is there.
    const cloth = &actor.flagNamed(pictureOf("shire", 1).name).?.cloth;
    try testing.expect(math.length(cloth.positions[0] - actor.halyard.?.at(rope, under.top)) < 1e-9);

    // Left, it is hauled down, and is gone after the same time; called
    // back on the way, it goes back up from where it is.
    const down = both.without(.region);
    for (0..10) |_| actor.update(.{ .flag = down }, overhead, overhead_place, frame, options);
    const lowered = hoistOf(&actor, "shire").?;
    try testing.expect(lowered.top > under.top and lowered.bottom < rope);
    actor.update(.{ .flag = both }, overhead, overhead_place, frame, options);
    try testing.expect(hoistOf(&actor, "shire").?.top < lowered.top);
    for (0..31) |_| actor.update(.{ .flag = down }, overhead, overhead_place, frame, options);
    try testing.expect(!flies(&actor, "shire"));
    try testing.expect(flies(&actor, "land"));
}

test "a flag that gives way to another is hauled down as the other is hoisted, and a full halyard loses the first to have come" {
    var actor: Actor = .{};
    const options: Options = .{ .hoist_time = 2 };
    const rope = flagPose(overhead, options, null).run.length;
    const frame = 1.0 / 60.0;
    const first = (Flags{}).with(.country, pictureOf("a", 1.5));
    for (0..10) |_| actor.update(.{ .flag = first }, overhead, overhead_place, frame, options);
    const flown = hoistOf(&actor, "a").?;

    // Another country's flag: the one comes down from its place, small
    // at the cleat, and the other goes up to that place, each its own
    // cloth.
    const second = first.without(.country).with(.country, pictureOf("b", 1.0));
    for (0..30) |_| actor.update(.{ .flag = second }, overhead, overhead_place, frame, options);
    const leaving = hoistOf(&actor, "a").?;
    const coming = hoistOf(&actor, "b").?;
    try testing.expect(leaving.top > flown.top and leaving.height() < flown.height());
    try testing.expect(coming.top > flown.top and coming.bottom < rope and coming.height() < flown.height());
    for (0..91) |_| actor.update(.{ .flag = second }, overhead, overhead_place, frame, options);
    try testing.expect(!flies(&actor, "a"));
    try testing.expectApproxEqAbs(hook_drop, hoistOf(&actor, "b").?.top, 1e-9);

    // Countries faster than flags come down: each for half as long as
    // the one before, so that every flag is still on its way down when
    // the halyard is full. One more takes the place of "b", the first to
    // have come of those being hauled down, and never that of the flag
    // that is to fly.
    const slow: Options = .{ .hoist_time = 10 };
    var names: [most_flags]Name = undefined;
    var hold: usize = 300;
    var letter: u8 = 'c';
    while (actor.onHalyard(&names).len < most_flags) : (letter += 1) {
        const flags = (Flags{}).with(.country, pictureOf(&.{letter}, 1.5));
        for (0..hold) |_| actor.update(.{ .flag = flags }, overhead, overhead_place, frame, slow);
        hold /= 2;
        try testing.expect(hold > 0);
    }
    try testing.expect(flies(&actor, "b"));
    const last = (Flags{}).with(.country, pictureOf("last", 1.5));
    actor.update(.{ .flag = last }, overhead, overhead_place, frame, slow);
    try testing.expectEqual(most_flags, actor.onHalyard(&names).len);
    try testing.expectEqual(pictureOf("last", 1).name, names[0]);
    try testing.expect(!flies(&actor, "b") and flies(&actor, "c"));
}

test "where there is no flag the pole stands bare, and a flag that was flying is hauled down" {
    var actor: Actor = .{};
    const options: Options = .{ .hoist_time = 0.5 };
    const frame = 1.0 / 60.0;
    var mesh = try Mesh.init(testing.allocator);
    defer mesh.deinit(testing.allocator);
    for (0..5) |_| actor.update(.{ .flag = .{} }, overhead, overhead_place, frame, options);
    actor.build(&mesh, .{ .flag = .{} }, overhead, options);
    const bare = mesh.vertices.items.len;
    try testing.expect(bare > 0);
    for (mesh.vertices.items) |vertex| try testing.expect(std.math.isFinite(vertex.position[0] + vertex.position[1] + vertex.position[2]));

    // A flag comes to the bare pole by the cleat, small, and is hoisted.
    const flown = (Flags{}).with(.country, pictureOf("land", 1.5));
    actor.update(.{ .flag = flown }, overhead, overhead_place, frame, options);
    const bent = hoistOf(&actor, "land").?;
    try testing.expect(bent.height() < 0.1 * country_hoist and bent.top > hook_drop + country_hoist);
    for (0..40) |_| actor.update(.{ .flag = flown }, overhead, overhead_place, frame, options);
    actor.build(&mesh, .{ .flag = flown }, overhead, options);
    try testing.expect(mesh.vertices.items.len > bare);
    const none = flown.without(.country);
    actor.update(.{ .flag = none }, overhead, overhead_place, frame, options);
    try testing.expect(flies(&actor, "land"));
    for (0..31) |_| actor.update(.{ .flag = none }, overhead, overhead_place, frame, options);
    try testing.expect(!flies(&actor, "land"));
    actor.build(&mesh, .{ .flag = none }, overhead, options);
    try testing.expectEqual(bare, mesh.vertices.items.len);
}

test "the boat grows under the pole as the pole goes afloat, and is gone ashore" {
    var actor: Actor = .{};
    const options: Options = .{ .hoist_time = 0.5 };
    const flags = (Flags{}).with(.country, pictureOf("land", 1.5));
    const frame = 1.0 / 60.0;
    var mesh = try Mesh.init(testing.allocator);
    defer mesh.deinit(testing.allocator);
    for (0..5) |_| actor.update(.{ .flag = flags }, overhead, overhead_place, frame, options);
    actor.build(&mesh, .{ .flag = flags }, overhead, options);
    const ashore = mesh.vertices.items.len;

    // Half of the way afloat, the hull is there at half of its size.
    for (0..15) |_| actor.update(.{ .boat = flags }, overhead, overhead_place, frame, options);
    try testing.expectApproxEqAbs(0.5, actor.howAfloat(), 1e-9);
    actor.build(&mesh, .{ .boat = flags }, overhead, options);
    try testing.expect(mesh.vertices.items.len > ashore);
    // Back on land it shrinks from the size that it has, and is gone.
    for (0..5) |_| actor.update(.{ .flag = flags }, overhead, overhead_place, frame, options);
    try testing.expect(actor.howAfloat() > 0 and actor.howAfloat() < 0.5);
    actor.build(&mesh, .{ .flag = flags }, overhead, options);
    try testing.expect(mesh.vertices.items.len > ashore);
    for (0..15) |_| actor.update(.{ .flag = flags }, overhead, overhead_place, frame, options);
    actor.build(&mesh, .{ .flag = flags }, overhead, options);
    try testing.expectEqual(ashore, mesh.vertices.items.len);
}

test "afloat the ensign goes to the top and the country's flag slides under it, and back ashore" {
    var actor: Actor = .{};
    const options: Options = .{ .hoist_time = 0.5 };
    const country = (Flags{}).with(.country, pictureOf("land", 1.5));
    const afloat = country.with(.ensign, pictureOf("home", 1.6));
    const ashore = afloat.without(.ensign);
    const frame = 1.0 / 60.0;
    for (0..30) |_| actor.update(.{ .flag = country }, overhead, overhead_place, frame, options);
    const cloth = &actor.flagNamed(pictureOf("land", 1).name).?.cloth;
    const kept = cloth.positions[cloth.count() - 1];

    actor.update(.{ .boat = afloat }, overhead, overhead_place, frame, options);
    // The same cloth goes on as it is, a frame older.
    try testing.expect(math.length(cloth.positions[cloth.count() - 1] - kept) < 3);
    for (0..31) |_| actor.update(.{ .boat = afloat }, overhead, overhead_place, frame, options);
    const ensign = hoistOf(&actor, "home").?;
    const courtesy = hoistOf(&actor, "land").?;
    try testing.expectApproxEqAbs(hook_drop, ensign.top, 1e-9);
    try testing.expectApproxEqAbs(country_hoist, ensign.height(), 1e-9);
    try testing.expectApproxEqAbs(ensign.bottom + flag_gap, courtesy.top, 1e-9);
    try testing.expectApproxEqAbs(region_hoist, courtesy.height(), 1e-9);

    // Ashore, and into a region at once: three flags are on the halyard
    // while the ensign comes down.
    const landed = ashore.with(.region, pictureOf("shire", 1.5));
    for (0..10) |_| actor.update(.{ .flag = landed }, overhead, overhead_place, frame, options);
    try testing.expect(flies(&actor, "home") and flies(&actor, "land") and flies(&actor, "shire"));
    var mesh = try Mesh.init(testing.allocator);
    defer mesh.deinit(testing.allocator);
    actor.build(&mesh, .{ .flag = landed }, overhead, options);
    for (mesh.vertices.items) |vertex| try testing.expect(std.math.isFinite(vertex.position[0] + vertex.position[1] + vertex.position[2]));
    for (0..31) |_| actor.update(.{ .flag = landed }, overhead, overhead_place, frame, options);
    try testing.expect(!flies(&actor, "home"));
    try testing.expectApproxEqAbs(hook_drop, hoistOf(&actor, "land").?.top, 1e-9);
    try testing.expectApproxEqAbs(country_hoist, hoistOf(&actor, "land").?.height(), 1e-9);
    try testing.expectApproxEqAbs(hook_drop + country_hoist + flag_gap, hoistOf(&actor, "shire").?.top, 1e-9);
}

test "a halyard too short for its flags holds them at its end, and nothing comes to no number" {
    var actor: Actor = .{};
    // The shortest pole with the highest cleat, and three flags asked for.
    const options: Options = .{ .pole_height = 12, .cleat_height = highest_cleat };
    const three = (Flags{}).with(.ensign, pictureOf("home", 0.8)).with(.country, pictureOf("land", 0)).with(.region, pictureOf("shire", 2.6));
    const rope = flagPose(overhead, options, null).run.length;
    for (0..90) |_| actor.update(.{ .boat = three }, overhead, overhead_place, 1.0 / 60.0, options);
    for ([_][]const u8{ "home", "land", "shire" }) |name| {
        const hoist = hoistOf(&actor, name).?;
        try testing.expect(hoist.top >= 0 and hoist.bottom <= rope + 1e-9 and hoist.height() > 0);
        const cloth = &actor.flagNamed(pictureOf(name, 1).name).?.cloth;
        for (cloth.positions[0..cloth.count()]) |position| try testing.expect(std.math.isFinite(position[0] + position[1] + position[2]));
    }
}
