//! The places that can be searched for: finding one from what was typed,
//! and working out where on the globe it is.
//!
//! A place is a country, a sea or a lake from the world file, one of its
//! continents and oceans, a region (a state or province) from the regions
//! file, or a city.
//!
//! 1. Names are compared as search keys (`fold`): case folded, without
//!    diacritics, so that "cote d'ivoire" finds "Côte d'Ivoire".
//! 2. A name that starts with what was typed comes before one that has it
//!    at the start of a later word, and that before one that merely
//!    contains it (`find`).
//!    A country is also found by its initials ("UK", "USA"): all of them
//!    come before a name that starts with what was typed, the first few
//!    of them after.
//! 3. Where a place is (`extentOf`) is not simply the box around it:
//!    France's would reach to South America, for French Guiana. Instead
//!    its pieces are taken nearest first until they make up most of its
//!    area, and what is left over is left out.

const std = @import("std");
const wf = @import("worldfile.zig");
const math = @import("math.zig");
const picking = @import("picking.zig");
const unicode = @import("unicode.zig");
const Allocator = std.mem.Allocator;
const Vec3 = math.Vec3;

pub const Kind = enum {
    // In the order that otherwise equal matches are listed.
    country,
    continent,
    ocean,
    sea,
    lake,
    region,
    city,

    pub fn label(kind: Kind) []const u8 {
        return switch (kind) {
            .country => "Country",
            .continent => "Continent",
            .ocean => "Ocean",
            .sea => "Sea",
            .lake => "Lake",
            .region => "Region",
            .city => "City",
        };
    }
};

pub const Place = struct {
    /// In English.
    name: []const u8,
    /// A country's or region's name in the country's own language, or empty.
    endonym: []const u8 = "",
    kind: Kind,
    /// What a region or a city is and which country it is in, in English
    /// ("State, Mexico"); otherwise empty.
    caption: []const u8 = "",
    /// Where it is: in the world file, in the regions file, or a point on
    /// the unit sphere.
    source: union(enum) { feature: u32, group: u32, region: u32, point: Point },
    /// The names as they are compared (see `fold`).
    key: []const u8,
    endonym_key: []const u8 = "",
    /// A country's initials as a search key ("usa"), or empty (`initialsOf`).
    initials: []const u8 = "",

    pub const Point = struct {
        position: Vec3,
        /// The least web-map zoom level the city is drawn at.
        min_zoom: f32,
        /// The code of the country it is in, as `wf.Feature.codeText` gives it.
        country: []const u8,
    };

    /// What is written beside the name in the list of matches: the kind of
    /// place, and for a region or a city its country too.
    pub fn label(place: Place) []const u8 {
        return if (place.caption.len > 0) place.caption else place.kind.label();
    }
};

/// A city to be listed among the places.
pub const Town = struct {
    name: []const u8,
    position: Vec3,
    min_zoom: f32,
    /// Its country's code, as `wf.Feature.codeText` gives it.
    country: []const u8,
};

/// Every place in the world file, then the regions of the regions file (if
/// there is one), then `towns`. Regions and towns are listed in the order
/// they are given in, which is the order equally good matches among them
/// are listed in. The names point into the files and into `towns`; the rest
/// is allocated from `arena`.
pub fn list(arena: Allocator, world: wf.World, regions: ?wf.World, towns: []const Town) ![]const Place {
    var all: std.ArrayList(Place) = .empty;
    // Continents and oceans first: where an ocean is also one of the seas
    // it is made of ("Indian Ocean"), it is the whole ocean that is listed.
    for (world.groups, 0..) |group, index| {
        const name = world.str(group.name);
        try all.append(arena, .{
            .name = name,
            .kind = if (group.kind == .ocean) .ocean else .continent,
            .source = .{ .group = @intCast(index) },
            .key = try foldAlloc(arena, name),
        });
    }
    features: for (world.features, 0..) |feature, index| {
        const name = world.str(feature.name);
        if (name.len == 0) continue;
        const kind: Kind = switch (feature.kind) {
            .country => .country,
            .lake => .lake,
            .sea => if (picking.isOcean(world, feature)) .ocean else .sea,
            .region => continue, // those are in a file of their own
        };
        for (all.items) |listed| {
            if (listed.kind == kind and std.mem.eql(u8, listed.name, name)) continue :features;
        }
        const endonym = world.str(feature.endonym);
        try all.append(arena, .{
            .name = name,
            .endonym = endonym,
            .kind = kind,
            .source = .{ .feature = @intCast(index) },
            .key = try foldAlloc(arena, name),
            .endonym_key = try foldAlloc(arena, endonym),
            .initials = if (kind == .country) try initialsOf(arena, name) else "",
        });
    }
    if (regions) |file| for (file.features, 0..) |*feature, index| {
        const name = file.str(feature.name);
        if (feature.kind != .region or name.len == 0) continue;
        const type_name = file.str(feature.type_name);
        const endonym = file.str(feature.endonym);
        try all.append(arena, .{
            .name = name,
            .endonym = endonym,
            .kind = .region,
            .caption = try captionOf(arena, world, if (type_name.len > 0) type_name else "Region", feature.codeText()),
            .source = .{ .region = @intCast(index) },
            .key = try foldAlloc(arena, name),
            .endonym_key = try foldAlloc(arena, endonym),
        });
    };
    for (towns) |town| {
        try all.append(arena, .{
            .name = town.name,
            .kind = .city,
            .caption = try captionOf(arena, world, "City", town.country),
            .source = .{ .point = .{ .position = town.position, .min_zoom = town.min_zoom, .country = town.country } },
            .key = try foldAlloc(arena, town.name),
        });
    }
    return all.toOwnedSlice(arena);
}

/// "State, Mexico": what a place is and the English name of the country
/// with that code. Only what it is, if the map has no such country.
fn captionOf(arena: Allocator, world: wf.World, what: []const u8, code: []const u8) ![]const u8 {
    for (world.features) |*feature| {
        if (feature.kind != .country or !std.mem.eql(u8, feature.codeText(), code)) continue;
        return std.fmt.allocPrint(arena, "{s}, {s}", .{ what, world.str(feature.name) });
    }
    return what;
}

// ---------------------------------------------------------------------------
// Finding a place by name

/// Which places `find` may answer with.
pub const Wanted = struct {
    countries: bool = true,
    continents: bool = true,
    oceans: bool = true,
    seas: bool = true,
    lakes: bool = true,
    regions: bool = true,
    cities: bool = true,
    /// Whether a country's or region's name in the country's own
    /// language finds it too.
    endonyms: bool = true,

    fn kind(wanted: Wanted, of: Kind) bool {
        return switch (of) {
            .country => wanted.countries,
            .continent => wanted.continents,
            .ocean => wanted.oceans,
            .sea => wanted.seas,
            .lake => wanted.lakes,
            .region => wanted.regions,
            .city => wanted.cities,
        };
    }
};

pub const Match = struct {
    /// Index into the list of places.
    place: u32,
    /// How well the name fits what was typed; the best comes first.
    fit: Fit,
    /// It was the endonym that fitted, not the English name.
    by_endonym: bool = false,

    pub const Fit = enum { whole_name, all_initials, start_of_name, start_of_initials, start_of_a_word, inside_a_word };
};

/// The longest thing that can be typed, in bytes.
pub const longest_typed = 96;

/// The places whose names fit `typed`, best first: as many as `out` holds.
pub fn find(places: []const Place, typed: []const u8, wanted: Wanted, out: []Match) []Match {
    var buffer: [longest_typed]u8 = undefined;
    const key = fold(&buffer, typed[0..@min(typed.len, longest_typed)]);
    if (key.len == 0 or out.len == 0) return out[0..0];

    var count: usize = 0;
    for (places, 0..) |place, index| {
        if (!wanted.kind(place.kind)) continue;
        var best: ?Match = if (fitOf(place.key, key)) |fit| .{ .place = @intCast(index), .fit = fit } else null;
        if (key.len >= 2 and std.mem.startsWith(u8, place.initials, key)) {
            const fit: Match.Fit = if (place.initials.len == key.len) .all_initials else .start_of_initials;
            if (best == null or @intFromEnum(fit) < @intFromEnum(best.?.fit)) best = .{ .place = @intCast(index), .fit = fit };
        }
        if (wanted.endonyms) {
            if (fitOf(place.endonym_key, key)) |fit| {
                const better = best == null or @intFromEnum(fit) < @intFromEnum(best.?.fit);
                if (better) best = .{ .place = @intCast(index), .fit = fit, .by_endonym = true };
            }
        }
        const match = best orelse continue;

        // Put it in its place among the matches so far, pushing the worst
        // one off the end when the list is full.
        var at = count;
        while (at > 0 and comesBefore(places, match, out[at - 1])) at -= 1;
        if (at == out.len) continue;
        count = @min(count + 1, out.len);
        std.mem.copyBackwards(Match, out[at + 1 .. count], out[at .. count - 1]);
        out[at] = match;
    }
    return out[0..count];
}

/// How `typed` fits a name, both in their plain form; null if it does not.
fn fitOf(name: []const u8, typed: []const u8) ?Match.Fit {
    if (std.mem.startsWith(u8, name, typed)) return if (name.len == typed.len) .whole_name else .start_of_name;
    var found = false;
    var from: usize = 1;
    while (std.mem.indexOfPos(u8, name, from, typed)) |at| : (from = at + 1) {
        if (name[at - 1] == ' ') return .start_of_a_word;
        found = true;
    }
    return if (found) .inside_a_word else null;
}

/// The order matches are listed in: the better fit, then a name found in
/// English, then countries before seas, those before regions and those
/// before cities, then the shorter name; regions and cities in the order
/// they were given to `list`.
fn comesBefore(places: []const Place, a: Match, b: Match) bool {
    if (a.fit != b.fit) return @intFromEnum(a.fit) < @intFromEnum(b.fit);
    if (a.by_endonym != b.by_endonym) return b.by_endonym;
    const place_a = places[a.place];
    const place_b = places[b.place];
    if (place_a.kind != place_b.kind) return @intFromEnum(place_a.kind) < @intFromEnum(place_b.kind);
    if (place_a.kind == .region or place_a.kind == .city) return a.place < b.place;
    if (place_a.key.len != place_b.key.len) return place_a.key.len < place_b.key.len;
    return std.mem.lessThan(u8, place_a.key, place_b.key);
}

/// Folds a name into the form names are compared in (a search key): case
/// folded and decomposed by compatibility (NFKD, unicode.zig), nonspacing
/// marks removed, an apostrophe dropped, and every run of anything else
/// that is neither a letter nor a number turned into one space. So "cote
/// divoire" finds "Côte d'Ivoire", and "viet nam" finds "Việt Nam".
///
/// The result is cut short at the end of `buffer`. It can be longer than
/// `name`: a Hangul syllable of 3 bytes is three jamo of 3 bytes each.
pub fn fold(buffer: []u8, name: []const u8) []const u8 {
    var length: usize = 0;
    var gap = false; // something that separates words has been passed
    var code_points = std.unicode.Utf8View.initUnchecked(name).iterator();
    while (code_points.nextCodepoint()) |code_point| {
        var parts: [unicode.longest_decomposition]u21 = undefined;
        for (unicode.caseFoldNfkd(&parts, code_point)) |part| {
            const plain = unstroked(part);
            if (plain == '\'' or plain == 0x2019) continue; // the apostrophe, straight or curly
            const category = unicode.categoryOf(plain);
            switch (category.major()) {
                .letter, .number => {},
                .mark => if (category == .Mc) {} else continue,
                .punctuation, .symbol, .separator, .other => {
                    gap = true;
                    continue;
                },
            }
            var encoded: [4]u8 = undefined;
            const encoded_length = std.unicode.utf8Encode(plain, &encoded) catch continue;
            const space: usize = if (gap and length > 0) 1 else 0;
            if (length + space + encoded_length > buffer.len) return buffer[0..length];
            if (space == 1) {
                buffer[length] = ' ';
                length += 1;
            }
            gap = false;
            @memcpy(buffer[length..][0..encoded_length], encoded[0..encoded_length]);
            length += encoded_length;
        }
    }
    return buffer[0..length];
}

/// The initials of an English name of several words, as a search key:
/// "usa" for "United States of America". The words that count are the ones
/// written with a capital. Empty for a name of one such word.
fn initialsOf(arena: Allocator, name: []const u8) ![]const u8 {
    var initials: std.ArrayList(u8) = .empty;
    var words = std.mem.tokenizeAny(u8, name, " -");
    while (words.next()) |word| {
        if (std.ascii.isUpper(word[0])) try initials.append(arena, std.ascii.toLower(word[0]));
    }
    return if (initials.items.len >= 2) initials.items else "";
}

fn foldAlloc(arena: Allocator, name: []const u8) ![]const u8 {
    var buffer: [3 * longest_typed]u8 = undefined;
    return arena.dupe(u8, fold(&buffer, name));
}

/// Latin letters written with a stroke, and ligatures, have no
/// decomposition mapping in the Unicode Character Database: ø is not o
/// with a combining stroke. They are given their base here. `code_point`
/// is case folded already.
fn unstroked(code_point: u21) u21 {
    return switch (code_point) {
        0xE6 => 'a', // æ
        0xF0, 0x111 => 'd', // ð, đ
        0xF8, 0x153 => 'o', // ø, œ
        0xFE, 0x167 => 't', // þ, ŧ
        0x127 => 'h', // ħ
        0x131 => 'i', // ı, the Turkish dotless i
        0x138 => 'k', // ĸ
        0x142 => 'l', // ł
        0x14B => 'n', // ŋ
        else => code_point,
    };
}

// ---------------------------------------------------------------------------
// Where a place is

pub const Extent = struct {
    /// The middle of the place, as a point on the unit sphere.
    centre: Vec3,
    /// The points of its outline, on the unit sphere. The caller frees them.
    points: []const Vec3,
};

/// One island of a country, one country of a continent: a closed outline.
const Piece = struct {
    first_point: usize,
    num_points: usize,
    /// Points out through the middle of the piece, and is as long as the
    /// piece is big.
    area: Vec3,
    /// The angle from the middle of the whole place to the piece's furthest point.
    reach: f64 = 0,

    fn nearerFirst(_: void, a: Piece, b: Piece) bool {
        return a.reach < b.reach;
    }
};

/// Which part of a ring belongs to the place. A country that lies in two
/// continents (Russia) is cut between them along a meridian.
const Side = union(enum) { all, west_of: f32, east_of: f32 };

/// Where a place is: its middle, and the outline points a view of it
/// should hold. `coverage` is the share of its area that has to be among
/// them; see `gather`. `world` is the file the place is from: the regions
/// file for a region.
pub fn extentOf(gpa: Allocator, world: wf.World, place: Place, coverage: f64) !Extent {
    var points: std.ArrayList(Vec3) = .empty;
    defer points.deinit(gpa);
    var pieces: std.ArrayList(Piece) = .empty;
    defer pieces.deinit(gpa);

    switch (place.source) {
        .feature, .region => |index| {
            const feature = world.features[index];
            for (world.rings[feature.first_ring..][0..feature.num_rings]) |ring| {
                try addPiece(gpa, &points, &pieces, world, ring, .all);
            }
        },
        .group => |group| for (world.features) |feature| {
            const is_cut = !std.math.isNan(feature.split_lon);
            for (world.rings[feature.first_ring..][0..feature.num_rings]) |ring| {
                if (ring.group == group) try addPiece(gpa, &points, &pieces, world, ring, if (is_cut) .{ .west_of = feature.split_lon } else .all);
                if (is_cut and feature.split_group == group) try addPiece(gpa, &points, &pieces, world, ring, .{ .east_of = feature.split_lon });
            }
        },
        .point => |point| return .{ .centre = point.position, .points = try gpa.dupe(Vec3, &.{point.position}) },
    }
    if (pieces.items.len == 0) return error.NothingThere;
    return gather(gpa, pieces.items, points.items, coverage);
}

fn addPiece(gpa: Allocator, points: *std.ArrayList(Vec3), pieces: *std.ArrayList(Piece), world: wf.World, ring: wf.Ring, side: Side) !void {
    const first_point = points.items.len;
    for (world.points[ring.first_point..][0..ring.num_points]) |point| {
        const belongs = switch (side) {
            .all => true,
            .west_of => |lon| !(point.lon > lon),
            .east_of => |lon| point.lon > lon,
        };
        if (belongs) try points.append(gpa, wf.lonLatToUnit(point.lon, point.lat));
    }
    const outline = points.items[first_point..];
    if (outline.len < 3) {
        points.shrinkRetainingCapacity(first_point);
        return;
    }
    try pieces.append(gpa, .{ .first_point = first_point, .num_points = outline.len, .area = areaOf(outline) });
}

/// The area inside an outline on the unit sphere, as a vector that points
/// out through the middle of it. (See `math.sliver`. Which way round the
/// outline runs decides whether the sum points out of the globe or into
/// it; the plain average of the points knows which is out.)
fn areaOf(outline: []const Vec3) Vec3 {
    var area: Vec3 = .{ 0, 0, 0 };
    var sum: Vec3 = .{ 0, 0, 0 };
    var previous = outline[outline.len - 1];
    for (outline) |current| {
        area += math.sliver(previous, current);
        sum += current;
        previous = current;
    }
    return if (math.dot(area, sum) < 0) math.scale(area, -1) else area;
}

/// Chooses the pieces that stand for the whole place: those nearest its
/// middle, taken until they make up `coverage` of its area. A country's
/// far-off islands and territories are left out that way, while a country
/// that is all islands keeps the lot.
///
/// Reorders `pieces`. The result's points are newly allocated.
fn gather(gpa: Allocator, pieces: []Piece, points: []const Vec3, coverage: f64) !Extent {
    var total: Vec3 = .{ 0, 0, 0 };
    var total_area: f64 = 0;
    for (pieces) |piece| {
        total += piece.area;
        total_area += math.length(piece.area);
    }
    const middle = directionOf(total, points[0]);

    for (pieces) |*piece| {
        var nearest_cosine: f64 = 1;
        for (points[piece.first_point..][0..piece.num_points]) |point| nearest_cosine = @min(nearest_cosine, math.dot(point, middle));
        piece.reach = std.math.acos(std.math.clamp(nearest_cosine, -1, 1));
    }
    std.mem.sort(Piece, pieces, {}, Piece.nearerFirst);

    var kept: usize = 0;
    var kept_area: f64 = 0;
    var kept_total: Vec3 = .{ 0, 0, 0 };
    var kept_points: usize = 0;
    while (kept < pieces.len and (kept == 0 or kept_area < coverage * total_area)) : (kept += 1) {
        kept_area += math.length(pieces[kept].area);
        kept_total += pieces[kept].area;
        kept_points += pieces[kept].num_points;
    }

    const result = try gpa.alloc(Vec3, kept_points);
    var filled: usize = 0;
    for (pieces[0..kept]) |piece| {
        @memcpy(result[filled..][0..piece.num_points], points[piece.first_point..][0..piece.num_points]);
        filled += piece.num_points;
    }
    return .{ .centre = directionOf(kept_total, middle), .points = result };
}

/// The direction of a vector, or `otherwise` if it is too short to have one.
fn directionOf(v: Vec3, otherwise: Vec3) Vec3 {
    return if (math.length(v) > 1e-12) math.normalize(v) else otherwise;
}

// ---------------------------------------------------------------------------

const testing = std.testing;

test "names are compared without capitals, accents or punctuation" {
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("cote divoire", fold(&buffer, "Côte d'Ivoire"));
    try testing.expectEqualStrings("turkiye", fold(&buffer, "TÜRKİYE"));
    try testing.expectEqualStrings("guinea bissau", fold(&buffer, " Guinea-Bissau "));
    try testing.expectEqualStrings("st helena bay", fold(&buffer, "St. Helena Bay"));
    try testing.expectEqualStrings("cesko", fold(&buffer, "Česko"));
    try testing.expectEqualStrings("日本", fold(&buffer, "日本"));
    try testing.expectEqualStrings("россия", fold(&buffer, "Россия"));
    try testing.expectEqualStrings("ελλαδα", fold(&buffer, "Ελλάδα"));
    try testing.expectEqualStrings("viet nam", fold(&buffer, "Việt Nam"));
    try testing.expectEqualStrings("azərbaycan", fold(&buffer, "Azərbaycan"));
    try testing.expectEqualStrings("kobenhavn", fold(&buffer, "København"));
    try testing.expectEqualStrings("\u{1112}\u{1161}\u{11AB}", fold(&buffer, "한"));
    try testing.expectEqualStrings("भारत", fold(&buffer, "भारत"));
    try testing.expectEqualStrings("new zealand", fold(&buffer, "Ｎｅｗ　Ｚｅａｌａｎｄ"));
    try testing.expectEqualStrings("", fold(&buffer, " - "));
}

fn testPlaces(arena: Allocator) ![]const Place {
    const names = [_]struct { []const u8, []const u8, Kind }{
        .{ "Germany", "Deutschland", .country },
        .{ "Georgia", "საქართველო", .country },
        .{ "Japan", "日本", .country },
        .{ "Russia", "Россия", .country },
        .{ "South Georgia", "", .country },
        .{ "Niger", "", .country },
        .{ "Nigeria", "", .country },
        .{ "Gulf of Niger", "", .sea },
        .{ "Lake Geneva", "", .lake },
        .{ "Turkey", "Türkiye", .country },
        .{ "Algeria", "", .country },
    };
    const places = try arena.alloc(Place, names.len);
    for (names, places) |from, *place| {
        place.* = .{
            .name = from[0],
            .endonym = from[1],
            .kind = from[2],
            .source = .{ .feature = 0 },
            .key = try foldAlloc(arena, from[0]),
            .endonym_key = try foldAlloc(arena, from[1]),
        };
    }
    return places;
}

fn expectFound(typed: []const u8, wanted: Wanted, expected: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const places = try testPlaces(arena.allocator());
    var matches: [4]Match = undefined;
    const found = find(places, typed, wanted, &matches);
    try testing.expectEqual(expected.len, found.len);
    for (expected, found) |name, match| try testing.expectEqualStrings(name, places[match.place].name);
}

test "the best fitting names come first" {
    // The whole name, then the start of a name, then the start of a later
    // word; countries before seas.
    try expectFound("niger", .{}, &.{ "Niger", "Nigeria", "Gulf of Niger" });
    try expectFound("GE", .{}, &.{ "Georgia", "Germany", "South Georgia", "Lake Geneva" });
    // Inside a word comes last, and only as many are given as there is room for.
    try expectFound("eria", .{}, &.{ "Algeria", "Nigeria" });
    try expectFound("g", .{}, &.{ "Georgia", "Germany", "Gulf of Niger", "South Georgia" });
    try expectFound("zz", .{}, &.{});
    try expectFound("  ", .{}, &.{});
}

test "a country's initials are those of its capitalised words" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualStrings("usa", try initialsOf(arena.allocator(), "United States of America"));
    try testing.expectEqualStrings("drc", try initialsOf(arena.allocator(), "Democratic Republic of the Congo"));
    try testing.expectEqualStrings("gb", try initialsOf(arena.allocator(), "Guinea-Bissau"));
    try testing.expectEqualStrings("", try initialsOf(arena.allocator(), "Ukraine"));
}

test "a country is found by its own name for itself, if that is wanted" {
    try expectFound("deutsch", .{}, &.{"Germany"});
    try expectFound("turkiye", .{}, &.{"Turkey"});
    try expectFound("日", .{}, &.{"Japan"});
    try expectFound("росс", .{}, &.{"Russia"});
    try expectFound("deutsch", .{ .endonyms = false }, &.{});
    try expectFound("niger", .{ .countries = false }, &.{"Gulf of Niger"});

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const places = try testPlaces(arena.allocator());
    var matches: [4]Match = undefined;
    try testing.expect(find(places, "deutsch", .{}, &matches)[0].by_endonym);
    try testing.expect(!find(places, "germ", .{}, &matches)[0].by_endonym);
}

/// A square outline `size` degrees across, centred on a longitude and latitude.
fn testSquare(points: *std.ArrayList(Vec3), pieces: *std.ArrayList(Piece), lon: f64, lat: f64, size: f64) !void {
    const first_point = points.items.len;
    const half = size / 2;
    for ([_][2]f64{ .{ -half, -half }, .{ half, -half }, .{ half, half }, .{ -half, half } }) |corner| {
        try points.append(testing.allocator, wf.lonLatToUnit(lon + corner[0], lat + corner[1]));
    }
    try pieces.append(testing.allocator, .{ .first_point = first_point, .num_points = 4, .area = areaOf(points.items[first_point..]) });
}

test "a far-off piece that is a small part of a place is left out of its extent" {
    var points: std.ArrayList(Vec3) = .empty;
    defer points.deinit(testing.allocator);
    var pieces: std.ArrayList(Piece) = .empty;
    defer pieces.deinit(testing.allocator);
    // A mainland, an island just off it and a territory a long way away.
    try testSquare(&points, &pieces, 60, 0, 4);
    try testSquare(&points, &pieces, 10, 20, 10);
    try testSquare(&points, &pieces, 17, 20, 1);

    const most = try gather(testing.allocator, pieces.items, points.items, 0.8);
    defer testing.allocator.free(most.points);
    try testing.expectEqual(8, most.points.len);
    const mainland = wf.lonLatToUnit(10, 20);
    try testing.expect(math.dot(most.centre, mainland) > @cos(std.math.degreesToRadians(1.0)));

    // Asked for all of it, the territory is in, and pulls the middle its way.
    const all = try gather(testing.allocator, pieces.items, points.items, 1);
    defer testing.allocator.free(all.points);
    try testing.expectEqual(12, all.points.len);
    try testing.expect(math.dot(all.centre, mainland) < @cos(std.math.degreesToRadians(5.0)));
}

test "two halves of a place are both in its extent" {
    var points: std.ArrayList(Vec3) = .empty;
    defer points.deinit(testing.allocator);
    var pieces: std.ArrayList(Piece) = .empty;
    defer pieces.deinit(testing.allocator);
    // Either side of the line where east meets west.
    try testSquare(&points, &pieces, 176, -40, 5);
    try testSquare(&points, &pieces, -177, -40, 5);

    const extent = try gather(testing.allocator, pieces.items, points.items, 0.8);
    defer testing.allocator.free(extent.points);
    try testing.expectEqual(8, extent.points.len);
    const between = wf.lonLatToUnit(179.5, -40);
    try testing.expect(math.dot(extent.centre, between) > @cos(std.math.degreesToRadians(1.0)));
}

test "every place in the map file has somewhere to go" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const bytes = std.Io.Dir.cwd().readFileAllocOptions(testing.io, "assets/world_50m.bin", arena, .unlimited, .of(u32), null) catch return error.SkipZigTest;
    const world = try wf.World.parse(bytes);
    const places = try list(arena, world, null, &.{});
    try testing.expect(places.len > 200);

    for (places) |place| {
        const extent = try extentOf(testing.allocator, world, place, 0.8);
        defer testing.allocator.free(extent.points);
        try testing.expect(extent.points.len >= 3);
        try testing.expectApproxEqAbs(@as(f64, 1), math.length(extent.centre), 1e-9);
    }

    // France is where France is, for all that French Guiana is part of it;
    // the United States is the forty-eight states.
    const expected = [_]struct { name: []const u8, lon: f64, lat: f64, within: f64 }{
        .{ .name = "France", .lon = 2.5, .lat = 46.5, .within = 2 },
        .{ .name = "United States of America", .lon = -98, .lat = 39.5, .within = 4 },
        .{ .name = "Indonesia", .lon = 117, .lat = -2, .within = 6 },
        .{ .name = "Fiji", .lon = 178.5, .lat = -17.5, .within = 2 },
        .{ .name = "Asia", .lon = 90, .lat = 45, .within = 15 },
    };
    for (expected) |want| {
        var matches: [1]Match = undefined;
        const found = find(places, want.name, .{}, &matches);
        try testing.expectEqual(1, found.len);
        const place = places[found[0].place];
        try testing.expectEqualStrings(want.name, place.name);
        const extent = try extentOf(testing.allocator, world, place, 0.8);
        defer testing.allocator.free(extent.points);
        const off = std.math.radiansToDegrees(std.math.acos(std.math.clamp(math.dot(extent.centre, wf.lonLatToUnit(want.lon, want.lat)), -1, 1)));
        if (off > want.within) {
            std.debug.print("{s} is {d:.1} degrees from where it was expected\n", .{ want.name, off });
            return error.TestUnexpectedResult;
        }
    }
}

test "a city is found, after a country of the same fit, and knows its country" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const bytes = std.Io.Dir.cwd().readFileAllocOptions(testing.io, "assets/world_50m.bin", arena, .unlimited, .of(u32), null) catch return error.SkipZigTest;
    const world = try wf.World.parse(bytes);
    const places = try list(arena, world, null, &.{
        .{ .name = "Kyiv", .position = wf.lonLatToUnit(30.5, 50.4), .min_zoom = 3.7, .country = "UKR" },
        .{ .name = "Mexico City", .position = wf.lonLatToUnit(-99.1, 19.4), .min_zoom = 2, .country = "MEX" },
        .{ .name = "Mexicali", .position = wf.lonLatToUnit(-115.5, 32.6), .min_zoom = 5, .country = "MEX" },
    });

    var buffer: [4]Match = undefined;
    const kyiv = find(places, "kyiv", .{}, &buffer);
    try testing.expectEqual(1, kyiv.len);
    try testing.expectEqual(Kind.city, places[kyiv[0].place].kind);
    try testing.expectEqualStrings("City, Ukraine", places[kyiv[0].place].label());

    // The country, then the cities in the order they were given, then a
    // name that has what was typed in a later word.
    const mexic = find(places, "mexic", .{}, &buffer);
    try testing.expectEqual(4, mexic.len);
    try testing.expectEqualStrings("Mexico", places[mexic[0].place].name);
    try testing.expectEqualStrings("Mexico City", places[mexic[1].place].name);
    try testing.expectEqualStrings("Mexicali", places[mexic[2].place].name);
    try testing.expectEqualStrings("Gulf of Mexico", places[mexic[3].place].name);

    try testing.expectEqual(0, find(places, "kyiv", .{ .cities = false }, &buffer).len);
}

test "a region is found, and knows its country" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const world_bytes = std.Io.Dir.cwd().readFileAllocOptions(testing.io, "assets/world_50m.bin", arena, .unlimited, .of(u32), null) catch return error.SkipZigTest;
    const region_bytes = std.Io.Dir.cwd().readFileAllocOptions(testing.io, "assets/regions.bin", arena, .unlimited, .of(u32), null) catch return error.SkipZigTest;
    const regions = try wf.World.parse(region_bytes);
    const places = try list(arena, try wf.World.parse(world_bytes), regions, &.{});

    var buffer: [4]Match = undefined;
    const bavaria = find(places, "bavaria", .{}, &buffer);
    try testing.expectEqual(1, bavaria.len);
    const place = places[bavaria[0].place];
    try testing.expectEqual(Kind.region, place.kind);
    try testing.expectEqualStrings("State, Germany", place.label());
    try testing.expectEqualStrings("DEU", regions.features[place.source.region].codeText());

    // By its endonym too, if that is wanted.
    const bayern = find(places, "bayern", .{}, &buffer);
    try testing.expectEqual(1, bayern.len);
    try testing.expect(bayern[0].by_endonym);
    try testing.expectEqual(bavaria[0].place, bayern[0].place);
    try testing.expectEqual(0, find(places, "bayern", .{ .endonyms = false }, &buffer).len);

    // A country comes before a region of the same fit.
    const georgia = find(places, "georgia", .{}, &buffer);
    try testing.expect(georgia.len >= 2);
    try testing.expectEqual(Kind.country, places[georgia[0].place].kind);
    try testing.expectEqual(Kind.region, places[georgia[1].place].kind);

    try testing.expectEqual(0, find(places, "bavaria", .{ .regions = false }, &buffer).len);
}
