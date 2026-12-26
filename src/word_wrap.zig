//! Greedy (first-fit) line breaking.
//!
//! Break opportunities are U+0020 only: no UAX #14 line-breaking classes,
//! no hyphenation. An unbreakable run wider than the measure (a web
//! address in a narrow window) is split at a code point boundary, not a
//! grapheme cluster boundary; the texts this is used on have no combining
//! sequences in such runs.
//!
//! Generic over the measurer (anything with `measure([]const u8) f32`) so
//! that the tests need no font: `text.Font` in the app, a code point
//! counter here.

const std = @import("std");

/// Iterator over the rows of `text`, one paragraph of UTF-8 without line
/// breaks. Each row is a slice of `text`, so its offset can be recovered
/// by pointer arithmetic, and has no space at either end.
pub fn rows(text: []const u8, width: f32, measurer: anytype) Rows(@TypeOf(measurer)) {
    return .{ .text = text, .width = width, .measurer = measurer };
}

pub fn Rows(comptime Measurer: type) type {
    return struct {
        text: []const u8,
        width: f32,
        measurer: Measurer,
        /// Byte offset the next row is searched from.
        at: usize = 0,

        pub fn next(it: *@This()) ?[]const u8 {
            const text = it.text;
            while (it.at < text.len and text[it.at] == ' ') it.at += 1;
            if (it.at == text.len) return null;
            const start = it.at;

            // First fit: extend by whole words while the row is within the measure.
            var end = start;
            while (end < text.len) {
                var word_end = end;
                while (word_end < text.len and text[word_end] == ' ') word_end += 1;
                while (word_end < text.len and text[word_end] != ' ') word_end += 1;
                if (it.measurer.measure(text[start..word_end]) > it.width) break;
                end = word_end;
            }

            // The first word alone overflows: split it, taking at least
            // one code point so that the iterator always advances.
            if (end == start) {
                end = start + codepointLength(text[start..]);
                while (end < text.len and text[end] != ' ') {
                    const longer = end + codepointLength(text[end..]);
                    if (it.measurer.measure(text[start..longer]) > it.width) break;
                    end = longer;
                }
            }

            it.at = end;
            return text[start..end];
        }
    };
}

/// Byte length of the code point `text` starts with.
fn codepointLength(text: []const u8) usize {
    const length = std.unicode.utf8ByteSequenceLength(text[0]) catch 1;
    return @min(length, text.len);
}

// ---------------------------------------------------------------------------
// Tests

/// Every code point has an advance of 1.
const CountingMeasurer = struct {
    fn measure(_: CountingMeasurer, text: []const u8) f32 {
        return @floatFromInt(std.unicode.utf8CountCodepoints(text) catch text.len);
    }
};

fn expectRows(text: []const u8, width: f32, expected: []const []const u8) !void {
    var it = rows(text, width, CountingMeasurer{});
    for (expected) |row| try std.testing.expectEqualStrings(row, it.next() orelse return error.TooFewRows);
    try std.testing.expectEqual(null, it.next());
}

test "text within the measure is one row" {
    try expectRows("made with care", 14, &.{"made with care"});
    try expectRows("made with care", 100, &.{"made with care"});
}

test "first fit: each row takes as many words as fit" {
    try expectRows("the quick brown fox jumps", 10, &.{ "the quick", "brown fox", "jumps" });
    try expectRows("the quick brown fox jumps", 15, &.{ "the quick brown", "fox jumps" });
}

test "spaces at a break and at either end are dropped" {
    try expectRows("  one   two  ", 3, &.{ "one", "two" });
    try expectRows("one   two", 9, &.{"one   two"});
}

test "an empty text has no rows" {
    try expectRows("", 10, &.{});
    try expectRows("   ", 10, &.{});
}

test "an unbreakable run wider than the measure is split" {
    try expectRows("see https://example.org/a/long/address now", 12, &.{ "see", "https://exam", "ple.org/a/lo", "ng/address", "now" });
}

test "a split falls on a code point boundary" {
    // Six two-byte code points.
    try expectRows("\u{416}\u{416}\u{416}\u{416}\u{416}\u{416}", 4, &.{ "\u{416}\u{416}\u{416}\u{416}", "\u{416}\u{416}" });
}

test "a zero measure still terminates, one code point a row" {
    try expectRows("ab c", 0, &.{ "a", "b", "c" });
}
