//! Inertia: the angular velocity the globe keeps when a drag is released.
//!
//! The velocity is estimated from the last rendered frames of the drag.
//! The newest frame is discarded: the hand usually stops as it lets go of
//! the button, so that frame reads slower than the gesture was. The mean
//! of the frames before it is taken, since mouse reports do not line up
//! with frames and a single frame may hold none or two.

const std = @import("std");

/// Frames whose mean is the release velocity.
pub const frames_averaged = 3;
/// Frames before the release that are left out of it.
pub const frames_discarded = 1;

/// Longitude and latitude, in radians per second.
pub const Velocity = [2]f64;

/// The velocities of the last frames of a drag, one a rendered frame.
pub const DragVelocity = struct {
    /// A ring: `frames[(count - 1) % frames.len]` is the newest.
    frames: [frames_averaged + frames_discarded]Velocity = undefined,
    /// Frames recorded since the drag began.
    count: usize = 0,

    pub fn record(drag: *DragVelocity, velocity: Velocity) void {
        drag.frames[drag.count % drag.frames.len] = velocity;
        drag.count += 1;
    }

    /// The mean of up to `frames_averaged` frames before the newest
    /// `frames_discarded`; zero for a drag shorter than that leaves any.
    pub fn atRelease(drag: DragVelocity) Velocity {
        const kept = @min(drag.count, drag.frames.len) -| frames_discarded;
        if (kept == 0) return .{ 0, 0 };
        var sum: Velocity = .{ 0, 0 };
        for (0..kept) |back| {
            const frame = drag.frames[(drag.count - 1 - frames_discarded - back) % drag.frames.len];
            sum = .{ sum[0] + frame[0], sum[1] + frame[1] };
        }
        const n: f64 = @floatFromInt(kept);
        return .{ sum[0] / n, sum[1] / n };
    }
};

test "the frame of the release is discarded and the three before it averaged" {
    var drag: DragVelocity = .{};
    // A steady drag whose last frame, as the hand stops, reads nothing.
    for ([_]f64{ 9, 9, 1, 2, 3, 0 }) |speed| drag.record(.{ speed, -speed });
    const velocity = drag.atRelease();
    try std.testing.expectApproxEqAbs(@as(f64, 2), velocity[0], 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, -2), velocity[1], 1e-12);
}

test "a drag of few frames is averaged over what it has" {
    var drag: DragVelocity = .{};
    try std.testing.expectEqual(Velocity{ 0, 0 }, drag.atRelease());
    drag.record(.{ 4, 0 });
    try std.testing.expectEqual(Velocity{ 0, 0 }, drag.atRelease());
    drag.record(.{ 6, 0 });
    try std.testing.expectEqual(Velocity{ 4, 0 }, drag.atRelease());
    drag.record(.{ 0, 0 });
    try std.testing.expectEqual(Velocity{ 5, 0 }, drag.atRelease());
}

test "a globe held still before it is let go does not spin" {
    var drag: DragVelocity = .{};
    for ([_]f64{ 5, 5, 5, 0, 0, 0, 0 }) |speed| drag.record(.{ speed, 0 });
    try std.testing.expectEqual(Velocity{ 0, 0 }, drag.atRelease());
}
