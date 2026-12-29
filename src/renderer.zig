//! Everything that talks to the GPU.
//!
//! A frame is drawn in this order:
//!   1. country fills, then lake fills
//!   2. the sea: its sunken floor, a mesh, or its level surface when the
//!      floor is switched off; and the sky. An optional base map image is
//!      painted on either
//!      (the graticule is part of 1 and 2: see graticule.zig)
//!   3. borders and coastlines
//!   4. country names
//!   5. the cursor's model, if the app draws the cursor
//!   6. the canvas: name tag and settings menu
//!
//! Before all that, in a pass of its own, the cursor is drawn as the lamp
//! sees it into the shadow map that the land and sea read its shadow from.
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
const cursor_model = @import("cursor_model.zig");
const graticule_zig = @import("graticule.zig");
const heights_file = @import("heights_file.zig");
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
/// Appends a line for each edge of a feature's rings: in the style
/// `alone` (none, if null) where the edge is the feature's only, and in
/// the style `shared` where a neighbour has it too. A shared edge is in
/// both features' rings; only the primary copy is taken.
fn appendEdges(gpa: Allocator, lines: *std.ArrayList(LineInstance), world: wf.World, feature: wf.Feature, alone: ?LineStyle, shared: LineStyle) !void {
    for (world.rings[feature.first_ring..][0..feature.num_rings]) |ring| {
        const points = world.points[ring.first_point..][0..ring.num_points];
        const flags = world.edge_flags[ring.first_point..][0..ring.num_points];
        for (points, flags, 0..) |point, edge, i| {
            if (!edge.real or (edge.shared and !edge.primary)) continue;
            const line_style = if (edge.shared) shared else alone orelse continue;
            const next = points[(i + 1) % points.len];
            try lines.append(gpa, .{
                .start = math.toFloat3(wf.lonLatToUnit(point.lon, point.lat)),
                .end = math.toFloat3(wf.lonLatToUnit(next.lon, next.lat)),
                .style = @floatFromInt(@intFromEnum(line_style)),
            });
        }
    }
}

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
            const lake = feature.kind == .lake;
            try appendEdges(gpa, &lines, world, feature, if (lake) .lake_shore else .coast, if (lake) .lake_shore else .border);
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
            if (std.mem.eql(u8, &feature.code, &wanted)) try appendEdges(gpa, &lines, world, feature, null, .region_border);
        }

        var entered: OfCountry = .{ .num_indices = @intCast(indices.items.len), .num_lines = @intCast(lines.items.len) };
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
    /// The mouse cursor, while it points at the globe.
    cursor: ?Cursor = null,
    /// The camera's motion while the frame was exposed, for a frame with
    /// motion blur. The cursor and the canvas are sharp.
    motion: ?Motion = null,
};

/// A camera's motion during a frame's exposure, which ends at the frame's
/// own camera.
pub const Motion = struct {
    /// The camera when the shutter opened.
    opened: Camera,
    /// How far its longitude went from there, in radians: the globe may
    /// turn more than half-way round in one exposure.
    turned: f64,
};

/// What the globe is drawn into for a frame with motion blur, in place of
/// the window: made when the motion begins and released when it is over.
const MotionTargets = struct {
    size: [2]i32,
    images: [3]sg.Image,
    views: [4]sg.View,
    /// The globe is drawn into `scene` and read from `picture`.
    scene: sg.Attachments,
    picture: sg.View,

    fn make(size: [2]i32) MotionTargets {
        // As the window is, which is what the pipelines are made for.
        const window = sg.queryDesc().environment.defaults;
        const multisampled = window.sample_count > 1;
        const color = sg.makeImage(.{ .usage = .{ .color_attachment = true }, .width = size[0], .height = size[1], .pixel_format = window.color_format, .sample_count = window.sample_count });
        const depth = sg.makeImage(.{ .usage = .{ .depth_stencil_attachment = true }, .width = size[0], .height = size[1], .pixel_format = window.depth_format, .sample_count = window.sample_count });
        const resolved: sg.Image = if (multisampled) sg.makeImage(.{ .usage = .{ .resolve_attachment = true }, .width = size[0], .height = size[1], .pixel_format = window.color_format, .sample_count = 1 }) else .{};

        var targets: MotionTargets = .{
            .size = size,
            .images = .{ color, depth, resolved },
            .views = .{
                sg.makeView(.{ .color_attachment = .{ .image = color } }),
                sg.makeView(.{ .depth_stencil_attachment = .{ .image = depth } }),
                if (multisampled) sg.makeView(.{ .resolve_attachment = .{ .image = resolved } }) else .{},
                sg.makeView(.{ .texture = .{ .image = if (multisampled) resolved else color } }),
            },
            .scene = .{},
            .picture = undefined,
        };
        targets.scene.colors[0] = targets.views[0];
        targets.scene.depth_stencil = targets.views[1];
        targets.scene.resolves[0] = targets.views[2];
        targets.picture = targets.views[3];
        return targets;
    }

    fn deinit(targets: MotionTargets) void {
        for (targets.views) |view| sg.destroyView(view);
        for (targets.images) |image| sg.destroyImage(image);
    }
};

/// The mouse cursor as a frame draws it: a model standing on the map
/// (cursor_model.zig).
pub const Cursor = struct {
    /// The hot spot in framebuffer pixels from the top-left corner.
    pointer: [2]f32,
    /// Cursor space there, which the model is built in.
    space: cursor_model.Space,
    /// The model's triangles, `model_count` vertices of them; any after
    /// those are the map's surface where the model is sunk in it (the
    /// water about the boat's hull): an occluder, drawn to the depth
    /// buffer alone, which hides what of the model is under the map.
    vertices: []const cursor_model.Vertex,
    model_count: usize,
    /// The direction, in cursor space, in which the model is tall: its
    /// shadow is that of the model stretched this way ("Shadow
    /// exaggeration").
    tall: math.Vec3,
    /// The oblique projection the model is drawn by.
    oblique: cursor_model.Oblique = .{},
    /// False for the system's own cursor, which the system draws: its
    /// model only casts the shadow.
    drawn: bool,
};

/// The cursor's shadow as the shaders are given it; see cursor_light() in
/// shaders.glsl for each member. All zero while it casts no shadow.
const CursorShadow = struct {
    ray: [4]f32 = @splat(0),
    ground: [4]f32 = @splat(0),
    u: [4]f32 = @splat(0),
    v: [4]f32 = @splat(0),
    w: [4]f32 = @splat(0),
    x: [4]f32 = @splat(0),
    y: [4]f32 = @splat(0),
};

/// The side of the cursor's shadow map, in pixels; matches
/// CURSOR_SHADOW_MAP_SIZE in shaders.glsl. The map holds the cursor as
/// the lamp sees it, stretched by "Shadow height exaggeration", so a
/// large cursor's shadow is many pixels of the screen to one of the map,
/// and no sharper than that. At this size (4 MB) a cursor of size 4 has
/// more of the map's pixels than of the screen's.
const shadow_map_size = 1024;
/// Match CURSOR_SHADOW_SOFTNESS and SHADOW_NARROWEST in shaders.glsl.
const cursor_shadow_softness = 0.03;
const shadow_narrowest = 0.015;
/// How much higher than the ground the cursor must be to shade it, in
/// pixels: the shadow map's heights are only so exact. The map holds
/// 32-bit floats to keep this small. With 16-bit ones a height of some
/// hundreds of pixels is exact to half a pixel, and the bias that hid
/// that left a lit strip of water along a hull.
const shadow_bias = 0.1;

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
    cursor_pipeline: sg.Pipeline,
    cursor_surface_pipeline: sg.Pipeline,
    cursor_shadow_pipeline: sg.Pipeline,
    /// Motion blur (`Frame.motion`).
    motion_blur_pipeline: sg.Pipeline,
    motion_sampler: sg.Sampler,
    motion_targets: ?MotionTargets = null,

    screen_triangle: sg.Buffer,
    line_quad: sg.Buffer,
    canvas_vertices: sg.Buffer,
    /// The cursor's model, written anew each frame.
    cursor_vertices: sg.Buffer,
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
    /// The satellite picture, once any of it is loaded: the globe's cover
    /// when the settings ask for the satellite map.
    satellite: ?texture.Texture = null,
    /// The tiles of the satellite picture at its full size, where there
    /// are any (satellite_tiles.zig).
    satellite_tiles: ?texture.TileArray = null,
    /// The tiles of the height map at its full size, likewise.
    height_tiles: ?texture.TileArray = null,
    /// What stands in for either where there are none.
    blank_tiles: texture.Texture,
    tile_sampler: sg.Sampler,
    /// The height map: land heights and sea depths, which shape the globe
    /// and light it, and the highest ground round about each place, which
    /// lets cast shadows be found quickly. Null until it has loaded.
    terrain: ?texture.HeightTextures = null,
    /// The texture of the cursor's model: a flag, or the system cursor's
    /// silhouette in its alpha channel. See `setCursorPicture`.
    cursor_picture: ?texture.Texture = null,
    cursor_sampler: sg.Sampler,
    /// The cursor as the lamp sees it; see cursor_light() in shaders.glsl.
    shadow_map: struct {
        /// For drawing into it, and for reading it.
        target: sg.View,
        view: sg.View,
    },
    shadow_sampler: sg.Sampler,

    // Enough for the city names with their halos.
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

        // Thin parts of the model (cloth, paper) are seen from both sides,
        // so nothing is culled. A flag that is not a rectangle (Nepal's)
        // is cut out by its texture's alpha.
        const Vertex = cursor_model.Vertex;
        var cursor: sg.PipelineDesc = .{
            .shader = sg.makeShader(shd.cursorShaderDesc(sg.queryBackend())),
            .alpha_to_coverage_enabled = true,
        };
        cursor.layout.buffers[0].stride = @sizeOf(Vertex);
        cursor.layout.attrs[shd.ATTR_cursor_position] = .{ .format = .FLOAT3, .offset = @offsetOf(Vertex, "position") };
        cursor.layout.attrs[shd.ATTR_cursor_normal] = .{ .format = .FLOAT3, .offset = @offsetOf(Vertex, "normal") };
        cursor.layout.attrs[shd.ATTR_cursor_texcoord0] = .{ .format = .FLOAT2, .offset = @offsetOf(Vertex, "uv") };
        cursor.layout.attrs[shd.ATTR_cursor_color0] = .{ .format = .UBYTE4N, .offset = @offsetOf(Vertex, "color") };
        cursor.depth = .{ .compare = .LESS_EQUAL, .write_enabled = true };
        // The map's surface about a model sunk in it: depth alone.
        var cursor_surface = cursor;
        cursor_surface.alpha_to_coverage_enabled = false;
        cursor_surface.colors[0].write_mask = .NONE;

        // The shadow map keeps, of everything drawn to one of its pixels,
        // the greatest: the most covered and the highest.
        var cursor_shadow: sg.PipelineDesc = .{
            .shader = sg.makeShader(shd.cursorShadowShaderDesc(sg.queryBackend())),
            .sample_count = 1,
        };
        cursor_shadow.layout.buffers[0].stride = @sizeOf(Vertex);
        cursor_shadow.layout.attrs[shd.ATTR_cursor_shadow_position] = .{ .format = .FLOAT3, .offset = @offsetOf(Vertex, "position") };
        cursor_shadow.layout.attrs[shd.ATTR_cursor_shadow_texcoord0] = .{ .format = .FLOAT2, .offset = @offsetOf(Vertex, "uv") };
        cursor_shadow.layout.attrs[shd.ATTR_cursor_shadow_color0] = .{ .format = .UBYTE4N, .offset = @offsetOf(Vertex, "color") };
        cursor_shadow.depth.pixel_format = .NONE;
        cursor_shadow.colors[0] = .{
            .pixel_format = .RG32F,
            .blend = .{
                .enabled = true,
                .src_factor_rgb = .ONE,
                .dst_factor_rgb = .ONE,
                .op_rgb = .MAX,
                .src_factor_alpha = .ONE,
                .dst_factor_alpha = .ONE,
                .op_alpha = .MAX,
            },
        };
        var motion_blur: sg.PipelineDesc = .{ .shader = sg.makeShader(shd.motionBlurShaderDesc(sg.queryBackend())) };
        motion_blur.layout.attrs[shd.ATTR_motion_blur_position].format = .FLOAT2;

        const shadow_image = sg.makeImage(.{
            .usage = .{ .color_attachment = true },
            .width = shadow_map_size,
            .height = shadow_map_size,
            .pixel_format = .RG32F,
            .sample_count = 1,
        });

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
            .cursor_pipeline = sg.makePipeline(cursor),
            .cursor_surface_pipeline = sg.makePipeline(cursor_surface),
            .cursor_shadow_pipeline = sg.makePipeline(cursor_shadow),
            .motion_blur_pipeline = sg.makePipeline(motion_blur),
            .motion_sampler = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE }),
            .cursor_vertices = sg.makeBuffer(.{
                .usage = .{ .vertex_buffer = true, .write_transient = true },
                .size = cursor_model.Mesh.most_vertices * @sizeOf(Vertex),
            }),
            .shadow_map = .{
                .target = sg.makeView(.{ .color_attachment = .{ .image = shadow_image } }),
                .view = sg.makeView(.{ .texture = .{ .image = shadow_image } }),
            },
            .shadow_sampler = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE }),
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
            .blank_tiles = texture.blankArray(),
            .tile_sampler = sg.makeSampler(.{
                .min_filter = .LINEAR,
                .mag_filter = .LINEAR,
                .mipmap_filter = .LINEAR,
                .wrap_u = .CLAMP_TO_EDGE,
                .wrap_v = .CLAMP_TO_EDGE,
                .max_anisotropy = 16,
            }),
            .cursor_sampler = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .mipmap_filter = .LINEAR, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE }),
        };
    }

    /// Replaces the texture of the cursor's model: `rgba` has straight
    /// alpha and is `size` pixels; null for a model that has no texture.
    pub fn setCursorPicture(r: *Renderer, gpa: Allocator, rgba: ?[]const u8, size: [2]u32) !void {
        if (r.cursor_picture) |old| old.deinit();
        r.cursor_picture = null;
        if (rgba) |pixels| r.cursor_picture = try texture.fromPixels(gpa, pixels, size, .rgba);
    }

    /// Draws the first `count` vertices of the cursor's model into the
    /// shadow map, as the lamp sees them, and says where the map lies.
    /// `sink_scale` is how far the sea floor is sunk (the sphere
    /// program's terrain.y). Not to be called inside a pass.
    fn castCursorShadow(r: *const Renderer, frame: Frame, cursor: Cursor, count: u32, sink_scale: f32) CursorShadow {
        const space = cursor.space;
        const light = space.light;
        // Where the lamp has set there is no beam to stand in.
        const elevation = math.dot(light, space.up);
        if (elevation < 0.02 or count == 0) return .{};

        // The map's axes, at right angles to the lamp's rays: `along` is
        // the way the model is tall, as the lamp sees it. Stretching the
        // model that way then lengthens only one side of the map, and what
        // is thin across it (a pole) is as many of the map's pixels wide
        // as before.
        const taller = std.math.clamp(frame.settings.cursor.shadow_height, 1, 100);
        var along = cursor.tall - math.scale(light, math.dot(cursor.tall, light));
        if (math.length(along) < 1e-3) {
            const other: math.Vec3 = if (@abs(light[1]) < 0.9) .{ 0, 1, 0 } else .{ 1, 0, 0 };
            along = other - math.scale(light, math.dot(other, light));
        }
        along = math.normalize(along);
        const across = math.cross(along, light);

        // The box that holds the stretched model, in those axes, and how
        // high the model as drawn stands off the map.
        var low: math.Vec3 = @splat(std.math.inf(f64));
        var high: math.Vec3 = @splat(-std.math.inf(f64));
        var tallest: f64 = 0;
        for (cursor.vertices[0..count]) |vertex| {
            const drawn: math.Vec3 = .{ vertex.position[0], vertex.position[1], vertex.position[2] };
            tallest = @max(tallest, math.dot(drawn, space.up));
            const stretched = drawn + math.scale(cursor.tall, (taller - 1) * math.dot(cursor.tall, drawn));
            const seen: math.Vec3 = .{ math.dot(stretched, across), math.dot(stretched, along), math.dot(stretched, light) };
            low = @min(low, seen);
            high = @max(high, seen);
        }
        const centre = math.scale(low + high, 0.5);
        const half = math.scale(high - low, 0.5);

        // The penumbra is widest for the ground furthest below the model's
        // top along the lamp's ray. It is kept as narrow as the shadow of
        // the model as drawn has it, not widened by the exaggeration: a
        // pole's shadow would otherwise fade out long before it reached
        // its flag's.
        const soft = @max(cursor_shadow_softness * elevation, shadow_narrowest);
        const widest = @max(@min(soft * tallest / elevation, 0.5 * @max(half[0], half[1])), 1);
        // The map has that much room around the model for the penumbra.
        const extent = [2]f64{ half[0] + widest + 1, half[1] + widest + 1 };
        const u_axis = math.scale(across, 0.5 / extent[0]);
        const v_axis = math.scale(along, 0.5 / extent[1]);
        const u_offset = narrow(0.5 - 0.5 * centre[0] / extent[0]);
        const v_offset = narrow(0.5 - 0.5 * centre[1] / extent[1]);
        // Heights are kept above zero, which is what an empty pixel holds.
        const height_offset = narrow(1 - low[2]);

        var action: sg.PassAction = .{};
        action.colors[0] = .{ .load_action = .CLEAR, .clear_value = .{ .r = 0, .g = 0, .b = 0, .a = 0 } };
        var attachments: sg.Attachments = .{};
        attachments.colors[0] = r.shadow_map.target;
        sg.beginPass(.{ .action = action, .attachments = attachments });
        var bindings: sg.Bindings = .{};
        bindings.vertex_buffers[0] = r.cursor_vertices;
        bindings.views[shd.VIEW_caster_picture] = (r.cursor_picture orelse r.blank_map).view;
        bindings.samplers[shd.SMP_caster_sampler] = r.cursor_sampler;
        sg.applyPipeline(r.cursor_shadow_pipeline);
        sg.applyBindings(bindings);
        const params: shd.CursorShadowVsParams = .{
            .across = math.toFloat4(u_axis, u_offset),
            .along = math.toFloat4(v_axis, v_offset),
            .toward = math.toFloat4(light, height_offset),
            .taller = math.toFloat4(cursor.tall, narrow(taller - 1)),
            .target = .{ if (sg.queryFeatures().origin_top_left) -1 else 1, 0, 0, 0 },
        };
        sg.applyUniforms(shd.UB_cursor_shadow_vs_params, sg.asRange(&params));
        sg.draw(0, count, 1);
        sg.endPass();

        // The land and sea look the map up by a point's offset from the
        // tip in the world's axes.
        return .{
            .ray = math.toFloat4(-space.z, narrow(2 * @tan(Camera.fov_y / 2) / frame.height)),
            .ground = .{ sink_scale, narrow(1 / taller), narrow(widest), shadow_bias },
            .u = math.toFloat4(space.toWorld(u_axis), u_offset),
            .v = math.toFloat4(space.toWorld(v_axis), v_offset),
            .w = math.toFloat4(space.toWorld(light), height_offset),
            // gl_FragCoord's y runs down the screen where the first row
            // of a texture is its top.
            .x = math.toFloat4(space.x, cursor.pointer[0] + 0.5),
            .y = if (sg.queryFeatures().origin_top_left)
                math.toFloat4(-space.y, cursor.pointer[1] + 0.5)
            else
                math.toFloat4(space.y, narrow(frame.height) - cursor.pointer[1] - 0.5),
        };
    }

    /// Replaces the base map image wrapped around the globe.
    pub fn setBaseMap(r: *Renderer, new_map: ?texture.Texture) void {
        if (r.base_map) |old| old.deinit();
        r.base_map = new_map;
    }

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

    /// Replaces the country names with new triangles (from labels.zig).
    pub fn setLabels(r: *Renderer, vertices: []const labels.Vertex) void {
        if (r.label_vertices) |old| sg.destroyBuffer(old);
        r.label_vertices = if (vertices.len > 0) sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true }, .data = sg.asRange(vertices) }) else null;
        r.num_label_vertices = @intCast(vertices.len);
    }

    pub fn draw(r: *Renderer, frame: Frame) void {
        const camera = frame.camera;
        const mesh = frame.mesh;
        const render = frame.settings.render;
        // The satellite map is its picture in place of the countries'
        // colours, and of a map picture of the user's.
        const satellite = render.political < 1 and r.satellite != null;
        const picture = if (satellite) r.satellite else r.base_map;
        // A map picture of the user's takes the countries' colours' place.
        // Whether the countries' polygons are drawn. Over the satellite
        // picture their colours are a wash, and the land is still theirs to
        // dim and to divide into regions; a map picture has its own.
        const land_painted = r.base_map == null or satellite;
        const tiles = if (satellite) r.satellite_tiles else null;
        // See picture_color() in shaders.glsl.
        const tile_grid: [3]f32 = if (tiles) |t| .{
            @floatFromInt(t.grid[0]),
            @as(f32, @floatFromInt(t.gutter)) / @as(f32, @floatFromInt(t.tiles.width)),
            @floatFromInt(r.satellite.?.width),
        } else .{ 0, 0, 0 };
        const picture_share: f32 = if (satellite) narrow(1 - std.math.clamp(render.political, 0, 1)) else 0;
        const aspect = frame.width / frame.height;
        const axes = camera.axes();
        const view_projection = camera.viewProjection(aspect);
        const camera_position = math.toFloat4(camera.position(), 1);
        const viewport = [4]f32{ frame.width, frame.height, 0, 0 };
        // With a country entered, the land of every other country is
        // dimmed and greyed (`look`). The entered country, the sea and
        // the lakes keep the globe's brightness and colour (`full_look`).
        const regions = frame.settings.regions;
        const entered: ?Entered = if (frame.entered) |e| (if (e.amount > 0) e else null) else null;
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
        // Levels of the height map are counted from the texture's own
        // level 0, which is not the map's while its fine levels are still
        // being read.
        const missing_levels: f32 = @floatFromInt(terrain.missing_levels);
        const highest_first_level = @max(heights_file.coarse_level - missing_levels, 0);
        const relief_level = @max(style.raised_relief_mip_level - missing_levels, 0);
        const heights_tiles: [4]f32 = if (r.height_tiles) |t| .{
            @floatFromInt(t.grid[0]),
            @as(f32, @floatFromInt(t.gutter)) / @as(f32, @floatFromInt(t.tiles.width)),
            @floatFromInt(t.grid[0] * (t.tiles.width - 2 * t.gutter)),
            @floatFromInt(t.tiles.width),
        } else .{ 0, 0, 0, 0 };
        const heights_size = [4]f32{ @floatFromInt(terrain.heights.width), @floatFromInt(terrain.heights.height), if (lit) 1 else 0, highest_first_level };
        const ambient = narrow(@max(render.ambient_light, 0));
        // The lamp's place is kept in the camera's axes (lamp.zig), so it
        // stays put on the screen while the globe turns under it. The
        // shaders want it in the world's.
        const light = math.toFloat4(axes.toWorld(lamp_zig.position(render.lamp_direction, render.lamp_height)), 0);
        // The lamp's light: its colour times its strength.
        const lamp_color = math.toFloat4(math.scale(render.lamp_color orelse .{ 1, 1, 1 }, @max(render.lamp_light, 0)), 0);
        // The overhead light comes from the top of the screen.
        const room_up = math.toFloat4(axes.up, narrow(@max(render.overhead_light, 0)));
        // The highlight of the globe's varnish, and the ground's roughness
        // where it has been made; see terrain_light() in shaders.glsl.
        const units_per_radius: f32 = if (terrain.slope_variance != null) style.earth_radius_m / 65535.0 else 0;
        const varnish = [4]f32{ narrow(@max(render.specular_strength, 0)), narrow(@max(render.specular_exponent, 1)), units_per_radius, highest_first_level };
        // "Relief generalisation" is the size on the screen, in pixels of
        // the heights at the level the screen calls for, of the relief
        // that is lit as roughness: the shaders want it in levels.
        const relief = [4]f32{ @log2(narrow(std.math.clamp(render.relief_generalisation, 1, 64))), 0, 0, 0 };
        // The varnish is the printed map's. The picture from space is of
        // the Earth itself, where water mirrors the light and land does
        // not: the land loses the highlight as far as it is the picture's.
        const land_varnish = [4]f32{ varnish[0] * (1 - picture_share), varnish[1], varnish[2], varnish[3] };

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

        // The cursor's model is uploaded once, for the shadow map's pass
        // and this one. Its shadow is the lamp's, so it has one only while
        // the lamp lights the terrain.
        var cursor_vertex_count: u32 = 0;
        var cursor_surface_count: u32 = 0;
        var cursor: CursorShadow = .{};
        if (frame.cursor) |model| {
            const whole_triangles = @min(model.vertices.len, cursor_model.Mesh.most_vertices) / 3 * 3;
            const model_triangles = @min(model.model_count, whole_triangles) / 3 * 3;
            if (model_triangles > 0 and (model.drawn or (lit and frame.settings.cursor.shadow))) {
                cursor_vertex_count = @intCast(model_triangles);
                cursor_surface_count = @intCast(whole_triangles - model_triangles);
                sg.writeBufferTransient(.{ .src = .{ .data = sg.asRange(model.vertices[0..whole_triangles]) }, .dst = .{ .buffer = r.cursor_vertices } });
                if (lit and frame.settings.cursor.shadow) cursor = r.castCursorShadow(frame, model, cursor_vertex_count, sink_scale);
            }
        }
        const cursor_shadow_map = r.shadow_map.view;
        // The mesh's vertices read the level of the heights whose pixels
        // are as far apart as they are.
        const sea_mesh_level = @log2(@max(style.sea_mesh_cell_deg / 360 * heights_size[0], 1));

        // The graticule is laid over the land by the fill program and over
        // the sea by the seabed and sphere programs (graticule.zig), in
        // one look: it is not dimmed with the land beside an entered
        // country. Map pictures bring their own, so one hides it.
        const graticule_settings = frame.settings.graticule;
        const half_height = @tan(Camera.fov_y / 2);
        const degrees_per_pixel = std.math.radiansToDegrees(2 * half_height * camera.altitude() / @as(f64, frame.height));
        const graticule = graticule_zig.parameters(graticule_settings, narrow(degrees_per_pixel), frame.dpi_scale);
        var graticule_over_water = graticule_zig.colors(graticule_settings, false);
        var graticule_over_land = graticule_zig.colors(graticule_settings, true);
        graticule_over_water.lines[3] *= @floatFromInt(@intFromBool(land_painted));
        graticule_over_land.lines[3] *= @floatFromInt(@intFromBool(land_painted));

        var pass_action: sg.PassAction = .{};
        pass_action.colors[0].load_action = .DONTCARE; // the sphere program covers every pixel left over
        pass_action.depth = .{ .load_action = .CLEAR, .clear_value = 1 };
        // With motion blur the globe is drawn apart, and the window gets
        // the blur of that.
        const size: [2]i32 = .{ @intFromFloat(frame.width), @intFromFloat(frame.height) };
        if (r.motion_targets) |targets| if (frame.motion == null or !std.meta.eql(targets.size, size)) {
            targets.deinit();
            r.motion_targets = null;
        };
        if (frame.motion != null and r.motion_targets == null) r.motion_targets = .make(size);
        if (r.motion_targets) |targets| {
            sg.beginPass(.{ .action = pass_action, .attachments = targets.scene });
        } else {
            sg.beginPass(.{ .action = pass_action, .swapchain = sglue.swapchain() });
        }

        // 1. Countries and lakes, in their own colours.
        if (land_painted) {
            var bindings: sg.Bindings = .{};
            bindings.vertex_buffers[0] = mesh.vertices;
            bindings.index_buffer = mesh.indices;
            bindings.views[shd.VIEW_land_heights] = terrain.heights.view;
            bindings.views[shd.VIEW_land_highest_ground] = terrain.highest_ground.view;
            bindings.views[shd.VIEW_land_slope_variance] = (terrain.slope_variance orelse r.blank_map).view;
            bindings.views[shd.VIEW_shape_heights] = terrain.heights.view;
            bindings.views[shd.VIEW_land_cursor_shadow_map] = cursor_shadow_map;
            bindings.samplers[shd.SMP_shape_sampler] = r.map_sampler;
            bindings.samplers[shd.SMP_land_sampler] = r.map_sampler;
            bindings.samplers[shd.SMP_land_cursor_sampler] = r.shadow_sampler;
            bindings.views[shd.VIEW_base_map] = (picture orelse r.blank_map).view;
            bindings.views[shd.VIEW_tile_slots] = (if (tiles) |t| t.slots else r.blank_map).view;
            bindings.views[shd.VIEW_tiles] = (if (tiles) |t| t.tiles else r.blank_tiles).view;
            bindings.samplers[shd.SMP_picture_sampler] = r.map_sampler;
            bindings.samplers[shd.SMP_tile_sampler] = r.tile_sampler;
            bindings.views[shd.VIEW_height_slots] = (if (r.height_tiles) |t| t.slots else r.blank_map).view;
            bindings.views[shd.VIEW_height_tiles] = (if (r.height_tiles) |t| t.tiles else r.blank_tiles).view;
            bindings.samplers[shd.SMP_height_tile_sampler] = r.tile_sampler;
            var vs_params: shd.FillVsParams = .{
                .view_projection = view_projection,
                .relief_shape = .{ raise_scale, relief_level, 0, 0 },
            };
            var fs_params: shd.FillFsParams = .{
                .camera_position = camera_position,
                .look = look,
                .light = light,
                .lamp_color = lamp_color,
                .varnish = land_varnish,
                .relief = relief,
                .room_up = room_up,
                // Land below sea level is lowered by the land's own scale.
                .terrain = .{ raise_scale, raise_scale, relief_level, ambient },
                .heights_size = heights_size,
                .heights_tiles = heights_tiles,
                .cursor_ray = cursor.ray,
                .cursor_ground = cursor.ground,
                .cursor_u = cursor.u,
                .cursor_v = cursor.v,
                .cursor_w = cursor.w,
                .cursor_x = cursor.x,
                .cursor_y = cursor.y,
                .tint = .{ 0, 0, 0, 0 },
                .picture = .{ picture_share, tile_grid[0], tile_grid[1], tile_grid[2] },
                .graticule_color = graticule_over_land.lines,
                .graticule_equator = graticule_over_land.equator,
                .graticule_grid = graticule.grid,
                .graticule_named = graticule.named,
                .graticule_look = full_look,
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
            const region_indices: ?sg.Buffer = if (entered) |e| (if (country != null) e.regions.entered.?.indices else null) else null;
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
            fs_params.graticule_color = graticule_over_water.lines;
            fs_params.graticule_equator = graticule_over_water.equator;
            vs_params.relief_shape[2] = style.depth_nudge * 2;
            sg.applyUniforms(shd.UB_fill_vs_params, sg.asRange(&vs_params));
            sg.applyUniforms(shd.UB_fill_fs_params, sg.asRange(&fs_params));
            sg.draw(mesh.lake_indices.first, mesh.lake_indices.count, 1);
        }

        // 2. The sea and the sky.
        {
            // The seabed and sphere programs colour the sea in the same way,
            // from the same textures and parameters.
            var bindings: sg.Bindings = .{};
            bindings.views[shd.VIEW_base_map] = (picture orelse r.blank_map).view;
            bindings.views[shd.VIEW_heights] = terrain.heights.view;
            bindings.views[shd.VIEW_highest_ground] = terrain.highest_ground.view;
            bindings.views[shd.VIEW_slope_variance] = (terrain.slope_variance orelse r.blank_map).view;
            bindings.views[shd.VIEW_cursor_shadow_map] = cursor_shadow_map;
            bindings.views[shd.VIEW_tile_slots] = (if (tiles) |t| t.slots else r.blank_map).view;
            bindings.views[shd.VIEW_tiles] = (if (tiles) |t| t.tiles else r.blank_tiles).view;
            bindings.samplers[shd.SMP_map_sampler] = r.map_sampler;
            bindings.samplers[shd.SMP_picture_sampler] = r.map_sampler;
            bindings.samplers[shd.SMP_tile_sampler] = r.tile_sampler;
            bindings.views[shd.VIEW_height_slots] = (if (r.height_tiles) |t| t.slots else r.blank_map).view;
            bindings.views[shd.VIEW_height_tiles] = (if (r.height_tiles) |t| t.tiles else r.blank_tiles).view;
            bindings.samplers[shd.SMP_height_tile_sampler] = r.tile_sampler;
            bindings.samplers[shd.SMP_cursor_sampler] = r.shadow_sampler;
            const params: shd.SphereParams = .{
                .camera_position = camera_position,
                .ray_right = math.toFloat4(math.scale(axes.right, half_height * aspect), 0),
                .ray_up = math.toFloat4(math.scale(axes.up, half_height), 0),
                .ray_forward = math.toFloat4(-axes.back, 0),
                .ocean_color = style.ocean,
                .sky_color = style.sky,
                .graticule_color = graticule_over_water.lines,
                .graticule_equator = graticule_over_water.equator,
                .graticule_grid = graticule.grid,
                .graticule_named = graticule.named,
                // The sea is the satellite picture's as far as the land is.
                .options = .{ if (satellite) picture_share else if (picture != null) 1 else 0, tile_grid[0], tile_grid[1], tile_grid[2] },
                .look = full_look,
                .light = light,
                .lamp_color = lamp_color,
                .varnish = varnish,
                .relief = relief,
                .room_up = room_up,
                // The sea floor is part of the one surface that is lit: it
                // is shaded by its own slopes, casts shadows and lies in
                // the land's. With the floor switched off, the sea is a
                // level sheet that the land's shadows fall on.
                .terrain = .{ raise_scale, sink_scale, if (sea_mesh) sea_mesh_level else relief_level, ambient },
                .heights_size = heights_size,
                .heights_tiles = heights_tiles,
                .cursor_ray = cursor.ray,
                .cursor_ground = cursor.ground,
                .cursor_u = cursor.u,
                .cursor_v = cursor.v,
                .cursor_w = cursor.w,
                .cursor_x = cursor.x,
                .cursor_y = cursor.y,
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
            bindings.views[shd.VIEW_line_ground_heights] = terrain.heights.view;
            bindings.views[shd.VIEW_line_cursor_shadow_map] = cursor_shadow_map;
            bindings.samplers[shd.SMP_line_ground_sampler] = r.map_sampler;
            bindings.samplers[shd.SMP_line_cursor_sampler] = r.shadow_sampler;
            // The cursor's shadow falls on the lines as on the ground
            // under them; unlit lines take none.
            const line_shadow: shd.LineFsParams = .{
                .camera_position = camera_position,
                .shadow_light = light,
                .shadow_terrain = .{ raise_scale, raise_scale, relief_level, ambient },
                .cursor_ray = if (lit) cursor.ray else .{ 0, 0, 0, 0 },
                .cursor_ground = cursor.ground,
                .cursor_u = cursor.u,
                .cursor_v = cursor.v,
                .cursor_w = cursor.w,
                .cursor_x = cursor.x,
                .cursor_y = cursor.y,
            };
            const half_width = narrow(render.border_width) * frame.dpi_scale / 2;
            var params: shd.LineVsParams = .{
                .view_projection = view_projection,
                .camera_position = camera_position,
                .viewport = viewport,
                .relief_shape = .{ raise_scale, relief_level, style.depth_nudge * 3, 0 },
                .line_light = .{ light[0], light[1], light[2], if (lit) ambient else -1 },
                .line_lamp_color = lamp_color,
                .line_room_up = room_up,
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
            sg.applyUniforms(shd.UB_line_fs_params, sg.asRange(&line_shadow));
            sg.draw(0, 4, mesh.num_lines);

            // The borders between the regions of the country that has been
            // entered, undimmed.
            if (entered) |e| if (e.regions.entered.?.lines) |lines| {
                bindings.vertex_buffers[1] = lines;
                var color = dimmed(style.region_border, full_brightness);
                color[3] *= e.amount;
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
            // What the ink is lit with: as the land's fill.
            bindings.views[shd.VIEW_label_ground_heights] = terrain.heights.view;
            bindings.samplers[shd.SMP_label_ground_sampler] = r.map_sampler;
            bindings.views[shd.VIEW_label_highest_ground] = terrain.highest_ground.view;
            bindings.views[shd.VIEW_label_slope_variance] = (terrain.slope_variance orelse r.blank_map).view;
            bindings.views[shd.VIEW_label_cursor_shadow_map] = cursor_shadow_map;
            bindings.samplers[shd.SMP_label_cursor_sampler] = r.shadow_sampler;
            bindings.views[shd.VIEW_height_slots] = (if (r.height_tiles) |t| t.slots else r.blank_map).view;
            bindings.views[shd.VIEW_height_tiles] = (if (r.height_tiles) |t| t.tiles else r.blank_tiles).view;
            bindings.samplers[shd.SMP_height_tile_sampler] = r.tile_sampler;
            const pixels_per_radian = frame.height / @as(f32, @floatCast(2 * @tan(Camera.fov_y / 2)));
            const smallest = narrow(names.smallest) * frame.dpi_scale;
            // The entered country's own name gives way only to names.
            const ghosted: f32 = if (regions.names) narrow(regions.country_name_opacity) else 1;
            var vs_params: shd.LabelVsParams = .{
                .view_projection = view_projection,
                .camera_position = camera_position,
                .relief_shape = if (names.drape)
                    .{ raise_scale, relief_level, style.name_depth_nudge, 0 }
                else
                    .{ raise_scale, style.name_relief_mip_level, 0, 0 },
                .sizes = .{ pixels_per_radian, smallest, style.name_tallest_on_screen * frame.height, narrow(names.strength) },
                .entered = if (entered) |e| .{ e.name_owner, e.largest_region_name, e.amount, 0 } else .{ -1, 0, 0, 0 },
                .ghost = .{ smallest, smallest * style.name_ghost_range, ghosted, narrow(regions.other_land_brightness) },
            };
            const plain = style.name_halo;
            var fs_params: shd.LabelFsParams = .{
                .camera_position = camera_position,
                .halo = .{ narrow(names.halo), style.name_halo_lightening, 1, 0 },
                // Where the countries are not painted, a halo of their
                // colours would make no sense. Over the satellite picture
                // the names are as they are on the political map.
                .plain_halo = .{ plain[0], plain[1], plain[2], if (land_painted) 0 else 1 },
                .look = look,
                .light = light,
                .lamp_color = lamp_color,
                .varnish = land_varnish,
                .relief = relief,
                .room_up = room_up,
                .terrain = .{ raise_scale, sink_scale, relief_level, ambient },
                .heights_size = heights_size,
                .heights_tiles = heights_tiles,
                .cursor_ray = cursor.ray,
                .cursor_ground = cursor.ground,
                .cursor_u = cursor.u,
                .cursor_v = cursor.v,
                .cursor_w = cursor.w,
                .cursor_x = cursor.x,
                .cursor_y = cursor.y,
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

        if (r.motion_targets) |targets| {
            sg.endPass();
            // The cursor and the canvas are drawn in the window's pass too.
            sg.beginPass(.{ .action = pass_action, .swapchain = sglue.swapchain() });
            const motion = frame.motion.?;
            const params: shd.MotionBlurParams = .{
                .shutter_closed = .{ narrow(camera.lon), narrow(camera.lat), narrow(@log(camera.altitude())), 0 },
                .shutter_opened = .{ narrow(camera.lon - motion.turned), narrow(motion.opened.lat), narrow(@log(motion.opened.altitude())), 0 },
                .motion_view = .{ narrow(half_height * aspect), narrow(half_height), if (sg.queryFeatures().origin_top_left) 1 else 0, 0 },
            };
            var bindings: sg.Bindings = .{};
            bindings.vertex_buffers[0] = r.screen_triangle;
            bindings.views[shd.VIEW_motion_picture] = targets.picture;
            bindings.samplers[shd.SMP_motion_sampler] = r.motion_sampler;
            sg.applyPipeline(r.motion_blur_pipeline);
            sg.applyBindings(bindings);
            sg.applyUniforms(shd.UB_motion_blur_params, sg.asRange(&params));
            sg.draw(0, 3, 1);
        }

        // 5. The cursor's model, if the app draws the cursor: over the
        // globe and its names, under the menu. It is lit by the lamp
        // whether or not the terrain is.
        if (frame.cursor) |model| if (model.drawn and cursor_vertex_count > 0) {
            var deepest: f32 = 1;
            for (model.vertices[0 .. cursor_vertex_count + cursor_surface_count]) |vertex| {
                const position: math.Vec3 = .{ vertex.position[0], vertex.position[1], vertex.position[2] };
                deepest = @max(deepest, @as(f32, @floatCast(@abs(position[2] + math.dot(position, model.space.up) * model.oblique.shear[2]))));
            }
            var bindings: sg.Bindings = .{};
            bindings.vertex_buffers[0] = r.cursor_vertices;
            bindings.views[shd.VIEW_cursor_picture] = (r.cursor_picture orelse r.blank_map).view;
            bindings.samplers[shd.SMP_cursor_picture_sampler] = r.cursor_sampler;
            const vs_params: shd.CursorVsParams = .{
                .viewport = viewport,
                .pointer = .{ model.pointer[0] + 0.5, model.pointer[1] + 0.5, 0.05 / deepest, 0 },
                .up = math.toFloat4(model.space.up, 0),
                .shear = math.toFloat4(model.oblique.shear, 0),
            };
            const fs_params: shd.CursorFsParams = .{
                .cursor_light_toward = math.toFloat4(model.space.light, ambient),
                .cursor_lamp_color = lamp_color,
                .cursor_room_up = math.toFloat4(model.space.fromWorld(axes.up), room_up[3]),
                .cursor_look = full_look,
                .cursor_toward_eye = math.toFloat4(model.oblique.toward_eye, 0),
            };
            // The map's surface first, into the depth buffer, and then
            // what of the model it does not hide.
            for ([_]sg.Pipeline{ r.cursor_surface_pipeline, r.cursor_pipeline }, [_][2]u32{ .{ cursor_vertex_count, cursor_surface_count }, .{ 0, cursor_vertex_count } }) |pipeline, range| {
                if (range[1] == 0) continue;
                sg.applyPipeline(pipeline);
                sg.applyBindings(bindings);
                sg.applyUniforms(shd.UB_cursor_vs_params, sg.asRange(&vs_params));
                sg.applyUniforms(shd.UB_cursor_fs_params, sg.asRange(&fs_params));
                sg.draw(range[0], range[1], 1);
            }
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
