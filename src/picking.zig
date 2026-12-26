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

/// Which kinds of thing `pick` may answer with.
pub const Wanted = struct {
    countries: bool = true,
    /// Seas, gulfs, bays, straits: every named piece of salt water but the oceans.
    seas: bool = true,
    oceans: bool = true,
    lakes: bool = true,
};

/// `lon` and `lat` are in degrees.
pub fn pick(world: wf.World, lon: f32, lat: f32, wanted: Wanted) ?Hit {
    // Lakes sit on top of countries, which sit on top of seas. Land that
    // isn't wanted still hides the sea under it.
    if (pickKind(world, .lake, lon, lat, wanted)) |hit| return if (wanted.lakes) hit else null;
    if (pickKind(world, .country, lon, lat, wanted)) |hit| return if (wanted.countries) hit else null;
    return pickKind(world, .sea, lon, lat, wanted);
}

fn pickKind(world: wf.World, kind: wf.FeatureKind, lon: f32, lat: f32, wanted: Wanted) ?Hit {
    var best: ?Hit = null;
    var best_area: f32 = std.math.inf(f32);
    for (world.features, 0..) |feature, index| {
        if (feature.kind != kind or !boxContains(feature.bbox, lon, lat)) continue;
        if (kind == .sea) {
            const is_wanted = if (isOcean(world, feature)) wanted.oceans else wanted.seas;
            if (!is_wanted) continue;
        }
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
