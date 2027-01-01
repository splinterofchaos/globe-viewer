//! Globe: a political-map globe viewer.
//!
//! Drag to turn the globe, scroll to zoom. The country or body of water under
//! the cursor is named. The gear in the corner opens the settings, and a
//! name typed in the box beside it turns the globe to that place.
//!
//! This file owns the window, input and per-frame logic. The other pieces:
//!   camera.zig     orbit camera and the "grab the globe" maths
//!   picking.zig    which country/sea/lake is at a longitude/latitude
//!   renderer.zig   all drawing (shaders are in shaders.glsl)
//!   flags.zig      the flags the cursor may soon fly, on the GPU ahead of that
//!   texture.zig    images and the height map as GPU textures (with
//!                  mipmap.zig, for cast shadows highest_ground.zig, and
//!                  for the ground's roughness slope_variance.zig)
//!   lamp.zig       where the lamp that lights the terrain is
//!   labels.zig     country names fitted to their countries (with
//!                  skeleton.zig for each country's medial axis,
//!                  codepoints.zig for a name's Unicode code points,
//!                  sdf_font.zig for the glyph atlas, fonts.zig
//!                  for the font list)
//!   canvas.zig     text and flat shapes drawn over the globe (text.zig
//!                  is their font, and faces.zig the font files both
//!                  fonts take their glyphs from)
//!   menu.zig       the settings menu; ui.zig has its switches and number fields
//!   search_box.zig the box a place's name is typed in, with places.zig
//!                  for which places have that name and where they are,
//!                  flight.zig for the camera's move to one, and ime.zig
//!                  for typing in Chinese, Japanese or Korean
//!   shortcuts.zig  the keyboard button and its list of shortcuts, and
//!                  pin.zig the button that keeps the window on top
//!   sources.zig    the "Sources and licences" dialogue: SOURCES.md and the
//!                  licence texts (documents.zig), parsed by markdown.zig
//!                  and broken into rows by word_wrap.zig
//!   spin.zig       the spin the globe keeps when a drag is released
//!   frame_pacing.zig  one frame a refresh of the display, where the swap
//!                  chain's vertical sync does not see to it
//!   settings.zig   what the menu changes, and the file it is kept in
//!   style.zig      colours and line widths
//!   math.zig       vectors and matrices
//!   worldfile.zig  the baked map format (produced by tools/bake.zig)

const std = @import("std");
const builtin = @import("builtin");
const sokol = @import("sokol");
const sapp = sokol.app;
const sg = sokol.gfx;
const stm = sokol.time;
const wf = @import("worldfile.zig");
const math = @import("math.zig");
const obj_model = @import("obj_model.zig");
const camera_zig = @import("camera.zig");
const picking = @import("picking.zig");
const flags_zig = @import("flags.zig");
const renderer_zig = @import("renderer.zig");
const texture = @import("texture.zig");
const heights_file_zig = @import("heights_file.zig");
const fine_levels = @import("fine_levels.zig");
const satellite_file = @import("satellite_file.zig");
const satellite_tiles_zig = @import("satellite_tiles.zig");
const text = @import("text.zig");
const style = @import("style.zig");
const canvas_zig = @import("canvas.zig");
const cursor_shape = @import("cursor_shape.zig");
const cursor_model = @import("cursor_model.zig");
const lamp_zig = @import("lamp.zig");
const ui = @import("ui.zig");
const settings_zig = @import("settings.zig");
const labels = @import("labels.zig");
const cities_zig = @import("cities.zig");
const regions_zig = @import("regions.zig");
const fonts_zig = @import("fonts.zig");
const SdfFont = @import("sdf_font.zig").SdfFont;
const menu_zig = @import("menu.zig");
const Menu = menu_zig.Menu;
const SearchBox = @import("search_box.zig").SearchBox;
const places_zig = @import("places.zig");
const flight_zig = @import("flight.zig");
const first_paint = @import("first_paint.zig");
const spin_zig = @import("spin.zig");
const frame_pacing = @import("frame_pacing.zig");
const ime = @import("ime.zig");
const file_dialog = @import("file_dialog.zig");
const text_field = @import("text_field.zig");
const sources_zig = @import("sources.zig");
const Shortcuts = @import("shortcuts.zig").Shortcuts;
const Pin = @import("pin.zig").Pin;
const markdown = @import("markdown.zig");

const Camera = camera_zig.Camera;
const Renderer = renderer_zig.Renderer;
const MapMesh = renderer_zig.MapMesh;
const Settings = settings_zig.Settings;

/// Below this altitude (in globe radii) the detailed map replaces the coarse one.
const detail_altitude: f64 = 0.45;
/// Each notch of the scroll wheel multiplies the altitude by this (at the
/// standard zoom speed).
const zoom_per_notch: f64 = 0.85;

const Options = struct {
    /// An equirectangular image to wrap around the globe.
    map_image: ?[]const u8 = null,
    /// Starting view: longitude and latitude in degrees, altitude in globe radii.
    view: ?[3]f64 = null,
    /// Testing aid: pretend the cursor always sits at this position (0..1 across and down the window).
    fixed_cursor: ?[2]f64 = null,
    /// Testing aid: the pretended cursor goes round a circle about that
    /// position: its radius as a share of the window's height, and the
    /// seconds a turn takes (negative for the other way round).
    cursor_circle: ?[2]f64 = null,
    /// Writes what each flag's cloth is doing about itself to cloth.log
    /// beside the program, twice a second (`cloth_zig.Cloth.State`).
    cloth_log: bool = false,
};

const App = struct {
    gpa: std.mem.Allocator,
    /// For the few things that live as long as the app does, such as the
    /// text inside the settings.
    arena: std.mem.Allocator,
    io: std.Io,
    options: Options,
    /// The folder the program is in, where its assets and settings are.
    exe_dir: []const u8 = "",
    /// The assets folder: the one next to the executable, or failing that
    /// the one in the current directory.
    assets_dir: []const u8 = "",

    settings: Settings = .{},
    settings_path: []const u8 = "",
    /// Seconds since a setting changed without being saved yet, or null
    /// when the file is up to date.
    unsaved_for: ?f64 = null,
    /// The `map_image` setting as of the last time it was acted on.
    loaded_map_image: []const u8 = "",

    renderer: Renderer = undefined,
    /// The map at two levels of detail: [0] for far views, [1] for close ones.
    meshes: [2]MapMesh = undefined,
    font: text.Font = undefined,
    canvas: canvas_zig.Canvas = undefined,
    menu: Menu = .{},
    /// What the mouse did since the last frame, for the menu.
    input: ui.Input = .{},
    /// How far the gear and the search box are slid into the window, 0 to
    /// 1: they slide out while "Hide UI" is on and they are not wanted.
    controls_reveal: f32 = 1,
    /// A key press that types "+" has pasted, and the character it types
    /// is still to arrive: that one is not to paste again.
    plus_key_pasted: bool = false,
    /// The "Sources and licences" dialogue. Modal: while it is open the
    /// menu, the search box and the globe get no input.
    sources: sources_zig.Sources = undefined,

    /// Everything that can be searched for, and the box its name is typed in.
    places: []const places_zig.Place = &.{},
    search: SearchBox = .{},
    /// The keyboard button and its list of shortcuts.
    shortcuts: Shortcuts = .{},
    /// The button that keeps the window above the others.
    pin: Pin = .{},
    /// Whether the window is kept above the other windows. Not a setting:
    /// a window is never pinned when it opens.
    pinned: bool = false,
    button_hints: ui.ButtonHints = .{},
    /// Which of the keys that turn the globe are down: west, east, north,
    /// south.
    turning: [4]bool = @splat(false),
    /// The regions file (assets/regions.bin): states and provinces.
    regions: wf.World = undefined,
    region_mesh: renderer_zig.RegionMesh = undefined,
    /// The country the user has entered, by its code: a click on a country
    /// enters it and a click anywhere else leaves it. Its regions are
    /// shown and the other countries' land is dimmed and greyed.
    entered: ?[4]u8 = null,
    /// The country that is drawn as entered, and how far (0 to 1). It
    /// follows `entered`: one country fades out before the next fades in.
    entered_shown: ?[4]u8 = null,
    entered_amount: f32 = 0,
    /// The code that `settings.last_entered` holds, which is a slice of
    /// this; all zero for no country.
    entered_saved: [4]u8 = @splat(0),
    /// The cap height of the largest name among that country's regions
    /// that has been laid out so far, in radians of arc.
    largest_region_name: f32 = 0,
    /// Where the left button went down on the globe, in pixels: a release
    /// at the same place is a click.
    pressed_at: ?[2]f64 = null,
    /// The cities; cities.zig.
    cities: cities_zig.Layer = .{},
    /// The camera's move to a place that was found, while it lasts.
    flight: ?flight_zig.Flight = null,
    /// Whether that flight is the one the app opens with. The cities wait
    /// for it to land: keeping their names off the countries' costs most
    /// with the whole globe in view, which is the middle of this flight.
    /// So do the cursor's flags, its pole standing bare and nothing of
    /// it simulated, and the globe takes no input until then: nothing
    /// turns it, zooms it, enters a country or sends it elsewhere, so the
    /// flight ends where it set out for.
    arriving: bool = false,

    /// Country names. `countries` are the outlines and medial axes the
    /// names are fitted to; `fonts` is what the menu offers and
    /// `fallback_fonts` what stands in for code points the chosen one lacks;
    /// `name_font` is the one loaded, and `names_shown` the settings the
    /// names on screen were laid out with (null before the first time).
    countries: []labels.Country = &.{},
    fonts: []const fonts_zig.Font = &.{},
    /// Those and the fonts for other scripts: what a country's own font
    /// can be.
    country_fonts: []const fonts_zig.Font = &.{},
    menu_lists: menu_zig.Lists = .{},
    /// The file of the flag that the cursor's halyard last had in each
    /// role, which is still its picture while its cloth is hauled down.
    /// The code of the country whose flag the cursor last was; zeros
    /// before there has been one.
    cursor_host: [4]u8 = @splat(0),
    /// The home's flag, decoded; see `homeFlag`.
    cursor_home_flag: ?HomeFlag = null,
    /// The flags that are on the GPU ahead of their being flown; null
    /// where there is no keeping them so. See `prefetchFlags`.
    flag_store: ?flags_zig.Store = null,
    /// Where the cursor was a frame ago, as `cursor` gives it.
    flag_cursor_before: ?[2]f64 = null,
    fallback_fonts: []const []const u8 = &.{},
    name_font: ?SdfFont = null,
    name_font_name: []const u8 = "",
    name_font_countries: []const Settings.Names.CountryFont = &.{},
    names_shown: ?Settings.Names = null,
    name_vertices: std.ArrayList(labels.Vertex) = .empty,
    /// The names of the entered country's regions, which are laid out a
    /// few in each frame (regions.zig), and whether they were wanted when
    /// the names were last laid out.
    region_names: regions_zig.Names = undefined,
    region_names_shown: bool = false,

    camera: Camera = .{},
    /// Zooming eases toward this altitude.
    target_altitude: f64 = Camera.default_distance - 1,
    /// While zooming, the globe point that should stay under the cursor.
    zoom_anchor: ?struct { point: math.Vec3, cursor: [2]f64 } = null,

    /// Cursor position in framebuffer pixels, or null when outside the window.
    mouse: ?[2]f64 = null,
    /// Where the cursor has been locked with the L key, in framebuffer
    /// pixels: the app's own cursor stays there, wherever the mouse goes,
    /// until the next press of a mouse button on the globe or of L. The
    /// menus go by the mouse meanwhile (`pointerPixels`).
    cursor_locked: ?[2]f64 = null,
    /// While dragging, the globe point that was grabbed.
    grabbed: ?math.Vec3 = null,
    cloth_log: struct { text: std.ArrayList(u8) = .empty, elapsed: f64 = 0, next: f64 = 0 } = .{},
    /// While the middle button is held on the globe: where the mouse was
    /// when it went down and where it was last, in logical pixels. The
    /// drag tilts and turns the view.
    tilting: ?struct { from: [2]f64, last: [2]f64 } = null,
    /// Rotation speed in radians per second, carried on after a drag is released.
    spin: spin_zig.Velocity = .{ 0, 0 },
    /// Timestamped camera orientations of the drag in progress; the
    /// release velocity is taken from them.
    drag_velocity: spin_zig.DragVelocity = .{},
    /// Holds the app to one frame per display refresh (frame_pacing.zig).
    pacer: frame_pacing.Pacer = .{},

    /// What the cursor is on, for the name tag.
    hovered: ?picking.Hit = null,
    /// The region of the hovered country that the cursor is on, as an
    /// index into the regions file, if that country has been entered.
    hovered_region: ?u32 = null,
    /// The cursor that was last wanted, and what came of it: the model the
    /// app draws in place of the system's cursor, or else the silhouette
    /// of the system's cursor, for its shadow (neither, if that could not
    /// be read). The renderer has the texture that goes with it.
    cursor_look: CursorLook = .{ .system = 0 },
    /// For how long another look than `cursor_look` has been the one
    /// wanted, in seconds.
    cursor_look_awaited: f64 = 0,
    cursor_model: ?cursor_model.Look = null,
    cursor_silhouette: ?cursor_model.Silhouette = null,
    /// The system's arrow as rows of pixels and where its hot spot is
    /// among them, read when it is first drawn over the app's own cursor
    /// (`drawArrow`); empty where there is no reading it.
    arrow: ?[]const cursor_shape.Shape.Run = null,
    arrow_hot_spot: [2]f32 = .{ 0, 0 },
    /// The model's motion from frame to frame, and its triangles.
    cursor_actor: cursor_model.Actor = .{},
    /// The flagpole's model (assets/models/flagpole.obj), if there is one.
    pole_model: ?obj_model.Model = null,
    cursor_mesh: cursor_model.Mesh = .{},
    /// Seconds since the app started.
    clock: f64 = 0,
    /// For the frames-per-second readout: what has been counted since the
    /// number on screen was last refreshed.
    frame_counter: struct { frames: f64 = 0, seconds: f64 = 0, shown_fps: f64 = 0 } = .{},

    /// The height map's coarse levels are read before the first frame;
    /// this brings in its fine ones while the app is already running.
    heights_loader: ?fine_levels.Loader(heights_file_zig) = null,
    /// The satellite picture is loaded the same way, the first time the
    /// satellite map is asked for.
    satellite_loader: ?fine_levels.Loader(satellite_file) = null,
    satellite_tried: bool = false,
    satellite_tiles: ?satellite_tiles_zig.Tiles = null,
    /// The height map at its full size, as tiles, where the file is there.
    height_tiles: ?satellite_tiles_zig.Tiles = null,

    /// Laying out a font's names for the first time can take most of a
    /// second, nearly all of it spent making its glyphs' distance fields
    /// (unless they were kept from an earlier run: see `SdfFont.save`), so
    /// a second thread does that (`layOutNamesApart`) while the map is
    /// already on screen. While it runs, `name_font`'s atlas and
    /// `name_vertices` are its own.
    names_thread: ?std.Thread = null,
    /// The thread has drawn every name's glyphs in the font in use.
    glyphs_drawn: bool = false,
    /// Set by that thread when it has finished.
    names_done: std.atomic.Value(bool) = .init(false),
    /// The countries as that thread prepared them, until `countries` takes them.
    prepared_countries: ?[]labels.Country = null,
    /// What `prepared_countries` is allocated from.
    names_arena: std.heap.ArenaAllocator = undefined,
};

var app: App = undefined;

pub fn main(init: std.process.Init) !void {
    app = .{
        .gpa = init.gpa,
        .arena = init.arena.allocator(),
        .io = init.io,
        .options = try parseOptions(try init.minimal.args.toSlice(init.arena.allocator())),
    };
    first_paint.begin(style.sky[0..3].*);
    sapp.run(.{
        .init_cb = onInit,
        .frame_cb = onFrame,
        .event_cb = onEvent,
        .cleanup_cb = onCleanup,
        .width = 1280,
        .height = 800,
        .sample_count = 4,
        .high_dpi = true,
        .window_title = "Globe",
        .enable_dragndrop = true,
        .enable_clipboard = true,
        .clipboard_size = clipboard_size,
        .max_dropped_files = 1,
        .max_dropped_file_path_length = 4096,
        .icon = @import("app_icon.zig").desc(init.arena.allocator()),
        .logger = .{ .func = sokol.log.func },
    });
}

fn parseOptions(args: []const [:0]const u8) !Options {
    var options: Options = .{};
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        const has_value = i + 1 < args.len;
        if (std.mem.eql(u8, arg, "--map") and has_value) {
            i += 1;
            options.map_image = args[i];
        } else if (std.mem.eql(u8, arg, "--view") and has_value) {
            i += 1;
            options.view = try parseNumbers(3, args[i]);
        } else if (std.mem.eql(u8, arg, "--cursor") and has_value) {
            i += 1;
            options.fixed_cursor = try parseNumbers(2, args[i]);
        } else if (std.mem.eql(u8, arg, "--cursor-circle") and has_value) {
            i += 1;
            options.cursor_circle = try parseNumbers(2, args[i]);
        } else if (std.mem.eql(u8, arg, "--cloth-log")) {
            options.cloth_log = true;
        } else {
            fatal("Usage: globe [--map image.png|jpg] [--view lon,lat,altitude]\n\nUnrecognised argument: {s}", .{arg});
        }
    }
    return options;
}

fn parseNumbers(comptime count: usize, string: []const u8) ![count]f64 {
    var numbers: [count]f64 = undefined;
    var parts = std.mem.splitScalar(u8, string, ',');
    for (&numbers) |*number| {
        number.* = try std.fmt.parseFloat(f64, parts.next() orelse return error.TooFewNumbers);
        if (!std.math.isFinite(number.*)) return error.NotANumber;
    }
    return numbers;
}

// ---------------------------------------------------------------------------
// Start-up

fn onInit() callconv(.c) void {
    stm.setup();
    sg.setup(.{
        .environment = sokol.glue.environment(),
        .logger = .{ .func = sokol.log.func },
    });
    // A build that draws with Vulkan says so (`zig build -Dvulkan`).
    if (sg.queryBackend() == .VULKAN) sapp.setWindowTitle("Globe, Vulkan");
    start() catch |err| switch (err) {
        error.FileNotFound => fatal("The map files are missing from the assets folder.\n\nRun `zig build bake` to regenerate them.", .{}),
        else => fatal("Could not start: {s}", .{@errorName(err)}),
    };
}

fn start() !void {
    app.exe_dir = try std.process.executableDirPathAlloc(app.io, app.arena);
    app.settings_path = try std.fs.path.join(app.arena, &.{ app.exe_dir, settings_zig.file_name });
    app.assets_dir = try findAssets();
    app.settings = settings_zig.read(app.io, app.arena, app.settings_path) catch |err| unread: {
        // The program writes the file itself, so one that is there and is
        // not a settings file is a loss to tell the user of, and no more:
        // the next save puts a sound one in its place.
        if (err != error.FileNotFound) report("The settings could not be read from {s} ({s}), so they are the defaults.", .{ app.settings_path, @errorName(err) });
        break :unread settings_zig.defaults(app.arena);
    };
    if (readAsset("models/flagpole.obj")) |obj| {
        defer app.gpa.free(obj);
        // A model that is not as the flagpole's has to be is not used:
        // the pole is the built one.
        // Its materials' base colours, where it has the file of them.
        const mtl = readAsset("models/flagpole.mtl") catch null;
        defer if (mtl) |named| app.gpa.free(named);
        const materials: []obj_model.Material = if (mtl) |named| obj_model.parseMaterials(app.gpa, named) catch &.{} else &.{};
        defer app.gpa.free(materials);
        if (obj_model.parseWith(app.gpa, obj, materials)) |parsed| {
            var model = parsed;
            if (cursor_model.poleModelFault(&model)) |fault| {
                std.log.warn("models/flagpole.obj is not used: {s}", .{fault});
                model.deinit(app.gpa);
            } else app.pole_model = model;
        } else |err| std.log.warn("models/flagpole.obj is not used: {s}", .{@errorName(err)});
    } else |_| {}

    app.renderer = try Renderer.init(app.gpa);
    app.flag_store = .init(app.gpa, app.io, app.assets_dir, sapp.getEnvironment().d3d11);
    app.cursor_mesh = try .init(app.gpa);

    inline for (.{ "world_50m.bin", "world_10m.bin" }, &app.meshes) |file_name, *mesh| {
        const bytes = try readAsset(file_name);
        mesh.* = try MapMesh.init(app.gpa, try wf.World.parse(bytes));
    }
    app.regions = try wf.World.parse(try readAsset("regions.bin"));
    app.region_mesh = try .init(app.gpa, app.regions);

    const fonts_folder = try std.fs.path.join(app.arena, &.{ app.assets_dir, "fonts" });
    app.fonts = fonts_zig.find(app.io, app.arena, fonts_folder) catch &.{};
    app.country_fonts = try std.mem.concat(app.arena, fonts_zig.Font, &.{ app.fonts, fonts_zig.findForScripts(app.io, app.arena, fonts_folder) catch &.{} });
    app.fallback_fonts = fonts_zig.findFallbacks(app.io, app.arena, fonts_folder) catch &.{};

    app.font = try menuFont(try std.fs.path.join(app.arena, &.{ fonts_folder, fonts_zig.default_name ++ ".ttf" }));
    app.canvas = .{ .gpa = app.gpa, .font = &app.font };
    app.sources = try .init(app.gpa, app.arena, flagCredits());

    // The cities, if their file has been made (tools/bake_cities.py).
    if (readAsset("cities.tsv")) |bytes| {
        app.cities = cities_zig.Layer.load(app.arena, bytes) catch .{};
    } else |_| {}
    const towns = try app.arena.alloc(places_zig.Town, app.cities.cities.len);
    for (towns, app.cities.cities) |*town, city| {
        town.* = .{ .name = city.name, .position = city.position, .min_zoom = city.min_zoom, .country = city.country };
    }
    // Small countries and lakes are only in the detailed map.
    var countries: std.ArrayList(menu_zig.Lists.Country) = .empty;
    for (app.meshes[1].world.features) |*feature| {
        if (feature.kind == .country) try countries.append(app.arena, .{ .name = app.meshes[1].world.str(feature.name), .code = std.mem.sliceTo(&feature.code, 0) });
    }
    app.menu_lists = try .init(app.arena, app.fonts, app.country_fonts, countries.items);
    app.menu_lists.pole_modelled = app.pole_model != null;
    app.places = try places_zig.list(app.arena, app.meshes[1].world, app.regions, towns);

    app.names_arena = .init(app.gpa);
    app.region_names = try .init(app.gpa, app.io, app.regions);

    // The map works without the height map (smooth and unlit).
    loadCoarseHeights() catch |err| std.log.err("could not use the height map: {s}", .{@errorName(err)});

    if (app.options.map_image) |path| useMapImage(path);

    if (app.settings.config.remember_view) {
        const view = app.settings.last_view;
        app.camera.lon = std.math.degreesToRadians(view.lon_degrees);
        app.camera.lat = std.math.degreesToRadians(view.lat_degrees);
        app.camera.distance = 1 + view.altitude;
        app.camera.tilt = std.math.clamp(std.math.degreesToRadians(view.tilt_degrees), 0, Camera.max_tilt);
        app.camera.heading = camera_zig.wrapAngle(std.math.degreesToRadians(view.heading_degrees));
    }
    if (app.options.view) |view| {
        app.camera.lon = std.math.degreesToRadians(view[0]);
        app.camera.lat = std.math.degreesToRadians(view[1]);
        app.camera.distance = 1 + view[2];
    }
    // The country that was entered is entered again, as a click enters it,
    // if the view is the one it was entered in. (That alone is no change
    // to save.)
    if (app.settings.config.remember_view and app.options.view == null) app.entered = countryWithCode(app.settings.last_entered);
    const unsaved_for = app.unsaved_for;
    const restored = app.entered != null;
    syncLastEntered();
    if (restored) app.unsaved_for = unsaved_for;
    app.camera.lon = @mod(app.camera.lon + std.math.pi, std.math.tau) - std.math.pi;
    app.camera.lat = std.math.clamp(app.camera.lat, -Camera.max_lat, Camera.max_lat);
    app.camera.distance = std.math.clamp(app.camera.distance, 1 + closestAltitude(), Camera.max_distance);
    // The globe comes in to that view from far off, which also gives the
    // names and the height map's fine levels the time they take to arrive.
    // A view asked for on the command line is shown as it is.
    const opening = app.settings.startup.flight_time;
    if (opening > 0 and app.options.view == null) {
        const view = app.camera;
        app.camera = flight_zig.approach(view);
        app.flight = .begin(app.camera, view, opening, 0);
        app.flight.?.easing = .out;
        app.flight.?.turn_power = flight_zig.approach_turn_power;
        app.flight.?.turns = @round(app.settings.startup.turns);
        app.arriving = true;
    }
    app.target_altitude = app.camera.altitude();

    ime.install(sapp.win32GetHwnd());
}

/// The font of the menus: the app's own, and failing that the first of
/// the fonts found that can be read.
fn menuFont(own: []const u8) !text.Font {
    const height = @round(style.font_size * sapp.dpiScale());
    if (text.Font.init(app.gpa, app.io, own, app.fallback_fonts, height)) |font| return font else |err| {
        std.log.warn("could not use {s}: {s}", .{ own, @errorName(err) });
    }
    for (app.fonts) |other| return text.Font.init(app.gpa, app.io, other.path, app.fallback_fonts, height) catch continue;
    fatal("No font could be read: neither {s} nor any other.", .{own});
}

/// Puts the window among the topmost ones, or back among the others, as
/// `app.pinned` has it.
fn applyAlwaysOnTop() void {
    const topmost: isize = -1;
    const not_topmost: isize = -2;
    const no_size = 0x1;
    const no_move = 0x2;
    const no_activate = 0x10;
    _ = SetWindowPos(sapp.win32GetHwnd(), if (app.pinned) topmost else not_topmost, 0, 0, 0, 0, no_size | no_move | no_activate);
}

/// The credits of the flags, which tools/fetch_flags.py writes beside them
/// for the "Sources and licences" dialogue; null when there are no flags.
fn flagCredits() ?[]const u8 {
    const bytes = readAsset("flags/CREDITS.md") catch return null;
    defer app.gpa.free(bytes);
    return app.arena.dupe(u8, bytes) catch null;
}

/// The assets folder: the one next to the executable, or failing that the
/// one in the current directory.
fn findAssets() ![]const u8 {
    const beside_exe = try std.fs.path.join(app.arena, &.{ app.exe_dir, "assets" });
    if (std.Io.Dir.accessAbsolute(app.io, beside_exe, .{})) |_| return beside_exe else |_| {}
    return std.fs.path.join(app.arena, &.{ try std.process.currentPathAlloc(app.io, app.arena), "assets" });
}

/// Reads a file of the assets folder.
fn readAsset(name: []const u8) ![]align(4) u8 {
    const path = try std.fs.path.join(app.gpa, &.{ app.assets_dir, name });
    defer app.gpa.free(path);
    return std.Io.Dir.cwd().readFileAllocOptions(app.io, path, app.gpa, .unlimited, .of(u32), null);
}

/// Opens a file of the assets folder.
fn openAsset(name: []const u8) !std.Io.File {
    const path = try std.fs.path.join(app.gpa, &.{ app.assets_dir, name });
    defer app.gpa.free(path);
    return std.Io.Dir.cwd().openFile(app.io, path, .{});
}

/// Gives the renderer the terrain at the detail of the height map's coarse
/// levels, and sets a second thread to reading the rest.
fn loadCoarseHeights() !void {
    const file = try openAsset("heights.bin");
    errdefer file.close(app.io);
    const coarse = try heights_file_zig.readCoarse(app.gpa, app.io, file);
    app.renderer.terrain = .{
        .heights = texture.fromHeights(coarse.heights),
        .highest_ground = texture.fromHeights(coarse.highest),
        .missing_levels = coarse.head.coarse_level,
    };
    app.heights_loader = .{ .gpa = app.gpa, .io = app.io, .file = file, .coarse = coarse };
    app.heights_loader.?.start();
    // The height map at its full size is extra: without it the terrain is
    // only less sharp close up.
    openHeightTiles() catch {};
}

/// Takes the whole height map from its loader in the frame it is ready.
fn finishLoadingHeights() void {
    const loader = &(app.heights_loader orelse return);
    if (loader.poll(sapp.getEnvironment().d3d11, style.upload_bytes_per_frame)) |heights| {
        const terrain = &app.renderer.terrain.?;
        terrain.heights.deinit();
        terrain.heights = heights;
        terrain.missing_levels = 0;
    }
    // The ground's roughness, which the loader's thread makes once the
    // heights are on their way: without it the ground is lit as if smooth.
    if (loader.takeDerived()) |roughness| {
        app.renderer.terrain.?.slope_variance = texture.fromHeights(roughness);
        roughness.deinit(app.gpa);
    }
    if (loader.isOver()) app.heights_loader = null;
}

/// The camera's motion during this frame's exposure, on the flight the app
/// opens with (Settings.Startup).
fn openingMotion() ?renderer_zig.Motion {
    if (!app.arriving) return null;
    const flight = app.flight orelse return null;
    const exposure = app.settings.startup.exposure;
    if (exposure <= 0) return null;
    const closed = @min(flight.elapsed / flight.duration, 1);
    const opened = @max(closed - exposure, 0);
    return .{ .opened = flight.at(opened), .turned = flight.turned(opened, closed) };
}

/// Loads the satellite picture when the satellite map is first wanted: its
/// coarse levels at once, the rest as the height map's is. Without the
/// file, the map goes back to the political one.
fn syncSatellite() void {
    const wanted = app.settings.render.political < 1;
    if (wanted and !app.satellite_tried) {
        app.satellite_tried = true;
        loadCoarseSatellite() catch |err| {
            std.log.err("could not use the satellite picture: {s}", .{@errorName(err)});
        };
    }
    if (wanted and app.renderer.satellite == null) app.settings.render.political = 1;
    // One texture at a time has the frame's share of copying.
    const loader = &(app.satellite_loader orelse return);
    const bytes = if (app.heights_loader == null) style.upload_bytes_per_frame else 0;
    if (loader.poll(sapp.getEnvironment().d3d11, bytes)) |whole| {
        app.renderer.satellite.?.deinit();
        app.renderer.satellite = whole;
    }
    if (loader.isOver()) app.satellite_loader = null;
}

/// Has the tiles of the satellite picture that the camera is close enough
/// to want read in.
fn syncSatelliteTiles() void {
    const tiles = &(app.satellite_tiles orelse return);
    const base = app.renderer.satellite orelse return;
    if (app.settings.render.political >= 1) return;
    tiles.update(tileView(), 360.0 / @as(f64, @floatFromInt(base.width)));
}

/// Has the tiles of the height map that the camera is close enough to
/// want read in.
fn syncHeightTiles() void {
    const tiles = &(app.height_tiles orelse return);
    const base = (app.renderer.terrain orelse return).heights;
    // Not until the heights texture is whole: the tiles are for closer
    // than that is sharp.
    if (!app.settings.render.terrain_lighting or app.heights_loader != null) return;
    tiles.update(tileView(), 360.0 / @as(f64, @floatFromInt(base.width)));
}

fn openHeightTiles() !void {
    const file = try openAsset("heights_tiles.bin");
    errdefer file.close(app.io);
    app.height_tiles = try satellite_tiles_zig.Tiles.open(app.gpa, app.io, file, sapp.getEnvironment().d3d11, .heights) orelse return file.close(app.io);
    app.renderer.height_tiles = app.height_tiles.?.array;
}

/// What the camera sees, as the tiles are chosen by.
fn tileView() satellite_tiles_zig.View {
    return .{
        .lon = std.math.radiansToDegrees(app.camera.lon),
        .lat = std.math.radiansToDegrees(app.camera.lat),
        .degrees_per_pixel = std.math.radiansToDegrees(2 * @tan(Camera.fov_y / 2) * app.camera.altitude() / @as(f64, sapp.heightf())),
        .size = .{ sapp.widthf(), sapp.heightf() },
    };
}

fn openSatelliteTiles() !void {
    const file = try openAsset("satellite_tiles.bin");
    errdefer file.close(app.io);
    app.satellite_tiles = try satellite_tiles_zig.Tiles.open(app.gpa, app.io, file, sapp.getEnvironment().d3d11, .picture) orelse return file.close(app.io);
    app.renderer.satellite_tiles = app.satellite_tiles.?.array;
}

fn loadCoarseSatellite() !void {
    const file = try openAsset("satellite.bin");
    errdefer file.close(app.io);
    const coarse = try satellite_file.readCoarse(app.gpa, app.io, file);
    app.renderer.satellite = texture.fromPyramid(coarse.pyramid());
    app.satellite_loader = .{ .gpa = app.gpa, .io = app.io, .file = file, .coarse = coarse };
    app.satellite_loader.?.start();
    // The picture at its full size is extra: without it the map is only
    // less sharp close up.
    openSatelliteTiles() catch {};
}

/// Makes an image file the map: it is wrapped around the globe in place of
/// the plain sea, and remembered in the settings. The image is assumed to
/// be a finished map, so it takes the place of the countries' colours,
/// and the borders are switched off; the menu can bring those back.
fn useMapImage(path: []const u8) void {
    // Remember the full path, so it still works when the app is started from elsewhere.
    const full_path: []const u8 = std.Io.Dir.cwd().realPathFileAlloc(app.io, path, app.arena) catch
        (app.arena.dupe(u8, path) catch return);
    app.settings.render.map_image = full_path;
    app.settings.render.borders = false;
    app.unsaved_for = 0;
}

/// The colours countries are filled with, as the names' vertices hold them.
const country_fills = fills: {
    var fills: [style.country_palette.len][4]u8 = undefined;
    for (&fills, style.country_palette) |*fill, color| fill.* = style.toBytes(color);
    break :fills fills;
};

/// Lays the country names out again whenever a setting they depend on has
/// changed (at start-up, or from the menu).
fn syncNames() void {
    if (!takeNamesLaidOutApart()) return;
    if (app.menu.atlases_deletion_requested) {
        app.menu.atlases_deletion_requested = false;
        deleteKeptAtlases();
        // The font is loaded again, with an empty atlas.
        app.name_font_name = "";
        app.names_shown = null;
    }
    const wanted = app.settings.names;
    const regions_wanted = app.settings.regions.names;
    if (app.names_shown) |shown| if (shown.sameAs(wanted) and regions_wanted == app.region_names_shown) return;
    // The names are laid out again, and the font may be another.
    dropRegionNames();
    app.names_shown = wanted;
    app.region_names_shown = regions_wanted;
    if (!wanted.show) return;

    const font_changed = app.name_font == null or !std.mem.eql(u8, app.name_font_name, wanted.font) or
        !Settings.Names.sameCountryFonts(app.name_font_countries, wanted.country_fonts);
    if (font_changed) {
        const new_font = loadNameFont(wanted.font, wanted.country_fonts) catch |err| failed: {
            std.log.err("could not use the font {s}: {s}", .{ wanted.font, @errorName(err) });
            break :failed null;
        };
        if (new_font) |font| {
            if (app.name_font) |*old| old.deinit();
            app.name_font = font;
            app.name_font_name = wanted.font;
            app.name_font_countries = wanted.country_fonts;
        }
    }
    // With no font at all (not even the previous one) there are no names.
    const font = if (app.name_font) |*loaded| loaded else return;

    if (font_changed) {
        app.names_done.store(false, .release);
        app.glyphs_drawn = false;
        if (std.Thread.spawn(.{}, layOutNamesApart, .{ font, wanted })) |thread| {
            app.names_thread = thread;
            return;
        } else |_| {}
    }
    layOutNames(font, wanted);
    showNames(font, wanted, font_changed);
}

/// Runs on the names' thread.
fn layOutNamesApart(font: *SdfFont, wanted: Settings.Names) void {
    defer app.names_done.store(true, .release);
    layOutNames(font, wanted);
    font.prepareUpload();
}

/// Runs on the names' thread, once the countries' names are shown: draws
/// every glyph that any name in the map data can need, so that entering a
/// country or changing the display name finds them all in the atlas. Quick
/// when the atlas kept from an earlier run has them.
fn drawGlyphsApart(font: *SdfFont) void {
    defer app.names_done.store(true, .release);
    labels.drawGlyphs(app.meshes[1].world, font.forLabels());
    labels.drawGlyphs(app.regions, font.forLabels());
    font.prepareUpload();
    font.save();
}

/// Takes over what the names' thread has made, once it is done. False
/// while it is still running.
fn takeNamesLaidOutApart() bool {
    const thread = app.names_thread orelse return true;
    if (!app.names_done.load(.acquire)) return false;
    thread.join();
    app.names_thread = null;
    const font = if (app.name_font) |*loaded| loaded else return true;
    if (app.glyphs_drawn) {
        font.upload();
        return true;
    }
    showNames(font, app.names_shown.?, true);
    app.glyphs_drawn = true;
    app.names_done.store(false, .release);
    app.names_thread = std.Thread.spawn(.{}, drawGlyphsApart, .{font}) catch return true;
    return false;
}

/// Hands names that have been laid out to the renderer.
fn showNames(font: *SdfFont, wanted: Settings.Names, font_changed: bool) void {
    if (app.prepared_countries) |countries| {
        app.countries = countries;
        app.prepared_countries = null;
    }
    font.upload();
    app.renderer.setLabels(app.name_vertices.items);
    if (wanted.display_name == .endonym and font_changed) logMissingEndonyms(font, wanted.capitals);
}

/// Lays out every country's name into `name_vertices`, on whichever thread
/// calls it. The first call also flattens the countries and finds their
/// medial axes, which no setting changes.
fn layOutNames(font: *SdfFont, wanted: Settings.Names) void {
    if (app.countries.len == 0 and app.prepared_countries == null) {
        // The coarse map's outlines are plenty for placing names.
        const countries = labels.prepareCountries(app.names_arena.allocator(), app.gpa, app.meshes[0].world, .country) catch return;
        for (countries, 0..) |*country, index| country.owner = @floatFromInt(index);
        app.prepared_countries = countries;
    }
    const countries = app.prepared_countries orelse app.countries;
    labels.build(app.gpa, &app.name_vertices, countries, font.forLabels(), wanted, name_colors) catch return;
    if (font.full) {
        // The atlas has filled up with glyphs of names as they were under
        // earlier settings. Start it again with only the ones wanted now.
        font.startAgain();
        labels.build(app.gpa, &app.name_vertices, countries, font.forLabels(), wanted, name_colors) catch return;
        if (font.full) std.log.warn("the font atlas is too small for all the names; some are left out", .{});
    }
}

const name_colors: labels.Colors = .{
    .text = style.toBytes(style.name_text),
    .country_fills = &country_fills,
    .medial_axis = style.toBytes(style.name_medial_axis),
    .baseline = style.toBytes(style.name_baseline),
    .bounds = style.toBytes(style.name_bounds),
};

/// The country whose regions' names are laid out: the one drawn as
/// entered, and with none entered the one the cursor is on, so that its
/// names are ready by the time a click enters it.
fn regionNamesCountry() ?[4]u8 {
    if (!app.region_names_shown or !app.settings.names.show) return null;
    if (app.entered_shown) |code| return code;
    const hit = app.hovered orelse return null;
    const feature = app.meshes[1].world.features[hit.feature];
    return if (feature.kind == .country) feature.code else null;
}

/// Stops the regions' names being laid out and forgets the ones that have
/// been. To be called before anything else uses the names' font.
fn dropRegionNames() void {
    app.region_names.clear();
    app.renderer.clearRegionLabels();
    app.largest_region_name = 0;
}

/// Has the names of the regions of the country that wants them laid out
/// (regions.zig does it on a thread of its own), and gives the renderer the
/// ones laid out since the last frame.
fn syncRegionNames() void {
    const names = &app.region_names;
    // The names' thread has the font while it runs.
    if (app.names_thread != null) return;
    const font = if (app.name_font) |*loaded| loaded else return;
    // Names laid out for a country stay until another country wants them.
    if (regionNamesCountry()) |code| if (!std.meta.eql(names.code, @as(?[4]u8, code))) {
        dropRegionNames();
        const view = if (app.flight) |flight| flight.to else app.camera;
        const middle: [2]f32 = .{ @floatCast(std.math.radiansToDegrees(view.lon)), @floatCast(std.math.radiansToDegrees(view.lat)) };
        names.start(code, middle, font.forLabels(), app.settings.names, name_colors);
    };

    const new = names.take() catch return;
    // A glyph the atlas lacked has been drawn into it, if the names'
    // thread could not draw them all beforehand.
    if (names.worker == null) font.upload();
    if (new.len == 0) return;
    app.renderer.addRegionLabels(app.gpa, new) catch {};
    // The country's own name gives way to the largest of its regions' names.
    for (new) |vertex| app.largest_region_name = @max(app.largest_region_name, vertex.size);
}

/// Makes the names' font from the font file of that name.
/// `country_fonts` are the countries that have a font of their own.
fn loadNameFont(name: []const u8, country_fonts: []const Settings.Names.CountryFont) !SdfFont {
    for (app.fonts) |font| {
        if (!std.mem.eql(u8, font.name, name)) continue;
        // A country's font is one of the fallbacks, or is put after them.
        var fallbacks: std.ArrayList([]const u8) = .empty;
        try fallbacks.appendSlice(app.arena, app.fallback_fonts);
        var country_faces: std.ArrayList(SdfFont.CountryFace) = .empty;
        for (country_fonts) |own| {
            const path = for (app.country_fonts) |candidate| {
                if (std.mem.eql(u8, candidate.name, own.font)) break candidate.path;
            } else continue;
            if (std.mem.eql(u8, path, font.path) or own.country.len > 3) continue;
            const index = for (fallbacks.items, 0..) |fallback, i| {
                if (std.mem.eql(u8, fallback, path)) break i;
            } else added: {
                try fallbacks.append(app.arena, path);
                break :added fallbacks.items.len - 1;
            };
            var code: [4]u8 = @splat(0);
            @memcpy(code[0..own.country.len], own.country);
            try country_faces.append(app.arena, .{ .country = code, .face = @intCast(index + 1) });
        }
        // Its glyphs' distance fields are kept from one run to the next.
        const kept = try std.fmt.allocPrint(app.arena, "{s}.sdf", .{font.name});
        var loaded = try SdfFont.init(app.gpa, app.io, font.path, fallbacks.items, try std.fs.path.join(app.arena, &.{ app.exe_dir, "cache", kept }));
        loaded.country_faces = country_faces.items;
        return loaded;
    }
    // A font that this computer lacks: one that every Windows has, and
    // failing that the app's own.
    for ([_][]const u8{ fonts_zig.windows_fallback_name, fonts_zig.default_name }) |instead| {
        if (std.mem.eql(u8, name, instead)) continue;
        for (app.fonts) |font| {
            if (std.mem.eql(u8, font.name, instead)) return loadNameFont(instead, country_fonts);
        }
    }
    return error.FontNotFound;
}

/// Deletes every glyph atlas kept between runs (`SdfFont.save`).
fn deleteKeptAtlases() void {
    const path = std.fs.path.join(app.gpa, &.{ app.exe_dir, "cache" }) catch return;
    defer app.gpa.free(path);
    const folder = std.Io.Dir.cwd().openDir(app.io, path, .{ .iterate = true }) catch return;
    defer folder.close(app.io);
    var entries = folder.iterate();
    while (entries.next(app.io) catch null) |entry| {
        if (entry.kind == .file and std.mem.endsWith(u8, entry.name, ".sdf")) folder.deleteFile(app.io, entry.name) catch {};
    }
}

/// Says which countries keep their English names (seen in a debug build's
/// console).
fn logMissingEndonyms(font: *SdfFont, capitals: bool) void {
    for (app.countries) |country| {
        var line: labels.Line = .{};
        if (country.endonym.len > 0 and !labels.writeEndonym(country, capitals, font.forLabels(), &line)) {
            std.log.info("no font here can write {s}; {s} keeps its English name", .{ country.endonym, country.name });
        }
    }
}

/// Loads or drops the map image whenever the setting naming it has changed
/// (at start-up, by a dropped file, or from the menu).
fn syncMapImage() void {
    const wanted = app.settings.render.map_image;
    if (std.mem.eql(u8, wanted, app.loaded_map_image)) return;
    app.loaded_map_image = wanted;
    app.renderer.setBaseMap(if (wanted.len > 0) loadImage(wanted) catch |err| failed: {
        std.log.err("could not load {s}: {s}", .{ wanted, @errorName(err) });
        // Fall back to the built-in map.
        app.settings.render.map_image = "";
        app.settings.render.borders = true;
        app.loaded_map_image = "";
        break :failed null;
    } else null);
}

fn loadImage(path: []const u8) !texture.Texture {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(app.io, path, app.gpa, .unlimited);
    defer app.gpa.free(bytes);
    return texture.fromFileBytes(app.gpa, bytes, .rgba);
}

fn onCleanup() callconv(.c) void {
    // Quitting in mid-flight keeps the view the flight was headed for.
    const view = if (app.flight) |flight| flight.to else app.camera;
    app.settings.last_view = .{
        .lon_degrees = std.math.radiansToDegrees(view.lon),
        .lat_degrees = std.math.radiansToDegrees(view.lat),
        .altitude = view.altitude(),
        .tilt_degrees = std.math.radiansToDegrees(view.tilt),
        .heading_degrees = std.math.radiansToDegrees(view.heading),
    };
    syncLastEntered();
    saveSettings();
    // Glyphs that came later (regions' names, another display name) are kept too.
    app.region_names.stop();
    if (app.flag_store) |*store| store.deinit();
    if (app.names_thread == null) if (app.name_font) |*font| font.save();
    sg.shutdown();
}

/// `--cloth-log`: a line for each flag on the halyard, twice a second, and
/// the whole log written over cloth.log each time.
fn logCloths(dt: f64, wind: f64) void {
    const log = &app.cloth_log;
    log.elapsed += dt;
    if (log.elapsed < log.next) return;
    log.next = log.elapsed + 0.5;
    for (&app.cursor_actor.hoisted) |*slot| {
        const hoisted = if (slot.*) |*hoisted| hoisted else continue;
        const state = hoisted.cloth.state();
        const line = std.fmt.allocPrint(app.gpa, "{d:.1}s {s} wind {d:.2} met {} folds {} touching {d:.2} clear {d:.2} passing {} hauled {} spread {d:.2}\n", .{
            log.elapsed, std.mem.sliceTo(&hoisted.name, 0), wind, state.met, state.folds, state.touching_for, state.clear_for, state.passing, state.hauled, state.spread,
        }) catch return;
        defer app.gpa.free(line);
        log.text.appendSlice(app.gpa, line) catch return;
    }
    const path = std.fs.path.join(app.gpa, &.{ app.exe_dir, "cloth.log" }) catch return;
    defer app.gpa.free(path);
    std.Io.Dir.cwd().writeFile(app.io, .{ .sub_path = path, .data = log.text.items }) catch {};
}

fn saveSettings() void {
    app.unsaved_for = null;
    settings_zig.save(app.io, app.gpa, app.settings_path, app.settings) catch |err| {
        std.log.err("could not save {s}: {s}", .{ app.settings_path, @errorName(err) });
    };
}

// ---------------------------------------------------------------------------
// Input

fn onEvent(event_ptr: [*c]const sapp.Event) callconv(.c) void {
    const event = event_ptr.*;
    if (event.type == .KEY_DOWN and !isPlusKey(event)) app.plus_key_pasted = false;
    // A press of a mouse button on the globe takes a locked cursor up
    // again, and does nothing else. One on a menu is the menu's, and the
    // cursor stays locked.
    if (event.type == .MOUSE_DOWN and app.cursor_locked != null) {
        app.mouse = .{ event.mouse_x, event.mouse_y };
        if (!overMenu()) {
            app.cursor_locked = null;
            return;
        }
    }
    switch (event.type) {
        .MOUSE_DOWN => if (event.mouse_button == .LEFT) {
            app.mouse = .{ event.mouse_x, event.mouse_y };
            app.input.down = true;
            app.input.shift = event.modifiers & sapp.modifier_shift != 0;
            app.spin = .{ 0, 0 };
            // A click anywhere but on the search box takes the keyboard from
            // it, and one anywhere but on the open number field commits what
            // was typed there.
            if (!app.search.covers(pointerPixels().?)) app.search.focused = false;
            if (!app.menu.query.covers(pointerPixels().?)) app.menu.query.focused = false;
            if (!app.menu.number_entry.covers(pointerPixels().?)) app.menu.number_entry.commit();
            app.pressed_at = null;
            if (overMenu()) {
                app.input.pressed = true;
            } else if (!app.arriving) {
                app.pressed_at = app.mouse;
                app.grabbed = app.camera.pick(cursor().?, aspect());
                app.drag_velocity = .{};
                app.drag_velocity.record(stm.sec(stm.now()), app.camera.lon, app.camera.lat);
                app.zoom_anchor = null;
                callOffFlight();
            }
        } else if (event.mouse_button == .RIGHT) {
            // A right click on the globe leaves the country that was entered.
            app.mouse = .{ event.mouse_x, event.mouse_y };
            if (!overMenu() and !app.arriving) app.entered = null;
        } else if (event.mouse_button == .MIDDLE) {
            app.mouse = .{ event.mouse_x, event.mouse_y };
            if (!overMenu() and !app.arriving) {
                app.tilting = .{ .from = app.mouse.?, .last = app.mouse.? };
                app.spin = .{ 0, 0 };
                callOffFlight();
            }
        },
        .MOUSE_UP => if (event.mouse_button == .LEFT) {
            app.input.down = false;
            if (app.grabbed != null and app.settings.config.spin) app.spin = app.drag_velocity.atRelease(stm.sec(stm.now()), app.camera.lon, app.camera.lat);
            app.grabbed = null;
            // A press and release at one place is a click, not a drag.
            if (app.pressed_at) |pressed| {
                const moved = std.math.hypot(@as(f64, event.mouse_x) - pressed[0], @as(f64, event.mouse_y) - pressed[1]);
                if (moved <= click_slack * sapp.dpiScale()) clickGlobe();
            }
            app.pressed_at = null;
            // A drag that ended outside the window: `MOUSE_LEAVE` came
            // while the button was down, and was passed over.
            if (event.mouse_x < 0 or event.mouse_y < 0 or event.mouse_x >= sapp.widthf() or event.mouse_y >= sapp.heightf()) app.mouse = null;
        } else if (event.mouse_button == .MIDDLE) {
            // A middle click, with no drag, sets the view straight again:
            // from above, north up.
            if (app.tilting) |tilting| {
                const moved = std.math.hypot(@as(f64, event.mouse_x) - tilting.from[0], @as(f64, event.mouse_y) - tilting.from[1]);
                if (moved <= click_slack * sapp.dpiScale()) {
                    app.camera.tilt = 0;
                    app.camera.heading = 0;
                }
            }
            app.tilting = null;
        },
        .MOUSE_MOVE => {
            app.mouse = .{ event.mouse_x, event.mouse_y };
            // The globe is turned as if by its near edge, and laid back
            // as its far edge is pushed away.
            if (app.tilting) |*tilting| {
                const per_pixel = tilt_per_pixel / sapp.dpiScale();
                app.camera.tiltBy((tilting.last[1] - app.mouse.?[1]) * per_pixel, (tilting.last[0] - app.mouse.?[0]) * per_pixel);
                tilting.last = app.mouse.?;
            }
            if (app.grabbed) |point| app.camera.moveUnderCursor(point, cursor().?, aspect());
        },
        .MOUSE_LEAVE => if (!app.input.down) {
            app.mouse = null;
        },
        .MOUSE_SCROLL => if (overMenu()) {
            app.input.wheel += event.scroll_y;
        } else if (!app.arriving) {
            app.target_altitude = std.math.clamp(
                app.target_altitude * std.math.pow(f64, zoom_per_notch, event.scroll_y * app.settings.config.zoom_speed),
                closestAltitude(),
                Camera.max_distance - 1,
            );
            // Zoom toward whatever is under the cursor.
            app.zoom_anchor = null;
            if (cursor()) |at| {
                if (app.camera.pick(at, aspect())) |point| app.zoom_anchor = .{ .point = point, .cursor = at };
            }
            app.spin = .{ 0, 0 };
            callOffFlight();
        },
        // A "+" that the key press below has not already acted on: one
        // that arrives only as a character, as from an input method
        // editor, which may also make it the fullwidth form.
        .CHAR => if (app.menu.number_entry.editing != null) {
            app.menu.number_entry.insert(event.char_code);
        } else if (app.menu.overlay.typing()) {
            app.menu.overlay.insert(event.char_code);
        } else if (app.menu.query.focused) {
            app.menu.query.insert(event.char_code);
        } else if (app.plus_key_pasted and (event.char_code == '+' or event.char_code == 0xFF0B)) {
            app.plus_key_pasted = false;
        } else if (app.search.focused) {
            app.search.insert(event.char_code);
        } else if (event.char_code == '+' or event.char_code == 0xFF0B) {
            if (!app.sources.open) pasteIntoSearch();
        },
        // Sent by sokol on Ctrl+V.
        .CLIPBOARD_PASTED => if (app.menu.number_entry.editing != null) {
            app.menu.number_entry.paste(sapp.getClipboardString());
        } else if (app.menu.query.focused and !app.menu.overlay.typing()) {
            app.menu.query.paste(sapp.getClipboardString());
        } else if (app.search.focused or !app.sources.open) pasteIntoSearch(),
        // "+", vim's name for the clipboard's register, pastes: no place
        // has one in its name. It is taken from the key press, whose
        // character sokol gives by the keyboard layout (ToUnicode); the
        // WM_CHAR that follows is then skipped.
        .KEY_DOWN => if (app.menu.number_entry.editing != null) numberKey(event) else if (app.menu.overlay.typing()) listKey(event) else if (app.menu.query.focused) queryKey(event) else if (isPlusKey(event) and !app.search.focused and !app.sources.open) {
            if (!event.key_repeat) pasteIntoSearch();
            app.plus_key_pasted = true;
        } else if (app.search.focused) searchKey(event) else if (app.sources.open) switch (event.key_code) {
            .ESCAPE => app.sources.open = false,
            .UP => app.sources.press(.up),
            .DOWN => app.sources.press(.down),
            .PAGE_UP => app.sources.press(.page_up),
            .PAGE_DOWN, .SPACE => app.sources.press(.page_down),
            .HOME => app.sources.press(.home),
            .END => app.sources.press(.end),
            .F11 => sapp.toggleFullscreen(),
            else => {},
        } else globeKey(event),
        // Whatever has the keyboard by now: a key that turns the globe is
        // up, and with the window out of focus its release is not heard of.
        .KEY_UP => switch (event.key_code) {
            .A, .LEFT => app.turning[0] = false,
            .D, .RIGHT => app.turning[1] = false,
            .W, .UP => app.turning[2] = false,
            .S, .DOWN => app.turning[3] = false,
            else => {},
        },
        // Nor is the release of the mouse's button: sokol does not keep
        // the mouse captured, so what was held is let go of here.
        .UNFOCUSED => {
            app.turning = @splat(false);
            app.grabbed = null;
            app.pressed_at = null;
            app.input.down = false;
            app.menu.held = null;
            app.sources.held = null;
        },
        .FILES_DROPPED => useMapImage(sapp.getDroppedFilePath(0)),
        else => {},
    }
}

/// A key pressed while the globe has the keyboard. A key held down turns
/// the globe for as long as it is; every other key acts once for a press,
/// not again as it repeats, and a letter only without Ctrl or Alt.
fn globeKey(event: sapp.Event) void {
    const with_ctrl_or_alt = event.modifiers & (sapp.modifier_ctrl | sapp.modifier_alt) != 0;
    switch (event.key_code) {
        .LEFT => app.turning[0] = true,
        .RIGHT => app.turning[1] = true,
        .UP => app.turning[2] = true,
        .DOWN => app.turning[3] = true,
        .A => if (!with_ctrl_or_alt) {
            app.turning[0] = true;
        },
        .D => if (!with_ctrl_or_alt) {
            app.turning[1] = true;
        },
        .W => if (!with_ctrl_or_alt) {
            app.turning[2] = true;
        },
        .S => if (!with_ctrl_or_alt) {
            app.turning[3] = true;
        },
        else => if (!event.key_repeat) switch (event.key_code) {
            // What the menu's options are searched for goes first.
            .ESCAPE => if (app.menu.open and app.menu.query.text().len > 0) {
                app.menu.query.clear();
            } else if (app.menu.open or app.shortcuts.open) {
                app.menu.open = false;
                app.shortcuts.open = false;
            } else if (app.entered != null) {
                app.entered = null;
            } else sapp.requestQuit(),
            .F11 => sapp.toggleFullscreen(),
            // "?" is the list of shortcuts, "/" under it the search.
            .SLASH => if (event.modifiers & sapp.modifier_shift != 0) {
                app.shortcuts.open = !app.shortcuts.open;
                if (app.shortcuts.open) app.menu.open = false;
            } else app.search.focus(true),
            .O => if (!with_ctrl_or_alt) {
                app.menu.open = !app.menu.open;
                if (app.menu.open) app.shortcuts.open = false;
            },
            .F => if (event.modifiers & sapp.modifier_ctrl != 0) app.search.focus(true),
            .B => if (!with_ctrl_or_alt) flip(&app.settings.render.borders),
            .T => if (!with_ctrl_or_alt) flip(&app.settings.render.terrain_lighting),
            // Sets the view straight: from above, north up.
            ._0 => if (!with_ctrl_or_alt and !app.arriving) {
                callOffFlight();
                app.camera.tilt = 0;
                app.camera.heading = 0;
            },
            .P => if (!with_ctrl_or_alt) {
                app.pinned = !app.pinned;
                applyAlwaysOnTop();
            },
            .L => if (!with_ctrl_or_alt) {
                app.cursor_locked = if (app.cursor_locked == null) app.mouse else null;
                app.grabbed = null;
                app.pressed_at = null;
            },
            else => {},
        },
    }
}

/// The most of the clipboard that is read, in bytes of UTF-8. Text longer
/// than this is not a place's name, and sokol gives none of it.
const clipboard_size = 4096;

fn pasteIntoSearch() void {
    app.search.paste(sapp.getClipboardString());
}

/// Puts a field's selected text on the clipboard.
fn copy(selected: []const u8) void {
    if (selected.len == 0) return;
    var buffer: [places_zig.longest_typed + 1]u8 = undefined;
    @memcpy(buffer[0..selected.len], selected);
    buffer[selected.len] = 0;
    sapp.setClipboardString(buffer[0..selected.len :0]);
}

const ClipboardKey = enum { copy, cut, paste };

/// The clipboard command that a key press is, if it is one: Ctrl+C or
/// Ctrl+Insert, Ctrl+X or Shift+Delete, Shift+Insert. A key held down does
/// not repeat them. Ctrl+V arrives as sokol's CLIPBOARD_PASTED.
fn clipboardKey(event: sapp.Event) ?ClipboardKey {
    const shift = event.modifiers & sapp.modifier_shift != 0;
    const ctrl = event.modifiers & sapp.modifier_ctrl != 0;
    if (event.key_repeat) return null;
    return switch (event.key_code) {
        .C => if (ctrl) .copy else null,
        .X => if (ctrl) .cut else null,
        .DELETE => if (shift) .cut else null,
        .INSERT => if (shift) .paste else if (ctrl) .copy else null,
        else => null,
    };
}

/// Carries out a clipboard command on the search box, a number field or
/// the box that options are searched by.
fn clipboard(field: anytype, key: ClipboardKey) void {
    if (key != .paste) copy(field.selected());
    switch (key) {
        .copy => {},
        .cut => field.cut(),
        .paste => field.paste(sapp.getClipboardString()),
    }
}

/// Whether the key pressed types "+" on this keyboard layout (Shift+= on
/// a US one, or the keypad's plus).
fn isPlusKey(event: sapp.Event) bool {
    const with_ctrl_or_alt = event.modifiers & (sapp.modifier_ctrl | sapp.modifier_alt) != 0;
    return event.char_code == '+' and !with_ctrl_or_alt;
}

/// The key of a single-line edit control that `event` is, if it is one.
fn editKey(event: sapp.Event) ?text_field.Key {
    const shift = event.modifiers & sapp.modifier_shift != 0;
    const ctrl = event.modifiers & sapp.modifier_ctrl != 0;
    return switch (event.key_code) {
        .LEFT => .left,
        .RIGHT => .right,
        .HOME => .home,
        .END => .end,
        .BACKSPACE => .backspace,
        .DELETE => if (shift) null else .delete,
        .A => if (ctrl) .select_all else null,
        .Z => if (!ctrl) null else if (shift) .redo else .undo,
        .Y => if (ctrl) .redo else null,
        else => null,
    };
}

fn editModifiers(event: sapp.Event) text_field.Modifiers {
    return .{ .shift = event.modifiers & sapp.modifier_shift != 0, .word = event.modifiers & sapp.modifier_ctrl != 0 };
}

/// A key pressed while the search box has the keyboard: the keys of a
/// single-line edit control, with Up, Down and Enter for the list of
/// matches.
fn searchKey(event: sapp.Event) void {
    const box = &app.search;
    if (clipboardKey(event)) |key| return clipboard(box, key);
    if (editKey(event)) |key| return box.press(.{ .edit = key }, editModifiers(event));
    switch (event.key_code) {
        .ESCAPE => box.focused = false,
        .ENTER, .KP_ENTER => box.press(.enter, .{}),
        .UP => box.press(.up, .{}),
        .DOWN => box.press(.down, .{}),
        .F11 => sapp.toggleFullscreen(),
        else => {},
    }
}

/// A key pressed while a dropdown's list is open that has a field to type
/// in: the keys of a single-line edit control; Enter picks the first
/// option listed and Escape shuts the list.
fn listKey(event: sapp.Event) void {
    const list = &app.menu.overlay;
    if (editKey(event)) |key| return list.press(key, editModifiers(event));
    switch (event.key_code) {
        .ESCAPE => list.open = null,
        .ENTER, .KP_ENTER => list.take_first = true,
        .UP => list.step(-1),
        .DOWN => list.step(1),
        .F11 => sapp.toggleFullscreen(),
        else => {},
    }
}

/// A key pressed while a number field of the menu is open for typing:
/// the keys of a single-line edit control; Enter or Tab commits what was
/// typed and Escape discards it.
fn numberKey(event: sapp.Event) void {
    const entry = &app.menu.number_entry;
    if (clipboardKey(event)) |key| return clipboard(entry, key);
    if (editKey(event)) |key| return entry.press(key, editModifiers(event));
    switch (event.key_code) {
        .ESCAPE => entry.cancel(),
        .ENTER, .KP_ENTER, .TAB => entry.commit(),
        .F11 => sapp.toggleFullscreen(),
        else => {},
    }
}

/// A key pressed while the box that the menu's options are searched by
/// has the keyboard: the keys of a single-line edit control; Escape
/// empties the box, and gives the keyboard up if it is empty.
fn queryKey(event: sapp.Event) void {
    const query = &app.menu.query;
    if (clipboardKey(event)) |key| return clipboard(query, key);
    if (editKey(event)) |key| return query.press(key, editModifiers(event));
    switch (event.key_code) {
        .ESCAPE => if (query.text().len > 0) query.clear() else {
            query.focused = false;
        },
        .F11 => sapp.toggleFullscreen(),
        else => {},
    }
}

/// Keyboard shortcut for an on/off setting.
fn flip(setting: *bool) void {
    setting.* = !setting.*;
    app.unsaved_for = 0;
}

fn aspect() f64 {
    return sapp.widthf() / sapp.heightf();
}

/// The mouse in framebuffer pixels from the top-left corner, or null when
/// it is outside the window. The menus go by this, whether the app's
/// cursor is locked or not.
fn pointerPixels() ?[2]f32 {
    if (app.options.fixed_cursor) |fixed| {
        var at = [2]f64{ fixed[0] * sapp.widthf(), fixed[1] * sapp.heightf() };
        if (app.options.cursor_circle) |circle| {
            const angle = std.math.tau * app.clock / circle[1];
            at[0] += circle[0] * sapp.heightf() * @cos(angle);
            at[1] -= circle[0] * sapp.heightf() * @sin(angle);
        }
        return .{ @floatCast(at[0]), @floatCast(at[1]) };
    }
    const mouse = app.mouse orelse return null;
    return .{ @floatCast(mouse[0]), @floatCast(mouse[1]) };
}

/// The app's cursor in framebuffer pixels from the top-left corner: where
/// it is locked, or else the mouse. The globe goes by this.
fn mousePixels() ?[2]f32 {
    if (app.options.fixed_cursor == null) if (app.cursor_locked) |locked| return .{ @floatCast(locked[0]), @floatCast(locked[1]) };
    return pointerPixels();
}

/// The cursor in normalised device coordinates (-1..1, y up), or null when
/// it is outside the window.
fn cursor() ?[2]f64 {
    const mouse = mousePixels() orelse return null;
    return .{ mouse[0] / sapp.widthf() * 2 - 1, 1 - mouse[1] / sapp.heightf() * 2 };
}

/// Whether the mouse is the menu's business, or the search box's, or the
/// sources dialogue's (all of it, while that is open), rather than the
/// globe's.
fn overMenu() bool {
    if (app.sources.open or app.sources.held != null) return true;
    if (app.menu.held != null) return true;
    return controlsCover(pointerPixels() orelse return false);
}

/// Whether the app's cursor is under a menu, and so not drawn on the
/// globe. A locked cursor is not where the mouse is: what the mouse holds
/// or is over does not hide it.
fn cursorOverMenu() bool {
    if (app.cursor_locked == null) return overMenu();
    if (app.sources.open) return true;
    return controlsCover(mousePixels() orelse return false);
}

fn controlsCover(at: [2]f32) bool {
    return app.menu.covers(at) or app.search.covers(at) or app.shortcuts.covers(at) or app.pin.covers(at);
}

/// Draws the system's arrow over the app's own cursor at `at`, the more
/// opaque the nearer the menus are, so that the arrow which the cursor
/// becomes on reaching them is seen coming and can be aimed.
fn drawArrow(at: [2]f32) void {
    var nearest = std.math.inf(f32);
    for ([_]canvas_zig.Rect{
        app.menu.gear_area,        app.menu.panel_area,      app.search.bar_area, app.search.list_area,
        app.shortcuts.button_area, app.shortcuts.panel_area, app.pin.button_area,
    }) |area| {
        if (area.w > 0 and area.h > 0) nearest = @min(nearest, area.distance(at));
    }
    const opacity = 1 - nearest / (menu_zig.reveal_distance * sapp.dpiScale());
    if (!(opacity > 0)) return;
    if (app.arrow == null) {
        app.arrow = &.{};
        const shape = cursor_shape.read(app.gpa, cursor_shape.systemArrow(), sapp.dpiScale()) catch return;
        defer shape.deinit(app.gpa);
        app.arrow = shape.runs(app.arena) catch return;
        app.arrow_hot_spot = shape.hot_spot;
    }
    const corner = [2]f32{ @round(at[0]) - app.arrow_hot_spot[0], @round(at[1]) - app.arrow_hot_spot[1] };
    for (app.arrow.?) |run| {
        var color: canvas_zig.Color = undefined;
        for (&color, run.rgba) |*channel, byte| channel.* = @as(f32, @floatFromInt(byte)) / 255;
        color[3] *= opacity;
        app.canvas.rect(.{ .x = corner[0] + @as(f32, @floatFromInt(run.x)), .y = corner[1] + @as(f32, @floatFromInt(run.y)), .w = @floatFromInt(run.length), .h = 1 }, color);
    }
}

// ---------------------------------------------------------------------------
// Each frame

fn onFrame() callconv(.c) void {
    // The frame before this one has been presented, if there was one.
    if (sapp.frameCount() > 0) first_paint.end();
    app.pacer.begin(stm.sec(stm.now()));
    const dt = sapp.frameDuration();
    app.clock += dt;
    finishLoadingHeights();
    syncSatellite();
    syncSatelliteTiles();
    syncHeightTiles();
    prefetchFlags(dt);
    syncMapImage();
    update(dt);
    if (app.flight == null) app.arriving = false;
    const motion = openingMotion();

    app.canvas.clear();
    app.canvas.panel_surface = math.toFloat4(app.settings.panels.surface_color orelse style.panel_surface, @floatCast(app.settings.panels.opacity));
    app.canvas.highlight = math.toFloat4(app.settings.panels.highlight_color orelse style.panelHighlight(app.settings.panels.surface_color orelse style.panel_surface), 1);
    drawCities(@floatCast(dt));
    drawNameTag();
    if (app.settings.config.show_fps) drawFrameRate(dt);
    app.input.mouse = pointerPixels();
    // The list of places found lies over the menu, which is not to react
    // to a mouse that is on the list.
    var menu_input = app.input;
    if (app.input.mouse) |mouse| {
        if (app.search.list_area.contains(mouse)) menu_input = .{ .down = app.input.down };
    }
    // Nor is anything under the sources dialogue.
    const under_dialogue: ui.Input = .{ .down = app.input.down };
    if (app.sources.open) menu_input = under_dialogue;
    const controls_wanted = !app.settings.config.hide_ui or app.menu.open or app.menu.held != null or app.shortcuts.open or
        app.search.isOpen() or menu_zig.nearControls(app.input.mouse, sapp.dpiScale());
    ui.ease(&app.controls_reveal, if (controls_wanted) 1 else 0, menu_zig.animation_speed, @floatCast(dt));
    app.menu.reveal = app.controls_reveal;
    app.search.reveal = app.controls_reveal;
    app.shortcuts.reveal = app.controls_reveal;
    app.pin.reveal = app.controls_reveal;
    // The menu and the list of shortcuts open in the same place, so one
    // at a time: whichever was opened last.
    const menu_was_open = app.menu.open;
    var changed = app.menu.frame(&app.canvas, menu_input, @floatCast(dt), sapp.dpiScale(), .{ sapp.widthf(), sapp.heightf() }, &app.settings, app.menu_lists);
    // An input method editor is only wanted while a name is being typed.
    ime.setEnabled(app.search.focused);
    app.search.composing = ime.composition();
    const search = app.settings.search;
    const found = app.search.frame(&app.canvas, if (app.sources.open) under_dialogue else app.input, @floatCast(dt), sapp.dpiScale(), app.places, .{
        .countries = search.countries,
        .continents = search.continents,
        .oceans = search.oceans,
        .seas = search.seas,
        .lakes = search.lakes,
        .regions = search.regions,
        .cities = search.cities and app.settings.cities.show,
        .endonyms = search.endonyms,
    }, @intFromFloat(std.math.clamp(search.most_matches, 1, 100)), search.keep_name);
    if (found) |place| flyTo(app.places[place]);
    if (app.menu.open and !menu_was_open) app.shortcuts.open = false;
    const shortcuts_were_open = app.shortcuts.open;
    app.shortcuts.frame(&app.canvas, if (app.sources.open) under_dialogue else menu_input, @floatCast(dt), sapp.dpiScale(), app.search.bar_area.right());
    if (app.shortcuts.open and !shortcuts_were_open) app.menu.open = false;
    if (app.pin.frame(&app.canvas, if (app.sources.open) under_dialogue else menu_input, @floatCast(dt), sapp.dpiScale(), app.shortcuts.button_area.right(), app.pinned)) {
        app.pinned = !app.pinned;
        applyAlwaysOnTop();
    }
    app.button_hints.frame(&app.canvas, (if (app.sources.open) under_dialogue else menu_input).mouse, &.{
        .{ .area = app.menu.gear_area, .hint = "(O) Options" },
        .{ .area = if (app.search.isOpen()) .{} else app.search.bar_area, .hint = "(/, Ctrl+F) Search" },
        .{ .area = app.shortcuts.button_area, .hint = "(?) Keyboard shortcuts" },
        .{ .area = app.pin.button_area, .hint = "(P) Pin" },
    }, @floatCast(dt), sapp.dpiScale(), .{ sapp.widthf(), sapp.heightf() });
    const composing_area = app.search.composing_area;
    ime.setTextArea(composing_area.x, composing_area.y, composing_area.w, composing_area.h);

    // Drawn last, over everything. The click on the menu's button that
    // opens it is acted on after this frame's `frame`, so that the dialogue
    // does not take the same click for one outside its panel and close.
    if (app.sources.frame(&app.canvas, app.input, @floatCast(dt), sapp.dpiScale(), .{ sapp.widthf(), sapp.heightf() })) |address| openInBrowser(address);
    sapp.setMouseCursor(if (app.sources.over_link)
        .POINTING_HAND
    else if (app.search.over_text or app.menu.number_entry.cursor == .text)
        .IBEAM
    else if (app.menu.number_entry.cursor == .scrub)
        .RESIZE_EW
    else
        .DEFAULT);
    if (app.menu.sources_requested) {
        app.menu.sources_requested = false;
        app.sources.open = true;
    }
    if (app.menu.settings_file_requested) |wanted| {
        app.menu.settings_file_requested = null;
        if (transferSettings(wanted == .save, wanted == .reset)) changed = true;
        // The dialogue took the release of the button.
        app.input.down = false;
        app.menu.held = null;
    }
    app.input.pressed = false;
    app.input.wheel = 0;

    // Save changes once they pause, rather than on every step of a number being scrubbed.
    if (changed) app.unsaved_for = 0;
    syncLastEntered();
    if (app.unsaved_for) |waited| {
        app.unsaved_for = waited + dt;
        if (waited > 0.4 and !app.input.down) saveSettings();
    }

    syncNames();
    syncRegionNames();
    const cursor_drawn = syncCursor(dt);
    if (cursor_drawn) |model| if (model.drawn) drawArrow(model.pointer);
    app.font.upload();
    const entered = enteredFrame();
    app.renderer.draw(.{
        .camera = app.camera,
        .mesh = currentMesh(),
        .entered = entered,
        .settings = &app.settings,
        .name_atlas = if (app.name_font) |font| (if (app.settings.names.show) font.texture else null) else null,
        .width = sapp.widthf(),
        .height = sapp.heightf(),
        .dpi_scale = sapp.dpiScale(),
        .canvas = &app.canvas,
        .font = &app.font,
        .cursor = cursor_drawn,
        .motion = motion,
    });

    // Everything is drawn; sokol presents it when this returns.
    if (app.settings.config.cap_frame_rate and app.pacer.tooSoon(stm.sec(stm.now()))) frame_pacing.waitForRefresh();
    app.pacer.end(stm.sec(stm.now()));
}

/// What the cursor looks like. Over the globe the app draws its own in
/// place of the system's (the "Model cursor" setting): a country's flag,
/// a paper boat on water, a crab on the sea floor.
const CursorLook = union(enum) {
    /// The system's cursor, as `cursor_shape.showing` identifies it.
    system: usize,
    /// The flagpole, with the flag of the country with this code
    /// (`wf.Feature.code`) and, under it, that of the region with this
    /// Wikidata item (`wf.Feature.item`); 0 for no region. A country
    /// whose flag is not in the assets has the pole with no flag on it.
    flag: struct { code: [4]u8, region: u32 = 0 },
    /// A boat that flies the flag of the country with the code `home` as
    /// its ensign and that of `host` as its courtesy flag; a code of
    /// zeros for none.
    boat: struct { home: [8]u8, host: [4]u8 },
    crab,
};

/// The Wikidata item of the region at a place in the country with `code`,
/// if that is the country that has been entered; otherwise 0.
fn regionItem(code: [4]u8, lon_lat: [2]f64) u32 {
    const entered = app.entered_shown orelse return 0;
    if (!std.mem.eql(u8, &entered, &code)) return 0;
    // A country that the user has left has no region's flag from that
    // moment, though its regions are still drawn as they fade.
    const wanted = app.entered orelse return 0;
    if (!std.mem.eql(u8, &wanted, &entered)) return 0;
    const region = picking.pickRegion(app.regions, code, @floatCast(lon_lat[0]), @floatCast(lon_lat[1])) orelse return 0;
    return app.regions.features[region].item;
}

/// The cursor for what the mouse is on now.
fn wantedCursor() CursorLook {
    // A pretended cursor is the arrow. (The window's own cursor is no
    // guide then: with no real mouse over it, it is still the hourglass
    // that Windows gives a program as it starts.)
    const system: CursorLook = .{ .system = if (app.options.fixed_cursor != null) cursor_shape.systemArrow() else cursor_shape.showing() };
    if (!app.settings.cursor.model or cursorOverMenu()) return system;
    const at = cursor() orelse return system;
    const point = app.camera.pick(at, aspect()) orelse return system;

    // On the opening flight the pole stands bare, over land and water
    // alike: what passes under the mouse on the way is not pointed at,
    // and the flag goes up as the flight lands (`prefetchFlags`).
    if (app.arriving) return .{ .flag = .{ .code = @splat(0) } };
    const lon_lat = camera_zig.toLonLatDegrees(point);
    const world = app.meshes[1].world;
    // A boat is of the user's home country, and its courtesy flag is
    // that of the country whose flag the cursor last was.
    const boat: CursorLook = .{ .boat = .{ .home = homeCode(app.settings.cursor.home_country), .host = app.cursor_host } };
    const water: CursorLook = if (app.settings.render.sea_floor) .crab else boat;
    const hit = picking.pick(world, @floatCast(lon_lat[0]), @floatCast(lon_lat[1])) orelse return water;
    const feature = &world.features[hit.feature];
    return switch (feature.kind) {
        // A country with no code has no flag: its pole is bare.
        .country => .{ .flag = .{ .code = feature.code, .region = regionItem(feature.code, lon_lat) } },
        // A lake has no floor in the height map: it is always water.
        .lake => boat,
        .sea => water,
        .region => system, // not in a map file
    };
}

/// Keeps the cursor the one for what the mouse is on: moves its model on
/// by `dt` seconds and builds it for the renderer, and hides the system's
/// cursor while the app draws its own. Null while the mouse is not on
/// the globe.
/// For how long the mouse has to be on water before a flag gives way to
/// a crab, and on land before a crab gives way to a flag, in seconds.
const crab_delay = 0.1;

fn syncCursor(dt: f64) ?renderer_zig.Cursor {
    const wanted = wantedCursor();
    if (std.meta.eql(wanted, app.cursor_look)) {
        app.cursor_look_awaited = 0;
    } else {
        // A look gives way to another at once: between the flag and the
        // boat the model itself goes over by degrees
        // (`cursor_model.Actor`), and goes back from wherever it has got
        // to. The crab is there or is not, so a flag carried over a
        // little water stays a flag, and a crab that brushes a shore
        // stays a crab.
        const lands = wanted == .flag or app.cursor_look == .flag;
        const crawls = wanted == .crab or app.cursor_look == .crab;
        app.cursor_look_awaited += dt;
        if (!(lands and crawls) or app.cursor_look_awaited >= crab_delay) {
            app.cursor_look_awaited = 0;
            app.cursor_look = wanted;
            setCursorLook(wanted);
        }
    }
    const pointer = pointerOnGlobe();
    // The mouse itself is seen while the app's cursor is locked in its
    // place, since it is then somewhere else.
    sapp.showMouse(app.cursor_model == null or pointer == null or app.cursor_locked != null);
    const at = pointer orelse {
        app.cursor_actor.forget();
        return null;
    };

    const settings = app.settings.cursor;
    const render = app.settings.render;
    const space = cursor_model.Space.at(app.camera, .{ at[0], at[1] }, .{ sapp.widthf(), sapp.heightf() }, lamp_zig.position(render.lamp_direction, render.lamp_height));
    if (app.cursor_model) |look| {
        const place = app.camera.pick(cursor().?, aspect()) orelse return null;
        const options: cursor_model.Options = .{
            .scale = sapp.dpiScale() * std.math.clamp(settings.size, 0.5, 20),
            .wind = std.math.clamp(settings.wind, 0, 10),
            .wind_direction = settings.wind_direction,
            .halyard_side = settings.halyard_side,
            .show_air = settings.show_air,
            .turbulence = std.math.clamp(settings.turbulence, 0, 10),
            .gravity = std.math.clamp(settings.gravity, 0, 5),
            .simulation_speed = std.math.clamp(settings.simulation_speed, 0.05, 2),
            .hoist_time = settings.region_hoist_time,
            .wind_variation = std.math.clamp(settings.wind_variation, 0, 5),
            .wind_veer = std.math.clamp(settings.wind_veer, 0, 5),
            .air_density = std.math.clamp(settings.air_density, 0, 20),
            .air_cells = @intFromFloat(std.math.clamp(@round(settings.air_cells), 8, 32)),
            .pole_obstructs_air = settings.pole_obstructs_air,
            .cloth_columns = @intFromFloat(std.math.clamp(@round(settings.cloth_columns), 3, @import("cloth.zig").most_columns)),
            .fabric = .{
                .weight = std.math.clamp(settings.cloth_weight, 0.05, 20),
                .stiffness = std.math.clamp(settings.cloth_stiffness, 0, 1),
                .stretch = std.math.clamp(settings.cloth_stretch, 0, 1),
                .halyard_slack = std.math.clamp(settings.halyard_slack, 0, 1),
            },
            .cleat_height = std.math.clamp(settings.cleat_height, 0, cursor_model.highest_cleat),
            .pole_height = settings.pole_height,
            .pole_diameter = settings.pole_diameter,
            .pole_top_diameter = settings.pole_top_diameter,
            .pole_taper = settings.pole_taper,
            .finial = settings.finial,
            .finial_diameter = settings.finial_scale,
            .halyard_diameter = settings.halyard_diameter,
            .pole_model = if (app.pole_model) |*model| model else null,
            .turn = std.math.clamp(settings.turn_speed, 0, 20),
            .tow = std.math.clamp(settings.turn_travel, 0, 100),
            .still = app.arriving,
        };
        app.cursor_actor.update(look, space, place, dt, options);
        if (app.options.cloth_log) logCloths(dt, settings.wind);
        app.cursor_actor.build(&app.cursor_mesh, look, space, options);
        return .{
            .pointer = at,
            .space = space,
            .vertices = app.cursor_mesh.vertices.items,
            .model_count = app.cursor_mesh.modelCount(),
            .tall = space.up,
            .oblique = .at(space, settings.slant),
            .drawn = true,
        };
    }
    // The system's cursor: a cut-out, for its shadow.
    app.cursor_actor.forget();
    const silhouette = app.cursor_silhouette orelse return null;
    const tall = cursor_model.cutOut(&app.cursor_mesh, silhouette, space, settings.slant) orelse return null;
    return .{ .pointer = at, .space = space, .vertices = app.cursor_mesh.vertices.items, .model_count = app.cursor_mesh.modelCount(), .tall = tall, .drawn = false };
}

/// Makes ready what a look of the cursor needs: the model's texture, or
/// the system cursor's silhouette.
fn setCursorLook(wanted: CursorLook) void {
    app.cursor_model = null;
    app.cursor_silhouette = null;
    switch (wanted) {
        .crab => {
            app.renderer.setCursorPicture(app.gpa, null, .{ 0, 0 }) catch {};
            app.cursor_model = .crab;
            return;
        },
        .boat => |flown| {
            // The boat flies the flag of its home as its ensign and under
            // it, as a courtesy flag, that of the country that was last
            // pointed at. In its home country's waters, and with no
            // country pointed at yet, it flies the one flag. A home that
            // has no flag, as Antarctica has none, flies Earth's.
            const home = std.mem.sliceTo(&flown.home, 0);
            const host = std.mem.sliceTo(&flown.host, 0);
            const own = homeFlag().file;
            const courtesy: FlagFile = .country(host);
            var files: [cursor_model.roles]FlagFile = @splat(.{});
            if (courtesy.readable() and !std.mem.eql(u8, home, host)) {
                files[@intFromEnum(cursor_model.Role.ensign)] = own;
                files[@intFromEnum(cursor_model.Role.country)] = courtesy;
            } else {
                files[@intFromEnum(cursor_model.Role.country)] = own;
            }
            app.cursor_model = .{ .boat = flyFlags(files) };
            return;
        },
        .flag => |flag| {
            if (flag.code[0] != 0) app.cursor_host = flag.code;
            var files: [cursor_model.roles]FlagFile = @splat(.{});
            files[@intFromEnum(cursor_model.Role.country)] = .country(std.mem.sliceTo(&flag.code, 0));
            files[@intFromEnum(cursor_model.Role.region)] = .region(flag.region);
            // Where no flag is in the assets, the pole stands bare.
            app.cursor_model = .{ .flag = flyFlags(files) orelse .{} };
            return;
        },
        .system => {},
    }
    // The system's cursor. Its silhouette goes into the alpha channel of
    // a white texture.
    app.renderer.setCursorPicture(app.gpa, null, .{ 0, 0 }) catch {};
    const showing = switch (wanted) {
        .system => |showing| showing,
        else => cursor_shape.showing(),
    };
    const shape = cursor_shape.read(app.gpa, showing, sapp.dpiScale()) catch return;
    defer shape.deinit(app.gpa);
    const rgba = app.gpa.alloc(u8, shape.coverage.len * 4) catch return;
    defer app.gpa.free(rgba);
    for (shape.coverage, 0..) |covered, pixel| rgba[pixel * 4 ..][0..4].* = .{ 255, 255, 255, covered };
    app.renderer.setCursorPicture(app.gpa, rgba, .{ shape.side, shape.side }) catch return;
    app.cursor_silhouette = .{ .side = @floatFromInt(shape.side), .hot_spot = .{ shape.hot_spot[0], shape.hot_spot[1] }, .body = .{ shape.body[0], shape.body[1] } };
}

/// A flag's picture from its file in the assets, with its edge darkened.
fn decodeFlag(name: []const u8) !texture.Pixels {
    const bytes = try readAsset(name);
    defer app.gpa.free(bytes);
    const flag = try texture.decode(app.gpa, bytes);
    cursor_model.edgeFlag(flag.rgba, flag.size);
    return flag;
}

/// The flag of the "home_country" setting, or Earth's for a home that has
/// none, and its picture.
const HomeFlag = struct {
    code: [8]u8,
    file: FlagFile,
    pixels: ?texture.Pixels,
};

/// The home's flag. The boat flies it on every water, so its picture is
/// decoded once and kept for as long as the setting is the same.
fn homeFlag() *const HomeFlag {
    const code = homeCode(app.settings.cursor.home_country);
    if (app.cursor_home_flag) |*kept| {
        if (std.mem.eql(u8, &kept.code, &code)) return kept;
        if (kept.pixels) |pixels| pixels.deinit(app.gpa);
    }
    var file: FlagFile = .country(std.mem.sliceTo(&code, 0));
    var pixels: ?texture.Pixels = decodeFlag(file.path()) catch null;
    if (pixels == null) {
        file = .country("EARTH");
        pixels = decodeFlag(file.path()) catch null;
    }
    app.cursor_home_flag = .{ .code = code, .file = file, .pixels = pixels };
    return &app.cursor_home_flag.?;
}

/// The file of a flag's picture in the assets; no name for no flag.
const FlagFile = struct {
    name: cursor_model.Name = @splat(0),

    /// The flag of the country with a code, or of Earth.
    fn country(code: []const u8) FlagFile {
        var file: FlagFile = .{};
        if (code.len > 0) _ = std.fmt.bufPrint(&file.name, "flags/{s}.png", .{code}) catch {
            file = .{};
        };
        return file;
    }

    /// The flag of the region with a Wikidata item; none for 0.
    fn region(item: u32) FlagFile {
        var file: FlagFile = .{};
        if (item != 0) _ = std.fmt.bufPrint(&file.name, "flags/regions/Q{d}.png", .{item}) catch {
            file = .{};
        };
        return file;
    }

    fn path(file: *const FlagFile) []const u8 {
        return std.mem.sliceTo(&file.name, 0);
    }

    /// Whether there is such a file in the assets.
    fn readable(file: *const FlagFile) bool {
        if (file.path().len == 0) return false;
        const opened = openAsset(file.path()) catch return false;
        opened.close(app.io);
        return true;
    }
};

/// Hands the renderer the flags of the cursor's halyard as one texture:
/// the flag of each role of `wanted`, which is to fly, and the flags that
/// are on the halyard and not among those, which are hauled down under
/// their own pictures. A file that cannot be read is no flag. Null if
/// there is then no flag at all.
fn flyFlags(wanted: [cursor_model.roles]FlagFile) ?cursor_model.Flags {
    const most = cursor_model.most_flags;
    var files: [most]FlagFile = @splat(.{});
    var flown_as: [most]?cursor_model.Role = @splat(null);
    var count: usize = 0;
    for (wanted, 0..) |file, role| {
        if (file.path().len == 0) continue;
        files[count] = file;
        flown_as[count] = @enumFromInt(role);
        count += 1;
    }
    // The last to have come first: what there is no room for is what
    // has been on the halyard longest.
    var names: [most]cursor_model.Name = undefined;
    next: for (app.cursor_actor.onHalyard(&names)) |name| {
        if (count == most) break;
        for (files[0..count]) |file| if (std.mem.eql(u8, &file.name, &name)) continue :next;
        files[count] = .{ .name = name };
        count += 1;
    }
    const home = homeFlag();
    // From the sheet, where every one of them is there or can be put there.
    if (app.flag_store) |*store| sheet: {
        var pinned: [most + 1]cursor_model.Name = undefined;
        for (files[0..count], pinned[0..count]) |file, *name| name.* = file.name;
        pinned[count] = home.file.name;
        const here = cursorLonLat(app.camera, cursor()) orelse [2]f64{ 0, 0 };
        var flags: cursor_model.Flags = .{};
        var any = false;
        for (files[0..count], flown_as[0..count]) |file, role| {
            const picture = store.fetch(file.name, here, pinned[0 .. count + 1]) catch |err| switch (err) {
                error.TooLarge, error.Busy => break :sheet,
                else => continue, // no flag
            };
            flags = if (role) |as| flags.with(as, picture) else flags.keeping(picture);
            any = true;
        }
        if (!any) break :sheet;
        app.renderer.showCursorSheet(store.sheet.texture);
        return flags;
    }
    // The home's flag is the kept picture, which is not freed here.
    var pixels: [most]?texture.Pixels = @splat(null);
    var kept: [most]bool = @splat(false);
    defer for (pixels, kept) |held, borrowed| if (held) |flag| if (!borrowed) flag.deinit(app.gpa);
    var any = false;
    for (files[0..count], pixels[0..count], kept[0..count]) |file, *flag, *borrowed| {
        borrowed.* = std.mem.eql(u8, &file.name, &home.file.name);
        flag.* = if (borrowed.*) home.pixels else decodeFlag(file.path()) catch null;
        any = any or flag.* != null;
    }
    if (any) {
        if (flagSheet(pixels)) |pictures| {
            var flags: cursor_model.Flags = .{};
            for (pictures, files, flown_as) |pictured, file, role| {
                var picture = pictured orelse continue;
                picture.name = file.name;
                flags = if (role) |as| flags.with(as, picture) else flags.keeping(picture);
            }
            return flags;
        } else |_| {}
    }
    app.renderer.setCursorPicture(app.gpa, null, .{ 0, 0 }) catch {};
    return null;
}

/// Where on the globe a place of the window is, in degrees; `at` is as
/// `cursor` gives it.
fn cursorLonLat(camera: Camera, at: ?[2]f64) ?[2]f64 {
    const point = camera.pick(at orelse return null, aspect()) orelse return null;
    return camera_zig.toLonLatDegrees(point);
}

/// Has the flags that the cursor may soon be flying put on the GPU ahead
/// of that (flags.zig): those of the countries, and of the regions of
/// the country that has been entered, under the cursor, close around it,
/// and where it will be shortly if it goes on as it is going. On the
/// opening flight, only the flag of where the mouse will be as it ends.
/// Every frame, outside passes.
fn prefetchFlags(dt: f64) void {
    const store = &(app.flag_store orelse return);
    const at = cursor();
    defer app.flag_cursor_before = at;
    if (!app.settings.cursor.model) return;
    // The opening flight takes no input, so where it ends is known from
    // its start: the one flag got ready meanwhile is that of the place
    // the mouse will be on then, not of what passes under it on the way.
    const landing = if (app.arriving) app.flight else null;
    const camera = if (landing) |flight| flight.to else app.camera;
    const here = cursorLonLat(camera, at) orelse return;
    const before = app.flag_cursor_before orelse at.?;
    // A window's height is 2: the places around the cursor are some
    // twenty pixels from it, and those ahead are where it is in these
    // fractions of a second.
    const around = 0.05;
    const ahead = [_]f64{ 0.1, 0.25, 0.5 };
    const x, const y = at.?;
    var places: [5 + ahead.len][2]f64 = undefined;
    places[0..5].* = .{ .{ x, y }, .{ x + around, y }, .{ x - around, y }, .{ x, y + around }, .{ x, y - around } };
    for (ahead, places[5..]) |seconds, *place| {
        const frames = if (dt > 0) seconds / dt else 0;
        place.* = .{ x + (x - before[0]) * frames, y + (y - before[1]) * frames };
    }
    // The home's flag too, which a boat flies wherever there is water.
    const home = homeFlag().file;
    var wanted: [places.len * 2 + 1]flags_zig.Wanted = undefined;
    wanted[0] = .{ .name = home.name, .near = here };
    var count: usize = @intFromBool(home.path().len > 0);
    const world = app.meshes[1].world;
    for (places[0..if (landing != null) 1 else places.len]) |place| {
        const lon_lat = cursorLonLat(camera, place) orelse continue;
        const hit = picking.pickCountry(world, @floatCast(lon_lat[0]), @floatCast(lon_lat[1])) orelse continue;
        const code = world.features[hit.feature].code;
        for ([_]FlagFile{ .country(std.mem.sliceTo(&code, 0)), .region(regionItem(code, lon_lat)) }) |file| {
            if (file.path().len == 0) continue;
            wanted[count] = .{ .name = file.name, .near = lon_lat };
            count += 1;
        }
    }
    var pinned: [cursor_model.most_flags + 1]cursor_model.Name = undefined;
    const held = app.cursor_actor.onHalyard(pinned[0..cursor_model.most_flags]).len;
    pinned[held] = home.name;
    store.update(wanted[0..count], here, pinned[0 .. held + 1]);
}

/// The "home_country" setting as the name of a flag's file: its letters,
/// or zeros if it is anything but a few letters.
fn homeCode(setting: []const u8) [8]u8 {
    var code: [8]u8 = @splat(0);
    if (setting.len == 0 or setting.len > code.len) return code;
    for (setting) |byte| if (!std.ascii.isAlphabetic(byte)) return code;
    @memcpy(code[0..setting.len], setting);
    return code;
}

/// Hands the renderer the flags' pictures as one texture, one under
/// another, as the texture of the cursor's model. Returned is where each
/// is in it.
fn flagSheet(flags: [cursor_model.most_flags]?texture.Pixels) ![cursor_model.most_flags]?cursor_model.Picture {
    // Each flag's own edge is drawn on into the gap between it and the
    // next and beside the narrower ones, so that the smaller copies of
    // the texture (its mipmaps) do not mix one flag into another.
    const gap = 16;
    var size: [2]u32 = .{ 0, 0 };
    var tops: [cursor_model.most_flags]u32 = undefined;
    for (flags, &tops) |held, *top| {
        const flag = held orelse continue;
        if (size[1] != 0) size[1] += gap;
        top.* = size[1];
        size = .{ @max(size[0], flag.size[0]), size[1] + flag.size[1] };
    }
    const sheet = try app.gpa.alloc(u8, @as(usize, size[0]) * size[1] * 4);
    defer app.gpa.free(sheet);
    var pictures: [cursor_model.most_flags]?cursor_model.Picture = @splat(null);
    const width: f32 = @floatFromInt(size[0]);
    const height: f32 = @floatFromInt(size[1]);
    for (flags, tops, &pictures) |held, top, *picture| {
        const flag = held orelse continue;
        // Its rows, and half of the gap above it and below it.
        const from = if (top == 0) 0 else top - gap / 2;
        const to = @min(top + flag.size[1] + gap / 2, size[1]);
        for (from..to) |y| {
            const row = @min(y -| top, flag.size[1] - 1);
            for (0..size[0]) |x| {
                const source = (row * flag.size[0] + @min(x, flag.size[0] - 1)) * 4;
                sheet[(y * size[0] + x) * 4 ..][0..4].* = flag.rgba[source..][0..4].*;
            }
        }
        picture.* = .{
            .aspect = @as(f64, @floatFromInt(flag.size[0])) / @as(f64, @floatFromInt(flag.size[1])),
            .uv = .{ 0, @as(f32, @floatFromInt(top)) / height, @as(f32, @floatFromInt(flag.size[0])) / width, @as(f32, @floatFromInt(top + flag.size[1])) / height },
        };
    }
    try app.renderer.setCursorPicture(app.gpa, sheet, size);
    return pictures;
}

/// The cursor in framebuffer pixels while it points at the globe: not at
/// the menu, the search box or the sky.
fn pointerOnGlobe() ?[2]f32 {
    if (cursorOverMenu()) return null;
    const at = cursor() orelse return null;
    if (app.camera.pick(at, aspect()) == null) return null;
    return mousePixels();
}

fn currentMesh() *const MapMesh {
    return &app.meshes[if (app.camera.altitude() < detail_altitude) 1 else 0];
}

/// How far the mouse may move between press and release, in logical
/// pixels, for the two to be a click.
const click_slack = 4;
/// How far a middle-button drag tilts or turns the view, in radians for
/// each logical pixel.
const tilt_per_pixel = 0.005;

/// A click on the globe enters the country there, if none has been
/// entered. With one entered, a click anywhere outside it only leaves it:
/// entering another country takes a second click. A lake counts as the
/// country it lies in.
fn clickGlobe() void {
    const was = app.entered;
    app.entered = null;
    const point = app.camera.pick(cursor() orelse return, aspect()) orelse return;
    const lon_lat = camera_zig.toLonLatDegrees(point);
    const world = app.meshes[1].world;
    const hit = picking.pickCountry(world, @floatCast(lon_lat[0]), @floatCast(lon_lat[1])) orelse return;
    const code = world.features[hit.feature].code;
    if (was) |entered| if (!std.mem.eql(u8, &entered, &code)) return;
    app.entered = code;
}

/// Brings the country that is drawn as entered toward the one the user
/// has entered: what was entered fades out, then what is fades in.
fn updateEntered(dt: f32) void {
    const wanted: ?[4]u8 = app.entered;
    const same = if (wanted) |code| (if (app.entered_shown) |shown| std.mem.eql(u8, &code, &shown) else false) else app.entered_shown == null;
    const step = if (style.enter_time > 0) dt / style.enter_time else 1;
    if (same) {
        if (wanted != null) app.entered_amount = @min(1, app.entered_amount + step);
        return;
    }
    app.entered_amount = @max(0, app.entered_amount - step);
    if (app.entered_amount > 0) return;
    app.region_mesh.enter(app.gpa, wanted) catch |err| {
        std.log.err("could not show the regions of a country: {s}", .{@errorName(err)});
        app.entered = null;
        app.entered_shown = null;
        return;
    };
    app.entered_shown = wanted;
}

/// The padded code of the country that the detailed map has under `code`,
/// or null if it has none (as with "", the code of no country).
fn countryWithCode(code: []const u8) ?[4]u8 {
    if (code.len == 0) return null;
    for (app.meshes[1].world.features) |feature| {
        if (feature.kind == .country and std.mem.eql(u8, std.mem.sliceTo(&feature.code, 0), code)) return feature.code;
    }
    return null;
}

/// Brings `settings.last_entered` up to the country that is entered now,
/// and has the settings saved if that changed it.
fn syncLastEntered() void {
    const code: [4]u8 = app.entered orelse @splat(0);
    const written = std.mem.sliceTo(&code, 0);
    if (std.mem.eql(u8, &code, &app.entered_saved) and std.mem.eql(u8, written, app.settings.last_entered)) return;
    app.entered_saved = code;
    app.settings.last_entered = app.entered_saved[0..written.len];
    app.unsaved_for = 0;
}

/// The country a place is in, or is: the one that going to the place enters.
fn countryOf(place: places_zig.Place) ?[4]u8 {
    switch (place.source) {
        .feature => |index| {
            const feature = app.meshes[1].world.features[index];
            return if (feature.kind == .country) feature.code else null;
        },
        .region => |index| return app.regions.features[index].code,
        .point => |point| {
            var code: [4]u8 = @splat(0);
            if (point.country.len > code.len) return null;
            @memcpy(code[0..point.country.len], point.country);
            return code;
        },
        .group => return null,
    }
}

/// Sets the camera off toward a place that was searched for.
fn flyTo(place: places_zig.Place) void {
    if (app.arriving) return;
    const search = app.settings.search;
    app.entered = countryOf(place);
    var destination: Camera = undefined;
    switch (place.source) {
        // A city has no extent to fit: the camera arrives at the altitude
        // set for cities, or lower if the city is only drawn from lower down.
        .point => |point| {
            const drawn_at = point.min_zoom + 0.5 - app.settings.cities.sooner;
            destination = flight_zig.above(point.position);
            destination.distance = 1 + @min(search.city_altitude, Camera.altitudeAt(drawn_at, sapp.heightf() / sapp.dpiScale()));
        },
        .feature, .group, .region => {
            const world = if (place.source == .region) app.regions else app.meshes[1].world;
            const extent = places_zig.extentOf(app.gpa, world, place, search.coverage) catch |err| {
                std.log.err("could not find where {s} is: {s}", .{ place.name, @errorName(err) });
                return;
            };
            defer app.gpa.free(extent.points);
            destination = flight_zig.framing(extent.points, extent.centre, aspect(), search.fill);
        },
    }
    const now = app.camera.altitude();
    const fitted = std.math.clamp(destination.altitude(), search.min_altitude, @max(search.min_altitude, search.max_altitude));
    const altitude = switch (search.zoom) {
        .fit => fitted,
        .out_if_needed => @max(now, fitted),
        .keep => now,
    };
    destination.distance = std.math.clamp(1 + altitude, 1 + closestAltitude(), Camera.max_distance);
    // The view stays tilted and turned as it is.
    destination.tilt = app.camera.tilt;
    destination.heading = app.camera.heading;
    app.flight = .begin(app.camera, destination, search.flight_time, search.climb);
    app.grabbed = null;
    app.zoom_anchor = null;
    app.spin = .{ 0, 0 };
}

/// Stops a flight where it is. The opening flight starts further off than
/// the camera is otherwise let, so the camera is then brought within reach.
fn callOffFlight() void {
    app.flight = null;
    app.target_altitude = @min(app.target_altitude, Camera.max_distance - 1);
}

/// The "Closest altitude" setting, within what the camera can do.
fn closestAltitude() f64 {
    return std.math.clamp(app.settings.config.closest_altitude, Camera.min_distance - 1, Camera.max_distance - 1);
}

fn update(dt: f64) void {
    const camera = &app.camera;
    // The setting may have been raised past where the camera is.
    app.target_altitude = @max(app.target_altitude, closestAltitude());
    updateEntered(@floatCast(dt));

    // A flight has the camera to itself until it lands, or a drag or the
    // scroll wheel calls it off.
    if (app.flight) |*flight| {
        camera.* = flight.advance(dt);
        app.target_altitude = camera.altitude();
        if (flight.isOver()) app.flight = null;
    }

    // Ease the altitude toward its target. Working with the logarithm makes
    // every scroll notch feel the same size at any zoom level.
    const log_now = @log(camera.altitude());
    const log_target = @log(app.target_altitude);
    if (@abs(log_target - log_now) > 1e-4) {
        const blend = 1 - @exp(-dt * 14);
        camera.distance = 1 + @exp(log_now + (log_target - log_now) * blend);
        if (app.grabbed) |point| {
            if (cursor()) |at| camera.moveUnderCursor(point, at, aspect());
        } else if (app.zoom_anchor) |anchor| {
            camera.moveUnderCursor(anchor.point, anchor.cursor, aspect());
        }
    } else {
        app.zoom_anchor = null;
    }

    // The keys that turn the globe, while it has the keyboard: at a speed
    // that crosses the same share of the view at any altitude.
    const turn_east = @as(f64, @floatFromInt(@intFromBool(app.turning[1]))) - @as(f64, @floatFromInt(@intFromBool(app.turning[0])));
    const turn_north = @as(f64, @floatFromInt(@intFromBool(app.turning[2]))) - @as(f64, @floatFromInt(@intFromBool(app.turning[3])));
    const globe_has_keys = !app.search.focused and !app.sources.open and app.menu.number_entry.editing == null and !app.menu.overlay.typing() and !app.menu.query.focused;
    if (globe_has_keys and !app.arriving and app.grabbed == null and (turn_east != 0 or turn_north != 0)) {
        callOffFlight();
        app.spin = .{ 0, 0 };
        app.zoom_anchor = null;
        const speed = style.key_turn_speed * @min(camera.altitude(), 1) * dt;
        // Along the view's own right and up, whichever way it is turned.
        const east = turn_east * @cos(camera.heading) - turn_north * @sin(camera.heading);
        const north = turn_east * @sin(camera.heading) + turn_north * @cos(camera.heading);
        camera.orbitBy(east * speed / @max(@cos(camera.lat), 0.2), north * speed);
    }

    // While dragging, record where the globe has been turned to; the
    // release takes its spin from those records (spin.zig) and it then dies
    // away.
    if (app.grabbed != null) {
        app.drag_velocity.record(stm.sec(stm.now()), camera.lon, camera.lat);
    } else if (@abs(app.spin[0]) + @abs(app.spin[1]) > 1e-4) {
        camera.orbitBy(app.spin[0] * dt, app.spin[1] * dt);
        const decay = spin_zig.kept(dt, app.settings.config.spin_half_life);
        app.spin = .{ app.spin[0] * decay, app.spin[1] * decay };
    }

    // What is the cursor on? Names always come from the detailed map, so
    // that small seas and countries can be found from far away too. It is
    // wanted for the name tag and for `regionNamesCountry`.
    app.hovered = null;
    app.hovered_region = null;
    if (app.grabbed == null and !cursorOverMenu()) {
        if (cursor()) |at| if (camera.pick(at, aspect())) |point| {
            const lon_lat = camera_zig.toLonLatDegrees(point);
            const world = app.meshes[1].world;
            app.hovered = picking.pick(world, @floatCast(lon_lat[0]), @floatCast(lon_lat[1]));
            // In the country that has been entered, the region is named too.
            const regions = app.settings.regions;
            if (app.hovered) |hit| if (app.entered_shown) |code| if (regions.in_name_tag and app.settings.tooltip.enabled) {
                const feature = world.features[hit.feature];
                if (feature.kind == .country and std.mem.eql(u8, &feature.code, &code)) {
                    app.hovered_region = picking.pickRegion(app.regions, code, @floatCast(lon_lat[0]), @floatCast(lon_lat[1]));
                }
            };
        };
    }
}

/// Shows frames per second and the time one frame takes, in the top-right
/// corner. The numbers are averages over half a second, so they can be read.
fn drawFrameRate(dt: f64) void {
    const counter = &app.frame_counter;
    counter.frames += 1;
    counter.seconds += dt;
    if (counter.seconds >= 0.5) {
        counter.shown_fps = counter.frames / counter.seconds;
        counter.frames = 0;
        counter.seconds = 0;
    }
    if (counter.shown_fps == 0) return; // nothing measured yet

    var buffer: [48]u8 = undefined;
    const line = std.fmt.bufPrint(&buffer, "{d:.0} fps   {d:.1} ms", .{ counter.shown_fps, 1000 / counter.shown_fps }) catch return;
    const canvas = &app.canvas;
    const scale = sapp.dpiScale();
    const padding = 9 * scale;
    const width = app.font.measure(line) + padding * 2;
    const box: canvas_zig.Rect = .{
        .x = @round(sapp.widthf() - width - 12 * scale),
        .y = @round(12 * scale),
        .w = width,
        .h = app.font.line_height + padding * 1.2,
    };
    canvas.beginPanel(box, .{});
    defer canvas.endPanel();
    canvas.text(box.x + padding, box.y + padding * 0.5, line, style.label_text);
}

/// Draws the cities' markers and names (cities.zig).
fn drawCities(dt: f32) void {
    if (app.arriving) return;
    var arena: std.heap.ArenaAllocator = .init(app.gpa);
    defer arena.deinit();
    const shown = enteredFrame();
    var names: cities_zig.CountryNames = .{};
    if (app.settings.names.show and app.names_thread == null) {
        if (app.name_font) |font| {
            names = .{
                .vertices = app.name_vertices.items,
                // The regions' names that the renderer draws.
                .regions = if (shown != null) app.region_names.taken.items else &.{},
                .entered_owner = if (shown) |e| e.name_owner else -1,
                .largest_region_name = app.largest_region_name,
                .faded_opacity = if (app.region_names_shown) @floatCast(app.settings.regions.country_name_opacity) else 1,
                .atlas = font.pixels,
                .atlas_size = std.math.sqrt(font.pixels.len),
                .smallest = @as(f32, @floatCast(app.settings.names.smallest)) * sapp.dpiScale(),
                .tallest = style.name_tallest_on_screen * sapp.heightf(),
            };
        }
    }
    const code: ?[]const u8 = if (shown) |*e| std.mem.sliceTo(&e.code, 0) else null;
    cities_zig.draw(arena.allocator(), &app.canvas, &app.cities, app.settings.cities, app.camera, .{ sapp.widthf(), sapp.heightf() }, sapp.dpiScale(), dt, names, code);
}

/// The country that is drawn as entered, for the renderer; null while none is.
fn enteredFrame() ?renderer_zig.Entered {
    const code = app.entered_shown orelse return null;
    if (app.entered_amount <= 0) return null;
    var name_owner: f32 = -1;
    for (app.countries) |country| {
        if (std.mem.eql(u8, &country.code, &code)) name_owner = country.owner;
    }
    return .{
        .regions = &app.region_mesh,
        .code = code,
        .amount = app.entered_amount,
        .name_owner = name_owner,
        .largest_region_name = app.largest_region_name,
    };
}

/// Puts the name of what the cursor is on next to the cursor.
fn drawNameTag() void {
    if (!app.settings.tooltip.enabled) return;
    const hit = app.hovered orelse return;
    const mouse = mousePixels() orelse return;
    const world = app.meshes[1].world;
    const canvas = &app.canvas;
    const font = &app.font;
    const scale = sapp.dpiScale();

    const feature = world.features[hit.feature];
    var title = world.str(feature.name);
    // Second line: the country's continent or the sea's ocean; under a
    // region's name, its country.
    var subtitle: []const u8 = "";
    const region_name = if (app.hovered_region) |region| app.regions.str(app.regions.features[region].name) else "";
    if (region_name.len > 0) {
        if (app.settings.tooltip.second_line) subtitle = title;
        title = region_name;
    } else if (app.settings.tooltip.second_line) {
        if (hit.group < world.groups.len) {
            subtitle = world.str(world.groups[hit.group].name);
        } else if (feature.kind == .lake) {
            subtitle = "Lake";
        }
        if (std.mem.eql(u8, title, subtitle)) subtitle = "";
    }

    const padding = 9 * scale;
    const lines: f32 = if (subtitle.len > 0) 2 else 1;
    var box: canvas_zig.Rect = .{
        // Below and to the right of the cursor...
        .x = mouse[0] + 18 * scale,
        .y = mouse[1] + 22 * scale,
        .w = @max(font.measure(title), font.measure(subtitle)) + padding * 2,
        .h = font.line_height * lines + padding * 1.6,
    };
    // ...unless that would leave the window.
    if (box.right() > sapp.widthf()) box.x = mouse[0] - 12 * scale - box.w;
    if (box.bottom() > sapp.heightf()) box.y = mouse[1] - 12 * scale - box.h;
    box.x = @round(box.x);
    box.y = @round(box.y);

    canvas.beginPanel(box, .{});
    defer canvas.endPanel();
    canvas.text(box.x + padding, box.y + padding * 0.7, title, style.label_text);
    if (subtitle.len > 0) canvas.text(box.x + padding, box.y + padding * 0.7 + font.line_height, subtitle, style.label_subtext);
}

// ---------------------------------------------------------------------------

extern "user32" fn SetWindowPos(hwnd: ?*const anyopaque, insert_after: isize, x: c_int, y: c_int, width: c_int, height: c_int, flags: u32) callconv(.winapi) c_int;
extern "user32" fn MessageBoxA(hwnd: ?*anyopaque, text: [*:0]const u8, caption: [*:0]const u8, kind: u32) callconv(.winapi) c_int;
extern "shell32" fn ShellExecuteW(hwnd: ?*anyopaque, operation: ?[*:0]const u16, file: [*:0]const u16, parameters: ?[*:0]const u16, directory: ?[*:0]const u16, show_command: c_int) callconv(.winapi) ?*anyopaque;

/// Saves all the settings to a file that the user chooses, or (not
/// `saving`) puts those of a file that the user chooses in their place,
/// or (`resetting`) the defaults. The view and the country entered stay
/// as they are. Whether the settings changed.
fn transferSettings(saving: bool, resetting: bool) bool {
    var buffer: [4096]u8 = undefined;
    if (resetting) {
        replaceSettings(settings_zig.defaults(app.arena));
        return true;
    }
    const window = if (builtin.os.tag == .windows) sapp.win32GetHwnd() else null;
    if (saving) {
        const path = file_dialog.choose(.save, window, "Save settings to a file", &buffer) orelse return false;
        settings_zig.save(app.io, app.gpa, path, app.settings) catch |err| report("The settings could not be saved to {s}: {s}", .{ path, @errorName(err) });
        return false;
    }
    const path = file_dialog.choose(.open, window, "Load settings from a file", &buffer) orelse return false;
    // A file that is not a settings file leaves the settings as they are.
    replaceSettings(settings_zig.read(app.io, app.arena, path) catch |err| {
        report("{s} is not a settings file that can be read: {s}", .{ path, @errorName(err) });
        return false;
    });
    return true;
}

fn replaceSettings(with: Settings) void {
    const view = app.settings.last_view;
    const entered = app.settings.last_entered;
    app.settings = with;
    app.settings.last_view = view;
    app.settings.last_entered = entered;
    applyAlwaysOnTop();
}

/// Tells the user of a problem that the program goes on after.
fn report(comptime format: []const u8, args: anytype) void {
    var buffer: [4400]u8 = undefined;
    const message = std.fmt.bufPrintZ(&buffer, format, args) catch "Something went wrong";
    std.log.warn("{s}", .{message});
    if (builtin.os.tag == .windows) _ = MessageBoxA(@constCast(sapp.win32GetHwnd()), message, "Globe", 0x30);
}

/// Opens a link of the sources dialogue in the default browser, through
/// `ShellExecuteW` on Windows; a no-op elsewhere. `ShellExecuteW` runs
/// whatever handler is registered for its argument, so the scheme is
/// checked again here: only `markdown.link_prefix` (https) gets through.
fn openInBrowser(address: []const u8) void {
    if (builtin.os.tag != .windows) return;
    if (!std.mem.startsWith(u8, address, markdown.link_prefix)) return;
    var buffer: [2048]u16 = undefined;
    const length = std.unicode.utf8ToUtf16Le(buffer[0 .. buffer.len - 1], address) catch return;
    buffer[length] = 0;
    const sw_shownormal = 1;
    _ = ShellExecuteW(null, std.unicode.utf8ToUtf16LeStringLiteral("open"), buffer[0..length :0], null, null, sw_shownormal);
}

/// Reports an unrecoverable problem and exits. Release builds have no
/// console on Windows, so the message also goes to a dialog box there.
fn fatal(comptime format: []const u8, args: anytype) noreturn {
    var buffer: [1024]u8 = undefined;
    const message = std.fmt.bufPrintZ(&buffer, format, args) catch "Fatal error";
    std.debug.print("{s}\n", .{message});
    if (builtin.os.tag == .windows) _ = MessageBoxA(null, message, "Globe", 0x10);
    std.process.exit(1);
}
