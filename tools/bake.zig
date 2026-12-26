//! Bakes Natural Earth GeoJSON into a world file the app can load instantly.
//!
//!   zig build bake
//!
//! runs this once per level of detail. For every country, sea and lake it:
//!   1. adds points along long straight edges, so they follow the globe's curve,
//!   2. triangulates the outline, sprinkling extra vertices on a 2.5° grid so
//!      that no triangle is big enough to visibly sink below the sphere,
//!   3. files the triangles under the continent or ocean they belong to.
//! See src/worldfile.zig for the output format.

const std = @import("std");
const wf = @import("worldfile");
const endonyms = @import("endonyms.zig");
const Allocator = std.mem.Allocator;

// tools/triangulate.cpp
extern fn triangulate(
    xy: [*]const f64,
    num_points: u32,
    edges: [*]const [2]u32,
    num_edges: u32,
    out_num_vertices: *u32,
    out_num_triangles: *u32,
) i32;
extern fn triangulate_result(xy: [*]LonLat, triangles: [*][3]u32) void;

/// Spacing of the extra vertices added inside large areas, in degrees.
/// Land is raised by its height when drawn, so its mesh has to be fine
/// enough to take the shape of mountain ranges; water stays flat.
const land_cell_deg: f64 = 0.25;
const water_cell_deg: f64 = 2.5;
/// The extra vertices sit slightly off round coordinates, because borders
/// often run exactly along whole degrees.
const cell_offset_deg: f64 = 0.3141;
/// Ring edges longer than this are subdivided.
const max_edge_deg: f64 = 0.5;
/// Lakes smaller than this (in square degrees at the equator, about 12,000 km² each) are dropped.
const min_lake_area_deg2: f64 = 0.12;

const continent_names = [_][]const u8{ "Africa", "Antarctica", "Asia", "Europe", "North America", "Oceania", "South America" };
const ocean_names = [_][]const u8{ "Arctic Ocean", "Atlantic Ocean", "Indian Ocean", "Pacific Ocean", "Southern Ocean" };

/// Natural Earth gives each country one continent. These boxes
/// (min_lon, min_lat, max_lon, max_lat) reassign far-flung pieces of a country.
const ContinentOverride = struct { adm0: []const u8, box: [4]f64, continent: []const u8 };
const continent_overrides = [_]ContinentOverride{
    .{ .adm0 = "RUS", .box = .{ -180, 40, -160, 90 }, .continent = "Asia" }, // Chukotka, beyond the antimeridian
    .{ .adm0 = "FRA", .box = .{ -56, 0, -50, 7 }, .continent = "South America" }, // French Guiana
    .{ .adm0 = "FRA", .box = .{ -64, 13, -59, 19 }, .continent = "North America" }, // Guadeloupe, Martinique
    .{ .adm0 = "FRA", .box = .{ 43, -23, 57, -11 }, .continent = "Africa" }, // Mayotte, Réunion
    .{ .adm0 = "NLD", .box = .{ -70, 11, -62, 19 }, .continent = "North America" }, // Caribbean Netherlands
    .{ .adm0 = "USA", .box = .{ -179, 15, -150, 30 }, .continent = "Oceania" }, // Hawaii
    .{ .adm0 = "ESP", .box = .{ -19, 27, -13, 30 }, .continent = "Africa" }, // Canary Islands
    .{ .adm0 = "CHL", .box = .{ -110, -28, -104, -26 }, .continent = "Oceania" }, // Easter Island
};

/// Countries cut in two along a meridian, the eastern side going to another
/// continent.
const MeridianSplit = struct { adm0: []const u8, lon: f64, east: []const u8 };
const meridian_splits = [_]MeridianSplit{
    .{ .adm0 = "RUS", .lon = 60, .east = "Asia" }, // the Urals, near enough
};

/// Seas whose ocean is fixed by hand: Natural Earth's own ocean pieces, plus
/// a few seas that the automatic assignment (see `addSeas`) gets wrong or
/// cannot reach. Every other sea, gulf and bay joins the ocean it touches.
const ocean_seeds = [_][2][]const u8{
    .{ "Arctic Ocean", "Arctic Ocean" },
    .{ "North Atlantic Ocean", "Atlantic Ocean" },
    .{ "South Atlantic Ocean", "Atlantic Ocean" },
    .{ "Indian Ocean", "Indian Ocean" },
    .{ "North Pacific Ocean", "Pacific Ocean" },
    .{ "South Pacific Ocean", "Pacific Ocean" },
    .{ "Southern Ocean", "Southern Ocean" },
    .{ "Mediterranean Sea", "Atlantic Ocean" },
    .{ "Black Sea", "Atlantic Ocean" },
    .{ "Baltic Sea", "Atlantic Ocean" },
    .{ "South China Sea", "Pacific Ocean" },
    .{ "Gulf of Thailand", "Pacific Ocean" },
    .{ "Java Sea", "Pacific Ocean" },
};

/// Seas that belong to no ocean.
const landlocked_seas = [_][]const u8{ "Caspian Sea", "Garabogaz Bay" };

const LonLat = extern struct {
    lon: f64,
    lat: f64,

    fn lessThan(a: LonLat, b: LonLat) bool {
        return if (a.lon != b.lon) a.lon < b.lon else a.lat < b.lat;
    }
};

const Polygon = []const []const LonLat; // outline first, then holes

const Bounds = struct {
    min_lon: f64 = 1000,
    min_lat: f64 = 1000,
    max_lon: f64 = -1000,
    max_lat: f64 = -1000,

    fn add(b: *Bounds, p: LonLat) void {
        b.min_lon = @min(b.min_lon, p.lon);
        b.min_lat = @min(b.min_lat, p.lat);
        b.max_lon = @max(b.max_lon, p.lon);
        b.max_lat = @max(b.max_lat, p.lat);
    }

    fn merge(b: *Bounds, other: Bounds) void {
        b.add(.{ .lon = other.min_lon, .lat = other.min_lat });
        b.add(.{ .lon = other.max_lon, .lat = other.max_lat });
    }

    fn toArray(b: Bounds) [4]f32 {
        // Round outwards so the f32 box still contains every point.
        return .{
            std.math.nextAfter(f32, @floatCast(b.min_lon), -1000),
            std.math.nextAfter(f32, @floatCast(b.min_lat), -1000),
            std.math.nextAfter(f32, @floatCast(b.max_lon), 1000),
            std.math.nextAfter(f32, @floatCast(b.max_lat), 1000),
        };
    }
};

const PartBuild = struct {
    feature: u32,
    group: u32,
    indices: std.ArrayList(u32) = .empty,
};

const Baker = struct {
    gpa: Allocator,
    names: std.ArrayList(u8) = .empty,
    groups: std.ArrayList(wf.Group) = .empty,
    features: std.ArrayList(wf.Feature) = .empty,
    feature_bounds: std.ArrayList(Bounds) = .empty,
    parts: std.ArrayList(PartBuild) = .empty,
    part_lookup: std.AutoHashMapUnmanaged([2]u32, u32) = .empty,
    rings: std.ArrayList(wf.Ring) = .empty,
    points: std.ArrayList(LonLat) = .empty,
    edge_flags: std.ArrayList(wf.EdgeFlags) = .empty,
    vertices: std.ArrayList(wf.Vertex) = .empty,

    fn addName(b: *Baker, name: []const u8) !wf.Str {
        const off: u32 = @intCast(b.names.items.len);
        try b.names.appendSlice(b.gpa, name);
        return .{ .off = off, .len = @intCast(name.len) };
    }

    fn addGroup(b: *Baker, name: []const u8, kind: wf.GroupKind) !void {
        try b.groups.append(b.gpa, .{ .name = try b.addName(name), .kind = kind, .first_index = 0, .num_indices = 0 });
    }

    fn findGroup(b: *Baker, name: []const u8) u32 {
        for (b.groups.items, 0..) |group, i| {
            if (std.mem.eql(u8, b.names.items[group.name.off..][0..group.name.len], name)) return @intCast(i);
        }
        return wf.no_group;
    }

    const Split = struct { lon: f64, group: u32 };

    fn addFeature(b: *Baker, kind: wf.FeatureKind, name: []const u8, color: u32, split: ?Split) !u32 {
        const index: u32 = @intCast(b.features.items.len);
        try b.features.append(b.gpa, .{
            .name = try b.addName(name),
            .endonym = .empty,
            .endonym_capitals = .empty,
            .kind = kind,
            .color = color,
            .code = @splat(0),
            .first_ring = @intCast(b.rings.items.len),
            .num_rings = 0,
            .split_lon = if (split) |s| @floatCast(s.lon) else std.math.nan(f32),
            .split_group = if (split) |s| s.group else wf.no_group,
            .bbox = .{ 0, 0, 0, 0 },
        });
        try b.feature_bounds.append(b.gpa, .{});
        return index;
    }

    /// Call after the feature's last polygon.
    fn finishFeature(b: *Baker, index: u32) void {
        const feature = &b.features.items[index];
        feature.num_rings = @as(u32, @intCast(b.rings.items.len)) - feature.first_ring;
        feature.bbox = b.feature_bounds.items[index].toArray();
    }

    fn partFor(b: *Baker, feature: u32, group: u32) !*PartBuild {
        const entry = try b.part_lookup.getOrPut(b.gpa, .{ feature, group });
        if (!entry.found_existing) {
            entry.value_ptr.* = @intCast(b.parts.items.len);
            try b.parts.append(b.gpa, .{ .feature = feature, .group = group });
        }
        return &b.parts.items[entry.value_ptr.*];
    }

    /// Adds one polygon of a feature: its rings (for picking and borders) and
    /// its triangles (for drawing).
    fn addPolygon(b: *Baker, scratch: Allocator, feature: u32, group: u32, split: ?Split, polygon: Polygon) !void {
        // Rings, with extra points along long edges.
        var local: std.ArrayList(LonLat) = .empty; // all rings' points back to back
        var ring_sizes: std.ArrayList(u32) = .empty;
        for (polygon, 0..) |source_ring, ring_index| {
            var ring = source_ring;
            if (ring.len > 1 and std.meta.eql(ring[0], ring[ring.len - 1])) ring = ring[0 .. ring.len - 1];
            if (ring.len < 3) {
                if (ring_index == 0) return; // no outline, no polygon
                continue;
            }

            const first_local = local.items.len;
            const first_point = b.points.items.len;
            for (ring, 0..) |p, i| {
                const next = ring[(i + 1) % ring.len];
                const flags: wf.EdgeFlags = .{ .real = !isArtificialEdge(p, next) };
                const start = local.items.len;
                try densify(scratch, &local, p, next);
                try b.edge_flags.appendNTimes(b.gpa, flags, local.items.len - start);
            }
            const ring_points = local.items[first_local..];
            try b.points.appendSlice(b.gpa, ring_points);
            try ring_sizes.append(scratch, @intCast(ring_points.len));

            var bounds: Bounds = .{};
            for (ring_points) |p| bounds.add(p);
            b.feature_bounds.items[feature].merge(bounds);
            try b.rings.append(b.gpa, .{
                .first_point = @intCast(first_point),
                .num_points = @intCast(ring_points.len),
                .group = group,
                .bbox = bounds.toArray(),
            });
        }

        // The rings become the constraint edges of the triangulation.
        var edges: std.ArrayList([2]u32) = .empty;
        var ring_start: u32 = 0;
        for (ring_sizes.items) |size| {
            for (0..size) |i| {
                const next = (i + 1) % size;
                try edges.append(scratch, .{ ring_start + @as(u32, @intCast(i)), ring_start + @as(u32, @intCast(next)) });
            }
            ring_start += size;
        }

        // Extra vertices on a grid. Those that fall outside the polygon are
        // discarded by the triangulator along with the triangles around them.
        var bounds: Bounds = .{};
        for (local.items) |p| bounds.add(p);
        const cell_deg = if (b.features.items[feature].kind == .country) land_cell_deg else water_cell_deg;
        var lat = gridStart(bounds.min_lat, cell_deg);
        while (lat < bounds.max_lat) : (lat += cell_deg) {
            // Meridians close in toward the poles, so fewer points are
            // needed along a row there for the same spacing on the ground.
            const lon_step = cell_deg / @max(@cos(std.math.degreesToRadians(lat)), 0.1);
            var lon = gridStart(bounds.min_lon, lon_step);
            while (lon < bounds.max_lon) : (lon += lon_step) {
                try local.append(scratch, .{ .lon = lon, .lat = lat });
            }
        }

        // A country split between continents gets a cut along the meridian,
        // so that every triangle lies wholly on one side of it.
        if (split) |s| {
            if (bounds.min_lon < s.lon and bounds.max_lon > s.lon) {
                const first: u32 = @intCast(local.items.len);
                try local.append(scratch, .{ .lon = s.lon, .lat = bounds.min_lat - 1 });
                try local.append(scratch, .{ .lon = s.lon, .lat = bounds.max_lat + 1 });
                try edges.append(scratch, .{ first, first + 1 });
            }
        }

        var num_vertices: u32 = 0;
        var num_triangles: u32 = 0;
        const status = triangulate(
            @ptrCast(local.items.ptr),
            @intCast(local.items.len),
            edges.items.ptr,
            @intCast(edges.items.len),
            &num_vertices,
            &num_triangles,
        );
        if (status != 0) return error.TriangulationFailed;
        const mesh_points = try scratch.alloc(LonLat, num_vertices);
        const triangles = try scratch.alloc([3]u32, num_triangles);
        triangulate_result(mesh_points.ptr, triangles.ptr);

        // Emit: project onto the sphere and file each triangle under its group.
        const global_index = try scratch.alloc(u32, mesh_points.len);
        @memset(global_index, std.math.maxInt(u32));
        for (triangles) |tri| {
            const p0 = mesh_points[tri[0]];
            const p1 = mesh_points[tri[1]];
            const p2 = mesh_points[tri[2]];
            const doubled_area = (p1.lon - p0.lon) * (p2.lat - p0.lat) - (p2.lon - p0.lon) * (p1.lat - p0.lat);
            if (doubled_area == 0) continue;
            // Counter-clockwise in lon/lat is counter-clockwise seen from outside the globe.
            const ccw: [3]u32 = if (doubled_area > 0) tri else .{ tri[0], tri[2], tri[1] };

            var tri_group = group;
            if (split) |s| {
                if ((p0.lon + p1.lon + p2.lon) / 3 > s.lon) tri_group = s.group;
            }
            const part = try b.partFor(feature, tri_group);
            for (ccw) |mesh_index| {
                if (global_index[mesh_index] == std.math.maxInt(u32)) {
                    global_index[mesh_index] = @intCast(b.vertices.items.len);
                    const p = mesh_points[mesh_index];
                    const unit = wf.lonLatToUnit(p.lon, p.lat);
                    try b.vertices.append(b.gpa, .{
                        .pos = .{ @floatCast(unit[0]), @floatCast(unit[1]), @floatCast(unit[2]) },
                        .feature = feature,
                    });
                }
                try part.indices.append(b.gpa, global_index[mesh_index]);
            }
        }
    }

    /// Finds the land borders: ring edges that appear in two countries.
    fn markSharedEdges(b: *Baker) !void {
        const EdgeKey = [4]u64;
        var owners: std.AutoHashMapUnmanaged(EdgeKey, u32) = .empty;
        defer owners.deinit(b.gpa);

        var num_real: usize = 0;
        var num_shared: usize = 0;
        for (b.features.items) |feature| {
            if (feature.kind != .country) continue;
            for (b.rings.items[feature.first_ring..][0..feature.num_rings]) |ring| {
                for (0..ring.num_points) |i| {
                    const index = ring.first_point + @as(u32, @intCast(i));
                    const flags = &b.edge_flags.items[index];
                    if (!flags.real) continue;
                    num_real += 1;

                    var p = b.points.items[index];
                    var q = b.points.items[ring.first_point + @as(u32, @intCast((i + 1) % ring.num_points))];
                    if (q.lessThan(p)) std.mem.swap(LonLat, &p, &q);
                    const key: EdgeKey = .{ @bitCast(p.lon), @bitCast(p.lat), @bitCast(q.lon), @bitCast(q.lat) };

                    const entry = try owners.getOrPut(b.gpa, key);
                    if (entry.found_existing) {
                        const owner = &b.edge_flags.items[entry.value_ptr.*];
                        owner.shared = true;
                        owner.primary = true;
                        flags.shared = true;
                        num_shared += 1;
                    } else {
                        entry.value_ptr.* = index;
                    }
                }
            }
        }
        std.debug.print("  {d} country edges, {d} of them shared land borders\n", .{ num_real - num_shared, num_shared });
    }

    fn write(b: *Baker, io: std.Io, path: []const u8) !void {
        // Sort the parts so that each group's triangles are contiguous:
        // seas (drawn first), then countries, then lakes; by group within each.
        const order = try b.gpa.alloc(u32, b.parts.items.len);
        for (order, 0..) |*o, i| o.* = @intCast(i);
        const SortContext = struct {
            baker: *Baker,
            fn key(ctx: @This(), part_index: u32) [3]u32 {
                const part = ctx.baker.parts.items[part_index];
                return .{ @intFromEnum(ctx.baker.features.items[part.feature].kind), part.group, part.feature };
            }
            fn lessThan(ctx: @This(), a: u32, c: u32) bool {
                return std.mem.order(u32, &ctx.key(a), &ctx.key(c)) == .lt;
            }
        };
        std.mem.sort(u32, order, SortContext{ .baker = b }, SortContext.lessThan);

        var indices: std.ArrayList(u32) = .empty;
        var parts: std.ArrayList(wf.Part) = .empty;
        for (order) |part_index| {
            const part = &b.parts.items[part_index];
            const first: u32 = @intCast(indices.items.len);
            const count: u32 = @intCast(part.indices.items.len);
            try indices.appendSlice(b.gpa, part.indices.items);
            try parts.append(b.gpa, .{ .feature = part.feature, .group = part.group, .first_index = first, .num_indices = count });
            if (part.group != wf.no_group) {
                const group = &b.groups.items[part.group];
                if (group.num_indices == 0) group.first_index = first;
                std.debug.assert(group.first_index + group.num_indices == first);
                group.num_indices += count;
            }
        }

        const points = try b.gpa.alloc(wf.Point, b.points.items.len);
        for (points, b.points.items) |*out, p| out.* = .{ .lon = @floatCast(p.lon), .lat = @floatCast(p.lat) };

        const header: wf.Header = .{
            .magic = wf.magic,
            .num_groups = @intCast(b.groups.items.len),
            .num_features = @intCast(b.features.items.len),
            .num_parts = @intCast(parts.items.len),
            .num_rings = @intCast(b.rings.items.len),
            .num_points = @intCast(points.len),
            .num_vertices = @intCast(b.vertices.items.len),
            .num_indices = @intCast(indices.items.len),
            .names_len = @intCast(b.names.items.len),
        };

        var bytes: std.ArrayList(u8) = .empty;
        try bytes.appendSlice(b.gpa, std.mem.asBytes(&header));
        inline for (.{
            b.groups.items,     b.features.items, parts.items,   b.rings.items, points,
            b.edge_flags.items, b.vertices.items, indices.items, b.names.items,
        }) |section| {
            try bytes.appendSlice(b.gpa, std.mem.sliceAsBytes(section));
            try bytes.appendNTimes(b.gpa, 0, std.mem.alignForward(usize, bytes.items.len, 4) - bytes.items.len);
        }
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes.items });

        std.debug.print("  wrote {s}: {d} features, {d} ring points, {d} vertices, {d} triangles, {d:.1} MB\n", .{
            path,
            b.features.items.len,
            points.len,
            b.vertices.items.len,
            indices.items.len / 3,
            @as(f64, @floatFromInt(bytes.items.len)) / (1024.0 * 1024.0),
        });
    }
};

/// Edges along the antimeridian or at the south pole only exist because the
/// source data is a flat map cut open there.
fn isArtificialEdge(a: LonLat, b: LonLat) bool {
    const eps = 1e-7;
    const on_antimeridian = @abs(a.lon) >= 180 - eps and @abs(b.lon) >= 180 - eps;
    const at_south_pole = a.lat <= -90 + eps and b.lat <= -90 + eps;
    return on_antimeridian or at_south_pole;
}

/// Appends `a` and evenly spaced points between `a` and `b` (but not `b`).
/// The points are computed from the lexicographically smaller end, so the two
/// countries sharing a border get bit-identical points whichever way their
/// rings run.
fn densify(gpa: Allocator, out: *std.ArrayList(LonLat), a: LonLat, b: LonLat) !void {
    try out.append(gpa, a);
    if (isArtificialEdge(a, b)) return;
    const longest = @max(@abs(b.lon - a.lon), @abs(b.lat - a.lat));
    const n: usize = @intFromFloat(@ceil(longest / max_edge_deg));
    if (n <= 1) return;

    const swapped = b.lessThan(a);
    const lo = if (swapped) b else a;
    const hi = if (swapped) a else b;
    for (1..n) |k| {
        const t = @as(f64, @floatFromInt(if (swapped) n - k else k)) / @as(f64, @floatFromInt(n));
        try out.append(gpa, .{ .lon = lo.lon + (hi.lon - lo.lon) * t, .lat = lo.lat + (hi.lat - lo.lat) * t });
    }
}

/// The first coordinate above `low` on a grid with the given spacing.
fn gridStart(low: f64, cell_deg: f64) f64 {
    return (@floor((low - cell_offset_deg) / cell_deg) + 1) * cell_deg + cell_offset_deg;
}

// ---------------------------------------------------------------------------
// GeoJSON

const Json = std.json.Value;

fn loadFeatures(arena: Allocator, io: std.Io, data_dir: []const u8, comptime name_fmt: []const u8, scale: []const u8) ![]const Json {
    const path = try std.fmt.allocPrint(arena, "{s}/" ++ name_fmt, .{ data_dir, scale });
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited);
    const root = try std.json.parseFromSliceLeaky(Json, arena, bytes, .{});
    return root.object.get("features").?.array.items;
}

fn number(value: Json) f64 {
    return switch (value) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => std.debug.panic("expected a number in the GeoJSON, found {s}", .{@tagName(value)}),
    };
}

fn stringProperty(feature: Json, key: []const u8) ?[]const u8 {
    const value = feature.object.get("properties").?.object.get(key) orelse return null;
    return if (value == .string) value.string else null;
}

fn numberProperty(feature: Json, key: []const u8) ?f64 {
    const value = feature.object.get("properties").?.object.get(key) orelse return null;
    return if (value == .integer or value == .float) number(value) else null;
}

/// Returns the feature's geometry as a list of polygons.
fn polygonsOf(arena: Allocator, feature: Json) ![]const Polygon {
    const geometry = feature.object.get("geometry") orelse return &.{};
    if (geometry != .object) return &.{};
    const kind = geometry.object.get("type").?.string;
    const coordinates = geometry.object.get("coordinates").?.array.items;

    var polygons: std.ArrayList(Polygon) = .empty;
    if (std.mem.eql(u8, kind, "Polygon")) {
        try polygons.append(arena, try parsePolygon(arena, coordinates));
    } else if (std.mem.eql(u8, kind, "MultiPolygon")) {
        for (coordinates) |polygon| try polygons.append(arena, try parsePolygon(arena, polygon.array.items));
    }
    return polygons.items;
}

fn parsePolygon(arena: Allocator, json_rings: []const Json) !Polygon {
    const rings = try arena.alloc([]const LonLat, json_rings.len);
    for (rings, json_rings) |*ring, json_ring| {
        const points = try arena.alloc(LonLat, json_ring.array.items.len);
        for (points, json_ring.array.items) |*point, json_point| {
            point.* = .{ .lon = number(json_point.array.items[0]), .lat = number(json_point.array.items[1]) };
        }
        ring.* = points;
    }
    return rings;
}

fn polygonBounds(polygon: Polygon) Bounds {
    var bounds: Bounds = .{};
    if (polygon.len > 0) for (polygon[0]) |p| bounds.add(p);
    return bounds;
}

/// Area in square degrees, shrunk by cos(latitude) so it is comparable anywhere on the globe.
fn polygonArea(polygon: Polygon) f64 {
    var total: f64 = 0;
    for (polygon) |ring| {
        var doubled: f64 = 0;
        var mean_lat: f64 = 0;
        for (ring, 0..) |p, i| {
            const q = ring[(i + 1) % ring.len];
            doubled += p.lon * q.lat - q.lon * p.lat;
            mean_lat += p.lat;
        }
        mean_lat /= @floatFromInt(@max(ring.len, 1));
        // Holes wind the other way round, so they subtract.
        total += doubled / 2 * @cos(std.math.degreesToRadians(mean_lat));
    }
    return @abs(total);
}

/// "INDIAN OCEAN" -> "Indian Ocean". Names in mixed case are left alone.
fn tidyName(arena: Allocator, name: []const u8) ![]const u8 {
    for (name) |ch| if (std.ascii.isLower(ch)) return name;
    const out = try arena.dupe(u8, name);
    var start_of_word = true;
    for (out) |*ch| {
        if (!start_of_word) ch.* = std.ascii.toLower(ch.*);
        start_of_word = ch.* == ' ';
    }
    return out;
}

// ---------------------------------------------------------------------------
// Layers

/// Natural Earth's English names (NAME_EN) are the everyday ones, spelled
/// out in full, with a few exceptions that are put right here: the name
/// the data has, then the name the map shows.
const renamed_countries = [_][2][]const u8{
    .{ "People's Republic of China", "China" },
};

fn addCountries(b: *Baker, arena: Allocator, features: []const Json) !void {
    for (features) |json| {
        const adm0 = stringProperty(json, "ADM0_A3") orelse "";
        var name = stringProperty(json, "NAME_EN") orelse stringProperty(json, "NAME") orelse continue;
        for (renamed_countries) |rename| {
            if (std.mem.eql(u8, name, rename[0])) name = rename[1];
        }
        const home_group = b.findGroup(stringProperty(json, "CONTINENT") orelse "");
        const color: u32 = @intFromFloat(numberProperty(json, "MAPCOLOR7") orelse 1);

        var split: ?Baker.Split = null;
        for (meridian_splits) |rule| {
            if (std.mem.eql(u8, rule.adm0, adm0)) split = .{ .lon = rule.lon, .group = b.findGroup(rule.east) };
        }

        const feature = try b.addFeature(.country, name, color -| 1, split);
        if (adm0.len == 3) b.features.items[feature].code[0..3].* = adm0[0..3].*;
        if (endonyms.of(adm0)) |endonym| {
            b.features.items[feature].endonym = try b.addName(endonym.name);
            b.features.items[feature].endonym_capitals = try b.addName(endonym.capitals);
        }
        for (try polygonsOf(arena, json)) |polygon| {
            var group = home_group;
            const bounds = polygonBounds(polygon);
            const mid: LonLat = .{ .lon = (bounds.min_lon + bounds.max_lon) / 2, .lat = (bounds.min_lat + bounds.max_lat) / 2 };
            for (continent_overrides) |rule| {
                const inside = mid.lon >= rule.box[0] and mid.lat >= rule.box[1] and mid.lon <= rule.box[2] and mid.lat <= rule.box[3];
                if (inside and std.mem.eql(u8, rule.adm0, adm0)) group = b.findGroup(rule.continent);
            }
            try b.addPolygon(arena, feature, group, split, polygon);
        }

        b.finishFeature(feature);
    }
    try b.markSharedEdges();
}

fn addSeas(b: *Baker, arena: Allocator, features: []const Json) !void {
    const Sea = struct { name: []const u8, polygons: []const Polygon, group: u32 = wf.no_group, landlocked: bool = false };
    var seas: std.ArrayList(Sea) = .empty;
    for (features) |json| {
        const raw_name = stringProperty(json, "name") orelse continue;
        try seas.append(arena, .{ .name = try tidyName(arena, raw_name), .polygons = try polygonsOf(arena, json) });
    }

    for (seas.items) |*sea| {
        for (ocean_seeds) |seed| {
            if (std.mem.eql(u8, sea.name, seed[0])) sea.group = b.findGroup(seed[1]);
        }
        for (landlocked_seas) |name| {
            if (std.mem.eql(u8, sea.name, name)) sea.landlocked = true;
        }
    }

    // Which seas touch which? Mark the grid cells near each sea's outline and
    // count the cells every pair of seas has in common.
    const touch_cell_deg: f64 = 0.5;
    var cell_owners: std.AutoHashMapUnmanaged([2]i32, std.ArrayList(u32)) = .empty;
    for (seas.items, 0..) |sea, sea_index| {
        for (sea.polygons) |polygon| for (polygon) |ring| for (ring, 0..) |p, i| {
            const q = ring[(i + 1) % ring.len];
            const steps: usize = @intFromFloat(@ceil(@max(@abs(q.lon - p.lon), @abs(q.lat - p.lat)) / (touch_cell_deg / 2)) + 1);
            for (0..steps) |k| {
                const t = @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(steps));
                const cx: i32 = @intFromFloat(@floor((p.lon + (q.lon - p.lon) * t) / touch_cell_deg));
                const cy: i32 = @intFromFloat(@floor((p.lat + (q.lat - p.lat) * t) / touch_cell_deg));
                var dy: i32 = -1;
                while (dy <= 1) : (dy += 1) {
                    var dx: i32 = -1;
                    while (dx <= 1) : (dx += 1) {
                        const entry = try cell_owners.getOrPut(arena, .{ cx + dx, cy + dy });
                        if (!entry.found_existing) entry.value_ptr.* = .empty;
                        const owners = entry.value_ptr;
                        if (std.mem.indexOfScalar(u32, owners.items, @intCast(sea_index)) == null) {
                            try owners.append(arena, @intCast(sea_index));
                        }
                    }
                }
            }
        };
    }
    var contact: std.AutoHashMapUnmanaged([2]u32, u32) = .empty; // (sea, neighbour) -> shared cells
    var cell_iterator = cell_owners.valueIterator();
    while (cell_iterator.next()) |owners| {
        for (owners.items) |first| for (owners.items) |second| {
            if (first == second) continue;
            const entry = try contact.getOrPut(arena, .{ first, second });
            if (!entry.found_existing) entry.value_ptr.* = 0;
            entry.value_ptr.* += 1;
        };
    }

    // Spread outwards from the oceans one step at a time: each unassigned sea
    // joins the ocean it has the most contact with.
    const next_group = try arena.alloc(u32, seas.items.len);
    while (true) {
        var changed = false;
        for (seas.items, 0..) |sea, sea_index| {
            next_group[sea_index] = sea.group;
            if (sea.group != wf.no_group or sea.landlocked) continue;
            var best_contact: u32 = 0;
            for (b.groups.items, 0..) |group, group_index| {
                if (group.kind != .ocean) continue;
                var total: u32 = 0;
                for (seas.items, 0..) |other, other_index| {
                    if (other.group != group_index) continue;
                    total += contact.get(.{ @intCast(sea_index), @intCast(other_index) }) orelse 0;
                }
                if (total > best_contact) {
                    best_contact = total;
                    next_group[sea_index] = @intCast(group_index);
                    changed = true;
                }
            }
        }
        for (seas.items, next_group) |*sea, group| sea.group = group;
        if (!changed) break;
    }
    for (seas.items) |sea| {
        const feature = try b.addFeature(.sea, sea.name, 0, null);
        for (sea.polygons) |polygon| try b.addPolygon(arena, feature, sea.group, null, polygon);
        b.finishFeature(feature);
    }

    if (verbose) {
        for (b.groups.items, 0..) |group, group_index| {
            if (group.kind != .ocean) continue;
            std.debug.print("  {s}:", .{b.names.items[group.name.off..][0..group.name.len]});
            for (seas.items) |sea| if (sea.group == group_index) std.debug.print(" {s},", .{sea.name});
            std.debug.print("\n", .{});
        }
        std.debug.print("  (no ocean):", .{});
        for (seas.items) |sea| if (sea.group == wf.no_group) std.debug.print(" {s},", .{sea.name});
        std.debug.print("\n", .{});
    }
}

fn addLakes(b: *Baker, arena: Allocator, features: []const Json) !void {
    var count: usize = 0;
    for (features) |json| {
        const name = stringProperty(json, "name") orelse continue;
        const polygons = try polygonsOf(arena, json);
        var area: f64 = 0;
        for (polygons) |polygon| area += polygonArea(polygon);
        if (area < min_lake_area_deg2) continue;

        const feature = try b.addFeature(.lake, name, 0, null);
        for (polygons) |polygon| try b.addPolygon(arena, feature, wf.no_group, null, polygon);
        b.finishFeature(feature);
        count += 1;
    }
    std.debug.print("  {d} lakes\n", .{count});
}

var verbose = false;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 4) {
        std.debug.print("usage: bake <scale: 10m|50m|110m> <natural-earth-dir> <output.bin> [--verbose]\n", .{});
        return error.BadArguments;
    }
    const scale = args[1];
    const data_dir = args[2];
    const out_path = args[3];
    verbose = args.len > 4 and std.mem.eql(u8, args[4], "--verbose");

    std.debug.print("baking {s} map\n", .{scale});
    var baker: Baker = .{ .gpa = arena };
    for (ocean_names) |name| try baker.addGroup(name, .ocean);
    for (continent_names) |name| try baker.addGroup(name, .continent);

    try addSeas(&baker, arena, try loadFeatures(arena, init.io, data_dir, "ne_{s}_geography_marine_polys.geojson", scale));
    try addCountries(&baker, arena, try loadFeatures(arena, init.io, data_dir, "ne_{s}_admin_0_countries.geojson", scale));
    try addLakes(&baker, arena, try loadFeatures(arena, init.io, data_dir, "ne_{s}_lakes.geojson", scale));
    try baker.write(init.io, out_path);
}
