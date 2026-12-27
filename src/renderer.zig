//! Everything that talks to the GPU.
//!
//! A frame is drawn in this order:
//!   1. country fills, then lake fills
//!   2. the sea: its sunken floor, a mesh, or its level surface when the
//!      floor is switched off; and the sky. An optional base map image is
//!      painted on either
//!   3. borders and coastlines
//!   4. country names
//!   5. the canvas: name tag and settings menu
//!
//! The land and sea are solid and lit by the costliest shader code there
//! is (shadows are traced per pixel), so they go nearest first: the depth
//! buffer then spares the sea the work wherever land already covers it.

const std = @import("std");
const sg = @import("sokol").gfx;
const sglue = @import("sokol").glue;
const shd = @import("shaders");
const wf = @import("worldfile.zig");
const math = @import("math.zig");
const style = @import("style.zig");
const texture = @import("texture.zig");
const canvas_zig = @import("canvas.zig");
const cursor_shape = @import("cursor_shape.zig");
const labels = @import("labels.zig");
const lamp_zig = @import("lamp.zig");
const Font = @import("text.zig").Font;
const Camera = @import("camera.zig").Camera;
const Settings = @import("settings.zig").Settings;
const Allocator = std.mem.Allocator;

const Range = struct { first: u32 = 0, count: u32 = 0 };

const FillVertex = extern struct { position: [3]f32, color: [4]u8 };

/// One border or coastline segment; see the `line` shader.
const LineInstance = extern struct { start: [3]f32, end: [3]f32, style: f32 };
const LineStyle = enum(u8) { coast = 0, border = 1, lake_shore = 2, region_border = 3 };

/// One level of detail of the map, uploaded to the GPU.
pub const MapMesh = struct {
    world: wf.World,
    vertices: sg.Buffer,
    indices: sg.Buffer,
    lines: sg.Buffer,
    num_lines: u32,
    /// The slices of the index buffer holding all countries and all lakes.
    country_indices: Range,
    lake_indices: Range,

    pub fn init(gpa: Allocator, world: wf.World) !MapMesh {
        // Fill mesh: bake each feature's colour into its vertices.
        const fill_vertices = try gpa.alloc(FillVertex, world.vertices.len);
        defer gpa.free(fill_vertices);
        for (fill_vertices, world.vertices) |*out, vertex| {
            const feature = world.features[vertex.feature];
            const color = switch (feature.kind) {
                .country => style.country_palette[feature.color % style.country_palette.len],
                .lake => style.lake,
                .sea => style.ocean, // seas are in the file for naming them; they are never drawn
                .region => style.ocean, // regions have a file and a mesh of their own (`RegionMesh`)
            };
            out.* = .{ .position = vertex.pos, .color = style.toBytes(color) };
        }

        var country_indices: Range = .{};
        var lake_indices: Range = .{};
        for (world.parts) |part| {
            const range = switch (world.features[part.feature].kind) {
                .country => &country_indices,
                .lake => &lake_indices,
                .sea, .region => continue,
            };
            if (range.count == 0) range.first = part.first_index;
            range.count = part.first_index + part.num_indices - range.first;
        }

        // Border lines: one instance per ring edge.
        var lines: std.ArrayList(LineInstance) = .empty;
        defer lines.deinit(gpa);
        for (world.features) |feature| {
            if (feature.kind == .sea) continue;
            for (world.rings[feature.first_ring..][0..feature.num_rings]) |ring| {
                const points = world.points[ring.first_point..][0..ring.num_points];
                const flags = world.edge_flags[ring.first_point..][0..ring.num_points];
                for (points, flags, 0..) |point, edge, i| {
                    if (!edge.real) continue;
                    // A border is in both its countries' rings; one copy is enough.
                    if (edge.shared and !edge.primary) continue;
                    const next = points[(i + 1) % points.len];
                    const line_style: LineStyle = if (feature.kind == .lake) .lake_shore else if (edge.shared) .border else .coast;
                    try lines.append(gpa, .{
                        .start = math.toFloat3(wf.lonLatToUnit(point.lon, point.lat)),
                        .end = math.toFloat3(wf.lonLatToUnit(next.lon, next.lat)),
                        .style = @floatFromInt(@intFromEnum(line_style)),
                    });
                }
            }
        }

        return .{
            .world = world,
            .vertices = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true }, .data = sg.asRange(fill_vertices) }),
            .indices = sg.makeBuffer(.{ .usage = .{ .index_buffer = true }, .data = sg.asRange(world.indices) }),
            .lines = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true }, .data = sg.asRange(lines.items) }),
            .num_lines = @intCast(lines.items.len),
            .country_indices = country_indices,
            .lake_indices = lake_indices,
        };
    }
};

/// The states and provinces (the regions file), uploaded to the GPU. Only
/// the regions of the country that has been entered are drawn, so the
/// triangles and border lines to draw are picked out when it is entered.
pub const RegionMesh = struct {
    world: wf.World,
    /// Every region's vertices, in its own colour.
    vertices: sg.Buffer,
    entered: ?OfCountry = null,

    /// What there is to draw of the regions of one country. Null where
    /// there is nothing: the file has no regions for a country that has
    /// only one.
    const OfCountry = struct {
        code: [4]u8,
        indices: ?sg.Buffer = null,
        num_indices: u32 = 0,
        /// The borders between the regions. The country's own border and
        /// coast are the map's to draw.
        lines: ?sg.Buffer = null,
        num_lines: u32 = 0,
    };

    /// `world` is the regions file.
    pub fn init(gpa: Allocator, world: wf.World) !RegionMesh {
        const fill_vertices = try gpa.alloc(FillVertex, world.vertices.len);
        defer gpa.free(fill_vertices);
        for (fill_vertices, world.vertices) |*out, vertex| {
            const color = style.country_palette[world.features[vertex.feature].color % style.country_palette.len];
            out.* = .{ .position = vertex.pos, .color = style.toBytes(color) };
        }
        return .{
            .world = world,
            .vertices = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true }, .data = sg.asRange(fill_vertices) }),
        };
    }

    /// Makes the regions of the country `code` the ones that are drawn;
    /// null for none.
    pub fn enter(mesh: *RegionMesh, gpa: Allocator, code: ?[4]u8) !void {
        if (mesh.entered) |old| {
            if (old.indices) |buffer| sg.destroyBuffer(buffer);
            if (old.lines) |buffer| sg.destroyBuffer(buffer);
        }
        mesh.entered = null;
        const wanted = code orelse return;
        const world = mesh.world;

        var indices: std.ArrayList(u32) = .empty;
        defer indices.deinit(gpa);
        for (world.parts) |part| {
            if (!std.mem.eql(u8, &world.features[part.feature].code, &wanted)) continue;
            try indices.appendSlice(gpa, world.indices[part.first_index..][0..part.num_indices]);
        }

        var lines: std.ArrayList(LineInstance) = .empty;
        defer lines.deinit(gpa);
        for (world.features) |feature| {
            if (!std.mem.eql(u8, &feature.code, &wanted)) continue;
            for (world.rings[feature.first_ring..][0..feature.num_rings]) |ring| {
                const points = world.points[ring.first_point..][0..ring.num_points];
                const flags = world.edge_flags[ring.first_point..][0..ring.num_points];
                for (points, flags, 0..) |point, edge, i| {
                    // The border between two regions is in both; one copy is enough.
                    if (!edge.real or !edge.shared or !edge.primary) continue;
                    const next = points[(i + 1) % points.len];
                    try lines.append(gpa, .{
                        .start = math.toFloat3(wf.lonLatToUnit(point.lon, point.lat)),
                        .end = math.toFloat3(wf.lonLatToUnit(next.lon, next.lat)),
                        .style = @floatFromInt(@intFromEnum(LineStyle.region_border)),
                    });
                }
            }
        }

        var entered: OfCountry = .{ .code = wanted, .num_indices = @intCast(indices.items.len), .num_lines = @intCast(lines.items.len) };
        if (indices.items.len > 0) entered.indices = sg.makeBuffer(.{ .usage = .{ .index_buffer = true }, .data = sg.asRange(indices.items) });
        if (lines.items.len > 0) entered.lines = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true }, .data = sg.asRange(lines.items) });
        mesh.entered = entered;
    }
};

/// The country that has been entered, as a frame draws it: its regions in
/// their own colours, with their borders and names, and the rest of the
/// globe dimmed.
pub const Entered = struct {
    /// `enter` has been called for the country.
    regions: *const RegionMesh,
    code: [4]u8,
    /// How far the country has been entered, 0 to 1: everything this
    /// brings fades in and out by it.
    amount: f32,
    /// Which of the countries' names is this country's (see
    /// `labels.Country.owner`); -1 if it has none.
    name_owner: f32 = -1,
    /// The cap height of the largest name among its regions, in radians of
    /// arc; 0 while it has none.
    largest_region_name: f32 = 0,
};

/// Where a country's triangles are in a map's index buffer, and the colour
/// it is painted in.
const CountryTriangles = struct {
    /// One run of indices for each of the country's parts (it has one for
    /// each continent it is on), in the order of the buffer.
    runs: [max_runs]Range = undefined,
    count: usize = 0,
    color: style.Color,

    const max_runs = 16;
};

fn countryIn(world: wf.World, code: [4]u8) ?CountryTriangles {
    for (world.features, 0..) |feature, index| {
        if (feature.kind != .country or !std.mem.eql(u8, &feature.code, &code)) continue;
        var found: CountryTriangles = .{ .color = style.country_palette[feature.color % style.country_palette.len] };
        for (world.parts) |part| {
            if (part.feature != index or part.num_indices == 0) continue;
            // More parts than any country has: it is drawn as it was.
            if (found.count == CountryTriangles.max_runs) return null;
            // Insertion sort, by where the run begins.
            var at = found.count;
            while (at > 0 and found.runs[at - 1].first > part.first_index) : (at -= 1) found.runs[at] = found.runs[at - 1];
            found.runs[at] = .{ .first = part.first_index, .count = part.num_indices };
            found.count += 1;
        }
        return found;
    }
    return null;
}

pub const Frame = struct {
    camera: Camera,
    mesh: *const MapMesh,
    /// The country that has been entered, if one has.
    entered: ?Entered = null,
    settings: *const Settings,
    /// Framebuffer size in pixels.
    width: f32,
    height: f32,
    /// Framebuffer pixels per logical pixel (2 on a typical high-DPI display).
    dpi_scale: f32,
    canvas: *const canvas_zig.Canvas,
    font: *const Font,
    /// The font the country names were laid out with (see sdf_font.zig),
    /// or null to leave the names out.
    name_atlas: ?texture.Texture = null,
    /// The mouse cursor's hot spot in framebuffer pixels from the top-left
    /// corner, while it points at the globe; its shadow is cast from there,
    /// and a cursor that has a picture is drawn there.
    pointer: ?[2]f32 = null,
};

/// The mouse cursor as the shaders are given it; see cursor_light() in
/// shaders.glsl for each member. All zero while it casts no shadow.
const CursorShadow = struct {
    ray: [4]f32 = @splat(0),
    plane: [4]f32 = @splat(0),
    u: [4]f32 = @splat(0),
    v: [4]f32 = @splat(0),
    w: [4]f32 = @splat(0),
};

/// Builds the grid of points that the sea floor is drawn with: one every
/// `style.sea_mesh_cell_deg` degrees of longitude and latitude, joined into
/// triangles. The points lie on the unit sphere; the seabed vertex shader
/// lowers each by the depth of the sea there.
fn makeSeabedMesh(gpa: Allocator) !struct { vertices: sg.Buffer, indices: sg.Buffer, num_indices: u32 } {
    const columns: u32 = @intFromFloat(@round(360 / style.sea_mesh_cell_deg));
    const rows: u32 = @intFromFloat(@round(180 / style.sea_mesh_cell_deg));

    // One more point than cells each way: the last column repeats the first
    // (180 degrees east is 180 degrees west), which closes the globe.
    const points = try gpa.alloc([3]f32, (columns + 1) * (rows + 1));
    defer gpa.free(points);
    for (0..rows + 1) |row| {
        const lat = -90 + 180 * @as(f64, @floatFromInt(row)) / @as(f64, @floatFromInt(rows));
        for (0..columns + 1) |column| {
            const lon = -180 + 360 * @as(f64, @floatFromInt(column)) / @as(f64, @floatFromInt(columns));
            points[row * (columns + 1) + column] = math.toFloat3(wf.lonLatToUnit(lon, lat));
        }
    }

    // Two triangles per cell, counter-clockwise seen from outside the globe.
    const indices = try gpa.alloc(u32, columns * rows * 6);
    defer gpa.free(indices);
    var next: usize = 0;
    for (0..rows) |row| {
        for (0..columns) |column| {
            const south_west: u32 = @intCast(row * (columns + 1) + column);
            const south_east = south_west + 1;
            const north_west = south_west + columns + 1;
            const north_east = north_west + 1;
            indices[next..][0..6].* = .{ south_west, south_east, north_east, south_west, north_east, north_west };
            next += 6;
        }
    }

    return .{
        .vertices = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true }, .data = sg.asRange(points) }),
        .indices = sg.makeBuffer(.{ .usage = .{ .index_buffer = true }, .data = sg.asRange(indices) }),
        .num_indices = @intCast(indices.len),
    };
}

pub const Renderer = struct {
    sphere_pipeline: sg.Pipeline,
    seabed_pipeline: sg.Pipeline,
    fill_pipeline: sg.Pipeline,
    line_pipeline: sg.Pipeline,
    label_pipeline: sg.Pipeline,
    draped_label_pipeline: sg.Pipeline,
    canvas_pipeline: sg.Pipeline,
    sprite_pipeline: sg.Pipeline,

    screen_triangle: sg.Buffer,
    line_quad: sg.Buffer,
    canvas_vertices: sg.Buffer,
    /// The sea floor as a mesh: a grid of points over the whole globe.
    seabed_vertices: sg.Buffer,
    seabed_indices: sg.Buffer,
    seabed_num_indices: u32,
    /// The country names; see `setLabels`.
    label_vertices: ?sg.Buffer = null,
    num_label_vertices: u32 = 0,
    /// The regions' names; see `addRegionLabels`.
    region_labels: std.ArrayList(RegionLabels) = .empty,

    map_sampler: sg.Sampler,
    font_sampler: sg.Sampler,
    label_sampler: sg.Sampler,
    /// A 1x1 placeholder bound in place of any image that isn't loaded.
    blank_map: texture.Texture,
    /// A full-colour image wrapped around the globe in place of the plain ocean.
    base_map: ?texture.Texture = null,
    /// The height map: land heights and sea depths, which shape the globe
    /// and light it, and the highest ground round about each place, which
    /// lets cast shadows be found quickly. Null until it has loaded.
    terrain: ?texture.HeightTextures = null,
    /// The mouse cursor: its silhouette, for its shadow, and its picture
    /// if the app is to draw it. See `setCursorShape`.
    cursor: ?struct {
        coverage: texture.Texture,
        /// The hot spot in the coverage bitmap, and how many times as
        /// tall as the cursor that is drawn the bitmap shows it.
        coverage_hot_spot: [2]f32,
        coverage_height: f32,
        hot_spot: [2]f32,
        body: [2]f32,
        picture: ?texture.Texture,
    } = null,
    cursor_sampler: sg.Sampler,
    sprite_sampler: sg.Sampler,

    // PROTOTYPE: was 60_000; city names with their halos need more.
    const max_canvas_vertices = 400_000;

    pub fn init(gpa: Allocator) !Renderer {
        const alpha_blend: sg.BlendState = .{
            .enabled = true,
            .src_factor_rgb = .SRC_ALPHA,
            .dst_factor_rgb = .ONE_MINUS_SRC_ALPHA,
            .src_factor_alpha = .ONE,
            .dst_factor_alpha = .ONE_MINUS_SRC_ALPHA,
        };

        var sphere: sg.PipelineDesc = .{ .shader = sg.makeShader(shd.sphereShaderDesc(sg.queryBackend())) };
        sphere.layout.attrs[shd.ATTR_sphere_position].format = .FLOAT2;
        // Drawn at the far end of the depth range, after the land and the
        // seabed mesh, so that it only fills in what they left.
        sphere.depth = .{ .compare = .LESS_EQUAL };

        var seabed: sg.PipelineDesc = .{
            .shader = sg.makeShader(shd.seabedShaderDesc(sg.queryBackend())),
            .index_type = .UINT32,
            .cull_mode = .BACK,
            .face_winding = .CCW,
        };
        seabed.layout.attrs[shd.ATTR_seabed_position].format = .FLOAT3;
        seabed.depth = .{ .compare = .LESS_EQUAL, .write_enabled = true };

        var fill: sg.PipelineDesc = .{
            .shader = sg.makeShader(shd.fillShaderDesc(sg.queryBackend())),
            .index_type = .UINT32,
            .cull_mode = .BACK,
            .face_winding = .CCW,
        };
        fill.layout.attrs[shd.ATTR_fill_position].format = .FLOAT3;
        fill.layout.attrs[shd.ATTR_fill_color0].format = .UBYTE4N;
        // Raised land can stand in front of other land, so nearer wins.
        fill.depth = .{ .compare = .LESS_EQUAL, .write_enabled = true };

        var line: sg.PipelineDesc = .{
            .shader = sg.makeShader(shd.lineShaderDesc(sg.queryBackend())),
            .primitive_type = .TRIANGLE_STRIP,
        };
        line.layout.buffers[1].step_func = .PER_INSTANCE;
        line.layout.attrs[shd.ATTR_line_corner] = .{ .buffer_index = 0, .format = .FLOAT2 };
        line.layout.attrs[shd.ATTR_line_start_point] = .{ .buffer_index = 1, .format = .FLOAT3 };
        line.layout.attrs[shd.ATTR_line_end_point] = .{ .buffer_index = 1, .format = .FLOAT3 };
        line.layout.attrs[shd.ATTR_line_style] = .{ .buffer_index = 1, .format = .FLOAT };
        line.colors[0].blend = alpha_blend;
        line.depth = .{ .compare = .LESS_EQUAL };

        var label: sg.PipelineDesc = .{ .shader = sg.makeShader(shd.labelShaderDesc(sg.queryBackend())) };
        label.layout.attrs[shd.ATTR_label_position].format = .FLOAT3;
        label.layout.attrs[shd.ATTR_label_texcoord0].format = .FLOAT2;
        label.layout.attrs[shd.ATTR_label_size].format = .FLOAT;
        label.layout.attrs[shd.ATTR_label_color0].format = .UBYTE4N;
        label.layout.attrs[shd.ATTR_label_halo0].format = .UBYTE4N;
        label.layout.attrs[shd.ATTR_label_owner].format = .FLOAT;
        label.colors[0].blend = alpha_blend;
        // The same, but hidden by whatever land is nearer the camera.
        var draped_label = label;
        draped_label.depth = .{ .compare = .LESS_EQUAL };

        var canvas: sg.PipelineDesc = .{ .shader = sg.makeShader(shd.textShaderDesc(sg.queryBackend())) };
        canvas.layout.attrs[shd.ATTR_text_position].format = .FLOAT2;
        canvas.layout.attrs[shd.ATTR_text_texcoord0].format = .FLOAT2;
        canvas.layout.attrs[shd.ATTR_text_color0].format = .UBYTE4N;
        canvas.colors[0].blend = alpha_blend;

        var sprite: sg.PipelineDesc = .{
            .shader = sg.makeShader(shd.spriteShaderDesc(sg.queryBackend())),
            .primitive_type = .TRIANGLE_STRIP,
        };
        sprite.layout.attrs[shd.ATTR_sprite_corner].format = .FLOAT2;
        sprite.colors[0].blend = alpha_blend;

        const screen_triangle = [_][2]f32{ .{ -1, -1 }, .{ 3, -1 }, .{ -1, 3 } };
        const line_quad = [_][2]f32{ .{ 0, -1 }, .{ 0, 1 }, .{ 1, -1 }, .{ 1, 1 } };

        const seabed_mesh = try makeSeabedMesh(gpa);

        return .{
            .sphere_pipeline = sg.makePipeline(sphere),
            .seabed_pipeline = sg.makePipeline(seabed),
            .seabed_vertices = seabed_mesh.vertices,
            .seabed_indices = seabed_mesh.indices,
            .seabed_num_indices = seabed_mesh.num_indices,
            .fill_pipeline = sg.makePipeline(fill),
            .line_pipeline = sg.makePipeline(line),
            .label_pipeline = sg.makePipeline(label),
            .draped_label_pipeline = sg.makePipeline(draped_label),
            .canvas_pipeline = sg.makePipeline(canvas),
            .sprite_pipeline = sg.makePipeline(sprite),
            .screen_triangle = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true }, .data = sg.asRange(&screen_triangle) }),
            .line_quad = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true }, .data = sg.asRange(&line_quad) }),
            .canvas_vertices = sg.makeBuffer(.{
                .usage = .{ .vertex_buffer = true, .write_transient = true },
                .size = max_canvas_vertices * @sizeOf(canvas_zig.Vertex),
            }),
            .map_sampler = sg.makeSampler(.{
                .min_filter = .LINEAR,
                .mag_filter = .LINEAR,
                .mipmap_filter = .LINEAR,
                .wrap_u = .REPEAT,
                .wrap_v = .CLAMP_TO_EDGE,
                .max_anisotropy = 16,
            }),
            .font_sampler = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR }),
            // Small names read the atlas's smaller copies of itself, but not
            // the smallest, in which neighbouring characters run together.
            .label_sampler = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .mipmap_filter = .LINEAR, .max_lod = 2 }),
            .blank_map = try texture.fromPixels(gpa, &.{ 255, 255, 255, 255 }, .{ 1, 1 }, .rgba),
            .cursor_sampler = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .mipmap_filter = .LINEAR, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE }),
            // The picture is drawn at its own size, from its first mip level.
            .sprite_sampler = sg.makeSampler(.{ .min_filter = .NEAREST, .mag_filter = .NEAREST, .max_lod = 0, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE }),
        };
    }

    /// Replaces the cursor: the silhouette that its shadow is cast from
    /// and, for a cursor with a picture, what is drawn at the pointer.
    /// `occluder` is the same cursor rasterised `height` times as tall,
    /// for a shadow exaggerated at least that much ("Shadow exaggeration")
    /// to be cast from; its body must be straight up or down. Without one
    /// the shadow is cast from `shape` itself.
    pub fn setCursorShape(r: *Renderer, gpa: Allocator, shape: ?cursor_shape.Shape, occluder: ?struct { shape: cursor_shape.Shape, height: f32 }) !void {
        if (r.cursor) |old| {
            old.coverage.deinit();
            if (old.picture) |picture| picture.deinit();
        }
        r.cursor = null;
        const new = shape orelse return;
        const picture = if (new.picture) |rgba| try texture.fromPixels(gpa, rgba, .{ new.side, new.side }, .rgba) else null;
        errdefer if (picture) |uploaded| uploaded.deinit();
        const cast_from = if (occluder) |taller| taller.shape else new;
        r.cursor = .{
            .picture = picture,
            .coverage = try texture.fromPixels(gpa, cast_from.coverage, .{ cast_from.side, cast_from.side }, .gray),
            .coverage_hot_spot = cast_from.hot_spot,
            .coverage_height = if (occluder) |taller| taller.height else 1,
            .hot_spot = new.hot_spot,
            .body = new.body,
        };
    }

    /// Where the cursor stands in the world, for its shadow. `sink_scale`
    /// is how far the sea floor is sunk (the sphere program's terrain.y).
    fn cursorShadow(r: *const Renderer, frame: Frame, view_projection: math.Mat4, sink_scale: f32) CursorShadow {
        const cursor = r.cursor orelse return .{};
        const pointer = frame.pointer orelse return .{};
        const settings = frame.settings.cursor;
        if (!settings.shadow) return .{};
        const camera = frame.camera;
        const aspect = frame.width / frame.height;
        const half_height = @tan(Camera.fov_y / 2);

        // Everything here is in the camera's axes (x right, y up, z toward
        // the eye) until it is handed over. The view ray goes through the
        // middle of the hot spot's pixel.
        const at = [2]f64{ (pointer[0] + 0.5) / frame.width * 2 - 1, 1 - (pointer[1] + 0.5) / frame.height * 2 };
        const toward_eye = -math.normalize(.{ at[0] * half_height * aspect, at[1] * half_height, -1 });
        // Which way is up off the map there. The smooth globe's normal is
        // used, not the terrain's, or the cursor would rock as it crossed
        // every ridge.
        const up = camera.globePointInCameraSpace(at, aspect).point;
        // The direction of the cursor's body across the screen, from the tip.
        const across: math.Vec3 = .{ cursor.body[0], -cursor.body[1], 0 };
        const body = math.normalize(across - math.scale(toward_eye, math.dot(across, toward_eye)));
        // Each point of the cut-out floats above the map by tan(tilt) times
        // its distance from the tip along the body, as that distance is
        // seen on the screen. Such points lie in the plane through the tip
        // with this normal. (A cut-out hinged on the ground at a fixed
        // angle would be seen edge-on somewhere toward the globe's limb,
        // where its shadow would stretch without end; this one is edge-on
        // only at the limb itself.)
        const tilt = std.math.degreesToRadians(std.math.clamp(settings.tilt, 0, 85));
        const normal = math.normalize(up - math.scale(body, @tan(tilt)));

        // A point of the world is at clip-space position VP * point, and so
        // in the framebuffer at pixel ((x / w + 1) * width / 2, (1 - y / w) *
        // height / 2). The cursor's bitmap has its hot spot on the pointer's
        // pixel, which makes the point's place in the bitmap (as a share of
        // its side) a sum of rows of VP over its last row.
        //
        // The occluder is the cursor made taller ("Shadow exaggeration"):
        // stretched from the hot spot along its body, and no wider. A
        // point that far along the body from the pointer is therefore
        // looked up 1 / `stretch` as far along it in the bitmap, where
        // `stretch` is what the bitmap has not been made taller by already.
        const taller = narrow(std.math.clamp(settings.shadow_height, 1, 100));
        const stretch = taller / cursor.coverage_height;
        const side: f32 = @floatFromInt(cursor.coverage.width);
        var rows: [4][4]f32 = undefined;
        for (&rows, 0..) |*row, i| row.* = .{ view_projection[i], view_projection[4 + i], view_projection[8 + i], view_projection[12 + i] };
        const axes = camera.axes();
        var shadow: CursorShadow = .{
            // A pixel of the bitmap is one pixel of the screen across the
            // body and `stretch` along it; the penumbra goes by their
            // geometric mean. It is kept as narrow as the shadow of the
            // cursor that is drawn has it at the same point of the body,
            // not widened by the extra height: a pole's shadow would
            // otherwise fade out long before it reached its flag's.
            .ray = math.toFloat4(axes.toWorld(-toward_eye), narrow(2 * half_height / frame.height) * @sqrt(stretch) * taller),
            .plane = math.toFloat4(axes.toWorld(normal), sink_scale),
            .w = rows[3],
        };
        for (0..4) |i| {
            // The point's offset from the pointer in pixels, right and down.
            const right = 0.5 * frame.width * rows[0][i] + (0.5 * frame.width - pointer[0]) * rows[3][i];
            const down = -0.5 * frame.height * rows[1][i] + (0.5 * frame.height - pointer[1]) * rows[3][i];
            const drawn_back = (1 - 1 / stretch) * (cursor.body[0] * right + cursor.body[1] * down);
            shadow.u[i] = (right - drawn_back * cursor.body[0] + cursor.coverage_hot_spot[0] * rows[3][i]) / side;
            shadow.v[i] = (down - drawn_back * cursor.body[1] + cursor.coverage_hot_spot[1] * rows[3][i]) / side;
        }
        return shadow;
    }

    /// Replaces the base map image wrapped around the globe.
    pub fn setBaseMap(r: *Renderer, new_map: ?texture.Texture) void {
        if (r.base_map) |old| old.deinit();
        r.base_map = new_map;
    }

    /// Replaces the country names with new triangles (from labels.zig).
    /// Some names of the entered country's regions. They come a few at a
    /// time (regions.zig).
    const RegionLabels = struct { vertices: sg.Buffer, count: u32 };

    pub fn addRegionLabels(r: *Renderer, gpa: Allocator, vertices: []const labels.Vertex) !void {
        if (vertices.len == 0) return;
        try r.region_labels.ensureUnusedCapacity(gpa, 1);
        r.region_labels.appendAssumeCapacity(.{
            .vertices = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true }, .data = sg.asRange(vertices) }),
            .count = @intCast(vertices.len),
        });
    }

    pub fn clearRegionLabels(r: *Renderer) void {
        for (r.region_labels.items) |chunk| sg.destroyBuffer(chunk.vertices);
        r.region_labels.clearRetainingCapacity();
    }

    pub fn setLabels(r: *Renderer, vertices: []const labels.Vertex) void {
        if (r.label_vertices) |old| sg.destroyBuffer(old);
        r.label_vertices = if (vertices.len > 0) sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true }, .data = sg.asRange(vertices) }) else null;
        r.num_label_vertices = @intCast(vertices.len);
    }

    pub fn draw(r: *Renderer, frame: Frame) void {
        const camera = frame.camera;
        const mesh = frame.mesh;
        const render = frame.settings.render;
        const aspect = frame.width / frame.height;
        const axes = camera.axes();
        const view_projection = camera.viewProjection(aspect);
        const camera_position = math.toFloat4(camera.position(), 1);
        const viewport = [4]f32{ frame.width, frame.height, 0, 0 };
        // With a country entered, the land of every other country is
        // dimmed and greyed (`look`). The entered country, the sea and
        // the lakes keep the globe's brightness and colour (`full_look`).
        const regions = frame.settings.regions;
        const entered: ?Entered = if (frame.entered) |e| (if (regions.show and e.amount > 0) e else null) else null;
        const entered_amount: f32 = if (entered) |e| e.amount else 0;
        const full_brightness = narrow(render.brightness);
        const rest = std.math.lerp(1, narrow(regions.other_land_brightness), entered_amount);
        const brightness = full_brightness * rest;
        // Brightness, colour strength and edge haze; see shade_surface() in shaders.glsl.
        const full_color_strength = narrow(render.color_strength);
        const color_strength = full_color_strength * std.math.lerp(1, narrow(regions.other_land_color_strength), entered_amount);
        const look = [4]f32{ brightness, color_strength, narrow(render.glow), 0 };
        const full_look = [4]f32{ full_brightness, full_color_strength, look[2], 0 };

        // The height map gives the globe its shape and, with "Terrain
        // lighting" on, its light and shade (see the terrain_lighting block
        // in shaders.glsl). For the second or two that it takes to load,
        // and if its file is missing, the globe is smooth and unlit.
        const terrain = r.terrain orelse texture.HeightTextures{ .heights = r.blank_map, .highest_ground = r.blank_map };
        const lit = render.terrain_lighting and r.terrain != null;
        const heights_size = [4]f32{ @floatFromInt(terrain.heights.width), @floatFromInt(terrain.heights.height), if (lit) 1 else 0, 0 };
        // What the lamp does not supply, the ambient light does.
        const ambient = narrow(1 - std.math.clamp(render.lighting_intensity, 0, 1));
        // The lamp's place is kept in the camera's axes (lamp.zig), so it
        // stays put on the screen while the globe turns under it. The
        // shaders want it in the world's.
        const light = math.toFloat4(axes.toWorld(lamp_zig.position(render.lamp_direction, render.lamp_height)), 0);

        // Raised relief: how far land is pushed out and the sea floor sunk,
        // in globe radii per unit of the heights texture (which spans
        // 65535 m). Close to the ground the exaggeration is eased off, both
        // because it would look absurd and so that the camera can never end
        // up inside a mountain.
        const most = if (r.terrain != null) narrow(camera.altitude()) * style.raised_relief_per_altitude else 0;
        const radii_per_unit = 65535.0 / style.earth_radius_m;
        const raise_scale = @min(narrow(render.land_height), most) * radii_per_unit;
        const sink_scale = if (render.sea_floor) @min(narrow(render.sea_depth), most) * radii_per_unit else 0;
        // A sunken floor is a mesh (the seabed program); a level sea is
        // left to the sphere program.
        const sea_mesh = sink_scale > 0;
        const cursor = r.cursorShadow(frame, view_projection, sink_scale);
        const cursor_coverage = if (r.cursor) |shape| shape.coverage.view else r.blank_map.view;
        // The mesh's vertices read the level of the heights whose pixels
        // are as far apart as they are.
        const sea_mesh_level = @log2(@max(style.sea_mesh_cell_deg / 360 * heights_size[0], 1));

        var pass_action: sg.PassAction = .{};
        pass_action.colors[0].load_action = .DONTCARE; // the sphere program covers every pixel left over
        pass_action.depth = .{ .load_action = .CLEAR, .clear_value = 1 };
        sg.beginPass(.{ .action = pass_action, .swapchain = sglue.swapchain() });

        // 1. Countries and lakes, in their own colours.
        if (render.country_colors) {
            var bindings: sg.Bindings = .{};
            bindings.vertex_buffers[0] = mesh.vertices;
            bindings.index_buffer = mesh.indices;
            bindings.views[shd.VIEW_land_heights] = terrain.heights.view;
            bindings.views[shd.VIEW_land_highest_ground] = terrain.highest_ground.view;
            bindings.views[shd.VIEW_shape_heights] = terrain.heights.view;
            bindings.views[shd.VIEW_land_cursor_shape] = cursor_coverage;
            bindings.samplers[shd.SMP_shape_sampler] = r.map_sampler;
            bindings.samplers[shd.SMP_land_sampler] = r.map_sampler;
            bindings.samplers[shd.SMP_land_cursor_sampler] = r.cursor_sampler;
            var vs_params: shd.FillVsParams = .{
                .view_projection = view_projection,
                .relief_shape = .{ raise_scale, style.raised_relief_mip_level, 0, 0 },
            };
            var fs_params: shd.FillFsParams = .{
                .camera_position = camera_position,
                .look = look,
                .light = light,
                // Land below sea level is lowered by the land's own scale.
                .terrain = .{ raise_scale, raise_scale, style.raised_relief_mip_level, ambient },
                .heights_size = heights_size,
                .cursor_ray = cursor.ray,
                .cursor_plane = cursor.plane,
                .cursor_u = cursor.u,
                .cursor_v = cursor.v,
                .cursor_w = cursor.w,
                .tint = .{ 0, 0, 0, 0 },
            };
            sg.applyPipeline(r.fill_pipeline);
            sg.applyBindings(bindings);
            sg.applyUniforms(shd.UB_fill_vs_params, sg.asRange(&vs_params));
            sg.applyUniforms(shd.UB_fill_fs_params, sg.asRange(&fs_params));
            // The country that has been entered is not dimmed, and is
            // painted as its regions, each in its own colour (which fades
            // in from the country's). The regions' triangles take the
            // place of the country's: two meshes of the same ground would
            // each show through the other.
            const country = if (entered) |e| countryIn(mesh.world, e.code) else null;
            const region_indices: ?sg.Buffer = if (entered) |e| (if (regions.colors and country != null) e.regions.entered.?.indices else null) else null;
            const all = mesh.country_indices;
            if (region_indices != null) {
                // Every country's triangles but its own: what lies between its runs.
                var next = all.first;
                for (country.?.runs[0..country.?.count]) |own| {
                    if (own.first > next) sg.draw(next, own.first - next, 1);
                    next = own.first + own.count;
                }
                if (all.first + all.count > next) sg.draw(next, all.first + all.count - next, 1);
            } else {
                sg.draw(all.first, all.count, 1);
            }
            if (entered) |e| {
                fs_params.look = full_look;
                if (region_indices) |indices| {
                    var region_bindings = bindings;
                    region_bindings.vertex_buffers[0] = e.regions.vertices;
                    region_bindings.index_buffer = indices;
                    const from = country.?.color;
                    fs_params.tint = .{ from[0], from[1], from[2], 1 - e.amount };
                    sg.applyBindings(region_bindings);
                    sg.applyUniforms(shd.UB_fill_vs_params, sg.asRange(&vs_params));
                    sg.applyUniforms(shd.UB_fill_fs_params, sg.asRange(&fs_params));
                    sg.draw(0, e.regions.entered.?.num_indices, 1);
                    sg.applyBindings(bindings);
                } else if (country) |found| {
                    // The same triangles again, over the dimmed ones.
                    vs_params.relief_shape[2] = style.depth_nudge;
                    sg.applyUniforms(shd.UB_fill_vs_params, sg.asRange(&vs_params));
                    sg.applyUniforms(shd.UB_fill_fs_params, sg.asRange(&fs_params));
                    for (found.runs[0..found.count]) |own| sg.draw(own.first, own.count, 1);
                }
                fs_params.tint = .{ 0, 0, 0, 0 };
            }

            // Lakes lie on the land beneath them.
            fs_params.look = full_look;
            vs_params.relief_shape[2] = style.depth_nudge * 2;
            sg.applyUniforms(shd.UB_fill_vs_params, sg.asRange(&vs_params));
            sg.applyUniforms(shd.UB_fill_fs_params, sg.asRange(&fs_params));
            sg.draw(mesh.lake_indices.first, mesh.lake_indices.count, 1);
        }

        // 2. The sea and the sky.
        {
            const half_height = @tan(Camera.fov_y / 2);
            var graticule = style.graticule;
            graticule[3] *= narrow(render.grid);
            if (r.base_map != null) graticule[3] = 0; // map images bring their own
            // The seabed and sphere programs colour the sea in the same way,
            // from the same textures and parameters.
            var bindings: sg.Bindings = .{};
            bindings.views[shd.VIEW_base_map] = (r.base_map orelse r.blank_map).view;
            bindings.views[shd.VIEW_heights] = terrain.heights.view;
            bindings.views[shd.VIEW_highest_ground] = terrain.highest_ground.view;
            bindings.views[shd.VIEW_cursor_shape] = cursor_coverage;
            bindings.samplers[shd.SMP_map_sampler] = r.map_sampler;
            bindings.samplers[shd.SMP_cursor_sampler] = r.cursor_sampler;
            const params: shd.SphereParams = .{
                .camera_position = camera_position,
                .ray_right = math.toFloat4(math.scale(axes.right, half_height * aspect), 0),
                .ray_up = math.toFloat4(math.scale(axes.up, half_height), 0),
                .ray_forward = math.toFloat4(-axes.back, 0),
                .ocean_color = style.ocean,
                .sky_color = style.sky,
                .graticule_color = graticule,
                .options = .{ if (r.base_map != null) 1 else 0, style.graticule_spacing_deg, 0, 0 },
                .look = full_look,
                .light = light,
                // The sea floor is part of the one surface that is lit: it
                // is shaded by its own slopes, casts shadows and lies in
                // the land's. With the floor switched off, the sea is a
                // level sheet that the land's shadows fall on.
                .terrain = .{ raise_scale, sink_scale, if (sea_mesh) sea_mesh_level else style.raised_relief_mip_level, ambient },
                .heights_size = heights_size,
                .cursor_ray = cursor.ray,
                .cursor_plane = cursor.plane,
                .cursor_u = cursor.u,
                .cursor_v = cursor.v,
                .cursor_w = cursor.w,
            };

            if (sea_mesh) {
                var mesh_bindings = bindings;
                mesh_bindings.vertex_buffers[0] = r.seabed_vertices;
                mesh_bindings.index_buffer = r.seabed_indices;
                mesh_bindings.views[shd.VIEW_seabed_heights] = terrain.heights.view;
                mesh_bindings.samplers[shd.SMP_seabed_sampler] = r.map_sampler;
                const vs_params: shd.SeabedVsParams = .{
                    .view_projection = view_projection,
                    .shape = .{ sink_scale, sea_mesh_level, style.sea_mesh_drop_m / 65535.0, 0 },
                };
                sg.applyPipeline(r.seabed_pipeline);
                sg.applyBindings(mesh_bindings);
                sg.applyUniforms(shd.UB_sphere_params, sg.asRange(&params));
                sg.applyUniforms(shd.UB_seabed_vs_params, sg.asRange(&vs_params));
                sg.draw(0, r.seabed_num_indices, 1);
            }

            bindings.vertex_buffers[0] = r.screen_triangle;
            sg.applyPipeline(r.sphere_pipeline);
            sg.applyBindings(bindings);
            sg.applyUniforms(shd.UB_sphere_params, sg.asRange(&params));
            sg.draw(0, 3, 1);
        }

        // 3. Borders and coastlines.
        if (render.borders and mesh.num_lines > 0) {
            var bindings: sg.Bindings = .{};
            bindings.vertex_buffers[0] = r.line_quad;
            bindings.vertex_buffers[1] = mesh.lines;
            bindings.views[shd.VIEW_line_heights] = terrain.heights.view;
            bindings.samplers[shd.SMP_line_sampler] = r.map_sampler;
            const half_width = narrow(render.border_width) * frame.dpi_scale / 2;
            var params: shd.LineVsParams = .{
                .view_projection = view_projection,
                .camera_position = camera_position,
                .viewport = viewport,
                .relief_shape = .{ raise_scale, style.raised_relief_mip_level, style.depth_nudge * 3, 0 },
                // In the order of `LineStyle`.
                .colors = .{
                    dimmed(style.coast, full_brightness),
                    dimmed(style.border, brightness),
                    dimmed(style.lake_shore, full_brightness),
                    dimmed(style.region_border, brightness),
                },
                .half_widths = .{
                    .{ style.coast_width * half_width, 0, 0, 0 },
                    .{ style.border_width * half_width, 0, 0, 0 },
                    .{ style.lake_shore_width * half_width, 0, 0, 0 },
                    .{ style.region_border_width * half_width, 0, 0, 0 },
                },
            };
            sg.applyPipeline(r.line_pipeline);
            sg.applyBindings(bindings);
            sg.applyUniforms(shd.UB_line_vs_params, sg.asRange(&params));
            sg.draw(0, 4, mesh.num_lines);

            // The borders between the regions of the country that has been
            // entered, undimmed.
            if (entered) |e| if (regions.borders) if (e.regions.entered.?.lines) |lines| {
                bindings.vertex_buffers[1] = lines;
                var color = dimmed(style.region_border, full_brightness);
                color[3] *= narrow(regions.border_strength) * e.amount;
                params.colors[@intFromEnum(LineStyle.region_border)] = color;
                sg.applyBindings(bindings);
                sg.applyUniforms(shd.UB_line_vs_params, sg.asRange(&params));
                sg.draw(0, 4, e.regions.entered.?.num_lines);
            };
        }

        // 4. Country names. Normally they lie on a smoothed version of the
        // terrain and are drawn over everything, so that no hill cuts into
        // a glyph. Draped, they lie on the terrain itself (their triangles
        // are then as small as the land's) and it can hide them.
        if (frame.name_atlas) |atlas| if (r.label_vertices) |label_vertices| {
            const names = frame.settings.names;
            var bindings: sg.Bindings = .{};
            bindings.vertex_buffers[0] = label_vertices;
            bindings.views[shd.VIEW_label_heights] = terrain.heights.view;
            bindings.samplers[shd.SMP_label_heights_sampler] = r.map_sampler;
            bindings.views[shd.VIEW_label_atlas] = atlas.view;
            bindings.samplers[shd.SMP_label_sampler] = r.label_sampler;
            const pixels_per_radian = frame.height / @as(f32, @floatCast(2 * @tan(Camera.fov_y / 2)));
            const smallest = narrow(names.smallest) * frame.dpi_scale;
            // The entered country's own name gives way only to names.
            const ghosted: f32 = if (regions.names) narrow(regions.country_name_opacity) else 1;
            var vs_params: shd.LabelVsParams = .{
                .view_projection = view_projection,
                .camera_position = camera_position,
                .relief_shape = if (names.drape)
                    .{ raise_scale, style.raised_relief_mip_level, style.name_depth_nudge, 0 }
                else
                    .{ raise_scale, style.name_relief_mip_level, 0, 0 },
                .sizes = .{ pixels_per_radian, smallest, style.name_tallest_on_screen * frame.height, narrow(names.strength) },
                .entered = if (entered) |e| .{ e.name_owner, e.largest_region_name, e.amount, 0 } else .{ -1, 0, 0, 0 },
                .ghost = .{ smallest, smallest * style.name_ghost_range, ghosted, narrow(regions.other_land_brightness) },
            };
            const plain = style.name_halo;
            var fs_params: shd.LabelFsParams = .{
                .eye = camera_position,
                .halo = .{ narrow(names.halo), style.name_halo_lightening, 1, 0 },
                // Where the countries are not painted, a halo of their
                // colours would make no sense.
                .plain_halo = .{ plain[0], plain[1], plain[2], if (render.country_colors) 0 else 1 },
                .look = look,
            };
            sg.applyPipeline(if (names.drape) r.draped_label_pipeline else r.label_pipeline);
            sg.applyBindings(bindings);
            sg.applyUniforms(shd.UB_label_vs_params, sg.asRange(&vs_params));
            // All the halos, then all the glyphs over them.
            if (names.halo > 0) {
                sg.applyUniforms(shd.UB_label_fs_params, sg.asRange(&fs_params));
                sg.draw(0, r.num_label_vertices, 1);
            }
            fs_params.halo[2] = 0;
            sg.applyUniforms(shd.UB_label_fs_params, sg.asRange(&fs_params));
            sg.draw(0, r.num_label_vertices, 1);

            // The names of the entered country's regions, over the
            // countries' names and undimmed.
            if (entered) |e| if (regions.names) {
                vs_params.entered = .{ -1, 0, 0, 0 };
                vs_params.sizes[3] = narrow(names.strength) * e.amount;
                fs_params.look = full_look;
                for ([_]f32{ 1, 0 }) |halo_turn| {
                    if (halo_turn == 1 and names.halo <= 0) continue;
                    fs_params.halo[2] = halo_turn;
                    for (r.region_labels.items) |chunk| {
                        bindings.vertex_buffers[0] = chunk.vertices;
                        sg.applyBindings(bindings);
                        sg.applyUniforms(shd.UB_label_vs_params, sg.asRange(&vs_params));
                        sg.applyUniforms(shd.UB_label_fs_params, sg.asRange(&fs_params));
                        sg.draw(0, chunk.count, 1);
                    }
                }
            };
        };

        // 5. The cursor, if it is one the app draws: over the globe and
        // its names, under the menu.
        if (r.cursor) |drawn| if (drawn.picture) |picture| if (frame.pointer) |pointer| {
            var bindings: sg.Bindings = .{};
            bindings.vertex_buffers[0] = r.line_quad;
            bindings.views[shd.VIEW_sprite_picture] = picture.view;
            bindings.samplers[shd.SMP_sprite_sampler] = r.sprite_sampler;
            const side: f32 = @floatFromInt(picture.width);
            const params: shd.SpriteVsParams = .{
                .viewport = viewport,
                .area = .{ @floor(pointer[0]) - drawn.hot_spot[0], @floor(pointer[1]) - drawn.hot_spot[1], side, side },
            };
            sg.applyPipeline(r.sprite_pipeline);
            sg.applyBindings(bindings);
            sg.applyUniforms(shd.UB_sprite_vs_params, sg.asRange(&params));
            sg.draw(0, 4, 1);
        };

        // 6. The canvas, one layer (clip rectangle) at a time.
        const vertices = frame.canvas.vertices.items[0..@min(frame.canvas.vertices.items.len, max_canvas_vertices)];
        if (vertices.len > 0) {
            sg.writeBufferTransient(.{ .src = .{ .data = sg.asRange(vertices) }, .dst = .{ .buffer = r.canvas_vertices } });
            var bindings: sg.Bindings = .{};
            bindings.vertex_buffers[0] = r.canvas_vertices;
            bindings.views[shd.VIEW_font_atlas] = frame.font.view;
            bindings.samplers[shd.SMP_font_sampler] = r.font_sampler;
            const params: shd.TextVsParams = .{ .viewport = viewport };
            sg.applyPipeline(r.canvas_pipeline);
            sg.applyBindings(bindings);
            sg.applyUniforms(shd.UB_text_vs_params, sg.asRange(&params));

            const layers = frame.canvas.layers.items;
            for (layers, 0..) |layer, i| {
                const end: u32 = if (i + 1 < layers.len) layers[i + 1].first_vertex else @intCast(vertices.len);
                if (end <= layer.first_vertex or end > vertices.len) continue;
                const clip = layer.clip orelse canvas_zig.Rect{ .w = frame.width, .h = frame.height };
                sg.applyScissorRectf(clip.x, clip.y, clip.w, clip.h, true);
                sg.draw(layer.first_vertex, end - layer.first_vertex, 1);
            }
        }

        sg.endPass();
        sg.commit();
    }
};

/// The settings file keeps numbers as f64; the GPU works with f32.
fn narrow(value: f64) f32 {
    return @floatCast(value);
}

/// A line colour at the globe's brightness.
fn dimmed(color: style.Color, brightness: f32) style.Color {
    return .{ color[0] * brightness, color[1] * brightness, color[2] * brightness, color[3] };
}
