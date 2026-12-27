//! Brings in the fine levels of a texture whose coarse ones are already on
//! screen, without a frame waiting for any of it.
//!
//! The big textures (the height map, the satellite picture) are files with
//! their coarse levels first: a few megabytes, read and shown at once. The
//! fine levels are hundreds of megabytes. A second thread reads them; the
//! whole pyramid then goes to the GPU a few megabytes a frame
//! (texture.Upload); and the memory it was read into is given back on a
//! thread of its own, since that too takes tens of milliseconds.
//!
//! `format` is the file's module (heights_file.zig, satellite_file.zig),
//! which has: `Coarse`, what was read first, with `deinit(gpa)`; `Whole`,
//! with `deinit(gpa)`; `readWhole(gpa, io, file, coarse) !Whole`; and
//! `pyramid(whole)`, its bytes as the GPU takes them.

const std = @import("std");
const texture = @import("texture.zig");

pub fn Loader(comptime format: type) type {
    return struct {
        gpa: std.mem.Allocator,
        io: std.Io,
        /// Open on the file, and closed here once it is read.
        file: std.Io.File,
        coarse: format.Coarse,
        thread: ?std.Thread = null,
        /// Set by that thread when `whole` is ready (or has failed).
        read: std.atomic.Value(bool) = .init(false),
        whole: ?format.Whole = null,
        upload: ?texture.Upload = null,
        over: bool = false,

        const Self = @This();

        /// Sets the second thread to reading. The loader must stay where
        /// it is from here on.
        pub fn start(loader: *Self) void {
            loader.thread = std.Thread.spawn(.{}, readWhole, .{loader}) catch null;
            if (loader.thread == null) loader.read.store(true, .release);
        }

        fn readWhole(loader: *Self) void {
            defer loader.read.store(true, .release);
            loader.whole = format.readWhole(loader.gpa, loader.io, loader.file, loader.coarse) catch null;
        }

        /// To be called every frame, on the main thread, until the loader
        /// `isOver`. Copies up to `bytes` to the GPU, and returns the
        /// whole texture in the frame it is complete. `direct3d` is as for
        /// texture.Upload.
        pub fn poll(loader: *Self, direct3d: anytype, bytes: usize) ?texture.Texture {
            if (loader.thread != null or loader.upload == null and loader.whole == null) {
                if (!loader.read.load(.acquire)) return null;
                if (loader.thread) |thread| thread.join();
                loader.thread = null;
                loader.coarse.deinit(loader.gpa);
                loader.file.close(loader.io);
                loader.over = loader.whole == null;
                const whole = loader.whole orelse return null;
                loader.upload = .begin(direct3d, format.pyramid(whole));
                if (loader.upload == null) return loader.finish(texture.fromPyramid(format.pyramid(whole)));
                return null;
            }
            const upload = &(loader.upload orelse return null);
            if (!upload.step(bytes)) return null;
            defer loader.upload = null;
            return loader.finish(upload.toTexture());
        }

        /// Whether there is nothing more to come: the texture has been
        /// returned, or the file could not be read.
        pub fn isOver(loader: Self) bool {
            return loader.over;
        }

        fn finish(loader: *Self, whole_texture: texture.Texture) texture.Texture {
            const whole = loader.whole.?;
            loader.whole = null;
            loader.over = true;
            if (std.Thread.spawn(.{}, free, .{ whole, loader.gpa })) |freeing| freeing.detach() else |_| whole.deinit(loader.gpa);
            return whole_texture;
        }

        fn free(whole: format.Whole, gpa: std.mem.Allocator) void {
            whole.deinit(gpa);
        }
    };
}
