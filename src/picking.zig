//! Finds which country, sea or lake is at a longitude/latitude.
//!
//! This runs on the CPU against the polygon outlines in the world file: a
//! bounding-box check discards nearly everything, and the few candidates left
//! get an exact point-in-polygon test.

const std = @import("std");
const wf = @import("worldfile.zig");

pub const Hit = struct {
    feature: u32,
    /// The continent or ocean the point belongs to, or `wf.no_group`.
    group: u32,
};

/// `lon` and `lat` are in degrees.
pub fn pick(world: wf.World, lon: f32, lat: f32) ?Hit {
    // Lakes sit on top of countries, which sit on top of seas.
    return pickKind(world, .lake, lon, lat) orelse pickKind(world, .country, lon, lat) orelse pickKind(world, .sea, lon, lat);
}

/// The country a point is in, whether or not a lake lies over it there.
pub fn pickCountry(world: wf.World, lon: f32, lat: f32) ?Hit {
    return pickKind(world, .country, lon, lat);
}

/// The region of the country `code` that a point is in. `regions` is the
/// regions file.
pub fn pickRegion(regions: wf.World, code: [4]u8, lon: f32, lat: f32) ?u32 {
    for (regions.features, 0..) |feature, index| {
        if (!std.mem.eql(u8, &feature.code, &code) or !boxContains(feature.bbox, lon, lat)) continue;
        if (groupAt(regions, feature, lon, lat) != null) return @intCast(index);
    }
    return null;
}

fn pickKind(world: wf.World, kind: wf.FeatureKind, lon: f32, lat: f32) ?Hit {
    var best: ?Hit = null;
    var best_area: f32 = std.math.inf(f32);
    for (world.features, 0..) |feature, index| {
        if (feature.kind != kind or !boxContains(feature.bbox, lon, lat)) continue;
        var group = groupAt(world, feature, lon, lat) orelse continue;
        if (lon > feature.split_lon) group = feature.split_group; // false when split_lon is NaN

        // Seas can overlap (a bay inside a sea); prefer the smallest.
        const area = (feature.bbox[2] - feature.bbox[0]) * (feature.bbox[3] - feature.bbox[1]);
        if (area < best_area) {
            best_area = area;
            best = .{ .feature = @intCast(index), .group = group };
        }
    }
    return best;
}

/// Natural Earth cuts the oceans into pieces such as "North Atlantic Ocean";
/// they are told from seas by their names.
pub fn isOcean(world: wf.World, feature: wf.Feature) bool {
    return std.mem.endsWith(u8, world.str(feature.name), "Ocean");
}

/// Returns the group of the polygon containing the point, or null if the
/// point is outside the feature. A point is inside when it is inside an odd
/// number of rings, which makes holes work without treating them specially.
fn groupAt(world: wf.World, feature: wf.Feature, lon: f32, lat: f32) ?u32 {
    var inside = false;
    var group: u32 = wf.no_group;
    for (world.rings[feature.first_ring..][0..feature.num_rings]) |ring| {
        if (!boxContains(ring.bbox, lon, lat)) continue;
        if (ringContains(world.points[ring.first_point..][0..ring.num_points], lon, lat)) {
            inside = !inside;
            group = ring.group;
        }
    }
    return if (inside) group else null;
}

fn boxContains(box: [4]f32, lon: f32, lat: f32) bool {
    return lon >= box[0] and lat >= box[1] and lon <= box[2] and lat <= box[3];
}

/// Casts a ray east from the point and counts how many ring edges it crosses
/// (the even-odd rule). Reference: Shimrat, M. (1962). Algorithm 112:
/// Position of point relative to polygon. Communications of the ACM, 5(8).
/// https://doi.org/10.1145/368637.368653
fn ringContains(points: []const wf.Point, lon: f32, lat: f32) bool {
    var inside = false;
    var a = points[points.len - 1];
    for (points) |b| {
        if ((a.lat > lat) != (b.lat > lat)) {
            const crossing_lon = a.lon + (lat - a.lat) / (b.lat - a.lat) * (b.lon - a.lon);
            if (lon < crossing_lon) inside = !inside;
        }
        a = b;
    }
    return inside;
}

const testing = std.testing;

fn testFile(arena: std.mem.Allocator, path: []const u8) !wf.World {
    const bytes = std.Io.Dir.cwd().readFileAllocOptions(testing.io, path, arena, .unlimited, .of(u32), null) catch return error.SkipZigTest;
    return wf.World.parse(bytes);
}

test "a lake counts as the country it lies in" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const world = try testFile(arena_state.allocator(), "assets/world_50m.bin");

    // The middle of Lake Michigan.
    const hit = pick(world, -87.0, 44.0).?;
    try testing.expectEqual(wf.FeatureKind.lake, world.features[hit.feature].kind);
    const country = pickCountry(world, -87.0, 44.0).?;
    try testing.expectEqualStrings("USA", world.features[country.feature].codeText());
    // The middle of the Atlantic is in no country.
    try testing.expectEqual(null, pickCountry(world, -40.0, 35.0));
}

test "a point is in a region of the country it is asked about, and in no other's" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const regions = try testFile(arena_state.allocator(), "assets/regions.bin");

    const texas = pickRegion(regions, "USA\x00".*, -99.0, 31.5).?;
    try testing.expectEqualStrings("Texas", regions.str(regions.features[texas].name));
    try testing.expectEqual(null, pickRegion(regions, "MEX\x00".*, -99.0, 31.5));
    const bavaria = pickRegion(regions, "DEU\x00".*, 11.5, 48.8).?;
    try testing.expectEqualStrings("Bavaria", regions.str(regions.features[bavaria].name));
}
