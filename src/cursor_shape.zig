//! The system cursor's silhouette, for the shadow it casts on the globe:
//! the texture of the cut-out that stands in for it (`cutOut` in
//! cursor_model.zig).
//!
//! The cursor is the operating system's, so its bitmap is asked of the
//! system. Cursors come as colour with alpha, as colour with a 1-bit mask,
//! or as two 1-bit masks (AND and XOR); rather than decode each, the cursor
//! is drawn by GDI over black and over white, and its coverage recovered
//! from the difference of the two renders. A pixel that inverts what is
//! under it (the XOR mask of an I-beam) comes out fully covered.
//!
//! Only Windows has an implementation; elsewhere the system's cursor has
//! no silhouette, and so no shadow.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

const on_windows = builtin.os.tag == .windows;

pub const Shape = struct {
    /// Coverage, one byte a pixel, of a square `side` pixels across with
    /// the cursor's bitmap in its middle. The square is at least twice the
    /// bitmap's size and a power of two, so that every mip level of it has
    /// a transparent margin.
    coverage: []u8,
    /// The cursor's colours in the same square, four bytes a pixel, red
    /// first, alpha not multiplied in: as it looks over a dark ground,
    /// where a pixel inverts what is under it.
    rgba: []u8,
    side: u32,
    /// The hot spot (the pixel that does the pointing), in the square.
    hot_spot: [2]f32,
    /// The direction across the screen, y down, from the hot spot along
    /// the cursor's body: toward the centroid of its coverage. The
    /// cursor's height is measured this way.
    body: [2]f32,

    pub fn deinit(shape: Shape, gpa: Allocator) void {
        gpa.free(shape.coverage);
        gpa.free(shape.rgba);
    }

    /// A row of neighbouring pixels of one colour, from `x` rightward.
    pub const Run = struct { x: u16, y: u16, length: u16, rgba: [4]u8 };

    /// The cursor as the fewest such rows, for drawing it as rectangles.
    pub fn runs(shape: Shape, gpa: Allocator) ![]Run {
        var found: std.ArrayList(Run) = .empty;
        errdefer found.deinit(gpa);
        for (0..shape.side) |y| {
            var x: usize = 0;
            while (x < shape.side) {
                const pixel = shape.rgba[(y * shape.side + x) * 4 ..][0..4].*;
                var end = x + 1;
                while (end < shape.side and std.mem.eql(u8, &pixel, shape.rgba[(y * shape.side + end) * 4 ..][0..4])) end += 1;
                if (pixel[3] != 0) try found.append(gpa, .{ .x = @intCast(x), .y = @intCast(y), .length = @intCast(end - x), .rgba = pixel });
                x = end;
            }
        }
        return found.toOwnedSlice(gpa);
    }
};

/// Identifies the cursor this thread's window shows, for telling when it
/// has changed; 0 when there is no reading it. To be called from the
/// thread that runs the window.
pub fn showing() usize {
    if (!on_windows) return 0;
    // Until the mouse first enters the window nothing has been set, and
    // the arrow is what will be.
    const cursor = GetCursor() orelse LoadCursorW(null, arrow) orelse return 0;
    return @intFromPtr(cursor);
}

/// Identifies the system's arrow, whatever is showing.
pub fn systemArrow() usize {
    if (!on_windows) return 0;
    return @intFromPtr(LoadCursorW(null, arrow) orelse return 0);
}

/// The silhouette of a cursor that `showing` or `systemArrow` returned, at
/// the size the system draws it on a display of the given scale.
pub fn read(gpa: Allocator, cursor: usize, display_scale: f32) !Shape {
    if (!on_windows or cursor == 0) return error.NoCursor;
    // A cursor's handle has its bitmap at the nominal size, whatever size
    // the user has set for the pointer; the system draws it at that size
    // (CursorBaseSize, in pixels at 96 dots an inch) from the cursor's
    // file. A copy made from the resource is of the size asked for.
    var base: u32 = 32;
    var base_bytes: u32 = @sizeOf(u32);
    _ = RegGetValueW(current_user, std.unicode.utf8ToUtf16LeStringLiteral("Control Panel\\Cursors"), std.unicode.utf8ToUtf16LeStringLiteral("CursorBaseSize"), only_dword, null, &base, &base_bytes);
    const drawn: c_int = @intFromFloat(@round(@as(f32, @floatFromInt(std.math.clamp(base, 16, 512))) * display_scale));
    const copy = CopyImage(@ptrFromInt(cursor), image_cursor, drawn, drawn, copy_from_resource);
    defer if (copy) |made| {
        _ = DestroyCursor(made);
    };
    const handle: Handle = copy orelse @ptrFromInt(cursor);

    var info: IconInfo = undefined;
    if (GetIconInfo(handle, &info) == 0) return error.NoCursor;
    // GetIconInfo hands out copies of the bitmaps, which are ours to delete.
    defer {
        if (info.mask) |bitmap| _ = DeleteObject(bitmap);
        if (info.color) |bitmap| _ = DeleteObject(bitmap);
    }
    var bitmap: Bitmap = undefined;
    if (GetObjectW(info.mask orelse return error.NoCursor, @sizeOf(Bitmap), &bitmap) == 0) return error.NoCursor;
    // A cursor with no colour bitmap keeps its AND and XOR masks one above
    // the other in the mask bitmap.
    const rows = if (info.color == null) @divTrunc(bitmap.height, 2) else bitmap.height;
    if (bitmap.width <= 0 or rows <= 0 or bitmap.width > 1024 or rows > 1024) return error.NoCursor;
    const size = [2]u32{ @intCast(bitmap.width), @intCast(rows) };

    const dc = CreateCompatibleDC(null) orelse return error.NoCursor;
    defer _ = DeleteDC(dc);
    const header: BitmapHeader = .{ .width = bitmap.width, .height = -rows }; // negative: top row first
    var bits: ?[*]u8 = null;
    const canvas = CreateDIBSection(dc, &header, 0, &bits, null, 0) orelse return error.NoCursor;
    defer _ = DeleteObject(canvas);
    const previous = SelectObject(dc, canvas);
    defer _ = SelectObject(dc, previous);
    const pixels = (bits orelse return error.NoCursor)[0 .. @as(usize, size[0]) * size[1] * 4];

    const on_black = try gpa.alloc(u8, pixels.len);
    defer gpa.free(on_black);
    @memset(pixels, 0);
    if (DrawIconEx(dc, 0, 0, handle, bitmap.width, rows, 0, null, mask_and_image) == 0) return error.NoCursor;
    _ = GdiFlush();
    @memcpy(on_black, pixels);
    @memset(pixels, 255);
    if (DrawIconEx(dc, 0, 0, handle, bitmap.width, rows, 0, null, mask_and_image) == 0) return error.NoCursor;
    _ = GdiFlush();
    return fromRenders(gpa, on_black, pixels, size, .{ info.hot_spot_x, info.hot_spot_y });
}

/// `on_black` and `on_white` are the cursor drawn over black and over
/// white, four bytes a pixel with green second, `size` pixels in all.
fn fromRenders(gpa: Allocator, on_black: []const u8, on_white: []const u8, size: [2]u32, hot_spot: [2]u32) !Shape {
    const covered = try gpa.alloc(u8, @as(usize, size[0]) * size[1]);
    defer gpa.free(covered);
    for (covered, 0..) |*value, pixel| {
        // What of the background shows through: all of it where the two
        // renders differ by the whole range, none where they agree.
        const shows_through = @as(i32, on_white[pixel * 4 + 1]) - on_black[pixel * 4 + 1];
        value.* = @intCast(255 - std.math.clamp(shows_through, 0, 255));
    }
    var shape = try fromCoverage(gpa, covered, size, .{ @floatFromInt(hot_spot[0]), @floatFromInt(hot_spot[1]) });
    // Over black the render is the cursor's colour times its coverage.
    const margin = marginOf(shape.side, size);
    for (0..size[1]) |y| {
        for (0..size[0]) |x| {
            const pixel = y * size[0] + x;
            if (covered[pixel] == 0) continue;
            const out = shape.rgba[((y + margin[1]) * shape.side + x + margin[0]) * 4 ..][0..4];
            // GDI has blue first.
            for (out[0..3], [3]usize{ 2, 1, 0 }) |*channel, from| channel.* = @intCast(@min(@as(u32, on_black[pixel * 4 + from]) * 255 / covered[pixel], 255));
            out[3] = covered[pixel];
        }
    }
    return shape;
}

/// Where a bitmap of `size` starts in the square it is centred in.
fn marginOf(side: u32, size: [2]u32) [2]u32 {
    return .{ (side - size[0]) / 2, (side - size[1]) / 2 };
}

/// Centres a bitmap's coverage in its square and finds which way its body
/// lies from the hot spot.
fn fromCoverage(gpa: Allocator, covered: []const u8, size: [2]u32, hot_spot: [2]f32) !Shape {
    const side = try std.math.ceilPowerOfTwo(u32, 2 * @max(size[0], size[1]));
    const coverage = try gpa.alloc(u8, @as(usize, side) * side);
    errdefer gpa.free(coverage);
    @memset(coverage, 0);
    const rgba = try gpa.alloc(u8, @as(usize, side) * side * 4);
    @memset(rgba, 0);
    const margin = marginOf(side, size);

    // The centroid of the coverage, measured from the hot spot.
    var moment = [2]f64{ 0, 0 };
    var total: f64 = 0;
    for (0..size[1]) |y| {
        for (0..size[0]) |x| {
            const value = covered[y * size[0] + x];
            coverage[(y + margin[1]) * side + x + margin[0]] = value;
            const weight: f64 = @floatFromInt(value);
            moment[0] += weight * (@as(f64, @floatFromInt(x)) - hot_spot[0]);
            moment[1] += weight * (@as(f64, @floatFromInt(y)) - hot_spot[1]);
            total += weight;
        }
    }
    const toward_centroid = if (total > 0) [2]f64{ moment[0] / total, moment[1] / total } else [2]f64{ 0, 0 };
    const distance = @sqrt(toward_centroid[0] * toward_centroid[0] + toward_centroid[1] * toward_centroid[1]);
    return .{
        .coverage = coverage,
        .rgba = rgba,
        .side = side,
        .hot_spot = .{ hot_spot[0] + @as(f32, @floatFromInt(margin[0])), hot_spot[1] + @as(f32, @floatFromInt(margin[1])) },
        // A cursor whose hot spot is its middle (a crosshair) has no body
        // to speak of; it is taken to hang down and to the right, as the
        // arrow does.
        .body = if (distance < 1) .{ std.math.sqrt1_2, std.math.sqrt1_2 } else .{ @floatCast(toward_centroid[0] / distance), @floatCast(toward_centroid[1] / distance) },
    };
}

const Handle = *opaque {};

/// ICONINFO
const IconInfo = extern struct {
    is_icon: c_int,
    hot_spot_x: u32,
    hot_spot_y: u32,
    mask: ?Handle,
    color: ?Handle,
};

/// BITMAP
const Bitmap = extern struct {
    type: c_long,
    width: c_long,
    height: c_long,
    width_bytes: c_long,
    planes: u16,
    bits_per_pixel: u16,
    bits: ?*anyopaque,
};

/// BITMAPINFOHEADER, for 32 bits a pixel, uncompressed
const BitmapHeader = extern struct {
    header_size: u32 = @sizeOf(BitmapHeader),
    width: c_long,
    height: c_long,
    planes: u16 = 1,
    bits_per_pixel: u16 = 32,
    compression: u32 = 0,
    image_size: u32 = 0,
    pixels_per_meter_x: c_long = 0,
    pixels_per_meter_y: c_long = 0,
    colors_used: u32 = 0,
    colors_important: u32 = 0,
};

const arrow: usize = 32512; // IDC_ARROW
const mask_and_image = 0x3; // DI_NORMAL

const image_cursor = 2; // IMAGE_CURSOR
const copy_from_resource = 0x4000; // LR_COPYFROMRESOURCE
const current_user: usize = 0x80000001; // HKEY_CURRENT_USER
const only_dword = 0x10; // RRF_RT_REG_DWORD

extern "user32" fn CopyImage(image: Handle, kind: u32, width: c_int, height: c_int, flags: u32) callconv(.winapi) ?Handle;
extern "user32" fn DestroyCursor(cursor: Handle) callconv(.winapi) c_int;
extern "advapi32" fn RegGetValueW(key: usize, sub_key: [*:0]const u16, value: [*:0]const u16, flags: u32, kind: ?*u32, data: ?*anyopaque, size: ?*u32) callconv(.winapi) c_long;
extern "user32" fn GetCursor() callconv(.winapi) ?Handle;
extern "user32" fn LoadCursorW(instance: ?*anyopaque, name: usize) callconv(.winapi) ?Handle;
extern "user32" fn GetIconInfo(icon: Handle, info: *IconInfo) callconv(.winapi) c_int;
extern "user32" fn DrawIconEx(dc: Handle, x: c_int, y: c_int, icon: Handle, width: c_int, height: c_int, animation_step: u32, flicker_free_brush: ?Handle, flags: u32) callconv(.winapi) c_int;
extern "gdi32" fn GetObjectW(object: Handle, size: c_int, out: *anyopaque) callconv(.winapi) c_int;
extern "gdi32" fn CreateCompatibleDC(dc: ?Handle) callconv(.winapi) ?Handle;
extern "gdi32" fn CreateDIBSection(dc: Handle, header: *const BitmapHeader, color_use: u32, bits: *?[*]u8, section: ?Handle, offset: u32) callconv(.winapi) ?Handle;
extern "gdi32" fn SelectObject(dc: Handle, object: ?Handle) callconv(.winapi) ?Handle;
extern "gdi32" fn DeleteObject(object: Handle) callconv(.winapi) c_int;
extern "gdi32" fn DeleteDC(dc: Handle) callconv(.winapi) c_int;
extern "gdi32" fn GdiFlush() callconv(.winapi) c_int;

const testing = std.testing;

test "coverage from the two renders, the margin, and the body's direction" {
    // Three pixels in a row, hot spot on the first: clear, half covered by
    // grey, and inverting (white over black, black over white).
    const on_black = [_]u8{ 0, 0, 0, 0, 64, 64, 64, 0, 255, 255, 255, 0 };
    const on_white = [_]u8{ 255, 255, 255, 0, 191, 191, 191, 0, 0, 0, 0, 0 };
    const shape = try fromRenders(testing.allocator, &on_black, &on_white, .{ 3, 1 }, .{ 0, 0 });
    defer shape.deinit(testing.allocator);

    try testing.expectEqual(@as(u32, 8), shape.side);
    // The bitmap sits in the middle of the square: columns 2..4 of row 3.
    try testing.expectEqualSlices(u8, &.{ 0, 0, 0, 128, 255, 0, 0, 0 }, shape.coverage[3 * 8 ..][0..8]);
    try testing.expectEqual(@as(usize, 62), std.mem.count(u8, shape.coverage, &.{0}));
    try testing.expectEqual([2]f32{ 2, 3 }, shape.hot_spot);
    // Grey at half coverage is white; the inverting pixel is white too,
    // and so the two are not one run.
    const runs = try shape.runs(testing.allocator);
    defer testing.allocator.free(runs);
    try testing.expectEqualSlices(Shape.Run, &.{
        .{ .x = 3, .y = 3, .length = 1, .rgba = .{ 127, 127, 127, 128 } },
        .{ .x = 4, .y = 3, .length = 1, .rgba = .{ 255, 255, 255, 255 } },
    }, runs);
    // All the coverage is to the right of the hot spot.
    try testing.expectApproxEqAbs(@as(f32, 1), shape.body[0], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0), shape.body[1], 1e-6);
}

test "a cursor with its hot spot in the middle hangs down and to the right" {
    const on_black = [_]u8{ 0, 0, 0, 0 };
    const on_white = [_]u8{ 0, 0, 0, 0 };
    const shape = try fromRenders(testing.allocator, &on_black, &on_white, .{ 1, 1 }, .{ 0, 0 });
    defer shape.deinit(testing.allocator);
    try testing.expectApproxEqAbs(shape.body[0], shape.body[1], 1e-6);
    try testing.expect(shape.body[0] > 0);
}
