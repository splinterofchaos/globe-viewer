//! Everything the settings menu can change, and keeping it in a file.
//!
//! The file is JSON with the same shape as the `Settings` struct. A setting
//! missing from the file takes its packaged value (default_settings.json,
//! which is built in), one missing from that too takes the value written
//! here, and anything in the file that this version doesn't know is
//! ignored, so settings can be added and removed without breaking older
//! files.
//!
//! To add a setting: give it a field and a default here, a control in
//! menu.zig, and use the value wherever it applies.
//!
//! The packaged values are what a build with no settings file starts
//! from: a release on someone else's computer, and a build in another
//! checkout.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const file_name = "settings.json";

pub const Settings = struct {
    render: Render = .{},
    names: Names = .{},
    regions: Regions = .{},
    cities: Cities = .{},
    graticule: Graticule = .{},
    cursor: Cursor = .{},
    tooltip: Tooltip = .{},
    search: Search = .{},
    startup: Startup = .{},
    config: Config = .{},
    panels: Panels = .{},
    /// Where the camera was when the app last closed.
    last_view: View = .{},
    /// The code of the country that was entered when the app last closed
    /// (`wf.Feature.code`, without its padding), or "" if none was.
    last_entered: []const u8 = "",

    /// How the globe is drawn. The numbers are multipliers: 1 is "as designed".
    /// (They are f64 only so that 0.85 is written to the file as 0.85.)
    pub const Render = struct {
        brightness: f64 = 0.95,
        color_strength: f64 = 1.1,
        /// What the globe is covered with, between a picture of the Earth
        /// from space (0: satellite_file.zig) and the political map (1).
        /// Between the two the countries' colours, and an entered
        /// country's regions', are washed over the picture that strongly.
        political: f64 = 1,
        borders: bool = true,
        border_width: f64 = 1.39,
        /// Light the terrain from the height map (assets/heights.bin): one
        /// light shines on the raised land and the sunken sea floor, which
        /// shows the slopes of the mountains in detail and makes them cast
        /// shadows. When off, the map is in flat colours.
        terrain_lighting: bool = true,
        /// Where the lamp is (see lamp.zig): a direction out from the
        /// globe's centre as the camera sees it (x toward the right of the
        /// screen, y toward the top, z toward the camera), and its height
        /// above the globe's surface in globe radii.
        lamp_direction: [3]f64 = .{ 0.5400, 0.2485, 0.8041 },
        lamp_height: f64 = 3.01,
        /// The colour of the lamp's light (red, green and blue as sRGB, 0
        /// to 1): a warm white. Null for white.
        lamp_color: ?[3]f64 = .{ 0.925, 0.817, 0.725 },
        /// The highlight that the globe's varnish mirrors the lamp in: how
        /// strong it is (0 for a matt globe), and the exponent of its
        /// Blinn-Phong lobe: the higher, the smaller and sharper.
        specular_strength: f64 = 1.31,
        specular_exponent: f64 = 36,
        /// The strengths of the three lights. Ground that all of 1 falls
        /// squarely on is drawn in the map's own colour. The ambient light
        /// is the same on everything. The overhead light is the room's
        /// ceiling, toward the top of the screen: it casts no shadows, and
        /// lights what faces up more than what faces down. The lamp casts
        /// the shadows and the highlight; what it does not reach still has
        /// the little of its light that the room's walls send back.
        ambient_light: f64 = 0.19,
        overhead_light: f64 = 0.42,
        lamp_light: f64 = 0.6,
        /// The ground is lit as its shape is at this size, in pixels of
        /// the screen, and relief smaller than that as roughness: its
        /// slopes are not drawn one by one, but dull the highlight and
        /// soften the shade where there are many. 1 lights every pixel
        /// from its own slope.
        relief_generalisation: f64 = 1,
        /// How many times taller than life the land stands out from the
        /// globe, and how many times deeper the sea floor is sunk into it;
        /// 0 leaves that part of the globe perfectly smooth.
        land_height: f64 = 22,
        /// Show the sea floor: sunk, and lit like the land. When off,
        /// the sea is plain flat water.
        sea_floor: bool = false,
        sea_depth: f64 = 22,
        /// The haze at the globe's edge and the glow around it.
        glow: f64 = 1,
        /// An image wrapped around the globe in place of the plain sea; empty for none.
        map_image: []const u8 = "",
    };

    /// The country names written on the map; labels.zig explains how each
    /// one is fitted to its country.
    pub const Names = struct {
        show: bool = true,
        /// One of the fonts that fonts.zig finds, by name.
        font: []const u8 = "Bookman Old Style",
        /// Countries whose names, and whose regions' names, are set in a
        /// font of their own, with `font` for what it lacks. The defaults
        /// are for Han unification: Japan, China and Taiwan write some
        /// code points differently, and each has its font.
        country_fonts: []const CountryFont = &.{
            .{ .country = "JPN", .font = "NotoSansJP-Medium" },
            .{ .country = "CHN", .font = "NotoSansSC-Medium" },
            .{ .country = "TWN", .font = "NotoSansTC-Medium" },
            .{ .country = "HKG", .font = "NotoSansTC-Medium" },
            .{ .country = "MAC", .font = "NotoSansTC-Medium" },
        },
        capitals: bool = true,
        /// Which of a country's names is written, and of a region's. An
        /// endonym (its name in the country's own language: "日本" for
        /// Japan, "Bayern" for Bavaria) is used wherever the fonts have the
        /// glyphs for it, and the English name elsewhere.
        display_name: DisplayName = .english,
        /// How opaque the glyphs are, and how opaque the halo under them
        /// (a soft patch of the country's own colour, which covers the
        /// shading of the mountains there).
        strength: f64 = 1,
        halo: f64 = 0.33,
        /// Names whose cap height would be less than this many
        /// pixels are left out until you zoom in.
        smallest: f64 = 12,
        /// Lay the names on the terrain itself, so that they follow every
        /// rise and are hidden by mountains in front of them. When off,
        /// they lie on a smoothed version of it and are drawn over everything.
        drape: bool = true,

        /// How much the baseline (the path through the country's medial
        /// axis that its name is written along) is smoothed: the distance
        /// over which each of its points is averaged with its neighbours,
        /// as a share of the path's length.
        smoothing: f64 = 0.08,
        /// How far the baseline's ends, which run out into the country's
        /// corners, are cut back before the line is carried straight on to
        /// the border: up to this many times the country's width at the
        /// cut. 0 leaves the ends as they are.
        end_trim: f64 = 2.25,
        /// The most a baseline may change direction from one end of a name
        /// to the other, in degrees: altogether, and for each gap between
        /// the name's grapheme clusters (so "MALI", with three gaps, may turn three
        /// times the second figure).
        max_turn: f64 = 142,
        max_turn_per_cluster: f64 = 11,
        /// The steepest a name may be tilted away from level (along the
        /// parallel of latitude), in degrees. 90 allows any direction.
        max_tilt: f64 = 64,
        /// Where the baseline bends, a name's bounds may be no taller than
        /// this many times the radius of the bend. Less keeps tall glyphs
        /// off tight bends, where they would be squeezed on the inside and
        /// stretched on the outside.
        bend_limit: f64 = 0.51,
        /// How far the text bounds may cross the border, as a share of the
        /// radius of the largest circle that fits inside the country.
        overlap: f64 = 0.13,
        /// The share of the text bounds' height that is left empty.
        margin: f64 = 0.15,
        /// The greatest cap height, as a share of the diameter of
        /// the largest circle that fits inside the country.
        tallest: f64 = 0.45,
        /// How much a long name counts for against a tall one when the
        /// text bounds are chosen: at 0 the cap height is as great as it
        /// can be, wherever that is; at 1 the name spans as much of the
        /// baseline as it can, however small that makes it.
        span_weight: f64 = 0.72,
        /// The most tracking (space added between two grapheme clusters)
        /// to make a name span its text bounds, in cap heights. 0 adds
        /// none.
        max_tracking: f64 = 0.54,
        /// The most lines a name may be broken into (line_breaks.zig). 1
        /// keeps every name on one line.
        max_lines: f64 = 3,
        /// A name is set in the number of lines that scores best
        /// (`span_weight`), each line after the first dividing its score
        /// by 1 plus this. At an even span weight the score goes with the
        /// cap height, so 0.2 adds a line only where that makes the
        /// glyphs a fifth taller. 0 breaks a name wherever that scores at
        /// all better.
        line_break_penalty: f64 = 0.16,
        /// The clear space between two lines of a name, in cap heights.
        line_gap: f64 = 0.35,
        /// The steepest a name of several lines may be tilted away from
        /// level, in degrees (and never steeper than `max_tilt`).
        max_block_tilt: f64 = 56,
        /// Draw the medial axes, baselines and text bounds themselves, to
        /// see what the settings above are doing.
        show_fit: bool = false,

        pub const DisplayName = enum { english, endonym };

        pub const CountryFont = struct {
            /// Natural Earth's ADM0_A3 code.
            country: []const u8,
            /// One of the fonts that fonts.zig finds, by name.
            font: []const u8,
        };

        pub fn sameCountryFonts(a: []const CountryFont, b: []const CountryFont) bool {
            if (a.len != b.len) return false;
            for (a, b) |ours, theirs| {
                if (!std.mem.eql(u8, ours.country, theirs.country) or !std.mem.eql(u8, ours.font, theirs.font)) return false;
            }
            return true;
        }

        pub fn sameAs(a: Names, b: Names) bool {
            inline for (@typeInfo(Names).@"struct".fields) |field| {
                const ours = @field(a, field.name);
                const theirs = @field(b, field.name);
                const same = if (field.type == []const u8) std.mem.eql(u8, ours, theirs) else if (field.type == []const CountryFont) sameCountryFonts(ours, theirs) else ours == theirs;
                if (!same) return false;
            }
            return true;
        }
    };

    /// The states and provinces countries are divided into.
    /// A click on a country enters it: its regions (states, provinces)
    /// are shown and the land of the other countries is dimmed and greyed,
    /// until a click anywhere else.
    pub const Regions = struct {
        names: bool = true,
        /// How much of its opacity the country's own name keeps once the
        /// names of its regions are readable.
        country_name_opacity: f64 = 0.3,
        /// How bright the other countries' land is beside the country, 0
        /// to 1, and how much of their opacity those countries' names keep.
        other_land_brightness: f64 = 0.55,
        /// How much of its colour the other countries' land keeps, 0 (grey) to 1.
        other_land_color_strength: f64 = 0.3,
        /// Whether the name tag at the cursor names the region there.
        in_name_tag: bool = true,
    };

    /// City markers and names; cities.zig.
    pub const Cities = struct {
        show: bool = false,
        /// Whether a city is shown where it overlaps a country's or a
        /// region's name. When off, a city whose marker lies on such a
        /// name's glyphs is left out, and a city's name moves to a side of
        /// its marker that is clear, or is left out if none is. A capital
        /// is shown in any case.
        over_country_names: bool = true,
        /// Whether a city is shown where its name or marker overlaps
        /// another city's.
        over_other_cities: bool = false,
        /// Places appear this many zoom levels sooner than Natural Earth's
        /// cartographers rank them (or later, below zero).
        sooner: f64 = 0,
        /// Places with fewer people than this are left out, capitals too.
        least_population: Population = .any,
        /// Whether cities are left out until a country is entered. Once one
        /// is, only its cities are shown in any case.
        only_in_entered_country: bool = true,
        capital_mark: Mark = .star,
        /// The scale of the markers; 1 is "as designed".
        marker_size: f64 = 1,
        /// Markers of four sizes, by population: under 100,000, under a
        /// million, under five million, and more.
        size_by_population: bool = true,
        /// How opaque the light edge round a name's glyphs is.
        halo: f64 = 0.08,

        pub const Population = enum { any, hundred_thousand, half_million, million, five_million };
        pub const Mark = enum { square, star, ring };
    };

    /// The graticule: meridians and parallels at a fixed spacing, and the
    /// five named circles of latitude (graticule.zig).
    pub const Graticule = struct {
        show: bool = false,
        /// Whether it is drawn over the countries too. Seas and lakes
        /// have it wherever it is shown.
        over_land: bool = true,
        /// The angle between adjacent meridians, and between adjacent parallels.
        spacing: Spacing = .deg_15,
        /// The opacity of the lines, 0 to 1, as a share of the designed one.
        strength: f64 = 0.37,
        /// The lines' colour (red, green and blue as sRGB, 0 to 1). Null
        /// for the designed colours: white over water, and the colour of
        /// the borders over land.
        color: ?[3]f64 = null,
        /// The equator's width, in widths of a line of the grid.
        equator_size: f64 = 6.35,
        /// The equator's colour; null for that of the grid's lines.
        equator_color: ?[3]f64 = .{ 0.8833, 0, 0 },
        /// The other named circles are dashed, and drawn wider and more
        /// opaque than the grid's lines. The Tropics of Cancer and
        /// Capricorn.
        tropics: bool = false,
        /// The Arctic and Antarctic Circles.
        polar_circles: bool = false,

        pub const Spacing = enum {
            deg_5,
            deg_10,
            deg_15,
            deg_30,

            pub fn degrees(spacing: Spacing) f32 {
                return switch (spacing) {
                    .deg_5 => 5,
                    .deg_10 => 10,
                    .deg_15 => 15,
                    .deg_30 => 30,
                };
            }
        };
    };

    /// The mouse cursor over the globe: its model and the shadow it casts.
    pub const Cursor = struct {
        /// The app draws the cursor itself, in place of the system's, as a
        /// model standing on the map (cursor_model.zig): the flag of the
        /// country pointed at, a paper boat on water, a crab on the sea
        /// floor when that is shown.
        model: bool = true,
        /// The scale of that model; at 1 a flag is 18 logical pixels high.
        size: f64 = 3,
        /// The speed of the wind that the flag's cloth flies in: 1 lifts
        /// the flag off its pole and 10 holds it straight out. At 0 the
        /// flag hangs.
        wind: f64 = 2.5,
        /// Where that wind blows to, in degrees clockwise from the top
        /// of the screen.
        wind_direction: f64 = 72,
        halyard_side: f64 = 72,
        /// The air about the flag is shown, as motes that it carries.
        show_air: bool = false,
        /// How far that wind's speed rises and falls in its gusts, and how
        /// far it veers to either side of its direction, each as a
        /// multiple of the designed measure. At 0 it does not.
        wind_variation: f64 = 4,
        wind_veer: f64 = 2,
        /// How turbulent that wind is, as a multiple of the designed
        /// measure. At 0 it only gusts.
        turbulence: f64 = 2,
        /// The air's density, as a multiple of the designed one.
        air_density: f64 = 10,
        /// Cells along each edge of the grid on which the air is simulated.
        air_cells: f64 = 22,
        /// The air goes round the pole and not through it.
        pole_obstructs_air: bool = false,
        /// How many particles the cloth's mesh has along the fly; down
        /// the hoist it has as many as make its cells square.
        cloth_columns: f64 = 24,
        /// The cloth's mass per unit of area, as a multiple of the
        /// designed one.
        cloth_weight: f64 = 0.5,
        /// How much the cloth resists a gentle bend, 0 to 1.
        cloth_stiffness: f64 = 0.05,
        /// How readily the cloth stretches, 0 to 1.
        cloth_stretch: f64 = 0.1,
        /// How much longer the halyard is than the straight line from the
        /// top of the pole to the cleat, as a share of the hoist's length
        /// of a country's flag.
        halyard_slack: f64 = 0.0025,
        /// How far up the pole the halyard's cleat is, as a share of the
        /// pole.
        cleat_height: f64 = 0.1,
        /// The pole's height in feet and its shaft's diameter in inches.
        /// The flags are 5 by 8 feet and 4 by 6 feet whatever the
        /// pole's height.
        pole_height: f64 = 18.5,
        pole_diameter: f64 = 3,
        /// The shaft's diameter at its top, as a share of `pole_diameter`,
        /// and the share of the pole's height that narrows to it.
        pole_top_diameter: f64 = 0.58,
        pole_taper: f64 = 0.54,
        /// Whether the pole has a finial, the gilded ball on its top.
        finial: bool = true,
        /// The ball's diameter, in diameters of the pole.
        finial_scale: f64 = 1.3,
        /// The halyard's diameter as drawn, in inches.
        halyard_diameter: f64 = 0.25,
        /// The gravity that the flag's cloth is under, as a multiple of
        /// the designed one.
        gravity: f64 = 5,
        /// How fast the flag's cloth and the air are simulated, as a
        /// multiple of real time.
        simulation_speed: f64 = 1,
        /// How long a flag takes to be hoisted to its place on the
        /// halyard, to slide from one place to another and to be hauled
        /// down, in seconds, whatever `simulation_speed` is.
        region_hoist_time: f64 = 0.3,
        /// Whose flag the boat flies as its ensign: Natural Earth's ADM0_A3
        /// of a country, or "EARTH".
        home_country: []const u8 = "EARTH",
        /// How fast the boat and the crab come round to the pointer's
        /// course, as a multiple of the designed rates. At 0 they keep
        /// the way they face.
        turn_speed: f64 = 1.5,
        /// How many pixels the pointer has to travel before the boat and
        /// the crab take its new course: less follows every small motion,
        /// more steadies them.
        turn_travel: f64 = 2,
        /// The cursor casts a shadow in the lamp's light ("Terrain
        /// lighting"), from where its hot spot touches the map.
        shadow: bool = true,
        /// The occluder that casts the shadow is the cursor made this
        /// many times as tall: stretched from its hot spot along its body
        /// and no wider. At 3 the shadow is that of a flag on a pole three
        /// times the height of the one drawn.
        shadow_height: f64 = 4,
        /// The models are drawn by oblique projection: what lies on the
        /// map is drawn where it lies, and a height h is drawn
        /// h * cos(slant) up the screen, slant in degrees. (At 90 they
        /// are seen from straight overhead.) The cut-out that casts the
        /// shadow of the system's cursor rises off the map at this angle.
        slant: f64 = 0,
    };

    /// The tooltip at the cursor, which names the country, sea or lake
    /// under it.
    pub const Tooltip = struct {
        enabled: bool = false,
        /// Its second line: a country's continent, a sea's ocean.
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
        regions: bool = true,
        cities: bool = true,
        /// How high the camera arrives over a city, in globe radii above
        /// the surface; lower if the city is only drawn from lower down.
        city_altitude: f64 = 0.15,
        /// Whether a country or a region is also found by its name in the
        /// country's own language.
        endonyms: bool = true,
        /// The most matches listed under the search box.
        most_matches: f64 = 8,
        /// Whether the name of the place gone to is left in the box,
        /// selected. Otherwise the box is emptied and shuts.
        keep_name: bool = false,

        pub const Zoom = enum {
            /// Go to the altitude the place fits the window at.
            fit,
            /// Stay at this altitude unless the place does not fit; then rise until it does.
            out_if_needed,
            /// Stay at this altitude.
            keep,
        };
    };

    /// The flight the app opens with: the globe comes in from far off to
    /// the view the app starts at, turning, with motion blur.
    pub const Startup = struct {
        /// The seconds the flight takes; 0 starts at the view.
        flight_time: f64 = 1.5,
        /// The whole turns the globe makes on the way, besides a quarter.
        turns: f64 = 1,
        /// The exposure time of a frame of the flight, as a share of the
        /// flight's time: how long the shutter is open, which is how far
        /// the motion smears. 0 is no motion blur.
        exposure: f64 = 0.04,
    };

    pub const Config = struct {
        zoom_speed: f64 = 1.0,
        /// Keep the gear and the search button out of the window until
        /// they are wanted: the cursor nears their corner, the menu is
        /// open, or the search box holds text or has the keyboard.
        hide_ui: bool = false,
        /// Whether the globe keeps turning when let go mid-drag.
        spin: bool = true,
        /// The seconds in which that spin falls to half: its friction.
        /// (With 0 the globe stops where it is let go.)
        spin_half_life: f64 = 0.1,
        /// Whether to start at `last_view` rather than the standard view.
        remember_view: bool = true,
        /// The lowest the camera goes, in globe radii above the surface
        /// (430 km). Camera.min_distance is as low as this can be set.
        closest_altitude: f64 = 0.0675,
        /// Whether to show frames per second in the top-right corner.
        show_fps: bool = false,
        /// Whether to draw no more than one frame for each refresh of the
        /// display, should the swap chain's vertical sync let more
        /// through (frame_pacing.zig).
        cap_frame_rate: bool = true,
    };

    /// The boxes that hold other things: the menu, the dialogues, the
    /// lists and the labels (Canvas.beginPanel). Lengths are in logical
    /// pixels.
    pub const Panels = struct {
        /// The surface's and the rim's colours (red, green and blue as
        /// sRGB, 0 to 1). Null for the designed ones.
        surface_color: ?[3]f64 = null,
        rim_color: ?[3]f64 = null,
        highlight_color: ?[3]f64 = null,
        /// How opaque a panel is, 0 to 1.
        opacity: f64 = 0.95,
        rim_width: f64 = 2,
        /// How far each corner is cut along its two sides; never more than
        /// a quarter of the panel's shorter side.
        corner_cut: f64 = 40,
        /// How far in from the rim the surface brightens.
        glow_width: f64 = 50,
    };

    pub const View = struct {
        lon_degrees: f64 = 0,
        lat_degrees: f64 = 0,
        /// Height above the surface, in globe radii.
        altitude: f64 = 3,
        /// How far the view is tilted back and turned (`Camera.tilt`,
        /// `Camera.heading`).
        tilt_degrees: f64 = 0,
        heading_degrees: f64 = 0,
    };
};

/// The settings that the program is built with, as a settings file: a
/// setting that it names has that value in place of the one in `Settings`
/// until the user changes it. A file saved from the menu can be put in
/// its place.
const packaged = @embedFile("default_settings.json");

/// The settings that the packaged file does not give, whatever it says,
/// since it is a file saved from one user's program: whose home it is,
/// the country that was entered, the language of the names (English, as
/// `Settings` has it), the air shown about the flag, the buttons hidden,
/// and the frame rate shown. Each is the name of a member of `Settings`
/// and of a member of that, if any.
const never_packaged = [_][2][]const u8{
    .{ "last_entered", "" },
    .{ "names", "display_name" },
    .{ "cursor", "home_country" },
    .{ "cursor", "show_air" },
    .{ "config", "hide_ui" },
    .{ "config", "show_fps" },
};

/// The settings of a program that has none saved: those of `Settings`,
/// with what the packaged file names.
pub fn defaults(arena: Allocator) Settings {
    return parse(arena, "{}") catch .{};
}

/// Reads settings from a file; one that cannot be read or is not a
/// settings file is an error. Text in the result (such as `map_image`) is
/// allocated from `arena` and lives as long as it does.
pub fn read(io: std.Io, arena: Allocator, path: []const u8) !Settings {
    return parse(arena, try std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 20)));
}

/// A setting that `json` does not name has its packaged value, and one
/// that the packaged file does not name either has that of `Settings`.
fn parse(arena: Allocator, json: []const u8) !Settings {
    return parseOver(arena, packaged, json);
}

fn parseOver(arena: Allocator, under: []const u8, json: []const u8) !Settings {
    const given = try std.json.parseFromSliceLeaky(std.json.Value, arena, json, json_options);
    if (given != .object) return error.NotSettings;
    var unread: [groups.len]bool = undefined;
    // A packaged file that is not one is as an empty one.
    const kept = packagedValue(arena, under) orelse return membersOf(arena, given, &unread);
    const settings = membersOf(arena, try overlaid(arena, kept, given), &unread);
    if (std.mem.indexOfScalar(bool, &unread, true) == null) return settings;
    // A member that could not be read (a value of the wrong type, an
    // option that is no more) costs only itself: it is as packaged.
    var mended = settings;
    var packaged_unread: [groups.len]bool = undefined;
    const plain = membersOf(arena, packagedValue(arena, under).?, &packaged_unread);
    inline for (groups, 0..) |member, i| {
        if (unread[i]) @field(mended, member.name) = @field(plain, member.name);
    }
    return mended;
}

const json_options: std.json.ParseOptions = .{ .allocate = .alloc_always, .ignore_unknown_fields = true };
const groups = std.meta.fields(Settings);

/// The packaged file without what is never packaged; null if it is not a
/// settings file.
fn packagedValue(arena: Allocator, under: []const u8) ?std.json.Value {
    var kept = std.json.parseFromSliceLeaky(std.json.Value, arena, under, json_options) catch return null;
    if (kept != .object) return null;
    for (never_packaged) |name| {
        if (name[1].len == 0) {
            _ = kept.object.orderedRemove(name[0]);
        } else if (kept.object.getPtr(name[0])) |group| {
            if (group.* == .object) _ = group.object.orderedRemove(name[1]);
        }
    }
    return kept;
}

/// The settings that `value`, an object, gives, each member of `Settings`
/// read on its own. `unread` is which of them were there and could not be
/// read; those have the values of `Settings`.
fn membersOf(arena: Allocator, value: std.json.Value, unread: *[groups.len]bool) Settings {
    var settings: Settings = .{};
    inline for (groups, 0..) |member, i| {
        unread[i] = false;
        if (value.object.get(member.name)) |given| {
            if (std.json.parseFromValueLeaky(member.type, arena, given, json_options)) |read_member| {
                @field(settings, member.name) = read_member;
            } else |err| {
                unread[i] = true;
                std.log.warn("ignoring the settings of \"{s}\": {s}", .{ member.name, @errorName(err) });
            }
        }
    }
    sound(Settings, &settings, .{});
    return settings;
}

/// The most a number of the settings may be, either side of zero: far
/// more than any setting has a use for, and little enough to be rounded
/// to a whole number wherever one is made of it.
const most = 1e9;

/// Gives every number of `value` that is not one (a file can say "nan"),
/// or is beyond `most`, the one of `plain`.
fn sound(comptime T: type, value: *T, plain: T) void {
    switch (@typeInfo(T)) {
        .float => if (!(@abs(value.*) <= most)) {
            value.* = plain;
        },
        .@"struct" => |info| inline for (info.fields) |field| sound(field.type, &@field(value, field.name), @field(plain, field.name)),
        .array => |info| for (value, plain) |*item, plain_item| sound(info.child, item, plain_item),
        else => {},
    }
}

/// `over` on top of `base`: where both are objects, the members of both,
/// and of `over` where both have one of the same name.
fn overlaid(arena: Allocator, base: std.json.Value, over: std.json.Value) !std.json.Value {
    if (base != .object or over != .object) return over;
    var merged = base.object;
    var members = over.object.iterator();
    while (members.next()) |member| {
        const slot = try merged.getOrPut(arena, member.key_ptr.*);
        slot.value_ptr.* = if (slot.found_existing) try overlaid(arena, slot.value_ptr.*, member.value_ptr.*) else member.value_ptr.*;
    }
    return .{ .object = merged };
}

test "a settings file is read over the packaged one, member by member" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const under =
        \\{"cursor": {"size": 7, "wind": 2, "show_air": true, "home_country": "FRA"}, "config": {"zoom_speed": 2, "hide_ui": true}, "names": {"display_name": "endonym"}, "last_entered": "FR"}
    ;
    const got = try parseOver(arena, under, "{\"cursor\": {\"wind\": 5}}");
    try std.testing.expectEqual(@as(f64, 7), got.cursor.size);
    try std.testing.expectEqual(@as(f64, 5), got.cursor.wind);
    try std.testing.expectEqual(@as(f64, 2), got.config.zoom_speed);
    const plain: Settings = .{};
    try std.testing.expectEqual(plain.cursor.turbulence, got.cursor.turbulence);
    // Whose home it is, the country entered and the air shown are never packaged.
    try std.testing.expect(!got.cursor.show_air);
    try std.testing.expect(!got.config.hide_ui);
    try std.testing.expectEqualStrings(plain.cursor.home_country, got.cursor.home_country);
    try std.testing.expectEqualStrings("", got.last_entered);
    // A packaged file that is broken is as none.
    const alone = try parseOver(arena, "{broken", "{\"cursor\": {\"wind\": 5}}");
    try std.testing.expectEqual(plain.cursor.size, alone.cursor.size);
    try std.testing.expectEqual(@as(f64, 5), alone.cursor.wind);
    try std.testing.expect(!got.config.show_fps);
    try std.testing.expectEqual(Settings.Names.DisplayName.english, got.names.display_name);
    // A member that cannot be read is as packaged, and the others are read.
    const partly = try parseOver(arena, under, "{\"cursor\": {\"wind\": \"strong\"}, \"config\": {\"zoom_speed\": 3}}");
    try std.testing.expectEqual(@as(f64, 2), partly.cursor.wind);
    try std.testing.expectEqual(@as(f64, 3), partly.config.zoom_speed);
    // A number that is not one, or is beyond all use, is the default.
    const unsound = try parseOver(arena, "{}", "{\"names\": {\"smoothing\": 1e30}, \"last_view\": {\"lon_degrees\": \"nan\", \"altitude\": 1e999}}");
    try std.testing.expectEqual(plain.names.smoothing, unsound.names.smoothing);
    try std.testing.expectEqual(plain.last_view.lon_degrees, unsound.last_view.lon_degrees);
    try std.testing.expectEqual(plain.last_view.altitude, unsound.last_view.altitude);
    // What is not an object is not a settings file.
    try std.testing.expectError(error.NotSettings, parseOver(arena, under, "[1, 2]"));
    // The file that is built in is a settings file.
    _ = try std.json.parseFromSliceLeaky(Settings, arena, packaged, .{ .ignore_unknown_fields = true });
}

pub fn save(io: std.Io, gpa: Allocator, path: []const u8, settings: Settings) !void {
    const json = try std.json.Stringify.valueAlloc(gpa, settings, .{ .whitespace = .indent_2 });
    defer gpa.free(json);
    // Written beside the file and put in its place whole, so that a write
    // cut short leaves the settings that were there.
    const beside = try std.fmt.allocPrint(gpa, "{s}.tmp", .{path});
    defer gpa.free(beside);
    const folder = std.Io.Dir.cwd();
    try folder.writeFile(io, .{ .sub_path = beside, .data = json });
    try folder.rename(beside, folder, path, io);
}

test "settings survive a round trip through JSON, and gaps take defaults" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var settings: Settings = .{};
    settings.render.brightness = 0.6;
    settings.tooltip.second_line = false;
    settings.names.display_name = .endonym;
    settings.names.smoothing = 0.2;
    settings.graticule.spacing = .deg_5;
    settings.render.map_image = "C:\\maps\\world.jpg";
    settings.last_entered = "FR";
    const json = try std.json.Stringify.valueAlloc(arena, settings, .{});
    const back = try std.json.parseFromSliceLeaky(Settings, arena, json, .{});
    try std.testing.expectEqual(@as(f64, 0.6), back.render.brightness);
    try std.testing.expect(!back.tooltip.second_line);
    try std.testing.expectEqual(Settings.Names.DisplayName.endonym, back.names.display_name);
    try std.testing.expectEqual(@as(f64, 0.2), back.names.smoothing);
    try std.testing.expectEqual(@as(f32, 5), back.graticule.spacing.degrees());
    try std.testing.expect(back.names.sameAs(settings.names));
    try std.testing.expect(!back.names.sameAs(.{}));
    try std.testing.expectEqualStrings("C:\\maps\\world.jpg", back.render.map_image);
    try std.testing.expectEqualStrings("FR", back.last_entered);

    // A setting the file lacks takes its default (with nothing packaged,
    // that of `Settings`), and one that is no longer a setting is passed
    // over.
    const partial = try parseOver(arena, "{}",
        \\{"gone":1,"search":{"lakes":false},"cities":{"country_names":"avoid"}}
    );
    try std.testing.expect(!partial.search.lakes);
    try std.testing.expectEqualStrings("", partial.last_entered);
    try std.testing.expect(partial.cities.over_country_names);
    try std.testing.expectEqual((Settings.Render{}).brightness, partial.render.brightness);
}
