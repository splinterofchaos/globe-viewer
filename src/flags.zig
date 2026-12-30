//! The flags' pictures on the GPU before they are flown.
//!
//! A flag that is first read, decoded and handed to the GPU in the frame
//! the cursor crosses a border makes that frame late. So the flags of the
//! countries and regions that the cursor is near, and of those it is
//! heading for, are decoded by a second thread and put into one texture,
//! the sheet, a frame or more ahead; flying one of them then takes no
//! work. The sheet has a fixed number of slots, and when all are taken
//! the flag that goes is the one whose place is furthest from the cursor:
//! where the cursor is, not what was used last, says what comes next.
//! The flags on the halyard, and the home's, are never put out.
//!
//! main.zig says which flags are wanted (`Store.update`, every frame) and
//! asks for the ones to fly (`Store.fetch`), which decodes a flag that was
//! not foreseen there and then, as before.

const std = @import("std");
const texture = @import("texture.zig");
const mipmap = @import("mipmap.zig");
const cursor_model = @import("cursor_model.zig");
const Allocator = std.mem.Allocator;

pub const Name = cursor_model.Name;

/// How many flags the sheet holds.
pub const slots = 24;
/// A slot: as wide as the sheet. Its rows are a multiple of the coarsest
/// level's pixels, so that no level mixes two slots.
const slot_size = [2]u32{ 256, 336 };
/// The flag lies this many rows below its slot's top; the rows around it
/// are its own edge drawn on.
const margin = 8;
const num_levels = 5;

/// A flag to have ready, and where on the globe it is wanted, in degrees.
pub const Wanted = struct { name: Name, near: [2]f64 };

pub const Store = struct {
    gpa: Allocator,
    io: std.Io,
    assets_dir: []const u8,
    sheet: texture.Sheet,
    kept: [slots]?Kept = @splat(null),
    loading: ?*Loading = null,
    /// The last flags that could not be made ready, which are not tried
    /// again every frame.
    refused: [8]Name = @splat(@splat(0)),
    refusals: usize = 0,

    const Kept = struct { name: Name, size: [2]u32, near: [2]f64 };

    /// Null where there is no sheet to be had (texture.Sheet).
    pub fn init(gpa: Allocator, io: std.Io, assets_dir: []const u8, direct3d: anytype) ?Store {
        const sheet = texture.Sheet.init(direct3d, .{ slot_size[0], slot_size[1] * slots }, slot_size[1], num_levels) orelse return null;
        return .{ .gpa = gpa, .io = io, .assets_dir = assets_dir, .sheet = sheet };
    }

    pub fn deinit(store: *Store) void {
        if (store.loading) |loading| {
            loading.thread.join();
            if (loading.band) |band| band.deinit(store.gpa);
            store.gpa.destroy(loading);
        }
        store.sheet.deinit();
    }

    /// To be called every frame, outside passes: puts the flag that the
    /// second thread has decoded into the sheet, and sets it to decoding
    /// the first of `wanted` that is not there. `cursor` is where the
    /// cursor is, in degrees, and `pinned` the flags not to put out.
    pub fn update(store: *Store, wanted: []const Wanted, cursor: [2]f64, pinned: []const Name) void {
        if (store.loading) |loading| if (loading.done.load(.acquire)) {
            loading.thread.join();
            store.loading = null;
            defer store.gpa.destroy(loading);
            if (loading.band) |band| {
                defer band.deinit(store.gpa);
                _ = store.put(loading.name, loading.size, band, loading.near, cursor, pinned);
            } else store.refuse(loading.name);
        };
        for (wanted) |flag| {
            if (store.find(flag.name)) |slot| {
                store.kept[slot].?.near = flag.near;
                continue;
            }
            if (store.loading != null) continue;
            for (store.refused) |refused| {
                if (std.mem.eql(u8, &refused, &flag.name)) break;
            } else {
                const loading = store.gpa.create(Loading) catch return;
                loading.* = .{ .gpa = store.gpa, .io = store.io, .assets_dir = store.assets_dir, .name = flag.name, .near = flag.near };
                loading.thread = std.Thread.spawn(.{}, Loading.run, .{loading}) catch return store.gpa.destroy(loading);
                store.loading = loading;
            }
        }
    }

    /// A flag's picture in the sheet, to fly now: decoded here if it is
    /// not there. `TooLarge`, `Full` and `Busy` are flags that the sheet
    /// cannot take; other errors are files that are no flags.
    pub fn fetch(store: *Store, name: Name, cursor: [2]f64, pinned: []const Name) !cursor_model.Picture {
        const slot = store.find(name) orelse fetched: {
            const staged = try stage(store.gpa, store.io, store.assets_dir, name);
            defer staged.band.deinit(store.gpa);
            break :fetched store.put(name, staged.size, staged.band, cursor, cursor, pinned) orelse return error.Busy;
        };
        const flag = store.kept[slot].?;
        const top: f32 = @floatFromInt(slot * slot_size[1] + margin);
        const height: f32 = @floatFromInt(slot_size[1] * slots);
        return .{
            .aspect = @as(f64, @floatFromInt(flag.size[0])) / @as(f64, @floatFromInt(flag.size[1])),
            .uv = .{ 0, top / height, @as(f32, @floatFromInt(flag.size[0])) / slot_size[0], (top + @as(f32, @floatFromInt(flag.size[1]))) / height },
            .name = name,
        };
    }

    fn find(store: *const Store, name: Name) ?usize {
        for (store.kept, 0..) |kept, slot| if (kept) |flag| if (std.mem.eql(u8, &flag.name, &name)) return slot;
        return null;
    }

    fn refuse(store: *Store, name: Name) void {
        store.refused[store.refusals % store.refused.len] = name;
        store.refusals += 1;
    }

    /// Writes a flag into an empty slot, or over the flag that is
    /// furthest from the cursor and not pinned. Null if there is no such
    /// slot, or the sheet takes no more this frame.
    fn put(store: *Store, name: Name, size: [2]u32, band: mipmap.Chain(u8), near: [2]f64, cursor: [2]f64, pinned: []const Name) ?usize {
        if (store.find(name)) |slot| return slot;
        var best: ?usize = null;
        var furthest: f64 = -1;
        next: for (store.kept, 0..) |kept, slot| {
            const flag = kept orelse {
                best = slot;
                break;
            };
            for (pinned) |held| if (std.mem.eql(u8, &held, &flag.name)) continue :next;
            const far = distance(flag.near, cursor);
            if (far > furthest) {
                furthest = far;
                best = slot;
            }
        }
        const slot = best orelse return null;
        if (!store.sheet.write(@intCast(slot * slot_size[1]), band, num_levels)) return null;
        store.kept[slot] = .{ .name = name, .size = size, .near = near };
        return slot;
    }
};

/// How far apart two places are, each a longitude and a latitude in
/// degrees: an angle, by the haversine formula.
fn distance(a: [2]f64, b: [2]f64) f64 {
    const rad = std.math.rad_per_deg;
    const lat = std.math.sin((b[1] - a[1]) * rad / 2);
    const lon = std.math.sin((b[0] - a[0]) * rad / 2);
    return std.math.asin(@min(1, @sqrt(lat * lat + @cos(a[1] * rad) * @cos(b[1] * rad) * lon * lon)));
}

const Staged = struct { band: mipmap.Chain(u8), size: [2]u32 };

/// A flag's file as a slot of the sheet with its smaller copies: the
/// flag with its edge darkened, and its edge's pixels drawn on around it.
/// Any thread.
fn stage(gpa: Allocator, io: std.Io, assets_dir: []const u8, name: Name) !Staged {
    const path = try std.fs.path.join(gpa, &.{ assets_dir, std.mem.sliceTo(&name, 0) });
    defer gpa.free(path);
    const bytes = try std.Io.Dir.cwd().readFileAllocOptions(io, path, gpa, .unlimited, .of(u32), null);
    defer gpa.free(bytes);
    const flag = try texture.decode(gpa, bytes);
    defer flag.deinit(gpa);
    if (flag.size[0] > slot_size[0] or flag.size[1] > slot_size[1] - 2 * margin) return error.TooLarge;
    cursor_model.edgeFlag(flag.rgba, flag.size);
    const slot = try gpa.alloc(u8, slot_size[0] * slot_size[1] * 4);
    defer gpa.free(slot);
    for (0..slot_size[1]) |y| {
        const row = @min(y -| margin, flag.size[1] - 1);
        for (0..slot_size[0]) |x| {
            const source = (row * flag.size[0] + @min(x, flag.size[0] - 1)) * 4;
            slot[(y * slot_size[0] + x) * 4 ..][0..4].* = flag.rgba[source..][0..4].*;
        }
    }
    return .{ .band = try mipmap.build(u8, 4, gpa, slot, slot_size, .average), .size = flag.size };
}

/// A flag being decoded by a second thread.
const Loading = struct {
    gpa: Allocator,
    io: std.Io,
    assets_dir: []const u8,
    name: Name,
    near: [2]f64,
    thread: std.Thread = undefined,
    done: std.atomic.Value(bool) = .init(false),
    /// Null if the file is no flag that the sheet can take.
    band: ?mipmap.Chain(u8) = null,
    size: [2]u32 = .{ 0, 0 },

    fn run(loading: *Loading) void {
        defer loading.done.store(true, .release);
        const staged = stage(loading.gpa, loading.io, loading.assets_dir, loading.name) catch return;
        loading.band = staged.band;
        loading.size = staged.size;
    }
};
