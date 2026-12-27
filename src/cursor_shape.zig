//! The mouse cursor's silhouette, for the shadow it casts on the globe
//! (`cursor_light` in shaders.glsl).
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
//!
//! A cursor the app draws itself (cursor_picture.zig) is the same thing
//! with colours: its alpha channel is its coverage.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

const on_windows = builtin.os.tag == .windows;

pub const Shape = struct {
    /// Coverage, one byte a pixel, of a square `side` pixels across with
    /// the cursor's bitmap in its middle. The square is at least twice the
    /// bitmap's size and a power of two, so that every mip level of it has
    /// a transparent margin for the shadow's penumbra to fade into.
    coverage: []u8,
    side: u32,
    /// The hot spot (the pixel that does the pointing), in the square.
    hot_spot: [2]f32,
    /// The direction across the screen, y down, from the hot spot along
    /// the cursor's body: toward the centroid of the system cursor's
    /// coverage, and straight up for a cursor the app draws, which stands
    /// upright on its hot spot. The cursor's height is measured this way.
    body: [2]f32,
    /// The colours of a cursor the app draws in place of the system's:
    /// RGBA with straight alpha over the same square. Null for the
    /// system's own cursor, which the system draws.
    picture: ?[]u8 = null,

    pub fn deinit(shape: Shape, gpa: Allocator) void {
        gpa.free(shape.coverage);
        if (shape.picture) |picture| gpa.free(picture);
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

/// The silhouette of a cursor that `showing` or `systemArrow` returned.
pub fn read(gpa: Allocator, cursor: usize) !Shape {
    if (!on_windows or cursor == 0) return error.NoCursor;
    const handle: Handle = @ptrFromInt(cursor);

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
    return fromCoverage(gpa, covered, size, .{ @floatFromInt(hot_spot[0]), @floatFromInt(hot_spot[1]) });
}

/// A cursor drawn by the app: `rgba` is its bitmap of `size`, with straight
/// alpha, and `hot_spot` the pixel of it that points.
pub fn fromPicture(gpa: Allocator, rgba: []const u8, size: [2]u32, hot_spot: [2]f32) !Shape {
    const covered = try gpa.alloc(u8, @as(usize, size[0]) * size[1]);
    defer gpa.free(covered);
    for (covered, 0..) |*value, pixel| value.* = rgba[pixel * 4 + 3];
    var shape = try fromCoverage(gpa, covered, size, hot_spot);
    errdefer shape.deinit(gpa);

    const picture = try gpa.alloc(u8, @as(usize, shape.side) * shape.side * 4);
    @memset(picture, 0);
    const margin = marginOf(shape.side, size);
    for (0..size[1]) |y| {
        const row = rgba[y * size[0] * 4 ..][0 .. size[0] * 4];
        @memcpy(picture[((y + margin[1]) * shape.side + margin[0]) * 4 ..][0..row.len], row);
    }
    shape.picture = picture;
    shape.body = .{ 0, -1 };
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
    @memset(coverage, 0);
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

test "a drawn cursor keeps its colours over the same square as its coverage" {
    // Two pixels side by side: opaque red, then half-covering green.
    const rgba = [_]u8{ 255, 0, 0, 255, 0, 255, 0, 128 };
    const shape = try fromPicture(testing.allocator, &rgba, .{ 2, 1 }, .{ 0, 0 });
    defer shape.deinit(testing.allocator);

    try testing.expectEqual(@as(u32, 4), shape.side);
    try testing.expectEqualSlices(u8, &.{ 0, 255, 128, 0 }, shape.coverage[1 * 4 ..][0..4]);
    try testing.expectEqualSlices(u8, &rgba, shape.picture.?[(1 * 4 + 1) * 4 ..][0..8]);
    try testing.expectEqual([2]f32{ 1, 1 }, shape.hot_spot);
}
