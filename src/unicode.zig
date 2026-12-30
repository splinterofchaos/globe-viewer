//! Unicode character properties, from utf8proc: the Unicode Character
//! Database (18.0.0 as of utf8proc 2.12.0) compiled into lookup tables.
//!
//! What the app takes from it: simple case mapping, General_Category,
//! case folding with compatibility decomposition (NFKD), and extended
//! grapheme cluster boundaries (UAX #29).
//!
//! What utf8proc does not have, and is found elsewhere: line break classes
//! (line_breaks.zig), and Script (HarfBuzz's copy of the database, in
//! shaping.zig).
//!
//! Library: utf8proc by Jan Behrens and the Public Software Group, and by
//! Steven G. Johnson and the Julia developers.
//! https://github.com/JuliaStrings/utf8proc

const std = @import("std");

/// The code points of `text`. Text that is not UTF-8 reads as one
/// replacement character: decoding it unchecked is illegal behaviour, and
/// what comes from a file (a name, a path) is not ours to vouch for.
pub fn codePointsOf(text: []const u8) std.unicode.Utf8Iterator {
    const sound = if (std.unicode.utf8ValidateSlice(text)) text else "\u{FFFD}";
    return std.unicode.Utf8View.initUnchecked(sound).iterator();
}

pub const Codepoint = u21;

/// The simple (one to one) uppercase mapping of UnicodeData.txt; a code
/// point without one is returned as it is. Not the full mapping of
/// SpecialCasing.txt, so ß stays ß, and no language tailoring.
pub fn toUpper(codepoint: Codepoint) Codepoint {
    return @intCast(utf8proc_toupper(codepoint));
}

/// General_Category. The values are utf8proc_category_t's.
pub const Category = enum(c_int) {
    Cn = 0,
    Lu,
    Ll,
    Lt,
    Lm,
    Lo,
    Mn,
    Mc,
    Me,
    Nd,
    Nl,
    No,
    Pc,
    Pd,
    Ps,
    Pe,
    Pi,
    Pf,
    Po,
    Sm,
    Sc,
    Sk,
    So,
    Zs,
    Zl,
    Zp,
    Cc,
    Cf,
    Cs,
    Co,

    pub const Major = enum { letter, mark, number, punctuation, symbol, separator, other };

    pub fn major(category: Category) Major {
        return switch (category) {
            .Lu, .Ll, .Lt, .Lm, .Lo => .letter,
            .Mn, .Mc, .Me => .mark,
            .Nd, .Nl, .No => .number,
            .Pc, .Pd, .Ps, .Pe, .Pi, .Pf, .Po => .punctuation,
            .Sm, .Sc, .Sk, .So => .symbol,
            .Zs, .Zl, .Zp => .separator,
            .Cn, .Cc, .Cf, .Cs, .Co => .other,
        };
    }
};

pub fn categoryOf(codepoint: Codepoint) Category {
    return @enumFromInt(utf8proc_category(codepoint));
}

/// The longest sequence `caseFoldNfkd` gives for one code point: U+FDFA,
/// an Arabic ligature of four words, decomposes to 18.
pub const longest_decomposition = 18;

/// The code point case folded (CaseFolding.txt, full) and decomposed by
/// compatibility (NFKD): É gives e and U+0301, the ligature ﬁ gives f and
/// i, a full-width Ａ gives a, a Hangul syllable gives its jamo. Combining
/// marks of one code point come out in the order of its decomposition
/// mapping; marks of neighbouring code points are not reordered against
/// each other, so the result of a whole string is NFKD only once sorted by
/// Canonical_Combining_Class.
pub fn caseFoldNfkd(buffer: *[longest_decomposition]Codepoint, codepoint: Codepoint) []const Codepoint {
    var parts: [longest_decomposition]i32 = undefined;
    const count = utf8proc_decompose_char(codepoint, &parts, parts.len, option_decompose | option_compat | option_casefold, null);
    if (count < 0 or count > parts.len) {
        buffer[0] = codepoint;
        return buffer[0..1];
    }
    const length: usize = @intCast(count);
    for (buffer[0..length], parts[0..length]) |*to, from| to.* = @intCast(from);
    return buffer[0..length];
}

/// Walks a text's extended grapheme cluster boundaries (UAX #29): feed it
/// each pair of neighbouring code points in order, from the start of the
/// text. The rules for regional indicator pairs (GB12, GB13), emoji ZWJ
/// sequences (GB11) and Indic conjuncts (GB9c) look further back than one
/// code point, which is the state kept here.
pub const ClusterBreaks = struct {
    state: i32 = 0,

    /// Whether a cluster ends between the two.
    pub fn between(breaks: *ClusterBreaks, before: Codepoint, after: Codepoint) bool {
        return utf8proc_grapheme_break_stateful(before, after, &breaks.state);
    }
};

// ---------------------------------------------------------------------------
// utf8proc, compiled from the `utf8proc` package (see build.zig)

/// UTF8PROC_COMPAT, UTF8PROC_DECOMPOSE, UTF8PROC_CASEFOLD
const option_compat = 1 << 2;
const option_decompose = 1 << 4;
const option_casefold = 1 << 10;

extern fn utf8proc_toupper(codepoint: i32) i32;
extern fn utf8proc_category(codepoint: i32) c_int;
extern fn utf8proc_decompose_char(codepoint: i32, dst: [*]i32, bufsize: isize, options: c_uint, last_boundclass: ?*i32) isize;
extern fn utf8proc_grapheme_break_stateful(codepoint1: i32, codepoint2: i32, state: *i32) bool;
extern fn utf8proc_unicode_version() [*:0]const u8;

// ---------------------------------------------------------------------------

const testing = std.testing;

test "the tables are those of the Unicode version named above" {
    try testing.expectEqualStrings("18.0.0", std.mem.span(utf8proc_unicode_version()));
}

test "simple uppercase mapping" {
    try testing.expectEqual(@as(Codepoint, 'A'), toUpper('a'));
    try testing.expectEqual(@as(Codepoint, 0x178), toUpper(0xFF)); // ÿ, Ÿ
    try testing.expectEqual(@as(Codepoint, 'I'), toUpper(0x131)); // ı
    try testing.expectEqual(@as(Codepoint, 0x3A3), toUpper(0x3C2)); // ς, Σ
    try testing.expectEqual(@as(Codepoint, 0x1EC6), toUpper(0x1EC7)); // ệ, Ệ
    try testing.expectEqual(@as(Codepoint, 0x65E5), toUpper(0x65E5)); // 日
}

test "general category" {
    try testing.expectEqual(Category.Lu, categoryOf('A'));
    try testing.expectEqual(Category.Mn, categoryOf(0x301));
    try testing.expectEqual(Category.Zs, categoryOf(0x3000));
    try testing.expectEqual(Category.Major.punctuation, categoryOf(0x3001).major());
    try testing.expectEqual(Category.Major.letter, categoryOf(0x65E5).major());
}

test "case folding with compatibility decomposition" {
    var buffer: [longest_decomposition]Codepoint = undefined;
    try testing.expectEqualSlices(Codepoint, &.{ 'e', 0x301 }, caseFoldNfkd(&buffer, 0xC9)); // É
    try testing.expectEqualSlices(Codepoint, &.{ 's', 's' }, caseFoldNfkd(&buffer, 0xDF)); // ß
    try testing.expectEqualSlices(Codepoint, &.{ 'f', 'i' }, caseFoldNfkd(&buffer, 0xFB01)); // ﬁ
    try testing.expectEqualSlices(Codepoint, &.{'a'}, caseFoldNfkd(&buffer, 0xFF21)); // Ａ
    try testing.expectEqualSlices(Codepoint, &.{ 0x1112, 0x1161, 0x11AB }, caseFoldNfkd(&buffer, 0xD55C)); // 한
    try testing.expectEqual(@as(usize, longest_decomposition), caseFoldNfkd(&buffer, 0xFDFA).len);
}

test "extended grapheme cluster boundaries" {
    var breaks: ClusterBreaks = .{};
    try testing.expect(breaks.between('a', 'b'));
    try testing.expect(!breaks.between('b', 0x301));
    try testing.expect(breaks.between(0x301, 'c'));

    // Two flags: regional indicators pair off.
    breaks = .{};
    try testing.expect(!breaks.between(0x1F1EF, 0x1F1F5));
    try testing.expect(breaks.between(0x1F1F5, 0x1F1F0));
    try testing.expect(!breaks.between(0x1F1F0, 0x1F1F7));

    // क्ष: consonant, virama, consonant is one conjunct.
    breaks = .{};
    try testing.expect(!breaks.between(0x915, 0x94D));
    try testing.expect(!breaks.between(0x94D, 0x937));
}
