//! A name as Unicode code points: decoded from its UTF-8 text, in the
//! order they are read (logical order), mapped to uppercase if asked.
//!
//! A code point is the number Unicode gives a character: 0x41 for A,
//! 0x65E5 for 日. This is as much of Unicode as the names of countries
//! need: capitals for Latin, Greek, Cyrillic and Armenian. Scripts with no
//! capitals (Chinese, Korean, Georgian, Arabic, Thai...) pass through as
//! they are.
//!
//! Which glyphs the code points are drawn with, and in which order, comes
//! after this: that is "shaping" (shaping.zig), which joins Arabic
//! glyphs, stacks the parts of a Hindi syllable, and turns round what is
//! written from right to left.

const std = @import("std");

/// A Unicode code point.
pub const Codepoint = u21;

/// The longest name there is room for, in code points; a longer one is
/// cut short.
pub const longest = 64;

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

/// The uppercase mapping of a lowercase code point; any other code point is
/// returned as it is.
pub fn capital(codepoint: Codepoint) Codepoint {
    return switch (codepoint) {
        'a'...'z' => codepoint - 0x20,
        // à to þ, without the division sign among them.
        0xE0...0xF6, 0xF8...0xFE => codepoint - 0x20,
        0xFF => 0x178, // ÿ

        // Further Latin mostly comes in pairs, uppercase then lowercase...
        0x100...0x12F, 0x132...0x137, 0x14A...0x177, 0x1E00...0x1E95, 0x1EA0...0x1EFF => codepoint & ~@as(Codepoint, 1),
        // ...and in a few stretches the pairs start on an odd number.
        0x139...0x148, 0x179...0x17E => codepoint - 1 + (codepoint & 1),
        0x131 => 'I', // ı, the Turkish dotless i
        0x259 => 0x18F, // ə

        // Greek. Capitals are written without the accent: Ελλάδα, ΕΛΛΑΔΑ.
        0x3AC => 0x391, // ά
        0x3AD => 0x395, // έ
        0x3AE => 0x397, // ή
        0x3AF => 0x399, // ί
        0x3CC => 0x39F, // ό
        0x3CD => 0x3A5, // ύ
        0x3CE => 0x3A9, // ώ
        0x3C2 => 0x3A3, // ς, the sigma that ends a word
        0x3B1...0x3C1, 0x3C3...0x3C9 => codepoint - 0x20,

        // Cyrillic: the Russian alphabet, the code points other Slavic languages
        // add (ј, ї), and those of central Asia (қ, ҷ), which are in pairs.
        0x430...0x44F => codepoint - 0x20,
        0x450...0x45F => codepoint - 0x50,
        0x48A...0x4BF, 0x4D0...0x52F => codepoint & ~@as(Codepoint, 1),

        // Armenian
        0x561...0x586 => codepoint - 0x30,

        else => codepoint,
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
