//! Line breaking for a name set in several lines (labels.zig).
//!
//! `pieces` finds the break opportunities, by a subset of UAX #14: classes
//! SP and HY, and ID, H2 and H3 with NS and CJ for the scripts
//! `codepoints.isSquare` knows. `balance` then solves the linear partition
//! problem by dynamic programming: the breaks that set the pieces in a
//! given number of lines with the widest line as narrow as it can be.
//!
//! Class SA (Thai, Lao, Khmer, Burmese) takes a dictionary to find word
//! boundaries. There is none here, so a name in those scripts is one piece
//! unless it has spaces.
//!
//! Reference: Leroy, R. (ed.) (2026). Unicode Standard Annex 14: Unicode
//! Line Breaking Algorithm, revision 57. https://www.unicode.org/reports/tr14/

const std = @import("std");
const codepoints_zig = @import("codepoints.zig");
const Codepoint = codepoints_zig.Codepoint;

pub const most_pieces = codepoints_zig.longest;
pub const most_lines = 4;

/// A stretch of a name with a break opportunity at each end:
/// `text[first..last]`. Code points between `last` and the next piece's
/// `first` are spaces, written only where the two pieces share a line.
pub const Piece = struct {
    first: usize,
    last: usize,
};

/// The pieces of `text`, in order.
pub fn pieces(text: []const Codepoint, out: *[most_pieces]Piece) []const Piece {
    var count: usize = 0;
    var i: usize = 0;
    while (i < text.len and text[i] == ' ') i += 1;
    var first = i;
    while (i < text.len and count < out.len) {
        i += 1;
        if (i < text.len and text[i] != ' ' and !breaksBetween(text[i - 1], text[i])) continue;
        out[count] = .{ .first = first, .last = i };
        count += 1;
        while (i < text.len and text[i] == ' ') i += 1;
        first = i;
    }
    return out[0..count];
}

/// Whether a line may end after `before` where `after` follows it directly.
fn breaksBetween(before: Codepoint, after: Codepoint) bool {
    // HY: after a hyphen, which stays at the end of its line.
    if (before == '-' or before == 0x2010) return true;
    // ID, H2, H3: between two ideographs, kana or hangul syllables, but
    // not before one that may not start a line.
    return codepoints_zig.isSquare(before) and codepoints_zig.isSquare(after) and !startsNoLine(after);
}

/// Classes NS and CJ: small kana, the prolonged sound mark and the
/// iteration marks.
fn startsNoLine(codepoint: Codepoint) bool {
    return switch (codepoint) {
        0x3041, 0x3043, 0x3045, 0x3047, 0x3049, 0x3063, 0x3083, 0x3085, 0x3087, 0x308E, 0x3095, 0x3096 => true,
        0x30A1, 0x30A3, 0x30A5, 0x30A7, 0x30A9, 0x30C3, 0x30E3, 0x30E5, 0x30E7, 0x30EE, 0x30F5, 0x30F6 => true,
        0x309D, 0x309E, 0x30FC, 0x30FD, 0x30FE => true,
        else => false,
    };
}

/// Sets pieces of the given `widths` in `lines` lines so that the widest
/// line is as narrow as it can be; of the ways to do that, the one whose
/// lines are most nearly equal (the least sum of squared widths); and of
/// those, the one that breaks latest, which leaves the last line shortest.
/// `space_after[i]` is the width of the space between piece `i` and the
/// next where they share a line. Returns, for each line, the index one
/// past its last piece. `lines` is from 1 to the number of pieces.
pub fn balance(widths: []const f64, space_after: []const f64, lines: usize, ends: *[most_lines]usize) []const usize {
    const count = widths.len;
    std.debug.assert(lines >= 1 and lines <= count and lines <= most_lines and count <= most_pieces);

    // The width of everything before each piece, spaces included.
    var before: [most_pieces + 1]f64 = undefined;
    before[0] = 0;
    for (widths, space_after, 0..) |width, space, i| before[i + 1] = before[i] + width + space;

    const Cost = struct {
        widest: f64 = std.math.inf(f64),
        squares: f64 = std.math.inf(f64),

        fn noMoreThan(a: @This(), b: @This()) bool {
            return a.widest < b.widest or (a.widest == b.widest and a.squares <= b.squares);
        }
    };
    // best[l][i]: the first i pieces in l + 1 lines; start[l][i]: the
    // first piece of the last of those lines.
    var best: [most_lines][most_pieces + 1]Cost = @splat(@splat(.{}));
    var start: [most_lines][most_pieces + 1]usize = undefined;
    for (0..lines) |line| {
        for (line + 1..count + 1) |end| {
            for (line..end) |from| {
                if (line == 0 and from != 0) break;
                const earlier: Cost = if (line == 0) .{ .widest = 0, .squares = 0 } else best[line - 1][from];
                const width = before[end] - before[from] - space_after[end - 1];
                const cost: Cost = .{ .widest = @max(earlier.widest, width), .squares = earlier.squares + width * width };
                if (cost.noMoreThan(best[line][end])) {
                    best[line][end] = cost;
                    start[line][end] = from;
                }
            }
        }
    }

    var end = count;
    for (0..lines) |back| {
        const line = lines - 1 - back;
        ends[line] = end;
        end = start[line][end];
    }
    return ends[0..lines];
}

const testing = std.testing;

fn expectPieces(expected: []const []const u8, name: []const u8) !void {
    var buffer: [codepoints_zig.longest]Codepoint = undefined;
    const text = codepoints_zig.spell(&buffer, name, false);
    var piece_buffer: [most_pieces]Piece = undefined;
    const found = pieces(text, &piece_buffer);
    try testing.expectEqual(expected.len, found.len);
    for (expected, found) |want, piece| {
        var encoded: [4 * codepoints_zig.longest]u8 = undefined;
        var length: usize = 0;
        for (text[piece.first..piece.last]) |codepoint| length += try std.unicode.utf8Encode(codepoint, encoded[length..]);
        try testing.expectEqualStrings(want, encoded[0..length]);
    }
}

test "a name breaks at its spaces, which are not written at a line's end" {
    try expectPieces(&.{ "UNITED", "ARAB", "EMIRATES" }, "UNITED ARAB EMIRATES");
    try expectPieces(&.{ "الإمارات", "العربية", "المتحدة" }, "الإمارات العربية المتحدة");
    try expectPieces(&.{ "A", "B" }, "  A   B ");
    try expectPieces(&.{"FRANCE"}, "FRANCE");
    try expectPieces(&.{}, "");
}

test "a hyphen ends a piece and stays with it" {
    try expectPieces(&.{ "GUINEA-", "BISSAU" }, "GUINEA-BISSAU");
    try expectPieces(&.{ "WALLIS-", "ET-", "FUTUNA" }, "WALLIS-ET-FUTUNA");
}

test "ideographs, kana and hangul break between any two, except before a small kana" {
    try expectPieces(&.{ "中", "华", "人", "民" }, "中华人民");
    try expectPieces(&.{ "대", "한", "민", "국" }, "대한민국");
    try expectPieces(&.{ "ニ", "ッ", "ポ", "ン" }, "ニ ッ ポ ン");
    try expectPieces(&.{ "ニッ", "ポ", "ン" }, "ニッポン");
}

test "Thai and Lao, which take a dictionary to break, are one piece" {
    try expectPieces(&.{"ประเทศไทย"}, "ประเทศไทย");
    try expectPieces(&.{"ປະເທດລາວ"}, "ປະເທດລາວ");
}

test "the balanced breaks leave the widest line as narrow as it can be" {
    var ends: [most_lines]usize = undefined;
    // UNITED ARAB | EMIRATES, not UNITED | ARAB EMIRATES.
    try testing.expectEqualSlices(usize, &.{ 2, 3 }, balance(&.{ 6, 4, 8 }, &.{ 1, 1, 0 }, 2, &ends));
    try testing.expectEqualSlices(usize, &.{3}, balance(&.{ 6, 4, 8 }, &.{ 1, 1, 0 }, 1, &ends));
    try testing.expectEqualSlices(usize, &.{ 1, 2, 3 }, balance(&.{ 6, 4, 8 }, &.{ 1, 1, 0 }, 3, &ends));
    // Eleven hangul syllables in two lines: six and five.
    const squares: [11]f64 = @splat(1);
    const no_spaces: [11]f64 = @splat(0);
    try testing.expectEqualSlices(usize, &.{ 6, 11 }, balance(&squares, &no_spaces, 2, &ends));
    try testing.expectEqualSlices(usize, &.{ 4, 8, 11 }, balance(&squares, &no_spaces, 3, &ends));
}
