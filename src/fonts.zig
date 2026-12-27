//! The fonts offered for the names on the map: every font file in the
//! app's own assets/fonts folder, followed by whichever of a list of
//! well-known Windows fonts this computer has. And the fonts that stand in
//! for the chosen one where a name is in a script it does not have: the
//! app's own, in assets/fonts/scripts, and then some that come with Windows.
//!
//! To offer another font, drop its .ttf or .otf file into assets/fonts.
//! Where the app's fonts came from is recorded in assets/fonts/PROVENANCE.md.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

pub const Font = struct {
    /// What the menu shows and the settings file stores.
    name: []const u8,
    path: []const u8,
};

/// The font the app ships with, and the one used when a chosen font is missing.
pub const default_name = "NotoSans-Medium";
/// A font that every Windows has, used before that one when a chosen font is missing.
pub const windows_fallback_name = "Times New Roman";

const windows_folder = "C:\\Windows\\Fonts";
const windows_fonts = [_][2][]const u8{
    .{ "Arial", "arial.ttf" },
    .{ "Arial Bold", "arialbd.ttf" },
    .{ "Arial Narrow", "ARIALN.TTF" },
    .{ "Bahnschrift", "bahnschrift.ttf" },
    .{ "Bookman Old Style", "BOOKOS.TTF" },
    .{ "Calibri", "calibri.ttf" },
    .{ "Cambria", "cambria.ttc" },
    .{ "Constantia", "constan.ttf" },
    .{ "Courier New", "cour.ttf" },
    .{ "Franklin Gothic", "framd.ttf" },
    .{ "Garamond", "GARA.TTF" },
    .{ "Georgia", "georgia.ttf" },
    .{ "Georgia Bold", "georgiab.ttf" },
    .{ "Impact", "impact.ttf" },
    .{ "Palatino Linotype", "pala.ttf" },
    .{ "Segoe UI", "segoeui.ttf" },
    .{ "Segoe UI Semibold", "seguisb.ttf" },
    .{ "Tahoma", "tahoma.ttf" },
    .{ "Times New Roman", "times.ttf" },
    .{ "Times New Roman Bold", "timesbd.ttf" },
    .{ "Trebuchet MS", "trebuc.ttf" },
    .{ "Verdana", "verdana.ttf" },
};

/// Fonts that lend their glyphs to names the chosen font cannot write,
/// such as Japan's own name in a font with no Japanese. This is "font
/// fallback", the way browsers and operating systems show text in mixed
/// scripts. They are not offered in the menu.
///
/// The app's own come first, in this order. They are all Noto fonts, drawn
/// to go with the Noto Sans the app starts with.
const scripts_folder = "scripts";
const app_fallbacks = [_][]const u8{
    "NotoSansArmenian-Medium.ttf",
    "NotoSansGeorgian-Medium.ttf",
    "NotoSansHebrew-Medium.ttf",
    "NotoSansEthiopic-Medium.ttf",
    "NotoSansThai-Medium.ttf",
    "NotoSansLao-Medium.ttf",
    // Chinese characters: Taiwan's forms, then China's for the characters
    // only China uses. A country that draws them its own way has its own
    // font before these (the settings' `country_fonts`); see
    // assets/fonts/PROVENANCE.md.
    "NotoSansTC-Medium.otf",
    "NotoSansSC-Medium.otf",
    "NotoSansKR-Medium.otf", // Korean

    // Scripts whose glyphs join or stack, which the shaper sees to
    // (shaping.zig).
    "NotoSansArabic-Medium.ttf",
    "NotoSansDevanagari-Medium.ttf",
    "NotoSansBengali-Medium.ttf",
    "NotoSansSinhala-Medium.ttf",
    "NotoSansThaana-Medium.ttf",
    "NotoSerifTibetan-Medium.ttf",
    "NotoSansKhmer-Medium.ttf",
    "NotoSansMyanmar-Medium.ttf",
};

/// After the app's own, fonts that come with Windows, for rarer code points
/// and for a copy of the app that has lost its scripts folder.
const windows_fallbacks = [_][]const u8{
    "segoeui.ttf", // Segoe UI: Armenian, Georgian, Hebrew, and rarer Latin and Cyrillic
    "msyh.ttc", // Microsoft YaHei: Chinese
    "msjh.ttc", // Microsoft JhengHei: Chinese as written in Taiwan and Hong Kong
    "YuGothM.ttc", // Yu Gothic: Japanese
    "malgun.ttf", // Malgun Gothic: Korean
    "ebrima.ttf", // Ebrima: Ethiopic
    "LeelawUI.ttf", // Leelawadee UI: Thai and Lao
};

/// The paths of the fallback fonts that are there to be read, allocated
/// from `arena`. `app_fonts_folder` is assets/fonts.
pub fn findFallbacks(io: std.Io, arena: Allocator, app_fonts_folder: []const u8) ![]const []const u8 {
    var found: std.ArrayList([]const u8) = .empty;
    for (app_fallbacks) |file_name| {
        const path = try std.fs.path.join(arena, &.{ app_fonts_folder, scripts_folder, file_name });
        std.Io.Dir.accessAbsolute(io, path, .{}) catch continue;
        try found.append(arena, path);
    }
    if (builtin.os.tag == .windows) {
        for (windows_fallbacks) |file_name| {
            const path = try std.fs.path.join(arena, &.{ windows_folder, file_name });
            std.Io.Dir.accessAbsolute(io, path, .{}) catch continue;
            try found.append(arena, path);
        }
    }
    return found.toOwnedSlice(arena);
}

/// The fonts for other scripts (assets/fonts/scripts), which are on offer
/// for a country's own font beside those that `find` lists.
pub fn findForScripts(io: std.Io, arena: Allocator, app_fonts_folder: []const u8) ![]Font {
    var found = try inFolder(io, arena, try std.fs.path.join(arena, &.{ app_fonts_folder, scripts_folder }));
    return found.toOwnedSlice(arena);
}

/// The font files of a folder, in alphabetical order.
fn inFolder(io: std.Io, arena: Allocator, path: []const u8) !std.ArrayList(Font) {
    var found: std.ArrayList(Font) = .empty;
    if (std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true })) |folder| {
        defer folder.close(io);
        var entries = folder.iterate();
        while (entries.next(io) catch null) |entry| {
            const extension = std.fs.path.extension(entry.name);
            const is_font = for ([_][]const u8{ ".ttf", ".otf", ".ttc" }) |known| {
                if (std.ascii.eqlIgnoreCase(extension, known)) break true;
            } else false;
            if (entry.kind != .file or !is_font) continue;
            try found.append(arena, .{
                .name = try arena.dupe(u8, std.fs.path.stem(entry.name)),
                .path = try std.fs.path.join(arena, &.{ path, entry.name }),
            });
        }
    } else |_| {}
    std.mem.sort(Font, found.items, {}, struct {
        fn lessThan(_: void, a: Font, b: Font) bool {
            return std.ascii.lessThanIgnoreCase(a.name, b.name);
        }
    }.lessThan);
    return found;
}

/// Lists the fonts on offer. `app_fonts_folder` is assets/fonts. Everything
/// returned is allocated from `arena`.
pub fn find(io: std.Io, arena: Allocator, app_fonts_folder: []const u8) ![]Font {
    // The app's own fonts.
    var found = try inFolder(io, arena, app_fonts_folder);

    if (builtin.os.tag == .windows) {
        for (windows_fonts) |font| {
            const path = try std.fs.path.join(arena, &.{ windows_folder, font[1] });
            std.Io.Dir.accessAbsolute(io, path, .{}) catch continue;
            try found.append(arena, .{ .name = font[0], .path = path });
        }
    }
    return found.toOwnedSlice(arena);
}
