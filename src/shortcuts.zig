//! The keyboard button beside the search button, and the list of keyboard
//! shortcuts that it opens.
//!
//! The list is of the keys that main.zig's onEvent answers to while the
//! globe has the keyboard: with the caret in the search box they are text.

const std = @import("std");
const canvas_zig = @import("canvas.zig");
const menu = @import("menu.zig");
const style = @import("style.zig");
const ui = @import("ui.zig");

const Canvas = canvas_zig.Canvas;
const Point = canvas_zig.Point;
const Rect = canvas_zig.Rect;

const Shortcut = struct { keys: []const u8, does: []const u8 };

const list = [_]Shortcut{
    .{ .keys = "W A S D, arrow keys", .does = "Turn the globe" },
    .{ .keys = "F11", .does = "Full screen" },
    .{ .keys = "/, Ctrl+F", .does = "Search" },
    .{ .keys = "+, Ctrl+V", .does = "Paste from clipboard into search" },
    .{ .keys = "O", .does = "Options" },
    .{ .keys = "?", .does = "Keyboard shortcuts" },
    .{ .keys = "T", .does = "Terrain lighting" },
    .{ .keys = "B", .does = "Borders and coastlines" },
    .{ .keys = "P", .does = "Pin the window on top" },
    .{ .keys = "L", .does = "Lock the cursor in place" },
    .{ .keys = "Click", .does = "Release a locked cursor" },
    .{ .keys = "Right click", .does = "Leave country" },
    .{ .keys = "Middle drag", .does = "Tilt and turn the view" },
    .{ .keys = "Middle click, 0", .does = "Set the view straight" },
    .{ .keys = "Esc", .does = "Close, leave country, quit" },
};

/// The space between the search button and this one.
const gap = 8;
const row_height = 30;
const padding = 16;
/// The least space between a row's keys and what they do.
const between = 28;

pub const Shortcuts = struct {
    open: bool = false,
    openness: f32 = 0,
    /// How far the button is slid into the window: the gear's `reveal`.
    reveal: f32 = 1,
    /// Where the two were drawn last frame, so the app can tell whether a
    /// click is theirs or the globe's.
    button_area: Rect = .{},
    panel_area: Rect = .{},

    pub fn covers(shortcuts: *const Shortcuts, point: Point) bool {
        return shortcuts.button_area.contains(point) or shortcuts.panel_area.contains(point);
    }

    /// Draws the button at `left`, the search box's right-hand end, and the
    /// list under the row of buttons while it is open.
    pub fn frame(shortcuts: *Shortcuts, canvas: *Canvas, input: ui.Input, dt: f32, scale: f32, left: f32) void {
        const s = scale;
        shortcuts.button_area = .{};
        shortcuts.panel_area = .{};
        if (shortcuts.reveal == 0) return;

        const size = menu.gear_size * s;
        const button: Rect = .{ .x = left + gap * s, .y = menu.topEdge(shortcuts.reveal, s), .w = size, .h = size };
        shortcuts.button_area = button;
        const over = input.mouse != null and button.contains(input.mouse.?);
        if (over and input.pressed) shortcuts.open = !shortcuts.open;
        ui.ease(&shortcuts.openness, if (shortcuts.open) 1 else 0, menu.animation_speed, dt);
        canvas.beginPanel(button, .{ .highlit = over });
        drawKeyboard(
            canvas,
            .{ button.x + size / 2, button.y + size / 2 },
            s,
            if (over or shortcuts.open) style.menu_text_bright else style.menu_text,
        );
        canvas.endPanel();

        if (shortcuts.openness == 0) return;
        const height = (list.len * row_height + padding) * s;
        // As wide as its longest row needs.
        var width: f32 = 0;
        for (list) |shortcut| width = @max(width, canvas.font.measure(shortcut.keys) + canvas.font.measure(shortcut.does));
        width += (padding * 2 + between) * s;
        const panel: Rect = .{ .x = menu.margin * s, .y = button.bottom() + 8 * s, .w = width, .h = height * shortcuts.openness };
        shortcuts.panel_area = panel;
        canvas.beginPanel(panel, .{});
        defer canvas.endPanel();
        for (list, 0..) |shortcut, i| {
            const row: Rect = .{
                .x = panel.x + padding * s,
                .y = panel.y + (padding / 2 + @as(f32, @floatFromInt(i)) * row_height) * s,
                .w = panel.w - padding * 2 * s,
                .h = row_height * s,
            };
            canvas.textInRow(row, shortcut.keys, style.menu_text_bright);
            canvas.textRightInRow(row, shortcut.does, style.menu_text_dim);
        }
    }
};

/// A keyboard: a board with three rows of keys, the last of them the space
/// bar between two keys. The keys are holes in the board: it is drawn as
/// the bands above, between and under the rows of keys, and the bars between
/// the keys of each row.
fn drawKeyboard(canvas: *Canvas, center: Point, scale: f32, color: canvas_zig.Color) void {
    const s = scale;
    const width = 24.0;
    const height = 15.0;
    const key = 2.4;
    const edge = 2.0; // from the board's side to its first key
    const row_pitch = 3.9;
    const rounding = 2.5;
    const left = center[0] - width / 2.0 * s;
    const top = center[1] - height / 2.0 * s;
    const pitch = (width - 2 * edge - key) / 4.0;

    // The bands above and under the keys, which have the board's round
    // corners: `rounding` reaches no further down a side than the band does.
    const steps = 5;
    for ([_]f32{ 1, -1 }) |way| {
        const base = if (way > 0) top else top + height * s;
        var corners: [2 * steps + 2]Point = undefined;
        for (0..steps) |step| {
            const angle = std.math.pi / 2.0 * @as(f32, @floatFromInt(step)) / (steps - 1);
            const across = (rounding - @cos(angle) * rounding) * s;
            const down = @min(rounding - @sin(angle) * rounding, key) * s * way;
            corners[step] = .{ left + across, base + down };
            corners[2 * steps - 1 - step] = .{ left + width * s - across, base + down };
        }
        corners[2 * steps] = .{ left + width * s, base + key * s * way };
        corners[2 * steps + 1] = .{ left, base + key * s * way };
        canvas.polygon(&corners, color);
    }
    // The key in the middle of the last row is the space bar, three keys wide.
    const key_starts = [3][]const f32{
        &.{ 0, 1, 2, 3, 4 },
        &.{ 0, 1, 2, 3, 4 },
        &.{ 0, 1, 4 },
    };
    for (key_starts, 0..) |starts, row| {
        const y = top + (key + @as(f32, @floatFromInt(row)) * row_pitch) * s;
        // The band under this row, down to the next one.
        if (row < 2) canvas.rect(.{ .x = left, .y = y + key * s, .w = width * s, .h = (row_pitch - key) * s }, color);
        var bar_left: f32 = 0;
        for (starts, 0..) |start, i| {
            const key_left = edge + start * pitch;
            canvas.rect(.{ .x = left + bar_left * s, .y = y, .w = (key_left - bar_left) * s, .h = key * s }, color);
            const key_width: f32 = if (row == 2 and i == 1) pitch * 2 + key else key;
            bar_left = key_left + key_width;
        }
        canvas.rect(.{ .x = left + bar_left * s, .y = y, .w = (width - bar_left) * s, .h = key * s }, color);
    }
}
