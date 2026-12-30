//! The baked map file format, shared by the baker (tools/bake.zig) and the app.
//!
//! There are two kinds of file in it. A map (assets/world_*.bin) has the
//! countries, seas and lakes of one level of detail. The regions
//! (assets/regions.bin) are the states and provinces countries are divided
//! into, with no groups.
//!
//! A world file is a header followed by plain arrays, all little-endian and
//! 4-byte aligned, so the app can use the file bytes in place without parsing:
//!
//!   Header
//!   Group[num_groups]      continents and oceans (the name tag's second line)
//!   Feature[num_features]  countries, seas and lakes; or regions
//!   Part[num_parts]        one triangle range per (feature, group) pair
//!   Ring[num_rings]        polygon outlines, used for mouse picking and border lines
//!   Point[num_points]      ring vertices as longitude/latitude in degrees
//!   u8[num_points]         one EdgeFlags per point, for the edge that starts there (padded to 4)
//!   Vertex[num_vertices]   triangle mesh vertices on the unit sphere
//!   u32[num_indices]       triangle list
//!   u8[names_len]          UTF-8 names, referenced by Str
//!
//! The index buffer is sorted so that every group's triangles are contiguous,
//! which lets a whole continent be drawn with a single draw call.

const std = @import("std");

pub const magic: [8]u8 = "GLOBE\x00\x00\x06".*;
pub const no_group: u32 = 0xFFFF_FFFF;

pub const FeatureKind = enum(u32) {
    sea = 0,
    country = 1,
    lake = 2,
    /// A first-level administrative division of a country: a state, a
    /// province, an oblast.
    region = 3,
};
pub const GroupKind = enum(u32) { ocean = 0, continent = 1 };

/// A string stored in the names section.
pub const Str = extern struct {
    off: u32,
    len: u32,

    pub const empty: Str = .{ .off = 0, .len = 0 };
};

pub const Header = extern struct {
    magic: [8]u8,
    num_groups: u32,
    num_features: u32,
    num_parts: u32,
    num_rings: u32,
    num_points: u32,
    num_vertices: u32,
    num_indices: u32,
    names_len: u32,
};

pub const Group = extern struct {
    name: Str,
    kind: GroupKind,
    first_index: u32,
    num_indices: u32,
};

pub const Feature = extern struct {
    /// In English.
    name: Str,
    /// A country's or region's endonym: what it is called in the
    /// country's own language. Empty when that is the English name too,
    /// or the baker has none for it (tools/endonyms.zig for a country,
    /// tools/region_endonyms.zig for a region), and for a sea or lake.
    endonym: Str,
    /// The endonym in capitals, for those whose capitals the usual rules
    /// get wrong ("TÜRKİYE"); otherwise empty.
    endonym_capitals: Str,
    kind: FeatureKind,
    /// Index into the app's country palette (neighbours get different
    /// values; for a region, its neighbours in the same country).
    color: u32,
    /// A country's code in Natural Earth (`ADM0_A3`: three capitals, then
    /// a zero), which its flag's file is named by. A region has its
    /// country's. Zeroes for a sea or lake.
    code: [4]u8,
    first_ring: u32,
    num_rings: u32,
    /// A country that straddles two continents (Russia) is cut along a
    /// meridian: everything east of `split_lon` belongs to `split_group`
    /// instead of the ring's own group. NaN when the feature is not split.
    split_lon: f32,
    split_group: u32,
    /// min_lon, min_lat, max_lon, max_lat
    bbox: [4]f32,
    /// The least web-map zoom level at which Natural Earth's cartographers
    /// show a region. The app shows a country's regions all at once, and
    /// takes this only as a ranking: regions are in the file in the order
    /// of it, least first, which is the order their names are laid out
    /// and equally good matches are listed in. 0 for anything else.
    min_zoom: f32,
    /// What kind of division a region is, in English ("State", "Province");
    /// empty for anything else.
    type_name: Str,
    /// The number of a region's Wikidata item (Q...), which its flag's
    /// file is named by. 0 for anything else, and for a region that has
    /// no item of its own.
    item: u32,

    /// The code without its padding; empty for a sea or lake.
    pub fn codeText(feature: *const Feature) []const u8 {
        return std.mem.sliceTo(&feature.code, 0);
    }
};

pub const Part = extern struct {
    feature: u32,
    group: u32,
    first_index: u32,
    num_indices: u32,
};

pub const Ring = extern struct {
    first_point: u32,
    num_points: u32,
    group: u32,
    /// min_lon, min_lat, max_lon, max_lat
    bbox: [4]f32,
};

pub const Point = extern struct { lon: f32, lat: f32 };

/// Describes the ring edge that starts at a point and ends at the next one.
pub const EdgeFlags = packed struct(u8) {
    /// False for edges that only exist because the data is cut at the
    /// antimeridian or the south pole; those are never drawn.
    real: bool = false,
    /// The edge is a land border shared with a neighbouring country
    /// (otherwise it is a coastline or lake shore). Of a region: it is
    /// shared with another region of the same country, so it is no coast
    /// and no national border.
    shared: bool = false,
    /// Shared borders appear in both countries' rings; only the primary copy
    /// is drawn when rendering all borders. Of two regions' copies, it is
    /// the one in the region with the lower `min_zoom`.
    primary: bool = false,
    _pad: u5 = 0,
};

pub const Vertex = extern struct {
    /// Position on the unit sphere (see `lonLatToUnit`).
    pos: [3]f32,
    feature: u32,
};

/// A read-only view of a world file's sections.
pub const World = struct {
    groups: []const Group,
    features: []const Feature,
    parts: []const Part,
    rings: []const Ring,
    points: []const Point,
    edge_flags: []const EdgeFlags,
    vertices: []const Vertex,
    indices: []const u32,
    names: []const u8,

    pub fn parse(bytes: []align(4) const u8) error{InvalidWorldFile}!World {
        if (bytes.len < @sizeOf(Header)) return error.InvalidWorldFile;
        const header: *const Header = @ptrCast(bytes.ptr);
        if (!std.mem.eql(u8, &header.magic, &magic)) return error.InvalidWorldFile;

        var cursor = Cursor{ .bytes = bytes, .pos = @sizeOf(Header) };
        const world = World{
            .groups = try cursor.take(Group, header.num_groups),
            .features = try cursor.take(Feature, header.num_features),
            .parts = try cursor.take(Part, header.num_parts),
            .rings = try cursor.take(Ring, header.num_rings),
            .points = try cursor.take(Point, header.num_points),
            .edge_flags = try cursor.take(EdgeFlags, header.num_points),
            .vertices = try cursor.take(Vertex, header.num_vertices),
            .indices = try cursor.take(u32, header.num_indices),
            .names = try cursor.take(u8, header.names_len),
        };
        try world.validate();
        return world;
    }

    /// Whether everything in the file that refers to something else in it
    /// refers to what is there, so that the rest of the program can take
    /// a file that was parsed at its word.
    fn validate(world: World) error{InvalidWorldFile}!void {
        for (world.groups) |*group| {
            try world.validateText(group.name);
            if (kindNumber(&group.kind) >= @typeInfo(GroupKind).@"enum".fields.len) return error.InvalidWorldFile;
        }
        for (world.features) |*feature| {
            for ([_]Str{ feature.name, feature.endonym, feature.endonym_capitals, feature.type_name }) |text| try world.validateText(text);
            if (kindNumber(&feature.kind) >= @typeInfo(FeatureKind).@"enum".fields.len) return error.InvalidWorldFile;
            if (!within(feature.first_ring, feature.num_rings, world.rings.len)) return error.InvalidWorldFile;
        }
        for (world.parts) |part| {
            if (part.feature >= world.features.len or !within(part.first_index, part.num_indices, world.indices.len)) return error.InvalidWorldFile;
        }
        for (world.rings) |ring| {
            if (ring.num_points == 0 or !within(ring.first_point, ring.num_points, world.points.len)) return error.InvalidWorldFile;
        }
        for (world.vertices) |vertex| {
            if (vertex.feature >= world.features.len) return error.InvalidWorldFile;
        }
        for (world.indices) |index| {
            if (index >= world.vertices.len) return error.InvalidWorldFile;
        }
    }

    fn validateText(world: World, text: Str) error{InvalidWorldFile}!void {
        if (!within(text.off, text.len, world.names.len) or !std.unicode.utf8ValidateSlice(world.str(text))) return error.InvalidWorldFile;
    }

    pub fn str(world: World, s: Str) []const u8 {
        return world.names[s.off..][0..s.len];
    }
};

/// Whether `count` things from `first` on are among `len` of them.
fn within(first: u32, count: u32, len: usize) bool {
    return @as(u64, first) + count <= len;
}

/// A kind as the number that the file has, which need not be a kind.
fn kindNumber(kind: anytype) u32 {
    return @as(*const u32, @ptrCast(kind)).*;
}

const Cursor = struct {
    bytes: []align(4) const u8,
    pos: usize,

    fn take(cursor: *Cursor, comptime T: type, count: usize) error{InvalidWorldFile}![]const T {
        const size = count * @sizeOf(T);
        if (cursor.pos + size > cursor.bytes.len) return error.InvalidWorldFile;
        const section: []align(4) const u8 = @alignCast(cursor.bytes[cursor.pos..][0..size]);
        cursor.pos = std.mem.alignForward(usize, cursor.pos + size, 4);
        return @alignCast(std.mem.bytesAsSlice(T, section));
    }
};

/// Longitude/latitude in degrees to a point on the unit sphere.
/// +Y is the north pole; longitude 0 faces +Z and 90°E faces +X.
pub fn lonLatToUnit(lon_deg: f64, lat_deg: f64) [3]f64 {
    const lon = std.math.degreesToRadians(lon_deg);
    const lat = std.math.degreesToRadians(lat_deg);
    return .{ @cos(lat) * @sin(lon), @sin(lat), @cos(lat) * @cos(lon) };
}
