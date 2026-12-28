//! The pin button beside the keyboard button, which keeps the window above
//! the other windows while it is pinned.
//!
//! The button only says that it was clicked: the setting is the app's, as
//! is the window.

const std = @import("std");
const canvas_zig = @import("canvas.zig");
const menu = @import("menu.zig");
const style = @import("style.zig");
const ui = @import("ui.zig");

const Canvas = canvas_zig.Canvas;
const Point = canvas_zig.Point;
const Rect = canvas_zig.Rect;

/// The space between the keyboard button and this one.
const gap = 8;
/// How far the pin leans while the window is not pinned.
const lean = std.math.pi / 4.0;

pub const Pin = struct {
    /// 1 while the window is pinned, 0 while it is not, eased between.
    pinnedness: f32 = 0,
    /// How far the button is slid into the window: the gear's `reveal`.
    reveal: f32 = 1,
    /// Where the button was drawn last frame, so the app can tell whether a
    /// click is its or the globe's.
    button_area: Rect = .{},

    pub fn covers(pin: *const Pin, point: Point) bool {
        return pin.button_area.contains(point);
    }

    /// Draws the button at `left`, the keyboard button's right-hand end, as
    /// `pinned` has it. Returns whether it was clicked.
    pub fn frame(pin: *Pin, canvas: *Canvas, input: ui.Input, dt: f32, scale: f32, left: f32, pinned: bool) bool {
        const s = scale;
        pin.button_area = .{};
        ui.ease(&pin.pinnedness, if (pinned) 1 else 0, menu.animation_speed, dt);
        if (pin.reveal == 0) return false;

        const size = menu.gear_size * s;
        const button: Rect = .{ .x = left + gap * s, .y = menu.topEdge(pin.reveal, s), .w = size, .h = size };
        pin.button_area = button;
        const over = input.mouse != null and button.contains(input.mouse.?);
        canvas.roundedRect(button, 8 * s, if (over) style.menu_button_hover else style.menu_background);
        drawPin(
            canvas,
            .{ button.x + size / 2, button.y + size / 2 },
            s,
            (1 - pin.pinnedness) * lean,
            if (over or pinned) style.menu_text_bright else style.menu_text,
        );
        return over and input.pressed;
    }
};

/// A drawing pin seen from the side: a cap, a body that widens to a collar,
/// and the needle under it. `rotation` turns it clockwise about `center`.
fn drawPin(canvas: *Canvas, center: Point, scale: f32, rotation: f32, color: canvas_zig.Color) void {
    const cap = [4]Point{ .{ -4.5, -10 }, .{ 4.5, -10 }, .{ 4.5, -7.5 }, .{ -4.5, -7.5 } };
    const body = [4]Point{ .{ -2.5, -7.5 }, .{ 2.5, -7.5 }, .{ 3.5, -1 }, .{ -3.5, -1 } };
    const collar = [4]Point{ .{ -6.5, -1 }, .{ 6.5, -1 }, .{ 6.5, 1.5 }, .{ -6.5, 1.5 } };
    const needle = [2]Point{ .{ 0, 1.5 }, .{ 0, 10.5 } };

    const cos = @cos(rotation);
    const sin = @sin(rotation);
    for ([_][4]Point{ cap, body, collar }) |part| {
        var corners: [4]Point = undefined;
        for (part, &corners) |from, *to| to.* = place(from, center, scale, cos, sin);
        canvas.polygon(&corners, color);
    }
    canvas.line(place(needle[0], center, scale, cos, sin), place(needle[1], center, scale, cos, sin), 1.6 * scale, color);
}

fn place(point: Point, center: Point, scale: f32, cos: f32, sin: f32) Point {
    return .{
        center[0] + (point[0] * cos - point[1] * sin) * scale,
        center[1] + (point[0] * sin + point[1] * cos) * scale,
    };
}
