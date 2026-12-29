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
//!
//! A format may also have something to work out from the whole texture:
//! `Derived`, and `derive(gpa, whole) !Derived`. The second thread does
//! that after the texture is on its way to the GPU, so as not to hold it
//! up, and `takeDerived` gives it out once.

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
        /// Set by that thread when it has nothing more to do: `derived`
        /// is ready, if there is to be one.
        done: std.atomic.Value(bool) = .init(false),
        /// Whether `whole` has been taken from the thread.
        taken: bool = false,
        whole: ?format.Whole = null,
        derived: ?Derived = null,
        upload: ?texture.Upload = null,
        over: bool = false,

        const Self = @This();
        const Derived = if (@hasDecl(format, "Derived")) format.Derived else void;

        /// Sets the second thread to reading. The loader must stay where
        /// it is from here on.
        pub fn start(loader: *Self) void {
            loader.thread = std.Thread.spawn(.{}, readWhole, .{loader}) catch null;
            if (loader.thread == null) {
                loader.read.store(true, .release);
                loader.done.store(true, .release);
            }
        }

        fn readWhole(loader: *Self) void {
            defer loader.done.store(true, .release);
            const whole = format.readWhole(loader.gpa, loader.io, loader.file, loader.coarse) catch null;
            loader.whole = whole;
            loader.read.store(true, .release);
            // The main thread only reads `whole` from here on, and does
            // not free it before this thread is over (`finish`).
            if (Derived != void) if (whole) |read_whole| {
                loader.derived = format.derive(loader.gpa, read_whole) catch null;
            };
        }

        /// To be called every frame, on the main thread, until the loader
        /// `isOver`. Copies up to `bytes` to the GPU, and returns the
        /// whole texture in the frame it is complete. `direct3d` is as for
        /// texture.Upload.
        pub fn poll(loader: *Self, direct3d: anytype, bytes: usize) ?texture.Texture {
            if (!loader.taken) {
                if (!loader.read.load(.acquire)) return null;
                loader.taken = true;
                loader.coarse.deinit(loader.gpa);
                loader.file.close(loader.io);
                loader.over = loader.whole == null;
                const whole = loader.whole orelse {
                    if (loader.thread) |thread| thread.detach();
                    loader.thread = null;
                    return null;
                };
                loader.upload = .begin(direct3d, format.pyramid(whole));
                if (loader.upload == null) return loader.finish(texture.fromPyramid(format.pyramid(whole)));
                return null;
            }
            const upload = &(loader.upload orelse return null);
            if (!upload.step(bytes)) return null;
            defer loader.upload = null;
            return loader.finish(upload.toTexture());
        }

        /// What the format works out from the whole texture, once, in the
        /// first call after the second thread has made it. The caller
        /// owns it.
        pub fn takeDerived(loader: *Self) ?Derived {
            if (Derived == void or !loader.done.load(.acquire)) return null;
            defer loader.derived = null;
            return loader.derived;
        }

        /// Whether there is nothing more to come: the texture has been
        /// returned, or the file could not be read, and the second thread
        /// is over. The loader must stay where it is until then.
        pub fn isOver(loader: Self) bool {
            return loader.over and loader.done.load(.acquire) and (Derived == void or loader.derived == null);
        }

        fn finish(loader: *Self, whole_texture: texture.Texture) texture.Texture {
            const whole = loader.whole.?;
            loader.whole = null;
            loader.over = true;
            const reading = loader.thread;
            loader.thread = null;
            if (std.Thread.spawn(.{}, free, .{ whole, loader.gpa, reading })) |freeing| freeing.detach() else |_| free(whole, loader.gpa, reading);
            return whole_texture;
        }

        /// The second thread may still be reading `whole`, to derive from
        /// it: it is waited for first.
        fn free(whole: format.Whole, gpa: std.mem.Allocator, reading: ?std.Thread) void {
            if (reading) |thread| thread.join();
            whole.deinit(gpa);
        }
    };
}
