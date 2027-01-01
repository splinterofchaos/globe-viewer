// All of the app's shaders, in sokol-shdc's annotated GLSL. The build runs
// sokol-shdc over this file to produce shader code for Direct3D, Metal,
// OpenGL, WebGL and WebGPU, plus a Zig module describing them.
//
// Eight programs:
//   sphere         the globe's base (ocean, optional base map image) and
//                  the sky around it, drawn as one full-screen triangle
//   seabed         the sunken sea floor, a mesh
//   fill           country and lake triangles lying on the sphere
//   line           borders and coastlines, drawn as screen-space quads
//   label          the country names lying on the globe (see labels.zig)
//   text           text and flat shapes drawn over the globe (see canvas.zig)
//   cursor         the cursor's model, standing on the map (cursor_model.zig)
//   cursor_shadow  the same model as the lamp sees it, into the shadow map
//                  that cursor_light() reads
//
// The sphere, seabed and fill programs light what they draw with the same
// function, terrain_light(); see the terrain_lighting block. The same three
// lay the graticule over it; see the graticule block.
//
// A frame is drawn nearest things first (fill, then seabed, then sphere), so
// that the depth buffer spares the costly lighting of whatever is hidden.

// ---------------------------------------------------------------------------
// Shared by every program that draws on the globe.

@block globe
const float PI = 3.14159265358979;
// Sea level in the heights texture; matches OFFSET in tools/bake_heights.py.
const float SEA_LEVEL = 12000.0 / 65535.0;

// The height map, and any map image wrapped around the globe, are in the
// equirectangular projection: u runs along longitude, v along latitude.
// This is where a point of the unit sphere falls in them.
vec2 sphere_uv(vec3 point) {
    return vec2(atan(point.x, point.z) / (2.0 * PI) + 0.5, 0.5 - asin(clamp(point.y, -1.0, 1.0)) / PI);
}
@end

// The same finish for everything drawn on the globe, so the layers match.
@block surface_shading
// The colour of the ambient light: a little cool.
const vec3 AMBIENT_COLOR = vec3(0.90, 0.98, 1.16);
// The share of the lamp's light that reaches a surface by way of the
// room's walls, from everywhere, whichever way the surface faces. (lamp.zig
// has it for the menu's ball.)
const float LAMP_BOUNCE = 0.08;

// The overhead light on a surface with normal `normal`, as a share of what
// it is on one that faces straight up; `up` is the room's up in the same
// axes. The light is the whole ceiling's: a surface has as much of it as it
// sees of the ceiling (a hemisphere light), and none casts a shadow.
float overhead_light(vec3 normal, vec3 up) {
    return 0.5 + 0.5 * dot(normal, up);
}

// The "Brightness" and "Colour strength" settings applied to a colour.
// look: x = brightness, y = colour strength (0 is grey, 1 is as painted).
vec3 tone(vec3 color, vec4 look) {
    float grey = dot(color, vec3(0.299, 0.587, 0.114));
    return mix(vec3(grey), color, look.y) * look.x;
}

// `normal` is the point on the unit sphere, which is also its normal.
// look: as for tone(), and z = how much haze there is at the globe's edge.
vec3 shade_surface(vec3 color, vec3 normal, vec3 camera_position, vec4 look) {
    color = tone(color, look);

    float facing = clamp(dot(normal, normalize(camera_position - normal)), 0.0, 1.0);
    float edge = 1.0 - facing;
    // Darken gently toward the globe's edge, then fade into haze right at it.
    vec3 shaded = color * mix(1.0, 0.78, edge * edge);
    return mix(shaded, vec3(0.70, 0.84, 0.98) * look.x, min(look.z * pow(edge, 6.0), 1.0));
}
@end

// For fragment shaders: sphere_uv() of the pixel, and how it changes from
// one pixel to the next. Needs the globe block.
@block equirect
// Texture coordinates for a point on the unit sphere, plus derivatives for
// textureGrad(). Longitude jumps from +180 to -180 on the far side of the
// globe, which would upset the usual automatic derivatives; measuring it a
// second time from the opposite side gives a version that is smooth there.
// Must be called outside of any branch.
vec2 equirect_uv(vec3 point, out vec2 uv_dx, out vec2 uv_dy) {
    vec2 uv = sphere_uv(point);
    vec2 uv_far = vec2(atan(-point.x, -point.z) / (2.0 * PI), uv.y);
    // All four are taken before either pair is chosen: a derivative taken
    // in one arm of a choice is undefined where the pixel beside it takes
    // the other arm, and only some compilers take both regardless.
    vec2 near_dx = dFdx(uv);
    vec2 near_dy = dFdy(uv);
    vec2 far_dx = dFdx(uv_far);
    vec2 far_dy = dFdy(uv_far);
    bool use_far = abs(far_dx.x) + abs(far_dy.x) < abs(near_dx.x) + abs(near_dy.x);
    uv_dx = use_far ? far_dx : near_dx;
    uv_dy = use_far ? far_dy : near_dy;
    return uv;
}

// Which mip level of the heights texture suits the screen: level 0 when
// its pixels are as big as the screen's or bigger, higher from further away.
float detail_level(vec2 uv_dx, vec2 uv_dy, vec2 texture_size) {
    vec2 dx = uv_dx * texture_size;
    vec2 dy = uv_dy * texture_size;
    return max(0.5 * log2(max(dot(dx, dx), dot(dy, dy))), 0.0);
}
@end


// Raised relief: land is pushed outward from the globe by its height, the
// way a raised-relief classroom globe is moulded. This moves vertices, so
// mountains really stand up against the horizon; the lighting (the
// terrain_lighting block below) then shows the detail too fine for the mesh.
// Needs the globe block.
@block raised_relief
// A sphere just inside the lowest the land ever goes, used to tell what is
// hidden behind the globe.
const float INNER_RADIUS = 0.996;
const float LOWEST_RAISE = -0.002;

// Moves a point of the unit sphere outward by the height sampled for it.
// `scale` is globe radii per unit of the heights texture (0 keeps it flat).
vec3 raise(vec3 point, float height, float scale) {
    return point * (1.0 + max((height - SEA_LEVEL) * scale, LOWEST_RAISE));
}

// Whether the globe is in the way between the camera and a point. Raised
// land just beyond the horizon can slope toward the camera, so facing the
// camera is not enough to be visible.
bool behind_globe(vec3 point, vec3 camera) {
    vec3 to_point = point - camera;
    float distance_to_point = length(to_point);
    vec3 ray = to_point / distance_to_point;
    float along = -dot(camera, ray);
    float miss_squared = dot(camera, camera) - along * along;
    float inner_squared = INNER_RADIUS * INNER_RADIUS;
    if (miss_squared >= inner_squared) return false;
    return along - sqrt(inner_squared - miss_squared) < distance_to_point;
}
@end

// ---------------------------------------------------------------------------
// Lighting the terrain.
//
// The height map describes one surface: the land raised out of the globe
// and the sea floor sunk into it, just as they are drawn. One light shines
// on that surface, and everything that gives the map its relief follows
// from that alone:
//
//   - a slope is bright or dark according to how squarely it faces the
//     light. This is what shows the detail of the mountains, down to the
//     height map's finest pixels, finer than the triangles of the mesh;
//   - ground that has a mountain between it and the light is in that
//     mountain's shadow;
//   - whatever the light does not reach, for either reason, is left with
//     the room's light: a dimmer, cooler light from overhead that casts
//     no shadows, and the little of the lamp's light that the room's walls
//     send back.
//
// There is no other shading, and nothing to tune one part against another.
// A slope that faces away from the light and ground in a cast shadow are
// equally dark, because both are simply unlit.
//
// The light is a lamp at a place (lamp.zig). Ground that faces a white
// lamp squarely is drawn in exactly the map's own colour; ground it strikes
// aslant is dimmer, as far down as the ambient light; and round the globe
// from the lamp, where it has set below the horizon, the ambient light is
// all there is. A lamp of another colour tints what it lights.
//
// There are three lights, each with its own strength. The lamp ("Lamp
// light") is the only one that casts shadows and that the varnish mirrors.
// The overhead light ("Overhead light") is the room's ceiling, toward the
// top of the screen: the globe is brighter above than below by it, and a
// slope by which way it faces. The ambient light ("Ambient light") is the
// same on everything. With the lamp alone, the far side of the globe still
// has what the room's walls send back of its light.
//
// The surface is a printed map under a coat of varnish, as a desk globe's
// is. The print scatters the lamp's light in the map's colours; the varnish
// mirrors a little of it, uncoloured, as a highlight where the surface
// faces half way between the lamp and the eye. The highlight is the lamp's
// light too, so shadows put it out as they do the rest.
//
// Seen from far off, a pixel of the screen covers ridges and valleys that
// the level of the heights it is lit from has averaged away. They are not
// lost to the light: slope_variance.zig keeps how much the ground's slope
// varies inside each pixel of a level, and the slopes that are left are
// steepened by as much, so that a range has its bright and its dark sides
// from far off as it has close up; over smooth ground nothing changes.
//
// The same holds for relief that is not smaller than a pixel, if it is
// chosen to be left out: "Relief generalisation" lights the ground from a
// coarser level of the heights than the screen calls for, as a globe's
// maker models the mountains more broadly than they are, and what that
// leaves out is roughness too.
//
// The mouse cursor is lit by the same lamp, and its shadow falls on the
// same surface: see cursor_light().
//
// The diffuse term is Lambert's cosine law: Lambert, J.H. (1760).
// Photometria. The variance of the slope is kept in a mipmap as in LEAN
// mapping: Olano, M., and Baker, D. (2010). LEAN mapping. Symposium on
// Interactive 3D Graphics and Games. The highlight is the
// Blinn-Phong lobe: Blinn, J.F. (1977).
// Models of light reflection for computer synthesized pictures. SIGGRAPH
// '77. How much the varnish mirrors, by the angle the light strikes it at,
// is Schlick's approximation of Fresnel's equations: Schlick, C. (1994). An
// inexpensive BRDF model for physically-based rendering. Computer Graphics
// Forum 13(3).
//
// A program that includes this block first includes the globe and
// surface_shading blocks and defines
//     float terrain_height(vec2 uv, float level)
//     float terrain_highest(vec2 uv, float level)
//     float terrain_roughness(vec2 uv, float level)
//     vec2 cursor_occluder(vec2 at)
// to read its heights texture, its highest-ground texture, its roughness
// texture and the cursor's shadow map, and has among its uniforms
// camera_position and the five
// cursor_ vectors that cursor_light() describes.
@block terrain_lighting
// The most looks at the ground one pixel's shadow ray may take.
const int SHADOW_STEPS = 128;
// The highest the land goes above sea level, in units of the heights texture.
const float SHADOW_HIGHEST = 9000.0 / 65535.0;
// A shadow's edge is soft, as the sun's are: ground goes from lit to dark
// as the line toward the light goes from clearing a mountain by a small
// angle to passing that far below its top. That angle is this share of the
// light's height in the sky, so that a low light, whose shadows are long,
// still draws them crisply. It is never less than SHADOW_NARROWEST
// (in radians), which would show the height map's pixels in the edge.
const float SHADOW_SOFTNESS = 0.12;
// The longest stride is this many doublings of a pixel of the heights.
const int LONGEST_STRIDE = 7;
// After a stride turns out not to be safe, this many fine steps are taken
// before trying another: as many as cover the shortest stride.
const int FINE_STEPS = 4;
// The varnish. The share of light it mirrors when struck squarely: that of
// a dielectric of refractive index 1.5.
const float VARNISH_REFLECTANCE = 0.04;
// The height of the highlight's lobe at a "Specular strength" of 1.
const float VARNISH_STRENGTH = 10.0;
// The level of the heights that the roughness texture's first level is of
// (heights_file.zig's coarse_level), and the standard deviation of the
// slope that its largest value stands for (slope_variance.zig's span).
const float ROUGHNESS_FIRST_LEVEL = 3.0;
const float ROUGHNESS_SPAN = 2.0;
// How many levels up the slopes drawn about a place are measured over,
// and the most that a slope is steepened: see terrain_light().
const float STEEPENING_LEVELS = 3.0;
const float MOST_STEEPENING = 3.0;

// The direction toward the lamp from `point` of the globe, in world space.
// light.xyz is where the lamp is: a point of light at some height above
// the globe (see lamp.zig; the renderer keeps it in the same place on the
// screen while the globe turns under it).
vec3 light_toward(vec3 point, vec4 light) {
    return normalize(light.xyz - point);
}

// A world-space direction as seen from `point` of the globe: x east,
// y north, z up.
vec3 east_north_up(vec3 direction, vec3 point) {
    vec3 east = cross(vec3(0.0, 1.0, 0.0), point);
    float size = length(east);
    east = size > 1e-5 ? east / size : vec3(1.0, 0.0, 0.0);
    return vec3(dot(direction, east), dot(direction, cross(point, east)), dot(direction, point));
}

// How much of the light's direct beam reaches `point` of the unit sphere:
// 1 in the open, 0 in the full shadow of a mountain. It is found by
// tracing a ray: walking from the point along a straight line toward the
// light, and looking at the height map along the way. If the ground
// anywhere stands above the line, the point is in shadow.
//
// With the light low in the sky that line is long: a shadow can be twenty
// times as long as its mountain is high. The walk must not blur the ground
// to get there in fewer steps (the shadows would smear) nor skip parts of
// it (they would have gaps). So it goes in fine steps, half a pixel of the
// height map each, wherever there might be something in the way, and
// crosses the rest in long strides. A second texture tells it which is
// which: the highest the ground gets around each place (highest_ground.zig,
// which cites the maximum mipmaps of Tevs, Ihrke and Seidel).
//
// `uv` is sphere_uv(point). `light` points toward the light. `level` is the
// mip level of the heights that suits the screen, and `texture_width` the
// width of the heights texture, whose level `highest_first_level` the
// highest-ground texture starts from. terrain.z is the mip level that the surface on screen was made
// from, which is the finest worth reading: detail finer than the land's
// own triangles casts no shadow that could be told from noise.
float sunlight(vec3 point, vec2 uv, vec3 light, float level, vec4 terrain, float texture_width, float highest_first_level) {
    level = max(level, max(terrain.z, highest_first_level));
    // The size of a pixel of the heights at that level, in radians of arc
    // (which on the unit globe is also its size in globe radii).
    float pixels_per_radian = texture_width / (2.0 * PI);
    float pixel = exp2(level) / pixels_per_radian;

    float start = ground_radius(terrain_height(uv, level), terrain);
    vec3 origin = point * start;
    // The walk ends where the line is above the highest mountain there is.
    float top = 1.0 + SHADOW_HIGHEST * terrain.x;
    float outward = dot(origin, light);
    // The lamp has set here: the globe itself is in the way.
    if (outward <= 0.0) return 0.0;
    float reach = -outward + sqrt(max(outward * outward + top * top - start * start, 0.0));
    float soft = max(SHADOW_SOFTNESS * dot(point, light), SHADOW_NARROWEST);

    // The walk starts half a pixel of the heights away. Nearer than that,
    // the ground's rise is the slope of the very spot, which shading has
    // already dealt with, and the graphics card blends between two pixels
    // of a texture in steps too coarse to measure it by: the result would
    // be a stipple of false shadows.
    float walked = 0.5 * pixel;
    float lit = 1.0;
    int stride_doublings = 1; // the next stride to try is 2^this pixels long
    int fine_steps_left = 0;
    for (int i = 0; i < SHADOW_STEPS; i++) {
        if (walked >= reach) break;
        // The line climbs steadily away from the globe's centre, so over
        // any stretch of it this is where it is lowest.
        float radius = length(origin + light * walked);

        if (fine_steps_left == 0) {
            // Try a stride: is the line, over the whole of it, well above
            // the highest ground there?
            float stride = pixel * exp2(float(stride_doublings));
            vec3 middle = normalize(origin + light * (walked + 0.5 * stride));
            // How many pixels of the full-size heights the stride crosses.
            // Toward the poles the map's pixels are squeezed together from
            // east to west, and it crosses more of them.
            float squeeze = max(sqrt(max(1.0 - middle.y * middle.y, 0.0)) - stride, 0.02);
            float crossed = stride * pixels_per_radian / squeeze;
            // A pixel of the highest-ground texture, read with the GPU's
            // blending, vouches for the half of itself round the place
            // asked about. The stride must fit in that with room for the
            // blending of the heights themselves: so, a pixel four times
            // as long as the stride.
            float highest_level = ceil(log2(crossed)) + 1.0;
            float highest = ground_radius(terrain_highest(sphere_uv(middle), highest_level - highest_first_level), terrain);
            if (radius - highest >= 0.5 * soft * (walked + stride)) {
                walked += stride;
                stride_doublings = min(stride_doublings + 1, LONGEST_STRIDE);
                continue;
            }
            if (stride_doublings > 1) {
                stride_doublings--;
                continue;
            }
            fine_steps_left = FINE_STEPS;
        }

        // A fine step: look at the ground right here.
        vec3 position = origin + light * walked;
        float clearance = radius - ground_radius(terrain_height(sphere_uv(position / radius), level), terrain);
        lit = min(lit, 0.5 + clearance / (soft * walked));
        if (lit <= 0.0) break;
        walked += 0.5 * pixel;
        fine_steps_left--;
    }
    return clamp(lit, 0.0, 1.0);
}

// The height at `uv` of the heights, which may have been stepped off the
// map's top or bottom edge: that is over the pole and down the opposite
// meridian. `pixel` is how tall a pixel of this level is, as a share of
// the map.
//
// The GPU's blending of neighbouring pixels stops at the map's edge, where
// the middle of the last row is still half a pixel short of the pole. Over
// that last pixel this blends the two meridians itself, so that the heights
// run on smoothly across the pole.
float height_over_pole(vec2 uv, float level, float pixel) {
    bool north = uv.y < 0.5;
    float from_pole = north ? uv.y : 1.0 - uv.y; // below zero: beyond it
    // This meridian's share of the answer; the opposite one has the rest.
    float share = clamp(from_pole / pixel + 0.5, 0.0, 1.0);
    float height = 0.0;
    if (share > 0.0) {
        float v = max(from_pole, 0.5 * pixel);
        height += share * terrain_height(vec2(uv.x, north ? v : 1.0 - v), level);
    }
    if (share < 1.0) {
        float v = max(-from_pole, 0.5 * pixel);
        height += (1.0 - share) * terrain_height(vec2(uv.x + 0.5, north ? v : 1.0 - v), level);
    }
    return height;
}

// The height map at its full size, which is kept as tiles the way the
// satellite picture is (see the picture block): the tiles that have been
// read are the slices of height_tiles, and height_slots says which slice
// each tile of the grid is in.
layout(binding=8) uniform texture2D height_slots;
layout(binding=9) uniform texture2DArray height_tiles;
layout(binding=5) uniform sampler height_tile_sampler;

// How many mipmap levels a tile has (satellite_tiles.zig).
const float HEIGHT_TILE_LEVELS = 3.0;

// The surface's normal at `uv` (x east, y north, z up) from the tiles of
// the full-size height map, where a pixel of the screen is smaller than a
// pixel of the heights texture and the tile has been read; `normal`, which
// is that texture's, elsewhere, and fading into it between.
//
// heights_tiles: x = how many columns of tiles there are (twice as many as
//                rows), or 0 where there are none; y = how much of a tile's
//                width each of its gutters is; z = the width of the
//                full-size height map in pixels; w = the width of a tile
//                with its gutters, in pixels
vec3 fine_normal(vec3 normal, vec2 uv, float lat, vec4 terrain, vec4 heights_size) {
    if (heights_tiles.x <= 0.0) return normal;
    // How many rows of the heights texture a pixel of the screen covers.
    // The camera keeps north up, so this is free of the jump in uv.x at the
    // 180th meridian.
    float covered = length(vec2(dFdx(uv.y), dFdy(uv.y))) * heights_size.y;
    if (covered >= 1.5) return normal;
    vec2 tiles_across = vec2(heights_tiles.x, heights_tiles.x * 0.5);
    vec2 at = vec2(fract(uv.x), clamp(uv.y, 0.0, 0.999999)) * tiles_across;
    float slot = texelFetch(sampler2D(height_slots, height_tile_sampler), ivec2(at), 0).r * 255.0;
    if (slot < 0.5) return normal;

    // The slope, as terrain_light() takes it, over a pixel of the level of
    // the tiles that suits the screen.
    float rows = heights_tiles.z * 0.5;
    float level = clamp(log2(max(covered * rows / heights_size.y, 1.0)), 0.0, HEIGHT_TILE_LEVELS - 1.0);
    float pixel = exp2(level) / rows;
    float reach = pixel * PI;
    float parallel = max(cos(lat), sin(0.5 * reach));
    // The tile's own pixels lie between its gutters, and the four samples
    // have to stay on the tile, with a pixel to spare for the blending of
    // the pixels beside them: toward the poles, the east and west ones
    // are no further apart than its gutters let them be.
    float inside = 1.0 - 2.0 * heights_tiles.y;
    float furthest = (heights_tiles.y - exp2(level) / heights_tiles.w) / (tiles_across.x * inside) * 2.0 * PI;
    float turn = min(asin(min(reach / parallel, 1.0)), furthest);
    vec2 east = vec2(turn / (2.0 * PI) * tiles_across.x * inside, 0.0);
    vec2 south = vec2(0.0, pixel * tiles_across.y * inside);
    vec3 within = vec3(heights_tiles.y + fract(at) * inside, slot - 1.0);
    vec2 rise = vec2(
        ground_radius(textureLod(sampler2DArray(height_tiles, height_tile_sampler), within + vec3(east, 0.0), level).r, terrain) -
            ground_radius(textureLod(sampler2DArray(height_tiles, height_tile_sampler), within - vec3(east, 0.0), level).r, terrain),
        ground_radius(textureLod(sampler2DArray(height_tiles, height_tile_sampler), within - vec3(south, 0.0), level).r, terrain) -
            ground_radius(textureLod(sampler2DArray(height_tiles, height_tile_sampler), within + vec3(south, 0.0), level).r, terrain));
    vec2 run = vec2(2.0 * parallel * sin(turn), 2.0 * reach);
    vec3 fine = normalize(vec3(-rise / run, 1.0));
    return normalize(mix(fine, normal, smoothstep(1.0, 1.5, covered)));
}

// The normal of the ground at `uv`, as level `level` of the heights has it:
// x east, y north, z up. `terrain` and `heights_size` are terrain_light()'s.
vec3 ground_normal(vec2 uv, float level, vec4 terrain, vec4 heights_size) {
    // The slope of the surface here: how much further from the globe's
    // centre it is a little way east than a little way west, and north
    // than south, over the distance between (all in globe radii).
    //
    // The four samples are the same distance apart on the ground both ways.
    // Toward the poles the map's pixels are squeezed together from east to
    // west, and samples a pixel apart would be so close that the heights'
    // steps of one metre stood between them as cliffs, in streaks along
    // the meridians.
    float lat = (0.5 - uv.y) * PI;
    vec2 pixel = exp2(level) / heights_size.xy;
    float reach = pixel.y * PI; // north and south, as an angle
    // The length of the parallel the east and west samples lie on, as a
    // share of the equator's. The middle of a pixel is never nearer a pole
    // than half the pixel.
    float parallel = max(cos(lat), sin(0.5 * reach));
    // How far round that parallel to go, east and west, for the same reach:
    // at most a quarter turn, which is straight across the pole.
    float turn = asin(min(reach / parallel, 1.0));
    vec2 east = vec2(turn / (2.0 * PI), 0.0);
    vec2 south = vec2(0.0, pixel.y);
    vec2 rise = vec2(
        ground_radius(terrain_height(uv + east, level), terrain) - ground_radius(terrain_height(uv - east, level), terrain),
        ground_radius(height_over_pole(uv - south, level, pixel.y), terrain) - ground_radius(height_over_pole(uv + south, level, pixel.y), terrain));
    // East to west, the chord of the parallel between the two samples.
    vec2 run = vec2(2.0 * parallel * sin(turn), 2.0 * reach);
    return normalize(vec3(-rise / run, 1.0));
}

// The map's own colour `color` at `point` of the unit sphere as the light
// there shows it from `camera`: unchanged where a white lamp shines squarely
// on the ground, but for the varnish's highlight. `uv` is sphere_uv(point).
//
// light:        where the lamp is; see light_toward()
// lamp_color:   rgb = the lamp's light: its colour times its strength
// varnish:      x = the strength of the varnish's highlight ("Specular
//               strength": 0 is a matt globe); y = the exponent of the
//               highlight's lobe ("Specular exponent": the higher, the
//               smaller and sharper the highlight); z = how many of the
//               heights' units a globe radius is, or 0 while there is no
//               roughness texture; w = the level of the heights texture
//               that the roughness texture's first level is of
// relief:       x = how many levels of the heights coarser than `level`
//               the ground is lit from ("Relief generalisation")
// room_up:      xyz = the room's up, in the world's axes; w = the strength
//               of the overhead light
// terrain:      x and y as for ground_radius(), z as for sunlight(),
//               w = the strength of the ambient light
// heights_size: xy = the size of the heights texture; z = 0 when there is
//               no height map to light the terrain from (nothing is done);
//               w = the level of that texture which the highest-ground
//               texture was made from (heights_file.zig)
// `level` is the mip level of the heights that suits the screen.
// The variance of the ground's true slope inside a pixel of level `level`
// of the heights, about that level's own slope. The roughness texture has
// it from the heights' level `first` on. Between that level and the
// heights' finest, where there is none, it goes as the share of the relief
// that is smaller than a pixel: each level of the heights halves what is
// left of it.
float hidden_variance(vec2 uv, float level, float first) {
    float deviation = terrain_roughness(uv, level - first) * ROUGHNESS_SPAN;
    float map_level = level + ROUGHNESS_FIRST_LEVEL - first;
    float share = min((1.0 - exp2(-map_level)) / (1.0 - exp2(-ROUGHNESS_FIRST_LEVEL)), 1.0);
    return deviation * deviation * share;
}

vec3 terrain_light(vec3 color, vec3 point, vec2 uv, float level, vec3 camera, vec4 light, vec4 lamp_color, vec4 varnish, vec4 relief, vec4 room_up, vec4 terrain, vec4 heights_size) {
    if (heights_size.z < 0.5) return color;
    vec3 toward_light = light_toward(point, light);
    vec3 light_from_ground = east_north_up(toward_light, point);

    float lat = (0.5 - uv.y) * PI;
    // The level the ground's shape is taken from. The full-size tiles are
    // a level finer than any of the texture's, and are left out first.
    // A level finer than the screen's: a slope is the difference of
    // heights two pixels of its level apart, so at the screen's own level
    // the ground is lit as if seen at half the sharpness it is drawn at.
    float shape_level = max(level - 1.0, 0.0) + relief.x;
    vec3 normal = ground_normal(uv, shape_level, terrain, heights_size);
    if (relief.x < 1.0) normal = mix(fine_normal(normal, uv, lat, terrain, heights_size), normal, relief.x);

    // Seen from far off, the level the ground is lit from has lost the
    // ridges and valleys smaller than its pixels, and what is left of a
    // range is gentler than the range: lit as it stands, it is neither as
    // bright on its lit side nor as dark on the other as it is close up.
    // So the slopes that are drawn are steepened by as much as the hidden
    // ones would add: by the root of the variance of all the slopes
    // hereabouts over that of the drawn ones. What is drawn hereabouts is
    // what a few levels up hides and this level does not. (The variances
    // are of the ground as it is drawn, raised or sunk.)
    if (varnish.z > 0.0) {
        float raised = (terrain_height(uv, shape_level) > SEA_LEVEL ? terrain.x : terrain.y) * varnish.z;
        float hidden = hidden_variance(uv, shape_level, varnish.w) * raised * raised;
        float around = hidden_variance(uv, shape_level + STEEPENING_LEVELS, varnish.w) * raised * raised;
        if (around > 0.0) {
            float drawn = max(around - hidden, around / (MOST_STEEPENING * MOST_STEEPENING));
            normal = normalize(vec3(normal.xy * sqrt(around / drawn), normal.z));
        }
    }

    // The lamp's light: by how squarely the surface faces the lamp
    // (Lambert's cosine law), and only as far as nothing is in the way:
    // the cursor (the cheaper to ask), then the mountains.
    float direct = max(dot(normal, light_from_ground), 0.0);
    if (direct > 1e-4) direct *= cursor_light(point, uv, toward_light, terrain);
    if (direct > 1e-4) direct *= sunlight(point, uv, toward_light, level, terrain, heights_size.x, heights_size.w);

    vec3 lamp = lamp_color.rgb;
    vec3 room = AMBIENT_COLOR * terrain.w + vec3(room_up.w * overhead_light(normal, east_north_up(room_up.xyz, point)));
    vec3 lit = color * (room + lamp * mix(direct, 1.0, LAMP_BOUNCE));
    if (direct > 0.0 && varnish.x > 0.0) {
        vec3 eye_from_ground = east_north_up(normalize(camera - point), point);
        vec3 halfway = normalize(light_from_ground + eye_from_ground);
        float mirrored = VARNISH_REFLECTANCE + (1.0 - VARNISH_REFLECTANCE) * pow(1.0 - max(dot(eye_from_ground, halfway), 0.0), 5.0);
        float lobe = VARNISH_STRENGTH * varnish.x * pow(max(dot(normal, halfway), 0.0), varnish.y);
        lit += lamp * (direct * mirrored * lobe);
    }
    return lit;
}
@end

// ---------------------------------------------------------------------------
// The mouse cursor's shadow on the globe's surface: cursor_light(). It is
// its own block because the lines on the map take the cursor's shadow too,
// and take nothing else of the terrain's lighting.
//
// A program that includes this block first includes the globe and
// surface_shading blocks and defines
//     float terrain_height(vec2 uv, float level)
//     vec2 cursor_occluder(vec2 at)
// to read its heights texture and the cursor's shadow map, and has among
// its uniforms camera_position and the seven cursor_ vectors that
// cursor_light() describes.
@block cursor_shadowing
// The narrowest a shadow's edge is, in radians: see SHADOW_SOFTNESS.
const float SHADOW_NARROWEST = 0.015;

// How far ground of a given height (as the heights texture holds it) is
// from the globe's centre. terrain.x and terrain.y are how far land is
// raised and the sea floor sunk, in globe radii per unit of the heights.
float ground_radius(float height, vec4 terrain) {
    height -= SEA_LEVEL;
    return 1.0 + height * (height > 0.0 ? terrain.x : terrain.y);
}

// How much of the lamp's beam the mouse cursor lets through to `point` of
// the unit sphere: 1 clear of its shadow, 0 in the middle of it.
//
// The cursor is a thing standing on the map with its hot spot on the
// ground: a model that the app draws (cursor_model.zig), or the system's
// cursor taken for a flat cut-out. Its shadow is found by shadow mapping.
// Each frame the cursor_shadow program draws the cursor as the lamp sees
// it, into a small texture: the shadow map, which holds for each of the
// lamp's rays how much of the ray the cursor covers and how high up the
// ray it does. The lamp is far away next to the cursor's size, so its rays
// through the cursor are taken for parallel. Ground is in the shadow where
// the ray from it toward the lamp is covered higher up than the ground is.
//
// The shadow's edge is soft, as the mountains' are, by percentage-closer
// soft shadows: a first set of samples around the ground's place in the
// map finds how high the cursor is above it on average, the penumbra is
// as wide as that height makes it, and a second set of samples over a
// disc that wide gives the share of it the cursor covers. Both sets are
// Vogel's spiral, which fills a disc evenly with any number of points.
//
// References:
//   Williams, L. (1978). Casting curved shadows on curved surfaces.
//   SIGGRAPH '78. https://doi.org/10.1145/800248.807402
//   Fernando, R. (2005). Percentage-closer soft shadows. ACM SIGGRAPH 2005
//   Sketches. https://doi.org/10.1145/1187112.1187153
//   Vogel, H. (1979). A better way to construct the sunflower head.
//   Mathematical Biosciences 44(3-4), 179-189.
//   https://doi.org/10.1016/0025-5564(79)90080-4
//   Jimenez, J. (2014). Next generation post processing in Call of Duty:
//   Advanced Warfare. Advances in Real-Time Rendering in Games, SIGGRAPH
//   2014 course. (Interleaved gradient noise, which turns the samples.)
//   https://www.iryoku.com/next-generation-post-processing-in-call-of-duty-advanced-warfare/
//
// The cursor keeps its size on the screen, so lengths here are in pixels
// as they are at the tip (the point of the ground under the hot spot),
// and the map is laid out in "cursor space" (cursor_model.zig).
//
// cursor_ray:    xyz = the view ray through the hot spot; w = the angle a
//                pixel subtends, so that a pixel at the tip is its distance
//                from the eye times this; 0 while the cursor casts no shadow
// cursor_ground: x = how far the sea floor is sunk where the cursor is
//                (terrain.y of the sphere program), so that every program
//                finds the same tip; y = the penumbra's width as a share of
//                what the cursor's height above the ground would make it
//                (less than 1 for an exaggerated shadow); z = the widest
//                the penumbra gets, in pixels; w = how much higher than the
//                ground the cursor must be to shade it, in pixels
// cursor_u, cursor_v: a point's place in the shadow map is (u.xyz . p +
//                u.w, v.xyz . p + v.w), where p is the point's offset from
//                the tip in pixels, in the world's axes
// cursor_w:      the same for the point's height toward the lamp, in pixels
//                above the lowest the map holds
// cursor_x, cursor_y: xyz = where a fragment one pixel further along
//                gl_FragCoord's x and y is drawn from, in the world's axes
//                (the cursor is drawn without perspective); w = the
//                middle of the hot spot's pixel, in gl_FragCoord's terms
// `uv` is sphere_uv(point); `light` points toward the lamp.
const int CURSOR_SEARCH_SAMPLES = 24;
const int CURSOR_SHADOW_SAMPLES = 32;
// The side of the shadow map in pixels; matches `shadow_map_size` in
// renderer.zig.
const float CURSOR_SHADOW_MAP_SIZE = 1024.0;
// The cursor's own share of the light's height for its penumbra (see
// SHADOW_SOFTNESS): the cursor stands hundreds of pixels tall where a
// mountain stands a few, and at the mountains' share its shadow's edge
// would be tens of pixels wide. Matches `cursor_shadow_softness` in
// renderer.zig.
const float CURSOR_SHADOW_SOFTNESS = 0.03;

// The nth of `count` points of Vogel's spiral in the unit disc.
vec2 vogel_disc(int nth, int count) {
    float turn = float(nth) * 2.39996323; // the golden angle
    return sqrt((float(nth) + 0.5) / float(count)) * vec2(cos(turn), sin(turn));
}

float cursor_light(vec3 point, vec2 uv, vec3 light, vec4 terrain) {
    if (cursor_ray.w <= 0.0) return 1.0;

    // The tip: where the ray through the hot spot meets the ground. The
    // ground's height there is not known until the place is, so the ray is
    // met with a sphere whose radius is corrected twice.
    vec3 eye = camera_position.xyz;
    float along = -dot(eye, cursor_ray.xyz);
    float miss_squared = dot(eye, eye) - along * along;
    vec4 ground_at_tip = vec4(terrain.x, cursor_ground.x, 0.0, 0.0);
    vec3 tip = eye + (along - sqrt(max(1.0 - miss_squared, 0.0))) * cursor_ray.xyz;
    for (int i = 0; i < 2; i++) {
        float radius = ground_radius(terrain_height(sphere_uv(normalize(tip)), terrain.z), ground_at_tip);
        tip = eye + (along - sqrt(max(radius * radius - miss_squared, 0.0))) * cursor_ray.xyz;
    }

    // The ground's place in the shadow map, and its height toward the lamp.
    // The cursor is drawn without perspective on a flat map: on the
    // plane that touches the globe at the tip, and what lies on that
    // plane is drawn where it lies. So the ground is put where the cursor
    // has it: as many pixels to the side of the tip as this fragment is
    // on the screen, and on that plane, raised by as much as the ground
    // is higher than at the tip. Left on the globe, which falls away
    // beneath that plane and is seen in perspective, the ground would be
    // some pixels from where the cursor meets it, and the lamp would
    // light the water between a hull and its shadow.
    vec3 ground = point * ground_radius(terrain_height(uv, terrain.z), terrain);
    float pixel = distance(tip, eye) * cursor_ray.w;
    vec3 from_tip = (ground - tip) / pixel;
    vec3 up = normalize(tip);
    float facing = dot(up, cursor_ray.xyz);
    if (facing < -0.05) {
        vec3 aside = (gl_FragCoord.x - cursor_x.w) * cursor_x.xyz + (gl_FragCoord.y - cursor_y.w) * cursor_y.xyz;
        float raised = (length(ground) - length(tip)) / pixel;
        from_tip = aside + cursor_ray.xyz * ((raised - dot(up, aside)) / facing);
    }
    vec2 at = vec2(dot(cursor_u.xyz, from_tip) + cursor_u.w, dot(cursor_v.xyz, from_tip) + cursor_v.w);
    if (any(lessThan(at, vec2(0.0))) || any(greaterThan(at, vec2(1.0)))) return 1.0;
    float clear_above = dot(cursor_w.xyz, from_tip) + cursor_w.w + cursor_ground.w;
    // The map's size in pixels of the screen need not be the same both ways.
    vec2 per_pixel = vec2(length(cursor_u.xyz), length(cursor_v.xyz));

    // How high above the ground the cursor is, among the rays that could
    // be in the penumbra. The map's red is how much of a ray is covered;
    // its green is the height times that, so that the two stay in step
    // where the GPU blends neighbouring pixels of the map.
    float found = 0.0;
    float height = 0.0;
    for (int i = -1; i < CURSOR_SEARCH_SAMPLES; i++) {
        // The first sample is the ground's own ray.
        vec2 aside = i < 0 ? vec2(0.0) : vogel_disc(i, CURSOR_SEARCH_SAMPLES) * cursor_ground.z * per_pixel;
        vec2 occluder = cursor_occluder(at + aside);
        if (occluder.x > 0.02 && occluder.y > clear_above * occluder.x) {
            found += 1.0;
            height += occluder.y / occluder.x - clear_above;
        }
    }
    if (found == 0.0) return 1.0;

    // The penumbra widens with that height at the rate the mountains'
    // shadows do, and is never narrower than the map's own pixels, nor
    // than the screen's: a map finer than the screen would otherwise be
    // sampled at points, and the shadow's edge would be jagged.
    float soft = max(CURSOR_SHADOW_SOFTNESS * dot(point, light), SHADOW_NARROWEST);
    float narrowest = max(1.5 / (CURSOR_SHADOW_MAP_SIZE * min(per_pixel.x, per_pixel.y)), 0.75);
    float penumbra = clamp(soft * (height / found) * cursor_ground.y, narrowest, max(cursor_ground.z, narrowest));
    // The disc is turned by a different angle at each pixel (interleaved
    // gradient noise), so that the steps between so few samples show as
    // fine grain and not as bands along the shadow's edge.
    float turn = 6.2831853 * fract(52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715))));
    mat2 turned = mat2(cos(turn), sin(turn), -sin(turn), cos(turn));
    float covered = 0.0;
    for (int i = 0; i < CURSOR_SHADOW_SAMPLES; i++) {
        vec2 occluder = cursor_occluder(at + (turned * vogel_disc(i, CURSOR_SHADOW_SAMPLES)) * penumbra * per_pixel);
        if (occluder.y > clear_above * occluder.x) covered += occluder.x;
    }
    return 1.0 - covered / float(CURSOR_SHADOW_SAMPLES);
}
@end

// ---------------------------------------------------------------------------
// The graticule: meridians and parallels at a fixed spacing, and the five
// named circles of latitude. It is not geometry: every program that paints
// the globe's surface (sphere, seabed, fill) lays it over its own pixels, so
// it lies on the terrain exactly, and is hidden wherever the surface is.
// graticule.zig fills in the four parameters:
//   color    rgb, and a = the opacity of the whole layer (0 leaves it out)
//   equator  rgb, the equator's colour
//   grid   x = degrees between the lines of the grid, y = their opacity,
//          z = the obliquity of the ecliptic in degrees, which is the
//          latitude of the tropics and the colatitude of the polar circles,
//          w = the period of the dashes, in degrees of arc
//   named  x = how many times the width of a grid line the equator has;
//          the opacity of y = the tropics, z = the polar circles (0 leaves
//          one out); w = how many times the width of a grid line those have

@block graticule
// Half the width of a grid line, in pixels.
const float GRATICULE_HALF_WIDTH = 0.9;
// The share of a dash period that is inked.
const float GRATICULE_DASH_DUTY = 0.6;

// How much of a pixel a line covers, given the distance from the pixel to
// the line's centre and the size of a pixel, both in degrees.
float graticule_line(float degrees_from_line, float degrees_per_pixel, float half_width) {
    return 1.0 - smoothstep(half_width - 0.5, half_width + 0.5, degrees_from_line / max(degrees_per_pixel, 1e-6));
}

// How much of a pixel at `longitude` is inked by `count` dashes spaced
// evenly round a parallel.
float graticule_dash_train(float longitude, float longitude_per_pixel, float count) {
    float phase = fract(longitude / 360.0 * count);
    float phase_per_pixel = max(longitude_per_pixel / 360.0 * count, 1e-6);
    return clamp((0.5 * GRATICULE_DASH_DUTY - abs(phase - 0.5)) / phase_per_pixel + 0.5, 0.0, 1.0);
}

// The dashes of the parallel at `latitude`, whose period is as near
// `period` degrees of arc as a whole power of two of dashes round the
// parallel allows: the dashes then meet at the antimeridian, and stay
// where they are while the camera's altitude changes `period`. Near the
// period at which their number doubles, the two trains are cross-faded.
float graticule_dashes(float longitude, float longitude_per_pixel, float latitude, float period) {
    float level = log2(360.0 * cos(radians(latitude)) / period);
    float count = exp2(floor(level));
    float coarse = graticule_dash_train(longitude, longitude_per_pixel, count);
    float fine = graticule_dash_train(longitude, longitude_per_pixel, count * 2.0);
    return mix(coarse, fine, smoothstep(0.75, 1.0, fract(level)));
}

// The opacity of the graticule over the pixel that equirect_uv() gave `uv`
// and its derivatives for, before the layer's own opacity (color.a): x of
// all its lines together, y of the equator alone.
vec2 graticule_opacity(vec2 uv, vec2 uv_dx, vec2 uv_dy, vec4 grid, vec4 named) {
    // Longitude and latitude here, and the size of a pixel, in degrees.
    vec2 at = vec2(uv.x - 0.5, 0.5 - uv.y) * vec2(360.0, 180.0);
    vec2 per_pixel = (abs(uv_dx) + abs(uv_dy)) * vec2(360.0, 180.0);

    float spacing = grid.x;
    vec2 from_line = abs(fract(at / spacing + 0.5) - 0.5) * spacing;
    // Lines fade out where they would be packed closer than a few pixels apart.
    vec2 uncrowded = 1.0 - smoothstep(0.1, 0.3, per_pixel / spacing);
    // Meridians crowd together at the poles, so stop them short.
    float meridians = graticule_line(from_line.x, per_pixel.x, GRATICULE_HALF_WIDTH) * uncrowded.x * (1.0 - smoothstep(80.0, 84.0, abs(at.y)));
    float parallels = graticule_line(from_line.y, per_pixel.y, GRATICULE_HALF_WIDTH) * uncrowded.y;
    float opacity = grid.y * max(meridians, parallels);

    // The equator is a parallel of every grid: at one width it is that line.
    float latitude = abs(at.y);
    float equator = grid.y * graticule_line(latitude, per_pixel.y, GRATICULE_HALF_WIDTH * named.x) * uncrowded.y;

    // The other named circles are dashed.
    float half_width = GRATICULE_HALF_WIDTH * named.w;
    float tropic = grid.z;
    float polar_circle = 90.0 - grid.z;
    opacity = max(opacity, named.y * graticule_line(abs(latitude - tropic), per_pixel.y, half_width)
        * graticule_dashes(at.x, per_pixel.x, tropic, grid.w));
    opacity = max(opacity, named.z * graticule_line(abs(latitude - polar_circle), per_pixel.y, half_width)
        * graticule_dashes(at.x, per_pixel.x, polar_circle, grid.w));
    return vec2(max(opacity, equator), equator);
}

// The graticule's colour over that pixel: rgb, and a = its opacity there.
vec4 graticule_ink(vec2 uv, vec2 uv_dx, vec2 uv_dy, vec4 color, vec4 equator_color, vec4 grid, vec4 named) {
    vec2 opacity = graticule_opacity(uv, uv_dx, uv_dy, grid, named);
    return vec4(mix(color.rgb, equator_color.rgb, opacity.y / max(opacity.x, 1e-6)), color.a * opacity.x);
}
@end

// ---------------------------------------------------------------------------
// The sea: what the sphere and seabed programs have in common. Both colour
// the sea the same way; they differ in how they find which point of the sea
// floor a pixel shows.

// The picture that covers the globe: a map picture of the user's, or the
// satellite one, which has tiles of a finer picture to show where it would
// be magnified (satellite_tiles.zig).
@block picture
layout(binding=5) uniform texture2D base_map;
layout(binding=6) uniform texture2D tile_slots;
layout(binding=7) uniform texture2DArray tiles;
layout(binding=3) uniform sampler picture_sampler;
layout(binding=4) uniform sampler tile_sampler;

// Its colour at `uv`, which equirect_uv() gave with its derivatives.
// `grid` is how many columns of tiles there are (twice as many as rows:
// a tile is square), how much of a tile's width each of its gutters is,
// and the width of base_map in pixels; or zeros where there are no tiles.
vec3 picture_color(vec2 uv, vec2 uv_dx, vec2 uv_dy, vec3 grid) {
    vec3 color = textureGrad(sampler2D(base_map, picture_sampler), uv, uv_dx, uv_dy).rgb;
    if (grid.z <= 0.0) return color;
    // How many of base_map's pixels a pixel of the screen covers.
    vec2 base_size = vec2(grid.z, grid.z * 0.5);
    float covered = max(length(uv_dx * base_size), length(uv_dy * base_size));
    if (covered >= 1.5) return color;
    vec2 tiles_across = vec2(grid.x, grid.x * 0.5);
    vec2 at = vec2(fract(uv.x), clamp(uv.y, 0.0, 0.999999)) * tiles_across;
    float slot = texelFetch(sampler2D(tile_slots, picture_sampler), ivec2(at), 0).r * 255.0;
    if (slot < 0.5) return color;
    // The tile's own pixels lie between its gutters.
    float inside = 1.0 - 2.0 * grid.y;
    vec2 within = grid.y + fract(at) * inside;
    vec3 fine = textureGrad(sampler2DArray(tiles, tile_sampler), vec3(within, slot - 1.0), uv_dx * tiles_across * inside, uv_dy * tiles_across * inside).rgb;
    return mix(fine, color, smoothstep(1.0, 1.5, covered));
}
@end

@block sea_inputs
layout(binding=0) uniform sphere_params {
    vec4 camera_position;
    // The view ray through a pixel is forward + screen.x * right + screen.y * up.
    vec4 ray_right;
    vec4 ray_up;
    vec4 ray_forward;
    vec4 ocean_color;
    vec4 sky_color;
    vec4 graticule_color; // these four: see the graticule block
    vec4 graticule_equator;
    vec4 graticule_grid;
    vec4 graticule_named;
    vec4 options;         // x = base map opacity, for the sea; yzw: see picture_color()
    vec4 look;            // see shade_surface()
    vec4 light;           // where the lamp is; see light_toward()
    vec4 lamp_color;      // see terrain_light()
    vec4 varnish;         // see terrain_light()
    vec4 relief;          // see terrain_light()
    vec4 room_up;         // see terrain_light()
    vec4 terrain;         // see terrain_light(); y, how far the sea floor is sunk, is 0 for a level sea
    vec4 heights_size;    // see terrain_light()
    vec4 heights_tiles;   // see fine_normal()
    vec4 cursor_ray;      // these five: see cursor_light()
    vec4 cursor_ground;
    vec4 cursor_u;
    vec4 cursor_v;
    vec4 cursor_w;
    vec4 cursor_x;
    vec4 cursor_y;
};
layout(binding=1) uniform texture2D heights;        // land heights and sea depths
layout(binding=2) uniform texture2D highest_ground; // see highest_ground.zig
layout(binding=4) uniform texture2D cursor_shadow_map; // see cursor_light()
layout(binding=10) uniform texture2D slope_variance; // see slope_variance.zig
layout(binding=0) uniform sampler map_sampler;
layout(binding=2) uniform sampler cursor_sampler;

float terrain_height(vec2 uv, float level) {
    return textureLod(sampler2D(heights, map_sampler), uv, level).r;
}
float terrain_highest(vec2 uv, float level) {
    return textureLod(sampler2D(highest_ground, map_sampler), uv, level).r;
}
float terrain_roughness(vec2 uv, float level) {
    return textureLod(sampler2D(slope_variance, map_sampler), uv, level).r;
}
vec2 cursor_occluder(vec2 at) {
    return textureLod(sampler2D(cursor_shadow_map, cursor_sampler), at, 0.0).rg;
}
@end

@block sea
// The mip level of the heights that the glow around the globe follows.
const float GLOW_LEVEL = 7.0;

// How far the sea floor lies from the globe's centre below `position`.
// Anything at or above sea level counts as sea level.
float floor_radius(vec3 position, float level) {
    float height = terrain_height(sphere_uv(normalize(position)), level);
    return 1.0 + min(height - SEA_LEVEL, 0.0) * terrain.y;
}

// The colour of the sea (or of the base map image) at `point` of the unit
// sphere, lit. `uv` is sphere_uv(point); `level` is the mip level of the
// heights that suits the screen.
vec3 sea_color(vec3 point, vec2 uv, vec2 uv_dx, vec2 uv_dy, float level) {
    vec3 map_color = picture_color(uv, uv_dx, uv_dy, options.yzw);
    vec3 color = mix(ocean_color.rgb, map_color, options.x);
    return terrain_light(color, point, uv, level, camera_position.xyz, light, lamp_color, varnish, relief, room_up, terrain, heights_size);
}

// Lays the graticule over `color`, for the pixel that equirect_uv() gave
// `uv` and its derivatives for.
vec3 with_graticule(vec3 color, vec2 uv, vec2 uv_dx, vec2 uv_dy) {
    if (graticule_color.a <= 0.0) return color;
    vec4 ink = graticule_ink(uv, uv_dx, uv_dy, graticule_color, graticule_equator, graticule_grid, graticule_named);
    return mix(color, ink.rgb, ink.a);
}
@end

// ---------------------------------------------------------------------------
// sphere

@vs sphere_vs
in vec2 position; // full-screen triangle, already in clip space
out vec2 screen;  // -1..1, y up

void main() {
    // As far away as can be: this is drawn last, and the depth buffer keeps
    // it from being worked out where land or the seabed mesh already is.
    gl_Position = vec4(position, 1.0, 1.0);
    screen = position;
}
@end

@fs sphere_fs
@include_block globe
@include_block surface_shading
@include_block equirect
@include_block sea_inputs
@include_block cursor_shadowing
@include_block terrain_lighting
@include_block graticule
@include_block picture
@include_block sea

in vec2 screen;
out vec4 frag_color;

void main() {
    vec3 origin = camera_position.xyz;
    vec3 ray = normalize(ray_forward.xyz + screen.x * ray_right.xyz + screen.y * ray_up.xyz);

    // Ray/unit-sphere intersection. `miss` is how far the ray passes from the
    // globe's centre: below 1 it hits, above 1 it is sky.
    float along = -dot(origin, ray);
    float miss = length(origin + along * ray);
    // The size of a pixel at the globe's edge, in globe radii.
    float pixel = fwidth(miss);
    float coverage = clamp(0.5 - (miss - 1.0) / pixel, 0.0, 1.0);

    // These are computed for sky pixels too (where they are meaningless),
    // because screen-space derivatives must not sit inside a branch.
    float half_chord = sqrt(max(1.0 - miss * miss, 0.0));
    // Where the ray meets the smooth globe, which is the sea's surface. The
    // sizes of things on screen are measured here, where they vary smoothly
    // from pixel to pixel.
    vec3 surface = normalize(origin + (along - half_chord) * ray);
    vec2 uv_dx, uv_dy;
    vec2 surface_uv = equirect_uv(surface, uv_dx, uv_dy);
    float level = detail_level(uv_dx, uv_dy, heights_size.xy);

    // How far the ray passes from the globe's outline; 0 when it hits.
    float clearance = max(miss - 1.0, 0.0);
    if (terrain.y > 0.0) {
        // A sunken sea floor is a mesh, drawn by the seabed program, and
        // only the sky is left to draw here. The globe's outline is then
        // no longer a circle: over the sea it is the floor itself. The
        // glow is measured from where the ray comes closest to the globe,
        // against a heavily blurred floor, so that a lone seamount under
        // that one spot does not send a streak of glow out into the sky.
        vec3 closest = origin + along * ray;
        clearance = max(miss - floor_radius(closest, max(level, GLOW_LEVEL)), 0.0);
        coverage = 0.0;
    }

    // Sky, with a thin atmospheric glow hugging the globe's outline.
    vec3 color = sky_color.rgb + vec3(0.30, 0.50, 0.85) * exp(-clearance * 45.0) * look.z;
    // Lighting the sea is the costly part, so it is left out for pixels
    // that show none of it.
    if (coverage > 0.0) {
        vec3 sea = sea_color(surface, sphere_uv(surface), uv_dx, uv_dy, level);
        sea = with_graticule(sea, surface_uv, uv_dx, uv_dy);
        color = mix(color, shade_surface(sea, surface, origin, look), coverage);
    }
    frag_color = vec4(color, 1.0);
}
@end

@program sphere sphere_vs sphere_fs

// ---------------------------------------------------------------------------
// seabed
//
// The sunken sea floor as a mesh: a grid covering the whole globe, whose
// vertices are lowered by the depth of the sea, just as the land's are
// raised by its height. It is drawn whenever the floor is sunk ("Sea
// floor" in the menu), and the sphere program then draws only the sky.

@vs seabed_vs
@include_block globe
@include_block raised_relief

layout(binding=1) uniform seabed_vs_params {
    mat4 view_projection;
    // x = how far the floor is sunk, in globe radii per unit of the heights;
    // y = mip level of the heights to sample; z = a little extra depth for
    // the whole floor (in units of the heights), which keeps it clear of
    // the land lying over it
    vec4 shape;
};
layout(binding=3) uniform texture2D seabed_heights;
layout(binding=1) uniform sampler seabed_sampler;
in vec3 position; // on the unit sphere
out vec3 world_position;

void main() {
    float height = textureLod(sampler2D(seabed_heights, seabed_sampler), sphere_uv(position), shape.y).r;
    float sunk = (min(height - SEA_LEVEL, 0.0) - shape.z) * shape.x;
    gl_Position = view_projection * vec4(position * (1.0 + sunk), 1.0);
    world_position = position;
}
@end

@fs seabed_fs
@include_block globe
@include_block surface_shading
@include_block equirect
@include_block sea_inputs
@include_block cursor_shadowing
@include_block terrain_lighting
@include_block graticule
@include_block picture
@include_block sea

in vec3 world_position;
out vec4 frag_color;

void main() {
    vec3 point = normalize(world_position);
    vec2 uv_dx, uv_dy;
    vec2 uv = equirect_uv(point, uv_dx, uv_dy);
    float level = detail_level(uv_dx, uv_dy, heights_size.xy);

    vec3 color = sea_color(point, uv, uv_dx, uv_dy, level);
    color = with_graticule(color, uv, uv_dx, uv_dy);
    frag_color = vec4(shade_surface(color, point, camera_position.xyz, look), 1.0);
}
@end

@program seabed seabed_vs seabed_fs

// ---------------------------------------------------------------------------
// fill

@vs fill_vs
@include_block globe
@include_block raised_relief

layout(binding=1) uniform fill_vs_params {
    mat4 view_projection;
    // x = raised relief scale (see raise()), y = mip level of the heights to
    // sample, z = how far to nudge toward the camera (lakes lie exactly on
    // the land under them, and must win)
    vec4 relief_shape;
};
// The same height map the fragment shader reads as `heights`; a texture
// used by both stages has to be declared once for each.
layout(binding=3) uniform texture2D shape_heights;
layout(binding=1) uniform sampler shape_sampler;
in vec3 position; // on the unit sphere
in vec4 color0;
out vec3 world_position;  // on the unit sphere, for shading
out vec3 raised_position; // where the vertex really is
out vec4 vertex_color;

void main() {
    float height = textureLod(sampler2D(shape_heights, shape_sampler), sphere_uv(position), relief_shape.y).r;
    raised_position = raise(position, height, relief_shape.x);
    gl_Position = view_projection * vec4(raised_position, 1.0);
    gl_Position.z -= relief_shape.z * gl_Position.w;
    world_position = position;
    vertex_color = color0;
}
@end

@fs fill_fs
@include_block globe
@include_block surface_shading
@include_block equirect
@include_block raised_relief

// The land is lit as the sea is, from the same inputs with the land's own
// values: see the sea_inputs block.
@include_block sea_inputs

layout(binding=2) uniform fill_fs_params {
    // The fill is painted in rgb instead of its own colour, as far as a
    // says: a region's colour fades in from its country's.
    vec4 tint;
    // x = how much of the land's colour is the map picture's: the
    // satellite map shows through the countries' colours.
    vec4 picture;
    // The look of the graticule, which is not dimmed with the land of the
    // countries beside the one entered.
    vec4 graticule_look;
};
@include_block cursor_shadowing
@include_block terrain_lighting
@include_block graticule
@include_block picture

in vec3 world_position;
in vec3 raised_position;
in vec4 vertex_color;
out vec4 frag_color;

void main() {
    vec3 point = normalize(world_position);
    vec2 uv_dx, uv_dy;
    vec2 uv = equirect_uv(point, uv_dx, uv_dy);
    vec3 land = mix(vertex_color.rgb, tint.rgb, tint.a);
    if (picture.x > 0.0) land = mix(land, picture_color(uv, uv_dx, uv_dy, options.yzw), picture.x);
    vec3 color = terrain_light(land, point, uv, detail_level(uv_dx, uv_dy, heights_size.xy), camera_position.xyz, light, lamp_color, varnish, relief, room_up, terrain, heights_size);
    vec3 shaded = shade_surface(color, point, camera_position.xyz, look);
    if (graticule_color.a > 0.0) {
        vec4 ink = graticule_ink(uv, uv_dx, uv_dy, graticule_color, graticule_equator, graticule_grid, graticule_named);
        shaded = mix(shaded, shade_surface(ink.rgb, point, camera_position.xyz, graticule_look), ink.a);
    }
    frag_color = vec4(shaded, 1.0);
    if (behind_globe(raised_position, camera_position.xyz)) discard;
}
@end

@program fill fill_vs fill_fs

// ---------------------------------------------------------------------------
// line
//
// Each instance is one segment between two points on the sphere. The four
// vertices of a quad are pushed out sideways in screen space, so lines keep
// the same width in pixels at every zoom level.
//
// A line is ink on the map, and is lit as the map is: by the room and the
// lamp as level ground at each of its ends would be, and in the cursor's
// shadow as that ground is (terrain_light(), less the slopes, the
// mountains' shadows and the varnish's highlight, which a line a pixel or
// two wide does not show).

@vs line_vs
@include_block globe
@include_block surface_shading
@include_block raised_relief

layout(binding=0) uniform line_vs_params {
    mat4 view_projection;
    vec4 camera_position;
    vec4 viewport;       // xy = size in pixels
    vec4 relief_shape;   // as in fill_vs_params, so lines stay on the raised land
    // As terrain_light()'s light, lamp_color and room_up, with the
    // strength of the ambient light in line_light.w: -1 leaves the lines
    // unlit.
    vec4 line_light;
    vec4 line_lamp_color;
    vec4 line_room_up;
    // Per line style (coast, border, lake shore, border between regions):
    vec4 colors[4];
    vec4 half_widths[4]; // x = half the line's width in pixels
};
layout(binding=0) uniform texture2D line_heights;
layout(binding=0) uniform sampler line_sampler;
in vec2 corner;      // x: 0 at the segment's start, 1 at its end; y: -1 or +1 side
in vec3 start_point; // per instance
in vec3 end_point;   // per instance
in float style;      // per instance
out float across;    // signed distance from the line's centre, in pixels
out float half_width;
out vec4 line_color;
// The light on the line: what reaches it whatever stands in the way, and
// what the cursor's shadow takes from it.
out vec3 steady_light;
out vec3 blocked_light;
out vec3 ground_point;

void main() {
    int style_index = int(style + 0.5);
    half_width = half_widths[style_index].x;
    line_color = colors[style_index];
    ground_point = corner.x < 0.5 ? start_point : end_point;
    steady_light = vec3(1.0);
    blocked_light = vec3(0.0);
    if (line_light.w >= 0.0) {
        float direct = max(dot(ground_point, normalize(line_light.xyz - ground_point)), 0.0);
        steady_light = AMBIENT_COLOR * line_light.w + vec3(line_room_up.w * overhead_light(ground_point, line_room_up.xyz)) + line_lamp_color.rgb * LAMP_BOUNCE;
        blocked_light = line_lamp_color.rgb * (direct * (1.0 - LAMP_BOUNCE));
    }

    // Raise both ends exactly as the land's own vertices are raised.
    vec3 raised_start = raise(start_point, textureLod(sampler2D(line_heights, line_sampler), sphere_uv(start_point), relief_shape.y).r, relief_shape.x);
    vec3 raised_end = raise(end_point, textureLod(sampler2D(line_heights, line_sampler), sphere_uv(end_point), relief_shape.y).r, relief_shape.x);

    // Hide segments on the far side of the globe.
    if (behind_globe((raised_start + raised_end) * 0.5, camera_position.xyz)) {
        gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
        across = 0.0;
        return;
    }

    vec4 clip_start = view_projection * vec4(raised_start, 1.0);
    vec4 clip_end = view_projection * vec4(raised_end, 1.0);
    vec2 pixel_start = clip_start.xy / clip_start.w * viewport.xy * 0.5;
    vec2 pixel_end = clip_end.xy / clip_end.w * viewport.xy * 0.5;
    vec2 direction = pixel_end - pixel_start;
    float segment_length = length(direction);
    direction = segment_length > 1e-5 ? direction / segment_length : vec2(1.0, 0.0);
    vec2 normal = vec2(-direction.y, direction.x);

    // One extra pixel each side for the anti-aliased edge, and a little
    // overshoot lengthwise so consecutive segments join without gaps.
    float reach = half_width + 1.0;
    across = corner.y * reach;
    vec2 offset = normal * across + direction * (corner.x * 2.0 - 1.0) * half_width * 0.5;

    vec4 clip = mix(clip_start, clip_end, corner.x);
    clip.xy += offset / (viewport.xy * 0.5) * clip.w;
    // A nudge toward the camera, so the line is not buried in the land it lies on.
    clip.z -= relief_shape.z * clip.w;
    gl_Position = clip;
}
@end

@fs line_fs
@include_block globe
@include_block surface_shading

layout(binding=1) uniform line_fs_params {
    vec4 camera_position;
    vec4 shadow_light;   // where the lamp is; see light_toward()
    vec4 shadow_terrain; // see terrain_light()
    vec4 cursor_ray;     // these seven: see cursor_light()
    vec4 cursor_ground;
    vec4 cursor_u;
    vec4 cursor_v;
    vec4 cursor_w;
    vec4 cursor_x;
    vec4 cursor_y;
};
layout(binding=1) uniform texture2D line_ground_heights;
layout(binding=4) uniform texture2D line_cursor_shadow_map; // see cursor_light()
layout(binding=1) uniform sampler line_ground_sampler;
layout(binding=2) uniform sampler line_cursor_sampler;

float terrain_height(vec2 uv, float level) {
    return textureLod(sampler2D(line_ground_heights, line_ground_sampler), uv, level).r;
}
vec2 cursor_occluder(vec2 at) {
    return textureLod(sampler2D(line_cursor_shadow_map, line_cursor_sampler), at, 0.0).rg;
}
@include_block cursor_shadowing

in float across;
in float half_width;
in vec4 line_color;
in vec3 steady_light;
in vec3 blocked_light;
in vec3 ground_point;
out vec4 frag_color;

void main() {
    float alpha = clamp(half_width + 0.5 - abs(across), 0.0, 1.0);
    vec3 point = normalize(ground_point);
    float cursor = cursor_light(point, sphere_uv(point), normalize(shadow_light.xyz - point), shadow_terrain);
    frag_color = vec4(line_color.rgb * (steady_light + blocked_light * cursor), line_color.a * alpha);
}
@end

@program line line_vs line_fs

// ---------------------------------------------------------------------------
// label
//
// Country names: triangles lying on the globe (built in labels.zig),
// textured from a font atlas that stores, for each character, the distance
// to its outline rather than its picture (see sdf_font.zig). Half and above
// is inside the character.
//
// A name is ink printed on the map, under the varnish: its glyphs and their
// halos are lit as the ground they lie on is, by terrain_light().

@vs label_vs
@include_block globe
@include_block raised_relief

layout(binding=0) uniform label_vs_params {
    mat4 view_projection;
    vec4 camera_position;
    vec4 relief_shape; // as in fill_vs_params: names ride on the raised land, nudged toward the camera
    // x = how many pixels a radian of arc on the globe covers when seen
    //     from one globe radius away
    // y = names whose capitals are shorter than this many pixels are hidden,
    // z = ...and so are those taller than this
    // w = opacity
    vec4 sizes;
    // The country that has been entered (main.zig). x = which it is, as
    // `owner` numbers them; y = the cap height of the largest name among
    // its regions, in radians of arc; z = how far it has been entered, 0
    // (not at all) to 1.
    vec4 entered;
    // What entering a country does to the countries' names. Its own gives
    // way to its regions' names: as the largest of those grows from x to
    // y pixels of cap height, it fades to z of its opacity. The others
    // fade to w of theirs.
    vec4 ghost;
};
layout(binding=0) uniform texture2D label_heights;
layout(binding=0) uniform sampler label_heights_sampler;
in vec3 position; // on the unit sphere
in vec2 texcoord0;
in float size;    // the name's capital height in radians of arc; negative for plain lines
in vec4 color0;
in vec4 halo0;    // the colour of the country beneath; see label_fs
in float owner;    // which country's name this is; -1 for the name of anything else
out vec2 uv;
out vec4 color;
out vec4 halo_color;
out vec3 raised_position;

void main() {
    float height = textureLod(sampler2D(label_heights, label_heights_sampler), sphere_uv(position), relief_shape.y).r;
    raised_position = raise(position, height, relief_shape.x);
    gl_Position = view_projection * vec4(raised_position, 1.0);
    gl_Position.z -= relief_shape.z * gl_Position.w;
    uv = texcoord0;

    float pixels = size * sizes.x / distance(camera_position.xyz, raised_position);
    float shown = smoothstep(sizes.y * 0.85, sizes.y, pixels) * (1.0 - smoothstep(sizes.z, sizes.z * 1.6, pixels));
    if (size < 0.0) shown = 1.0;
    if (entered.z > 0.0) {
        if (owner >= 0.0 && abs(owner - entered.x) < 0.5) {
            float sub_pixels = entered.y * sizes.x / distance(camera_position.xyz, raised_position);
            shown *= mix(1.0, ghost.z, smoothstep(ghost.x, ghost.y, sub_pixels) * entered.z);
        } else {
            shown *= mix(1.0, ghost.w, entered.z);
        }
    }
    color = vec4(color0.rgb, color0.a * shown * sizes.w);
    halo_color = halo0;
}
@end

@fs label_fs
@include_block globe
@include_block surface_shading
@include_block equirect
@include_block raised_relief

layout(binding=1) uniform label_fs_params {
    vec4 camera_position;
    // x = the halo's strength, y = how far it is lightened toward white,
    // z = 1 to draw the halos and 0 to draw the glyphs
    vec4 halo;
    // rgb = a halo colour to use instead of the countries' own, when a = 1
    vec4 plain_halo;
    vec4 look; // see tone(): the halo is coloured as the land is
    vec4 light;         // these seven: see terrain_light()
    vec4 lamp_color;
    vec4 varnish;
    vec4 relief;
    vec4 room_up;
    vec4 terrain;
    vec4 heights_size;
    vec4 heights_tiles; // see fine_normal()
    vec4 cursor_ray;    // these five: see cursor_light()
    vec4 cursor_ground;
    vec4 cursor_u;
    vec4 cursor_v;
    vec4 cursor_w;
    vec4 cursor_x;
    vec4 cursor_y;
};
layout(binding=12) uniform texture2D label_ground_heights;
layout(binding=1) uniform texture2D label_highest_ground; // see highest_ground.zig
layout(binding=4) uniform texture2D label_cursor_shadow_map; // see cursor_light()
layout(binding=10) uniform texture2D label_slope_variance; // see slope_variance.zig
layout(binding=11) uniform texture2D label_atlas;
layout(binding=3) uniform sampler label_ground_sampler;
layout(binding=2) uniform sampler label_cursor_sampler;
layout(binding=6) uniform sampler label_sampler;

float terrain_height(vec2 uv, float level) {
    return textureLod(sampler2D(label_ground_heights, label_ground_sampler), uv, level).r;
}
float terrain_highest(vec2 uv, float level) {
    return textureLod(sampler2D(label_highest_ground, label_ground_sampler), uv, level).r;
}
float terrain_roughness(vec2 uv, float level) {
    return textureLod(sampler2D(label_slope_variance, label_ground_sampler), uv, level).r;
}
vec2 cursor_occluder(vec2 at) {
    return textureLod(sampler2D(label_cursor_shadow_map, label_cursor_sampler), at, 0.0).rg;
}
@include_block cursor_shadowing
@include_block terrain_lighting

in vec2 uv;
in vec4 color;
in vec4 halo_color;
in vec3 raised_position;
out vec4 frag_color;

// The halo is a soft patch of the country's own colour under each glyph,
// lightened, so that dark glyphs are not lost among dark slopes. It is
// paint as the glyph is, and lit with it. It is solid at a glyph's outline and
// fades out toward where the atlas holds HALO_REACH.
//
// Halos and glyphs are drawn in two goes, all the halos first: otherwise
// one glyph's halo would cover the edge of the glyph before it.
const float HALO_REACH = 0.03;
const float HALO_SOLID = 0.42;

void main() {
    // The triangles are flat, so between its corners a point can be a
    // little under the globe's surface; it is judged as if on it.
    vec3 on_surface = raised_position / min(length(raised_position), 1.0);
    if (color.a < 0.004 || behind_globe(on_surface, camera_position.xyz)) discard;
    float inside = texture(sampler2D(label_atlas, label_sampler), uv).r;
    // How much `inside` changes across one pixel: the width of a soft edge.
    float soft = max(fwidth(inside) * 0.75, 0.002);
    vec3 point = normalize(raised_position);
    vec2 map_dx, map_dy;
    vec2 map_uv = equirect_uv(point, map_dx, map_dy);
    float level = detail_level(map_dx, map_dy, heights_size.xy);
    if (halo.z < 0.5) {
        vec3 ink = terrain_light(color.rgb, point, map_uv, level, camera_position.xyz, light, lamp_color, varnish, relief, room_up, terrain, heights_size);
        frag_color = vec4(ink, smoothstep(0.5 - soft, 0.5 + soft, inside) * color.a);
        return;
    }
    vec3 ground = mix(halo_color.rgb, plain_halo.rgb, plain_halo.a);
    ground = tone(mix(ground, vec3(1.0), halo.y), look);
    ground = terrain_light(ground, point, map_uv, level, camera_position.xyz, light, lamp_color, varnish, relief, room_up, terrain, heights_size);
    float glow = smoothstep(HALO_REACH, HALO_SOLID, inside) * halo.x * halo_color.a;
    frag_color = vec4(ground, glow * color.a);
}
@end

@program label label_vs label_fs

// ---------------------------------------------------------------------------
// text
//
// Motion blur: the picture of the globe as a camera sees it whose shutter
// has been open while the camera moved. Each tap is the camera at one
// moment of the exposure: the point of the globe it sees through this
// pixel is looked up where the picture, which is of the last moment, has it.
//
// The moments differ from pixel to pixel by interleaved gradient noise:
// Jimenez, J. (2014). Next generation post processing in Call of Duty:
// Advanced Warfare. Advances in Real-Time Rendering in Games, SIGGRAPH 2014
// course.
// https://www.iryoku.com/next-generation-post-processing-in-call-of-duty-advanced-warfare/

@vs motion_blur_vs
in vec2 position; // full-screen triangle, already in clip space
out vec2 screen;  // -1..1, y up

void main() {
    gl_Position = vec4(position, 0.5, 1.0);
    screen = position;
}
@end

@fs motion_blur_fs
layout(binding=0) uniform motion_blur_params {
    // The camera when the shutter closed, which the picture is drawn from,
    // and when it opened: x = longitude, y = latitude, z = the logarithm
    // of its altitude. The longitudes are as far apart as the globe turned.
    vec4 shutter_closed;
    vec4 shutter_opened;
    // xy = the tangent of half the field of view, across and up;
    // z = 1 where a picture's first row is its top one
    vec4 motion_view;
};
layout(binding=0) uniform texture2D motion_picture;
layout(binding=0) uniform sampler motion_sampler;
in vec2 screen;
out vec4 frag_color;

const int MOTION_TAPS = 24;

// As Camera.axes in camera.zig.
void camera_axes(vec2 lon_lat, out vec3 right, out vec3 up, out vec3 back) {
    vec2 s = sin(lon_lat);
    vec2 c = cos(lon_lat);
    right = vec3(c.x, 0.0, -s.x);
    up = vec3(-s.y * s.x, c.y, -s.y * c.x);
    back = vec3(c.y * s.x, s.y, c.y * c.x);
}

void main() {
    vec3 right_now, up_now, back_now;
    camera_axes(shutter_closed.xy, right_now, up_now, back_now);
    float distance_now = 1.0 + exp(shutter_closed.z);
    vec3 eye_now = back_now * distance_now;
    // This pixel on the plane one unit before a camera.
    vec2 pixel = screen * motion_view.xy;
    // The taps are at other moments in each pixel (interleaved gradient
    // noise), which trades the steps between them for grain.
    float offset = fract(52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715))));

    vec4 sum = vec4(0.0);
    for (int i = 0; i < MOTION_TAPS; i++) {
        vec3 camera = mix(shutter_closed.xyz, shutter_opened.xyz, (float(i) + offset) / float(MOTION_TAPS));
        vec3 right, up, back;
        camera_axes(camera.xy, right, up, back);
        float distance = 1.0 + exp(camera.z);
        vec3 eye = back * distance;
        vec3 ray = normalize(pixel.x * right + pixel.y * up - back);
        vec3 nearest = eye - dot(eye, ray) * ray;
        float miss = length(nearest);
        vec2 seen;
        if (miss < 1.0) {
            // The globe: where the camera of the picture sees that point.
            vec3 from_eye = nearest - sqrt(1.0 - miss * miss) * ray - eye_now;
            seen = vec2(dot(from_eye, right_now), dot(from_eye, up_now)) / -dot(from_eye, back_now);
        } else {
            // The sky: as far outside the globe's edge in the picture, as
            // an angle, as this ray passes outside it.
            float outside = atan(length(pixel)) - asin(1.0 / distance);
            seen = normalize(pixel) * tan(min(asin(1.0 / distance_now) + outside, 1.5));
        }
        vec2 at = seen / motion_view.xy * 0.5 + 0.5;
        sum += texture(sampler2D(motion_picture, motion_sampler), vec2(at.x, mix(at.y, 1.0 - at.y, motion_view.z)));
    }
    frag_color = sum / float(MOTION_TAPS);
}
@end

@program motion_blur motion_blur_vs motion_blur_fs

// Triangles positioned in pixels, textured from a font atlas that stores
// glyph coverage in its red channel. Plain shapes use a solid white part of
// the atlas.
//
// A box is a rectangle with its corners cut at 45 degrees, a rim, and a glow
// that brightens its surface toward the rim: the look of every panel and of
// the controls in it. Its vertices say where in the box they are, and its
// fragments are shaded here from that. The canvas draws one layer at a time;
// while a layer belongs to a panel, everything in it but the panel's own
// box is cut off at the inside of the panel's rim.

@vs text_vs
layout(binding=0) uniform text_vs_params {
    vec4 viewport; // xy = size in pixels
};
in vec2 position; // pixels from the top-left corner
in vec2 texcoord0;
in vec4 color0;
in vec4 box0; // xy = offset from the box's centre, zw = its half-size, in pixels; zw = 0: no box
in vec4 rim0; // rgb = the box's own rim colour, in the share that a gives
out vec2 uv;
out vec4 color;
out vec2 pixel;
out vec4 box;
out vec4 rim;

void main() {
    vec2 clip = position / viewport.xy * 2.0 - 1.0;
    gl_Position = vec4(clip.x, -clip.y, 0.5, 1.0);
    uv = texcoord0;
    color = color0;
    pixel = position;
    box = box0;
    rim = rim0;
}
@end

@fs text_fs
layout(binding=0) uniform texture2D font_atlas;
layout(binding=0) uniform sampler font_sampler;
layout(binding=1) uniform text_fs_params {
    vec4 panel;      // xy = centre, zw = half-size of the layer's panel, in pixels; zw = 0: none
    vec4 panel_edge; // x = rim width, y = corner cut, z = glow width, in pixels
    vec4 panel_rim;  // rgb = the rim's colour
};
in vec2 uv; // of a box: y = 1 for a layer's own panel
in vec4 color;
in vec2 pixel;
in vec4 box;
in vec4 rim;
out vec4 frag_color;

vec3 hsl2rgb(vec3 c) {
    vec3 k = mod(c.x * 6.0 + vec3(0.0, 4.0, 2.0), 6.0);
    vec3 rgb = clamp(abs(k - 3.0) - 1.0, 0.0, 1.0); // pure hue
    return c.z + c.y * (rgb - 0.5) * (1.0 - abs(2.0 * c.z - 1.0));
}

vec3 rgb2hsl(vec3 c) {
    float hi = max(c.r, max(c.g, c.b));
    float lo = min(c.r, min(c.g, c.b));
    float d = hi - lo;
    float l = 0.5 * (hi + lo);
    float s = d == 0.0 ? 0.0 : d / (1.0 - abs(2.0 * l - 1.0));
    float h = 0.0;
    if (d > 0.0) {
        if (hi == c.r)      h = mod((c.g - c.b) / d, 6.0);
        else if (hi == c.g) h = (c.b - c.r) / d + 2.0;
        else                h = (c.r - c.g) / d + 4.0;
        h /= 6.0;
    }
    return vec3(h, s, l);
}

// The signed distance, in pixels, to a box whose corners are cut `corner`
// pixels along each side: negative inside.
float sdCorneredBox(vec2 p, vec2 half_size, float corner) {
    vec2 d = abs(p) - half_size;
    float box = length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
    p = abs(p);
    return max(box, (p.x + p.y - (half_size.x + half_size.y - corner)) * 0.70710678);
}

// A colour a bit richer and brighter, to accentuate the rims.
vec3 deepen(vec3 rgb, float hue_shift, float intensity) {
    vec3 hsl = rgb2hsl(rgb);
    hsl.x = fract(hsl.x + hue_shift * 0.1);
    hsl.y *= 0.9;
    hsl.z *= intensity;
    return hsl2rgb(hsl);
}

// The distance to the inside of the rim of a box of the given half-size,
// at `p` from its centre: negative on the surface. Neither the rim nor a
// corner's cut takes more than a quarter of the shorter side.
float boxDistance(vec2 p, vec2 half_size, out float rim_width) {
    float shorter = min(half_size.x, half_size.y);
    rim_width = min(panel_edge.x, 0.5 * shorter);
    return sdCorneredBox(p, half_size - rim_width, min(panel_edge.y, 0.5 * shorter));
}

void main() {
    float coverage = texture(sampler2D(font_atlas, font_sampler), uv).r;
    vec3 rgb = color.rgb;
    float rim_width;
    bool boxed = box.z > 0.0;
    if (boxed) {
        float dist = boxDistance(box.xy, box.zw, rim_width);
        float glow = pow(smoothstep(-max(panel_edge.z, 1e-3), 0.0, dist), 3.0);
        vec3 lit = mix(rgb, deepen(rgb, -0.5, 2.0), glow);
        rgb = mix(lit, mix(panel_rim.rgb, rim.rgb, rim.a), clamp(dist + 0.5, 0.0, 1.0));
        coverage = clamp(0.5 - (dist - rim_width), 0.0, 1.0);
    }
    if (panel.z > 0.0 && !(boxed && uv.y > 0.5)) {
        coverage *= clamp(0.5 - boxDistance(pixel - panel.xy, panel.zw, rim_width), 0.0, 1.0);
    }
    frag_color = vec4(rgb, color.a * coverage);
}
@end

@program text text_vs text_fs

// ---------------------------------------------------------------------------
// cursor
//
// The cursor's model (cursor_model.zig): triangles in cursor space, whose
// origin is the pointer's hot spot, whose x and y run across and up the
// screen, and whose unit is a pixel. The model keeps its size on the
// screen, so it is drawn by parallel projection along z. It is lit by the
// lamp as the terrain is (Lambert's cosine law over the ambient light),
// without the terrain's cast shadows.

@vs cursor_vs
layout(binding=0) uniform cursor_vs_params {
    vec4 viewport; // xy = size in pixels
    // xy = the middle of the hot spot's pixel, from the top-left corner;
    // z = depth per pixel toward the eye
    vec4 pointer;
    // The oblique projection: a vertex is moved by `shear` (along the map)
    // for each pixel of its height along `up` (the map's normal), and is
    // then projected along z. Both in cursor space.
    vec4 up;
    vec4 shear;
};
in vec3 position;
in vec3 normal;
in vec2 texcoord0;
in vec4 color0;
out vec3 surface_normal;
out vec2 uv;
out vec4 color;

void main() {
    vec3 drawn = position + dot(position, up.xyz) * shear.xyz;
    vec2 clip = (pointer.xy + vec2(drawn.x, -drawn.y)) / viewport.xy * 2.0 - 1.0;
    // The nearest tenth of the depth range, which the globe never reaches:
    // the model hides its own far side and nothing hides the model.
    gl_Position = vec4(clip.x, -clip.y, clamp(0.05 - drawn.z * pointer.z, 0.0, 0.1), 1.0);
    surface_normal = normal;
    uv = texcoord0;
    color = color0;
}
@end

@fs cursor_fs
@include_block surface_shading

layout(binding=1) uniform cursor_fs_params {
    vec4 cursor_light_toward; // xyz = toward the lamp, in cursor space; w = the strength of the ambient light
    vec4 cursor_lamp_color;   // rgb = the lamp's light: its colour times its strength
    vec4 cursor_room_up;      // xyz = the room's up, in cursor space; w = the strength of the overhead light
    vec4 cursor_look;         // see tone()
    vec4 cursor_toward_eye;   // xyz = the direction the model is seen from, in cursor space
};
layout(binding=0) uniform texture2D cursor_picture; // the flag
layout(binding=0) uniform sampler cursor_picture_sampler;
in vec3 surface_normal;
in vec2 uv;
in vec4 color;
out vec4 frag_color;

// The share of the light on its far side that a sheet of cloth or paper
// passes to the near one.
#define SHEET_TRANSMITTANCE 0.3
// The height of the highlight's lobe on what is wholly glossy, as a
// multiple of the lamp's light, and the binary logarithms of the lobe's
// exponent on what is matte and on what is wholly glossy.
#define GLOSS_HEIGHT 1.5
#define GLOSS_EXPONENTS vec2(2.0, 6.0)

void main() {
    // A vertex with no place in the texture (uv below zero) is plainly
    // its own colour.
    vec4 picture = texture(sampler2D(cursor_picture, cursor_picture_sampler), uv);
    bool textured = uv.x >= 0.0;
    vec4 paint = textured ? color * picture : color;

    // Thin things (cloth, paper) are one sheet seen from both sides: the
    // normal is the one for the side that faces the eye.
    vec3 normal = normalize(surface_normal);
    if (dot(normal, cursor_toward_eye.xyz) < 0.0) normal = -normal;
    float facing = dot(normal, cursor_light_toward.xyz);
    // A sheet lets some of the light on its far side through: the cloth
    // (whatever is textured) and paper (uv of -2).
    bool sheet = textured || uv.x < -1.5;
    vec3 lit = AMBIENT_COLOR * cursor_light_toward.w + vec3(cursor_room_up.w * overhead_light(normal, cursor_room_up.xyz)) + cursor_lamp_color.rgb * mix(max(facing, 0.0), 1.0, LAMP_BOUNCE);
    // The far side of a sheet has the room's light and the lamp's as the
    // near side has, and passes a share of it. On its way through
    // the light is dyed by the sheet once more, so what comes through is
    // of a stronger colour than what is thrown back.
    vec3 passed = vec3(0.0);
    if (sheet) {
        vec3 beyond = AMBIENT_COLOR * cursor_light_toward.w + vec3(cursor_room_up.w * overhead_light(-normal, cursor_room_up.xyz)) + cursor_lamp_color.rgb * mix(max(-facing, 0.0), 1.0, LAMP_BOUNCE);
        vec3 dye = paint.rgb / max(max(paint.r, paint.g), max(paint.b, 1e-3));
        passed = SHEET_TRANSMITTANCE * beyond * dye;
    }
    // What is neither cloth nor paper has its gloss in uv.y, from 0,
    // matte, to 1: the lamp's highlight on it (Blinn-Phong), the brighter
    // and the narrower the glossier it is. The model is seen from one
    // direction all over, so the highlight on a pole runs its length.
    float gloss = sheet ? 0.0 : clamp(uv.y, 0.0, 1.0);
    vec3 highlight = vec3(0.0);
    if (gloss > 0.0 && facing > 0.0) {
        vec3 halfway = normalize(cursor_light_toward.xyz + cursor_toward_eye.xyz);
        highlight = cursor_lamp_color.rgb * (GLOSS_HEIGHT * gloss * pow(max(dot(normal, halfway), 0.0), exp2(mix(GLOSS_EXPONENTS.x, GLOSS_EXPONENTS.y, gloss))));
    }
    frag_color = vec4(tone(paint.rgb * (lit + passed) + highlight, cursor_look), paint.a);
}
@end

@program cursor cursor_vs cursor_fs

// ---------------------------------------------------------------------------
// cursor_shadow
//
// The same triangles as the lamp sees them, drawn into the shadow map that
// cursor_light() reads: red is how much of the lamp's ray the cursor
// covers, and green is that times the height at which it does. Where the
// cursor is on a ray more than once the map keeps the highest (the
// pipeline blends by taking the maximum). The cursor is drawn once, made
// taller ("Shadow height exaggeration"): on the flat map that is the shadow the
// cursor as drawn would cast under a lamp that many times lower, a shear
// of its true shadow, so it stays joined to the cursor where the cursor
// meets the map.

@vs cursor_shadow_vs
layout(binding=0) uniform cursor_shadow_vs_params {
    // A point's place in the map is (across.xyz . p + across.w,
    // along.xyz . p + along.w), and its height toward the lamp
    // toward.xyz . p + toward.w, for p in cursor space.
    vec4 across;
    vec4 along;
    vec4 toward;
    // xyz = the direction the cursor is tall in; w = how many times its
    // height is added to it ("Shadow height exaggeration" less one)
    vec4 taller;
    // x = -1 where the first row of a texture is the top of what is drawn
    // into it, +1 where it is the bottom
    vec4 target;
};
in vec3 position;
in vec2 texcoord0;
in vec4 color0;
out vec2 uv;
out float height;
out float opacity;

void main() {
    vec3 p = position + taller.w * dot(taller.xyz, position) * taller.xyz;
    vec2 at = vec2(dot(across.xyz, p) + across.w, dot(along.xyz, p) + along.w);
    gl_Position = vec4(at.x * 2.0 - 1.0, (at.y * 2.0 - 1.0) * target.x, 0.5, 1.0);
    uv = texcoord0;
    height = dot(toward.xyz, p) + toward.w;
    opacity = color0.a;
}
@end

@fs cursor_shadow_fs
layout(binding=0) uniform texture2D caster_picture; // the flag, or the system cursor's silhouette
layout(binding=0) uniform sampler caster_sampler;
in vec2 uv;
in float height;
in float opacity;
out vec4 frag_color;

void main() {
    float picture = texture(sampler2D(caster_picture, caster_sampler), uv).a;
    float cover = opacity * (uv.x >= 0.0 ? picture : 1.0);
    if (cover < 0.02) discard;
    frag_color = vec4(cover, cover * height, 0.0, 1.0);
}
@end

@program cursor_shadow cursor_shadow_vs cursor_shadow_fs
