//! Flat things drawn over the globe: text, rectangles and simple shapes.
//!
//! Everything ends up as coloured triangles in one list, which is rebuilt
//! every frame and handed to the renderer. Positions are in framebuffer
//! pixels from the window's top-left corner.

const std = @import("std");
const style = @import("style.zig");
const Font = @import("text.zig").Font;
const unicode = @import("unicode.zig");
const Allocator = std.mem.Allocator;

pub const Color = style.Color;
pub const Point = [2]f32;

pub const Rect = struct {
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,

    pub fn right(r: Rect) f32 {
        return r.x + r.w;
    }

    pub fn bottom(r: Rect) f32 {
        return r.y + r.h;
    }

    pub fn contains(r: Rect, point: Point) bool {
        return point[0] >= r.x and point[1] >= r.y and point[0] < r.right() and point[1] < r.bottom();
    }

    /// The part of `a` that is also inside `b`.
    pub fn intersect(a: Rect, b: Rect) Rect {
        const x = @max(a.x, b.x);
        const y = @max(a.y, b.y);
        return .{
            .x = x,
            .y = y,
            .w = @max(@min(a.right(), b.right()) - x, 0),
            .h = @max(@min(a.bottom(), b.bottom()) - y, 0),
        };
    }
};

pub const Vertex = extern struct {
    position: Point,
    uv: [2]f32,
    color: [4]u8,
};

pub const Canvas = struct {
    gpa: Allocator,
    font: *Font,
    vertices: std.ArrayList(Vertex) = .empty,
    layers: std.ArrayList(Layer) = .empty,

    /// A run of vertices that is cut off at the edges of one rectangle.
    pub const Layer = struct {
        first_vertex: u32,
        clip: ?Rect,
    };

    pub fn clear(canvas: *Canvas) void {
        canvas.vertices.clearRetainingCapacity();
        canvas.layers.clearRetainingCapacity();
        canvas.setClip(null);
    }

    /// Everything drawn from now on is cut off at the edges of `clip`
    /// (null: the whole window).
    pub fn setClip(canvas: *Canvas, clip: ?Rect) void {
        canvas.layers.append(canvas.gpa, .{ .first_vertex = @intCast(canvas.vertices.items.len), .clip = clip }) catch {};
    }

    pub fn rect(canvas: *Canvas, r: Rect, color: Color) void {
        canvas.quad(.{ r.x, r.y, r.right(), r.bottom() }, @splat(canvas.solidUv()), color);
    }

    pub fn triangle(canvas: *Canvas, a: Point, b: Point, c: Point, color: Color) void {
        const uv: [2]f32 = @splat(canvas.solidUv());
        const rgba = style.toBytes(color);
        canvas.vertices.appendSlice(canvas.gpa, &.{
            .{ .position = a, .uv = uv, .color = rgba },
            .{ .position = b, .uv = uv, .color = rgba },
            .{ .position = c, .uv = uv, .color = rgba },
        }) catch {};
    }

    /// A four-cornered patch whose colour runs smoothly from each corner's
    /// to the next's; the corners are given in order round it.
    pub fn shadedQuad(canvas: *Canvas, corners: [4]Point, colors: [4]Color) void {
        const uv: [2]f32 = @splat(canvas.solidUv());
        var vertices: [4]Vertex = undefined;
        for (&vertices, corners, colors) |*vertex, corner, color| vertex.* = .{ .position = corner, .uv = uv, .color = style.toBytes(color) };
        canvas.vertices.appendSlice(canvas.gpa, &.{ vertices[0], vertices[1], vertices[2], vertices[0], vertices[2], vertices[3] }) catch {};
    }

    /// A filled shape with no dents, given by its corners in order.
    pub fn polygon(canvas: *Canvas, corners: []const Point, color: Color) void {
        for (1..corners.len - 1) |i| canvas.triangle(corners[0], corners[i], corners[i + 1], color);
    }

    /// A straight line of the given width.
    pub fn line(canvas: *Canvas, from: Point, to: Point, width: f32, color: Color) void {
        const along: Point = .{ to[0] - from[0], to[1] - from[1] };
        const length = @sqrt(along[0] * along[0] + along[1] * along[1]);
        if (length < 1e-4) return;
        const half: Point = .{ -along[1] / length * width / 2, along[0] / length * width / 2 };
        canvas.polygon(&.{
            .{ from[0] - half[0], from[1] - half[1] },
            .{ to[0] - half[0], to[1] - half[1] },
            .{ to[0] + half[0], to[1] + half[1] },
            .{ from[0] + half[0], from[1] + half[1] },
        }, color);
    }

    pub fn disc(canvas: *Canvas, center: Point, radius: f32, color: Color) void {
        var corners: [24]Point = undefined;
        for (&corners, 0..) |*corner, i| {
            const angle = std.math.tau * @as(f32, @floatFromInt(i)) / corners.len;
            corner.* = .{ center[0] + @cos(angle) * radius, center[1] + @sin(angle) * radius };
        }
        canvas.polygon(&corners, color);
    }

    pub fn roundedRect(canvas: *Canvas, r: Rect, radius: f32, color: Color) void {
        const rounding = @min(radius, r.w / 2, r.h / 2);
        if (rounding < 0.5) return canvas.rect(r, color);
        const steps = 6; // points per corner
        // The centres of the four corner arcs, clockwise from the top-left,
        // and the angle each arc starts at.
        const centers = [4]Point{
            .{ r.x + rounding, r.y + rounding },
            .{ r.right() - rounding, r.y + rounding },
            .{ r.right() - rounding, r.bottom() - rounding },
            .{ r.x + rounding, r.bottom() - rounding },
        };
        var corners: [4 * steps]Point = undefined;
        for (centers, 0..) |center, corner| {
            for (0..steps) |step| {
                const quarter_turns = @as(f32, @floatFromInt(corner)) + 2 + @as(f32, @floatFromInt(step)) / (steps - 1);
                const angle = quarter_turns * std.math.pi / 2;
                corners[corner * steps + step] = .{ center[0] + @cos(angle) * rounding, center[1] + @sin(angle) * rounding };
            }
        }
        canvas.polygon(&corners, color);
    }

    /// Draws one line of UTF-8 text with its top-left corner at (x, y).
    pub fn text(canvas: *Canvas, x: f32, y: f32, string: []const u8, color: Color) void {
        const font = canvas.font;
        var pen_x = x;
        const baseline = @round(y + font.ascent);
        var codepoints = unicode.codePointsOf(string);
        while (codepoints.nextCodepoint()) |codepoint| {
            const g = font.glyph(codepoint);
            const width: f32 = @floatFromInt(g.x1 - g.x0);
            const height: f32 = @floatFromInt(g.y1 - g.y0);
            const left = @round(pen_x + g.xoff);
            const top = baseline + g.yoff;
            const s = font.atlas_size;
            canvas.quad(
                .{ left, top, left + width, top + height },
                .{ @as(f32, @floatFromInt(g.x0)) / s, @as(f32, @floatFromInt(g.y0)) / s, @as(f32, @floatFromInt(g.x1)) / s, @as(f32, @floatFromInt(g.y1)) / s },
                color,
            );
            pen_x += g.xadvance;
        }
    }

    /// Text centred top to bottom in `r`, starting at its left edge.
    pub fn textInRow(canvas: *Canvas, r: Rect, string: []const u8, color: Color) void {
        canvas.text(r.x, r.y + (r.h - canvas.font.line_height) / 2, string, color);
    }

    /// Like `textInRow`, but ending at the right edge of `r`.
    pub fn textRightInRow(canvas: *Canvas, r: Rect, string: []const u8, color: Color) void {
        canvas.text(r.right() - canvas.font.measure(string), r.y + (r.h - canvas.font.line_height) / 2, string, color);
    }

    /// Plain shapes are drawn with the text shader too, by pointing every
    /// corner at a solid block in the font atlas.
    fn solidUv(canvas: *const Canvas) f32 {
        return (canvas.font.atlas_size - 2) / canvas.font.atlas_size;
    }

    /// `box` and `uv` are left, top, right, bottom.
    fn quad(canvas: *Canvas, box: [4]f32, uv: [4]f32, color: Color) void {
        const rgba = style.toBytes(color);
        const corners = [4]Vertex{
            .{ .position = .{ box[0], box[1] }, .uv = .{ uv[0], uv[1] }, .color = rgba },
            .{ .position = .{ box[2], box[1] }, .uv = .{ uv[2], uv[1] }, .color = rgba },
            .{ .position = .{ box[2], box[3] }, .uv = .{ uv[2], uv[3] }, .color = rgba },
            .{ .position = .{ box[0], box[3] }, .uv = .{ uv[0], uv[3] }, .color = rgba },
        };
        canvas.vertices.appendSlice(canvas.gpa, &.{ corners[0], corners[1], corners[2], corners[0], corners[2], corners[3] }) catch {};
    }
};
