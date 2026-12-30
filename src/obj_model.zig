//! A model read from a Wavefront OBJ file: its triangles, each corner with
//! its position and its normal. Only what a solid of one material needs is
//! read: `v`, `vn`, `f`, `l` and `o` lines. An `o` line names the object
//! that the elements after it belong to. An object's `l` lines, its edges
//! that belong to no face, are kept as one polyline: a path drawn in the
//! modelling program, such as the one a rope takes.
//! Faces of more than three corners are cut
//! into a fan; a face without normals gets its own plane's.
//!
//! A `usemtl` line names the material of the faces after it, and a
//! material's base colour is the `Kd` of its `newmtl` in the MTL file
//! that goes with the OBJ file. Nothing else of a material is read.
//!
//! The file is as Blender writes it with "Up" set to Z and "Forward" to Y,
//! so that the coordinates are the scene's own, in metres.
//!
//! Reference: Wavefront Technologies, "Object Files (.obj)", appendix B1 of
//! the Advanced Visualizer manual.
//! https://paulbourke.net/dataformats/obj/

const std = @import("std");
const math = @import("math.zig");

const Allocator = std.mem.Allocator;
const Vec3 = math.Vec3;

pub const Triangle = struct {
    positions: [3]Vec3,
    normals: [3]Vec3,
    /// Its material's base colour, as the MTL file has it: red, green and
    /// blue from 0 to 1, linear. Null for a face with no material, or with
    /// one that the MTL file does not have.
    color: ?[3]f32 = null,
    /// How glossy its material is, 0 to 1 (`Material.gloss`); 0 for a face
    /// with no material.
    gloss: f32 = 0,
    /// A ball that it is all within: the mean of its corners, and how far
    /// the farthest of them is from that.
    centre: Vec3 = .{ 0, 0, 0 },
    reach: f64 = 0,

    /// The point of it that is nearest to `place`.
    ///
    /// Reference: Christer Ericson, "Real-Time Collision Detection",
    /// Morgan Kaufmann 2005, section 5.1.5.
    pub fn nearest(triangle: Triangle, place: Vec3) Vec3 {
        const a = triangle.positions[0];
        const b = triangle.positions[1];
        const c = triangle.positions[2];
        const ab = b - a;
        const ac = c - a;
        const ap = place - a;
        const d1 = math.dot(ab, ap);
        const d2 = math.dot(ac, ap);
        if (d1 <= 0 and d2 <= 0) return a;
        const bp = place - b;
        const d3 = math.dot(ab, bp);
        const d4 = math.dot(ac, bp);
        if (d3 >= 0 and d4 <= d3) return b;
        const vc = d1 * d4 - d3 * d2;
        if (vc <= 0 and d1 >= 0 and d3 <= 0) return a + math.scale(ab, d1 / (d1 - d3));
        const cp = place - c;
        const d5 = math.dot(ab, cp);
        const d6 = math.dot(ac, cp);
        if (d6 >= 0 and d5 <= d6) return c;
        const vb = d5 * d2 - d1 * d6;
        if (vb <= 0 and d2 >= 0 and d6 <= 0) return a + math.scale(ac, d2 / (d2 - d6));
        const va = d3 * d6 - d5 * d4;
        if (va <= 0 and d4 - d3 >= 0 and d5 - d6 >= 0) return b + math.scale(c - b, (d4 - d3) / ((d4 - d3) + (d5 - d6)));
        const sum = va + vb + vc;
        if (!(sum != 0)) return a;
        return a + math.scale(ab, vb / sum) + math.scale(ac, vc / sum);
    }
};

/// A material of an MTL file: its name, its base colour, and its
/// highlight.
pub const Material = struct {
    name: []const u8,
    color: [3]f32,
    /// Its `Ns`, the specular exponent, and the greatest channel of its
    /// `Ks`, the specular colour; 0 for either that the file does not
    /// give.
    exponent: f32 = 0,
    specular: f32 = 0,

    /// How glossy it is, from 0, matte, to 1. Blender writes a material
    /// of roughness r with an `Ns` of 1000 (1 - r)^2, so this is 1 - r;
    /// a material with no specular colour has no highlight.
    pub fn gloss(material: Material) f32 {
        if (!(material.specular > 0)) return 0;
        return @sqrt(std.math.clamp(material.exponent / 1000, 0, 1));
    }
};

/// The numbers of a line's fields, as many as `values` has; false if
/// there are fewer or one is not a finite number.
fn parseNumbers(fields: anytype, values: []f32) bool {
    for (values) |*value| {
        const field = fields.next() orelse return false;
        value.* = std.fmt.parseFloat(f32, field) catch return false;
        if (!std.math.isFinite(value.*)) return false;
    }
    return true;
}

/// The materials of an MTL file. The names are slices of `text`.
pub fn parseMaterials(gpa: Allocator, text: []const u8) Allocator.Error![]Material {
    var materials: std.ArrayList(Material) = .empty;
    errdefer materials.deinit(gpa);
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeAny(u8, line, " \t");
        const kind = fields.next() orelse continue;
        if (std.mem.eql(u8, kind, "newmtl")) {
            // Grey until its `Kd` is read, as the format has it.
            try materials.append(gpa, .{ .name = std.mem.trim(u8, fields.rest(), " \t"), .color = @splat(0.8) });
        } else if (std.mem.eql(u8, kind, "Kd") and materials.items.len > 0) {
            var color: [3]f32 = undefined;
            for (&color) |*channel| {
                const field = fields.next() orelse break;
                const value = std.fmt.parseFloat(f32, field) catch break;
                if (!std.math.isFinite(value)) break;
                channel.* = std.math.clamp(value, 0, 1);
            } else materials.items[materials.items.len - 1].color = color;
        } else if (std.mem.eql(u8, kind, "Ns") and materials.items.len > 0) {
            var exponent: [1]f32 = undefined;
            if (parseNumbers(&fields, &exponent)) materials.items[materials.items.len - 1].exponent = exponent[0];
        } else if (std.mem.eql(u8, kind, "Ks") and materials.items.len > 0) {
            var specular: [3]f32 = undefined;
            if (parseNumbers(&fields, &specular)) materials.items[materials.items.len - 1].specular = @max(specular[0], specular[1], specular[2]);
        }
    }
    return materials.toOwnedSlice(gpa);
}

/// The least and the greatest of each coordinate.
pub const Bounds = struct {
    least: Vec3 = @splat(std.math.inf(f64)),
    greatest: Vec3 = @splat(-std.math.inf(f64)),

    fn include(bounds: *Bounds, position: Vec3) void {
        bounds.least = @min(bounds.least, position);
        bounds.greatest = @max(bounds.greatest, position);
    }

    pub fn middle(bounds: Bounds) Vec3 {
        return math.scale(bounds.least + bounds.greatest, 0.5);
    }
};

pub const Object = struct {
    name: []const u8,
    bounds: Bounds,
    /// Its loose edges as one polyline from end to end; empty if it has
    /// none, or if they are not one chain. A closed chain ends on the
    /// point it starts from.
    path: []Vec3 = &.{},
    /// Its first vertex, as the file has them in order; null if it has
    /// none.
    origin: ?Vec3 = null,
    /// Its triangles: which of the model's is its first, and how many.
    first: usize = 0,
    count: usize = 0,
};

pub const Model = struct {
    triangles: []Triangle,
    objects: []Object,
    least: Vec3,
    greatest: Vec3,

    /// The object whose name starts with `name`, whatever the case:
    /// Blender numbers a copy as "Halyard.001".
    pub fn object(model: *const Model, name: []const u8) ?Object {
        for (model.objects) |each| {
            if (std.ascii.startsWithIgnoreCase(each.name, name)) return each;
        }
        return null;
    }

    pub fn trianglesOf(model: *const Model, of: Object) []const Triangle {
        return model.triangles[of.first..][0..of.count];
    }

    pub fn deinit(model: *Model, gpa: Allocator) void {
        for (model.objects) |each| {
            gpa.free(each.name);
            gpa.free(each.path);
        }
        gpa.free(model.objects);
        gpa.free(model.triangles);
        model.* = undefined;
    }
};

pub const Error = error{ MalformedObj, EmptyObj } || Allocator.Error;

/// One corner of a face: which position and which normal, counted from 0.
const Corner = struct { position: usize, normal: ?usize };

/// An index as OBJ counts it (from 1, or from the end if negative), as a
/// place in a list of `count`.
fn resolve(text: []const u8, count: usize) Error!usize {
    const index = std.fmt.parseInt(i64, text, 10) catch return error.MalformedObj;
    const place = if (index < 0) @as(i64, @intCast(count)) + index else index - 1;
    if (place < 0 or place >= count) return error.MalformedObj;
    return @intCast(place);
}

fn parseVec3(fields: *std.mem.TokenIterator(u8, .any)) Error!Vec3 {
    var coordinates: [3]f64 = undefined;
    for (&coordinates) |*coordinate| {
        const field = fields.next() orelse return error.MalformedObj;
        coordinate.* = std.fmt.parseFloat(f64, field) catch return error.MalformedObj;
        // "inf" and "nan" parse, and are no place for a vertex.
        if (!std.math.isFinite(coordinate.*)) return error.MalformedObj;
    }
    return coordinates;
}

pub fn parse(gpa: Allocator, text: []const u8) Error!Model {
    return parseWith(gpa, text, &.{});
}

/// As `parse`, with the materials of the MTL file that goes with `text`.
pub fn parseWith(gpa: Allocator, text: []const u8, materials: []const Material) Error!Model {
    var color: ?[3]f32 = null;
    var gloss: f32 = 0;
    var positions: std.ArrayList(Vec3) = .empty;
    defer positions.deinit(gpa);
    var normals: std.ArrayList(Vec3) = .empty;
    defer normals.deinit(gpa);
    var triangles: std.ArrayList(Triangle) = .empty;
    errdefer triangles.deinit(gpa);
    var objects: std.ArrayList(Object) = .empty;
    errdefer {
        for (objects.items) |each| {
            gpa.free(each.name);
            gpa.free(each.path);
        }
        objects.deinit(gpa);
    }
    // The loose edges of the object being read, as pairs of positions.
    var edges: std.ArrayList([2]usize) = .empty;
    defer edges.deinit(gpa);
    // The first of the positions read since the last `o` line: an object
    // has those within its bounds, whether or not a face or an edge uses
    // them, so that one vertex alone can mark a place.
    var own: usize = 0;

    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeAny(u8, line, " \t");
        const kind = fields.next() orelse continue;
        if (std.mem.eql(u8, kind, "v")) {
            try positions.append(gpa, try parseVec3(&fields));
        } else if (std.mem.eql(u8, kind, "vn")) {
            try normals.append(gpa, try parseVec3(&fields));
        } else if (std.mem.eql(u8, kind, "usemtl")) {
            const name = std.mem.trim(u8, fields.rest(), " \t");
            const found: ?Material = for (materials) |material| {
                if (std.mem.eql(u8, material.name, name)) break material;
            } else null;
            color = if (found) |material| material.color else null;
            gloss = if (found) |material| material.gloss() else 0;
        } else if (std.mem.eql(u8, kind, "o")) {
            try endObject(gpa, objects.items, &edges, positions.items, own);
            own = positions.items.len;
            const name = try gpa.dupe(u8, fields.rest());
            errdefer gpa.free(name);
            try objects.append(gpa, .{ .name = name, .bounds = .{}, .first = triangles.items.len });
        } else if (std.mem.eql(u8, kind, "l")) {
            var previous: ?usize = null;
            while (fields.next()) |field| {
                var parts = std.mem.splitScalar(u8, field, '/');
                const position = try resolve(parts.first(), positions.items.len);
                if (previous) |before| try edges.append(gpa, .{ before, position });
                previous = position;
            }
        } else if (std.mem.eql(u8, kind, "f")) {
            var first: ?Corner = null;
            var previous: ?Corner = null;
            while (fields.next()) |field| {
                // position, position/texture, position//normal or
                // position/texture/normal.
                var parts = std.mem.splitScalar(u8, field, '/');
                const corner: Corner = .{
                    .position = try resolve(parts.first(), positions.items.len),
                    .normal = normal: {
                        _ = parts.next() orelse break :normal null;
                        const part = parts.next() orelse break :normal null;
                        break :normal if (part.len == 0) null else try resolve(part, normals.items.len);
                    },
                };
                if (first == null) {
                    first = corner;
                    continue;
                }
                if (previous) |before| {
                    const corners = [3]Corner{ first.?, before, corner };
                    var triangle: Triangle = .{ .positions = undefined, .normals = undefined, .color = color, .gloss = gloss };
                    for (corners, 0..) |each, nth| triangle.positions[nth] = positions.items[each.position];
                    const flat = math.normalize(math.cross(triangle.positions[1] - triangle.positions[0], triangle.positions[2] - triangle.positions[0]));
                    for (corners, 0..) |each, nth| {
                        triangle.normals[nth] = if (each.normal) |normal| math.normalize(normals.items[normal]) else flat;
                    }
                    triangle.centre = math.scale(triangle.positions[0] + triangle.positions[1] + triangle.positions[2], 1.0 / 3.0);
                    for (triangle.positions) |position| triangle.reach = @max(triangle.reach, math.length(position - triangle.centre));
                    try triangles.append(gpa, triangle);
                    if (objects.items.len > 0) {
                        const last = &objects.items[objects.items.len - 1];
                        last.count += 1;
                        for (triangle.positions) |position| last.bounds.include(position);
                    }
                }
                previous = corner;
            }
        }
    }
    try endObject(gpa, objects.items, &edges, positions.items, own);
    if (triangles.items.len == 0) return error.EmptyObj;

    var all: Bounds = .{};
    for (triangles.items) |triangle| for (triangle.positions) |position| all.include(position);
    const kept = try objects.toOwnedSlice(gpa);
    errdefer {
        for (kept) |each| {
            gpa.free(each.name);
            gpa.free(each.path);
        }
        gpa.free(kept);
    }
    return .{ .triangles = try triangles.toOwnedSlice(gpa), .objects = kept, .least = all.least, .greatest = all.greatest };
}

/// Gives the last object its path, from the loose edges read for it.
fn endObject(gpa: Allocator, objects: []Object, edges: *std.ArrayList([2]usize), positions: []const Vec3, own: usize) Allocator.Error!void {
    defer edges.clearRetainingCapacity();
    if (objects.len == 0) return;
    const last = &objects[objects.len - 1];
    for (positions[own..]) |position| last.bounds.include(position);
    if (positions.len > own) last.origin = positions[own];
    if (edges.items.len == 0) return;
    last.path = try chain(gpa, edges.items, positions);
    for (last.path) |position| last.bounds.include(position);
}

/// The edges as one polyline: from one of its two ends to the other, or if
/// they close into a loop, round it and back to the first point. Empty if
/// they are not a single chain. The edges are few, so each step looks
/// through all of them.
fn chain(gpa: Allocator, edges: []const [2]usize, positions: []const Vec3) Allocator.Error![]Vec3 {
    // An end is a vertex of one edge only; a loop has none, and starts
    // anywhere.
    const start = for (edges) |edge| {
        const end = for (edge) |vertex| {
            var uses: usize = 0;
            for (edges) |other| uses += @intFromBool(other[0] == vertex) + @intFromBool(other[1] == vertex);
            if (uses == 1) break vertex;
        } else continue;
        break end;
    } else edges[0][0];

    var path: std.ArrayList(Vec3) = .empty;
    errdefer path.deinit(gpa);
    try path.ensureTotalCapacityPrecise(gpa, edges.len + 1);
    const used = try gpa.alloc(bool, edges.len);
    defer gpa.free(used);
    @memset(used, false);
    var at = start;
    path.appendAssumeCapacity(positions[at]);
    walk: while (true) {
        for (edges, used) |edge, *taken| {
            if (taken.* or (edge[0] != at and edge[1] != at)) continue;
            taken.* = true;
            at = if (edge[0] == at) edge[1] else edge[0];
            path.appendAssumeCapacity(positions[at]);
            continue :walk;
        }
        break;
    }
    if (path.items.len != edges.len + 1) {
        path.deinit(gpa);
        return &.{};
    }
    return path.toOwnedSlice(gpa);
}

const testing = std.testing;

test "a quad with normals becomes two triangles" {
    var model = try parse(testing.allocator,
        \\# a unit square in the plane z = 2
        \\v 0 0 2
        \\v 1 0 2
        \\v 1 1 2
        \\v 0 1 2
        \\vn 0 0 1
        \\f 1//1 2//1 3//1 4//1
        \\
    );
    defer model.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 2), model.triangles.len);
    try testing.expectEqual(Vec3{ 0, 0, 2 }, model.least);
    try testing.expectEqual(Vec3{ 1, 1, 2 }, model.greatest);
    try testing.expectEqual(Vec3{ 0, 0, 1 }, model.triangles[1].normals[2]);
    try testing.expectEqual(Vec3{ 0, 1, 2 }, model.triangles[1].positions[2]);
}

test "a face without normals takes its plane's, and indices count from the end" {
    var model = try parse(testing.allocator,
        \\v 0 0 0
        \\v 1 0 0
        \\v 0 1 0
        \\f -3 -2 -1
    );
    defer model.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 1), model.triangles.len);
    try testing.expectEqual(Vec3{ 0, 0, 1 }, model.triangles[0].normals[0]);
}

test "an object's bounds are kept by its name" {
    var model = try parse(testing.allocator,
        \\o Shaft
        \\v 0 0 0
        \\v 1 0 0
        \\v 0 1 0
        \\f 1 2 3
        \\o Cleat.001
        \\v 0 2 5
        \\v 1 2 5
        \\v 0 3 7
        \\f 4 5 6
    );
    defer model.deinit(testing.allocator);
    const cleat = model.object("cleat").?.bounds;
    try testing.expectEqual(Vec3{ 0, 2, 5 }, cleat.least);
    try testing.expectEqual(Vec3{ 0.5, 2.5, 6 }, cleat.middle());
    try testing.expect(model.object("sheave") == null);
    try testing.expectEqual(Vec3{ 1, 3, 7 }, model.greatest);
}

test "an object's loose edges are one path from end to end" {
    var model = try parse(testing.allocator,
        \\o Shaft
        \\v 0 0 0
        \\v 1 0 0
        \\v 0 1 0
        \\f 1 2 3
        \\o Halyard
        \\v 0 0 1
        \\v 0 0 2
        \\v 0 0 3
        \\v 0 0 4
        \\l 6 5
        \\l 6 7
        \\l 4 5
    );
    defer model.deinit(testing.allocator);
    const path = model.object("halyard").?.path;
    try testing.expectEqual(@as(usize, 4), path.len);
    // From either end, in order.
    const ascending = path[0][2] == 1;
    for (path, 0..) |position, nth| {
        const height: f64 = @floatFromInt(if (ascending) nth + 1 else 4 - nth);
        try testing.expectEqual(Vec3{ 0, 0, height }, position);
    }
    // Its first vertex is the first that the file gives it, wherever the
    // path starts.
    try testing.expectEqual(Vec3{ 0, 0, 1 }, model.object("halyard").?.origin.?);
    try testing.expectEqual(@as(usize, 0), model.object("shaft").?.path.len);
}

test "edges that close are a path back to its first point, and edges that fork are none" {
    var model = try parse(testing.allocator,
        \\v 0 0 0
        \\v 1 0 0
        \\v 0 1 0
        \\v 1 1 0
        \\f 1 2 3
        \\o Loop
        \\l 1 2 3 1
        \\o Fork
        \\l 1 2
        \\l 2 3
        \\l 2 4
    );
    defer model.deinit(testing.allocator);
    const loop = model.object("loop").?.path;
    try testing.expectEqual(@as(usize, 4), loop.len);
    try testing.expectEqual(loop[0], loop[3]);
    try testing.expectEqual(@as(usize, 0), model.object("fork").?.path.len);
}

test "an index past the end is refused" {
    try testing.expectError(error.MalformedObj, parse(testing.allocator, "v 0 0 0\nf 1 2 3\n"));
    try testing.expectError(error.EmptyObj, parse(testing.allocator, "v 0 0 0\n"));
}

test "a face has the base colour of its material, and none without one" {
    const materials = try parseMaterials(testing.allocator,
        \\newmtl Steel
        \\Ns 250
        \\Kd 0.5 0.6 0.7
        \\Ks 0.5 0.5 0.5
        \\newmtl Unset
    );
    defer testing.allocator.free(materials);
    try testing.expectEqual(@as(usize, 2), materials.len);
    var model = try parseWith(testing.allocator,
        \\v 0 0 0
        \\v 1 0 0
        \\v 0 1 0
        \\f 1 2 3
        \\usemtl Steel
        \\f 1 2 3
        \\usemtl Missing
        \\f 1 2 3
    , materials);
    defer model.deinit(testing.allocator);
    try testing.expectEqual(@as(?[3]f32, null), model.triangles[0].color);
    try testing.expectEqual(@as(?[3]f32, .{ 0.5, 0.6, 0.7 }), model.triangles[1].color);
    // An `Ns` of 250 is a roughness of a half, with a specular colour.
    try testing.expectEqual(@as(f32, 0), model.triangles[0].gloss);
    try testing.expectApproxEqAbs(@as(f32, 0.5), model.triangles[1].gloss, 1e-6);
    try testing.expectEqual(@as(?[3]f32, null), model.triangles[2].color);
}

test "an object of one vertex alone has that place as its bounds" {
    var model = try parse(testing.allocator,
        \\o Solid
        \\v 0 0 0
        \\v 1 0 0
        \\v 0 1 0
        \\f 1 2 3
        \\o Finial
        \\v 0.5 0.25 7
    );
    defer model.deinit(testing.allocator);
    try testing.expectEqual(Vec3{ 0.5, 0.25, 7 }, model.object("finial").?.bounds.middle());
}

test "the nearest point of a triangle is on its face, an edge or a corner" {
    const triangle: Triangle = .{ .positions = .{ .{ 0, 0, 0 }, .{ 2, 0, 0 }, .{ 0, 2, 0 } }, .normals = @splat(.{ 0, 0, 1 }) };
    try testing.expectEqual(Vec3{ 0.5, 0.5, 0 }, triangle.nearest(.{ 0.5, 0.5, 3 }));
    try testing.expectEqual(Vec3{ 1, 0, 0 }, triangle.nearest(.{ 1, -4, 1 }));
    try testing.expectEqual(Vec3{ 2, 0, 0 }, triangle.nearest(.{ 5, -1, 0 }));
    try testing.expectEqual(Vec3{ 1, 1, 0 }, triangle.nearest(.{ 3, 3, 0 }));
}
