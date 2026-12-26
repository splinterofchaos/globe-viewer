//! The controls that settings are made of: switches, sliders, buttons.
//!
//! This is an "immediate mode" toolkit. There are no control objects; each
//! frame the menu calls one function per control, top to bottom, and that
//! call both draws the control and reacts to the mouse:
//!
//!     column.toggle("Borders", &settings.borders);
//!     column.slider("Brightness", &settings.brightness, .{ .max = 1.2 });
//!
//! The only thing remembered between frames is which control the mouse
//! button is holding, identified by the address of the value it edits.

const std = @import("std");
const canvas_zig = @import("canvas.zig");
const style = @import("style.zig");
const Range = @import("settings.zig").Range;
const lamp_zig = @import("lamp.zig");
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
    /// A height in globe radii, shown in kilometres.
    altitude,

    /// How many values a slider can settle on in a span of 1.
    fn stepsPerUnit(unit: Unit) f64 {
        return switch (unit) {
            .percent, .altitude => 100,
            .seconds => 10,
            .degrees, .times, .pixels, .count => 1,
        };
    }
};

pub const SliderOptions = struct {
    min: f64 = 0,
    max: f64 = 1,
    unit: Unit = .percent,
    /// When given, the slider runs between these two limits rather than
    /// between `min` and `max`, and shows each limit under its end of the
    /// track with a pair of arrows that move it. `min` and `max` are then
    /// the furthest the limits may be moved.
    range: ?*Range = null,
};

/// The values a slider's limit steps through when its arrows are clicked,
/// in tenths of the unit for percentages (so 10%, 20%, 50%, ...).
const limit_steps = [_]f64{ 0, 1, 2, 5, 10, 20, 50, 100, 200, 500 };

/// Lays controls out one under the other.
pub const Column = struct {
    canvas: *Canvas,
    input: Input,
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
    /// Set when a control changed its value this frame.
    changed: bool = false,

    const row_height = 40;
    const slider_height = 58;
    const limits_height = 20;
    const button_height = 38;
    const option_height = 30;
    const lamp_area_height = 180;
    const line_height = 24;

    /// An on/off switch. Clicking anywhere on its row flips it.
    pub fn toggle(c: *Column, label: []const u8, value: *bool) void {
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

    /// A slider for a number between `options.min` and `options.max`, shown
    /// as a percentage (1 is 100%), as degrees, or as "so many times".
    pub fn slider(c: *Column, label: []const u8, value: *f64, options: SliderOptions) void {
        const row = c.take(slider_height);
        const s = c.scale;
        var min = options.min;
        var max = options.max;
        if (options.range) |range| {
            // Each limit may move as far as its outer bound one way and up
            // to one step short of the other limit the other way.
            const limits = c.take(limits_height);
            const min_top = stepLimit(range.max, .down, options.unit) orelse range.min;
            const max_bottom = stepLimit(range.min, .up, options.unit) orelse range.max;
            const moved_min = c.limitArrows(limits, .left, &range.min, options.min, min_top, options.unit);
            const moved_max = c.limitArrows(limits, .right, &range.max, max_bottom, options.max, options.unit);
            if (moved_min or moved_max) {
                value.* = std.math.clamp(value.*, range.min, range.max);
                c.changed = true;
            }
            min = range.min;
            max = range.max;
        }
        const id = @intFromPtr(value);
        const knob_radius = 8 * s;
        const track: Rect = .{ .x = row.x + knob_radius, .y = row.bottom() - 18 * s, .w = row.w - knob_radius * 2, .h = 4 * s };
        // Easier to hit than the thin track itself.
        const grab_area: Rect = .{ .x = row.x, .y = track.y - 12 * s, .w = row.w, .h = 28 * s };

        if (c.hovers(grab_area) and c.input.pressed) c.held.* = id;
        const holding = c.held.* == id;
        if (holding) {
            if (c.input.mouse) |mouse| {
                const along: f64 = std.math.clamp((mouse[0] - track.x) / track.w, 0, 1);
                // Settle on whole percents, whole degrees, tenths of a second.
                const steps_per_unit = options.unit.stepsPerUnit();
                const new = @round((min + along * (max - min)) * steps_per_unit) / steps_per_unit;
                if (new != value.*) {
                    value.* = new;
                    c.changed = true;
                }
            }
        }

        var number: [16]u8 = undefined;
        const shown = formatValue(&number, value.*, options.unit);
        const label_row: Rect = .{ .x = row.x, .y = row.y + 4 * s, .w = row.w, .h = 26 * s };
        c.canvas.textInRow(label_row, label, style.menu_text);
        c.canvas.textRightInRow(label_row, shown, style.menu_text_dim);

        const along: f32 = @floatCast(std.math.clamp((value.* - min) / (max - min), 0, 1));
        const knob_x = track.x + along * track.w;
        c.canvas.roundedRect(track, track.h / 2, style.menu_track);
        c.canvas.roundedRect(.{ .x = track.x, .y = track.y, .w = knob_x - track.x, .h = track.h }, track.h / 2, style.menu_accent);
        const lively = holding or c.hovers(grab_area);
        c.canvas.disc(.{ knob_x, track.y + track.h / 2 }, if (lively) knob_radius else knob_radius - 1.5 * s, if (lively) style.menu_knob else style.menu_accent);
    }

    /// One end of an adjustable slider: the limit's value with an arrow
    /// either side of it. Clicking an arrow moves the limit one step down
    /// or up, staying within `lowest`..`highest`. Returns whether it moved.
    fn limitArrows(c: *Column, row: Rect, side: enum { left, right }, limit: *f64, lowest: f64, highest: f64, unit: Unit) bool {
        const s = c.scale;
        var number: [16]u8 = undefined;
        const shown = formatValue(&number, limit.*, unit);
        const text_width = c.canvas.font.measure(shown);
        const arrow_width = 20 * s;
        const width = text_width + arrow_width * 2;
        const x = if (side == .left) row.x else row.right() - width;
        // The limits sit just under the track, tucked up toward it.
        const y = row.y - 6 * s;

        var moved = false;
        for ([_]Direction{ .down, .up }) |direction| {
            const area: Rect = .{ .x = if (direction == .down) x else x + arrow_width + text_width, .y = y, .w = arrow_width, .h = row.h };
            const next = stepLimit(limit.*, direction, unit);
            const possible = next != null and next.? >= lowest and next.? <= highest;
            const hovered = possible and c.hovers(area);
            if (hovered and c.input.pressed) {
                limit.* = next.?;
                moved = true;
            }
            // A small triangle pointing left (lower) or right (higher).
            const tip: f32 = if (direction == .down) -1 else 1;
            const cx = area.x + area.w / 2;
            const cy = area.y + area.h / 2;
            const color = if (hovered) style.menu_text_bright else if (possible) style.menu_text_dim else style.menu_track;
            c.canvas.triangle(.{ cx + tip * 4 * s, cy }, .{ cx - tip * 3 * s, cy - 5 * s }, .{ cx - tip * 3 * s, cy + 5 * s }, color);
        }
        c.canvas.textInRow(.{ .x = x + arrow_width, .y = y, .w = text_width, .h = row.h }, shown, style.menu_text_dim);
        return moved;
    }

    /// The lamp that lights the terrain (see lamp.zig): a ball with the lamp
    /// standing on it, and beside it an upright line for the lamp's height.
    ///
    /// The ball is the globe as the camera sees it. Dragging rolls it, and
    /// the lamp with it, round to the far side if you like. The ball is
    /// lit as the globe will be, and the rings on it are the places where
    /// the lamp is equally far away; they are there to show the rolling.
    pub fn lamp(c: *Column, label: []const u8, direction: *[3]f64, height: *f64, ambient: f64) void {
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

        var number: [32]u8 = undefined;
        c.canvas.textInRow(label_row, label, style.menu_text);
        c.canvas.textRightInRow(label_row, formatKilometres(&number, height.* * style.earth_radius_m / 1000), style.menu_text_dim);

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
        c.drawBall(center, radius, d, height.*, ambient);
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

    /// The ball of the lamp control, lit by the lamp as the globe is.
    fn drawBall(c: *Column, center: Point, radius: f32, direction: math.Vec3, height: f64, ambient: f64) void {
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
                const light: f32 = @floatCast(lamp_zig.brightness(place, direction, height, ambient));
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

    /// A list of alternatives under a title, one of which is chosen (pass
    /// an index past the end when none is). Clicking another chooses it.
    pub fn choice(c: *Column, title: []const u8, labels: []const []const u8, chosen: *usize) void {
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

    /// Returns true on the frame the button is clicked.
    pub fn button(c: *Column, label: []const u8) bool {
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
        _ = c.take(4);
        var rows = word_wrap.rows(string, c.width, c.canvas.font);
        while (rows.next()) |row| c.canvas.textInRow(c.take(line_height), row, style.menu_text_dim);
        _ = c.take(4);
    }

    /// A thin line between groups of controls.
    pub fn divider(c: *Column) void {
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
        // While something is held (a slider being dragged), nothing else reacts.
        return c.held.* == null and area.contains(mouse) and c.visible.contains(mouse);
    }
};

fn formatValue(buffer: []u8, value: f64, unit: Unit) []const u8 {
    return switch (unit) {
        .percent => std.fmt.bufPrint(buffer, "{d:.0}%", .{value * 100}),
        .degrees => std.fmt.bufPrint(buffer, "{d:.0}\u{b0}", .{value}),
        .times => std.fmt.bufPrint(buffer, "{d:.0}\u{d7}", .{value}),
        .pixels => std.fmt.bufPrint(buffer, "{d:.0} px", .{value}),
        .seconds => std.fmt.bufPrint(buffer, "{d:.1} s", .{value}),
        .count => std.fmt.bufPrint(buffer, "{d:.0}", .{value}),
        .altitude => formatKilometres(buffer, value * style.earth_radius_m / 1000),
    } catch "";
}

/// A distance to two figures, with its thousands set apart: "64,000 km".
fn formatKilometres(buffer: []u8, kilometres: f64) []const u8 {
    var unit: f64 = 1;
    while (kilometres / unit >= 100) unit *= 10;
    const rounded: u64 = @intFromFloat(@round(kilometres / unit) * unit);
    var digits_buffer: [24]u8 = undefined;
    const digits = std.fmt.bufPrint(&digits_buffer, "{d}", .{rounded}) catch return "";
    var length: usize = 0;
    for (digits, 0..) |digit, i| {
        if (i > 0 and (digits.len - i) % 3 == 0) {
            buffer[length] = ',';
            length += 1;
        }
        buffer[length] = digit;
        length += 1;
    }
    const suffix = " km";
    @memcpy(buffer[length..][0..suffix.len], suffix);
    return buffer[0 .. length + suffix.len];
}

const Direction = enum { down, up };

/// The next of `limit_steps` below or above `value`, if there is one.
fn stepLimit(value: f64, direction: Direction, unit: Unit) ?f64 {
    const step_size: f64 = if (unit == .percent) 0.1 else 1;
    const tolerance = step_size * 1e-6;
    switch (direction) {
        .up => for (limit_steps) |step| {
            if (step * step_size > value + tolerance) return step * step_size;
        },
        .down => {
            var i = limit_steps.len;
            while (i > 0) : (i -= 1) {
                const step = limit_steps[i - 1] * step_size;
                if (step < value - tolerance) return step;
            }
        },
    }
    return null;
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
