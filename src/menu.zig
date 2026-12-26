//! The settings menu.
//!
//! A gear button sits in the window's top-left corner. Clicking it drops
//! down a panel of section titles; clicking a title opens that section,
//! which grows to fill the height of the window. A section taller than the
//! space it gets can be scrolled with the wheel or its scrollbar.
//!
//! What is *in* each section is at the bottom of this file, one function
//! per section. The controls themselves are in ui.zig.

const std = @import("std");
const canvas_zig = @import("canvas.zig");
const ui = @import("ui.zig");
const style = @import("style.zig");
const Settings = @import("settings.zig").Settings;
const Font = @import("fonts.zig").Font;
const Camera = @import("camera.zig").Camera;
const Canvas = canvas_zig.Canvas;
const Rect = canvas_zig.Rect;
const Point = canvas_zig.Point;

pub const Section = enum { render, names, filter, search, config };
const section_count = @typeInfo(Section).@"enum".fields.len;
const titles = [section_count][]const u8{ "Render", "Names", "Filter", "Search", "Config" };

// Sizes, in logical pixels. (The search box, which stands beside the gear,
// goes by the first three as well.)
pub const margin = 12;
pub const gear_size = 40;
pub const panel_width = 330;
const header_height = 46;
const padding = 16;
const scrollbar_width = 6;
/// How far one notch of the wheel scrolls.
const wheel_step = 70;
/// Higher is snappier; see `ui.ease`.
const animation_speed = 14;

pub const Menu = struct {
    open: bool = false,
    expanded: ?Section = null,

    /// Animation. Each of these glides toward 1 when its thing is open and
    /// toward 0 when it is closed, and sizes are multiplied by it.
    openness: f32 = 0,
    section_openness: [section_count]f32 = @splat(0),

    scroll: [section_count]Scroll = @splat(.{}),
    /// The control the mouse button is holding, if any.
    held: ui.Held = null,
    /// Where the mouse was last frame while it rolls the lamp's ball.
    dragged_from: canvas_zig.Point = .{ 0, 0 },

    /// Where the menu was drawn last frame, so the app can tell whether a
    /// click belongs to the menu or to the globe.
    gear_area: Rect = .{},
    panel_area: Rect = .{},

    const Scroll = struct {
        /// How far the section's contents are shifted up, in pixels...
        offset: f32 = 0,
        /// ...and where that is gliding to.
        target: f32 = 0,
        /// While the scrollbar's thumb is dragged: where on the thumb the mouse holds it.
        grip: f32 = 0,
    };

    pub fn covers(menu: *const Menu, point: Point) bool {
        return menu.gear_area.contains(point) or menu.panel_area.contains(point);
    }

    /// Draws the menu and lets it react to the mouse. Returns true when a
    /// setting was changed. `fonts` are the fonts on offer for the names.
    pub fn frame(menu: *Menu, canvas: *Canvas, input: ui.Input, dt: f32, scale: f32, window: Point, settings: *Settings, fonts: []const Font) bool {
        const s = scale;
        var changed = false;
        defer if (!input.down) {
            menu.held = null;
        };

        // The gear button.
        const gear: Rect = .{ .x = margin * s, .y = margin * s, .w = gear_size * s, .h = gear_size * s };
        menu.gear_area = gear;
        const over_gear = menu.held == null and input.mouse != null and gear.contains(input.mouse.?);
        if (over_gear and input.pressed) menu.open = !menu.open;
        ui.ease(&menu.openness, if (menu.open) 1 else 0, animation_speed, dt);
        canvas.roundedRect(gear, 8 * s, if (over_gear) style.menu_button_hover else style.menu_background);
        drawGear(
            canvas,
            .{ gear.x + gear.w / 2, gear.y + gear.h / 2 },
            12 * s,
            menu.openness * std.math.pi / 2,
            if (over_gear or menu.open) style.menu_text_bright else style.menu_text,
        );

        for (&menu.section_openness, 0..) |*openness, i| {
            const is_expanded = menu.expanded != null and @intFromEnum(menu.expanded.?) == i;
            ui.ease(openness, if (is_expanded) 1 else 0, animation_speed, dt);
        }

        menu.panel_area = .{};
        if (menu.openness == 0) return false;

        // The panel is as tall as its titles, plus whatever share of the
        // remaining window height the open section has grown to claim.
        const top = gear.bottom() + 8 * s;
        const headers_height = header_height * section_count * s;
        const body_space = @max(window[1] - top - margin * s - headers_height, 0);
        var height = headers_height;
        for (menu.section_openness) |openness| height += openness * body_space;
        height = @min(height, headers_height + body_space);
        const panel: Rect = .{ .x = margin * s, .y = top, .w = panel_width * s, .h = height * menu.openness };
        menu.panel_area = panel;

        canvas.setClip(panel);
        defer canvas.setClip(null);
        canvas.roundedRect(panel, 10 * s, style.menu_background);

        var y = top;
        for (0..section_count) |i| {
            const section: Section = @enumFromInt(i);
            const openness = menu.section_openness[i];

            // The title, which opens and closes the section.
            const header: Rect = .{ .x = panel.x, .y = y, .w = panel.w, .h = header_height * s };
            y += header.h;
            const over_header = menu.held == null and input.mouse != null and header.contains(input.mouse.?) and panel.contains(input.mouse.?);
            if (over_header and input.pressed) menu.expanded = if (menu.expanded == section) null else section;
            if (over_header) {
                canvas.roundedRect(.{ .x = header.x + 5 * s, .y = header.y + 4 * s, .w = header.w - 10 * s, .h = header.h - 8 * s }, 6 * s, style.menu_header_hover);
            }
            canvas.textInRow(
                .{ .x = header.x + padding * s, .y = header.y, .w = header.w, .h = header.h },
                titles[i],
                if (over_header or openness > 0.5) style.menu_text_bright else style.menu_text,
            );
            // An arrow that points right when closed and turns down as the section opens.
            drawArrow(canvas, .{ header.right() - (padding + 6) * s, header.y + header.h / 2 }, 5 * s, openness * std.math.pi / 2, style.menu_text_dim);

            // The section's contents.
            const body: Rect = .{ .x = panel.x, .y = y, .w = panel.w, .h = openness * body_space };
            y += body.h;
            if (body.h < 1) continue;
            const visible = body.intersect(panel);
            canvas.setClip(visible);
            defer canvas.setClip(panel);
            canvas.rect(body, style.menu_body);

            const scroll = &menu.scroll[i];
            var column: ui.Column = .{
                .canvas = canvas,
                .input = input,
                .scale = s,
                .x = body.x + padding * s,
                .y = body.y + padding / 2 * s - scroll.offset,
                .width = body.w - (padding * 2 + scrollbar_width) * s,
                .visible = visible,
                .held = &menu.held,
                .dragged_from = &menu.dragged_from,
            };
            switch (section) {
                .render => renderSection(&column, &settings.render),
                .names => namesSection(&column, &settings.names, fonts),
                .filter => filterSection(&column, &settings.filter),
                .search => searchSection(&column, &settings.search),
                .config => configSection(&column, settings),
            }
            changed = changed or column.changed;

            const content_height = column.y + scroll.offset - body.y + padding / 2 * s;
            menu.scrollBody(canvas, input, scroll, body, visible, content_height, s, dt);
        }
        return changed;
    }

    /// Handles the wheel and the scrollbar for one section's contents.
    fn scrollBody(menu: *Menu, canvas: *Canvas, input: ui.Input, scroll: *Scroll, body: Rect, visible: Rect, content_height: f32, s: f32, dt: f32) void {
        const max_offset = @max(content_height - body.h, 0);
        const over = input.mouse != null and visible.contains(input.mouse.?);
        if (over) scroll.target -= input.wheel * wheel_step * s;

        const track: Rect = .{ .x = body.right() - (scrollbar_width + 5) * s, .y = body.y + 5 * s, .w = scrollbar_width * s, .h = body.h - 10 * s };
        const thumb_height = @max(track.h * body.h / @max(content_height, 1), 28 * s);
        const travel = track.h - thumb_height;
        const scrollable = max_offset > 0 and travel > 1;

        if (scrollable) {
            const id = @intFromPtr(scroll);
            const thumb_y = track.y + travel * scroll.offset / max_offset;
            // A wider strip than the bar itself, to be easy to hit.
            const strip: Rect = .{ .x = track.x - 8 * s, .y = track.y, .w = track.w + 13 * s, .h = track.h };
            if (menu.held == null and over and input.pressed and strip.contains(input.mouse.?)) {
                menu.held = id;
                // Grabbing the thumb holds it where it was grabbed; clicking
                // elsewhere on the bar brings the thumb's middle there.
                const mouse_y = input.mouse.?[1];
                scroll.grip = if (mouse_y >= thumb_y and mouse_y < thumb_y + thumb_height) mouse_y - thumb_y else thumb_height / 2;
            }
            if (menu.held == id) {
                if (input.mouse) |mouse| {
                    scroll.target = std.math.clamp((mouse[1] - scroll.grip - track.y) / travel, 0, 1) * max_offset;
                    scroll.offset = scroll.target;
                }
            }
        }

        scroll.target = std.math.clamp(scroll.target, 0, max_offset);
        ui.ease(&scroll.offset, scroll.target, 18, dt);
        scroll.offset = std.math.clamp(scroll.offset, 0, max_offset);

        if (scrollable) {
            const holding = menu.held == @intFromPtr(scroll);
            const thumb: Rect = .{ .x = track.x, .y = track.y + travel * scroll.offset / max_offset, .w = track.w, .h = thumb_height };
            canvas.roundedRect(track, track.w / 2, style.menu_scroll_track);
            canvas.roundedRect(thumb, track.w / 2, if (holding) style.menu_text else style.menu_scroll_thumb);
        }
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

/// A small arrowhead pointing right, turned clockwise by `rotation`.
fn drawArrow(canvas: *Canvas, center: Point, size: f32, rotation: f32, color: canvas_zig.Color) void {
    const shape = [3]Point{ .{ -0.6, -1 }, .{ 0.8, 0 }, .{ -0.6, 1 } };
    var corners: [3]Point = undefined;
    for (shape, &corners) |from, *to| {
        to.* = .{
            center[0] + (from[0] * @cos(rotation) - from[1] * @sin(rotation)) * size,
            center[1] + (from[0] * @sin(rotation) + from[1] * @cos(rotation)) * size,
        };
    }
    canvas.triangle(corners[0], corners[1], corners[2], color);
}

// ---------------------------------------------------------------------------
// What is in each section.

fn renderSection(column: *ui.Column, render: *Settings.Render) void {
    column.slider("Brightness", &render.brightness, .{ .min = 0.3, .max = 1.2 });
    column.slider("Colour strength", &render.color_strength, .{ .max = 1.5 });
    column.divider();
    column.toggle("Country colours", &render.country_colors);
    column.toggle("Borders and coastlines", &render.borders);
    column.slider("Line width", &render.border_width, .{ .min = 0.5, .max = 3 });
    column.divider();
    // The arrows under these sliders move the ends of their ranges.
    column.slider("Mountain height", &render.land_height, .{ .max = 500, .unit = .times, .range = &render.land_height_range });
    // Without its floor the sea is plain flat water, and the floor's own
    // settings have nothing to act on.
    column.toggle("Sea floor", &render.sea_floor);
    if (render.sea_floor) {
        column.slider("Sea floor depth", &render.sea_depth, .{ .max = 500, .unit = .times, .range = &render.sea_depth_range });
        column.toggle("Sea floor as a mesh", &render.sea_mesh);
    }
    column.divider();
    // One switch for everything that comes of lighting the height map:
    // the detail of the slopes, the light and the shadows.
    column.toggle("Terrain lighting", &render.terrain_lighting);
    if (render.terrain_lighting) {
        column.slider("Lighting intensity", &render.lighting_intensity, .{});
        // The ball is the globe as the camera sees it, with the lamp
        // standing on it: roll it to move the lamp.
        column.lamp("Lamp", &render.lamp_direction, &render.lamp_height, 1 - render.lighting_intensity);
    }
    column.divider();
    column.slider("Grid lines", &render.grid, .{});
    column.slider("Glow around the globe", &render.glow, .{});
    column.divider();
    if (render.map_image.len == 0) {
        column.note("To wrap a map picture around the globe, drop its file on the window.");
    } else {
        var line: [300]u8 = undefined;
        column.note(std.fmt.bufPrint(&line, "Map picture: {s}", .{std.fs.path.basename(render.map_image)}) catch "Map picture");
        if (column.button("Back to the built-in map")) {
            render.map_image = "";
            render.country_colors = true;
            render.borders = true;
            column.changed = true;
        }
    }
}

fn namesSection(column: *ui.Column, names: *Settings.Names, fonts: []const Font) void {
    column.toggle("Country names", &names.show);
    column.toggle("Endonyms (names in own language)", &names.endonyms);
    if (names.endonyms) column.note("English is kept where no font here has the letters.");
    column.toggle("In capitals", &names.capitals);
    column.slider("Opacity", &names.strength, .{});
    column.slider("Halo", &names.halo, .{});
    column.slider("Minimum size on screen", &names.smallest, .{ .min = 4, .max = 30, .unit = .pixels });
    column.toggle("Drape over the terrain", &names.drape);
    column.divider();

    // How each name is fitted to its country; see labels.zig.
    column.slider("Baseline smoothing", &names.smoothing, .{ .min = 0.01, .max = 0.3 });
    column.slider("Baseline end trim (of the width there)", &names.end_trim, .{ .max = 4 });
    column.slider("Maximum turn along a name", &names.max_turn, .{ .max = 180, .unit = .degrees });
    column.slider("Maximum turn per letter", &names.max_turn_per_letter, .{ .max = 45, .unit = .degrees });
    column.slider("Maximum tilt from level", &names.max_tilt, .{ .max = 90, .unit = .degrees });
    column.slider("Height limit on a bend (of its radius)", &names.bend_limit, .{ .min = 0.1, .max = 1.5 });
    column.slider("Bounds overlap past the border", &names.overlap, .{ .max = 0.5 });
    column.slider("Margin", &names.margin, .{ .max = 0.8 });
    column.slider("Maximum letter height", &names.tallest, .{ .min = 0.05, .max = 1 });
    column.slider("Weight of span against letter height", &names.span_weight, .{});
    column.slider("Maximum letter spacing (of letter height)", &names.max_spacing, .{ .max = 4 });
    column.toggle("Show medial axes and bounds", &names.show_fit);
    if (names.show_fit) column.note("Grey: medial axis. Blue: baseline. Red: text bounds.");
    column.divider();

    var font: usize = fonts.len;
    for (fonts, 0..) |candidate, i| {
        if (std.mem.eql(u8, candidate.name, names.font)) font = i;
    }
    var font_names: [64][]const u8 = undefined;
    const count = @min(fonts.len, font_names.len);
    for (font_names[0..count], fonts[0..count]) |*name, candidate| name.* = candidate.name;
    column.choice("Font", font_names[0..count], &font);
    if (font < count) names.font = fonts[font].name;
    column.note("To add a font, put its .ttf file in the assets/fonts folder.");
}

fn filterSection(column: *ui.Column, filter: *Settings.Filter) void {
    column.toggle("Name what the cursor is on", &filter.name_tag);
    column.divider();
    column.toggle("Countries", &filter.countries);
    column.toggle("Seas, gulfs and bays", &filter.seas);
    column.toggle("Oceans", &filter.oceans);
    column.toggle("Lakes", &filter.lakes);
    column.divider();
    column.toggle("Second line", &filter.second_line);
    column.note("The second line gives a country's continent or a sea's ocean.");
}

fn searchSection(column: *ui.Column, search: *Settings.Search) void {
    column.slider("Flight time", &search.flight_time, .{ .max = 6, .unit = .seconds });
    column.slider("Mid-flight climb (of the distance)", &search.climb, .{ .max = 1.5 });
    column.divider();
    var zoom: usize = @intFromEnum(search.zoom);
    column.choice("Zoom on arrival", &.{ "Fit the place to the window", "Zoom out only if it does not fit", "Keep the zoom" }, &zoom);
    search.zoom = @enumFromInt(zoom);
    if (search.zoom != .keep) {
        column.slider("Share of the window a place fills", &search.fill, .{ .min = 0.2, .max = 1 });
        column.slider("Share of a place's area kept in view", &search.coverage, .{ .min = 0.5, .max = 1 });
        column.slider("Minimum altitude on arrival", &search.min_altitude, .{ .min = Camera.min_distance - 1, .max = 1, .unit = .altitude });
        column.slider("Maximum altitude on arrival", &search.max_altitude, .{ .min = 1, .max = Camera.max_distance - 1, .unit = .altitude });
    }
    column.divider();
    column.toggle("Find countries", &search.countries);
    column.toggle("Find continents", &search.continents);
    column.toggle("Find seas, gulfs and straits", &search.seas);
    column.toggle("Find oceans", &search.oceans);
    column.toggle("Find lakes", &search.lakes);
    column.toggle("Find countries by their endonyms", &search.endonyms);
    column.slider("Most matches listed", &search.most_matches, .{ .min = 3, .max = 15, .unit = .count });
    column.note("Click the box beside the gear, or press / or Ctrl+F, and type a name. Enter flies to the first match; the arrow keys choose another.");
}

fn configSection(column: *ui.Column, settings: *Settings) void {
    column.slider("Zoom speed", &settings.config.zoom_speed, .{ .min = 0.25, .max = 3 });
    column.toggle("Keep spinning after a drag", &settings.config.spin);
    column.toggle("Start where I left off", &settings.config.remember_view);
    column.toggle("Show frames per second", &settings.config.show_fps);
    column.divider();
    if (column.button("Reset all settings")) {
        const view = settings.last_view;
        settings.* = .{ .last_view = view };
        column.changed = true;
    }
    column.note("Settings are kept in settings.json, next to the program.");
}
