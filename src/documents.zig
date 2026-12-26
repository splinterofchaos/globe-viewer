//! The documents shown by the "Sources and licences" dialogue (sources.zig),
//! embedded with `@embedFile` through the anonymous imports that
//! `addDocuments` in build.zig sets up. Embedding them is what satisfies the
//! binary-redistribution clauses: the notices cannot be separated from the
//! executable.

const std = @import("std");
const markdown = @import("markdown.zig");

/// The dialogue's title. A test below holds SOURCES.md's level-1 heading to it.
pub const title = "Sources and licences";

pub const sources = @embedFile("SOURCES.md");

pub const LicenceText = struct {
    /// The software the licence covers.
    of: []const u8,
    /// Repository path of the file `text` is embedded from.
    file: []const u8,
    text: []const u8,
};

/// Licence texts reproduced verbatim. The provenance of each file is in
/// SOURCES.md under "Licence texts".
pub const licence_texts = [_]LicenceText{
    .{ .of = "HarfBuzz", .file = "third_party/harfbuzz/COPYING", .text = @embedFile("licence_harfbuzz") },
    .{ .of = "Zig and its standard library", .file = "licences/zig.txt", .text = @embedFile("licence_zig") },
    .{ .of = "mingw-w64 runtime", .file = "licences/mingw-w64.txt", .text = @embedFile("licence_mingw_w64") },
    .{ .of = "sokol", .file = "licences/sokol.txt", .text = @embedFile("licence_sokol") },
    .{ .of = "sokol-zig", .file = "licences/sokol-zig.txt", .text = @embedFile("licence_sokol_zig") },
    .{ .of = "stb_truetype and stb_image", .file = "licences/stb.txt", .text = @embedFile("licence_stb") },
    .{ .of = "utf8proc and its Unicode data", .file = "licences/utf8proc.md", .text = @embedFile("licence_utf8proc") },
    .{ .of = "CDT", .file = "third_party/CDT/LICENSE", .text = @embedFile("licence_cdt") },
    .{ .of = "CDT's geometric predicates", .file = "licences/cdt-predicates.txt", .text = @embedFile("licence_cdt_predicates") },
    .{ .of = "Noto fonts", .file = "assets/fonts/OFL.txt", .text = @embedFile("licence_fonts") },
};

// ---------------------------------------------------------------------------
// Tests

const testing = std.testing;

test "SOURCES.md stays within the Markdown subset" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const blocks = try markdown.parse(arena.allocator(), sources);

    try testing.expect(blocks.len > 0);
    try testing.expectEqual(markdown.Block.Kind{ .heading = 1 }, blocks[0].kind);
    try testing.expectEqualStrings(title, blocks[0].text);

    for (blocks) |block| {
        try testing.expect(block.text.len > 0);
        try testing.expect(std.unicode.utf8ValidateSlice(block.text));
        for (block.spans) |span| {
            const text = block.text[span.start..span.end];
            switch (span.style) {
                .link => try testing.expect(std.mem.startsWith(u8, text, markdown.link_prefix)),
                .code => {},
                // Markup characters surviving outside a code span mean
                // syntax the parser does not support: an inline
                // `[text](address)` link, a table, an unbalanced delimiter.
                .plain, .strong, .emphasis => if (std.mem.indexOfAny(u8, text, "*`<>[]|\\")) |at| {
                    std.debug.print("unparsed markup: {s}\n", .{text[at..@min(at + 60, text.len)]});
                    return error.UnparsedMarkup;
                },
            }
        }
    }
}

test "SOURCES.md names every embedded licence file" {
    for (licence_texts) |licence| {
        try testing.expect(licence.text.len > 200);
        if (std.mem.indexOf(u8, sources, licence.file) == null) {
            std.debug.print("not named in SOURCES.md: {s}\n", .{licence.file});
            return error.LicenceFileNotNamed;
        }
    }
}
