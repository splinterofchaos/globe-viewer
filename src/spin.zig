//! Inertia: the angular velocity the globe keeps when a drag is released,
//! and how it dies away.
//!
//! The release velocity is the globe's mean angular velocity over the last
//! `window` seconds of the drag: how far it turned in that time, divided
//! by the time. It is measured by the clock and not in frames, because a
//! frame of a fast display may hold no mouse report at all, and the next
//! one two. A hand that slows as it lets go gives a slower spin, and one
//! that has held the globe still for the whole window gives none.

const std = @import("std");

/// The seconds before the release whose mean velocity the globe keeps.
pub const window = 0.1;
/// A drag shorter than the window is averaged over its own length, but
/// over no less than this: a press and release a few milliseconds apart
/// tell nothing of a speed.
pub const shortest_drag = 0.03;

/// Longitude and latitude, in radians per second.
pub const Velocity = [2]f64;

/// Where the globe was turned to at the last frames of a drag.
pub const DragVelocity = struct {
    /// A ring: `samples[(count - 1) % samples.len]` is the newest.
    samples: [64]Sample = undefined,
    /// Samples recorded since the drag began.
    count: usize = 0,

    const Sample = struct {
        seconds: f64,
        /// The camera's longitude, not wrapped: it carries on past pi.
        lon: f64,
        lat: f64,
    };

    /// The camera's longitude and latitude (radians) at `seconds`, by any
    /// monotonic clock: only differences are used.
    pub fn record(drag: *DragVelocity, seconds: f64, lon: f64, lat: f64) void {
        const sample = drag.unwrapped(seconds, lon, lat);
        drag.samples[drag.count % drag.samples.len] = sample;
        drag.count += 1;
    }

    fn unwrapped(drag: DragVelocity, seconds: f64, lon: f64, lat: f64) Sample {
        if (drag.count == 0) return .{ .seconds = seconds, .lon = lon, .lat = lat };
        const before = drag.samples[(drag.count - 1) % drag.samples.len].lon;
        const turn = lon - before;
        return .{ .seconds = seconds, .lon = before + turn - std.math.tau * @round(turn / std.math.tau), .lat = lat };
    }

    /// The spin of a drag let go at `seconds`, with the camera where it
    /// then is.
    pub fn atRelease(drag: DragVelocity, seconds: f64, lon: f64, lat: f64) Velocity {
        if (drag.count == 0) return .{ 0, 0 };
        const now = drag.unwrapped(seconds, lon, lat);
        const held = @min(drag.count, drag.samples.len);
        const start = now.seconds - window;

        // The newest sample at or before the start of the window, and the
        // one after it: the camera was between them when the window began.
        var after = now;
        var back: usize = 0;
        while (back < held) : (back += 1) {
            const sample = drag.samples[(drag.count - 1 - back) % drag.samples.len];
            if (sample.seconds <= start) {
                const span = after.seconds - sample.seconds;
                const share = if (span > 0) (start - sample.seconds) / span else 0;
                return .{
                    (now.lon - (sample.lon + (after.lon - sample.lon) * share)) / window,
                    (now.lat - (sample.lat + (after.lat - sample.lat) * share)) / window,
                };
            }
            after = sample;
        }
        // The drag (or what the ring holds of it) is shorter than the window.
        const elapsed = @max(now.seconds - after.seconds, shortest_drag);
        return .{ (now.lon - after.lon) / elapsed, (now.lat - after.lat) / elapsed };
    }
};

/// What is left of a spin after `seconds`, as a share: it halves every
/// `half_life` seconds, and with none it stops at once.
pub fn kept(seconds: f64, half_life: f64) f64 {
    if (half_life <= 0) return 0;
    return @exp2(-seconds / half_life);
}

const testing = std.testing;

/// A drag at `speed` radians a second of longitude, sampled every
/// `frame` seconds for `length` seconds; the globe only moves on every
/// `every`th frame, as when the mouse reports less often than the display
/// refreshes.
fn steadyDrag(speed: f64, frame: f64, length: f64, every: usize) struct { DragVelocity, f64, f64 } {
    var drag: DragVelocity = .{};
    var seconds: f64 = 0;
    var lon: f64 = 3.0;
    var nth: usize = 0;
    while (seconds < length) : (nth += 1) {
        if (nth % every == 0) lon = 3.0 + speed * seconds;
        drag.record(seconds, lon - std.math.tau * @round(lon / std.math.tau), 0);
        seconds += frame;
    }
    return .{ drag, seconds - frame, 3.0 + speed * (seconds - frame) };
}

test "the spin is the drag's speed, whatever the frame rate and however the mouse reports fall" {
    for ([_]f64{ 1.0 / 60.0, 1.0 / 144.0, 1.0 / 240.0 }) |frame| {
        const drag, const seconds, const lon = steadyDrag(2, frame, 0.5, 1);
        const spin = drag.atRelease(seconds, lon - std.math.tau, 0);
        try testing.expectApproxEqAbs(@as(f64, 2), spin[0], 1e-9);
        try testing.expectEqual(@as(f64, 0), spin[1]);
    }
    // A mouse that reports on every third frame: the frames between show
    // no movement, and the spin is still within a report of the speed.
    const drag, const seconds, const lon = steadyDrag(2, 1.0 / 144.0, 0.5, 3);
    const spin = drag.atRelease(seconds, lon, 0);
    try testing.expectApproxEqAbs(@as(f64, 2), spin[0], 2 * 3.0 / 144.0 / window + 1e-9);
}

test "a hand that stops before it lets go gives less spin, and none after the whole window" {
    const drag, const seconds, const lon = steadyDrag(2, 1.0 / 144.0, 0.5, 1);
    // Let go 30 ms after stopping: 70 of the last 100 ms were at speed.
    try testing.expectApproxEqAbs(@as(f64, 1.4), drag.atRelease(seconds + 0.03, lon, 0)[0], 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0), drag.atRelease(seconds + window, lon, 0)[0], 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0), drag.atRelease(seconds + 2, lon, 0)[0], 1e-9);
}

test "a drag shorter than the window is averaged over its own length" {
    var drag: DragVelocity = .{};
    try testing.expectEqual(Velocity{ 0, 0 }, drag.atRelease(0, 0, 0));
    drag.record(10, 0.5, 0.1);
    // 50 ms: over those.
    const spin = drag.atRelease(10.05, 0.6, 0.05);
    try testing.expectApproxEqAbs(@as(f64, 2), spin[0], 1e-9);
    try testing.expectApproxEqAbs(@as(f64, -1), spin[1], 1e-9);
    // 5 ms: over the shortest drag there is taken to be.
    try testing.expectApproxEqAbs(@as(f64, 0.003 / shortest_drag), drag.atRelease(10.005, 0.503, 0.1)[0], 1e-9);
}

test "a spin halves every half-life" {
    try testing.expectApproxEqAbs(@as(f64, 0.5), kept(0.6, 0.6), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 0.25), kept(1.2, 0.6), 1e-12);
    try testing.expectEqual(@as(f64, 1), kept(0, 0.6));
    try testing.expectEqual(@as(f64, 0), kept(0.01, 0));
}
