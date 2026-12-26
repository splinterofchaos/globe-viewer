//! Typing with an input method editor (IME): how Chinese, Japanese and
//! Korean are typed, where several keystrokes compose one character and a
//! list of candidates is offered to choose from.
//!
//! sokol's window knows nothing of IMEs, so this puts a window procedure
//! of its own in front of sokol's ("subclassing" the window), which
//!
//! - keeps from the app the keys the IME has taken for itself, or the
//!   Enter that accepts a candidate would send the globe off as well;
//! - reads out the text being composed, so that it can be shown in place,
//!   underlined, where Windows would otherwise put up a little window of
//!   its own for it;
//! - puts the list of candidates beside the place where that text is;
//! - hands text that has been settled on to sokol as typed characters,
//!   so the app receives it like any other typing.
//!
//! While nothing is being typed into, the IME is switched off, so that
//! the keyboard shortcuts work whatever the input language.
//!
//! Only Windows has an implementation; elsewhere these do nothing.
//!
//! Reference: the Win32 Input Method Manager,
//! https://learn.microsoft.com/en-us/windows/win32/intl/input-method-manager

const std = @import("std");
const builtin = @import("builtin");

const on_windows = builtin.os.tag == .windows;

/// The window, and the window procedure that was there first (sokol's).
var window: Hwnd = null;
var sokols_procedure: isize = 0;
/// Windows starts every window with its IME on.
var enabled = true;

/// The text being composed, as UTF-8.
var composing_buffer: [192]u8 = undefined;
var composing_length: usize = 0;

/// Where that text is in the window, in pixels: left, top, right, bottom.
var text_area: [4]i32 = .{ 0, 0, 0, 0 };

/// To be called once the window exists, with `sapp.win32GetHwnd()`.
pub fn install(hwnd: ?*const anyopaque) void {
    if (!on_windows or hwnd == null) return;
    window = @constCast(hwnd);
    sokols_procedure = SetWindowLongPtrW(window, window_procedure_slot, @bitCast(@intFromPtr(&windowProcedure)));
    setEnabled(false);
}

/// Switches the IME on while text is being typed, and off otherwise.
pub fn setEnabled(on: bool) void {
    if (!on_windows or window == null or on == enabled) return;
    enabled = on;
    if (!on) {
        // Whatever was half composed is dropped.
        if (ImmGetContext(window)) |context| {
            _ = ImmNotifyIME(context, notify_composition_string, cancel_composition, 0);
            _ = ImmReleaseContext(window, context);
        }
        composing_length = 0;
    }
    _ = ImmAssociateContextEx(window, null, if (on) associate_default_context else 0);
}

/// The text being composed: typed, but not yet settled on. Empty when
/// there is none. It is good until the next window message.
pub fn composition() []const u8 {
    return composing_buffer[0..composing_length];
}

/// Says where in the window the text being composed is drawn, in pixels,
/// for the list of candidates to be put beside.
pub fn setTextArea(x: f32, y: f32, width: f32, height: f32) void {
    const area = [4]i32{ @intFromFloat(x), @intFromFloat(y), @intFromFloat(x + width), @intFromFloat(y + height) };
    if (std.mem.eql(i32, &area, &text_area)) return;
    text_area = area;
    if (composing_length > 0) placeCandidates();
}

fn placeCandidates() void {
    const context = ImmGetContext(window) orelse return;
    defer _ = ImmReleaseContext(window, context);
    const area: Rectangle = .{ .left = text_area[0], .top = text_area[1], .right = text_area[2], .bottom = text_area[3] };
    const corner: Position = .{ .x = area.left, .y = area.top };
    // Some IMEs go by where the composition is and some by where the
    // candidates are told to keep clear of, so both are said.
    _ = ImmSetCompositionWindow(context, &.{ .style = at_point, .position = corner, .area = area });
    _ = ImmSetCandidateWindow(context, &.{ .index = 0, .style = keep_clear_of_area, .position = corner, .area = area });
}

/// What the IME holds of one kind, as UTF-16: the text being composed,
/// or the text just settled on.
fn read(context: InputContext, which: u32, units: []u16) []const u16 {
    const bytes = ImmGetCompositionStringW(context, which, units.ptr, @intCast(units.len * 2));
    if (bytes <= 0) return units[0..0];
    var count: usize = @min(@as(usize, @intCast(bytes)) / 2, units.len);
    // Not half of a character that takes two units.
    if (count > 0 and std.unicode.utf16IsHighSurrogate(units[count - 1])) count -= 1;
    return units[0..count];
}

/// The text being composed has changed, or some has been settled on, or
/// both: `changes` says which.
fn compositionChanged(hwnd: Hwnd, changes: isize) void {
    const context = ImmGetContext(hwnd) orelse return;
    defer _ = ImmReleaseContext(hwnd, context);
    var units: [64]u16 = undefined;
    if (changes & result_string != 0) {
        for (read(context, result_string, &units)) |unit| _ = CallWindowProcW(sokols_procedure, hwnd, character, unit, 0);
    }
    composing_length = std.unicode.utf16LeToUtf8(&composing_buffer, read(context, composition_string, &units)) catch 0;
}

fn windowProcedure(hwnd: Hwnd, message: u32, wparam: usize, lparam: isize) callconv(.winapi) isize {
    var passed_on = lparam;
    switch (message) {
        // A key the IME has dealt with comes marked as such. sokol goes by
        // which key on the keyboard it was, and would act on it too.
        key_down, key_up, system_key_down, system_key_up => {
            if (wparam == key_taken_by_ime) return DefWindowProcW(hwnd, message, wparam, lparam);
        },
        // Windows asks which of the IME's own windows to show: not the one
        // for the text being composed, which the app draws itself. For the
        // same reason the two messages about that text stop here; passed
        // on, they would have that window opened and written in.
        ime_set_context => passed_on &= ~show_composition_window,
        ime_start_composition => {
            placeCandidates();
            return 0;
        },
        ime_composition => {
            compositionChanged(hwnd, lparam);
            placeCandidates();
            return 0;
        },
        ime_end_composition => composing_length = 0,
        else => {},
    }
    return CallWindowProcW(sokols_procedure, hwnd, message, wparam, passed_on);
}

// ---------------------------------------------------------------------------
// The Windows API, as much of it as this needs.

const Hwnd = ?*anyopaque;
const InputContext = *opaque {};
const Position = extern struct { x: i32, y: i32 };
const Rectangle = extern struct { left: i32, top: i32, right: i32, bottom: i32 };
const CompositionForm = extern struct { style: u32, position: Position, area: Rectangle };
const CandidateForm = extern struct { index: u32, style: u32, position: Position, area: Rectangle };

const window_procedure_slot: c_int = -4; // GWLP_WNDPROC
const key_down = 0x100; // WM_KEYDOWN
const key_up = 0x101; // WM_KEYUP
const character = 0x102; // WM_CHAR
const system_key_down = 0x104; // WM_SYSKEYDOWN
const system_key_up = 0x105; // WM_SYSKEYUP
const key_taken_by_ime = 0xE5; // VK_PROCESSKEY
const ime_start_composition = 0x10D; // WM_IME_STARTCOMPOSITION
const ime_end_composition = 0x10E; // WM_IME_ENDCOMPOSITION
const ime_composition = 0x10F; // WM_IME_COMPOSITION
const ime_set_context = 0x281; // WM_IME_SETCONTEXT
const show_composition_window: isize = 0x8000_0000; // ISC_SHOWUICOMPOSITIONWINDOW
const composition_string = 0x8; // GCS_COMPSTR
const result_string = 0x800; // GCS_RESULTSTR
const at_point = 0x2; // CFS_POINT
const keep_clear_of_area = 0x80; // CFS_EXCLUDE
const associate_default_context = 0x10; // IACE_DEFAULT
const notify_composition_string = 0x15; // NI_COMPOSITIONSTR
const cancel_composition = 0x4; // CPS_CANCEL

extern "user32" fn SetWindowLongPtrW(hwnd: Hwnd, index: c_int, value: isize) callconv(.winapi) isize;
extern "user32" fn CallWindowProcW(procedure: isize, hwnd: Hwnd, message: u32, wparam: usize, lparam: isize) callconv(.winapi) isize;
extern "user32" fn DefWindowProcW(hwnd: Hwnd, message: u32, wparam: usize, lparam: isize) callconv(.winapi) isize;
extern "imm32" fn ImmGetContext(hwnd: Hwnd) callconv(.winapi) ?InputContext;
extern "imm32" fn ImmReleaseContext(hwnd: Hwnd, context: InputContext) callconv(.winapi) c_int;
extern "imm32" fn ImmAssociateContextEx(hwnd: Hwnd, context: ?InputContext, flags: u32) callconv(.winapi) c_int;
extern "imm32" fn ImmNotifyIME(context: InputContext, action: u32, index: u32, value: u32) callconv(.winapi) c_int;
extern "imm32" fn ImmGetCompositionStringW(context: InputContext, which: u32, buffer: ?*anyopaque, buffer_bytes: u32) callconv(.winapi) c_long;
extern "imm32" fn ImmSetCompositionWindow(context: InputContext, form: *const CompositionForm) callconv(.winapi) c_int;
extern "imm32" fn ImmSetCandidateWindow(context: InputContext, form: *const CandidateForm) callconv(.winapi) c_int;
