//! Loading image files into mipmapped GPU textures: map pictures, font
//! atlases, and the height map.

const std = @import("std");
const builtin = @import("builtin");
const sg = @import("sokol").gfx;
const mipmap = @import("mipmap.zig");
const stb = @import("stb.zig");
const Allocator = std.mem.Allocator;

pub const Texture = struct {
    image: sg.Image,
    view: sg.View,
    width: u32,
    height: u32,

    pub fn deinit(texture: Texture) void {
        sg.destroyView(texture.view);
        sg.destroyImage(texture.image);
    }
};

pub const Format = enum(u8) {
    /// One byte per pixel, read by shaders from the red channel.
    gray = 1,
    rgba = 4,
};

/// Decodes a PNG or JPEG and uploads it with a full mipmap chain. Images
/// larger than the GPU's limit are scaled down to fit.
pub fn fromFileBytes(gpa: Allocator, file_bytes: []const u8, format: Format) !Texture {
    const channels = @intFromEnum(format);
    const decoded = try stb.decode(u8, file_bytes, channels);
    defer decoded.deinit();
    var size = decoded.size;
    var pixels = decoded.pixels;

    const limit: u32 = @intCast(@min(sg.queryLimits().max_image_size_2d, 16384));
    var shrunk: ?[]u8 = null;
    defer if (shrunk) |s| gpa.free(s);
    if (size[0] > limit or size[1] > limit) {
        const factor = @as(f64, @floatFromInt(limit)) / @as(f64, @floatFromInt(@max(size[0], size[1])));
        const new_size = [2]u32{
            @max(1, @as(u32, @intFromFloat(@as(f64, @floatFromInt(size[0])) * factor))),
            @max(1, @as(u32, @intFromFloat(@as(f64, @floatFromInt(size[1])) * factor))),
        };
        shrunk = try resize(gpa, pixels, size, new_size, channels);
        pixels = shrunk.?;
        size = new_size;
    }
    return fromPixels(gpa, pixels, size, format);
}

/// A decoded picture: RGBA with straight alpha, rows from the top.
pub const Pixels = struct {
    rgba: []u8,
    size: [2]u32,

    pub fn deinit(pixels: Pixels, gpa: Allocator) void {
        gpa.free(pixels.rgba);
    }
};

/// Decodes a PNG or JPEG without uploading it.
pub fn decode(gpa: Allocator, file_bytes: []const u8) !Pixels {
    const decoded = try stb.decode(u8, file_bytes, 4);
    defer decoded.deinit();
    return .{ .rgba = try gpa.dupe(u8, decoded.pixels), .size = decoded.size };
}

/// Uploads pixels with a full mipmap chain.
pub fn fromPixels(gpa: Allocator, pixels: []const u8, size: [2]u32, format: Format) !Texture {
    const chain = switch (format) {
        inline else => |known| try mipmap.build(u8, @intFromEnum(known), gpa, pixels, size, .average),
    };
    defer chain.deinit(gpa);
    return upload(u8, chain, if (format == .gray) .R8 else .RGBA8);
}

/// Uploads a chain of one-byte pixels that was made beforehand
/// (mipmap.build, which any thread can do). Main thread only.
pub fn fromGrayChain(chain: mipmap.Chain(u8)) Texture {
    return upload(u8, chain, .R8);
}

fn upload(comptime T: type, chain: mipmap.Chain(T), pixel_format: sg.PixelFormat) Texture {
    const image = sg.makeImage(.{
        .width = @intCast(chain.size[0]),
        .height = @intCast(chain.size[1]),
        .num_mipmaps = @intCast(chain.num_levels),
        .pixel_format = pixel_format,
        .data = sg.asRange(chain.pixels),
    });
    return .{
        .image = image,
        .view = sg.makeView(.{ .texture = .{ .image = image } }),
        .width = chain.size[0],
        .height = chain.size[1],
    };
}

/// Scales an image down by averaging the source pixels under each destination pixel.
fn resize(gpa: Allocator, source: []const u8, source_size: [2]u32, dest_size: [2]u32, channels: usize) ![]u8 {
    const dest = try gpa.alloc(u8, @as(usize, dest_size[0]) * dest_size[1] * channels);
    for (0..dest_size[1]) |y| {
        const y0 = y * source_size[1] / dest_size[1];
        const y1 = @max(y0 + 1, (y + 1) * source_size[1] / dest_size[1]);
        for (0..dest_size[0]) |x| {
            const x0 = x * source_size[0] / dest_size[0];
            const x1 = @max(x0 + 1, (x + 1) * source_size[0] / dest_size[0]);
            var sum = [4]u32{ 0, 0, 0, 0 };
            for (y0..y1) |sy| {
                for (x0..x1) |sx| {
                    const pixel = source[(sy * source_size[0] + sx) * channels ..][0..channels];
                    for (sum[0..channels], pixel) |*s, value| s.* += value;
                }
            }
            const count: u32 = @intCast((y1 - y0) * (x1 - x0));
            for (0..channels) |channel| dest[(y * dest_size[0] + x) * channels + channel] = @intCast((sum[channel] + count / 2) / count);
        }
    }
    return dest;
}

/// The textures made from the height map (heights_file.zig).
pub const HeightTextures = struct {
    /// Land heights and sea depths.
    heights: Texture,
    /// The highest ground round about each place; see highest_ground.zig.
    highest_ground: Texture,
    /// How rough the ground is; see slope_variance.zig. Null until the
    /// whole height map has been read.
    slope_variance: ?Texture = null,
    /// How many of the height map's finest levels `heights` is without:
    /// its level 0 is the map's level `missing_levels`. Not 0 while only
    /// the coarse part of the file has been read.
    missing_levels: u32 = 0,
};

/// A chain of heights as a texture. Main thread only.
pub fn fromHeights(chain: mipmap.Chain(u16)) Texture {
    return fromPyramid(.of(chain));
}

/// A whole pyramid as a texture, at once. Main thread only.
pub fn fromPyramid(pyramid: mipmap.Pyramid) Texture {
    return adopt(pyramid, sg.makeImage(.{
        .width = @intCast(pyramid.size[0]),
        .height = @intCast(pyramid.size[1]),
        .num_mipmaps = @intCast(pyramid.num_levels),
        .pixel_format = pixelFormat(pyramid.format),
        .data = sg.asRange(pyramid.bytes),
    }));
}

/// An array texture of one white pixel, for a shader that has to be given
/// one. Main thread only.
pub fn blankArray() Texture {
    const image = sg.makeImage(.{
        .type = .ARRAY,
        .width = 1,
        .height = 1,
        .num_slices = 1,
        .pixel_format = .RGBA8,
        .data = sg.asRange(&[4]u8{ 255, 255, 255, 255 }),
    });
    return .{ .image = image, .view = sg.makeView(.{ .texture = .{ .image = image } }), .width = 1, .height = 1 };
}

fn pixelFormat(format: mipmap.Pyramid.Format) sg.PixelFormat {
    return switch (format) {
        .r16 => .R16,
        .bc1 => .BC1_RGBA,
    };
}

fn adopt(pyramid: mipmap.Pyramid, image: sg.Image) Texture {
    return .{
        .image = image,
        .view = sg.makeView(.{ .texture = .{ .image = image } }),
        .width = pyramid.size[0],
        .height = pyramid.size[1],
    };
}

extern fn globe_d3d11_texture(device: *const anyopaque, format: u32, width: u32, height: u32, num_levels: u32, slices: u32) ?*anyopaque;
extern fn globe_d3d11_write_rows(context: *const anyopaque, texture: *anyopaque, subresource: u32, top: u32, bottom: u32, width: u32, data: [*]const u8, pitch: u32) void;
extern fn globe_d3d11_release(texture: *anyopaque) void;

fn dxgiFormat(format: mipmap.Pyramid.Format) u32 {
    return switch (format) {
        .r16 => 56, // DXGI_FORMAT_R16_UNORM
        .bc1 => 71, // DXGI_FORMAT_BC1_UNORM
    };
}

/// An array of textures of one size that are written one at a time while
/// the array is in use: the tiles of satellite_tiles.zig, and the small
/// texture that says which tile is where. Direct3D is asked itself;
/// without it (Vulkan) what is written goes into a staging buffer, which
/// sokol copies from with the frame's own commands: a tile and the slots
/// once a frame at most. Main thread only, and outside passes.
pub const TileArray = struct {
    /// Direct3D's textures and its context; null without Direct3D.
    native: ?Native,
    /// What a tile, and the slots, are copied from; without Direct3D only.
    staged_tile: sg.Buffer = .{},
    staged_slots: sg.Buffer = .{},
    /// The tiles: `slices` textures of `format`, `num_levels` levels each.
    tiles: Texture,
    /// One byte for each tile of the grid: 0, or one more than the slice
    /// the tile is in.
    slots: Texture,
    num_levels: u32,
    grid: [2]u32,
    /// How many pixels on each side of a tile are a gutter (see
    /// satellite_tiles.zig).
    gutter: u32,
    format: mipmap.Pyramid.Format,

    const Native = struct { tiles: *anyopaque, slots: *anyopaque, context: *const anyopaque };

    pub fn init(direct3d: anytype, format: mipmap.Pyramid.Format, size: [2]u32, num_levels: u32, slices: u32, grid: [2]u32, gutter: u32) ?TileArray {
        if (builtin.os.tag != .windows or direct3d.device == null) return initCopied(format, size, num_levels, slices, grid, gutter);
        const device = direct3d.device orelse return null;
        const context = direct3d.device_context orelse return null;
        const native = globe_d3d11_texture(device, dxgiFormat(format), size[0], size[1], num_levels, slices) orelse return null;
        const native_slots = globe_d3d11_texture(device, 61, grid[0], grid[1], 1, 1) orelse { // DXGI_FORMAT_R8_UNORM
            globe_d3d11_release(native);
            return null;
        };
        const tiles = sg.makeImage(.{
            .type = .ARRAY,
            .width = @intCast(size[0]),
            .height = @intCast(size[1]),
            .num_slices = @intCast(slices),
            .num_mipmaps = @intCast(num_levels),
            .pixel_format = pixelFormat(format),
            .d3d11_texture = native,
        });
        const slots = sg.makeImage(.{
            .width = @intCast(grid[0]),
            .height = @intCast(grid[1]),
            .pixel_format = .R8,
            .d3d11_texture = native_slots,
        });
        return .{
            .native = .{ .tiles = native, .slots = native_slots, .context = context },
            .format = format,
            .tiles = .{ .image = tiles, .view = sg.makeView(.{ .texture = .{ .image = tiles } }), .width = size[0], .height = size[1] },
            .slots = .{ .image = slots, .view = sg.makeView(.{ .texture = .{ .image = slots } }), .width = grid[0], .height = grid[1] },
            .num_levels = num_levels,
            .grid = grid,
            .gutter = gutter,
        };
    }

    /// The same without Direct3D: textures that sokol copies into.
    fn initCopied(format: mipmap.Pyramid.Format, size: [2]u32, num_levels: u32, slices: u32, grid: [2]u32, gutter: u32) ?TileArray {
        const tiles = sg.makeImage(.{
            .type = .ARRAY,
            .usage = .{ .copy_dst = true },
            .width = @intCast(size[0]),
            .height = @intCast(size[1]),
            .num_slices = @intCast(slices),
            .num_mipmaps = @intCast(num_levels),
            .pixel_format = pixelFormat(format),
        });
        const slots = sg.makeImage(.{
            .usage = .{ .copy_dst = true },
            .width = @intCast(grid[0]),
            .height = @intCast(grid[1]),
            .pixel_format = .R8,
        });
        const staging: sg.BufferUsage = .{ .staging_buffer = true, .write_transient = true, .copy_src = true };
        return .{
            .native = null,
            .staged_tile = sg.makeBuffer(.{ .usage = staging, .size = format.bytesOf(size, 0, num_levels) }),
            // Offsets and sizes in a buffer are multiples of four bytes.
            .staged_slots = sg.makeBuffer(.{ .usage = staging, .size = (grid[0] * grid[1] + 3) / 4 * 4 }),
            .format = format,
            .tiles = .{ .image = tiles, .view = sg.makeView(.{ .texture = .{ .image = tiles } }), .width = size[0], .height = size[1] },
            .slots = .{ .image = slots, .view = sg.makeView(.{ .texture = .{ .image = slots } }), .width = grid[0], .height = grid[1] },
            .num_levels = num_levels,
            .grid = grid,
            .gutter = gutter,
        };
    }

    /// Copies pixels that are `offset` bytes into a staging buffer, which
    /// has been written this frame, into a level of a slice of `to`.
    fn copy(from: sg.Buffer, offset: usize, pitch: usize, bytes: usize, to: sg.Image, level: u32, slice: u32, size: [2]u32) void {
        sg.copyBufferToImage(.{
            .src = .{ .buffer = from, .offset = offset, .bytes_per_row = @intCast(pitch), .bytes_per_slice = @intCast(bytes) },
            .dst = .{ .image = to, .mip_level = @intCast(level), .slice = @intCast(slice) },
            .size = .{ .width = @intCast(size[0]), .height = @intCast(size[1]), .num_slices = 1 },
        });
    }

    pub fn deinit(array: TileArray) void {
        array.tiles.deinit();
        array.slots.deinit();
        if (array.native == null) {
            sg.destroyBuffer(array.staged_tile);
            sg.destroyBuffer(array.staged_slots);
        }
        if (array.native) |native| {
            globe_d3d11_release(native.tiles);
            globe_d3d11_release(native.slots);
        }
    }

    /// Puts a tile, every level of it, in a slice.
    pub fn write(array: TileArray, slice: u32, pyramid: mipmap.Pyramid) void {
        std.debug.assert(pyramid.num_levels == array.num_levels);
        if (array.native == null) sg.writeBufferTransient(.{ .src = .{ .data = sg.asRange(pyramid.bytes) }, .dst = .{ .buffer = array.staged_tile } });
        for (0..array.num_levels) |index| {
            const level = pyramid.level(@intCast(index));
            const native = array.native orelse {
                copy(array.staged_tile, @intFromPtr(level.bytes.ptr) - @intFromPtr(pyramid.bytes.ptr), pyramid.format.pitch(level.size[0]), level.bytes.len, array.tiles.image, @intCast(index), slice, level.size);
                continue;
            };
            const subresource: u32 = @intCast(index + slice * array.num_levels);
            globe_d3d11_write_rows(native.context, native.tiles, subresource, 0, level.size[1], level.size[0], level.bytes.ptr, @intCast(pyramid.format.pitch(level.size[0])));
        }
    }

    /// Replaces the slots: a byte for each tile of the grid, row by row.
    pub fn writeSlots(array: TileArray, slots: []const u8) void {
        std.debug.assert(slots.len == array.grid[0] * array.grid[1]);
        const native = array.native orelse {
            sg.writeBufferTransient(.{ .src = .{ .data = sg.asRange(slots) }, .dst = .{ .buffer = array.staged_slots } });
            return copy(array.staged_slots, 0, array.grid[0], slots.len, array.slots.image, 0, 0, array.grid);
        };
        globe_d3d11_write_rows(native.context, native.slots, 0, 0, array.grid[1], array.grid[0], slots.ptr, array.grid[0]);
    }
};

/// A pyramid on its way to the GPU a band of rows at a time, over many
/// frames: handing hundreds of megabytes to the driver in one call takes a
/// tenth of a second, a stall in the middle of whatever is moving.
/// Direct3D is asked itself; without it (Vulkan) a frame's bands go into
/// a staging buffer, which sokol copies from with the frame's own commands.
/// Main thread only.
pub const Upload = struct {
    /// Direct3D's texture and its context; null without Direct3D.
    native: ?struct { texture: *anyopaque, context: *const anyopaque },
    /// sokol's texture, and what a frame's bands are copied into it from
    /// by the frame's own commands, which waits for nothing; without
    /// Direct3D only.
    copied: sg.Image = .{},
    staged: sg.Buffer = .{},
    pyramid: mipmap.Pyramid,
    /// The level being copied, and how many of its bands have been.
    level: u32 = 0,
    band: u32 = 0,

    /// `direct3d` is sokol's device and its immediate context, both null
    /// with another backend. The pyramid's bytes have to outlive the upload.
    pub fn begin(direct3d: anytype, pyramid: mipmap.Pyramid) ?Upload {
        if (builtin.os.tag != .windows or direct3d.device == null) {
            return .{ .native = null, .pyramid = pyramid, .copied = sg.makeImage(.{
                .usage = .{ .copy_dst = true },
                .width = @intCast(pyramid.size[0]),
                .height = @intCast(pyramid.size[1]),
                .num_mipmaps = @intCast(pyramid.num_levels),
                .pixel_format = pixelFormat(pyramid.format),
            }), .staged = sg.makeBuffer(.{ .usage = .{ .staging_buffer = true, .write_transient = true, .copy_src = true }, .size = most_staged }) };
        }
        const device = direct3d.device orelse return null;
        const context = direct3d.device_context orelse return null;
        const native = globe_d3d11_texture(device, dxgiFormat(pyramid.format), pyramid.size[0], pyramid.size[1], pyramid.num_levels, 1) orelse return null;
        return .{ .native = .{ .texture = native, .context = context }, .pyramid = pyramid };
    }

    /// The most bytes that a frame stages without Direct3D.
    const most_staged = 8 << 20;

    /// Copies some `bytes` more. True once the whole pyramid is copied.
    pub fn step(upload_: *Upload, bytes: usize) bool {
        const format = upload_.pyramid.format;
        const band_height = format.bandHeight();
        var left = bytes;
        // Without Direct3D, all that this call can come to is staged
        // first: at most a band more than `left`.
        var staged: []const u8 = &.{};
        if (upload_.native == null and upload_.level < upload_.pyramid.num_levels) {
            const widest = format.pitch(upload_.pyramid.size[0]);
            left = @min(left, most_staged - widest);
            const from = upload_.pyramid.level(upload_.level).bytes[upload_.band * format.pitch(upload_.pyramid.level(upload_.level).size[0]) ..];
            const start = @intFromPtr(from.ptr) - @intFromPtr(upload_.pyramid.bytes.ptr);
            staged = upload_.pyramid.bytes[start..@min(start + left + widest, upload_.pyramid.bytes.len)];
            sg.writeBufferTransient(.{ .src = .{ .data = sg.asRange(staged) }, .dst = .{ .buffer = upload_.staged } });
        }
        while (upload_.level < upload_.pyramid.num_levels) {
            const level = upload_.pyramid.level(upload_.level);
            const pitch = format.pitch(level.size[0]);
            const num_bands = (level.size[1] + band_height - 1) / band_height;
            const bands: u32 = @intCast(@min(@max(left / pitch, 1), num_bands - upload_.band));
            const top = upload_.band * band_height;
            // A level smaller than a block is written as the size it is.
            const bottom = @min((upload_.band + bands) * band_height, level.size[1]);
            const rows = level.bytes[upload_.band * pitch ..];
            if (upload_.native) |native| {
                globe_d3d11_write_rows(native.context, native.texture, upload_.level, top, bottom, level.size[0], rows.ptr, @intCast(pitch));
            } else sg.copyBufferToImage(.{
                .src = .{ .buffer = upload_.staged, .offset = @intFromPtr(rows.ptr) - @intFromPtr(staged.ptr), .bytes_per_row = @intCast(pitch), .bytes_per_slice = @intCast(bands * pitch) },
                .dst = .{ .image = upload_.copied, .mip_level = @intCast(upload_.level), .y = @intCast(top) },
                .size = .{ .width = @intCast(level.size[0]), .height = @intCast(bottom - top), .num_slices = 1 },
            });
            upload_.band += bands;
            if (upload_.band == num_bands) {
                upload_.level += 1;
                upload_.band = 0;
            }
            left -|= bands * pitch;
            if (left == 0) break;
        }
        return upload_.level == upload_.pyramid.num_levels;
    }

    /// Gives the texture to sokol, which keeps it.
    pub fn toTexture(upload_: Upload) Texture {
        const native = upload_.native orelse {
            sg.destroyBuffer(upload_.staged);
            return adopt(upload_.pyramid, upload_.copied);
        };
        defer globe_d3d11_release(native.texture);
        return adopt(upload_.pyramid, sg.makeImage(.{
            .width = @intCast(upload_.pyramid.size[0]),
            .height = @intCast(upload_.pyramid.size[1]),
            .num_mipmaps = @intCast(upload_.pyramid.num_levels),
            .pixel_format = pixelFormat(upload_.pyramid.format),
            .d3d11_texture = native.texture,
        }));
    }
};

/// A texture of RGBA pixels that is written a band of rows at a time while
/// it is in use, every level of the band at once: the sheet of flags
/// (flags.zig). Direct3D is asked itself; without it (Vulkan) a band
/// goes into a staging buffer, which sokol copies from with the frame's
/// own commands, a few bands a frame. Main thread only, and outside passes.
pub const Sheet = struct {
    /// Direct3D's texture and its context; null without Direct3D.
    native: ?struct { texture: *anyopaque, context: *const anyopaque },
    /// What a band is copied from, and the frame it was last written in;
    /// without Direct3D only.
    staged: [most_bands]sg.Buffer = @splat(.{}),
    staged_in: ?u32 = null,
    staged_bands: u32 = 0,
    texture: Texture,

    /// How many bands a frame takes without Direct3D: a staging buffer
    /// is written once a frame.
    const most_bands = 4;

    /// `band` is the most rows that are written at once.
    pub fn init(direct3d: anytype, size: [2]u32, band: u32, num_levels: u32) ?Sheet {
        var desc: sg.ImageDesc = .{
            .width = @intCast(size[0]),
            .height = @intCast(size[1]),
            .num_mipmaps = @intCast(num_levels),
            .pixel_format = .RGBA8,
        };
        var sheet: Sheet = .{ .native = null, .texture = undefined };
        if (builtin.os.tag == .windows and direct3d.device != null) {
            const context = direct3d.device_context orelse return null;
            const native = globe_d3d11_texture(direct3d.device.?, 28, size[0], size[1], num_levels, 1) orelse return null; // DXGI_FORMAT_R8G8B8A8_UNORM
            desc.d3d11_texture = native;
            sheet.native = .{ .texture = native, .context = context };
        } else {
            desc.usage = .{ .copy_dst = true };
            // A chain of levels is at most a third longer than its first.
            for (&sheet.staged) |*staged| staged.* = sg.makeBuffer(.{ .usage = .{ .staging_buffer = true, .write_transient = true, .copy_src = true }, .size = size[0] * band * 4 * 4 / 3 });
        }
        const image = sg.makeImage(desc);
        sheet.texture = .{ .image = image, .view = sg.makeView(.{ .texture = .{ .image = image } }), .width = size[0], .height = size[1] };
        return sheet;
    }

    pub fn deinit(sheet: Sheet) void {
        sheet.texture.deinit();
        if (sheet.native) |native| globe_d3d11_release(native.texture) else for (sheet.staged) |staged| sg.destroyBuffer(staged);
    }

    /// Replaces the rows from `top` down with a band's, which is as wide
    /// as the sheet, in the first `num_levels` levels of both. False if
    /// the band could not be taken this frame.
    pub fn write(sheet: *Sheet, top: u32, band: mipmap.Chain(u8), num_levels: u32) bool {
        // The last frame that was finished: sokol counts the one in hand
        // only as it ends.
        const frame = sg.queryStats().prev_frame.frame_index;
        if (sheet.native == null) {
            if (sheet.staged_in != frame) sheet.staged_bands = 0;
            if (sheet.staged_bands == most_bands) return false;
            sheet.staged_in = frame;
            sheet.staged_bands += 1;
            const last = band.level(num_levels - 1);
            const end = @intFromPtr(last.pixels.ptr) + last.pixels.len - @intFromPtr(band.pixels.ptr);
            sg.writeBufferTransient(.{ .src = .{ .data = sg.asRange(band.pixels[0..end]) }, .dst = .{ .buffer = sheet.staged[sheet.staged_bands - 1] } });
        }
        for (0..num_levels) |index| {
            const level = band.level(@intCast(index));
            const from = top >> @intCast(index);
            if (sheet.native) |native| {
                globe_d3d11_write_rows(native.context, native.texture, @intCast(index), from, from + level.size[1], level.size[0], level.pixels.ptr, level.size[0] * 4);
            } else sg.copyBufferToImage(.{
                .src = .{ .buffer = sheet.staged[sheet.staged_bands - 1], .offset = @intFromPtr(level.pixels.ptr) - @intFromPtr(band.pixels.ptr), .bytes_per_row = @intCast(level.size[0] * 4), .bytes_per_slice = @intCast(level.pixels.len) },
                .dst = .{ .image = sheet.texture.image, .mip_level = @intCast(index), .y = @intCast(from) },
                .size = .{ .width = @intCast(level.size[0]), .height = @intCast(level.size[1]), .num_slices = 1 },
            });
        }
        return true;
    }
};
