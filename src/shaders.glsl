// All of the app's shaders, in sokol-shdc's annotated GLSL. The build runs
// sokol-shdc over this file to produce shader code for Direct3D, Metal,
// OpenGL, WebGL and WebGPU, plus a Zig module describing them.
//
// Six programs:
//   sphere  the globe's base (ocean, optional base map image, graticule) and
//           the sky around it, drawn as one full-screen triangle
//   seabed  the sunken sea floor as a mesh, an alternative to finding it
//           per pixel in the sphere program
//   fill    country and lake triangles lying on the sphere
//   line    borders and coastlines, drawn as screen-space quads
//   label   the country names lying on the globe (see labels.zig)
//   text    text and flat shapes drawn over the globe (see canvas.zig)
//
// The sphere, seabed and fill programs light what they draw with the same
// function, terrain_light(); see the terrain_lighting block.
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
    bool use_far = fwidth(uv_far.x) < fwidth(uv.x);
    uv_dx = use_far ? dFdx(uv_far) : dFdx(uv);
    uv_dy = use_far ? dFdy(uv_far) : dFdy(uv);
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
//     the ambient light: a dimmer, cooler light that comes from everywhere.
//
// There is no other shading, and nothing to tune one part against another.
// A slope that faces away from the light and ground in a cast shadow are
// equally dark, because both are simply unlit.
//
// The light is a lamp at a place (lamp.zig). Ground that faces it squarely
// is drawn in exactly the map's own colour; ground it strikes aslant is
// dimmer, as far down as the ambient light; and round the globe from the
// lamp, where it has set below the horizon, the ambient light is all
// there is.
//
// The mouse cursor is lit by the same lamp, and its shadow falls on the
// same surface: see cursor_light().
//
// The diffuse term is Lambert's cosine law: Lambert, J.H. (1760).
// Photometria.
//
// A program that includes this block first includes the globe block and
// defines
//     float terrain_height(vec2 uv, float level)
//     float terrain_highest(vec2 uv, float level)
//     float cursor_coverage(vec2 at, float level)
// to read its heights texture, its highest-ground texture and the cursor's
// silhouette, and has among its uniforms camera_position and the five
// cursor_ vectors that cursor_light() describes.
@block terrain_lighting
// The colour of the ambient light. The direct light is its opposite, a
// little warm, so that the two together are white.
const vec3 AMBIENT_COLOR = vec3(0.90, 0.98, 1.16);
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
const float SHADOW_NARROWEST = 0.015;
// The level of the heights that the highest-ground texture starts from;
// matches `highest_first_level` in texture.zig.
const float HIGHEST_FIRST_LEVEL = 3.0;
// The longest stride is this many doublings of a pixel of the heights.
const int LONGEST_STRIDE = 7;
// After a stride turns out not to be safe, this many fine steps are taken
// before trying another: as many as cover the shortest stride.
const int FINE_STEPS = 4;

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

// How far ground of a given height (as the heights texture holds it) is
// from the globe's centre. terrain.x and terrain.y are how far land is
// raised and the sea floor sunk, in globe radii per unit of the heights.
float ground_radius(float height, vec4 terrain) {
    height -= SEA_LEVEL;
    return 1.0 + height * (height > 0.0 ? terrain.x : terrain.y);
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
// width of the heights texture. terrain.z is the mip level that the surface on screen was made
// from, which is the finest worth reading: detail finer than the land's
// own triangles casts no shadow that could be told from noise.
float sunlight(vec3 point, vec2 uv, vec3 light, float level, vec4 terrain, float texture_width) {
    level = max(level, max(terrain.z, HIGHEST_FIRST_LEVEL));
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
            float highest = ground_radius(terrain_highest(sphere_uv(middle), highest_level - HIGHEST_FIRST_LEVEL), terrain);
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

// How much of the lamp's beam the mouse cursor lets through to `point` of
// the unit sphere: 1 clear of its shadow, 0 in the middle of it.
//
// The cursor is taken for a flat cut-out standing on the map: its hot spot
// (the tip of the arrow) touches the ground it points at, and the rest of
// it rises off the map, the higher the further from the tip. Seen from the
// eye it is exactly the cursor that the system draws. The cut-out lies in
// a plane (the renderer's cursorShadow() chooses it), so this is
// planar shadow casting: the line from the ground toward the lamp is met
// with that plane, and the cursor's bitmap says whether the cut-out is
// there. (That lookup is projective texture mapping, with the eye as the
// projector.) Reference: Segal, M., Korobkin, C., van Widenfelt, R., Foran,
// J., and Haeberli, P. (1992). Fast shadows and lighting effects using
// texture mapping. SIGGRAPH '92. https://doi.org/10.1145/133994.134071
//
// cursor_ray:   xyz = the view ray through the hot spot; w = the size of a
//               pixel of the screen at unit distance from the eye, or 0
//               while the cursor casts no shadow
// cursor_plane: xyz = the normal of the cut-out's plane; w = how far the
//               sea floor is sunk where the cursor is (terrain.y of the
//               sphere program), so that every program finds the same tip
// cursor_u, cursor_v, cursor_w: where a point of the world is seen in the
//               cursor's bitmap, as homogeneous texture coordinates
// `uv` is sphere_uv(point); `light` points toward the lamp.
float cursor_light(vec3 point, vec2 uv, vec3 light, vec4 terrain) {
    if (cursor_ray.w <= 0.0) return 1.0;

    // The tip: where the ray through the hot spot meets the ground. The
    // ground's height there is not known until the place is, so the ray is
    // met with a sphere whose radius is corrected twice.
    vec3 eye = camera_position.xyz;
    float along = -dot(eye, cursor_ray.xyz);
    float miss_squared = dot(eye, eye) - along * along;
    vec4 ground_at_tip = vec4(terrain.x, cursor_plane.w, 0.0, 0.0);
    vec3 tip = eye + (along - sqrt(max(1.0 - miss_squared, 0.0))) * cursor_ray.xyz;
    for (int i = 0; i < 2; i++) {
        float radius = ground_radius(terrain_height(sphere_uv(normalize(tip)), terrain.z), ground_at_tip);
        tip = eye + (along - sqrt(max(radius * radius - miss_squared, 0.0))) * cursor_ray.xyz;
    }

    // Where the line from the ground toward the lamp crosses the plane.
    vec3 ground = point * ground_radius(terrain_height(uv, terrain.z), terrain);
    float facing = dot(light, cursor_plane.xyz);
    if (abs(facing) < 1e-4) return 1.0;
    float reach = dot(tip - ground, cursor_plane.xyz) / facing;
    if (reach <= 0.0) return 1.0;
    vec4 crossing = vec4(ground + reach * light, 1.0);
    float depth = dot(cursor_w, crossing);
    if (depth <= 0.0) return 1.0;
    vec2 at = vec2(dot(cursor_u, crossing), dot(cursor_v, crossing)) / depth;
    if (any(lessThan(at, vec2(0.0))) || any(greaterThan(at, vec2(1.0)))) return 1.0;

    // The penumbra widens with the distance from the cut-out to the ground,
    // at the rate the mountains' shadows do. A mip level of the bitmap
    // whose pixels are that wide is the silhouette blurred by that much.
    float soft = max(SHADOW_SOFTNESS * dot(point, light), SHADOW_NARROWEST);
    float penumbra = soft * reach / (depth * cursor_ray.w); // in pixels of the screen
    return 1.0 - cursor_coverage(at, log2(max(penumbra, 1.0)));
}

// The light arriving at `point` of the unit sphere, as a colour to multiply
// the map's own colour by: white where the lamp shines squarely on the
// ground. `uv` is sphere_uv(point).
//
// light:        where the lamp is; see light_toward()
// terrain:      x and y as for ground_radius(), z as for sunlight(),
//               w = the ambient light's share of the light on level ground
// heights_size: xy = the size of the heights texture; z = 0 when there is
//               no height map to light the terrain from (nothing is done)
// `level` is the mip level of the heights that suits the screen.
vec3 terrain_light(vec3 point, vec2 uv, float level, vec4 light, vec4 terrain, vec4 heights_size) {
    if (heights_size.z < 0.5) return vec3(1.0);
    vec3 toward_light = light_toward(point, light);
    vec3 light_from_ground = east_north_up(toward_light, point);

    // The slope of the surface here: how much further from the globe's
    // centre it is a little way east than a little way west, and north
    // than south, over the distance between (all in globe radii).
    float lat = (0.5 - uv.y) * PI;
    vec2 reach = exp2(level) / heights_size.xy;
    vec2 rise = vec2(
        ground_radius(terrain_height(uv + vec2(reach.x, 0.0), level), terrain) - ground_radius(terrain_height(uv - vec2(reach.x, 0.0), level), terrain),
        ground_radius(terrain_height(uv - vec2(0.0, reach.y), level), terrain) - ground_radius(terrain_height(uv + vec2(0.0, reach.y), level), terrain));
    vec2 run = vec2(2.0 * reach.x * 2.0 * PI * max(cos(lat), 0.05), 2.0 * reach.y * PI);
    vec3 normal = normalize(vec3(-rise / run, 1.0)); // x east, y north, z up

    // The lamp's light: by how squarely the surface faces the lamp, and
    // only as far as nothing is in the way: the cursor (the cheaper to
    // ask), then the mountains.
    float direct = max(dot(normal, light_from_ground), 0.0);
    if (direct > 0.0) direct *= cursor_light(point, uv, toward_light, terrain);
    if (direct > 0.0) direct *= sunlight(point, uv, toward_light, level, terrain, heights_size.x);

    vec3 ambient = AMBIENT_COLOR * terrain.w;
    return ambient + (vec3(1.0) - ambient) * direct;
}
@end

// ---------------------------------------------------------------------------
// The sea: what the sphere and seabed programs have in common. Both colour
// the sea the same way; they differ in how they find which point of the sea
// floor a pixel shows.

@block sea_inputs
layout(binding=0) uniform sphere_params {
    vec4 camera_position;
    // The view ray through a pixel is forward + screen.x * right + screen.y * up.
    vec4 ray_right;
    vec4 ray_up;
    vec4 ray_forward;
    vec4 ocean_color;
    vec4 sky_color;
    vec4 graticule_color; // a = opacity
    // x = base map opacity, y = degrees between graticule lines, z = 1 when
    // the sunken sea floor is drawn as a mesh (the seabed program), which
    // leaves only the sky to the sphere program
    vec4 options;
    vec4 look;            // see shade_surface()
    vec4 light;           // where the lamp is; see light_toward()
    vec4 terrain;         // see terrain_light(); y, how far the sea floor is sunk, is 0 for a flat sea
    vec4 heights_size;    // see terrain_light()
    vec4 cursor_ray;      // these five: see cursor_light()
    vec4 cursor_plane;
    vec4 cursor_u;
    vec4 cursor_v;
    vec4 cursor_w;
};
layout(binding=0) uniform texture2D base_map;
layout(binding=1) uniform texture2D heights;        // land heights and sea depths
layout(binding=2) uniform texture2D highest_ground; // see highest_ground.zig
layout(binding=4) uniform texture2D cursor_shape;   // see cursor_shape.zig
layout(binding=0) uniform sampler map_sampler;
layout(binding=2) uniform sampler cursor_sampler;

float terrain_height(vec2 uv, float level) {
    return textureLod(sampler2D(heights, map_sampler), uv, level).r;
}
float terrain_highest(vec2 uv, float level) {
    return textureLod(sampler2D(highest_ground, map_sampler), uv, level).r;
}
float cursor_coverage(vec2 at, float level) {
    return textureLod(sampler2D(cursor_shape, cursor_sampler), at, level).r;
}
@end

@block sea
// The deepest the sea goes, in units of the heights texture.
const float DEEPEST = 11000.0 / 65535.0;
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
    vec3 map_color = textureGrad(sampler2D(base_map, map_sampler), uv, uv_dx, uv_dy).rgb;
    vec3 color = mix(ocean_color.rgb, map_color, options.x);
    return color * terrain_light(point, uv, level, light, terrain, heights_size);
}

// How strongly a pixel is covered by a grid line, given its distance to the
// nearest line and the size of a pixel, both in degrees. Lines fade out where
// they would be packed closer than a few pixels apart.
float grid_line(float degrees_from_line, float degrees_per_pixel, float spacing) {
    float line = 1.0 - smoothstep(0.4, 1.4, degrees_from_line / max(degrees_per_pixel, 1e-6));
    return line * (1.0 - smoothstep(0.1, 0.3, degrees_per_pixel / spacing));
}

// Draws the latitude/longitude grid over `color`, for the pixel that
// equirect_uv() gave `uv` and its derivatives for.
vec3 with_grid(vec3 color, vec2 uv, vec2 uv_dx, vec2 uv_dy) {
    float spacing = options.y;
    // Longitude and latitude here, and the size of a pixel, in degrees.
    vec2 at = vec2(uv.x - 0.5, 0.5 - uv.y) * vec2(360.0, 180.0);
    vec2 per_pixel = (abs(uv_dx) + abs(uv_dy)) * vec2(360.0, 180.0);
    vec2 from_line = abs(fract(at / spacing + 0.5) - 0.5) * spacing;
    // Meridians crowd together at the poles, so stop them short.
    float meridians = grid_line(from_line.x, per_pixel.x, spacing) * (1.0 - smoothstep(80.0, 84.0, abs(at.y)));
    float parallels = grid_line(from_line.y, per_pixel.y, spacing);
    return mix(color, graticule_color.rgb, graticule_color.a * max(meridians, parallels));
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
@include_block terrain_lighting
@include_block sea

in vec2 screen;
out vec4 frag_color;

// The sunken sea floor, found per pixel. The sea's surface is not a mesh:
// every pixel's view ray is intersected with the globe by arithmetic. The
// sunken floor can be found the same way: walk along the ray from where it
// enters the globe and stop where it goes below the floor. (This is "relief
// mapping"; it is as detailed as the height map at any zoom. The other way,
// a mesh, is the seabed program below.) Reference: Policarpo, F., Oliveira,
// M.M., and Comba, J.L.D. (2005). Real-time relief mapping on arbitrary
// polygonal surfaces. Symposium on Interactive 3D Graphics and Games.
// https://doi.org/10.1145/1053427.1053453 The search here is in world
// space, not tangent space.
const int WALK_STEPS = 72;
const int REFINE_STEPS = 7;

// Where the ray meets the sea floor, as a distance along the ray. `enter`
// and `leave` are where the ray enters and leaves the unit sphere; `miss`
// is how far it passes from the centre. `level` is the mip level of the
// heights that suits the screen.
//
// Near the globe's edge a ray can pass over the sunken floor without ever
// touching it, and come out the other side into the sky. `clearance` then
// returns how far above the floor it stayed (0 when it hit), and the result
// is where it came closest.
float sea_floor_hit(vec3 origin, vec3 ray, float enter, float leave, float miss, float level, out float clearance) {
    // No need to walk below the deepest trench.
    float lowest = max(1.0 - DEEPEST * terrain.y, 0.2);
    float end = leave;
    bool found = false;
    if (miss < lowest) {
        // This ray goes deeper than any trench, so it must hit by then.
        end = 0.5 * (enter + leave) - sqrt(lowest * lowest - miss * miss);
        found = true;
    }

    // Long steps (near the globe's edge) read a blurrier level of the
    // heights, one whose pixels are a few steps wide, so that a seamount
    // cannot fall between two steps and be missed by one pixel's ray but
    // not its neighbour's.
    float step_length = (end - enter) / float(WALK_STEPS);
    float texels_per_step = step_length * heights_size.x / (2.0 * PI);
    float walk_level = max(level, log2(max(texels_per_step * 4.0, 1.0)));

    float above = enter; // the last place known to be above the floor
    float below = end;   // the first place known to be below it
    float nearest = end; // where the ray came closest to the floor
    clearance = 1.0;
    for (int i = 1; i <= WALK_STEPS; i++) {
        float t = enter + step_length * float(i);
        vec3 position = origin + t * ray;
        float gap = length(position) - floor_radius(position, walk_level);
        if (gap <= 0.0) {
            below = t;
            found = true;
            break;
        }
        if (gap < clearance) {
            clearance = gap;
            nearest = t;
        }
        above = t;
    }
    if (!found) return nearest;
    clearance = 0.0;
    // Close in on the exact place by halving.
    for (int i = 0; i < REFINE_STEPS; i++) {
        float t = 0.5 * (above + below);
        vec3 position = origin + t * ray;
        if (length(position) <= floor_radius(position, walk_level)) below = t; else above = t;
    }
    return below;
}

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

    bool floor_is_sunk = terrain.y > 0.0;
    bool floor_is_mesh = options.z > 0.5;
    // The point of the map this pixel shows: straight below the ray's meeting
    // with the sea floor, or the surface point itself when the floor is flat.
    vec3 point = surface;
    // How far the ray passes from the globe's outline; 0 when it hits.
    float clearance = max(miss - 1.0, 0.0);
    if (floor_is_sunk) {
        // With the sea floor sunk, the globe's outline is no longer a
        // circle: over the sea it is the floor itself.
        if (miss < 1.0 && !floor_is_mesh) {
            float hit = sea_floor_hit(origin, ray, along - half_chord, along + half_chord, miss, level, clearance);
            point = normalize(origin + hit * ray);
        } else {
            // The ray misses the sea's surface (or the floor is a mesh,
            // drawn separately); measure from where the ray comes closest
            // to the globe, against a heavily blurred floor: this only
            // shapes the glow, and a lone seamount under that one spot
            // should not send a streak of glow out into the sky.
            vec3 closest = origin + along * ray;
            clearance = max(miss - floor_radius(closest, max(level, GLOW_LEVEL)), 0.0);
        }
        // A ray that passes clean over the floor sees the sky; one that
        // skims within a pixel of it is partly floor, for a smooth outline.
        coverage = clamp(1.0 - clearance / pixel, 0.0, 1.0);
    }
    // A floor that is a mesh covers the sea itself, and only the sky is
    // left to draw here.
    if (floor_is_mesh) coverage = 0.0;

    // Sky, with a thin atmospheric glow hugging the globe's outline.
    vec3 color = sky_color.rgb + vec3(0.30, 0.50, 0.85) * exp(-clearance * 45.0) * look.z;
    // Lighting the sea is the costly part, so it is left out for pixels
    // that show none of it.
    if (coverage > 0.0) {
        vec3 sea = sea_color(point, sphere_uv(point), uv_dx, uv_dy, level);
        // The grid is drawn on the sea's surface, as if printed on a clear
        // shell, so that the lines stay whole where the floor beneath them drops.
        sea = with_grid(sea, surface_uv, uv_dx, uv_dy);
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
// raised by its height. It is used instead of the per-pixel walk in the
// sphere program when the "Sea floor as a mesh" setting is on.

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
@include_block terrain_lighting
@include_block sea

in vec3 world_position;
out vec4 frag_color;

void main() {
    vec3 point = normalize(world_position);
    vec2 uv_dx, uv_dy;
    vec2 uv = equirect_uv(point, uv_dx, uv_dy);
    float level = detail_level(uv_dx, uv_dy, heights_size.xy);

    vec3 color = sea_color(point, uv, uv_dx, uv_dy, level);
    color = with_grid(color, uv, uv_dx, uv_dy);
    frag_color = vec4(shade_surface(color, point, camera_position.xyz, look), 1.0);
}
@end

@program seabed seabed_vs seabed_fs

// ---------------------------------------------------------------------------
// fill

@vs fill_vs
@include_block globe
@include_block raised_relief

layout(binding=0) uniform fill_vs_params {
    mat4 view_projection;
    // x = raised relief scale (see raise()), y = mip level of the heights to
    // sample, z = how far to nudge toward the camera (lakes lie exactly on
    // the land under them, and must win)
    vec4 relief_shape;
};
// The same height map the fragment shader reads as `land_heights`; a
// texture used by both stages has to be declared once for each.
layout(binding=2) uniform texture2D shape_heights;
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

layout(binding=1) uniform fill_fs_params {
    vec4 camera_position;
    vec4 look;         // see shade_surface()
    vec4 light;        // where the lamp is; see light_toward()
    vec4 terrain;      // see terrain_light()
    vec4 heights_size; // see terrain_light()
    vec4 cursor_ray;   // these five: see cursor_light()
    vec4 cursor_plane;
    vec4 cursor_u;
    vec4 cursor_v;
    vec4 cursor_w;
};
layout(binding=0) uniform texture2D land_heights;
layout(binding=1) uniform texture2D land_highest_ground; // see highest_ground.zig
layout(binding=4) uniform texture2D land_cursor_shape;   // see cursor_shape.zig
layout(binding=0) uniform sampler land_sampler;
layout(binding=2) uniform sampler land_cursor_sampler;

float terrain_height(vec2 uv, float level) {
    return textureLod(sampler2D(land_heights, land_sampler), uv, level).r;
}
float terrain_highest(vec2 uv, float level) {
    return textureLod(sampler2D(land_highest_ground, land_sampler), uv, level).r;
}
float cursor_coverage(vec2 at, float level) {
    return textureLod(sampler2D(land_cursor_shape, land_cursor_sampler), at, level).r;
}
@include_block terrain_lighting

in vec3 world_position;
in vec3 raised_position;
in vec4 vertex_color;
out vec4 frag_color;

void main() {
    vec3 point = normalize(world_position);
    vec2 uv_dx, uv_dy;
    vec2 uv = equirect_uv(point, uv_dx, uv_dy);
    vec3 color = vertex_color.rgb * terrain_light(point, uv, detail_level(uv_dx, uv_dy, heights_size.xy), light, terrain, heights_size);
    frag_color = vec4(shade_surface(color, point, camera_position.xyz, look), 1.0);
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

@vs line_vs
@include_block globe
@include_block raised_relief

layout(binding=0) uniform line_vs_params {
    mat4 view_projection;
    vec4 camera_position;
    vec4 viewport;       // xy = size in pixels
    vec4 relief_shape;   // as in fill_vs_params, so lines stay on the raised land
    // Per line style (coast, border, lake shore):
    vec4 colors[3];
    vec4 half_widths[3]; // x = half the line's width in pixels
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

void main() {
    int style_index = int(style + 0.5);
    half_width = half_widths[style_index].x;
    line_color = colors[style_index];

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
in float across;
in float half_width;
in vec4 line_color;
out vec4 frag_color;

void main() {
    float alpha = clamp(half_width + 0.5 - abs(across), 0.0, 1.0);
    frag_color = vec4(line_color.rgb, line_color.a * alpha);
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
};
layout(binding=0) uniform texture2D label_heights;
layout(binding=0) uniform sampler label_heights_sampler;
in vec3 position; // on the unit sphere
in vec2 texcoord0;
in float size;    // the name's capital height in radians of arc; negative for plain lines
in vec4 color0;
in vec4 halo0;    // the colour of the country beneath; see label_fs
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
    color = vec4(color0.rgb, color0.a * shown * sizes.w);
    halo_color = halo0;
}
@end

@fs label_fs
@include_block globe
@include_block surface_shading
@include_block raised_relief

layout(binding=1) uniform label_fs_params {
    vec4 eye;  // the camera's position
    // x = the halo's strength, y = how far it is lightened toward white,
    // z = 1 to draw the halos and 0 to draw the letters
    vec4 halo;
    // rgb = a halo colour to use instead of the countries' own, when a = 1
    vec4 plain_halo;
    vec4 look; // see tone(): the halo is coloured as the land is
};
layout(binding=1) uniform texture2D label_atlas;
layout(binding=1) uniform sampler label_sampler;
in vec2 uv;
in vec4 color;
in vec4 halo_color;
in vec3 raised_position;
out vec4 frag_color;

// The halo is a soft patch of the country's own colour under each letter,
// which covers the shading of the mountains there, so that dark letters
// are not lost among dark slopes. It is solid at a letter's outline and
// fades out toward where the atlas holds HALO_REACH.
//
// Halos and letters are drawn in two goes, all the halos first: otherwise
// one letter's halo would cover the edge of the letter before it.
const float HALO_REACH = 0.03;
const float HALO_SOLID = 0.42;

void main() {
    // The triangles are flat, so between its corners a point can be a
    // little under the globe's surface; it is judged as if on it.
    vec3 on_surface = raised_position / min(length(raised_position), 1.0);
    if (color.a < 0.004 || behind_globe(on_surface, eye.xyz)) discard;
    float inside = texture(sampler2D(label_atlas, label_sampler), uv).r;
    // How much `inside` changes across one pixel: the width of a soft edge.
    float soft = max(fwidth(inside) * 0.75, 0.002);
    if (halo.z < 0.5) {
        frag_color = vec4(color.rgb, smoothstep(0.5 - soft, 0.5 + soft, inside) * color.a);
        return;
    }
    vec3 ground = mix(halo_color.rgb, plain_halo.rgb, plain_halo.a);
    ground = tone(mix(ground, vec3(1.0), halo.y), look);
    float glow = smoothstep(HALO_REACH, HALO_SOLID, inside) * halo.x * halo_color.a;
    frag_color = vec4(ground, glow * color.a);
}
@end

@program label label_vs label_fs

// ---------------------------------------------------------------------------
// text
//
// Triangles positioned in pixels, textured from a font atlas that stores
// glyph coverage in its red channel. Plain shapes use a solid white part of
// the atlas.

@vs text_vs
layout(binding=0) uniform text_vs_params {
    vec4 viewport; // xy = size in pixels
};
in vec2 position; // pixels from the top-left corner
in vec2 texcoord0;
in vec4 color0;
out vec2 uv;
out vec4 color;

void main() {
    vec2 clip = position / viewport.xy * 2.0 - 1.0;
    gl_Position = vec4(clip.x, -clip.y, 0.5, 1.0);
    uv = texcoord0;
    color = color0;
}
@end

@fs text_fs
layout(binding=0) uniform texture2D font_atlas;
layout(binding=0) uniform sampler font_sampler;
in vec2 uv;
in vec4 color;
out vec4 frag_color;

void main() {
    float coverage = texture(sampler2D(font_atlas, font_sampler), uv).r;
    frag_color = vec4(color.rgb, color.a * coverage);
}
@end

@program text text_vs text_fs

// ---------------------------------------------------------------------------
// The cursor, when the app draws it (cursor_picture.zig): one textured
// rectangle, pixel for pixel.

@vs sprite_vs
layout(binding=0) uniform sprite_vs_params {
    vec4 viewport; // xy = size in pixels
    vec4 area;     // xy = top-left corner in pixels, zw = size
};
in vec2 corner; // x = 0..1 across, y = -1..1 down (the line program's quad)
out vec2 uv;

void main() {
    uv = vec2(corner.x, corner.y * 0.5 + 0.5);
    vec2 clip = (area.xy + uv * area.zw) / viewport.xy * 2.0 - 1.0;
    gl_Position = vec4(clip.x, -clip.y, 0.5, 1.0);
}
@end

@fs sprite_fs
layout(binding=0) uniform texture2D sprite_picture;
layout(binding=0) uniform sampler sprite_sampler;
in vec2 uv;
out vec4 frag_color;

void main() {
    frag_color = texture(sampler2D(sprite_picture, sprite_sampler), uv);
}
@end

@program sprite sprite_vs sprite_fs
