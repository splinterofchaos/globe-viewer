//! The controls that settings are made of: switches, number fields,
//! dropdowns, buttons.
//!
//! This is an "immediate mode" toolkit. There are no control objects; each
//! frame the menu calls one function per control, top to bottom, and that
//! call both draws the control and reacts to the mouse:
//!
//!     column.toggle("Borders", &settings.borders);
//!     column.number("Brightness", &settings.brightness, .{ .max = 1.2 });
//!
//! What is remembered between frames: which control the mouse button is
//! holding, identified by the address of the value it edits; how far open
//! each branch is (`Branches`); the `Overlay`, which holds the open
//! dropdown's list and the hover hint and is drawn after every control,
//! over them; the `NumberEntry`, the number field that is being typed into
//! or scrubbed; and the `Query` that options are searched by.
//!
//! The controls of a column are the leaves of a tree. `Column.branch`
//! opens a collapsible branch under a title, and the titles of the branches
//! that a control is within, the outermost first, with the control's own
//! label last, are its address: "Cursor, Cloth, Weight". Nothing stores an
//! address; it is there while its control is laid out. A branch's state is
//! kept under a hash of its address, and a column with a `query` lays out
//! only the controls whose addresses match it (see `matches`).

const std = @import("std");
const canvas_zig = @import("canvas.zig");
const style = @import("style.zig");
const text_field = @import("text_field.zig");
const lamp_zig = @import("lamp.zig");
const hsv_zig = @import("hsv.zig");
const math = @import("math.zig");
const word_wrap = @import("word_wrap.zig");
const Canvas = canvas_zig.Canvas;
const Rect = canvas_zig.Rect;
const Point = canvas_zig.Point;

/// What the mouse did since the last frame.
pub const Input = struct {
    /// Cursor position in framebuffer pixels, or null when outside the window.
    mouse: ?Point = null,
    /// The left button is held.
    down: bool = false,
    /// The left button went down this frame, over the menu.
    pressed: bool = false,
    /// Shift was held when the button went down.
    shift: bool = false,
    /// Wheel notches turned this frame while over the menu; positive is "up".
    wheel: f32 = 0,
};

/// Identifies the control the mouse is holding.
pub const Held = ?usize;

pub const Unit = enum {
    percent,
    degrees,
    times,
    pixels,
    seconds,
    /// A whole number of things.
    count,
    feet,
    inches,
    /// A height in globe radii, shown in kilometres.
    altitude,

    /// How many values a scrubbed number field can settle on in a span of
    /// 1: whole percents, whole degrees, tenths of a second.
    fn stepsPerUnit(unit: Unit) f64 {
        return switch (unit) {
            .percent, .altitude => 100,
            .seconds => 10,
            .feet => 2,
            .inches => 10,
            .degrees, .times, .pixels, .count => 1,
        };
    }

    /// What a value of 1 is shown and typed as.
    fn shownPerValue(unit: Unit) f64 {
        return switch (unit) {
            .percent => 100,
            .altitude => style.earth_radius_m / 1000.0,
            .degrees, .times, .pixels, .seconds, .count, .feet, .inches => 1,
        };
    }

    fn suffix(unit: Unit) []const u8 {
        return switch (unit) {
            .percent => "%",
            .degrees => "\u{b0}",
            .times => "\u{d7}",
            .pixels => " px",
            .seconds => " s",
            .count => "",
            .feet => " ft",
            .inches => " in",
            .altitude => " km",
        };
    }
};

pub const NumberOptions = struct {
    min: f64 = 0,
    max: f64 = 1,
    unit: Unit = .percent,
    /// Shown when the cursor rests on the row.
    hint: []const u8 = "",
};

/// The number field that is being typed into or scrubbed, kept between
/// frames. While `editing` is set the app sends the keyboard here.
///
/// A number field is a drag field, as in Unity's inspector: a horizontal
/// drag begun anywhere on its row scrubs the value, and a click on its box
/// that does not turn into a drag opens the box for typing. Enter, Tab or
/// a click elsewhere commits what was typed; Escape discards it.
pub const NumberEntry = struct {
    /// The most that can be typed, in bytes.
    pub const longest = 10;
    const Field = text_field.TextField(longest);
    /// How far the mouse moves from the press, in logical pixels, before
    /// the press is a scrub and no longer a click.
    const scrub_threshold = 3;
    /// A scrub moves the value by this many steps a logical pixel, and
    /// for large values by this share of the value, whichever is more.
    const steps_per_pixel = 0.5;
    const share_per_pixel = 0.01;

    /// The value being typed, with the limits and unit of its field.
    editing: ?*f64 = null,
    options: NumberOptions = .{},
    field: Field = .{},
    /// What the box held as it was opened. Left at that, the value is not
    /// written back: the box shows it rounded.
    opened_with: f64 = 0,
    /// Where the open box was drawn, and whether it was this frame.
    area: Rect = .{},
    laid_out: bool = false,
    /// Seconds since the last keystroke, for the caret's blinking.
    since_key: f32 = 0,
    /// A typed value was written since the menu last looked.
    committed: bool = false,

    /// The value on whose row the button went down, where it did, and
    /// whether that was on the box.
    pressed: ?*f64 = null,
    pressed_at: Point = .{ 0, 0 },
    pressed_on_box: bool = false,
    /// The press has become a scrub, and the value it has reached before
    /// rounding to a step.
    scrubbing: bool = false,
    scrub_value: f64 = 0,

    /// What the cursor is on, for the app to show its shape.
    cursor: enum { elsewhere, scrub, text } = .elsewhere,

    pub fn covers(entry: *const NumberEntry, point: Point) bool {
        return entry.editing != null and entry.area.contains(point);
    }

    /// Called before the controls are laid out.
    pub fn begin(entry: *NumberEntry) void {
        entry.laid_out = false;
        entry.cursor = .elsewhere;
    }

    /// Called after the controls are laid out.
    pub fn end(entry: *NumberEntry, input: Input, dt: f32) void {
        // A box scrolled or folded out of sight keeps what was typed.
        if (entry.editing != null and !entry.laid_out) entry.commit();
        if (!input.down) entry.pressed = null;
        entry.since_key += dt;
    }

    fn open(entry: *NumberEntry, value: *f64, options: NumberOptions) void {
        var buffer: [32]u8 = undefined;
        const shown = formatNumber(&buffer, value.*, options.unit, .plain);
        entry.editing = value;
        entry.options = options;
        entry.field = .{};
        entry.field.set(shown);
        entry.field.selectAll();
        entry.opened_with = parseNumber(shown) orelse 0;
        entry.since_key = 0;
    }

    /// Writes what was typed to the value, within its limits, and shuts
    /// the box. Text that is not a number leaves the value as it was.
    pub fn commit(entry: *NumberEntry) void {
        const value = entry.editing orelse return;
        entry.editing = null;
        const typed = parseNumber(entry.field.text()) orelse return;
        if (typed == entry.opened_with) return;
        const unit = entry.options.unit;
        const wanted = if (unit == .count) @round(typed) else typed / unit.shownPerValue();
        const new = std.math.clamp(wanted, entry.options.min, entry.options.max);
        if (new == value.*) return;
        value.* = new;
        entry.committed = true;
    }

    /// Shuts the box and discards what was typed.
    pub fn cancel(entry: *NumberEntry) void {
        entry.editing = null;
    }

    /// A character was typed.
    pub fn insert(entry: *NumberEntry, code_point: u32) void {
        if (!isNumeric(code_point)) return;
        if (entry.field.typeCodepoint(@intCast(code_point))) entry.since_key = 0;
    }

    pub fn press(entry: *NumberEntry, key: text_field.Key, held: text_field.Modifiers) void {
        _ = entry.field.press(key, held);
        entry.since_key = 0;
    }

    /// Puts the digits, points and signs of the clipboard's text in place
    /// of the selection.
    pub fn paste(entry: *NumberEntry, clipboard: []const u8) void {
        var cleaned: [longest]u8 = undefined;
        var length: usize = 0;
        for (clipboard) |byte| {
            if (length == cleaned.len or byte == '\n') break;
            if (isNumeric(byte)) {
                cleaned[length] = byte;
                length += 1;
            }
        }
        if (length > 0 and entry.field.insert(cleaned[0..length])) entry.since_key = 0;
    }

    /// The selected text, for the clipboard.
    pub fn selected(entry: *const NumberEntry) []const u8 {
        return entry.field.selected();
    }

    /// Erases the selection, after the app has put it on the clipboard.
    pub fn cut(entry: *NumberEntry) void {
        if (entry.field.hasSelection()) _ = entry.field.erase(.backward, false);
        entry.since_key = 0;
    }

    fn isNumeric(code_point: u32) bool {
        return (code_point >= '0' and code_point <= '9') or code_point == '.' or code_point == '-';
    }
};

/// The cluster boundary in a field's text nearest to `x`, in pixels from
/// the start of the text.
fn offsetAt(field: anytype, font: anytype, x: f32) usize {
    const typed = field.text();
    var offset: usize = 0;
    var left: f32 = 0;
    while (offset < typed.len) {
        const after = field.next(offset);
        const right = left + font.measure(typed[offset..after]);
        if (x < (left + right) / 2) return offset;
        offset = after;
        left = right;
    }
    return typed.len;
}

/// Draws a field's text from `left` on the line whose top is `line_top`,
/// with its selection marked, or else its caret if `caret` is set.
fn drawTyped(canvas: *Canvas, field: anytype, left: f32, line_top: f32, caret: bool, s: f32) void {
    const font = canvas.font;
    const typed = field.text();
    if (field.hasSelection()) {
        const range = field.selection();
        const from = left + font.measure(typed[0..range.start]);
        const to = left + font.measure(typed[0..range.end]);
        canvas.rect(.{ .x = from, .y = line_top, .w = to - from, .h = font.line_height }, style.withAlpha(style.menu_accent, 0.45));
    } else if (caret) {
        const caret_x = left + font.measure(typed[0..field.caret]);
        canvas.rect(.{ .x = @round(caret_x), .y = line_top + 1 * s, .w = @max(1, @round(1.5 * s)), .h = font.line_height - 2 * s }, style.menu_text_bright);
    }
    canvas.text(left, line_top, typed, style.menu_text_bright);
}

/// Seconds of each second for which a caret is lit.
const caret_lit = 0.55;

/// The box that options are searched by (`Column.queryBox`), kept between
/// frames. While `focused` is set the app sends the keyboard here.
pub const Query = struct {
    /// The most that can be typed, in bytes.
    pub const longest = 48;

    field: text_field.TextField(longest) = .{},
    focused: bool = false,
    /// Where the box was drawn last frame.
    area: Rect = .{},
    /// Seconds since the last keystroke, for the caret's blinking.
    since_key: f32 = 0,

    pub fn text(query: *const Query) []const u8 {
        return query.field.text();
    }

    pub fn covers(query: *const Query, point: Point) bool {
        return query.area.contains(point);
    }

    /// Empties the box.
    pub fn clear(query: *Query) void {
        query.field.selectAll();
        query.cut();
    }

    /// A character was typed.
    pub fn insert(query: *Query, code_point: u32) void {
        if (code_point < 0x20 or code_point == 0x7F or code_point > 0x10FFFF) return;
        if (query.field.typeCodepoint(@intCast(code_point))) query.since_key = 0;
    }

    pub fn press(query: *Query, key: text_field.Key, held: text_field.Modifiers) void {
        _ = query.field.press(key, held);
        query.since_key = 0;
    }

    /// Puts the first line of the clipboard's text in place of the
    /// selection.
    pub fn paste(query: *Query, clipboard: []const u8) void {
        const from = std.mem.trimStart(u8, clipboard, " \t\r\n");
        const line = from[0 .. std.mem.indexOfAny(u8, from, "\t\r\n") orelse from.len];
        if (std.unicode.utf8ValidateSlice(line) and query.field.insert(line)) query.since_key = 0;
    }

    /// The selected text, for the clipboard.
    pub fn selected(query: *const Query) []const u8 {
        return query.field.selected();
    }

    /// Erases the selection, after the app has put it on the clipboard.
    pub fn cut(query: *Query) void {
        if (query.field.hasSelection()) _ = query.field.erase(.backward, false);
        query.since_key = 0;
    }
};

/// Whether an address has every word of `query`, whatever the case of its
/// ASCII: the address is the titles of `path` and then `label`, and the
/// words are what white space separates.
pub fn matches(query: []const u8, path: []const []const u8, label: []const u8) bool {
    var words = std.mem.tokenizeAny(u8, query, " \t");
    while (words.next()) |word| {
        if (std.ascii.indexOfIgnoreCase(label, word) != null) continue;
        for (path) |title| {
            if (std.ascii.indexOfIgnoreCase(title, word) != null) break;
        } else return false;
    }
    return true;
}

/// A number for an address, the same each frame: each title is hashed
/// with the hash of the titles before it as its seed, so that branches of
/// one title under different parents have different numbers.
pub fn addressHash(path: []const []const u8) u64 {
    var hash: u64 = 0;
    for (path) |title| hash = std.hash.Wyhash.hash(hash, title);
    return hash;
}

/// How far open every branch is, each under the hash of its address. A
/// branch is put in the first time it is laid out, shut.
pub const Branches = struct {
    const capacity = 64;

    hashes: [capacity]u64 = undefined,
    states: [capacity]Subsection = @splat(.{}),
    count: usize = 0,

    /// The state of the branch of that address. Branches past `capacity`
    /// share the last state.
    pub fn of(branches: *Branches, address: u64) *Subsection {
        const known = std.mem.indexOfScalar(u64, branches.hashes[0..branches.count], address) orelse branches.count;
        if (known == capacity) return &branches.states[capacity - 1];
        if (known == branches.count) {
            branches.hashes[known] = address;
            branches.count += 1;
        }
        return &branches.states[known];
    }
};

/// One alternative of a `Column.dropdownEnum`. The hint is shown when the
/// cursor rests on the option.
pub const Option = struct {
    label: []const u8,
    hint: []const u8 = "",
};

/// How far open a branch is: a collapsible group of controls in a column,
/// under a title of its own.
pub const Subsection = struct {
    open: bool = false,
    /// Eased toward 1 while open and 0 while shut: the share of `height`
    /// that is shown.
    openness: f32 = 0,
    /// The height of the contents, in framebuffer pixels, measured the last
    /// frame they were laid out.
    height: f32 = 0,
};

/// What is drawn over a column's controls, after all of them and outside
/// their clip rectangle: the list of the open dropdown, and the hint for
/// what the cursor rests on.
pub const Overlay = struct {
    /// The dropdown whose list is open, by the address of its value.
    open: ?usize = null,
    /// Set by the open dropdown each frame it is laid out; a dropdown that
    /// is no longer laid out (its section was shut) is closed.
    laid_out: bool = false,
    anchor: Rect = .{},
    options: []const Option = &.{},
    chosen: usize = 0,
    /// Where the list was drawn last frame. Controls under it do not react.
    list_area: Rect = .{},
    list_area_before: Rect = .{},
    /// The option clicked last frame, for its dropdown to take this frame.
    picked: ?usize = null,
    /// The open list has a field at its top, and lists only the options
    /// whose labels have what is typed there. The app sends the keyboard
    /// here while `typing()`.
    /// A list with no field is scrolled to the first option whose label
    /// starts with what is typed (incremental type-ahead find), and
    /// `filter` then has what has been typed since the last pause.
    filtered: bool = false,
    filter: text_field.TextField(longest_filter) = .{},
    /// The option that the typing has found in a list with no field.
    sought: ?usize = null,
    /// That option, until its dropdown has taken it as the one chosen:
    /// what the typing finds is chosen at once, and the list stays open.
    sought_now: ?usize = null,
    /// Seconds since the last keystroke, for the caret's blinking.
    since_key: f32 = 0,
    /// Enter was pressed: the first option listed is to be picked, or
    /// in a list with no field the option that the typing has found.
    take_first: bool = false,
    /// How many of the options listed are scrolled past.
    first_row: usize = 0,

    /// The colour whose picker is open, by the address of its value, and
    /// where the picker's marks are: hue, saturation and value. (The
    /// colour itself does not say what hue a grey was arrived at by.)
    color_open: ?usize = null,
    color_hsv: [3]f32 = .{ 0, 0, 1 },

    /// The hint offered this frame, what offered it, and for how long the
    /// same thing has offered one.
    hint: []const u8 = "",
    hint_from: usize = 0,
    hint_shown_for: usize = 0,
    hint_seconds: f32 = 0,

    /// Seconds the cursor has to rest on something before its hint shows.
    pub const hint_delay = 0.35;
    const option_height = 32;
    const longest_filter = 32;
    /// Seconds without a key after which typing in a list with no field
    /// starts a new search.
    const type_ahead_pause = 1.0;
    /// A longer list scrolls.
    const most_rows = 10;

    /// Whether the keyboard is the open list's.
    pub fn typing(overlay: *const Overlay) bool {
        return overlay.open != null;
    }

    /// A character was typed.
    pub fn insert(overlay: *Overlay, code_point: u32) void {
        if (code_point < 0x20 or code_point == 0x7F or code_point > 0x10FFFF) return;
        if (!overlay.filtered) return overlay.seek(@intCast(code_point));
        if (overlay.filter.typeCodepoint(@intCast(code_point))) overlay.typed();
    }

    pub fn press(overlay: *Overlay, key: text_field.Key, held: text_field.Modifiers) void {
        // A list with no field has nothing to edit.
        if (!overlay.filtered) return;
        _ = overlay.filter.press(key, held);
        overlay.typed();
    }

    /// Up or Down was pressed at a list with no field: the option before
    /// or after the one chosen is chosen in its place, and the list
    /// scrolls no further than brings it into sight.
    pub fn step(overlay: *Overlay, by: isize) void {
        if (overlay.filtered or overlay.options.len == 0) return;
        const last: isize = @intCast(overlay.options.len - 1);
        const from: isize = if (overlay.sought orelse overlay.chosen < overlay.options.len) @intCast(overlay.sought orelse overlay.chosen) else if (by > 0) -1 else last + 1;
        const to: usize = @intCast(std.math.clamp(from + by, 0, last));
        overlay.sought = to;
        overlay.sought_now = to;
        // What was typed found another option: it is not marked in this one.
        overlay.filter = .{};
        if (to < overlay.first_row) overlay.first_row = to;
        if (to >= overlay.first_row + most_rows) overlay.first_row = to + 1 - most_rows;
    }

    /// A character was typed at a list with no field: the list scrolls
    /// to the first option whose label starts with what has been typed
    /// since the last pause, and stays where it is if none does.
    fn seek(overlay: *Overlay, code_point: u21) void {
        if (overlay.since_key > type_ahead_pause) overlay.filter = .{};
        overlay.since_key = 0;
        if (!overlay.filter.typeCodepoint(code_point)) return;
        for (overlay.options, 0..) |option, index| {
            if (!std.ascii.startsWithIgnoreCase(option.label, overlay.filter.text())) continue;
            overlay.sought = index;
            overlay.sought_now = index;
            overlay.first_row = index;
            return;
        }
    }

    fn typed(overlay: *Overlay) void {
        overlay.since_key = 0;
        overlay.first_row = 0;
    }

    fn lists(overlay: *const Overlay, option: Option) bool {
        return !overlay.filtered or std.ascii.indexOfIgnoreCase(option.label, overlay.filter.text()) != null;
    }

    pub fn covers(overlay: *const Overlay, point: Point) bool {
        return overlay.open != null and overlay.list_area.contains(point);
    }

    /// To be called before the frame's controls are laid out.
    pub fn begin(overlay: *Overlay) void {
        overlay.laid_out = false;
        overlay.hint = "";
    }

    fn offerHint(overlay: *Overlay, from: usize, hint: []const u8) void {
        if (hint.len == 0) return;
        overlay.hint = hint;
        overlay.hint_from = from;
    }

    /// To be called after the frame's controls, with no clip rectangle set.
    pub fn frame(overlay: *Overlay, canvas: *Canvas, input: Input, s: f32, window: Point, dt: f32) void {
        if (!overlay.laid_out) {
            overlay.open = null;
            overlay.picked = null;
        }
        overlay.list_area_before = overlay.list_area;
        overlay.list_area = .{};
        defer overlay.take_first = false;
        if (overlay.open != null) {
            const options = overlay.options;
            const anchor = overlay.anchor;
            overlay.since_key += dt;
            var listed: usize = 0;
            for (options) |option| listed += @intFromBool(overlay.lists(option));
            const rows = @min(listed, most_rows);
            const over_list = input.mouse != null and overlay.list_area_before.contains(input.mouse.?);
            if (over_list and input.wheel != 0) {
                const wanted = @as(f32, @floatFromInt(overlay.first_row)) - input.wheel * 3;
                overlay.first_row = @intFromFloat(@max(wanted, 0));
            }
            overlay.first_row = @min(overlay.first_row, listed - rows);
            const field_height: f32 = if (overlay.filtered) option_height * s else 0;
            const height = @as(f32, @floatFromInt(rows)) * option_height * s + field_height + 8 * s;
            // Under its dropdown, or over it where there is no room under.
            const below = anchor.bottom() + 4 * s;
            const list: Rect = .{
                .x = anchor.x,
                .y = if (below + height <= window[1] - 4 * s) below else anchor.y - 4 * s - height,
                .w = anchor.w,
                .h = height,
            };
            overlay.list_area = list;
            canvas.roundedRect(.{ .x = list.x - s, .y = list.y - s, .w = list.w + 2 * s, .h = list.h + 2 * s }, 7 * s, style.menu_line);
            canvas.roundedRect(list, 6 * s, style.menu_list);
            if (overlay.filtered) {
                const field = &overlay.filter;
                const box: Rect = .{ .x = list.x + 6 * s, .y = list.y + 6 * s, .w = list.w - 12 * s, .h = field_height - 6 * s };
                canvas.roundedRect(box, 5 * s, style.menu_button);
                drawTyped(canvas, field, box.x + 10 * s, box.y + (box.h - canvas.font.line_height) / 2, @mod(overlay.since_key, 1.0) < caret_lit, s);
            }
            if (listed > rows) {
                // A thumb at the right, as long as the share that shows.
                const track = @as(f32, @floatFromInt(rows)) * option_height * s;
                const thumb: Rect = .{
                    .x = list.right() - 5 * s,
                    .y = list.y + 4 * s + field_height + track * @as(f32, @floatFromInt(overlay.first_row)) / @as(f32, @floatFromInt(listed)),
                    .w = 3 * s,
                    .h = track * @as(f32, @floatFromInt(rows)) / @as(f32, @floatFromInt(listed)),
                };
                canvas.roundedRect(thumb, 1.5 * s, style.menu_track);
            }
            var nth: usize = 0;
            for (options, 0..) |option, i| {
                if (!overlay.lists(option)) continue;
                defer nth += 1;
                if (overlay.take_first and (if (overlay.filtered) nth == 0 else overlay.sought == i)) overlay.picked = i;
                if (nth < overlay.first_row or nth >= overlay.first_row + rows) continue;
                const row: Rect = .{ .x = list.x, .y = list.y + 4 * s + field_height + @as(f32, @floatFromInt(nth - overlay.first_row)) * option_height * s, .w = list.w, .h = option_height * s };
                const hovered = input.mouse != null and row.contains(input.mouse.?);
                if (hovered) {
                    canvas.roundedRect(.{ .x = row.x + 4 * s, .y = row.y, .w = row.w - 8 * s, .h = row.h }, 4 * s, style.menu_button_hover);
                    overlay.offerHint(@intFromPtr(option.label.ptr), option.hint);
                    if (input.pressed) overlay.picked = i;
                }
                const is_chosen = i == overlay.chosen;
                if (is_chosen) canvas.disc(.{ row.x + 16 * s, row.y + row.h / 2 }, 3 * s, style.menu_accent);
                // What has been typed is marked in the option that it
                // found, as a selection is, until the pause that ends it.
                const found = !overlay.filtered and overlay.sought == i and overlay.since_key <= type_ahead_pause;
                if (found) {
                    const matched = @min(overlay.filter.text().len, option.label.len);
                    const font = canvas.font;
                    canvas.rect(.{ .x = row.x + 30 * s, .y = row.y + (row.h - font.line_height) / 2, .w = font.measure(option.label[0..matched]), .h = font.line_height }, style.withAlpha(style.menu_accent, 0.45));
                }
                canvas.textInRow(.{ .x = row.x + 30 * s, .y = row.y, .w = row.w - 30 * s, .h = row.h }, option.label, if (hovered or is_chosen or found) style.menu_text_bright else style.menu_text);
            }
            // Enter with nothing found shuts a list with no field as it is.
            if (overlay.take_first and !overlay.filtered and overlay.picked == null) overlay.open = null;
            // A click anywhere else shuts the list (and does whatever else it does).
            if (input.pressed and overlay.picked == null) {
                const mouse = input.mouse orelse Point{ -1, -1 };
                if (!list.contains(mouse) and !anchor.contains(mouse)) overlay.open = null;
            }
        }

        if (overlay.hint.len == 0) {
            overlay.hint_shown_for = 0;
            return;
        }
        if (overlay.hint_shown_for != overlay.hint_from) {
            overlay.hint_shown_for = overlay.hint_from;
            overlay.hint_seconds = 0;
        }
        overlay.hint_seconds += dt;
        const mouse = input.mouse orelse return;
        if (overlay.hint_seconds < hint_delay) return;
        drawHint(canvas, overlay.hint, mouse, s, window);
    }
};

/// The hints of the buttons along the top of the window: each names its
/// button, after the key that does the same.
pub const ButtonHints = struct {
    pub const Button = struct { area: Rect, hint: []const u8 };

    /// The button the cursor is on, counted from 1, and for how long.
    over: usize = 0,
    seconds: f32 = 0,

    /// To be called after everything the hint is to lie over.
    pub fn frame(hints: *ButtonHints, canvas: *Canvas, mouse: ?Point, buttons: []const Button, dt: f32, s: f32, window: Point) void {
        const at = mouse orelse {
            hints.over = 0;
            return;
        };
        const over = for (buttons, 1..) |button, number| {
            if (button.area.contains(at)) break number;
        } else 0;
        hints.seconds = if (over == hints.over) hints.seconds + dt else 0;
        hints.over = over;
        if (over != 0 and hints.seconds >= Overlay.hint_delay) drawHint(canvas, buttons[over - 1].hint, at, s, window);
    }
};

/// Draws the hint `text` beside the cursor at `mouse`, kept inside the
/// window.
pub fn drawHint(canvas: *Canvas, text: []const u8, mouse: Point, s: f32, window: Point) void {
    const padding = 8 * s;
    const width = canvas.font.measure(text) + padding * 2;
    const height = canvas.font.line_height + padding;
    const box: Rect = .{
        .x = @round(@min(mouse[0] + 14 * s, window[0] - width - 4 * s)),
        .y = @round(@min(mouse[1] + 20 * s, window[1] - height - 4 * s)),
        .w = width,
        .h = height,
    };
    canvas.roundedRect(box, 5 * s, style.label_background);
    canvas.textInRow(.{ .x = box.x + padding, .y = box.y, .w = box.w, .h = box.h }, text, style.label_text);
}

/// Lays controls out one under the other.
pub const Column = struct {
    canvas: *Canvas,
    input: Input,
    /// Seconds since the last frame, for what is animated.
    dt: f32,
    /// Framebuffer pixels per logical pixel; every size below is multiplied by it.
    scale: f32,
    x: f32,
    /// Where the next control goes; each control moves it down.
    y: f32,
    width: f32,
    /// Controls only react to the mouse inside this rectangle (the rest of
    /// the column may be scrolled out of sight).
    visible: Rect,
    held: *Held,
    /// Kept between frames for the control being dragged: where the mouse
    /// was last frame.
    dragged_from: *Point,
    overlay: *Overlay,
    number_entry: *NumberEntry,
    branches: *Branches,
    /// What options are searched for. While this has text, the column is
    /// a list of what was found: a branch has no title and is open, a
    /// control is laid out only if its address matches (see `matches`),
    /// under a line that has its path, and notes, headings and dividers
    /// are left out.
    query: []const u8 = "",
    /// Set when a control changed its value this frame.
    changed: bool = false,
    /// The titles that the next control's address begins with, the
    /// outermost first: its section (see `root`), then each branch and
    /// group that it is within.
    path: [most_nested + 2][]const u8 = undefined,
    depth: usize = 0,
    /// The open branches that are being laid out, the outermost first:
    /// where the contents of each began, what was visible outside it,
    /// and its state.
    subsections: [most_nested]struct { top: f32, outside: Rect, state: *Subsection } = undefined,
    nested: usize = 0,
    /// How many controls the query has found so far, and the hash of the
    /// path written over the last of them.
    found: usize = 0,
    path_shown: u64 = 0,

    const row_height = 40;
    const number_box_width = 92;
    const narrowest_dropdown = 72;
    const number_box_height = 28;
    const label_line_height = 20;
    const button_height = 38;
    const option_height = 30;
    const lamp_area_height = 180;
    const compass_area_height = 108;
    const color_square_height = 120;
    const color_strip_height = 14;
    const line_height = 24;
    const subsection_height = 38;
    const most_nested = 4;
    /// How far the contents of a branch are set in from its title.
    const nested_indent = 14;
    /// Higher is snappier; see `ease`.
    const subsection_speed = 16;

    /// Starts a path anew at the title of a section.
    pub fn root(c: *Column, title: []const u8) void {
        c.path[0] = title;
        c.depth = 1;
    }

    /// The title of a collapsible branch of controls; a click on it opens
    /// or shuts the branch. When this returns true, lay the branch's
    /// controls out and then call `endBranch`. One may be within another,
    /// `most_nested` deep.
    pub fn branch(c: *Column, title: []const u8) bool {
        const s = c.scale;
        c.path[c.depth] = title;
        const state = c.branches.of(addressHash(c.path[0 .. c.depth + 1]));
        const searching = c.query.len > 0;
        if (!searching) {
            const row = c.take(subsection_height);
            const hovered = c.hovers(row);
            if (hovered and c.input.pressed) state.open = !state.open;
            ease(&state.openness, if (state.open) 1 else 0, subsection_speed, c.dt);

            c.canvas.rect(.{ .x = row.x, .y = row.y, .w = row.w, .h = @max(1, @round(s)) }, style.menu_line);
            drawArrow(c.canvas, .{ row.x + 7 * s, row.y + row.h / 2 }, 4.5 * s, state.openness * std.math.pi / 2, style.menu_text_dim);
            c.canvas.textInRow(.{ .x = row.x + 22 * s, .y = row.y, .w = row.w - 22 * s, .h = row.h }, title, if (hovered or state.open) style.menu_text_bright else style.menu_text);
            if (state.openness == 0) return false;
        }
        if (c.nested == most_nested) return false;

        c.depth += 1;
        c.subsections[c.nested] = .{ .top = c.y, .outside = c.visible, .state = state };
        c.nested += 1;
        if (searching) return true;
        // The contents are set in from their title, branches among them
        // too.
        c.x += nested_indent * s;
        c.width -= nested_indent * s;
        // The contents are laid out whole and clipped to the share of
        // their height that is open so far.
        const shown: Rect = .{ .x = c.visible.x, .y = c.y, .w = c.visible.w, .h = state.openness * state.height };
        c.visible = shown.intersect(c.visible);
        c.canvas.setClip(c.visible);
        return true;
    }

    pub fn endBranch(c: *Column) void {
        c.depth -= 1;
        c.nested -= 1;
        if (c.query.len > 0) return;
        _ = c.take(8);
        c.x -= nested_indent * c.scale;
        c.width += nested_indent * c.scale;
        const within = c.subsections[c.nested];
        const state = within.state;
        state.height = c.y - within.top;
        c.y = within.top + state.openness * state.height;
        c.visible = within.outside;
        c.canvas.setClip(c.visible);
    }

    /// A heading that is part of the address of the controls under it,
    /// as far as `endGroup`.
    pub fn group(c: *Column, title: []const u8) void {
        c.heading(title);
        c.path[c.depth] = title;
        c.depth += 1;
    }

    pub fn endGroup(c: *Column) void {
        c.depth -= 1;
    }

    /// Whether the control of that label is to be laid out: any is, but
    /// while options are searched for only one whose address matches the
    /// query. Over the first such control of each path goes a line that
    /// has the path.
    fn leaf(c: *Column, label: []const u8) bool {
        if (c.query.len == 0) return true;
        const path = c.path[0..c.depth];
        if (!matches(c.query, path, label)) return false;
        const address = addressHash(path);
        if (c.found == 0 or address != c.path_shown) {
            var buffer: [256]u8 = undefined;
            var length: usize = 0;
            for (path, 0..) |title, nth| {
                const part = std.fmt.bufPrint(buffer[length..], "{s}{s}", .{ if (nth == 0) "" else ", ", title }) catch break;
                length += part.len;
            }
            _ = c.take(if (c.found == 0) 0 else 10);
            var rows = word_wrap.rows(buffer[0..length], c.width, c.canvas.font);
            while (rows.next()) |row| c.canvas.textInRow(c.take(line_height), row, style.menu_text_dim);
        }
        c.path_shown = address;
        c.found += 1;
        return true;
    }

    /// A box to type what options are searched for in, with `placeholder`
    /// in it while it is empty. A click on it takes the keyboard, and one
    /// anywhere else in the menu gives the keyboard up.
    pub fn queryBox(c: *Column, query: *Query, placeholder: []const u8) void {
        const s = c.scale;
        const font = c.canvas.font;
        const id = @intFromPtr(query);
        const row = c.take(row_height);
        const box: Rect = .{ .x = row.x, .y = row.y + 5 * s, .w = row.w, .h = row.h - 10 * s };
        const text_left = box.x + 10 * s;
        const hovered = c.hovers(box);
        query.area = box;
        query.since_key += c.dt;
        if (hovered) c.number_entry.cursor = .text;
        if (c.input.pressed) {
            if (hovered) {
                c.held.* = id;
                query.field.moveTo(offsetAt(&query.field, font, c.input.mouse.?[0] - text_left), c.input.shift and query.focused);
                query.since_key = 0;
            }
            query.focused = hovered;
        } else if (c.held.* == id and c.input.down) {
            if (c.input.mouse) |mouse| query.field.moveTo(offsetAt(&query.field, font, mouse[0] - text_left), true);
            query.since_key = 0;
        }

        if (query.focused) {
            const ring = 1.5 * s;
            c.canvas.roundedRect(.{ .x = box.x - ring, .y = box.y - ring, .w = box.w + ring * 2, .h = box.h + ring * 2 }, 6 * s + ring, style.menu_accent);
        }
        c.canvas.roundedRect(box, 6 * s, if (query.focused) style.menu_list else if (hovered) style.menu_button_hover else style.menu_button);
        const line_top = box.y + (box.h - font.line_height) / 2;
        if (query.text().len == 0) c.canvas.text(text_left, line_top, placeholder, style.menu_text_dim);
        drawTyped(c.canvas, &query.field, text_left, line_top, query.focused and @mod(query.since_key, 1.0) < caret_lit, s);
    }

    /// One of a few alternatives, shown on a single row: the label, and a
    /// box with the chosen option that opens a list of them all. The list
    /// is drawn by the `Overlay`, so `options` has to outlive the frame.
    /// The setting is an enum whose values are in the order of `options`.
    /// The open list knows its dropdown by the
    /// setting's address, so `chosen` has to point at the setting itself:
    /// the address of a local copy can be that of another dropdown's copy,
    /// and then the first of the two takes what was picked in either.
    pub fn dropdownEnum(c: *Column, label: []const u8, options: []const Option, chosen: anytype) void {
        var index: usize = @intFromEnum(chosen.*);
        _ = c.dropdownOf(@intFromPtr(chosen), label, options, &index, false, false);
        chosen.* = @enumFromInt(index);
    }

    /// A dropdown for a setting that is one of a list made while the app
    /// runs: `chosen` is its index (past the end when it is none of them)
    /// and `id` a number no other dropdown has.
    pub fn dropdownOfList(c: *Column, id: usize, label: []const u8, options: []const Option, chosen: *usize) void {
        _ = c.dropdownOf(id, label, options, chosen, false, false);
    }

    /// The same, for one of a list of settings that the user makes: a
    /// "−" button ends the row. Whether that button was pressed.
    pub fn removableDropdown(c: *Column, id: usize, label: []const u8, options: []const Option, chosen: *usize) bool {
        return c.dropdownOf(id, label, options, chosen, false, true);
    }

    /// A "+" button that opens a field to type in, over a list of the
    /// options that have what is typed. The option picked, if one was.
    pub fn addFromList(c: *Column, id: usize, options: []const Option) ?usize {
        if (!c.leaf("")) return null;
        const s = c.scale;
        const row = c.take(button_height + 10);
        const box: Rect = .{ .x = row.x, .y = row.y + 5 * s, .w = row.w, .h = button_height * s };
        const hovered = c.hovers(box);
        const overlay = c.overlay;
        var picked: ?usize = null;
        if (overlay.open == id) {
            if (overlay.picked) |index| {
                if (index < options.len) picked = index;
                overlay.open = null;
                overlay.picked = null;
            } else if (hovered and c.input.pressed) {
                overlay.open = null;
            }
        } else if (hovered and c.input.pressed) {
            overlay.open = id;
            overlay.picked = null;
            overlay.filtered = true;
            overlay.filter = .{};
            overlay.sought = null;
            overlay.sought_now = null;
            overlay.first_row = 0;
            overlay.since_key = 0;
        }
        const is_open = overlay.open == id;
        if (is_open) {
            overlay.laid_out = c.visible.contains(.{ box.x + box.w / 2, box.y + box.h / 2 });
            overlay.anchor = box;
            overlay.options = options;
            overlay.chosen = options.len;
        }
        c.canvas.roundedRect(box, 6 * s, if (hovered or is_open) style.menu_button_hover else style.menu_button);
        const plus_width = c.canvas.font.measure("+");
        c.canvas.textInRow(.{ .x = box.x + (box.w - plus_width) / 2, .y = box.y, .w = plus_width, .h = box.h }, "+", style.menu_text_bright);
        if (picked != null) c.changed = true;
        return picked;
    }

    fn dropdownOf(c: *Column, id: usize, label: []const u8, options: []const Option, chosen: *usize, filtered: bool, removable: bool) bool {
        if (!c.leaf(label)) return false;
        const s = c.scale;
        const whole_row = c.take(row_height);
        var row = whole_row;
        var removed = false;
        if (removable) {
            // The button has the row's end; the dropdown has the rest.
            const side = row.h - 10 * s;
            const minus: Rect = .{ .x = row.right() - side, .y = row.y + 5 * s, .w = side, .h = side };
            row.w -= side + 6 * s;
            const over_button = c.hovers(minus);
            c.canvas.roundedRect(minus, 6 * s, if (over_button) style.menu_button_hover else style.menu_button);
            const bar = @max(1, @round(1.5 * s));
            c.canvas.rect(.{ .x = minus.x + side * 0.3, .y = @round(minus.y + (side - bar) / 2), .w = side * 0.4, .h = bar }, style.menu_text_bright);
            removed = over_button and c.input.pressed;
            if (removed) c.changed = true;
        }
        const overlay = c.overlay;
        // The box has the row's right-hand half, less what a long label
        // takes of it.
        const label_end = row.x + c.canvas.font.measure(label) + 12 * s;
        const box_x = @max(row.x + whole_row.w * @as(f32, if (removable) 0.38 else 0.48), @min(label_end, row.right() - narrowest_dropdown * s));
        const box: Rect = .{ .x = box_x, .y = row.y + 5 * s, .w = row.right() - box_x, .h = row.h - 10 * s };
        const hovered = c.hovers(row);

        if (overlay.open == id) {
            if (overlay.picked) |picked| {
                if (picked < options.len and picked != chosen.*) {
                    chosen.* = picked;
                    c.changed = true;
                }
                overlay.open = null;
                overlay.picked = null;
            } else if (hovered and c.input.pressed) {
                overlay.open = null;
            } else if (overlay.sought_now) |found| {
                if (found < options.len and found != chosen.*) {
                    chosen.* = found;
                    c.changed = true;
                }
            }
            overlay.sought_now = null;
        } else if (hovered and c.input.pressed) {
            overlay.open = id;
            overlay.picked = null;
            overlay.filtered = filtered;
            overlay.filter = .{};
            overlay.sought = null;
            overlay.sought_now = null;
            overlay.first_row = 0;
            overlay.since_key = 0;
        }
        const is_open = overlay.open == id;
        if (is_open) {
            overlay.laid_out = c.visible.contains(.{ box.x + box.w / 2, box.y + box.h / 2 });
            overlay.anchor = box;
            overlay.options = options;
            overlay.chosen = chosen.*;
        }

        const current: Option = if (chosen.* < options.len) options[chosen.*] else .{ .label = "" };
        if (hovered and !is_open) overlay.offerHint(id, current.hint);
        c.canvas.textInRow(row, label, if (hovered) style.menu_text_bright else style.menu_text);
        c.canvas.roundedRect(box, 6 * s, if (hovered or is_open) style.menu_button_hover else style.menu_button);
        c.canvas.textInRow(.{ .x = box.x + 12 * s, .y = box.y, .w = box.w - 34 * s, .h = box.h }, current.label, style.menu_text_bright);
        drawArrow(c.canvas, .{ box.right() - 16 * s, box.y + box.h / 2 }, 4.5 * s, std.math.pi / 2.0, style.menu_text_dim);
        return removed;
    }

    /// An on/off switch. Clicking anywhere on its row flips it.
    pub fn toggle(c: *Column, label: []const u8, value: *bool) void {
        if (!c.leaf(label)) return;
        const row = c.take(row_height);
        const hovered = c.hovers(row);
        if (hovered and c.input.pressed) {
            value.* = !value.*;
            c.changed = true;
        }

        const s = c.scale;
        c.canvas.textInRow(row, label, if (hovered) style.menu_text_bright else style.menu_text);
        const track: Rect = .{ .x = row.right() - 38 * s, .y = row.y + (row.h - 20 * s) / 2, .w = 38 * s, .h = 20 * s };
        c.canvas.roundedRect(track, track.h / 2, if (value.*) style.menu_accent else style.menu_track);
        const knob_x = if (value.*) track.right() - track.h / 2 else track.x + track.h / 2;
        c.canvas.disc(.{ knob_x, track.y + track.h / 2 }, track.h / 2 - 3 * s, style.menu_knob);
    }

    /// A slider between two named ends: `value` is 0 at the left one and
    /// 1 at the right. A press anywhere on its track brings the knob
    /// there, and a drag moves it.
    pub fn slider(c: *Column, left: []const u8, right: []const u8, value: *f64) void {
        if (!c.leaf(left) and !c.leaf(right)) return;
        const s = c.scale;
        const id = @intFromPtr(value);
        const labels = c.take(label_line_height + 6);
        const row = c.take(row_height - 8);
        const knob_radius = 8 * s;
        const track: Rect = .{ .x = row.x + knob_radius, .y = row.y + (row.h - 6 * s) / 2, .w = row.w - 2 * knob_radius, .h = 6 * s };
        const hovered = c.hovers(row);
        if (hovered and c.input.pressed) c.held.* = id;
        const held = c.held.* == id and c.input.down;
        if (held) {
            if (c.input.mouse) |mouse| {
                const share = std.math.clamp((mouse[0] - track.x) / track.w, 0, 1);
                if (share != value.*) {
                    value.* = share;
                    c.changed = true;
                }
            }
        }

        const lively = hovered or held;
        const at: f32 = @floatCast(std.math.clamp(value.*, 0, 1));
        c.canvas.textInRow(labels, left, if (at < 0.5 or lively) style.menu_text else style.menu_text_dim);
        const right_width = c.canvas.font.measure(right);
        c.canvas.textInRow(.{ .x = labels.right() - right_width, .y = labels.y, .w = right_width, .h = labels.h }, right, if (at >= 0.5 or lively) style.menu_text else style.menu_text_dim);
        c.canvas.roundedRect(track, track.h / 2, style.menu_track);
        const knob_x = track.x + track.w * at;
        c.canvas.disc(.{ knob_x, track.y + track.h / 2 }, knob_radius, if (lively) style.menu_accent else style.menu_knob);
    }

    /// A field for a number between `options.min` and `options.max`, shown
    /// and typed in its unit (1 is 100%). See `NumberEntry` for how it is
    /// scrubbed and typed into. The label wraps beside the box.
    pub fn number(c: *Column, label: []const u8, value: *f64, options: NumberOptions) void {
        if (!c.leaf(label)) return;
        const s = c.scale;
        const font = c.canvas.font;
        const entry = c.number_entry;
        const id = @intFromPtr(value);

        const label_width = c.width - (number_box_width + 12) * s;
        var lines: f32 = 0;
        var counted = word_wrap.rows(label, label_width, font);
        while (counted.next()) |_| lines += 1;
        const row = c.take(@max(row_height, lines * label_line_height + 16));
        const box: Rect = .{
            .x = row.right() - number_box_width * s,
            .y = row.y + (row.h - number_box_height * s) / 2,
            .w = number_box_width * s,
            .h = number_box_height * s,
        };
        const text_right = box.right() - 10 * s;
        const suffix = options.unit.suffix();
        const suffix_width = font.measure(suffix);
        const hovered = c.hovers(row);
        const over_box = hovered and box.contains(c.input.mouse.?);
        const editing = entry.editing == value;
        if (hovered and !editing) c.overlay.offerHint(id, options.hint);

        if (editing) {
            // The mouse on the typed text: a press puts the caret there
            // (or, with Shift, extends the selection), a drag selects.
            const text_left = text_right - suffix_width - font.measure(entry.field.text());
            if (over_box) entry.cursor = .text;
            if (over_box and c.input.pressed) {
                c.held.* = id;
                entry.field.moveTo(offsetAt(&entry.field, font, c.input.mouse.?[0] - text_left), c.input.shift);
                entry.since_key = 0;
            } else if (c.held.* == id and c.input.down) {
                if (c.input.mouse) |mouse| entry.field.moveTo(offsetAt(&entry.field, font, mouse[0] - text_left), true);
                entry.since_key = 0;
            }
        } else {
            if (hovered and c.input.pressed) {
                c.held.* = id;
                entry.pressed = value;
                entry.pressed_at = c.input.mouse.?;
                entry.pressed_on_box = over_box;
                entry.scrubbing = false;
                entry.scrub_value = value.*;
            }
            if (entry.pressed == value) {
                if (c.input.down) {
                    if (c.input.mouse) |mouse| c.scrub(mouse, value, options);
                } else if (!entry.scrubbing and entry.pressed_on_box) {
                    entry.open(value, options);
                }
            }
            if (hovered or entry.pressed == value) entry.cursor = .scrub;
        }

        const lively = hovered or entry.pressed == value;
        var y = row.y + (row.h - lines * label_line_height * s) / 2;
        var rows = word_wrap.rows(label, label_width, font);
        while (rows.next()) |line| {
            c.canvas.textInRow(.{ .x = row.x, .y = y, .w = label_width, .h = label_line_height * s }, line, if (lively) style.menu_text_bright else style.menu_text);
            y += label_line_height * s;
        }

        const now_editing = entry.editing == value;
        if (now_editing) {
            entry.laid_out = true;
            entry.area = box;
            const ring = 1.5 * s;
            c.canvas.roundedRect(.{ .x = box.x - ring, .y = box.y - ring, .w = box.w + ring * 2, .h = box.h + ring * 2 }, 6 * s + ring, style.menu_accent);
        }
        c.canvas.roundedRect(box, 6 * s, if (now_editing) style.menu_list else if (lively) style.menu_button_hover else style.menu_button);
        const line_top = box.y + (box.h - font.line_height) / 2;
        c.canvas.text(text_right - suffix_width, line_top, suffix, style.menu_text_dim);
        if (now_editing) {
            const text_left = text_right - suffix_width - font.measure(entry.field.text());
            drawTyped(c.canvas, &entry.field, text_left, line_top, @mod(entry.since_key, 1.0) < caret_lit, s);
        } else {
            var buffer: [32]u8 = undefined;
            const shown = formatNumber(&buffer, value.*, options.unit, .grouped);
            c.canvas.text(text_right - suffix_width - font.measure(shown), line_top, shown, style.menu_text_bright);
        }
    }

    /// The mouse is at `mouse` with the button held since a press on the
    /// row of `value`: past the threshold, its travel scrubs the value.
    fn scrub(c: *Column, mouse: Point, value: *f64, options: NumberOptions) void {
        const entry = c.number_entry;
        if (!entry.scrubbing) {
            if (@abs(mouse[0] - entry.pressed_at[0]) <= NumberEntry.scrub_threshold * c.scale) return;
            entry.scrubbing = true;
            c.dragged_from.* = mouse;
        }
        const travel: f64 = (mouse[0] - c.dragged_from.*[0]) / c.scale;
        c.dragged_from.* = mouse;
        const steps_per_unit = options.unit.stepsPerUnit();
        const per_pixel = @max(NumberEntry.steps_per_pixel / steps_per_unit, @abs(entry.scrub_value) * NumberEntry.share_per_pixel);
        entry.scrub_value = std.math.clamp(entry.scrub_value + travel * per_pixel, options.min, options.max);
        const new = std.math.clamp(@round(entry.scrub_value * steps_per_unit) / steps_per_unit, options.min, options.max);
        if (new != value.*) {
            value.* = new;
            c.changed = true;
        }
    }

    /// The lamp that lights the terrain (see lamp.zig): a ball with the lamp
    /// standing on it, and beside it an upright line for the lamp's height.
    ///
    /// The ball is the globe as the camera sees it. Dragging rolls it, and
    /// the lamp with it, round to the far side if you like. The ball is
    /// lit as the globe will be, and the rings on it are the places where
    /// the lamp is equally far away; they are there to show the rolling.
    pub fn lamp(c: *Column, label: []const u8, direction: *[3]f64, height: *f64, lights: lamp_zig.Lights) void {
        if (!c.leaf(label)) return;
        const s = c.scale;
        const label_row = c.take(30);
        const area = c.take(lamp_area_height);
        const radius = 50 * s;
        const center: Point = .{ area.x + 104 * s, area.y + area.h / 2 };
        const line_x = area.right() - 30 * s;
        const line_top = area.y + 18 * s;
        const line_bottom = area.bottom() - 18 * s;

        // Rolling the ball.
        const ball_id = @intFromPtr(direction);
        if (c.input.mouse) |mouse| {
            const from_center = @sqrt((mouse[0] - center[0]) * (mouse[0] - center[0]) + (mouse[1] - center[1]) * (mouse[1] - center[1]));
            const over_ball = from_center <= radius * 1.7 and c.hovers(area);
            if (over_ball and c.input.pressed) {
                c.held.* = ball_id;
                c.dragged_from.* = mouse;
            }
            if (c.held.* == ball_id) {
                const moved: Point = .{ mouse[0] - c.dragged_from[0], mouse[1] - c.dragged_from[1] };
                if (moved[0] != 0 or moved[1] != 0) {
                    // The screen's y runs downward.
                    direction.* = lamp_zig.roll(direction.*, moved[0] / radius, -moved[1] / radius);
                    c.dragged_from.* = mouse;
                    c.changed = true;
                }
            }
        }

        // The height line.
        const height_id = @intFromPtr(height);
        const grab_area: Rect = .{ .x = line_x - 16 * s, .y = line_top - 12 * s, .w = 32 * s, .h = line_bottom - line_top + 24 * s };
        if (c.hovers(grab_area) and c.input.pressed) c.held.* = height_id;
        if (c.held.* == height_id) {
            if (c.input.mouse) |mouse| {
                const along: f64 = std.math.clamp((line_bottom - mouse[1]) / (line_bottom - line_top), 0, 1);
                const new = lamp_zig.heightAlongLine(along);
                if (new != height.*) {
                    height.* = new;
                    c.changed = true;
                }
            }
        }

        var buffer: [32]u8 = undefined;
        c.canvas.textInRow(label_row, label, style.menu_text);
        c.canvas.textRightInRow(label_row, formatKilometres(&buffer, height.* * style.earth_radius_m / 1000, .grouped, " km"), style.menu_text_dim);

        const d = lamp_zig.normalized(direction.*);
        const along_line: f32 = @floatCast(lamp_zig.alongLineForHeight(height.*));
        // On screen: where the lamp's stalk leaves the ball, and the lamp.
        const stalk = 0.14 + 0.46 * along_line;
        const across: Point = .{ @floatCast(d[0]), @floatCast(-d[1]) };
        const foot: Point = .{ center[0] + across[0] * radius, center[1] + across[1] * radius };
        const head: Point = .{ center[0] + across[0] * radius * (1 + stalk), center[1] + across[1] * radius * (1 + stalk) };
        const in_front = d[2] >= 0;

        // A lamp on the far side is drawn first, so the ball covers
        // whatever of it the ball would hide.
        if (!in_front) c.drawLamp(foot, head, 1);
        c.drawBall(center, radius, d, height.*, lights);
        if (in_front) {
            c.drawLamp(foot, head, 1);
        } else {
            // Faintly, where it is behind the ball.
            c.drawLamp(foot, head, 0.25);
        }

        const knob_y = line_bottom - along_line * (line_bottom - line_top);
        const knob_radius = 8 * s;
        const lively = c.held.* == height_id or c.hovers(grab_area);
        c.canvas.roundedRect(.{ .x = line_x - 2 * s, .y = line_top, .w = 4 * s, .h = line_bottom - line_top }, 2 * s, style.menu_track);
        c.canvas.roundedRect(.{ .x = line_x - 2 * s, .y = knob_y, .w = 4 * s, .h = line_bottom - knob_y }, 2 * s, style.menu_accent);
        c.canvas.disc(.{ line_x, knob_y }, if (lively) knob_radius else knob_radius - 1.5 * s, if (lively) style.menu_knob else style.menu_accent);
    }

    /// A compass: a dial with an arrow from its middle that points where
    /// `bearing` does, in degrees clockwise from the top of the screen.
    /// Pressing or dragging on the dial turns the arrow to the mouse.
    pub fn compass(c: *Column, label: []const u8, bearing: *f64) void {
        if (!c.leaf(label)) return;
        const s = c.scale;
        const label_row = c.take(30);
        const area = c.take(compass_area_height);
        const radius = 44 * s;
        const center: Point = .{ area.x + 104 * s, area.y + area.h / 2 };

        const id = @intFromPtr(bearing);
        if (c.input.mouse) |mouse| {
            const from_center: Point = .{ mouse[0] - center[0], mouse[1] - center[1] };
            const distance = @sqrt(from_center[0] * from_center[0] + from_center[1] * from_center[1]);
            if (distance <= radius * 1.2 and c.hovers(area) and c.input.pressed) c.held.* = id;
            if (c.held.* == id and distance > 2 * s) {
                // The screen's y runs downward.
                const turned = @mod(@round(std.math.radiansToDegrees(@as(f64, std.math.atan2(from_center[0], -from_center[1])))), 360);
                if (turned != bearing.*) {
                    bearing.* = turned;
                    c.changed = true;
                }
            }
        }

        var buffer: [16]u8 = undefined;
        c.canvas.textInRow(label_row, label, style.menu_text);
        c.canvas.textRightInRow(label_row, std.fmt.bufPrint(&buffer, "{d:.0}\u{b0}", .{bearing.*}) catch "", style.menu_text_dim);

        const lively = c.held.* == id;
        c.canvas.disc(center, radius, style.menu_track);
        // A tick at each of the eight principal winds.
        for (0..8) |nth| {
            const angle = @as(f32, @floatFromInt(nth)) * std.math.pi / 4;
            const out: Point = .{ @sin(angle), -@cos(angle) };
            const inner = radius * (if (nth % 2 == 0) @as(f32, 0.78) else 0.88);
            c.canvas.line(.{ center[0] + out[0] * inner, center[1] + out[1] * inner }, .{ center[0] + out[0] * radius * 0.96, center[1] + out[1] * radius * 0.96 }, 1.5 * s, style.menu_text_dim);
        }
        const angle: f32 = @floatCast(std.math.degreesToRadians(bearing.*));
        const along: Point = .{ @sin(angle), -@cos(angle) };
        const side: Point = .{ -along[1], along[0] };
        const color = if (lively) style.menu_knob else style.menu_accent;
        const neck: Point = .{ center[0] + along[0] * radius * 0.5, center[1] + along[1] * radius * 0.5 };
        const tip: Point = .{ center[0] + along[0] * radius * 0.74, center[1] + along[1] * radius * 0.74 };
        c.canvas.line(center, neck, 4 * s, color);
        c.canvas.triangle(tip, .{ neck[0] + side[0] * 8 * s, neck[1] + side[1] * 8 * s }, .{ neck[0] - side[0] * 8 * s, neck[1] - side[1] * 8 * s }, color);
        c.canvas.disc(center, 4 * s, color);
    }

    /// The ball of the lamp control, lit by the lamp as the globe is.
    fn drawBall(c: *Column, center: Point, radius: f32, direction: math.Vec3, height: f64, lights: lamp_zig.Lights) void {
        // Rings of four-cornered patches from the middle out to the edge,
        // each in the brightness of its own middle.
        const rings = 10;
        const sectors = 40;
        for (0..rings) |ring| {
            const inner = @as(f32, @floatFromInt(ring)) / rings;
            const outer = @as(f32, @floatFromInt(ring + 1)) / rings;
            for (0..sectors) |sector| {
                const from = std.math.tau * @as(f32, @floatFromInt(sector)) / sectors;
                const to = std.math.tau * @as(f32, @floatFromInt(sector + 1)) / sectors;
                const middle_out = (inner + outer) / 2;
                const middle_round = (from + to) / 2;
                // The place on the ball this patch shows, in the camera's axes.
                const place: math.Vec3 = .{
                    middle_out * @cos(middle_round),
                    -middle_out * @sin(middle_round),
                    @sqrt(@max(1 - middle_out * middle_out, 0)),
                };
                const light: f32 = @floatCast(@min(lamp_zig.brightness(place, direction, height, lights), 1));
                const ball = style.menu_ball;
                c.canvas.polygon(&.{
                    .{ center[0] + inner * radius * @cos(from), center[1] + inner * radius * @sin(from) },
                    .{ center[0] + outer * radius * @cos(from), center[1] + outer * radius * @sin(from) },
                    .{ center[0] + outer * radius * @cos(to), center[1] + outer * radius * @sin(to) },
                    .{ center[0] + inner * radius * @cos(to), center[1] + inner * radius * @sin(to) },
                }, .{ ball[0] * light, ball[1] * light, ball[2] * light, 1 });
            }
        }

        // Rings round the lamp's foot, every 30 degrees from it. Two
        // directions square to the lamp's, to go round it by:
        const d = direction;
        const side = math.normalize(math.cross(d, if (@abs(d[2]) < 0.9) .{ 0, 0, 1 } else .{ 1, 0, 0 }));
        const third = math.cross(d, side);
        const steps = 48;
        for (1..6) |ring| {
            const away = std.math.pi / 6.0 * @as(f64, @floatFromInt(ring));
            var previous: ?math.Vec3 = null;
            for (0..steps + 1) |step| {
                const round = std.math.tau * @as(f64, @floatFromInt(step)) / steps;
                const sideways = math.scale(side, @cos(round)) + math.scale(third, @sin(round));
                const on_ball = math.scale(d, @cos(away)) + math.scale(sideways, @sin(away));
                defer previous = on_ball;
                const before = previous orelse continue;
                // Only what is on the near side.
                if (before[2] < 0 or on_ball[2] < 0) continue;
                c.canvas.line(
                    .{ center[0] + @as(f32, @floatCast(before[0])) * radius, center[1] - @as(f32, @floatCast(before[1])) * radius },
                    .{ center[0] + @as(f32, @floatCast(on_ball[0])) * radius, center[1] - @as(f32, @floatCast(on_ball[1])) * radius },
                    1.2 * c.scale,
                    style.menu_ball_rings,
                );
            }
        }
    }

    fn drawLamp(c: *Column, foot: Point, head: Point, opacity: f32) void {
        const s = c.scale;
        const stalk = style.menu_text;
        const glow = style.menu_lamp_glow;
        const bulb = style.menu_lamp;
        c.canvas.line(foot, head, 2 * s, .{ stalk[0], stalk[1], stalk[2], stalk[3] * opacity });
        c.canvas.disc(head, 11 * s, .{ glow[0], glow[1], glow[2], glow[3] * opacity });
        c.canvas.disc(head, 6 * s, .{ bulb[0], bulb[1], bulb[2], bulb[3] * opacity });
    }

    /// A colour (red, green and blue as sRGB, 0 to 1), or null for
    /// `default`: the label and a swatch on one row. A click on the row
    /// opens a picker under it: a square with saturation across and value
    /// up, a strip of hues, the colour as "#RRGGBB", and a button that
    /// goes back to the default. One picker is open at a time.
    pub fn colorField(c: *Column, label: []const u8, value: *?[3]f64, default: [3]f64) void {
        if (!c.leaf(label)) return;
        const s = c.scale;
        const overlay = c.overlay;
        const id = @intFromPtr(value);
        const row = c.take(row_height);
        const hovered = c.hovers(row);
        if (hovered and c.input.pressed) {
            overlay.color_open = if (overlay.color_open == id) null else id;
            overlay.color_hsv = hsv_zig.fromRgb(value.* orelse default);
        }
        const is_open = overlay.color_open == id;

        c.canvas.textInRow(row, label, if (hovered or is_open) style.menu_text_bright else style.menu_text);
        const swatch: Rect = .{ .x = row.right() - 38 * s, .y = row.y + (row.h - 20 * s) / 2, .w = 38 * s, .h = 20 * s };
        c.canvas.roundedRect(.{ .x = swatch.x - s, .y = swatch.y - s, .w = swatch.w + 2 * s, .h = swatch.h + 2 * s }, 6 * s, style.menu_track);
        c.canvas.roundedRect(swatch, 5 * s, solid(value.* orelse default));
        if (!is_open) return;

        const square = c.take(color_square_height);
        _ = c.take(8);
        const strip = c.take(color_strip_height);
        const last_row = c.take(row_height);
        const hsv = &overlay.color_hsv;

        // Dragging the mark in the square, and the one on the strip.
        const square_id = id +% 1;
        const strip_id = id +% 2;
        if (c.hovers(square) and c.input.pressed) c.held.* = square_id;
        if (c.hovers(strip) and c.input.pressed) c.held.* = strip_id;
        if (c.input.mouse) |mouse| {
            const before = hsv.*;
            if (c.held.* == square_id) {
                hsv[1] = std.math.clamp((mouse[0] - square.x) / square.w, 0, 1);
                hsv[2] = 1 - std.math.clamp((mouse[1] - square.y) / square.h, 0, 1);
            } else if (c.held.* == strip_id) {
                // Short of 1, which is red again and would put the mark back at the start.
                hsv[0] = std.math.clamp((mouse[0] - strip.x) / strip.w, 0, 0.9999);
            }
            if (!std.meta.eql(before, hsv.*)) {
                value.* = hsv_zig.toRgb(hsv.*);
                c.changed = true;
            }
        }

        // The square: white to the pure hue across, down to black.
        const cells = 12;
        for (0..cells) |row_index| {
            for (0..cells) |column_index| {
                var corners: [4]Point = undefined;
                var colors: [4]canvas_zig.Color = undefined;
                for (&corners, &colors, [_][2]f32{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } }) |*corner, *corner_color, offset| {
                    const across = (@as(f32, @floatFromInt(column_index)) + offset[0]) / cells;
                    const down = (@as(f32, @floatFromInt(row_index)) + offset[1]) / cells;
                    corner.* = .{ square.x + across * square.w, square.y + down * square.h };
                    corner_color.* = solid(hsv_zig.toRgb(.{ hsv[0], across, 1 - down }));
                }
                c.canvas.shadedQuad(corners, colors);
            }
        }
        // The strip: once round the colour wheel.
        const hues = 36;
        for (0..hues) |hue| {
            const from = @as(f32, @floatFromInt(hue)) / hues;
            const to = @as(f32, @floatFromInt(hue + 1)) / hues;
            const from_color = solid(hsv_zig.toRgb(.{ from, 1, 1 }));
            const to_color = solid(hsv_zig.toRgb(.{ to, 1, 1 }));
            c.canvas.shadedQuad(.{
                .{ strip.x + from * strip.w, strip.y },
                .{ strip.x + to * strip.w, strip.y },
                .{ strip.x + to * strip.w, strip.bottom() },
                .{ strip.x + from * strip.w, strip.bottom() },
            }, .{ from_color, to_color, to_color, from_color });
        }
        // The marks, each in the colour it stands on, ringed so that it shows.
        const mark: Point = .{ square.x + hsv[1] * square.w, square.y + (1 - hsv[2]) * square.h };
        c.canvas.disc(mark, 7 * s, style.menu_background);
        c.canvas.disc(mark, 6 * s, style.menu_knob);
        c.canvas.disc(mark, 4 * s, solid(hsv_zig.toRgb(hsv.*)));
        const hue_x = strip.x + hsv[0] * strip.w;
        c.canvas.roundedRect(.{ .x = hue_x - 4 * s, .y = strip.y - 3 * s, .w = 8 * s, .h = strip.h + 6 * s }, 3 * s, style.menu_background);
        c.canvas.roundedRect(.{ .x = hue_x - 3 * s, .y = strip.y - 2 * s, .w = 6 * s, .h = strip.h + 4 * s }, 2 * s, style.menu_knob);

        var buffer: [7]u8 = undefined;
        c.canvas.textInRow(last_row, hsv_zig.hex(&buffer, value.* orelse default), style.menu_text_dim);
        if (value.* != null) {
            const reset_label = "Default";
            const width = c.canvas.font.measure(reset_label) + 24 * s;
            const box: Rect = .{ .x = last_row.right() - width, .y = last_row.y + 6 * s, .w = width, .h = last_row.h - 12 * s };
            const over_box = c.hovers(box);
            c.canvas.roundedRect(box, 6 * s, if (over_box) style.menu_button_hover else style.menu_button);
            c.canvas.textInRow(.{ .x = box.x + 12 * s, .y = box.y, .w = box.w - 12 * s, .h = box.h }, reset_label, style.menu_text_bright);
            if (over_box and c.input.pressed) {
                value.* = null;
                hsv.* = hsv_zig.fromRgb(default);
                c.changed = true;
            }
        }
    }

    fn solid(rgb: [3]f64) canvas_zig.Color {
        return .{ @floatCast(rgb[0]), @floatCast(rgb[1]), @floatCast(rgb[2]), 1 };
    }

    /// A list of alternatives under a title, one of which is chosen (pass
    /// an index past the end when none is). Clicking another chooses it.
    pub fn choice(c: *Column, title: []const u8, labels: []const []const u8, chosen: *usize) void {
        if (!c.leaf(title)) return;
        const s = c.scale;
        c.canvas.textInRow(c.take(option_height), title, style.menu_text);
        for (labels, 0..) |label, i| {
            const row = c.take(option_height);
            const hovered = c.hovers(row);
            if (hovered and c.input.pressed and chosen.* != i) {
                chosen.* = i;
                c.changed = true;
            }
            const is_chosen = chosen.* == i;
            // A ring, filled in for the chosen one.
            const centre: Point = .{ row.x + 14 * s, row.y + row.h / 2 };
            c.canvas.disc(centre, 7 * s, if (is_chosen) style.menu_accent else style.menu_track);
            c.canvas.disc(centre, if (is_chosen) 3 * s else 5 * s, if (is_chosen) style.menu_knob else style.menu_background);
            const color = if (hovered) style.menu_text_bright else if (is_chosen) style.menu_text else style.menu_text_dim;
            c.canvas.textInRow(.{ .x = row.x + 32 * s, .y = row.y, .w = row.w - 32 * s, .h = row.h }, label, color);
        }
        _ = c.take(6);
    }

    /// A row of pictures, one of which is chosen; clicking another chooses
    /// it. `draw` draws picture `index` about `centre`, `scale` being the
    /// framebuffer pixels to a logical one.
    pub fn pictureChoice(c: *Column, label: []const u8, count: usize, chosen: *usize, draw: *const fn (canvas: *Canvas, index: usize, centre: Point, scale: f32) void) void {
        if (!c.leaf(label)) return;
        const row = c.take(row_height);
        const s = c.scale;
        c.canvas.textInRow(row, label, style.menu_text);
        const box_width = 34 * s;
        const box_height = @min(26 * s, row.h);
        for (0..count) |i| {
            const box: Rect = .{
                .x = row.right() - box_width * @as(f32, @floatFromInt(count - i)),
                .y = row.y + (row.h - box_height) / 2,
                .w = box_width - 4 * s,
                .h = box_height,
            };
            const hovered = c.hovers(box);
            if (hovered and c.input.pressed and chosen.* != i) {
                chosen.* = i;
                c.changed = true;
            }
            c.canvas.roundedRect(box, 5 * s, if (chosen.* == i) style.menu_accent else if (hovered) style.menu_track else style.menu_background);
            draw(c.canvas, i, .{ box.x + box.w / 2, box.y + box.h / 2 }, s);
        }
    }

    /// Returns true on the frame the button is clicked.
    pub fn button(c: *Column, label: []const u8) bool {
        if (!c.leaf(label)) return false;
        const row = c.take(button_height + 10);
        const s = c.scale;
        const box: Rect = .{ .x = row.x, .y = row.y + 5 * s, .w = row.w, .h = button_height * s };
        const hovered = c.hovers(box);
        c.canvas.roundedRect(box, 6 * s, if (hovered) style.menu_button_hover else style.menu_button);
        const text_width = c.canvas.font.measure(label);
        c.canvas.textInRow(.{ .x = box.x + (box.w - text_width) / 2, .y = box.y, .w = text_width, .h = box.h }, label, style.menu_text_bright);
        return hovered and c.input.pressed;
    }

    /// A paragraph of explanation, wrapped to the column's width.
    pub fn note(c: *Column, string: []const u8) void {
        if (c.query.len > 0) return;
        _ = c.take(4);
        var rows = word_wrap.rows(string, c.width, c.canvas.font);
        while (rows.next()) |row| c.canvas.textInRow(c.take(line_height), row, style.menu_text_dim);
        _ = c.take(4);
    }

    /// A line and, under it, the title of the controls that follow.
    pub fn heading(c: *Column, title: []const u8) void {
        if (c.query.len > 0) return;
        c.divider();
        c.canvas.textInRow(c.take(line_height), title, style.menu_text_dim);
    }

    /// A thin line between groups of controls.
    pub fn divider(c: *Column) void {
        if (c.query.len > 0) return;
        const row = c.take(17);
        c.canvas.rect(.{ .x = row.x, .y = row.y + row.h / 2, .w = row.w, .h = @max(1, @round(c.scale)) }, style.menu_line);
    }

    /// Claims the next `height` logical pixels of the column.
    fn take(c: *Column, height: f32) Rect {
        const row: Rect = .{ .x = c.x, .y = c.y, .w = c.width, .h = height * c.scale };
        c.y += row.h;
        return row;
    }

    fn hovers(c: *const Column, area: Rect) bool {
        const mouse = c.input.mouse orelse return false;
        // While something is held (a number being scrubbed), nothing else
        // reacts; nor does anything under the open dropdown's list.
        return c.held.* == null and area.contains(mouse) and c.visible.contains(mouse) and !c.overlay.covers(mouse);
    }
};

const Grouping = enum { plain, grouped };

/// `value` as a number field shows it, without its unit: in the unit's own
/// scale, to two decimal places at most, and for an altitude to two
/// significant figures of kilometres. `.grouped` sets thousands apart;
/// `.plain` is what `parseNumber` reads back.
fn formatNumber(buffer: []u8, value: f64, unit: Unit, grouping: Grouping) []const u8 {
    if (unit == .altitude) return formatKilometres(buffer, value * unit.shownPerValue(), grouping, "");
    const decimals = std.fmt.bufPrint(buffer, "{d:.2}", .{value * unit.shownPerValue()}) catch return "";
    const trimmed = std.mem.trimEnd(u8, std.mem.trimEnd(u8, decimals, "0"), ".");
    return if (std.mem.eql(u8, trimmed, "-0")) "0" else trimmed;
}

/// The number typed into a number field, if it is one.
fn parseNumber(typed: []const u8) ?f64 {
    const number = std.fmt.parseFloat(f64, typed) catch return null;
    return if (std.math.isFinite(number)) number else null;
}

/// A distance to two figures, with its thousands set apart: "64,000 km".
fn formatKilometres(buffer: []u8, distance: f64, grouping: Grouping, suffix: []const u8) []const u8 {
    // What is not a distance (below nothing, or not a number) reads as none.
    const kilometres = if (distance >= 0) @min(distance, 1e15) else 0;
    var unit: f64 = 1;
    while (kilometres / unit >= 100) unit *= 10;
    const rounded: u64 = @intFromFloat(@round(kilometres / unit) * unit);
    var digits_buffer: [24]u8 = undefined;
    const digits = std.fmt.bufPrint(&digits_buffer, "{d}", .{rounded}) catch return "";
    var length: usize = 0;
    for (digits, 0..) |digit, i| {
        if (grouping == .grouped and i > 0 and (digits.len - i) % 3 == 0) {
            buffer[length] = ',';
            length += 1;
        }
        buffer[length] = digit;
        length += 1;
    }
    @memcpy(buffer[length..][0..suffix.len], suffix);
    return buffer[0 .. length + suffix.len];
}

/// A small arrowhead pointing right, turned clockwise by `rotation`.
pub fn drawArrow(canvas: *Canvas, center: Point, size: f32, rotation: f32, color: canvas_zig.Color) void {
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

/// Width of a scrollbar, in logical pixels.
pub const scrollbar_width = 6;
/// Scroll distance per wheel notch, in logical pixels.
pub const wheel_step = 70;

/// The scroll state of one clipped area, with its wheel handling and its
/// scrollbar. The menu's sections and the sources dialogue's two panes
/// each keep one.
pub const Scroll = struct {
    /// Pixels the content is shifted up by; eased toward `target`.
    offset: f32 = 0,
    target: f32 = 0,
    /// While the thumb is dragged: the mouse's offset from the thumb's top.
    grip: f32 = 0,

    /// To be called after the content is drawn, when its height is known.
    /// `body` is the scrolled area and `visible` the part of it not
    /// clipped away. A thumb drag is recorded in `held` under this
    /// `Scroll`'s address, like any other held control.
    pub fn frame(scroll: *Scroll, canvas: *Canvas, input: Input, held: *Held, body: Rect, visible: Rect, content_height: f32, s: f32, dt: f32) void {
        const max_offset = @max(content_height - body.h, 0);
        const over = input.mouse != null and visible.contains(input.mouse.?);
        if (over) scroll.target -= input.wheel * wheel_step * s;

        const track: Rect = .{ .x = body.right() - (scrollbar_width + 5) * s, .y = body.y + 5 * s, .w = scrollbar_width * s, .h = body.h - 10 * s };
        const thumb_height = @max(track.h * body.h / @max(content_height, 1), 28 * s);
        const travel = track.h - thumb_height;
        const scrollable = max_offset > 0 and travel > 1;
        const id = @intFromPtr(scroll);

        if (scrollable) {
            const thumb_y = track.y + travel * scroll.offset / max_offset;
            // A wider strip than the bar itself, to be easy to hit.
            const strip: Rect = .{ .x = track.x - 8 * s, .y = track.y, .w = track.w + 13 * s, .h = track.h };
            if (held.* == null and over and input.pressed and strip.contains(input.mouse.?)) {
                held.* = id;
                // Grabbing the thumb holds it where it was grabbed; clicking
                // elsewhere on the bar brings the thumb's middle there.
                const mouse_y = input.mouse.?[1];
                scroll.grip = if (mouse_y >= thumb_y and mouse_y < thumb_y + thumb_height) mouse_y - thumb_y else thumb_height / 2;
            }
            if (held.* == id) {
                if (input.mouse) |mouse| {
                    scroll.target = std.math.clamp((mouse[1] - scroll.grip - track.y) / travel, 0, 1) * max_offset;
                    scroll.offset = scroll.target;
                }
            }
        }

        scroll.target = std.math.clamp(scroll.target, 0, max_offset);
        ease(&scroll.offset, scroll.target, 18, dt);
        scroll.offset = std.math.clamp(scroll.offset, 0, max_offset);

        if (scrollable) {
            const thumb: Rect = .{ .x = track.x, .y = track.y + travel * scroll.offset / max_offset, .w = track.w, .h = thumb_height };
            canvas.roundedRect(track, track.w / 2, style.menu_scroll_track);
            canvas.roundedRect(thumb, track.w / 2, if (held.* == id) style.menu_text else style.menu_scroll_thumb);
        }
    }
};

/// Moves `value` a fraction of the way to `target`; called every frame this
/// gives a motion that starts fast and settles gently. `speed` is roughly
/// "how many times per second the remaining distance shrinks to a third".
pub fn ease(value: *f32, target: f32, speed: f32, dt: f32) void {
    value.* += (target - value.*) * (1 - @exp(-dt * speed));
    if (@abs(target - value.*) < 0.001) value.* = target;
}

test "numbers are shown in their unit and read back" {
    var buffer: [32]u8 = undefined;
    try std.testing.expectEqualStrings("85", formatNumber(&buffer, 0.85, .percent, .plain));
    try std.testing.expectEqualStrings("85.5", formatNumber(&buffer, 0.855, .percent, .plain));
    try std.testing.expectEqualStrings("2.5", formatNumber(&buffer, 2.5, .seconds, .plain));
    try std.testing.expectEqualStrings("0", formatNumber(&buffer, -0.0001, .degrees, .plain));
    try std.testing.expectEqualStrings("64,000", formatNumber(&buffer, 64_000_000 / style.earth_radius_m, .altitude, .grouped));
    try std.testing.expectEqualStrings("64000", formatNumber(&buffer, 64_000_000 / style.earth_radius_m, .altitude, .plain));
    try std.testing.expectEqual(@as(?f64, 85.5), parseNumber("85.5"));
    try std.testing.expectEqual(@as(?f64, -3), parseNumber("-3"));
    try std.testing.expectEqual(@as(?f64, null), parseNumber("-"));
    try std.testing.expectEqual(@as(?f64, null), parseNumber("1.2.3"));
    try std.testing.expectEqual(@as(?f64, null), parseNumber(""));
}

test "a typed number is written in the value's own scale, within its limits" {
    var value: f64 = 0.85;
    var entry: NumberEntry = .{};

    // Opened and shut untouched, the value keeps the precision the box does not show.
    value = 0.8549;
    entry.open(&value, .{ .max = 1.2 });
    try std.testing.expectEqualStrings("85.49", entry.field.text());
    value = 0.854912;
    entry.open(&value, .{ .max = 1.2 });
    entry.commit();
    try std.testing.expectEqual(@as(f64, 0.854912), value);
    try std.testing.expect(!entry.committed);

    // The box opens with its text selected, so typing replaces it.
    entry.open(&value, .{ .max = 1.2 });
    for ("40") |digit| entry.insert(digit);
    entry.insert('x');
    entry.commit();
    try std.testing.expectApproxEqAbs(@as(f64, 0.4), value, 1e-12);
    try std.testing.expect(entry.committed and entry.editing == null);

    entry.open(&value, .{ .max = 1.2 });
    for ("500") |digit| entry.insert(digit);
    entry.commit();
    try std.testing.expectEqual(@as(f64, 1.2), value);

    // Not a number, and Escape: the value stays.
    entry.open(&value, .{ .max = 1.2 });
    entry.insert('-');
    entry.commit();
    try std.testing.expectEqual(@as(f64, 1.2), value);
    entry.open(&value, .{ .max = 1.2 });
    entry.insert('7');
    entry.cancel();
    try std.testing.expectEqual(@as(f64, 1.2), value);

    var count: f64 = 5;
    entry.open(&count, .{ .min = 3, .max = 15, .unit = .count });
    for ("7.6") |digit| entry.insert(digit);
    entry.commit();
    try std.testing.expectEqual(@as(f64, 8), count);
}

test "typing at a list with no field scrolls it to the option that starts with what was typed" {
    const options = [_]Option{ .{ .label = "Earth" }, .{ .label = "Uganda" }, .{ .label = "Ukraine" }, .{ .label = "United Kingdom" }, .{ .label = "Uruguay" } };
    var overlay: Overlay = .{ .open = 1, .options = &options };
    overlay.insert('u');
    try std.testing.expectEqual(@as(?usize, 1), overlay.sought);
    overlay.insert('N');
    try std.testing.expectEqual(@as(?usize, 3), overlay.sought);
    try std.testing.expectEqual(@as(usize, 3), overlay.first_row);
    // Nothing starts with "unx": the list stays where it is.
    overlay.insert('x');
    try std.testing.expectEqual(@as(?usize, 3), overlay.sought);
    // After a pause the typing starts a new search.
    overlay.since_key = 2;
    overlay.insert('e');
    try std.testing.expectEqual(@as(?usize, 0), overlay.sought);
    // Down and Up choose the next option and the one before, within the list.
    overlay.step(1);
    try std.testing.expectEqual(@as(?usize, 1), overlay.sought);
    overlay.step(-1);
    overlay.step(-1);
    try std.testing.expectEqual(@as(?usize, 0), overlay.sought);
    for (0..9) |_| overlay.step(1);
    try std.testing.expectEqual(@as(?usize, 4), overlay.sought);
}

test "an address matches a query that has only words of its path and label" {
    const path = [_][]const u8{ "Cursor", "Cloth" };
    try std.testing.expect(matches("weight", &path, "Weight"));
    try std.testing.expect(matches("CLOTH  wei", &path, "Weight"));
    try std.testing.expect(matches("eig urs", &path, "Weight"));
    try std.testing.expect(matches(" \t", &path, "Weight"));
    try std.testing.expect(!matches("cloth halyard", &path, "Weight"));
    try std.testing.expect(!matches("weights", &path, "Weight"));
    // A word is looked for within one title: none has "cursorcloth".
    try std.testing.expect(!matches("cursorcloth", &path, "Weight"));
    try std.testing.expect(matches("overlapping city", &.{ "Display", "Cities", "Include even if overlapping" }, "another city"));
    try std.testing.expect(matches("font country", &.{ "Display", "Calligraphy", "Fonts", "Font by country" }, ""));
}

test "branches of one title under different parents have states of their own" {
    try std.testing.expect(addressHash(&.{ "Cursor", "Pole" }) != addressHash(&.{ "Cursor", "Halyard" }));
    try std.testing.expect(addressHash(&.{ "Display", "Cities", "Markers" }) != addressHash(&.{ "Display", "Graticule", "Markers" }));
    try std.testing.expect(addressHash(&.{ "ab", "c" }) != addressHash(&.{ "a", "bc" }));
    try std.testing.expect(addressHash(&.{"Wind"}) != addressHash(&.{ "Wind", "Wind" }));

    var branches: Branches = .{};
    const cities = branches.of(addressHash(&.{ "Display", "Cities", "Markers" }));
    const graticule = branches.of(addressHash(&.{ "Display", "Graticule", "Markers" }));
    try std.testing.expect(cities != graticule);
    cities.open = true;
    try std.testing.expect(branches.of(addressHash(&.{ "Display", "Cities", "Markers" })).open);
    try std.testing.expect(!graticule.open);
    try std.testing.expectEqual(@as(usize, 2), branches.count);
}

test "the query box takes what is typed and pasted, and is emptied" {
    var query: Query = .{};
    for ("clo") |byte| query.insert(byte);
    query.insert(0x1B);
    query.paste("  th weight\nand more");
    try std.testing.expectEqualStrings("cloth weight", query.text());
    query.press(.select_all, .{});
    try std.testing.expectEqualStrings("cloth weight", query.selected());
    query.clear();
    try std.testing.expectEqualStrings("", query.text());
}
