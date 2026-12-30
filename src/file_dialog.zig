//! The system's dialogues for choosing a file to read or to write: the
//! common dialogues of Windows, `GetOpenFileNameW` and `GetSaveFileNameW`.
//! On other systems there is none, and nothing is chosen.

const std = @import("std");
const builtin = @import("builtin");

pub const Kind = enum { open, save };

/// The longest path that can be chosen, in UTF-16 code units.
const most_units = 1024;

/// Asks the user for a JSON file, over the window `owner`, and waits for
/// the answer. The file's path, as UTF-8 in `buffer`; null if the user
/// chose none, the path does not fit, or the system has no such dialogue.
pub fn choose(kind: Kind, owner: ?*const anyopaque, title: []const u8, buffer: []u8) ?[]const u8 {
    if (builtin.os.tag != .windows) return null;
    var path: [most_units]u16 = @splat(0);
    var title_units: [128]u16 = undefined;
    const title_length = std.unicode.utf8ToUtf16Le(title_units[0 .. title_units.len - 1], title) catch 0;
    title_units[title_length] = 0;

    const overwrite_prompt = 0x2;
    const hide_read_only = 0x4;
    // The program finds its assets from the current directory.
    const no_change_of_directory = 0x8;
    const path_must_exist = 0x800;
    const file_must_exist = 0x1000;
    const explorer = 0x80000;
    var request: OpenFileName = .{
        .owner = owner,
        .filter = std.unicode.utf8ToUtf16LeStringLiteral("JSON\x00*.json\x00All files\x00*.*\x00"),
        .file = &path,
        .file_capacity = most_units,
        .title = title_units[0..title_length :0],
        .flags = explorer | no_change_of_directory | path_must_exist | hide_read_only |
            @as(u32, if (kind == .open) file_must_exist else overwrite_prompt),
        .default_extension = std.unicode.utf8ToUtf16LeStringLiteral("json"),
    };
    const chosen = switch (kind) {
        .open => GetOpenFileNameW(&request),
        .save => GetSaveFileNameW(&request),
    };
    if (chosen == 0) return null;
    const units = std.mem.sliceTo(&path, 0);
    const length = std.unicode.utf16LeToUtf8(buffer, units) catch return null;
    return buffer[0..length];
}

/// `OPENFILENAMEW`.
const OpenFileName = extern struct {
    size: u32 = @sizeOf(OpenFileName),
    owner: ?*const anyopaque = null,
    instance: ?*anyopaque = null,
    filter: ?[*:0]const u16 = null,
    custom_filter: ?[*]u16 = null,
    custom_filter_capacity: u32 = 0,
    filter_index: u32 = 0,
    file: [*]u16,
    file_capacity: u32,
    file_title: ?[*]u16 = null,
    file_title_capacity: u32 = 0,
    initial_directory: ?[*:0]const u16 = null,
    title: ?[*:0]const u16 = null,
    flags: u32 = 0,
    file_offset: u16 = 0,
    file_extension: u16 = 0,
    default_extension: ?[*:0]const u16 = null,
    custom_data: isize = 0,
    hook: ?*anyopaque = null,
    template_name: ?[*:0]const u16 = null,
    reserved_pointer: ?*anyopaque = null,
    reserved: u32 = 0,
    flags_ex: u32 = 0,
};

extern "comdlg32" fn GetOpenFileNameW(request: *OpenFileName) callconv(.winapi) c_int;
extern "comdlg32" fn GetSaveFileNameW(request: *OpenFileName) callconv(.winapi) c_int;

test "the request has the layout of OPENFILENAMEW on 64-bit Windows" {
    if (@sizeOf(usize) != 8) return error.SkipZigTest;
    try std.testing.expectEqual(@as(usize, 152), @sizeOf(OpenFileName));
    try std.testing.expectEqual(@as(usize, 96), @offsetOf(OpenFileName, "flags"));
}
