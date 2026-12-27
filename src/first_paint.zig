//! The window's colour before the first frame.
//!
//! Windows shows a new window white until something is drawn in it, and
//! the first frame is some 0.4 s after the program starts: half of that
//! goes to creating the Direct3D device, before the app's own code is
//! called at all. sokol registers its window class without a background
//! brush and takes no colour for one, so a second thread watches for the
//! window and fills it with the sky's colour by GDI until the first frame
//! is presented. Elsewhere this does nothing.

const std = @import("std");
const builtin = @import("builtin");

var color: u32 = 0; // a COLORREF: 0x00BBGGRR
var presented: std.atomic.Value(bool) = .init(false);

/// Call on the thread that will make the window, before it does.
/// `rgb` is the colour, each channel 0..1.
pub fn begin(rgb: [3]f32) void {
    if (builtin.os.tag != .windows) return;
    for (rgb, 0..) |channel, i| color |= @as(u32, @intFromFloat(@round(channel * 255))) << @intCast(8 * i);
    const watcher = std.Thread.spawn(.{}, watch, .{GetCurrentThreadId()}) catch return;
    watcher.detach();
}

/// Call once a frame has been presented: from then on the window is
/// Direct3D's alone.
pub fn end() void {
    presented.store(true, .release);
}

fn watch(window_thread: u32) void {
    // Not for ever, should no frame ever come.
    for (0..2000) |_| {
        if (presented.load(.acquire)) return;
        _ = EnumThreadWindows(window_thread, fill, 0);
        Sleep(1);
    }
}

fn fill(window: *anyopaque, _: isize) callconv(.winapi) c_int {
    if (IsWindowVisible(window) == 0) return 1;
    var area: [4]i32 = undefined; // left, top, right, bottom
    if (GetClientRect(window, &area) == 0 or area[2] <= 0 or area[3] <= 0) return 1;
    const dc = GetDC(window) orelse return 1;
    defer _ = ReleaseDC(window, dc);
    const brush = CreateSolidBrush(color) orelse return 1;
    defer _ = DeleteObject(brush);
    _ = FillRect(dc, &area, brush);
    return 1;
}

extern "kernel32" fn GetCurrentThreadId() callconv(.winapi) u32;
extern "kernel32" fn Sleep(milliseconds: u32) callconv(.winapi) void;
extern "user32" fn EnumThreadWindows(thread: u32, callback: *const fn (*anyopaque, isize) callconv(.winapi) c_int, parameter: isize) callconv(.winapi) c_int;
extern "user32" fn IsWindowVisible(window: *anyopaque) callconv(.winapi) c_int;
extern "user32" fn GetDC(window: *anyopaque) callconv(.winapi) ?*anyopaque;
extern "user32" fn ReleaseDC(window: *anyopaque, dc: *anyopaque) callconv(.winapi) c_int;
extern "user32" fn GetClientRect(window: *anyopaque, area: *[4]i32) callconv(.winapi) c_int;
extern "user32" fn FillRect(dc: *anyopaque, area: *const [4]i32, brush: *anyopaque) callconv(.winapi) c_int;
extern "gdi32" fn CreateSolidBrush(color: u32) callconv(.winapi) ?*anyopaque;
extern "gdi32" fn DeleteObject(object: *anyopaque) callconv(.winapi) c_int;
