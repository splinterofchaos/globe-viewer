//! The names of the states and provinces of the country that has been
//! entered, laid out a few at a time.
//!
//! Fitting a name to a region (labels.zig) takes about a millisecond, half
//! of it for the medial axis of its shape, and a country can have some
//! hundreds of regions: too long to do in the frame the country is entered
//! in. So the app calls `step` for as long as it can spare in each frame.
//! The regions come in the order the regions file has them, which is the
//! order of Natural Earth's ranking, so the larger ones get their names
//! first.
//!
//! The names' triangles are handed over in chunks, which the renderer
//! keeps and draws.

const std = @import("std");
const wf = @import("worldfile.zig");
const labels = @import("labels.zig");
const Settings = @import("settings.zig").Settings;
const Allocator = std.mem.Allocator;

pub const Names = struct {
    gpa: Allocator,
    /// Holds the regions' shapes, which are kept for good.
    arena: Allocator,
    world: wf.World,
    /// One for each feature of the file.
    shapes: []Shape,
    /// The country whose regions get names; null for none.
    code: ?[4]u8 = null,
    /// The next feature of the file to give a name, if it is that country's.
    next: usize = 0,
    chunks: std.ArrayList(Chunk) = .empty,
    /// How many of `chunks` `finished` has handed over.
    handed_over: usize = 0,
    /// The chunk being filled.
    pending: std.ArrayList(labels.Vertex) = .empty,
    pending_regions: usize = 0,

    /// A region's shape is made ready when its name is first wanted.
    const Shape = union(enum) { not_made, none, ready: labels.Country };

    pub const Chunk = struct {
        vertices: []const labels.Vertex,
    };

    /// What `step` has to say about a name it placed.
    pub const Placed = struct {
        /// Of the name, in radians of arc on the globe.
        cap_height: f32,
    };

    /// A chunk is closed at this many regions, so that names reach the
    /// screen without waiting for the rest.
    const regions_per_chunk = 24;

    /// `world` is the regions file.
    pub fn init(gpa: Allocator, arena: Allocator, world: wf.World) !Names {
        const shapes = try arena.alloc(Shape, world.features.len);
        @memset(shapes, .not_made);
        return .{ .gpa = gpa, .arena = arena, .world = world, .shapes = shapes };
    }

    pub fn deinit(names: *Names) void {
        names.startAgain(null);
        names.chunks.deinit(names.gpa);
        names.pending.deinit(names.gpa);
    }

    /// Forgets every name laid out so far, and makes the regions of the
    /// country `code` (null for none) the ones to lay out: when another
    /// country is entered, or a setting that the names depend on changes.
    pub fn startAgain(names: *Names, code: ?[4]u8) void {
        for (names.chunks.items) |chunk| names.gpa.free(chunk.vertices);
        names.chunks.clearRetainingCapacity();
        names.pending.clearRetainingCapacity();
        names.handed_over = 0;
        names.pending_regions = 0;
        names.code = code;
        names.next = 0;
        names.skipOthers();
    }

    pub fn done(names: *const Names) bool {
        return names.next == names.world.features.len;
    }

    /// Moves `next` on to a region of the country.
    fn skipOthers(names: *Names) void {
        const features = names.world.features;
        const code = names.code orelse {
            names.next = features.len;
            return;
        };
        while (names.next < features.len and !std.mem.eql(u8, &features[names.next].code, &code)) names.next += 1;
    }

    /// Lays out the next region's name. Null if that region got none: it
    /// has no name, or the name fits nowhere in it.
    pub fn step(names: *Names, font: labels.Font, settings: Settings.Names, colors: labels.Colors) !?Placed {
        if (names.done()) return null;
        const index = names.next;
        const feature = names.world.features[index];
        // Whatever happens to this region, it is not tried again.
        names.next += 1;
        names.skipOthers();
        defer if (names.done()) names.close() catch {};

        if (names.shapes[index] == .not_made) {
            names.shapes[index] = .none;
            if (feature.kind == .region and feature.name.len > 0) {
                if (try labels.prepareFeature(names.arena, names.gpa, names.world, feature)) |shape| names.shapes[index] = .{ .ready = shape };
            }
        }
        const shape = switch (names.shapes[index]) {
            .ready => |shape| shape,
            .not_made, .none => return null,
        };

        if (names.pending_regions >= regions_per_chunk) try names.close();
        names.pending_regions += 1;

        var wanted = settings;
        wanted.show_fit = false; // thousands of medial axes would hide the map
        const first = names.pending.items.len;
        try labels.add(names.gpa, &names.pending, &.{shape}, font, wanted, colors);
        if (names.pending.items.len == first) return null;
        return .{ .cap_height = names.pending.items[first].size };
    }

    /// The chunks completed since this was last called. They stay valid
    /// until `startAgain`.
    pub fn finished(names: *Names) []const Chunk {
        defer names.handed_over = names.chunks.items.len;
        return names.chunks.items[names.handed_over..];
    }

    /// Makes a chunk of the names laid out since the last one.
    fn close(names: *Names) !void {
        defer names.pending.clearRetainingCapacity();
        defer names.pending_regions = 0;
        if (names.pending.items.len == 0) return;
        try names.chunks.ensureUnusedCapacity(names.gpa, 1);
        names.chunks.appendAssumeCapacity(.{ .vertices = try names.gpa.dupe(labels.Vertex, names.pending.items) });
    }
};
