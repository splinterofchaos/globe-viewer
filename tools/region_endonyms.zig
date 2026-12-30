//! Endonyms of the states and provinces: Wikidata's label for each region
//! in the language its country's endonym is in, keyed by the region's
//! Wikidata item. `zig build bake` stores them in assets/regions.bin beside
//! the English names, in the fields the countries' endonyms have in the
//! world files (`wf.Feature.endonym`), so the one "Endonyms" setting shows
//! both.
//!
//! The labels are static_assets/wikidata/region_endonyms.tsv, which
//! tools/fetch_region_endonyms.py writes; the rule for the language is at
//! the top of that script, and is the countries' (tools/endonyms.zig). A
//! line of the file is
//!
//!     <Wikidata item> TAB <Wikimedia language code> TAB <label>
//!
//! in UTF-8, in logical order. A region is joined to its line by the item
//! Natural Earth gives it (`wikidataid`), never by its name.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Label = struct {
    /// The Wikimedia language code the label is under ("de", "zh-hans").
    language: []const u8,
    name: []const u8,
};

/// The labels by Wikidata item ("Q980").
pub const Labels = std.StringHashMapUnmanaged(Label);

/// Reads the file. The labels point into `tsv`.
pub fn parse(arena: Allocator, tsv: []const u8) !Labels {
    var labels: Labels = .empty;
    var lines = std.mem.tokenizeAny(u8, tsv, "\r\n");
    while (lines.next()) |line| {
        var fields = std.mem.splitScalar(u8, line, '\t');
        const item = fields.next().?;
        const language = fields.next() orelse return error.EndonymLineTooShort;
        const name = fields.next() orelse return error.EndonymLineTooShort;
        if (fields.next() != null) return error.EndonymLineTooLong;
        if (item.len < 2 or item[0] != 'Q' or language.len == 0 or name.len == 0) return error.EndonymLineMalformed;
        if (!std.unicode.utf8ValidateSlice(name)) return error.EndonymNotUtf8;
        const entry = try labels.getOrPut(arena, item);
        if (entry.found_existing) return error.EndonymGivenTwice;
        entry.value_ptr.* = .{ .language = language, .name = name };
    }
    return labels;
}

/// The endonym of the region with the Wikidata item `item` (empty for a
/// region without one) and the English name `english`. Null if the file
/// has no label for it, or the label is the English name: then there is
/// nothing to show in its place, as for a country the table leaves out.
pub fn of(labels: Labels, item: []const u8, english: []const u8) ?Label {
    const label = labels.get(item) orelse return null;
    return if (std.mem.eql(u8, label.name, english)) null else label;
}

/// Whether the language's alphabet has a dotted and a dotless i, each with
/// a capital of its own: i and İ, ı and I. `language` is a Wikimedia
/// language code; a variant counts as its language.
pub fn hasDottedCapitalI(language: []const u8) bool {
    const base = language[0 .. std.mem.indexOfScalar(u8, language, '-') orelse language.len];
    for ([_][]const u8{ "tr", "az" }) |dotted| {
        if (std.mem.eql(u8, base, dotted)) return true;
    }
    return false;
}

/// The label in capitals, where the default uppercase mapping would get
/// them wrong: an i of Turkish or Azerbaijani, which maps to İ, not I
/// ("Kırklareli", "KIRKLARELİ"). Empty where the default is right, which
/// the app then applies itself. `capital` is the default mapping of one
/// code point (the app's `codepoints.capital`).
pub fn capitals(arena: Allocator, label: Label, capital: *const fn (u21) u21) ![]const u8 {
    if (!hasDottedCapitalI(label.language) or std.mem.indexOfScalar(u8, label.name, 'i') == null) return "";
    var out: std.ArrayList(u8) = .empty;
    var codepoints = (try std.unicode.Utf8View.init(label.name)).iterator();
    while (codepoints.nextCodepoint()) |codepoint| {
        var encoded: [4]u8 = undefined;
        const length = try std.unicode.utf8Encode(if (codepoint == 'i') 0x130 else capital(codepoint), &encoded);
        try out.appendSlice(arena, encoded[0..length]);
    }
    return out.items;
}

const testing = std.testing;

test "the file's lines become labels by item" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const labels = try parse(arena.allocator(), "Q980\tde\tBayern\nQ1234\tzh-hans\t河北省\r\nQ13917\tfr\tBretagne\n");
    try testing.expectEqual(3, labels.count());
    try testing.expectEqualStrings("Bayern", labels.get("Q980").?.name);
    try testing.expectEqualStrings("zh-hans", labels.get("Q1234").?.language);
    try testing.expectEqualStrings("河北省", labels.get("Q1234").?.name);
    try testing.expect(labels.get("Q98") == null);
}

test "a malformed line is an error, not a region without an endonym" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try testing.expectError(error.EndonymLineTooShort, parse(arena.allocator(), "Q980\tBayern\n"));
    try testing.expectError(error.EndonymLineTooLong, parse(arena.allocator(), "Q980\tde\tBayern\tBavaria\n"));
    try testing.expectError(error.EndonymLineMalformed, parse(arena.allocator(), "980\tde\tBayern\n"));
    try testing.expectError(error.EndonymLineMalformed, parse(arena.allocator(), "Q980\tde\t\n"));
    try testing.expectError(error.EndonymNotUtf8, parse(arena.allocator(), "Q980\tde\tBay\xffern\n"));
    try testing.expectError(error.EndonymGivenTwice, parse(arena.allocator(), "Q980\tde\tBayern\nQ980\tde\tBaiern\n"));
}

test "a region has an endonym only if its item has a label that is not its English name" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const labels = try parse(arena.allocator(), "Q980\tde\tBayern\nQ64\tde\tBerlin\n");
    try testing.expectEqualStrings("Bayern", of(labels, "Q980", "Bavaria").?.name);
    try testing.expect(of(labels, "Q64", "Berlin") == null);
    try testing.expect(of(labels, "Q1055", "Hamburg") == null);
    // A region without an item is not joined to anything.
    try testing.expect(of(labels, "", "Bavaria") == null);
}

fn asciiCapital(codepoint: u21) u21 {
    return if (codepoint < 0x80) std.ascii.toUpper(@intCast(codepoint)) else codepoint;
}

test "capitals are ready made only for an i of Turkish and Azerbaijani" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("\u{130}ZM\u{130}R", try capitals(a, .{ .language = "tr", .name = "\u{130}zmir" }, asciiCapital));
    try testing.expectEqualStrings("\u{15e}\u{130}RVAN", try capitals(a, .{ .language = "az", .name = "\u{15e}irvan" }, asciiCapital));
    try testing.expectEqualStrings("S\u{130}L\u{130}STRA", try capitals(a, .{ .language = "tr-cy", .name = "Silistra" }, asciiCapital));
    // No i: the default mapping is right (ı to I).
    try testing.expectEqualStrings("", try capitals(a, .{ .language = "tr", .name = "A\u{11f}r\u{131}" }, asciiCapital));
    // Not a language with a dotted capital.
    try testing.expectEqualStrings("", try capitals(a, .{ .language = "de", .name = "Thüringen" }, asciiCapital));
    try testing.expectEqualStrings("", try capitals(a, .{ .language = "tru", .name = "Midyat" }, asciiCapital));
}
