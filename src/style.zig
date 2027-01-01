//! The look of the map: every colour and line width in one place.

const std = @import("std");

/// Red, green, blue and opacity, each 0 to 1.
pub const Color = [4]f32;

/// A colour as the four bytes that vertices hold.
pub fn toBytes(color: Color) [4]u8 {
    var out: [4]u8 = undefined;
    for (&out, color) |*byte, channel| byte.* = @intFromFloat(std.math.clamp(channel, 0, 1) * 255 + 0.5);
    return out;
}

fn rgb(comptime hex: u24) Color {
    return .{
        @as(f32, @floatFromInt((hex >> 16) & 0xFF)) / 255.0,
        @as(f32, @floatFromInt((hex >> 8) & 0xFF)) / 255.0,
        @as(f32, @floatFromInt(hex & 0xFF)) / 255.0,
        1.0,
    };
}

pub fn withAlpha(color: Color, alpha: f32) Color {
    return .{ color[0], color[1], color[2], alpha };
}

/// Country fills. Natural Earth numbers every country 1-7 such that
/// neighbours differ; that number picks the colour.
pub const country_palette = [_]Color{
    rgb(0xF7E27A), // yellow
    rgb(0xF4AE62), // orange
    rgb(0xAFD877), // green
    rgb(0xF3A6B8), // pink
    rgb(0xC7AADF), // lilac
    rgb(0xD6CF62), // olive
    rgb(0xF6CDA6), // peach
};

pub const ocean = rgb(0xA6CDE8);
pub const lake = rgb(0x9DC6E4);
pub const sky = rgb(0x0A0E16);
/// The graticule over seas and lakes, and over land. The opacity of its
/// lines is this times the "Line strength" setting.
pub const graticule = withAlpha(rgb(0xFFFFFF), 0.5);
pub const graticule_over_land = withAlpha(rgb(0x5B4A5E), 0.7);
/// The widest the equator can be set, in widths of a line of the grid.
pub const equator_size_max = 8;
/// The dashed named circles (tropics, polar circles) are drawn this many
/// times as opaque as the grid's lines (and no more than fully), and this
/// many times as wide.
pub const named_circle_strength: f32 = 2;
pub const named_circle_width: f32 = 1.6;
/// The period of the dashes of the tropics and the polar circles, in
/// logical pixels where the camera looks straight down.
pub const named_circle_dash_period: f32 = 14;
/// The obliquity of the ecliptic (the tilt of the Earth's axis), in
/// degrees: the mean obliquity at J2000.0 of the IAU 2006 precession,
/// 84381.406 arcseconds. It is the latitude of the Tropics of Cancer and
/// Capricorn, and the colatitude of the Arctic and Antarctic Circles.
pub const obliquity_deg: f32 = 84381.406 / 3600.0;

/// Raised relief: land is pushed outward by its height times the "Mountain
/// height" setting, and the sea floor sunk by its depth times "Sea floor
/// depth". Both are capped at this many times the camera's altitude (in
/// globe radii), which keeps the tallest mountains under a fifth of the way
/// up to the camera.
pub const raised_relief_per_altitude: f32 = 150;
/// Which mip level of the height map the land's vertices read: one whose
/// pixels are about as far apart as the vertices (see land_cell_deg in
/// tools/bake.zig), so the shape doesn't shimmer.
pub const raised_relief_mip_level: f32 = 3.5;
/// How much of a large texture goes to the GPU in a frame while it loads
/// (fine_levels.zig): about a millisecond's copying, and the whole height
/// map in some forty frames.
pub const upload_bytes_per_frame: usize = 8 << 20;
pub const earth_radius_m: f32 = 6_371_000;
/// The sea floor drawn as a mesh: how far apart its vertices are, in
/// degrees, and how far below sea level the whole floor is set (in real
/// metres, before exaggeration) so that it stays clear of the land above.
pub const sea_mesh_cell_deg: f32 = 0.25;
pub const sea_mesh_drop_m: f32 = 500;
/// How far lakes and lines are nudged toward the camera (in depth-buffer
/// units) so they are not buried in the land they lie on.
pub const depth_nudge: f32 = 0.0003;

pub const border = withAlpha(rgb(0x5B4A5E), 0.9);
pub const coast = withAlpha(rgb(0x4F86B5), 0.9);
pub const lake_shore = withAlpha(rgb(0x4F86B5), 0.8);
/// Line widths in pixels, before display scaling.
pub const border_width: f32 = 1.3;
pub const coast_width: f32 = 0.9;
pub const lake_shore_width: f32 = 0.8;
/// The borders between a country's states or provinces.
pub const region_border = withAlpha(rgb(0x5B4A5E), 0.6);
pub const region_border_width: f32 = 0.7;
/// Seconds a country takes to be entered or left: for its regions to fade
/// in and the other countries to dim.
pub const enter_time: f32 = 0.25;
/// A country's name fades back while the largest name among its regions
/// grows from the smallest size names are shown at to this many times that.
pub const name_ghost_range: f32 = 1.8;

/// Country names written on the map.
pub const name_text = rgb(0x1B2030);
/// The halo round a name's glyphs is the colour of the country beneath,
/// lightened this far toward white. Over a base map image, where the
/// countries are not painted, it is `name_halo`.
pub const name_halo = rgb(0xFFFFFF);
pub const name_halo_lightening: f32 = 0.25;
/// The lines that show how a name was fitted.
pub const name_medial_axis = withAlpha(rgb(0x3A3F4A), 0.55);
pub const name_baseline = withAlpha(rgb(0x1668C7), 0.95);
pub const name_bounds = withAlpha(rgb(0xD0342C), 0.9);
/// A name fades out once its capitals are taller than this share of the
/// window's height: zoomed in that far it only gets in the way.
pub const name_tallest_on_screen: f32 = 0.22;
/// Names ride on the raised land; reading a blurrier level of the heights
/// than the land does keeps the glyphs from being crumpled by it.
pub const name_relief_mip_level: f32 = 5.5;
/// Names draped over the terrain are nudged this far toward the camera (in
/// depth-buffer units), which has to cover the difference between the
/// land's triangles and the names' own.
pub const name_depth_nudge: f32 = 0.0024;

pub const label_text = rgb(0xFFFFFF);
pub const label_subtext = rgb(0xB9C3D3);
pub const font_size: f32 = 19;

// Panels, the boxes that hold other things (Canvas.beginPanel): the colours
// of the surface and the rim where the "Panels" settings name none (red,
// green and blue as sRGB).
pub const panel_surface: [3]f64 = .{ 2.0 / 255.0, 11.0 / 255.0, 26.0 / 255.0 };

/// The highlight colour that goes with a panel surface colour, where the
/// settings name none: the surface, a fifth of the way to white.
pub fn panelHighlight(surface: [3]f64) [3]f64 {
    var color = surface;
    for (&color) |*channel| channel.* += (1 - channel.*) * 0.2;
    return color;
}
pub const panel_rim: [3]f64 = .{ 1.0 / 255.0, 13.0 / 255.0, 12.0 / 255.0 };

// The settings menu.
pub const menu_background = withAlpha(rgb(0x020B1A), 0.95);
/// Laid over the background behind an open section's controls.
pub const menu_body = withAlpha(rgb(0x000000), 0.22);
pub const menu_line = withAlpha(rgb(0xFFFFFF), 0.09);
pub const menu_text = rgb(0xD3DCEA);
pub const menu_text_bright = rgb(0xFFFFFF);
pub const menu_text_dim = rgb(0x8D99AD);
/// Switches that are on, the ring round a number field being typed into,
/// and the selection in it.
pub const menu_accent = rgb(0x2F9BE6);
pub const menu_track = rgb(0x3A4252);
pub const menu_knob = rgb(0xFFFFFF);
/// The lamp control: the ball (in full light), the rings drawn on it, and
/// the lamp.
pub const menu_ball = rgb(0x9DB9D3);
pub const menu_ball_rings = withAlpha(rgb(0xFFFFFF), 0.22);
pub const menu_lamp = rgb(0xFFD35A);
pub const menu_lamp_glow = withAlpha(rgb(0xFFD35A), 0.28);
pub const menu_scroll_track = withAlpha(rgb(0xFFFFFF), 0.06);
pub const menu_scroll_thumb = withAlpha(rgb(0xFFFFFF), 0.28);

/// How fast the keys turn the globe: in radians a second for each globe
/// radius of the camera's altitude, up to one radius.
pub const key_turn_speed = 0.6;

// The "Sources and licences" dialogue (sources.zig). Its other colours are
// the menu's.
/// Dims the window behind the dialogue.
pub const dialogue_backdrop = withAlpha(rgb(0x05070B), 0.6);
/// `menu_background` without its transparency, for running text.
pub const dialogue_background = rgb(0x020B1A);
/// Emphasis and code spans: the menu font has no italic or monospaced face.
pub const dialogue_emphasis = rgb(0xEAD9A8);
pub const dialogue_code = rgb(0xA6CFAE);
