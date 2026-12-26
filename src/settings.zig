//! Everything the settings menu can change, and keeping it in a file.
//!
//! The file is JSON with the same shape as the `Settings` struct. A setting
//! missing from the file takes the default written here, and anything in
//! the file that this version doesn't know is ignored, so settings can be
//! added and removed without breaking older files.
//!
//! To add a setting: give it a field and a default here, a control in
//! menu.zig, and use the value wherever it applies.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const file_name = "settings.json";

/// The two ends of a slider whose ends can be moved.
pub const Range = struct {
    min: f64,
    max: f64,
};

pub const Settings = struct {
    render: Render = .{},
    names: Names = .{},
    filter: Filter = .{},
    search: Search = .{},
    config: Config = .{},
    /// Where the camera was when the app last closed.
    last_view: View = .{},

    /// How the globe is drawn. The numbers are multipliers: 1 is "as designed".
    /// (They are f64 only so that 0.85 is written to the file as 0.85.)
    pub const Render = struct {
        brightness: f64 = 0.85,
        color_strength: f64 = 1.0,
        country_colors: bool = true,
        borders: bool = true,
        border_width: f64 = 1.0,
        /// Light the terrain from the height map (assets/heights.png): one
        /// light shines on the raised land and the sunken sea floor, which
        /// shows the slopes of the mountains in detail and makes them cast
        /// shadows. When off, the map is in flat colours.
        terrain_lighting: bool = true,
        /// Where the lamp is (see lamp.zig): a direction out from the
        /// globe's centre as the camera sees it (x toward the right of the
        /// screen, y toward the top, z toward the camera), and its height
        /// above the globe's surface in globe radii.
        lamp_direction: [3]f64 = .{ -0.5, 0.5, 0.7071 },
        lamp_height: f64 = 10,
        /// How strong the light and shade are: 0 leaves the map in flat
        /// colours, 1 leaves whatever the lamp does not reach black. (The
        /// rest of the light is ambient light, which comes from everywhere
        /// and so reaches into the shadows.)
        lighting_intensity: f64 = 0.5,
        /// How many times taller than life the land stands out from the
        /// globe, and how many times deeper the sea floor is sunk into it;
        /// 0 leaves that part of the globe perfectly smooth.
        land_height: f64 = 25,
        /// Show the sea floor: sunk, and lit like the land. When off,
        /// the sea is plain flat water.
        sea_floor: bool = true,
        sea_depth: f64 = 25,
        /// Draw the sunken sea floor as a mesh, like the land. When off, it
        /// is found per pixel instead (finer, but rougher at steep faces).
        sea_mesh: bool = true,
        /// The ends of the sliders for the two exaggerations above, which
        /// the menu lets you move.
        land_height_range: Range = .{ .min = 0, .max = 50 },
        sea_depth_range: Range = .{ .min = 0, .max = 50 },
        /// How visible the latitude/longitude grid is; 0 hides it.
        grid: f64 = 0.5,
        /// The haze at the globe's edge and the glow around it.
        glow: f64 = 0.5,
        /// An image wrapped around the globe in place of the plain sea; empty for none.
        map_image: []const u8 = "",
    };

    /// The country names written on the map; labels.zig explains how each
    /// one is fitted to its country.
    pub const Names = struct {
        show: bool = true,
        /// One of the fonts that fonts.zig finds, by name.
        font: []const u8 = "NotoSans-Medium",
        capitals: bool = true,
        /// Write each country's endonym (its name in its own language:
        /// "日本" for Japan) wherever the fonts have the glyphs for it.
        endonyms: bool = false,
        /// How opaque the glyphs are, and how opaque the halo under them
        /// (a soft patch of the country's own colour, which covers the
        /// shading of the mountains there).
        strength: f64 = 0.8,
        halo: f64 = 0.7,
        /// Names whose cap height would be less than this many
        /// pixels are left out until you zoom in.
        smallest: f64 = 9,
        /// Lay the names on the terrain itself, so that they follow every
        /// rise and are hidden by mountains in front of them. When off,
        /// they lie on a smoothed version of it and are drawn over everything.
        drape: bool = false,

        /// How much the baseline (the path through the country's medial
        /// axis that its name is written along) is smoothed: the distance
        /// over which each of its points is averaged with its neighbours,
        /// as a share of the path's length.
        smoothing: f64 = 0.12,
        /// How far the baseline's ends, which run out into the country's
        /// corners, are cut back before the line is carried straight on to
        /// the border: up to this many times the country's width at the
        /// cut. 0 leaves the ends as they are.
        end_trim: f64 = 1.5,
        /// The most a baseline may change direction from one end of a name
        /// to the other, in degrees: altogether, and for each gap between
        /// the name's grapheme clusters (so "MALI", with three gaps, may turn three
        /// times the second figure).
        max_turn: f64 = 45,
        max_turn_per_cluster: f64 = 10,
        /// The steepest a name may be tilted away from level (along the
        /// parallel of latitude), in degrees. 90 allows any direction.
        max_tilt: f64 = 90,
        /// Where the baseline bends, a name's bounds may be no taller than
        /// this many times the radius of the bend. Less keeps tall glyphs
        /// off tight bends, where they would be squeezed on the inside and
        /// stretched on the outside.
        bend_limit: f64 = 0.5,
        /// How far the text bounds may cross the border, as a share of the
        /// radius of the largest circle that fits inside the country.
        overlap: f64 = 0.1,
        /// The share of the text bounds' height that is left empty.
        margin: f64 = 0.35,
        /// The greatest cap height, as a share of the diameter of
        /// the largest circle that fits inside the country.
        tallest: f64 = 0.3,
        /// How much a long name counts for against a tall one when the
        /// text bounds are chosen: at 0 the cap height is as great as it
        /// can be, wherever that is; at 1 the name spans as much of the
        /// baseline as it can, however small that makes it.
        span_weight: f64 = 0.5,
        /// The most tracking (space added between two grapheme clusters)
        /// to make a name span its text bounds, in cap heights. 0 adds
        /// none.
        max_tracking: f64 = 1.5,
        /// The most lines a name may be broken into (line_breaks.zig). 1
        /// keeps every name on one line.
        max_lines: f64 = 3,
        /// A name is set in the number of lines that scores best
        /// (`span_weight`), each line after the first dividing its score
        /// by 1 plus this. At an even span weight the score goes with the
        /// cap height, so 0.2 adds a line only where that makes the
        /// glyphs a fifth taller. 0 breaks a name wherever that scores at
        /// all better.
        line_break_penalty: f64 = 0.2,
        /// The clear space between two lines of a name, in cap heights.
        line_gap: f64 = 0.35,
        /// The steepest a name of several lines may be tilted away from
        /// level, in degrees (and never steeper than `max_tilt`).
        max_block_tilt: f64 = 30,
        /// Draw the medial axes, baselines and text bounds themselves, to
        /// see what the settings above are doing.
        show_fit: bool = false,

        pub fn sameAs(a: Names, b: Names) bool {
            inline for (@typeInfo(Names).@"struct".fields) |field| {
                const ours = @field(a, field.name);
                const theirs = @field(b, field.name);
                const same = if (field.type == []const u8) std.mem.eql(u8, ours, theirs) else ours == theirs;
                if (!same) return false;
            }
            return true;
        }
    };

    /// What the cursor names.
    pub const Filter = struct {
        name_tag: bool = true,
        countries: bool = true,
        seas: bool = true,
        oceans: bool = true,
        lakes: bool = true,
        /// The name tag's second line: a country's continent, a sea's ocean.
        second_line: bool = true,
    };

    /// Looking a place up by name, and the flight the camera makes to it
    /// (places.zig and flight.zig).
    pub const Search = struct {
        /// Seconds the camera takes to reach the place. 0 jumps there.
        flight_time: f64 = 1.5,
        /// How high the camera climbs on the way, as a share of the
        /// distance it covers over the ground: at 0.5, a flight a quarter
        /// of the way round the globe climbs to 0.5 x pi/2 globe radii, if
        /// it is not that high already. 0 never climbs.
        climb: f64 = 0.5,
        /// What becomes of the zoom.
        zoom: Zoom = .fit,
        /// A place fitted to the window fills this much of it, across or
        /// down, whichever it reaches first.
        fill: f64 = 0.7,
        /// How much of a place has to be in view, by area. The pieces
        /// nearest its middle are taken until they make up this share, and
        /// the rest are left out: Hawaii and Alaska, French Guiana.
        coverage: f64 = 0.8,
        /// The lowest and highest a fitted place puts the camera, in globe
        /// radii above the surface.
        min_altitude: f64 = 0.05,
        max_altitude: f64 = 3.5,

        /// What can be found.
        countries: bool = true,
        seas: bool = true,
        oceans: bool = true,
        lakes: bool = true,
        continents: bool = true,
        /// Whether a country is also found by its name in its own language.
        endonyms: bool = true,
        /// The most matches listed under the search box.
        most_matches: f64 = 8,

        pub const Zoom = enum {
            /// Go to the altitude the place fits the window at.
            fit,
            /// Stay at this altitude unless the place does not fit; then rise until it does.
            out_if_needed,
            /// Stay at this altitude.
            keep,
        };
    };

    pub const Config = struct {
        zoom_speed: f64 = 1.0,
        /// Whether the globe keeps turning when let go mid-drag.
        spin: bool = true,
        /// Whether to start at `last_view` rather than the standard view.
        remember_view: bool = true,
        /// Whether to show frames per second in the top-right corner.
        show_fps: bool = false,
    };

    pub const View = struct {
        lon_degrees: f64 = 0,
        lat_degrees: f64 = 0,
        /// Height above the surface, in globe radii.
        altitude: f64 = 3,
    };
};

/// Reads settings from a file. A missing or unreadable file gives the
/// defaults. Text in the result (such as `map_image`) is allocated from
/// `arena` and lives as long as it does.
pub fn load(io: std.Io, arena: Allocator, path: []const u8) Settings {
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 20)) catch return .{};
    return parse(arena, bytes) catch |err| {
        std.log.warn("ignoring {s}: {s}", .{ path, @errorName(err) });
        return .{};
    };
}

/// Settings that used to be saved under another name, old name first, so
/// that a file from before still gives them.
const renamed = [_][2][]const u8{
    .{ "\"max_turn_per_letter\"", "\"max_turn_per_cluster\"" },
    .{ "\"max_spacing\"", "\"max_tracking\"" },
};

fn parse(arena: Allocator, json: []const u8) !Settings {
    var current = json;
    for (renamed) |names| current = try std.mem.replaceOwned(u8, arena, current, names[0], names[1]);
    return std.json.parseFromSliceLeaky(Settings, arena, current, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    });
}

pub fn save(io: std.Io, gpa: Allocator, path: []const u8, settings: Settings) !void {
    const json = try std.json.Stringify.valueAlloc(gpa, settings, .{ .whitespace = .indent_2 });
    defer gpa.free(json);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = json });
}

test "settings survive a round trip through JSON, and gaps take defaults" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var settings: Settings = .{};
    settings.render.brightness = 0.6;
    settings.filter.lakes = false;
    settings.names.smoothing = 0.2;
    settings.render.map_image = "C:\\maps\\world.jpg";
    const json = try std.json.Stringify.valueAlloc(arena, settings, .{});
    const back = try std.json.parseFromSliceLeaky(Settings, arena, json, .{});
    try std.testing.expectEqual(@as(f64, 0.6), back.render.brightness);
    try std.testing.expect(!back.filter.lakes);
    try std.testing.expectEqual(@as(f64, 0.2), back.names.smoothing);
    try std.testing.expect(back.names.sameAs(settings.names));
    try std.testing.expect(!back.names.sameAs(.{}));
    try std.testing.expectEqualStrings("C:\\maps\\world.jpg", back.render.map_image);

    const partial = try parse(arena, "{\"render\":{\"grid\":0},\"gone\":1,\"names\":{\"max_turn_per_letter\":15,\"max_spacing\":2}}");
    // Settings saved under their old names are still read.
    try std.testing.expectEqual(@as(f64, 15), partial.names.max_turn_per_cluster);
    try std.testing.expectEqual(@as(f64, 2), partial.names.max_tracking);
    try std.testing.expectEqual(@as(f64, 0), partial.render.grid);
    try std.testing.expectEqual((Settings.Render{}).brightness, partial.render.brightness);
    try std.testing.expect(partial.filter.countries);
}
