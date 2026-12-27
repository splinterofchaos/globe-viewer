//! A name as Unicode code points: decoded from its UTF-8 text, in the
//! order they are read (logical order), mapped to uppercase if asked.
//!
//! A code point is the number Unicode gives a character: 0x41 for A,
//! 0x65E5 for 日. Capitals are the Unicode Character Database's uppercase
//! mapping (unicode.zig); code points of scripts without case (Chinese,
//! Korean, Arabic, Thai...) pass through as they are.
//!
//! Which glyphs the code points are drawn with, and in which order, comes
//! after this: that is "shaping" (shaping.zig), which joins Arabic
//! glyphs, stacks the parts of a Hindi syllable, and turns round what is
//! written from right to left.

const std = @import("std");
const unicode = @import("unicode.zig");

/// A Unicode code point.
pub const Codepoint = u21;

/// The longest name there is room for, in code points; a longer one is
/// cut short.
pub const longest = 64;
/// The most glyphs a name may have. Some scripts take more glyphs than code
/// points.
pub const most_glyphs = 2 * longest;

/// Decodes `name` from UTF-8 into `buffer`, in capitals if asked.
pub fn spell(buffer: *[longest]Codepoint, name: []const u8, capitals: bool) []const Codepoint {
    var count: usize = 0;
    var codepoints = std.unicode.Utf8View.initUnchecked(name).iterator();
    while (codepoints.nextCodepoint()) |codepoint| {
        if (count == buffer.len) break;
        buffer[count] = if (capitals) capital(codepoint) else codepoint;
        count += 1;
    }
    return buffer[0..count];
}

/// Whether the code point is a Chinese character, a Japanese kana or a Korean
/// hangul: characters that fill a square, and can be written in a column
/// as well as in a row.
pub fn isSquare(codepoint: Codepoint) bool {
    return switch (codepoint) {
        0x3040...0x30FF => true, // kana
        0x3400...0x4DBF, 0x4E00...0x9FFF => true, // Chinese characters
        0xAC00...0xD7AF => true, // hangul
        else => false,
    };
}

/// The uppercase mapping of a code point for a name set in capitals: the
/// simple uppercase mapping of the Unicode Character Database
/// (unicode.zig), with two tailorings.
pub fn capital(codepoint: Codepoint) Codepoint {
    return switch (codepoint) {
        // Greek capitals are written without the tonos: Ελλάδα, ΕΛΛΑΔΑ.
        // The database's mapping keeps it (ά to Ά); dropping it is the
        // el-Upper tailoring of CLDR, which utf8proc does not carry.
        0x3AC => 0x391, // ά
        0x3AD => 0x395, // έ
        0x3AE => 0x397, // ή
        0x3AF => 0x399, // ί
        0x3CC => 0x39F, // ό
        0x3CD => 0x3A5, // ύ
        0x3CE => 0x3A9, // ώ

        // Georgian. The database maps Mkhedruli to the Mtavruli block
        // (U+1C90), added in Unicode 11 for emphasis and headings; a
        // country's name is not written in it, and few fonts have it.
        0x10D0...0x10FF => codepoint,

        else => unicode.toUpper(codepoint),
    };
}

fn expectSpelling(expected: []const u8, name: []const u8, capitals: bool) !void {
    var buffer: [longest]Codepoint = undefined;
    var encoded: [4 * longest]u8 = undefined;
    var length: usize = 0;
    for (spell(&buffer, name, capitals)) |codepoint| length += try std.unicode.utf8Encode(codepoint, encoded[length..]);
    try std.testing.expectEqualStrings(expected, encoded[0..length]);
}

test "capitals" {
    try expectSpelling("CÔTE D'IVOIRE", "Côte d'Ivoire", true);
    try expectSpelling("Côte", "Côte", false);
    try expectSpelling("ČESKO", "Česko", true);
    try expectSpelling("LATVIJA", "Latvija", true);
    try expectSpelling("KUZEY KIBRIS", "Kuzey Kıbrıs", true);
    try expectSpelling("AZƏRBAYCAN", "Azərbaycan", true);
    try expectSpelling("VIỆT NAM", "Việt Nam", true);
    try expectSpelling("ΕΛΛΑΔΑ", "Ελλάδα", true);
    try expectSpelling("ΚΥΠΡΟΣ", "Κύπρος", true);
    try expectSpelling("РОССИЯ", "Россия", true);
    try expectSpelling("СЕВЕРНА МАКЕДОНИЈА", "Северна Македонија", true);
    try expectSpelling("УКРАЇНА", "Україна", true);
    try expectSpelling("ҚАЗАҚСТАН", "Қазақстан", true);
    try expectSpelling("ТОҶИКИСТОН", "Тоҷикистон", true);
    try expectSpelling("ՀԱՅԱՍՏԱՆ", "Հայաստան", true);
}

test "scripts without capitals are left alone" {
    try expectSpelling("日本", "日本", true);
    try expectSpelling("대한민국", "대한민국", true);
    try expectSpelling("საქართველო", "საქართველო", true);
}

test "code points stay in the order they are read, whichever way the script is written" {
    // Yod, shin, resh, alef, lamed: "Israel". The shaper turns it round.
    try expectSpelling("\u{5D9}\u{5E9}\u{5E8}\u{5D0}\u{5DC}", "\u{5D9}\u{5E9}\u{5E8}\u{5D0}\u{5DC}", false);
    try expectSpelling("مصر", "مصر", true);
}
