//! The names of the states and provinces of a country, laid out on a
//! thread of their own.
//!
//! Fitting a name to a region (labels.zig) takes about a millisecond, half
//! of it for the medial axis of its shape, and a country can have some
//! hundreds of regions: too long to do in the frame the country is entered
//! in. So a worker lays the names out, the regions nearest the middle of
//! the view first, and puts each on a queue; the app takes what is on the
//! queue once a frame (`take`) and gives it to the renderer.

const std = @import("std");
const wf = @import("worldfile.zig");
const labels = @import("labels.zig");
const Settings = @import("settings.zig").Settings;
const Allocator = std.mem.Allocator;

pub const Names = struct {
    gpa: Allocator,
    io: std.Io,
    world: wf.World,
    /// One for each feature of the file. Only the worker reads and writes
    /// them, and it allocates what they hold from `shape_arena`.
    shapes: []Shape,
    shape_arena: std.heap.ArenaAllocator,
    /// The country whose regions get names; null for none.
    code: ?[4]u8 = null,
    /// The country's regions, as features of the file, nearest the middle
    /// of the view first. The worker reads it.
    order: std.ArrayList(Nearby) = .empty,
    /// What the worker lays the names out with.
    font: labels.Font = undefined,
    settings: Settings.Names = .{},
    colors: labels.Colors = undefined,

    /// Lays the names out, one region after another (`layOut`).
    worker: ?std.Thread = null,
    /// The worker puts each region's name here as triangles, and closes it
    /// after the last. Closing it from the app's thread stops the worker.
    queue: std.Io.Queue([]const labels.Vertex) = undefined,
    queue_buffer: [64][]const labels.Vertex = undefined,
    /// The names taken from the queue: one run of triangles for each call
    /// of `take` that found any.
    taken: std.ArrayList([]const labels.Vertex) = .empty,

    const Nearby = struct {
        feature: u32,
        /// The cosine of the angle from the middle of the view.
        nearness: f32,

        fn nearerFirst(_: void, a: Nearby, b: Nearby) bool {
            return a.nearness > b.nearness;
        }
    };

    /// A region's shape is made ready when its name is first wanted.
    const Shape = union(enum) { not_made, none, ready: labels.Country };

    /// `world` is the regions file. The names must stay where they are in
    /// memory while a worker runs.
    pub fn init(gpa: Allocator, io: std.Io, world: wf.World) !Names {
        const shapes = try gpa.alloc(Shape, world.features.len);
        @memset(shapes, .not_made);
        return .{ .gpa = gpa, .io = io, .world = world, .shapes = shapes, .shape_arena = .init(gpa) };
    }

    pub fn deinit(names: *Names) void {
        names.stop();
        names.forget();
        names.order.deinit(names.gpa);
        names.taken.deinit(names.gpa);
        names.shape_arena.deinit();
        names.gpa.free(names.shapes);
    }

    /// Forgets every name laid out so far, and starts a worker laying out
    /// the names of the regions of the country `code` (null for none):
    /// when another country wants them, or a setting that the names depend
    /// on changes. `view` is the longitude and latitude of the middle of
    /// the view, in degrees. Nothing else may use `font` until the worker
    /// is done or stopped.
    pub fn start(names: *Names, code: ?[4]u8, view: [2]f32, font: labels.Font, settings: Settings.Names, colors: labels.Colors) void {
        names.clear();
        names.code = code;
        names.order.clearRetainingCapacity();
        const wanted = code orelse return;
        const middle = onSphere(view[0], view[1]);
        for (names.world.features, 0..) |feature, index| {
            if (!std.mem.eql(u8, &feature.code, &wanted)) continue;
            const box = feature.bbox;
            const at = onSphere((box[0] + box[2]) / 2, (box[1] + box[3]) / 2);
            const nearness = at[0] * middle[0] + at[1] * middle[1] + at[2] * middle[2];
            names.order.append(names.gpa, .{ .feature = @intCast(index), .nearness = nearness }) catch break;
        }
        std.mem.sort(Nearby, names.order.items, {}, Nearby.nearerFirst);

        names.font = font;
        names.settings = settings;
        names.settings.show_fit = false; // thousands of medial axes would hide the map
        names.colors = colors;
        names.queue = .init(&names.queue_buffer);
        names.worker = std.Thread.spawn(.{}, layOut, .{names}) catch null;
    }

    /// Stops the worker and forgets every name laid out, for any country.
    pub fn clear(names: *Names) void {
        names.stop();
        names.forget();
        names.code = null;
    }

    /// Stops the worker, if it is running, and drops what it has laid out
    /// that `take` has not taken.
    pub fn stop(names: *Names) void {
        const worker = names.worker orelse return;
        names.queue.close(names.io);
        worker.join();
        names.worker = null;
        var left: [16][]const labels.Vertex = undefined;
        while (names.queue.getUncancelable(names.io, &left, 0)) |count| {
            for (left[0..count]) |vertices| names.gpa.free(vertices);
        } else |_| {}
    }

    fn forget(names: *Names) void {
        for (names.taken.items) |vertices| names.gpa.free(vertices);
        names.taken.clearRetainingCapacity();
    }

    /// The point of the unit sphere at a longitude and latitude in degrees.
    fn onSphere(lon: f32, lat: f32) [3]f32 {
        const l = std.math.degreesToRadians(lon);
        const p = std.math.degreesToRadians(lat);
        return .{ @cos(p) * @cos(l), @cos(p) * @sin(l), @sin(p) };
    }

    /// The names laid out since this was last called, as one run of
    /// triangles: empty if there are none. It stays valid until `start`.
    pub fn take(names: *Names) ![]const labels.Vertex {
        if (names.worker == null) return &.{};
        var new: std.ArrayList(labels.Vertex) = .empty;
        defer new.deinit(names.gpa);
        var regions: [16][]const labels.Vertex = undefined;
        while (true) {
            const count = names.queue.getUncancelable(names.io, &regions, 0) catch {
                // Closed and empty: the worker has laid out the last name.
                names.worker.?.join();
                names.worker = null;
                break;
            };
            defer for (regions[0..count]) |vertices| names.gpa.free(vertices);
            for (regions[0..count]) |vertices| try new.appendSlice(names.gpa, vertices);
            if (count < regions.len) break;
        }
        if (new.items.len == 0) return &.{};
        try names.taken.ensureUnusedCapacity(names.gpa, 1);
        names.taken.appendAssumeCapacity(try new.toOwnedSlice(names.gpa));
        return names.taken.getLast();
    }

    /// Runs on the worker.
    fn layOut(names: *Names) void {
        defer names.queue.close(names.io);
        for (names.order.items) |nearby| {
            const vertices = (names.layOutOne(nearby.feature) catch continue) orelse continue;
            names.queue.putOneUncancelable(names.io, vertices) catch {
                names.gpa.free(vertices);
                return;
            };
        }
    }

    /// A region's name as triangles, which are the caller's. Null if it
    /// gets none: it has no name, or the name fits nowhere in it.
    fn layOutOne(names: *Names, index: u32) !?[]const labels.Vertex {
        const feature = names.world.features[index];
        if (names.shapes[index] == .not_made) {
            names.shapes[index] = .none;
            if (feature.kind == .region and feature.name.len > 0) {
                if (try labels.prepareFeature(names.shape_arena.allocator(), names.gpa, names.world, feature)) |shape| names.shapes[index] = .{ .ready = shape };
            }
        }
        const shape = switch (names.shapes[index]) {
            .ready => |shape| shape,
            .not_made, .none => return null,
        };
        var vertices: std.ArrayList(labels.Vertex) = .empty;
        errdefer vertices.deinit(names.gpa);
        try labels.add(names.gpa, &vertices, &.{shape}, names.font, names.settings, names.colors);
        if (vertices.items.len == 0) return null;
        return try vertices.toOwnedSlice(names.gpa);
    }
};
