//! The settings menu.
//!
//! A gear button sits in the window's top-left corner. Clicking it drops
//! down a panel of section titles; clicking a title opens that section,
//! which grows to fill the height of the window. A section taller than the
//! space it gets can be scrolled with the wheel or its scrollbar.
//!
//! The options are a tree. A section is its root, branches that open and
//! shut on their own are within it and within one another, and the
//! controls are the leaves. Each control has an address, the titles on
//! the way to it and then its label ("Cursor, Cloth, Weight"), which the
//! column works out as it lays the control out; the state of a branch is
//! kept under its address, in `Menu.branches`.
//!
//! Over the titles is a box to search the options by. While it has text,
//! the titles give way to one list of every control whose address has
//! each word typed, whatever branch it is in, under its path.
//!
//! What is *in* each section is at the bottom of this file, one function
//! per section. The controls themselves, the branches and the matching
//! are in ui.zig.

const std = @import("std");
const canvas_zig = @import("canvas.zig");
const ui = @import("ui.zig");
const style = @import("style.zig");
const Settings = @import("settings.zig").Settings;
const Font = @import("fonts.zig").Font;
const Camera = @import("camera.zig").Camera;
const documents = @import("documents.zig");
const cities_zig = @import("cities.zig");
const Canvas = canvas_zig.Canvas;
const Rect = canvas_zig.Rect;
const Point = canvas_zig.Point;

pub const Section = enum { display, cursor, tooltip, search, startup, config };
const section_count = @typeInfo(Section).@"enum".fields.len;
const titles = [section_count][]const u8{ "Display", "Cursor", "Tooltip", "Search", "Startup", "Config" };

// Sizes, in logical pixels. (The search box, which stands beside the gear,
// goes by the first three as well.)
pub const margin = 12;
pub const gear_size = 40;
pub const panel_width = 390;
const header_height = ui.Column.subsection_height;
/// The row above the sections' titles, which has the user's home.
const home_height = 52;
/// The row under it, which has the box that options are searched by.
const query_height = 46;
const padding = 16;
/// Higher is snappier; see `ui.ease`.
pub const animation_speed = 14;
/// With "Hide UI" on, the gear and the search button show while the cursor
/// is within this distance of them. The arrow shows through the app's own
/// cursor from as far (`drawArrow` in main.zig).
pub const reveal_distance = 90;

/// The top edge of the gear and of the search box, which slide up out of
/// the window as `reveal` goes from 1 to 0.
pub fn topEdge(reveal: f32, scale: f32) f32 {
    return (margin - (1 - reveal) * (margin + gear_size)) * scale;
}

/// Whether the cursor is near the row of buttons: the gear, and the search,
/// keyboard and pin buttons beside it.
pub fn nearControls(mouse: ?Point, scale: f32) bool {
    const at = mouse orelse return false;
    const reach = (margin + gear_size + reveal_distance) * scale;
    return at[0] >= 0 and at[1] >= 0 and at[0] < reach + 3 * (gear_size + 8) * scale and at[1] < reach;
}

/// What the menu's dropdowns offer that is found while the app runs. The
/// app makes it once; all of it outlives the menu.
pub const Lists = struct {
    /// The fonts on offer for the names.
    fonts: []const Font = &.{},
    font_options: []const ui.Option = &.{},
    /// The fonts a country can have of its own.
    country_fonts: []const Font = &.{},
    country_font_options: []const ui.Option = &.{},
    /// The countries, in the order of their English names.
    countries: []const Country = &.{},
    country_options: []const ui.Option = &.{},
    /// Earth, and then the countries: what a boat's home can be.
    home_options: []const ui.Option = &.{},
    /// Whether the flag's pole is a model: the settings that only shape
    /// the built pole are not offered then.
    pole_modelled: bool = false,
    /// For the lists among the settings, which the menu makes anew to
    /// change.
    arena: std.mem.Allocator = undefined,

    pub const Country = struct {
        name: []const u8,
        /// Natural Earth's ADM0_A3.
        code: []const u8,
    };

    /// `countries` is sorted here.
    pub fn init(arena: std.mem.Allocator, fonts: []const Font, country_fonts: []const Font, countries: []Country) !Lists {
        std.mem.sort(Country, countries, {}, struct {
            fn lessThan(_: void, a: Country, b: Country) bool {
                return std.ascii.lessThanIgnoreCase(a.name, b.name);
            }
        }.lessThan);
        const font_options = try arena.alloc(ui.Option, fonts.len);
        for (font_options, fonts) |*option, font| option.* = .{ .label = font.name };
        const country_font_options = try arena.alloc(ui.Option, country_fonts.len);
        for (country_font_options, country_fonts) |*option, font| option.* = .{ .label = font.name };
        const country_options = try arena.alloc(ui.Option, countries.len);
        for (country_options, countries) |*option, country| option.* = .{ .label = country.name };
        return .{
            .fonts = fonts,
            .font_options = font_options,
            .country_fonts = country_fonts,
            .country_font_options = country_font_options,
            .countries = countries,
            .country_options = country_options,
            .home_options = try std.mem.concat(arena, ui.Option, &.{ &.{.{ .label = "Earth" }}, country_options }),
            .arena = arena,
        };
    }
};

pub const Menu = struct {
    open: bool = false,
    /// How far the gear is slid into the window, 0 to 1; set by the app
    /// ("Hide UI"). At 0 the menu is neither drawn nor reacts.
    reveal: f32 = 1,
    expanded: ?Section = null,

    /// Animation. Each of these glides toward 1 when its thing is open and
    /// toward 0 when it is closed, and sizes are multiplied by it.
    openness: f32 = 0,
    section_openness: [section_count]f32 = @splat(0),

    scroll: [section_count]ui.Scroll = @splat(.{}),
    /// How far open each branch within the sections is.
    branches: ui.Branches = .{},
    /// What options are searched for, and the scroll state of the list
    /// of those found. The app sends the keyboard here while
    /// `query.focused` is set.
    query: ui.Query = .{},
    found_scroll: ui.Scroll = .{},
    /// The open dropdown's list and the hover hint, drawn over the panel.
    overlay: ui.Overlay = .{},
    /// The number field being typed into or scrubbed. The app sends the
    /// keyboard here while `number_entry.editing` is set.
    number_entry: ui.NumberEntry = .{},
    /// The control the mouse button is holding, if any.
    held: ui.Held = null,
    /// Where the mouse was last frame while it rolls the lamp's ball.
    dragged_from: canvas_zig.Point = .{ 0, 0 },
    /// Set on the frame the Config section's "Sources and licences" button
    /// is clicked. The app opens that dialogue (sources.zig) and clears it.
    sources_requested: bool = false,
    /// Set when one of the Config section's buttons that save all the
    /// settings to a file, load them from one, or put the defaults back
    /// is pressed; the app does that and clears it.
    settings_file_requested: ?enum { save, load, reset } = null,
    /// Set when the button that deletes the font atlases kept between
    /// runs is pressed; the app clears it.
    atlases_deletion_requested: bool = false,

    /// Where the menu was drawn last frame, so the app can tell whether a
    /// click belongs to the menu or to the globe.
    gear_area: Rect = .{},
    panel_area: Rect = .{},

    pub fn covers(menu: *const Menu, point: Point) bool {
        return menu.gear_area.contains(point) or menu.panel_area.contains(point) or menu.overlay.covers(point);
    }

    /// Draws the menu and lets it react to the mouse. Returns true when a
    /// setting was changed.
    pub fn frame(menu: *Menu, canvas: *Canvas, given: ui.Input, dt: f32, scale: f32, window: Point, settings: *Settings, lists: Lists) bool {
        const s = scale;
        // The wheel over an open dropdown's list scrolls that list alone.
        var input = given;
        if (given.mouse) |mouse| if (menu.overlay.covers(mouse)) {
            input.wheel = 0;
        };
        // A number typed in and committed by the app (Enter, or a click
        // outside the menu) counts as changed this frame.
        var changed = menu.number_entry.committed;
        menu.number_entry.committed = false;
        defer if (!input.down) {
            menu.held = null;
        };
        menu.number_entry.begin();
        defer menu.number_entry.end(input, dt);
        if (!menu.open or menu.reveal == 0) menu.query.focused = false;

        if (menu.reveal == 0) {
            menu.gear_area = .{};
            menu.panel_area = .{};
            menu.overlay = .{};
            return false;
        }

        // The gear button.
        const gear: Rect = .{ .x = margin * s, .y = topEdge(menu.reveal, s), .w = gear_size * s, .h = gear_size * s };
        menu.gear_area = gear;
        const over_gear = menu.held == null and input.mouse != null and gear.contains(input.mouse.?);
        if (over_gear and input.pressed) menu.open = !menu.open;
        ui.ease(&menu.openness, if (menu.open) 1 else 0, animation_speed, dt);
        canvas.beginPanel(gear, .{ .highlit = over_gear });
        drawGear(
            canvas,
            .{ gear.x + gear.w / 2, gear.y + gear.h / 2 },
            12 * s,
            menu.openness * std.math.pi / 2,
            if (over_gear or menu.open) style.menu_text_bright else style.menu_text,
        );
        canvas.endPanel();

        for (&menu.section_openness, 0..) |*openness, i| {
            const is_expanded = menu.expanded != null and @intFromEnum(menu.expanded.?) == i;
            ui.ease(openness, if (is_expanded) 1 else 0, animation_speed, dt);
        }

        menu.panel_area = .{};
        if (menu.openness == 0) {
            menu.overlay = .{};
            return false;
        }

        // The panel is as tall as its titles, plus whatever share of the
        // remaining window height the open section has grown to claim.
        // The list of what a search has found takes all of that height.
        const searching = menu.query.text().len > 0;
        const top = gear.bottom() + 8 * s;
        // Above the titles are the user's home and the box that options
        // are searched by, which no section owns.
        const above_height = (home_height + query_height) * s;
        // Under the last title is a margin, which keeps its arrow out of
        // the panel's cut corner.
        const headers_height = above_height + (header_height * section_count + padding / 2) * s;
        const body_space = @max(window[1] - top - margin * s - headers_height, 0);
        var height = headers_height;
        for (menu.section_openness) |openness| height += openness * body_space;
        height = if (searching) headers_height + body_space else @min(height, headers_height + body_space);
        const panel: Rect = .{ .x = margin * s, .y = top, .w = panel_width * s, .h = height * menu.openness };
        menu.panel_area = panel;

        menu.overlay.begin();
        defer menu.overlay.frame(canvas, given, s, window, dt);
        canvas.beginPanel(panel, .{});
        defer canvas.endPanel();

        {
            const rows: Rect = .{ .x = panel.x, .y = top, .w = panel.w, .h = above_height };
            // A row of a column is 40 tall.
            var column = menu.columnAt(canvas, input, dt, s, rows.y + (home_height - 40) / 2 * s, rows.w - padding * 2 * s, rows.intersect(panel));
            homeRow(&column, &settings.cursor, lists);
            column.y = rows.y + (home_height + (query_height - 40) / 2) * s;
            column.queryBox(&menu.query, "Search options");
            changed = changed or column.changed;
        }
        var y = top + above_height;
        if (searching) {
            const body: Rect = .{ .x = panel.x, .y = y, .w = panel.w, .h = @max(panel.bottom() - y, 0) };
            return menu.layOut(canvas, input, dt, s, body, null, &menu.found_scroll, settings, lists) or changed;
        }
        for (0..section_count) |i| {
            const section: Section = @enumFromInt(i);
            const openness = menu.section_openness[i];

            // The title, which opens and closes the section.
            const header: Rect = .{ .x = panel.x, .y = y, .w = panel.w, .h = header_height * s };
            y += header.h;
            const over_header = menu.held == null and input.mouse != null and header.contains(input.mouse.?) and panel.contains(input.mouse.?) and !menu.overlay.covers(input.mouse.?);
            if (over_header and input.pressed) menu.expanded = if (menu.expanded == section) null else section;
            // Drawn as the branches within it are, in line with them.
            ui.drawBranchTitle(canvas, .{ .x = header.x + padding * s, .y = header.y, .w = header.w - (padding * 2 + ui.scrollbar_width) * s, .h = header.h }, s, titles[i], openness, menu.expanded == section, over_header);

            const body: Rect = .{ .x = panel.x, .y = y, .w = panel.w, .h = openness * body_space };
            y += body.h;
            if (menu.layOut(canvas, input, dt, s, body, section, &menu.scroll[i], settings, lists)) changed = true;
        }
        return changed;
    }

    /// A column `width` wide whose first control goes at `y`, within the
    /// panel's padding.
    fn columnAt(menu: *Menu, canvas: *Canvas, input: ui.Input, dt: f32, s: f32, y: f32, width: f32, visible: Rect) ui.Column {
        return .{
            .canvas = canvas,
            .input = input,
            .dt = dt,
            .scale = s,
            .x = menu.panel_area.x + padding * s,
            .y = y,
            .width = width,
            .visible = visible,
            .held = &menu.held,
            .dragged_from = &menu.dragged_from,
            .overlay = &menu.overlay,
            .number_entry = &menu.number_entry,
            .branches = &menu.branches,
        };
    }

    /// Lays out in `area`, scrolled by `scroll`, the contents of `only`;
    /// or, for none, what the query has found in every section. Returns
    /// true when a setting was changed.
    fn layOut(menu: *Menu, canvas: *Canvas, input: ui.Input, dt: f32, s: f32, area: Rect, only: ?Section, scroll: *ui.Scroll, settings: *Settings, lists: Lists) bool {
        if (area.h < 1) return false;
        const visible = area.intersect(menu.panel_area);
        canvas.setClip(visible);
        defer canvas.setClip(menu.panel_area);
        canvas.box(area, style.menu_body, .{});

        const top = area.y + padding / 2 * s - scroll.offset;
        var within = menu.columnAt(canvas, input, dt, s, top, area.w - (padding * 2 + ui.scrollbar_width) * s, visible);
        if (only == null) {
            within.query = menu.query.text();
        } else {
            // A section's contents are set in from its title, as a
            // branch's are.
            within.x += ui.Column.nested_indent * s;
            within.width -= ui.Column.nested_indent * s;
        }
        for (titles, 0..) |title, i| {
            const section: Section = @enumFromInt(i);
            if (only != null and only != section) continue;
            within.root(title);
            switch (section) {
                .display => displaySection(&within, settings, lists),
                .cursor => cursorSection(&within, &settings.cursor, settings.render.terrain_lighting, lists),
                .tooltip => tooltipSection(&within, &settings.tooltip),
                .search => searchSection(&within, &settings.search),
                .startup => startupSection(&within, &settings.startup, &settings.config),
                .config => configSection(&within, settings, menu),
            }
        }
        if (only == null and within.found == 0) {
            within.query = "";
            within.note("No option has that name");
        }
        const content_height = within.y + scroll.offset - area.y + padding / 2 * s;
        scroll.frame(canvas, input, &menu.held, area, visible, content_height, s, dt);
        return within.changed;
    }
};

/// A cog wheel: eight teeth around a ring.
fn drawGear(canvas: *Canvas, center: Point, radius: f32, rotation: f32, color: canvas_zig.Color) void {
    const teeth = 8;
    // One tooth, as (angle from the tooth's middle in degrees, distance from the centre).
    const tooth = [4][2]f32{ .{ -15, 0.74 }, .{ -9, 1 }, .{ 9, 1 }, .{ 15, 0.74 } };
    const hole = 0.36;

    var outer: [teeth * tooth.len]Point = undefined;
    var inner: [teeth * tooth.len]Point = undefined;
    for (0..teeth) |t| {
        for (tooth, 0..) |corner, k| {
            const angle = rotation + std.math.degreesToRadians(@as(f32, @floatFromInt(t)) * 360 / teeth + corner[0]);
            const direction: Point = .{ @cos(angle), @sin(angle) };
            outer[t * tooth.len + k] = .{ center[0] + direction[0] * radius * corner[1], center[1] + direction[1] * radius * corner[1] };
            inner[t * tooth.len + k] = .{ center[0] + direction[0] * radius * hole, center[1] + direction[1] * radius * hole };
        }
    }
    for (0..outer.len) |i| {
        const next = (i + 1) % outer.len;
        canvas.polygon(&.{ inner[i], outer[i], outer[next], inner[next] }, color);
    }
}

// ---------------------------------------------------------------------------
// What is in each section.

/// How the globe is drawn.
fn displaySection(column: *ui.Column, settings: *Settings, lists: Lists) void {
    const names = &settings.names;
    const render = &settings.render;
    if (column.branch("Map")) {
        mapGroup(column, render, names);
        column.endBranch();
    }
    if (column.branch("Regions")) {
        regionsGroup(column, &settings.regions);
        column.endBranch();
    }
    if (column.branch("Cities")) {
        citiesGroup(column, &settings.cities);
        column.endBranch();
    }
    if (column.branch("Calligraphy")) {
        calligraphyGroup(column, names, lists);
        column.endBranch();
    }
    if (column.branch("Terrain")) {
        terrainGroup(column, render);
        column.endBranch();
    }
    if (column.branch("Graticule")) {
        graticuleGroup(column, &settings.graticule, render.map_image.len > 0);
        column.endBranch();
    }
    if (column.branch("Graphics")) {
        graphicsGroup(column, render);
        column.endBranch();
    }
}

/// The capital's marker of that number among `Settings.Cities.Mark`, as it is on the map.
fn drawCapitalMark(canvas: *Canvas, index: usize, centre: Point, scale: f32) void {
    cities_zig.drawMarker(canvas, centre, 4.5 * scale, .capital, @enumFromInt(index), scale, 1);
}

/// The states and provinces of each country.
fn regionsGroup(column: *ui.Column, regions: *Settings.Regions) void {
    column.number("Brightness of unselected countries", &regions.other_land_brightness, .{ .max = 1, .unit = .percent });
    column.number("Colour strength of unselected countries", &regions.other_land_color_strength, .{ .max = 1, .unit = .percent });
    column.toggle("Names", &regions.names);
    if (regions.names) column.number("Country name behind them", &regions.country_name_opacity, .{ .max = 1, .unit = .percent });
    column.toggle("Name the region in the tooltip", &regions.in_name_tag);
}

/// City markers and names; see cities.zig.
fn citiesGroup(column: *ui.Column, cities: *Settings.Cities) void {
    column.toggle("Cities", &cities.show);
    var mark: usize = @intFromEnum(cities.capital_mark);
    column.pictureChoice("Capital marker", @typeInfo(Settings.Cities.Mark).@"enum".fields.len, &mark, drawCapitalMark);
    cities.capital_mark = @enumFromInt(mark);
    column.toggle("Only display in selected region", &cities.only_in_entered_country);
    column.number("Show sooner by zoom levels", &cities.sooner, .{ .min = -3, .max = 3, .unit = .count });
    column.dropdownEnum("Minimum population", &.{
        .{ .label = "Any" },
        .{ .label = "100,000" },
        .{ .label = "500,000" },
        .{ .label = "1 million" },
        .{ .label = "5 million" },
    }, &cities.least_population);
    // The two are the ends of the heading's sentence, so it is in their addresses.
    column.group("Include even if overlapping");
    column.toggle("country name", &cities.over_country_names);
    column.toggle("another city", &cities.over_other_cities);
    column.endGroup();
    if (!column.branch("Markers")) return;
    column.number("Size", &cities.marker_size, .{ .min = 0.5, .max = 2.5 });
    column.toggle("Size by population", &cities.size_by_population);
    column.number("Halo", &cities.halo, .{});
    column.endBranch();
}

/// How the names are set and fitted to their countries; see labels.zig.
fn calligraphyGroup(column: *ui.Column, names: *Settings.Names, lists: Lists) void {
    if (column.branch("Fonts")) {
        var font: usize = indexOfFont(lists.fonts, names.font);
        column.dropdownOfList(@intFromPtr(&names.font), "Font", lists.font_options, &font);
        if (font < lists.fonts.len) names.font = lists.fonts[font].name;
        countryFonts(column, names, lists) catch {};
        column.endBranch();
    }
    if (column.branch("Style")) {
        column.toggle("ALLCAPS", &names.capitals);
        column.number("Opacity", &names.strength, .{});
        column.number("Halo", &names.halo, .{});
        column.number("Minimum size on screen", &names.smallest, .{ .min = 4, .max = 30, .unit = .pixels });
        column.toggle("Drape over the terrain", &names.drape);
        column.endBranch();
    }
    if (!column.branch("Fitting")) return;
    column.number("Baseline smoothing", &names.smoothing, .{ .min = 0.01, .max = 0.3 });
    column.number("Baseline end trim", &names.end_trim, .{ .max = 4 });
    column.number("Maximum turn along a name", &names.max_turn, .{ .max = 180, .unit = .degrees });
    column.number("Maximum turn per grapheme cluster", &names.max_turn_per_cluster, .{ .max = 45, .unit = .degrees });
    column.number("Maximum tilt from level", &names.max_tilt, .{ .max = 90, .unit = .degrees });
    column.number("Bend height limit", &names.bend_limit, .{ .min = 0.1, .max = 1.5 });
    column.number("Bounds overlap past the border", &names.overlap, .{ .max = 0.5 });
    column.number("Margin", &names.margin, .{ .max = 0.8 });
    column.number("Maximum cap height", &names.tallest, .{ .min = 0.05, .max = 1 });
    column.number("Weight of span against cap height", &names.span_weight, .{});
    column.number("Maximum tracking in cap heights", &names.max_tracking, .{ .max = 4 });
    column.number("Maximum lines", &names.max_lines, .{ .min = 1, .max = 4, .unit = .count });
    column.number("Line break penalty", &names.line_break_penalty, .{});
    column.number("Line gap in cap heights", &names.line_gap, .{ .max = 1.5 });
    column.number("Maximum tilt of several lines", &names.max_block_tilt, .{ .max = 90, .unit = .degrees });
    column.toggle("Show medial axes and bounds", &names.show_fit);
    if (names.show_fit) column.note("Grey: medial axis. Blue: baseline. Red: text bounds.");
    column.endBranch();
}

/// Where a font of that name is in a list; its length if nowhere.
fn indexOfFont(fonts: []const Font, name: []const u8) usize {
    for (fonts, 0..) |candidate, i| {
        if (std.mem.eql(u8, candidate.name, name)) return i;
    }
    return fonts.len;
}

/// The countries that have a font of their own: a dropdown each, with a
/// button that takes the country off the list, and a button to add one.
/// A row's label is its country, so the heading is in their addresses.
fn countryFonts(column: *ui.Column, names: *Settings.Names, lists: Lists) !void {
    const CountryFont = Settings.Names.CountryFont;
    column.group("Font by country");
    defer column.endGroup();
    for (names.country_fonts, 0..) |own, i| {
        const name = for (lists.countries) |country| {
            if (std.mem.eql(u8, country.code, own.country)) break country.name;
        } else own.country;
        const shown = indexOfFont(lists.country_fonts, own.font);
        var chosen = shown;
        const removed = column.removableDropdown(@intFromPtr(own.country.ptr), name, lists.country_font_options, &chosen);
        if (!removed and chosen == shown) continue;
        const changed = try lists.arena.dupe(CountryFont, names.country_fonts);
        if (chosen < lists.country_fonts.len) changed[i].font = lists.country_fonts[chosen].name;
        names.country_fonts = if (removed) try std.mem.concat(lists.arena, CountryFont, &.{ changed[0..i], changed[i + 1 ..] }) else changed;
        return;
    }
    const added = column.addFromList(@intFromPtr(lists.country_options.ptr), lists.country_options) orelse return;
    const code = lists.countries[added].code;
    for (names.country_fonts) |own| {
        if (std.mem.eql(u8, own.country, code)) return;
    }
    names.country_fonts = try std.mem.concat(lists.arena, CountryFont, &.{ names.country_fonts, &.{.{ .country = code, .font = names.font }} });
}

/// The relief: how far the height map displaces the land and the sea floor.
fn terrainGroup(column: *ui.Column, render: *Settings.Render) void {
    column.number("Mountain height", &render.land_height, .{ .max = 500, .unit = .times });
    // Without its floor the sea is plain flat water, and the floor's own
    // settings have nothing to act on.
    column.toggle("Sea floor", &render.sea_floor);
    if (render.sea_floor) {
        column.number("Sea floor depth", &render.sea_depth, .{ .max = 500, .unit = .times });
    }
}

/// What the countries are painted with.
fn mapGroup(column: *ui.Column, render: *Settings.Render, names: *Settings.Names) void {
    column.slider("Satellite", "Political", &render.political);
    column.toggle("Borders and coastlines", &render.borders);
    column.toggle("Country names", &names.show);
    if (names.show) {
        column.dropdownEnum("Display name", &.{
            .{ .label = "English" },
            .{ .label = "Endonyms", .hint = "Names in own language" },
        }, &names.display_name);
        if (names.display_name == .endonym) column.note("English is kept where no font here has the glyphs.");
    }
    // The rest is the political map's.
    if (render.political < 1) return;
    if (render.map_image.len == 0) {
        column.note("To wrap a map picture around the globe, drop its file on the window.");
    } else {
        var line: [300]u8 = undefined;
        column.note(std.fmt.bufPrint(&line, "Map picture: {s}", .{std.fs.path.basename(render.map_image)}) catch "Map picture");
        if (column.button("Back to the built-in map")) {
            render.map_image = "";
            render.borders = true;
            column.changed = true;
        }
    }
}

/// Meridians, parallels and the named circles of latitude; see graticule.zig.
fn graticuleGroup(column: *ui.Column, graticule: *Settings.Graticule, over_map_picture: bool) void {
    column.toggle("Graticule", &graticule.show);
    if (!graticule.show) return;
    if (over_map_picture) column.note("A map picture hides the graticule: most have one of their own.");
    column.toggle("Over land", &graticule.over_land);
    column.dropdownEnum("Parallels and meridians every", &.{
        .{ .label = "5°" },
        .{ .label = "10°" },
        .{ .label = "15°" },
        .{ .label = "30°" },
    }, &graticule.spacing);
    column.number("Line strength", &graticule.strength, .{ .max = 1, .unit = .percent });
    const white: [3]f64 = .{ 1, 1, 1 };
    column.colorField("Colour", &graticule.color, white);
    if (!column.branch("Named circles")) return;
    column.number("Equator size", &graticule.equator_size, .{ .min = 1, .max = style.equator_size_max, .unit = .percent });
    column.colorField("Equator colour", &graticule.equator_color, graticule.color orelse white);
    column.toggle("Tropics", &graticule.tropics);
    column.toggle("Polar circles", &graticule.polar_circles);
    column.endBranch();
}

/// Light, colour and line widths.
fn graphicsGroup(column: *ui.Column, render: *Settings.Render) void {
    column.number("Brightness", &render.brightness, .{ .min = 0.3, .max = 1.2 });
    column.number("Colour strength", &render.color_strength, .{ .max = 1.5 });
    if (column.branch("Lighting")) {
        // One switch for everything that comes of lighting the height map:
        // the detail of the slopes, the light and the shadows.
        column.toggle("Terrain lighting", &render.terrain_lighting);
        if (render.terrain_lighting) {
            column.number("Ambient light", &render.ambient_light, .{ .max = 2 });
            column.number("Overhead light", &render.overhead_light, .{ .max = 2 });
            column.number("Lamp light", &render.lamp_light, .{ .max = 2 });
            column.number("Relief generalisation", &render.relief_generalisation, .{ .min = 1, .max = 16, .unit = .pixels });
            // The ball is the globe as the camera sees it, with the lamp
            // standing on it: roll it to move the lamp.
            column.lamp("Lamp", &render.lamp_direction, &render.lamp_height, .{ .ambient = render.ambient_light, .overhead = render.overhead_light, .lamp = render.lamp_light });
            column.colorField("Lamp colour", &render.lamp_color, .{ 1, 1, 1 });
            column.number("Specular strength", &render.specular_strength, .{ .max = 4 });
            column.number("Specular exponent", &render.specular_exponent, .{ .min = 4, .max = 1000, .unit = .count });
        }
        column.endBranch();
    }
    column.divider();
    column.number("Line width", &render.border_width, .{ .min = 0.5, .max = 3 });
    column.number("Glow around the globe", &render.glow, .{});
}

/// The "home_country" setting of a user whose home is Earth.
const earth_home = "EARTH";

/// The user's home: Earth, or a country. The boat flies its flag as its
/// ensign.
fn homeRow(column: *ui.Column, cursor: *Settings.Cursor, lists: Lists) void {
    var home: usize = for (lists.countries, 1..) |country, nth| {
        if (std.mem.eql(u8, country.code, cursor.home_country)) break nth;
    } else 0;
    const was = home;
    column.dropdownOfList(@intFromPtr(&cursor.home_country), "Home", lists.home_options, &home);
    if (home != was) cursor.home_country = if (home == 0) earth_home else lists.countries[home - 1].code;
}

/// The cursor over the globe: its model, and the shadow that the terrain's
/// lamp makes it cast; then the flag on its pole (see cursor_model.zig),
/// and the air that it flies in (see cloth.zig).
fn cursorSection(column: *ui.Column, cursor: *Settings.Cursor, terrain_lighting: bool, lists: Lists) void {
    column.toggle("Model cursor", &cursor.model);
    if (cursor.model) {
        column.number("Size", &cursor.size, .{ .min = 0.5, .max = 20, .unit = .times });
    }
    const casts = cursor.shadow and terrain_lighting;
    // The oblique projection's angle above the map, which is also the
    // elevation of the cut-out that casts the system cursor's shadow.
    if (cursor.model or casts) column.number("Slant off the map", &cursor.slant, .{ .max = 90, .unit = .degrees });
    column.divider();
    column.toggle("Cast a shadow", &cursor.shadow);
    if (!terrain_lighting) {
        column.note("The shadow is cast by the lamp of Display, Graphics, Lighting, Terrain lighting, which is off.");
    } else if (cursor.shadow) {
        // The occluder is the cursor made taller, from its hot spot.
        column.number("Shadow height exaggeration", &cursor.shadow_height, .{ .min = 1, .max = 10, .unit = .times });
    }
    if (!cursor.model) return;
    if (column.branch("Boat")) {
        column.number("Turn speed", &cursor.turn_speed, .{ .max = 5, .unit = .times });
        column.number("Travel before turning", &cursor.turn_travel, .{ .max = 20, .unit = .pixels, .hint = "Lower is more jittery, but captures more mouse motion" });
        column.endBranch();
    }

    const model = @import("cursor_model.zig");
    const pole_modelled = lists.pole_modelled;
    if (!column.branch("Flag simulation")) return;
    if (column.branch("Pole")) {
        // A model has its own shaft, and its own place for the cleat.
        if (!pole_modelled) {
            column.number("Height", &cursor.pole_height, .{ .min = model.pole_heights[0], .max = model.pole_heights[1], .unit = .feet });
            column.number("Diameter", &cursor.pole_diameter, .{ .min = model.pole_diameters[0], .max = model.pole_diameters[1], .unit = .inches });
            column.number("Top diameter percentage", &cursor.pole_top_diameter, .{ .min = 0.1, .max = 1, .unit = .percent });
            column.number("Taper length percentage", &cursor.pole_taper, .{ .max = 1, .unit = .percent });
        }
        column.toggle("Finial", &cursor.finial);
        column.number("Finial diameter percentage", &cursor.finial_scale, .{ .min = model.finial_diameters[0], .max = model.finial_diameters[1], .unit = .percent });
        column.endBranch();
    }
    if (column.branch("Halyard (rope)")) {
        column.compass("Side", &cursor.halyard_side);
        column.number("Diameter", &cursor.halyard_diameter, .{ .min = model.halyard_diameters[0], .max = model.halyard_diameters[1], .unit = .inches });
        column.number("Slack", &cursor.halyard_slack, .{ .max = 0.5, .unit = .percent });
        if (!pole_modelled) column.number("Cleat height", &cursor.cleat_height, .{ .max = model.highest_cleat, .unit = .percent });
        column.number("Flag hoist time", &cursor.region_hoist_time, .{ .min = model.hoist_times[0], .max = model.hoist_times[1], .unit = .seconds });
        column.endBranch();
    }
    if (column.branch("Cloth")) {
        column.number("Mesh columns", &cursor.cloth_columns, .{ .min = 3, .max = @import("cloth.zig").most_columns, .unit = .count });
        column.number("Weight", &cursor.cloth_weight, .{ .min = 0.05, .max = 20, .unit = .times });
        column.number("Bending stiffness", &cursor.cloth_stiffness, .{ .max = 1, .unit = .percent });
        column.number("Stretch", &cursor.cloth_stretch, .{ .max = 1, .unit = .percent });
        column.endBranch();
    }
    if (column.branch("Wind")) {
        column.number("Wind", &cursor.wind, .{ .max = 10, .unit = .times });
        column.compass("Wind direction", &cursor.wind_direction);
        column.number("Wind variation", &cursor.wind_variation, .{ .max = 5, .unit = .times });
        column.number("Wind veer", &cursor.wind_veer, .{ .max = 5, .unit = .times });
        column.number("Turbulence", &cursor.turbulence, .{ .max = 10, .unit = .times });
        column.endBranch();
    }
    if (column.branch("Air particles")) {
        column.number("Air density", &cursor.air_density, .{ .max = 20, .unit = .times });
        column.number("Air grid cells", &cursor.air_cells, .{ .min = 8, .max = 32, .unit = .count });
        column.toggle("Pole obstructs the air", &cursor.pole_obstructs_air);
        column.toggle("Show the air", &cursor.show_air);
        column.endBranch();
    }
    if (column.branch("Simulation")) {
        column.number("Gravity", &cursor.gravity, .{ .max = 5, .unit = .times });
        column.number("Simulation speed", &cursor.simulation_speed, .{ .min = 0.05, .max = 2, .unit = .times });
        column.endBranch();
    }
    column.endBranch();
}

fn tooltipSection(column: *ui.Column, tooltip: *Settings.Tooltip) void {
    column.toggle("Enable tooltip", &tooltip.enabled);
    column.toggle("Second line", &tooltip.second_line);
    column.note("The second line gives a country's continent or a sea's ocean.");
}

fn searchSection(column: *ui.Column, search: *Settings.Search) void {
    column.toggle("Keep search selected after enter", &search.keep_name);
    if (column.branch("Fly to target animation")) {
        column.number("Flight time", &search.flight_time, .{ .max = 6, .unit = .seconds });
        column.number("Mid-flight climb", &search.climb, .{ .max = 1.5 });
        column.endBranch();
    }
    if (column.branch("Arrival")) {
        var zoom: usize = @intFromEnum(search.zoom);
        column.choice("Zoom on arrival", &.{ "Fit the place to the window", "Zoom out only if it does not fit", "Keep the zoom" }, &zoom);
        search.zoom = @enumFromInt(zoom);
        if (search.zoom != .keep) {
            column.number("Share of the window a place fills", &search.fill, .{ .min = 0.2, .max = 1 });
            column.number("Share of a place's area kept in view", &search.coverage, .{ .min = 0.5, .max = 1 });
            column.number("Minimum altitude on arrival", &search.min_altitude, .{ .min = Camera.min_distance - 1, .max = 1, .unit = .altitude });
            column.number("Maximum altitude on arrival", &search.max_altitude, .{ .min = 1, .max = Camera.max_distance - 1, .unit = .altitude });
            column.number("Altitude on arrival at a city", &search.city_altitude, .{ .min = Camera.min_distance - 1, .max = 1, .unit = .altitude });
        }
        column.endBranch();
    }
    if (column.branch("Matches")) {
        column.toggle("Find countries", &search.countries);
        column.toggle("Find continents", &search.continents);
        column.toggle("Find seas, gulfs and straits", &search.seas);
        column.toggle("Find oceans", &search.oceans);
        column.toggle("Find lakes", &search.lakes);
        column.toggle("Find states and provinces", &search.regions);
        column.toggle("Find cities", &search.cities);
        column.toggle("Find countries and regions by their endonyms", &search.endonyms);
        column.number("Most matches listed", &search.most_matches, .{ .min = 3, .max = 15, .unit = .count });
        column.endBranch();
    }
}

fn startupSection(column: *ui.Column, startup: *Settings.Startup, config: *Settings.Config) void {
    column.toggle("Start where I left off", &config.remember_view);
    column.number("Intro time", &startup.flight_time, .{ .max = 6, .unit = .seconds });
    column.number("Turns", &startup.turns, .{ .max = 4, .unit = .count });
    column.number("Motion blur exposure", &startup.exposure, .{ .max = 0.2, .unit = .percent });
}

fn configSection(column: *ui.Column, settings: *Settings, menu: *Menu) void {
    column.number("Zoom speed", &settings.config.zoom_speed, .{ .min = 0.25, .max = 3 });
    column.toggle("Hide UI", &settings.config.hide_ui);
    if (settings.config.hide_ui) column.note("The gear and the magnifying glass show while the cursor is near the top-left corner.");
    column.toggle("Keep spinning after a drag", &settings.config.spin);
    if (settings.config.spin) column.number("Spin half-life", &settings.config.spin_half_life, .{ .max = 5, .unit = .seconds });
    column.number("Closest altitude", &settings.config.closest_altitude, .{ .min = Camera.min_distance - 1, .max = 1, .unit = .altitude });
    column.toggle("Show frames per second", &settings.config.show_fps);
    column.toggle("Cap frame rate at the display's refresh rate", &settings.config.cap_frame_rate);
    if (column.branch("Panels")) {
        const panels = &settings.panels;
        column.colorField("Surface colour", &panels.surface_color, style.panel_surface);
        column.colorField("Rim colour", &panels.rim_color, style.panel_rim);
        column.colorField("Highlight colour", &panels.highlight_color, style.panelHighlight(panels.surface_color orelse style.panel_surface));
        column.number("Opacity", &panels.opacity, .{ .max = 1, .unit = .percent });
        column.number("Rim width", &panels.rim_width, .{ .max = 10, .unit = .pixels });
        column.number("Corner cut", &panels.corner_cut, .{ .max = 100, .unit = .pixels });
        column.number("Glow width", &panels.glow_width, .{ .max = 200, .unit = .pixels });
        column.endBranch();
    }
    if (column.branch("Files")) {
        if (column.button("Save settings to a file")) menu.settings_file_requested = .save;
        if (column.button("Load settings from a file")) menu.settings_file_requested = .load;
        if (column.button("Reset all settings")) menu.settings_file_requested = .reset;
        column.note("Settings are kept in settings.json, next to the program.");
        if (column.button("Reset font atlases")) menu.atlases_deletion_requested = true;
        column.endBranch();
    }
    column.divider();
    if (column.button(documents.title)) menu.sources_requested = true;
    column.note("Credits and licences for the map data, height data, fonts, libraries and methods.");
}
