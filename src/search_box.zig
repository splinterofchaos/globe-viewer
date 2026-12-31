//! The search box beside the gear: type the name of a place, and the
//! places it could be are listed underneath, best match first. While it
//! is empty and without the keyboard, it is shut to a button the size of
//! the gear, which shows only the magnifying glass.
//!
//! Like the menu, the box is drawn and reacts to the mouse in one call a
//! frame (`frame`), which returns a place on the frame one is chosen. The
//! keyboard reaches it between frames, through `insert` and `press`, for
//! as long as it is `focused`, and the clipboard through `paste`. Which
//! names match is in places.zig.
//!
//! The text is a single-line edit control: caret, selection, undo and
//! word boundaries are text_field.zig's; this file maps the mouse onto
//! them (click, Shift+click, drag, double click for a word, triple click
//! for everything) and scrolls the text to keep the caret in view.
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
const text_field = @import("text_field.zig");
const Canvas = canvas_zig.Canvas;
const Rect = canvas_zig.Rect;
const Point = canvas_zig.Point;

// Sizes, in logical pixels.
const gap = 8;
const row_height = 34;
const text_left = 40;
/// The longest the list of matches can be made in the settings.
pub const most_matches = 15;

/// Two presses within this long, at one place, are a double click.
const double_click_seconds = 0.5;
/// A drag held past an end of the box scrolls a cluster this often.
const drag_scroll_seconds = 0.03;

/// Enter, and Up and Down for the list of matches; `clear` empties the
/// box; the rest are the edit control's own keys.
pub const Key = union(enum) { enter, up, down, clear, edit: text_field.Key };
pub const Modifiers = text_field.Modifiers;

const Field = text_field.TextField(places.longest_typed);

/// What a drag on the text selects by: set by the press that began it.
const Selecting = enum { clusters, words, all };

pub const SearchBox = struct {
    /// What has been typed, with its caret, selection and undo history.
    field: Field = .{},
    /// Whether the keyboard is typing into the box.
    focused: bool = false,
    /// The text is the name of the place last gone to, left on show, and
    /// not edited since: no matches are listed for it, and it is selected
    /// whole when the box gets the keyboard, so that typing replaces it.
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
    /// How far the text is scrolled to the left, in pixels.
    scroll: f32 = 0,
    /// A drag begun on the text is selecting, by this unit; `drag_origin`
    /// is the word the double click chose, which stays selected.
    selecting: ?Selecting = null,
    drag_origin: text_field.Range = .{ .start = 0, .end = 0 },
    since_drag_scroll: f32 = 0,
    /// How many presses have followed one another quickly at `press_at`.
    clicks: u8 = 0,
    since_press: f32 = 0,
    press_at: Point = .{ 0, 0 },
    /// The mouse is over the text, for the app to show an I-beam.
    over_text: bool = false,
    /// How far the box is drawn out from the glass, 0 to 1: it shuts
    /// while it is empty and without the keyboard.
    openness: f32 = 0,
    /// How far the box is slid into the window, 0 to 1; set by the app
    /// ("Hide UI"). At 0 it is neither drawn nor reacts.
    reveal: f32 = 1,

    /// Where the box and its list were drawn last frame, so the app can
    /// tell whether a click belongs to them or to the globe.
    bar_area: Rect = .{},
    list_area: Rect = .{},

    pub fn covers(box: *const SearchBox, point: Point) bool {
        return box.bar_area.contains(point) or box.list_area.contains(point);
    }

    /// Whether the box is drawn out from the glass: it holds text, or has
    /// the keyboard.
    pub fn isOpen(box: *const SearchBox) bool {
        return box.focused or box.field.length > 0 or box.composing.len > 0;
    }

    pub fn text(box: *const SearchBox) []const u8 {
        return box.field.text();
    }

    /// The selected text, for the clipboard.
    pub fn selected(box: *const SearchBox) []const u8 {
        return box.field.selected();
    }

    /// Gives the box the keyboard. `by_key` says a key did it, whose
    /// character is on its way.
    pub fn focus(box: *SearchBox, by_key: bool) void {
        // As Ctrl+F does in a browser, a key that brings the keyboard here
        // selects what was left, so that typing replaces it; a click does
        // so only for the name of the place last gone to.
        if (!box.focused and (by_key or box.shows_result)) box.field.selectAll();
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
        if (box.field.typeCodepoint(@intCast(code_point))) box.edited();
    }

    /// Puts the clipboard's text in place of the selection: its first
    /// non-blank line, without the white space around it, cut to what the
    /// box holds. Takes the keyboard, as a click on the box does.
    pub fn paste(box: *SearchBox, clipboard: []const u8) void {
        box.focus(false);
        const line = firstLine(clipboard);
        if (line.len == 0 or !std.unicode.utf8ValidateSlice(line)) return;
        var cleaned: [places.longest_typed]u8 = undefined;
        var length: usize = 0;
        var rest = line;
        while (rest.len > 0) {
            const count = std.unicode.utf8ByteSequenceLength(rest[0]) catch unreachable;
            const is_control_code = rest[0] < 0x20 or rest[0] == 0x7F or (rest[0] == 0xC2 and rest[1] < 0xA0);
            if (!is_control_code) {
                if (length + count > cleaned.len) break;
                @memcpy(cleaned[length..][0..count], rest[0..count]);
                length += count;
            }
            rest = rest[count..];
        }
        if (box.field.insert(cleaned[0..length])) box.edited();
    }

    /// Erases the selection, after the app has put it on the clipboard.
    pub fn cut(box: *SearchBox) void {
        if (box.field.hasSelection() and box.field.erase(.backward, false)) box.edited();
    }

    pub fn press(box: *SearchBox, key: Key, held: Modifiers) void {
        const field = &box.field;
        switch (key) {
            .enter => box.entered = true,
            .up => box.chosen -|= 1,
            .down => box.chosen += 1, // `frame` stops it at the end of the list
            .edit => |edit| if (field.press(edit, held)) box.edited(),
            .clear => {
                field.selectAll();
                _ = field.erase(.backward, false);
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

    /// The cluster boundary nearest to `x`, in pixels from the start of
    /// the text.
    fn offsetAt(box: *const SearchBox, font: anytype, x: f32) usize {
        const typed = box.field.text();
        var offset: usize = 0;
        var left: f32 = 0;
        while (offset < typed.len) {
            const after = box.field.next(offset);
            const right = left + font.measure(typed[offset..after]);
            if (x < (left + right) / 2) return offset;
            offset = after;
            left = right;
        }
        return typed.len;
    }

    /// A press on the text: the first puts the caret there (or, with
    /// Shift, extends the selection to there), a second selects the word
    /// and a third everything. A drag that follows selects by that unit.
    fn pressText(box: *SearchBox, font: anytype, mouse: Point, x: f32, extend: bool, tolerance: f32) void {
        const at_same_place = @abs(mouse[0] - box.press_at[0]) <= tolerance and @abs(mouse[1] - box.press_at[1]) <= tolerance;
        const follows = box.since_press < double_click_seconds and at_same_place and box.clicks < 3;
        box.clicks = if (follows) box.clicks + 1 else 1;
        const offset = box.offsetAt(font, x);
        switch (box.clicks) {
            1 => {
                box.field.moveTo(offset, extend);
                box.selecting = .clusters;
            },
            2 => {
                box.drag_origin = box.field.wordAt(offset);
                box.field.select(box.drag_origin);
                box.selecting = .words;
            },
            else => {
                box.field.selectAll();
                box.selecting = .all;
            },
        }
    }

    /// The mouse has moved with the button held since a press on the text.
    fn dragText(box: *SearchBox, offset: usize) void {
        const field = &box.field;
        switch (box.selecting orelse return) {
            .clusters => field.moveTo(offset, true),
            .words => {
                const word = field.wordAt(offset);
                if (offset < box.drag_origin.start) {
                    field.anchor = box.drag_origin.end;
                    field.moveTo(word.start, true);
                } else {
                    field.anchor = box.drag_origin.start;
                    field.moveTo(@max(word.end, box.drag_origin.end), true);
                }
            },
            .all => {},
        }
    }

    /// Draws the box and its list and lets them react to the mouse.
    /// Returns the place (as an index into `all`) on the frame one is
    /// chosen, with Enter or a click. `most` is how many matches to list.
    /// `keep_name` leaves that place's name in the box; otherwise the box
    /// is emptied and shuts.
    pub fn frame(box: *SearchBox, canvas: *Canvas, input: ui.Input, dt: f32, scale: f32, all: []const places.Place, wanted: places.Wanted, most: usize, keep_name: bool) ?u32 {
        const s = scale;
        const font = canvas.font;
        defer {
            box.entered = false;
            box.skip_character = false;
            box.last_mouse = input.mouse;
        }
        box.since_key += dt;

        // The box: as tall as the gear, and when open as wide as the
        // menu's panel that opens under the two of them. Shut, it is a
        // square like the gear.
        const is_open = box.isOpen();
        ui.ease(&box.openness, if (is_open) 1 else 0, menu.animation_speed, dt);
        if (box.reveal == 0) {
            box.bar_area = .{};
            box.list_area = .{};
            box.over_text = false;
            return null;
        }
        const open_width = menu.panel_width - menu.gear_size - gap;
        const bar: Rect = .{
            .x = (menu.margin + menu.gear_size + gap) * s,
            .y = menu.topEdge(box.reveal, s),
            .w = (menu.gear_size + (open_width - menu.gear_size) * box.openness) * s,
            .h = menu.gear_size * s,
        };
        box.bar_area = bar;
        const over_bar = input.mouse != null and bar.contains(input.mouse.?);
        // A cross at the right-hand end empties the box, which shuts it.
        const cross: Rect = .{ .x = bar.right() - bar.h, .y = bar.y, .w = bar.h, .h = bar.h };
        const over_cross = box.field.length > 0 and input.mouse != null and cross.contains(input.mouse.?);

        // Starting to compose replaces the selection, as typing does.
        if (box.composing.len > 0 and box.field.hasSelection()) {
            if (box.field.erase(.backward, false)) box.edited();
        }

        // The mouse on the text. Where the text starts is as it was drawn
        // last frame, which is what was clicked on.
        const text_left_edge = bar.x + text_left * s;
        const text_right_edge = if (box.field.length > 0) cross.x else bar.right() - 10 * s;
        box.over_text = is_open and over_bar and !over_cross and input.mouse.?[0] >= text_left_edge - 4 * s;
        box.since_press += dt;
        if (!input.down) box.selecting = null;
        if (over_bar and input.pressed) {
            const mouse = input.mouse.?;
            const had_keyboard = box.focused;
            if (over_cross) {
                // The cross is not a way into the box: it gives the
                // keyboard up as well.
                box.press(.clear, .{});
                box.focused = false;
            } else {
                box.focus(false);
                if (!had_keyboard and box.shows_result) {
                    // The click that gives the box the keyboard leaves the
                    // last place's name selected, as `focus` has it.
                    box.clicks = 1;
                } else if (box.composing.len == 0) {
                    box.pressText(font, mouse, mouse[0] - text_left_edge + box.scroll, input.shift, 4 * s);
                }
            }
            box.since_press = 0;
            box.press_at = mouse;
        } else if (box.selecting != null and input.mouse != null) {
            const x = input.mouse.?[0];
            box.since_drag_scroll += dt;
            if (x >= text_left_edge and x <= text_right_edge) {
                box.dragText(box.offsetAt(font, x - text_left_edge + box.scroll));
            } else if (box.since_drag_scroll >= drag_scroll_seconds) {
                // Past an end of the box, the selection grows a cluster at
                // a time, and the text scrolls after the caret.
                box.since_drag_scroll = 0;
                box.dragText(if (x < text_left_edge) box.field.prev(box.field.caret) else box.field.next(box.field.caret));
            }
            box.since_key = 0;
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

        // What has been typed, or what to type. Text being composed goes
        // in at the caret.
        const typed = box.field.text();
        const text_area: Rect = .{ .x = text_left_edge, .y = bar.y, .w = @max(text_right_edge - text_left_edge, 0), .h = bar.h };
        canvas.setClip(text_area);
        // Not while the emptied box is shutting, where it has no keyboard.
        if (box.focused and typed.len == 0 and box.composing.len == 0) {
            canvas.textInRow(text_area, "Search for a place", style.menu_text_dim);
        }
        const before_caret = typed[0..box.field.caret];
        const after_caret = typed[box.field.caret..];
        const before_width = font.measure(before_caret);
        const composing_width = font.measure(box.composing);
        const text_width = before_width + composing_width + font.measure(after_caret);
        const caret_x = before_width + composing_width;

        // A name too long for the box is scrolled by as little as keeps
        // the caret in view; without the keyboard, it is shown from its start.
        const caret_room = 3 * s;
        const view_width = @max(text_area.w - caret_room, 0);
        if (box.focused) {
            box.scroll = std.math.clamp(box.scroll, caret_x - view_width, caret_x);
            box.scroll = std.math.clamp(box.scroll, 0, @max(text_width - view_width, 0));
        } else box.scroll = 0;
        const text_x = text_area.x - box.scroll;
        const line_top = bar.y + (bar.h - font.line_height) / 2;

        const has_selection = box.field.hasSelection() and box.composing.len == 0;
        if (box.focused and has_selection) {
            const range = box.field.selection();
            const from = text_x + font.measure(typed[0..range.start]);
            const to = text_x + font.measure(typed[0..range.end]);
            canvas.rect(.{ .x = from, .y = line_top, .w = to - from, .h = font.line_height }, style.withAlpha(style.menu_accent, 0.45));
        }
        canvas.text(text_x, line_top, before_caret, style.menu_text_bright);
        canvas.text(text_x + caret_x, line_top, after_caret, style.menu_text_bright);
        box.composing_area = .{ .x = @max(text_x + before_width, text_area.x), .y = bar.y, .w = @max(composing_width, 1), .h = bar.h };
        if (box.composing.len > 0) {
            canvas.text(text_x + before_width, line_top, box.composing, style.menu_text_bright);
            canvas.rect(.{ .x = text_x + before_width, .y = line_top + font.line_height - 2 * s, .w = composing_width, .h = @max(1, @round(1.5 * s)) }, style.menu_text);
            box.since_key = 0; // the caret stays lit
        }
        const caret_shows = box.focused and !has_selection and @mod(box.since_key, 1.0) < 0.55;
        if (caret_shows) {
            canvas.rect(.{ .x = @round(text_x + caret_x), .y = line_top + 1 * s, .w = @max(1, @round(1.5 * s)), .h = font.line_height - 2 * s }, style.menu_text_bright);
        }
        canvas.setClip(null);

        if (typed.len > 0) {
            const centre: Point = .{ cross.x + cross.w / 2, cross.y + cross.h / 2 };
            const arm = 4.5 * s;
            const color = if (over_cross) style.menu_text_bright else style.menu_text_dim;
            canvas.line(.{ centre[0] - arm, centre[1] - arm }, .{ centre[0] + arm, centre[1] + arm }, 1.8 * s, color);
            canvas.line(.{ centre[0] - arm, centre[1] + arm }, .{ centre[0] + arm, centre[1] - arm }, 1.8 * s, color);
        }

        // The list of matches, while a name is being typed.
        box.list_area = .{};
        if (!box.focused or typed.len == 0 or box.shows_result) return null;

        var buffer: [most_matches]places.Match = undefined;
        const matches = places.find(all, typed, wanted, buffer[0..std.math.clamp(most, 1, most_matches)]);
        box.chosen = @min(box.chosen, matches.len -| 1);

        const rows: f32 = @floatFromInt(@max(matches.len, 1));
        const list: Rect = .{ .x = bar.x, .y = bar.bottom() + gap * s, .w = open_width * s, .h = (rows * row_height + 8) * s };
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
            if (over and mouse_moved and box.selecting == null) box.chosen = i;
            if (over and input.pressed) clicked = i;
            if (box.chosen == i) canvas.roundedRect(row, 6 * s, style.menu_button);

            // The name on the left and what kind of place it is on the right.
            const place = all[match.place];
            const inside: Rect = .{ .x = row.x + 10 * s, .y = row.y, .w = row.w - 20 * s, .h = row.h };
            // A region or a city has its country there too, unless the name
            // needs the room.
            var kind = place.label();
            if (font.measure(place.name) + font.measure(kind) + 10 * s > inside.w) kind = place.kind.label();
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
        if (keep_name) box.show(all[place].name) else box.shut();
        return place;
    }

    /// Empties the box and gives the keyboard up, which shuts it to its
    /// button.
    fn shut(box: *SearchBox) void {
        box.press(.clear, .{});
        box.focused = false;
    }

    /// Leaves a place's name in the box, selected, to say where the globe
    /// has gone.
    fn show(box: *SearchBox, name: []const u8) void {
        box.field.set(name);
        box.field.selectAll();
        box.shows_result = true;
        box.chosen = 0;
    }
};

/// The first line of `text` that is not blank, without the white space at
/// its ends.
fn firstLine(text: []const u8) []const u8 {
    const white_space = " \t\r\n";
    const from_first = std.mem.trimStart(u8, text, white_space);
    const end = std.mem.indexOfAny(u8, from_first, "\r\n") orelse from_first.len;
    return std.mem.trimEnd(u8, from_first[0..end], white_space);
}

test "a paste is the clipboard's first line, put in at the caret" {
    var box: SearchBox = .{};
    box.insert('S');
    box.insert('a');
    box.press(.{ .edit = .left }, .{});
    box.paste("\r\n  ri L \r\nColombo\r\n");
    try std.testing.expectEqualStrings("Sri La", box.text());
    try std.testing.expect(box.focused);
}

test "typing or pasting replaces the name of the place last gone to" {
    var box: SearchBox = .{};
    box.show("France");
    box.paste("\u{65E5}\u{672C}");
    try std.testing.expectEqualStrings("\u{65E5}\u{672C}", box.text());
    try std.testing.expect(!box.shows_result);

    // Left without the keyboard, the name is selected again when it returns.
    box.show("Chad");
    box.focused = false;
    box.focus(true);
    box.insert('/'); // the key that focused the box
    box.insert('M');
    try std.testing.expectEqualStrings("M", box.text());
}

test "a box shut after a place is gone to is empty and without the keyboard" {
    var box: SearchBox = .{};
    box.paste("Chad");
    try std.testing.expect(box.isOpen());
    box.shut();
    try std.testing.expectEqualStrings("", box.text());
    try std.testing.expect(!box.isOpen());
}

test "the caret can be put inside the last place's name to edit it" {
    var box: SearchBox = .{};
    box.focused = true;
    box.show("Niger");
    box.press(.{ .edit = .end }, .{});
    try std.testing.expect(box.shows_result); // moving the caret lists nothing
    box.insert('i');
    box.insert('a');
    try std.testing.expectEqualStrings("Nigeria", box.text());
    try std.testing.expect(!box.shows_result);
    box.press(.{ .edit = .undo }, .{});
    try std.testing.expectEqualStrings("Niger", box.text());
}

test "keys select, erase and cut" {
    var box: SearchBox = .{};
    for ("South Sudan") |c| box.insert(c);
    box.press(.{ .edit = .left }, .{ .shift = true, .word = true });
    try std.testing.expectEqualStrings("Sudan", box.selected());
    box.cut();
    try std.testing.expectEqualStrings("South ", box.text());
    box.cut(); // nothing selected: nothing happens
    box.press(.{ .edit = .backspace }, .{ .word = true });
    try std.testing.expectEqualStrings("", box.text());
    box.press(.{ .edit = .undo }, .{});
    box.press(.{ .edit = .select_all }, .{});
    try std.testing.expectEqualStrings("South ", box.selected());
    box.press(.{ .edit = .home }, .{});
    box.press(.{ .edit = .delete }, .{});
    try std.testing.expectEqualStrings("outh ", box.text());
}

test "a paste is cut at a code point boundary, and leaves control codes out" {
    var box: SearchBox = .{};
    box.paste("a\tb\u{85}c");
    try std.testing.expectEqualStrings("abc", box.text());

    box.press(.clear, .{});
    const ideographs = "\u{4E2D}" ** (places.longest_typed / 3 + 1);
    box.paste(" " ++ ideographs);
    try std.testing.expectEqual(places.longest_typed / 3 * 3, box.text().len);
    try std.testing.expect(std.unicode.utf8ValidateSlice(box.text()));
}

test "a paste of nothing, or of what is not UTF-8, changes nothing" {
    var box: SearchBox = .{};
    box.insert('a');
    box.paste(" \r\n");
    box.paste("\xFF\xFE");
    try std.testing.expectEqualStrings("a", box.text());
}

test "a drag after a double click selects by words, keeping the first" {
    var box: SearchBox = .{};
    for ("Papua New Guinea") |c| box.insert(c);
    box.drag_origin = box.field.wordAt(7); // "New"
    box.field.select(box.drag_origin);
    box.selecting = .words;
    box.dragText(13);
    try std.testing.expectEqualStrings("New Guinea", box.selected());
    box.dragText(2);
    try std.testing.expectEqualStrings("Papua New", box.selected());
    try std.testing.expectEqual(@as(usize, 0), box.field.caret);
    box.dragText(7);
    try std.testing.expectEqualStrings("New", box.selected());
}

/// The colour with nothing showing through it.
fn solid(color: style.Color) style.Color {
    return style.withAlpha(color, 1);
}
