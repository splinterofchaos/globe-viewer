//! The medial axis ("skeleton") of a shape, and the longest path through it.
//!
//! The medial axis of a shape is the set of points inside it that are
//! equally near to two or more places on its border: the line down the
//! middle of every limb. It is what map makers' software writes curved
//! names along.
//!
//! The standard way to find it, used here:
//!   1. Put points all along the border, evenly spaced (`simplify`, `resample`).
//!   2. Join them into triangles so that no point lies inside the circle
//!      through another triangle's corners: the Delaunay triangulation
//!      (`triangulate`). The centres of those circles are the corners of
//!      the points' Voronoi diagram.
//!   3. Each such centre that is inside the shape is a point of the medial
//!      axis, and its circle's radius is the distance from there to the
//!      border. Centres of triangles that share a side are joined (`build`).
//!   4. The longest path through the resulting tree, counting wide parts
//!      for more than narrow ones, is the shape's spine.
//!
//! References:
//!   The medial axis: Blum, H. (1967). A transformation for extracting new
//!   descriptors of shape. In Models for the Perception of Speech and
//!   Visual Form, MIT Press.
//!   The triangulation: Delaunay, B. (1934). Sur la sphère vide. Bulletin de
//!   l'Académie des Sciences de l'URSS, 6.
//!   `triangulate`: Bowyer, A. (1981). Computing Dirichlet tessellations.
//!   The Computer Journal, 24(2). https://doi.org/10.1093/comjnl/24.2.162
//!   Watson, D.F. (1981). Computing the n-dimensional Delaunay tessellation
//!   with application to Voronoi polytopes. The Computer Journal, 24(2).
//!   https://doi.org/10.1093/comjnl/24.2.167
//!   `simplify`: Ramer, U. (1972). An iterative procedure for the polygonal
//!   approximation of plane curves. Computer Graphics and Image
//!   Processing, 1(3). Douglas, D., and Peucker, T. (1973). Algorithms for
//!   the reduction of the number of points required to represent a
//!   digitized line or its caricature. Cartographica, 10(2).
//!   https://doi.org/10.3138/FM57-6770-U75U-7727

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Vec2 = [2]f64;

pub const Skeleton = struct {
    nodes: []const Node = &.{},
    /// Pairs of nodes that are joined.
    edges: []const [2]u32 = &.{},
    /// The longest path, as nodes in order from one end to the other.
    path: []const u32 = &.{},
    /// The radius of the largest circle that fits inside the shape.
    widest_radius: f64 = 0,

    pub const Node = struct {
        at: Vec2,
        /// The distance from here to the border.
        radius: f64,
    };
};

/// Finds the skeleton of a shape given as rings of evenly spaced border
/// points: the outline first, then any holes. The result is allocated from
/// `arena`; `gpa` is for working memory.
pub fn build(arena: Allocator, gpa: Allocator, border: []const []const Vec2) !Skeleton {
    // All the border points in one list. Points exactly in line or on a
    // common circle make the triangulation ambiguous, so each is moved by
    // a hair (a millionth of the shape's size) in a fixed "random" direction.
    var points: std.ArrayList(Vec2) = .empty;
    defer points.deinit(gpa);
    var low: Vec2 = .{ std.math.inf(f64), std.math.inf(f64) };
    var high: Vec2 = .{ -std.math.inf(f64), -std.math.inf(f64) };
    for (border) |ring| {
        for (ring) |p| {
            low = .{ @min(low[0], p[0]), @min(low[1], p[1]) };
            high = .{ @max(high[0], p[0]), @max(high[1], p[1]) };
        }
        try points.appendSlice(gpa, ring);
    }
    if (points.items.len < 3) return .{};
    const hair = 1e-6 * @max(high[0] - low[0], high[1] - low[1]);
    var random: std.Random.DefaultPrng = .init(1);
    for (points.items) |*p| p.* = .{ p[0] + hair * (random.random().float(f64) - 0.5), p[1] + hair * (random.random().float(f64) - 0.5) };

    const triangles = try triangulate(gpa, points.items);
    defer gpa.free(triangles);

    // A triangle inside the shape gives a node at its circle's centre.
    var nodes: std.ArrayList(Skeleton.Node) = .empty;
    const node_of = try gpa.alloc(?u32, triangles.len);
    defer gpa.free(node_of);
    for (triangles, node_of) |triangle, *node| {
        const a = points.items[triangle[0]];
        const b = points.items[triangle[1]];
        const c = points.items[triangle[2]];
        const circle = circleThrough(a, b, c);
        const middle: Vec2 = .{ (a[0] + b[0] + c[0]) / 3, (a[1] + b[1] + c[1]) / 3 };
        node.* = null;
        if (!std.math.isFinite(circle.radius_squared) or !inside(border, circle.centre) or !inside(border, middle)) continue;
        node.* = @intCast(nodes.items.len);
        try nodes.append(arena, .{ .at = circle.centre, .radius = @sqrt(circle.radius_squared) });
    }
    if (nodes.items.len == 0) return .{};

    // Two triangles that share a side have their nodes joined. Sorting
    // every side of every triangle brings the shared ones together.
    const Side = struct { a: u32, b: u32, triangle: u32 };
    const sides = try gpa.alloc(Side, triangles.len * 3);
    defer gpa.free(sides);
    for (triangles, 0..) |triangle, t| {
        for (0..3) |k| {
            const a = triangle[k];
            const b = triangle[(k + 1) % 3];
            sides[t * 3 + k] = .{ .a = @min(a, b), .b = @max(a, b), .triangle = @intCast(t) };
        }
    }
    std.mem.sort(Side, sides, {}, struct {
        fn lessThan(_: void, x: Side, y: Side) bool {
            return if (x.a != y.a) x.a < y.a else x.b < y.b;
        }
    }.lessThan);
    var edges: std.ArrayList([2]u32) = .empty;
    for (sides[0 .. sides.len - 1], sides[1..]) |x, y| {
        if (x.a != y.a or x.b != y.b) continue;
        const first = node_of[x.triangle] orelse continue;
        const second = node_of[y.triangle] orelse continue;
        try edges.append(arena, .{ first, second });
    }

    var skeleton: Skeleton = .{ .nodes = nodes.items, .edges = edges.items };
    for (skeleton.nodes) |node| skeleton.widest_radius = @max(skeleton.widest_radius, node.radius);
    skeleton.path = try longestPath(arena, gpa, skeleton);
    return skeleton;
}

/// The path through the skeleton that covers the most ground, where a
/// stretch counts for its length times its distance from the border (so
/// the path prefers the body of a shape to its thin extremities).
fn longestPath(arena: Allocator, gpa: Allocator, skeleton: Skeleton) ![]u32 {
    const nodes = skeleton.nodes;
    const count = nodes.len;
    const none = std.math.maxInt(u32);

    // First a tree: starting from the node farthest from the border, keep
    // adding the widest link from a node in the tree to one outside it.
    // (A shape without holes gives a tree to begin with; this also deals
    // with those that have them.)
    var root: u32 = 0;
    for (nodes, 0..) |node, i| {
        if (node.radius > nodes[root].radius) root = @intCast(i);
    }
    const parent = try gpa.alloc(u32, count);
    defer gpa.free(parent);
    @memset(parent, none);
    // The nodes in the order they joined the tree: parents before children.
    var order: std.ArrayList(u32) = .empty;
    defer order.deinit(gpa);
    try order.append(gpa, root);
    const in_tree = try gpa.alloc(bool, count);
    defer gpa.free(in_tree);
    @memset(in_tree, false);
    in_tree[root] = true;
    while (true) {
        var best: ?struct { from: u32, to: u32, width: f64 } = null;
        for (skeleton.edges) |edge| {
            if (in_tree[edge[0]] == in_tree[edge[1]]) continue;
            const from = if (in_tree[edge[0]]) edge[0] else edge[1];
            const to = if (in_tree[edge[0]]) edge[1] else edge[0];
            const width = @min(nodes[from].radius, nodes[to].radius);
            if (best == null or width > best.?.width) best = .{ .from = from, .to = to, .width = width };
        }
        const link = best orelse break;
        parent[link.to] = link.from;
        in_tree[link.to] = true;
        try order.append(gpa, link.to);
    }

    // Then the tree's longest path. For every node, the two heaviest ways
    // down from it (through different children) are found, children first;
    // the longest path is the heaviest such pair, joined at its node.
    const Down = struct { weight: f64 = 0, child: u32 = none };
    const down = try gpa.alloc([2]Down, count);
    defer gpa.free(down);
    @memset(down, .{ .{}, .{} });
    var i = order.items.len;
    while (i > 1) {
        i -= 1;
        const node = order.items[i];
        const up = parent[node];
        const d: Vec2 = .{ nodes[node].at[0] - nodes[up].at[0], nodes[node].at[1] - nodes[up].at[1] };
        const link_weight = @sqrt(d[0] * d[0] + d[1] * d[1]) * (nodes[node].radius + nodes[up].radius) / 2;
        const candidate: Down = .{ .weight = down[node][0].weight + link_weight, .child = node };
        if (candidate.weight > down[up][0].weight) {
            down[up][1] = down[up][0];
            down[up][0] = candidate;
        } else if (candidate.weight > down[up][1].weight) {
            down[up][1] = candidate;
        }
    }
    var top = root;
    for (order.items) |node| {
        if (down[node][0].weight + down[node][1].weight > down[top][0].weight + down[top][1].weight) top = node;
    }

    // Walk down one side from the top, turn that round, and walk down the other.
    var path: std.ArrayList(u32) = .empty;
    var node = down[top][0].child;
    while (node != none) : (node = down[node][0].child) try path.append(arena, node);
    std.mem.reverse(u32, path.items);
    try path.append(arena, top);
    node = down[top][1].child;
    while (node != none) : (node = down[node][0].child) try path.append(arena, node);
    return path.items;
}

// ---------------------------------------------------------------------------
// Delaunay triangulation

const Circle = struct { centre: Vec2, radius_squared: f64 };

/// The circle through three points.
fn circleThrough(a: Vec2, b: Vec2, c: Vec2) Circle {
    // Worked out relative to `a`, which keeps the arithmetic accurate.
    const bx = b[0] - a[0];
    const by = b[1] - a[1];
    const cx = c[0] - a[0];
    const cy = c[1] - a[1];
    const d = 2 * (bx * cy - by * cx);
    // Three points in a line have no circle; say "infinitely large".
    if (@abs(d) < 1e-300) return .{ .centre = a, .radius_squared = std.math.inf(f64) };
    const x = (cy * (bx * bx + by * by) - by * (cx * cx + cy * cy)) / d;
    const y = (bx * (cx * cx + cy * cy) - cx * (bx * bx + by * by)) / d;
    return .{ .centre = .{ a[0] + x, a[1] + y }, .radius_squared = x * x + y * y };
}

/// Joins points into triangles such that no point lies inside the circle
/// through the corners of any triangle. Returns the triangles as indices
/// into `points`; the caller frees them.
///
/// This is the Bowyer-Watson method: start with one huge triangle round
/// everything, and add the points one at a time. Each new point spoils the
/// triangles whose circles it falls inside; they are removed, which leaves
/// a hole, and the hole is filled with triangles fanning out from the new
/// point to the hole's rim.
pub fn triangulate(gpa: Allocator, points: []const Vec2) ![][3]u32 {
    const Triangle = struct { corners: [3]u32, circle: Circle };

    var low: Vec2 = .{ std.math.inf(f64), std.math.inf(f64) };
    var high: Vec2 = .{ -std.math.inf(f64), -std.math.inf(f64) };
    for (points) |p| {
        low = .{ @min(low[0], p[0]), @min(low[1], p[1]) };
        high = .{ @max(high[0], p[0]), @max(high[1], p[1]) };
    }
    const size = @max(@max(high[0] - low[0], high[1] - low[1]), 1e-12);
    const middle: Vec2 = .{ (low[0] + high[0]) / 2, (low[1] + high[1]) / 2 };

    // The points, followed by the corners of the huge triangle.
    const count: u32 = @intCast(points.len);
    const all = try gpa.alloc(Vec2, points.len + 3);
    defer gpa.free(all);
    @memcpy(all[0..points.len], points);
    all[count] = .{ middle[0] - 30 * size, middle[1] - 15 * size };
    all[count + 1] = .{ middle[0] + 30 * size, middle[1] - 15 * size };
    all[count + 2] = .{ middle[0], middle[1] + 30 * size };

    var triangles: std.ArrayList(Triangle) = .empty;
    defer triangles.deinit(gpa);
    try triangles.append(gpa, .{ .corners = .{ count, count + 1, count + 2 }, .circle = circleThrough(all[count], all[count + 1], all[count + 2]) });

    // The sides of the triangles removed for the point being added.
    var sides: std.ArrayList([2]u32) = .empty;
    defer sides.deinit(gpa);

    for (points, 0..) |p, index| {
        sides.clearRetainingCapacity();
        var t: usize = 0;
        while (t < triangles.items.len) {
            const triangle = triangles.items[t];
            const d: Vec2 = .{ p[0] - triangle.circle.centre[0], p[1] - triangle.circle.centre[1] };
            if (d[0] * d[0] + d[1] * d[1] < triangle.circle.radius_squared) {
                const c = triangle.corners;
                try sides.appendSlice(gpa, &.{ .{ c[0], c[1] }, .{ c[1], c[2] }, .{ c[2], c[0] } });
                _ = triangles.swapRemove(t);
            } else {
                t += 1;
            }
        }
        // A side that two removed triangles shared was inside the hole;
        // every other side is part of its rim.
        for (sides.items, 0..) |side, k| {
            const shared = for (sides.items, 0..) |other, m| {
                if (m != k and ((side[0] == other[0] and side[1] == other[1]) or (side[0] == other[1] and side[1] == other[0]))) break true;
            } else false;
            if (shared) continue;
            const corners: [3]u32 = .{ side[0], side[1], @intCast(index) };
            try triangles.append(gpa, .{ .corners = corners, .circle = circleThrough(all[corners[0]], all[corners[1]], all[corners[2]]) });
        }
    }

    // Triangles that still use a corner of the huge triangle are scaffolding.
    var result: std.ArrayList([3]u32) = .empty;
    errdefer result.deinit(gpa);
    for (triangles.items) |triangle| {
        const c = triangle.corners;
        if (c[0] < count and c[1] < count and c[2] < count) try result.append(gpa, c);
    }
    return result.toOwnedSlice(gpa);
}

// ---------------------------------------------------------------------------
// Borders

/// Whether a point is inside a shape (an outline and its holes): it is if
/// a line from it to far away crosses the border an odd number of times.
pub fn inside(rings: []const []const Vec2, p: Vec2) bool {
    var is_inside = false;
    for (rings) |ring| {
        var a = ring[ring.len - 1];
        for (ring) |b| {
            defer a = b;
            if ((a[1] > p[1]) == (b[1] > p[1])) continue;
            if (p[0] < a[0] + (p[1] - a[1]) / (b[1] - a[1]) * (b[0] - a[0])) is_inside = !is_inside;
        }
    }
    return is_inside;
}

/// The distance from a point to the nearest place on a shape's border.
pub fn distanceToBorder(rings: []const []const Vec2, p: Vec2) f64 {
    var least = std.math.inf(f64);
    for (rings) |ring| {
        var a = ring[ring.len - 1];
        for (ring) |b| {
            defer a = b;
            least = @min(least, distanceToSegment(p, a, b));
        }
    }
    return least;
}

fn distanceToSegment(p: Vec2, a: Vec2, b: Vec2) f64 {
    const ab: Vec2 = .{ b[0] - a[0], b[1] - a[1] };
    const ap: Vec2 = .{ p[0] - a[0], p[1] - a[1] };
    const length_squared = ab[0] * ab[0] + ab[1] * ab[1];
    const t = if (length_squared > 0) std.math.clamp((ap[0] * ab[0] + ap[1] * ab[1]) / length_squared, 0, 1) else 0;
    const d: Vec2 = .{ ap[0] - t * ab[0], ap[1] - t * ab[1] };
    return @sqrt(d[0] * d[0] + d[1] * d[1]);
}

/// Removes the detail of a ring that is finer than `tolerance`: no point
/// of the original is farther than that from the result. (This is the
/// Douglas-Peucker method.) The result is allocated from `arena`.
pub fn simplify(arena: Allocator, gpa: Allocator, ring: []const Vec2, tolerance: f64) ![]Vec2 {
    const keep = try gpa.alloc(bool, ring.len);
    defer gpa.free(keep);
    @memset(keep, false);

    // A ring has no ends, so it is cut in two at its first point and the
    // point farthest from that.
    var far: usize = 0;
    var far_distance: f64 = 0;
    for (ring, 0..) |p, i| {
        const d = std.math.hypot(p[0] - ring[0][0], p[1] - ring[0][1]);
        if (d > far_distance) {
            far_distance = d;
            far = i;
        }
    }
    keep[0] = true;
    keep[far] = true;
    keepFarthest(ring, keep, 0, far, tolerance);
    keepFarthest(ring, keep, far, ring.len, tolerance);

    var result: std.ArrayList(Vec2) = .empty;
    for (ring, keep) |p, kept| {
        if (kept) try result.append(arena, p);
    }
    return result.items;
}

/// Between two kept points, keeps the point farthest from the straight
/// line joining them if that is beyond the tolerance, and then does the
/// same either side of it. `last` may be `ring.len`, meaning the first point.
fn keepFarthest(ring: []const Vec2, keep: []bool, first: usize, last: usize, tolerance: f64) void {
    var farthest: usize = first;
    var distance: f64 = tolerance;
    for (first + 1..last) |i| {
        const d = distanceToSegment(ring[i], ring[first], ring[last % ring.len]);
        if (d > distance) {
            distance = d;
            farthest = i;
        }
    }
    if (farthest == first) return;
    keep[farthest] = true;
    keepFarthest(ring, keep, first, farthest, tolerance);
    keepFarthest(ring, keep, farthest, last, tolerance);
}

/// Replaces a ring's points with `count` points evenly spaced along it.
/// The result is allocated from `arena`.
pub fn resample(arena: Allocator, ring: []const Vec2, count: usize) ![]Vec2 {
    var perimeter: f64 = 0;
    for (ring, 0..) |a, i| {
        const b = ring[(i + 1) % ring.len];
        perimeter += std.math.hypot(b[0] - a[0], b[1] - a[1]);
    }
    const result = try arena.alloc(Vec2, count);
    const spacing = perimeter / @as(f64, @floatFromInt(count));
    var made: usize = 0;
    var walked: f64 = 0; // the distance along the ring to the start of this side
    for (ring, 0..) |a, i| {
        const b = ring[(i + 1) % ring.len];
        const side = std.math.hypot(b[0] - a[0], b[1] - a[1]);
        while (made < count and @as(f64, @floatFromInt(made)) * spacing <= walked + side) : (made += 1) {
            const t = if (side > 0) (@as(f64, @floatFromInt(made)) * spacing - walked) / side else 0;
            result[made] = .{ a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t };
        }
        walked += side;
    }
    // Rounding may leave the last point unmade; it belongs at the ring's end.
    for (result[made..]) |*p| p.* = ring[0];
    return result;
}

// ---------------------------------------------------------------------------
// Tests

const testing = std.testing;

test "triangles of a grid of points" {
    // 5 by 5 points, nudged off the exact grid as `build` does.
    var points: [25]Vec2 = undefined;
    var random: std.Random.DefaultPrng = .init(7);
    for (&points, 0..) |*p, i| {
        p.* = .{
            @as(f64, @floatFromInt(i % 5)) + 0.01 * random.random().float(f64),
            @as(f64, @floatFromInt(i / 5)) + 0.01 * random.random().float(f64),
        };
    }
    const triangles = try triangulate(testing.allocator, &points);
    defer testing.allocator.free(triangles);
    // A triangulation of n points, h of them on the outside, has
    // 2n - 2 - h triangles: 50 - 2 - 16. (The nudging can add a sliver or
    // two along the outside.)
    try testing.expect(triangles.len >= 32 and triangles.len <= 36);
    // No point is inside any triangle's circle.
    for (triangles) |t| {
        const circle = circleThrough(points[t[0]], points[t[1]], points[t[2]]);
        for (points) |p| {
            const d: Vec2 = .{ p[0] - circle.centre[0], p[1] - circle.centre[1] };
            try testing.expect(d[0] * d[0] + d[1] * d[1] > circle.radius_squared * (1 - 1e-9));
        }
    }
}

test "the skeleton of a long rectangle runs down its middle" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // 10 by 2.
    const corners = [_]Vec2{ .{ -5, -1 }, .{ 5, -1 }, .{ 5, 1 }, .{ -5, 1 } };
    const border = try resample(arena, &corners, 120);
    try testing.expectEqual(@as(usize, 120), border.len);
    const skeleton = try build(arena, testing.allocator, &.{border});

    try testing.expectApproxEqAbs(@as(f64, 1), skeleton.widest_radius, 0.02);
    // The longest path goes from one end to the other...
    const first = skeleton.nodes[skeleton.path[0]].at;
    const last = skeleton.nodes[skeleton.path[skeleton.path.len - 1]].at;
    try testing.expect(@abs(first[0] - last[0]) > 8.5);
    // ...and between the ends it keeps to the middle, one unit from the sides.
    for (skeleton.path) |index| {
        const node = skeleton.nodes[index];
        if (@abs(node.at[0]) > 3.8) continue;
        try testing.expectApproxEqAbs(@as(f64, 0), node.at[1], 0.02);
        try testing.expectApproxEqAbs(@as(f64, 1), node.radius, 0.02);
    }
}

test "the skeleton of an L goes round the corner" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // A 10 by 2 bar along the bottom with a 2 by 8 post standing on its left end.
    const corners = [_]Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 2 }, .{ 2, 2 }, .{ 2, 10 }, .{ 0, 10 } };
    const border = try resample(arena, &corners, 200);
    const skeleton = try build(arena, testing.allocator, &.{border});
    var ends = [2]Vec2{ skeleton.nodes[skeleton.path[0]].at, skeleton.nodes[skeleton.path[skeleton.path.len - 1]].at };
    if (ends[0][0] > ends[1][0]) std.mem.swap(Vec2, &ends[0], &ends[1]);
    // One end is up the post, the other out along the bar.
    try testing.expect(ends[0][1] > 8 and ends[0][0] < 2);
    try testing.expect(ends[1][0] > 8 and ends[1][1] < 2);
    for (skeleton.path) |index| try testing.expect(inside(&.{&corners}, skeleton.nodes[index].at));
}

test "simplifying and measuring borders" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    // A square with a small dent in one side and a pointless point on another.
    const ring = [_]Vec2{ .{ 0, 0 }, .{ 5, 0.01 }, .{ 10, 0 }, .{ 10, 10 }, .{ 5, 10 }, .{ 0, 10 } };
    const simple = try simplify(arena_state.allocator(), testing.allocator, &ring, 0.1);
    try testing.expectEqual(@as(usize, 4), simple.len);

    const rings: []const []const Vec2 = &.{simple};
    try testing.expect(inside(rings, .{ 3, 3 }));
    try testing.expect(!inside(rings, .{ 11, 3 }));
    try testing.expectApproxEqAbs(@as(f64, 3), distanceToBorder(rings, .{ 3, 4 }), 1e-12);
}
