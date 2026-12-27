//! Frame pacing: one frame for each refresh of the display, when the swap
//! chain does not see to that itself.
//!
//! The app presents with a sync interval of 1, which is a request to wait
//! for the display's vertical blank. A system may take the frames without
//! that wait all the same (a driver set to show only the newest frame at
//! each refresh, say), and the app then draws several frames for each one
//! that is shown. So the app measures: a frame that has come round in
//! well under a refresh period was not waited for, and the app then waits
//! for the next refresh itself (DwmFlush, which returns at the desktop
//! compositor's next pass) before it presents.

const std = @import("std");
const builtin = @import("builtin");

/// A frame that comes round in less than this share of the refresh period
/// was not held for the vertical blank.
const soonest = 0.75;
/// The seconds between two readings of the display's refresh rate, which
/// changes with the display's settings.
const period_kept_for = 1.0;

pub const Pacer = struct {
    /// When this frame began and the one before it was handed over, in
    /// seconds by any monotonic clock: only differences are used.
    began: f64 = 0,
    ended: ?f64 = null,
    /// How long the presenting of the frame before, and the reading of
    /// the events after it, took: most of a refresh period when the
    /// present waits for the vertical blank, and next to nothing when it
    /// does not.
    gap: f64 = std.math.inf(f64),
    /// The display's refresh period in seconds, where it is known.
    period: ?f64 = null,
    period_read: f64 = -std.math.inf(f64),

    /// At the start of a frame.
    pub fn begin(pacer: *Pacer, now: f64) void {
        pacer.gap = if (pacer.ended) |ended| now - ended else std.math.inf(f64);
        pacer.began = now;
        if (now - pacer.period_read >= period_kept_for) {
            pacer.period = refreshPeriod();
            pacer.period_read = now;
        }
    }

    /// At the end of a frame, when all of it has been drawn: whether to
    /// wait for the display's next refresh before the frame is presented.
    /// (A frame whose drawing fills the period needs no wait, and neither
    /// does one whose present waits: its gap and its drawing make up a
    /// whole period between them.)
    pub fn tooSoon(pacer: Pacer, now: f64) bool {
        const period = pacer.period orelse return false;
        return (now - pacer.began) + pacer.gap < soonest * period;
    }

    /// When the frame is handed over to be presented, after any wait.
    pub fn end(pacer: *Pacer, now: f64) void {
        pacer.ended = now;
    }
};

/// Blocks until the display's next refresh.
pub fn waitForRefresh() void {
    if (builtin.os.tag != .windows) return;
    _ = DwmFlush();
}

/// The primary display's refresh period in seconds, or null where it
/// cannot be read.
fn refreshPeriod() ?f64 {
    if (builtin.os.tag != .windows) return null;
    var mode: DisplayMode = std.mem.zeroes(DisplayMode);
    mode.size = @sizeOf(DisplayMode);
    if (EnumDisplaySettingsW(null, current_settings, &mode) == 0) return null;
    // 0 and 1 stand for "the hardware's default".
    if (mode.display_frequency <= 1) return null;
    return 1 / @as(f64, @floatFromInt(mode.display_frequency));
}

/// DEVMODEW, of which only the refresh rate is read.
const DisplayMode = extern struct {
    device_name: [32]u16,
    spec_version: u16,
    driver_version: u16,
    size: u16,
    driver_extra: u16,
    fields: u32,
    position_and_orientation: [16]u8,
    color: i16,
    duplex: i16,
    y_resolution: i16,
    tt_option: i16,
    collate: i16,
    form_name: [32]u16,
    log_pixels: u16,
    bits_per_pel: u32,
    pels_width: u32,
    pels_height: u32,
    display_flags: u32,
    display_frequency: u32,
    icm_and_panning: [32]u8,
};
const current_settings: u32 = 0xFFFF_FFFF;

extern "user32" fn EnumDisplaySettingsW(device: ?[*:0]const u16, mode: u32, out: *DisplayMode) callconv(.winapi) c_int;
extern "dwmapi" fn DwmFlush() callconv(.winapi) c_long;

const testing = std.testing;

test "DEVMODEW is laid out as Windows has it" {
    try testing.expectEqual(@as(usize, 220), @sizeOf(DisplayMode));
    try testing.expectEqual(@as(usize, 68), @offsetOf(DisplayMode, "size"));
    try testing.expectEqual(@as(usize, 184), @offsetOf(DisplayMode, "display_frequency"));
}

test "a frame is held only when it has come round in under a refresh period" {
    const period = 1.0 / 144.0;
    var pacer: Pacer = .{ .period = period, .period_read = std.math.inf(f64) };
    // The first frame has nothing before it to go by.
    pacer.begin(10);
    try testing.expect(!pacer.tooSoon(10.001));
    pacer.end(10.001);
    // The present did not wait: the next frame begins at once, and is held.
    pacer.begin(10.0012);
    try testing.expect(pacer.tooSoon(10.0022));
    // Having been held to the refresh, it is handed over; the present
    // again does not wait, and the frame after is held in its turn, so
    // there is one frame a refresh.
    pacer.end(10.0069);
    pacer.begin(10.0071);
    try testing.expect(pacer.tooSoon(10.0081));
    pacer.end(10.0139);

    // A present that waits for the vertical blank: the gap is the rest of
    // the period, and nothing is held, whether the drawing is quick or slow.
    pacer.begin(10.0139 + period - 0.001);
    try testing.expect(!pacer.tooSoon(10.0139 + period));
    pacer.end(10.0139 + period);
    pacer.begin(10.0139 + period + 0.001);
    try testing.expect(!pacer.tooSoon(10.0139 + 2 * period));

    // Drawing that takes most of a period is not held either, whatever
    // the present does.
    pacer.end(11);
    pacer.begin(11.0001);
    try testing.expect(!pacer.tooSoon(11.0001 + 0.8 * period));

    // And nothing is, where the display's refresh rate is not known.
    pacer.period = null;
    pacer.end(12);
    pacer.begin(12.0001);
    try testing.expect(!pacer.tooSoon(12.0002));
}
