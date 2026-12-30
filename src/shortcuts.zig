//! The keyboard button beside the search button, and the list of keyboard
//! shortcuts that it opens.
//!
//! The list is of the keys that main.zig's onEvent answers to while the
//! globe has the keyboard: with the caret in the search box they are text.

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
        canvas.roundedRect(button, 8 * s, if (over) style.menu_button_hover else style.menu_background);
        drawKeyboard(
            canvas,
            .{ button.x + size / 2, button.y + size / 2 },
            s,
            if (over or shortcuts.open) style.menu_text_bright else style.menu_text,
            if (over) style.menu_button_hover else style.dialogue_background,
        );

        if (shortcuts.openness == 0) return;
        const height = (list.len * row_height + padding) * s;
        // As wide as its longest row needs.
        var width: f32 = 0;
        for (list) |shortcut| width = @max(width, canvas.font.measure(shortcut.keys) + canvas.font.measure(shortcut.does));
        width += (padding * 2 + between) * s;
        const panel: Rect = .{ .x = menu.margin * s, .y = button.bottom() + 8 * s, .w = width, .h = height * shortcuts.openness };
        shortcuts.panel_area = panel;
        canvas.setClip(panel);
        defer canvas.setClip(null);
        canvas.roundedRect(panel, 10 * s, style.menu_background);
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
/// bar between two keys. The keys are holes in the board, of the colour
/// `hole` that the button under it has.
fn drawKeyboard(canvas: *Canvas, center: Point, scale: f32, color: canvas_zig.Color, hole: canvas_zig.Color) void {
    const s = scale;
    const width = 24.0;
    const height = 15.0;
    const key = 2.4;
    const left = center[0] - width / 2.0 * s;
    const top = center[1] - height / 2.0 * s;
    canvas.roundedRect(.{ .x = left, .y = top, .w = width * s, .h = height * s }, 2.5 * s, color);
    const pitch = (width - 4.0 - key) / 4.0;
    for (0..2) |row| {
        for (0..5) |column| {
            const x = left + (2 + @as(f32, @floatFromInt(column)) * pitch) * s;
            const y = top + (2.4 + @as(f32, @floatFromInt(row)) * 3.9) * s;
            canvas.rect(.{ .x = x, .y = y, .w = key * s, .h = key * s }, hole);
        }
    }
    const last = top + (2.4 + 2 * 3.9) * s;
    canvas.rect(.{ .x = left + 2 * s, .y = last, .w = key * s, .h = key * s }, hole);
    canvas.rect(.{ .x = left + (2 + pitch) * s, .y = last, .w = (pitch * 2 + key) * s, .h = key * s }, hole);
    canvas.rect(.{ .x = left + (2 + pitch * 4) * s, .y = last, .w = key * s, .h = key * s }, hole);
}
