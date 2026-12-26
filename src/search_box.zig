//! The search box beside the gear: type the name of a place, and the
//! places it could be are listed underneath, best match first.
//!
//! Like the menu, the box is drawn and reacts to the mouse in one call a
//! frame (`frame`), which returns a place on the frame one is chosen. The
//! keyboard reaches it between frames, through `insert` and `press`, for
//! as long as it is `focused`. Which names match is in places.zig.
//!
//! Text can be typed with an input method editor (ime.zig), as Japanese
//! is: what is being composed is shown after what has been typed,
//! underlined, and joins it once it is settled on.

const std = @import("std");
const canvas_zig = @import("canvas.zig");
const ui = @import("ui.zig");
const style = @import("style.zig");
const menu = @import("menu.zig");
const places = @import("places.zig");
const Canvas = canvas_zig.Canvas;
const Rect = canvas_zig.Rect;
const Point = canvas_zig.Point;

// Sizes, in logical pixels.
const gap = 8;
const row_height = 34;
const text_left = 40;
/// The longest the list of matches can be made in the settings.
pub const most_matches = 15;

pub const Key = enum { enter, up, down, backspace, clear };

pub const SearchBox = struct {
    /// What has been typed, as UTF-8.
    text: [places.longest_typed]u8 = undefined,
    length: usize = 0,
    /// Whether the keyboard is typing into the box.
    focused: bool = false,
    /// The text is the name of the place last gone to, left on show: the
    /// next letter typed starts a new name.
    shows_result: bool = false,
    /// Which of the listed matches Enter goes to.
    chosen: usize = 0,
    /// Enter was pressed since the last frame.
    entered: bool = false,
    /// The key that gave the box the keyboard is still to arrive as a
    /// typed character ("/"), which is not meant to go in the box.
    skip_character: bool = false,
    /// Seconds since the last keystroke, for the caret's blinking.
    since_key: f32 = 0,
    /// Where the mouse was last frame: resting on the list, it does not
    /// take the choice back from the arrow keys.
    last_mouse: ?Point = null,
    /// The text an input method editor is composing, for the app to set
    /// before each frame; and where the box drew it, for the editor's list
    /// of candidates to go beside.
    composing: []const u8 = "",
    composing_area: Rect = .{},

    /// Where the box and its list were drawn last frame, so the app can
    /// tell whether a click belongs to them or to the globe.
    bar_area: Rect = .{},
    list_area: Rect = .{},

    pub fn covers(box: *const SearchBox, point: Point) bool {
        return box.bar_area.contains(point) or box.list_area.contains(point);
    }

    /// Gives the box the keyboard. `by_key` says a key did it, whose
    /// character is on its way.
    pub fn focus(box: *SearchBox, by_key: bool) void {
        box.focused = true;
        box.skip_character = by_key;
        box.since_key = 0;
    }

    /// A character was typed.
    pub fn insert(box: *SearchBox, code_point: u32) void {
        if (box.skip_character) {
            box.skip_character = false;
            return;
        }
        const is_control_code = code_point < 0x20 or (code_point >= 0x7F and code_point < 0xA0);
        if (is_control_code or code_point > 0x10FFFF) return;
        if (box.shows_result) box.length = 0;
        var bytes: [4]u8 = undefined;
        const count = std.unicode.utf8Encode(@intCast(code_point), &bytes) catch return;
        if (box.length + count > box.text.len) return;
        @memcpy(box.text[box.length..][0..count], bytes[0..count]);
        box.length += count;
        box.edited();
    }

    pub fn press(box: *SearchBox, key: Key) void {
        switch (key) {
            .enter => box.entered = true,
            .up => box.chosen -|= 1,
            .down => box.chosen += 1, // `frame` stops it at the end of the list
            .clear => {
                box.length = 0;
                box.edited();
            },
            .backspace => {
                if (box.shows_result) box.length = 0;
                // One whole character: all the bytes of it.
                while (box.length > 0) {
                    box.length -= 1;
                    if (box.text[box.length] & 0xC0 != 0x80) break;
                }
                box.edited();
            },
        }
        box.since_key = 0;
    }

    fn edited(box: *SearchBox) void {
        box.shows_result = false;
        box.chosen = 0;
        box.since_key = 0;
    }

    /// Draws the box and its list and lets them react to the mouse.
    /// Returns the place (as an index into `all`) on the frame one is
    /// chosen, with Enter or a click. `most` is how many matches to list.
    pub fn frame(box: *SearchBox, canvas: *Canvas, input: ui.Input, dt: f32, scale: f32, all: []const places.Place, wanted: places.Wanted, most: usize) ?u32 {
        const s = scale;
        const font = canvas.font;
        defer {
            box.entered = false;
            box.skip_character = false;
            box.last_mouse = input.mouse;
        }
        box.since_key += dt;

        // The box: as tall as the gear, and as wide as the menu's panel
        // that opens under the two of them.
        const bar: Rect = .{
            .x = (menu.margin + menu.gear_size + gap) * s,
            .y = menu.margin * s,
            .w = (menu.panel_width - menu.gear_size - gap) * s,
            .h = menu.gear_size * s,
        };
        box.bar_area = bar;
        const over_bar = input.mouse != null and bar.contains(input.mouse.?);
        // A cross at the right-hand end empties the box.
        const cross: Rect = .{ .x = bar.right() - bar.h, .y = bar.y, .w = bar.h, .h = bar.h };
        const over_cross = box.length > 0 and input.mouse != null and cross.contains(input.mouse.?);
        if (over_bar and input.pressed) {
            box.focus(false);
            if (over_cross) box.press(.clear);
        }

        const background = solid(if (over_bar and !box.focused) style.menu_button_hover else style.menu_background);
        if (box.focused) {
            const ring = 1.5 * s;
            canvas.roundedRect(.{ .x = bar.x - ring, .y = bar.y - ring, .w = bar.w + ring * 2, .h = bar.h + ring * 2 }, 8 * s + ring, style.menu_accent);
        }
        canvas.roundedRect(bar, 8 * s, background);

        // A magnifying glass.
        const lens: Point = .{ bar.x + 19 * s, bar.y + bar.h / 2 - 1.5 * s };
        const glass_color = if (box.focused or over_bar) style.menu_text_bright else style.menu_text;
        canvas.line(.{ lens[0] + 4 * s, lens[1] + 4 * s }, .{ lens[0] + 10 * s, lens[1] + 10 * s }, 2.2 * s, glass_color);
        canvas.disc(lens, 7 * s, glass_color);
        canvas.disc(lens, 5 * s, background);

        // What has been typed, or what to type. Starting to compose a new
        // name replaces the last place's, as typing a letter does.
        if (box.composing.len > 0 and box.shows_result) box.press(.clear);
        const typed = box.text[0..box.length];
        const text_area: Rect = .{
            .x = bar.x + text_left * s,
            .y = bar.y,
            .w = (if (box.length > 0) cross.x else bar.right() - 10 * s) - (bar.x + text_left * s),
            .h = bar.h,
        };
        canvas.setClip(text_area);
        if (box.length == 0 and box.composing.len == 0) {
            canvas.textInRow(text_area, "Search for a place", style.menu_text_dim);
        }
        // A name too long for the box is shown by its end, where the typing is.
        const typed_width = font.measure(typed);
        const composing_width = font.measure(box.composing);
        const text_width = typed_width + composing_width;
        const caret_room = 3 * s;
        const text_x = text_area.x + @min(text_area.w - caret_room - text_width, 0);
        const line_top = bar.y + (bar.h - font.line_height) / 2;
        if (box.shows_result and box.focused) {
            canvas.rect(.{ .x = text_x - 2 * s, .y = line_top, .w = text_width + 4 * s, .h = font.line_height }, style.withAlpha(style.menu_accent, 0.45));
        }
        canvas.text(text_x, line_top, typed, style.menu_text_bright);
        box.composing_area = .{ .x = @max(text_x + typed_width, text_area.x), .y = bar.y, .w = @max(composing_width, 1), .h = bar.h };
        if (box.composing.len > 0) {
            canvas.text(text_x + typed_width, line_top, box.composing, style.menu_text_bright);
            canvas.rect(.{ .x = text_x + typed_width, .y = line_top + font.line_height - 2 * s, .w = composing_width, .h = @max(1, @round(1.5 * s)) }, style.menu_text);
            box.since_key = 0; // the caret stays lit
        }
        const caret_shows = box.focused and !box.shows_result and @mod(box.since_key, 1.0) < 0.55;
        if (caret_shows) {
            canvas.rect(.{ .x = @round(text_x + text_width + 1 * s), .y = line_top + 1 * s, .w = @max(1, @round(1.5 * s)), .h = font.line_height - 2 * s }, style.menu_text_bright);
        }
        canvas.setClip(null);

        if (box.length > 0) {
            const centre: Point = .{ cross.x + cross.w / 2, cross.y + cross.h / 2 };
            const arm = 4.5 * s;
            const color = if (over_cross) style.menu_text_bright else style.menu_text_dim;
            canvas.line(.{ centre[0] - arm, centre[1] - arm }, .{ centre[0] + arm, centre[1] + arm }, 1.8 * s, color);
            canvas.line(.{ centre[0] - arm, centre[1] + arm }, .{ centre[0] + arm, centre[1] - arm }, 1.8 * s, color);
        }

        // The list of matches, while a name is being typed.
        box.list_area = .{};
        if (!box.focused or box.length == 0 or box.shows_result) return null;

        var buffer: [most_matches]places.Match = undefined;
        const matches = places.find(all, typed, wanted, buffer[0..std.math.clamp(most, 1, most_matches)]);
        box.chosen = @min(box.chosen, matches.len -| 1);

        const rows: f32 = @floatFromInt(@max(matches.len, 1));
        const list: Rect = .{ .x = bar.x, .y = bar.bottom() + gap * s, .w = bar.w, .h = (rows * row_height + 8) * s };
        box.list_area = list;
        canvas.roundedRect(list, 8 * s, solid(style.menu_background));
        if (matches.len == 0) {
            canvas.textInRow(.{ .x = list.x + 14 * s, .y = list.y, .w = list.w, .h = list.h }, "No place has that name", style.menu_text_dim);
            return null;
        }

        const mouse_moved = input.mouse != null and (box.last_mouse == null or box.last_mouse.?[0] != input.mouse.?[0] or box.last_mouse.?[1] != input.mouse.?[1]);
        var clicked: ?usize = null;
        for (matches, 0..) |match, i| {
            const row: Rect = .{ .x = list.x + 4 * s, .y = list.y + (4 + @as(f32, @floatFromInt(i)) * row_height) * s, .w = list.w - 8 * s, .h = row_height * s };
            const over = input.mouse != null and row.contains(input.mouse.?);
            if (over and mouse_moved) box.chosen = i;
            if (over and input.pressed) clicked = i;
            if (box.chosen == i) canvas.roundedRect(row, 6 * s, style.menu_button);

            // The name on the left and what kind of place it is on the right.
            const place = all[match.place];
            const inside: Rect = .{ .x = row.x + 10 * s, .y = row.y, .w = row.w - 20 * s, .h = row.h };
            const kind = place.kind.label();
            canvas.textRightInRow(inside, kind, style.menu_text_dim);
            const name_area: Rect = .{ .x = inside.x, .y = inside.y, .w = inside.w - font.measure(kind) - 10 * s, .h = inside.h };
            canvas.setClip(name_area);
            canvas.textInRow(name_area, place.name, if (box.chosen == i) style.menu_text_bright else style.menu_text);
            // Found by its own name for itself: say what that is, if some
            // font can.
            if (match.by_endonym and font.canWrite(place.endonym)) {
                const after: Rect = .{ .x = name_area.x + font.measure(place.name) + 10 * s, .y = name_area.y, .w = name_area.w, .h = name_area.h };
                canvas.textInRow(after, place.endonym, style.menu_text_dim);
            }
            canvas.setClip(null);
        }

        const went_to = clicked orelse if (box.entered) box.chosen else return null;
        const place = matches[went_to].place;
        box.show(all[place].name);
        return place;
    }

    /// Leaves a place's name in the box, to say where the globe has gone.
    fn show(box: *SearchBox, name: []const u8) void {
        box.length = @min(name.len, box.text.len);
        // Not half of a character.
        while (box.length > 0 and box.length < name.len and name[box.length] & 0xC0 == 0x80) box.length -= 1;
        @memcpy(box.text[0..box.length], name[0..box.length]);
        box.shows_result = true;
        box.chosen = 0;
    }
};

/// The colour with nothing showing through it.
fn solid(color: style.Color) style.Color {
    return style.withAlpha(color, 1);
}
