//! Parser for the CommonMark subset SOURCES.md is written in, so that the
//! app can render that file itself (sources.zig).
//!
//! Block level:
//!   ATX headings, levels 1 to 3
//!   paragraphs (soft line breaks become spaces)
//!   bullet lists with the `-` marker, one level, lazy continuation lines
//!   fenced code blocks (``` fences, info string ignored)
//! Inline:
//!   **strong**, *emphasis*, `code span`, <https://autolink>
//!
//! Not supported: nesting of inline styles, `_` delimiters, ordered lists,
//! nested lists, block quotes, tables, images, inline and reference links,
//! backslash escapes, entities, hard line breaks, HTML. An unmatched
//! delimiter is literal text, as in CommonMark. Within the subset the
//! output agrees with a CommonMark renderer, which is what lets one file
//! serve both the repository and the dialogue; a test in documents.zig
//! holds SOURCES.md to it.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Block = struct {
    kind: Kind,
    /// The text with delimiters removed and soft line breaks replaced by
    /// spaces. A verbatim block keeps its line breaks.
    text: []const u8,
    /// Byte ranges of `text` in order, contiguous and covering all of it.
    /// Empty for a verbatim block.
    spans: []const Span = &.{},

    pub const Kind = union(enum) {
        /// The ATX level, 1 to 3.
        heading: u8,
        paragraph,
        /// One list item.
        bullet,
        /// The content of a fenced code block.
        verbatim,
    };
};

pub const Span = struct {
    start: usize,
    end: usize,
    style: Style,
};

pub const Style = enum {
    plain,
    strong,
    emphasis,
    code,
    /// An autolink: the span's text is the address, and begins with `link_prefix`.
    link,
};

/// The only URI scheme accepted in an autolink. Anything else stays
/// literal text, so no other scheme can reach `ShellExecuteW` (main.zig).
pub const link_prefix = "https://";

/// Everything returned is allocated from `arena`.
pub fn parse(arena: Allocator, source: []const u8) ![]const Block {
    var blocks: std.ArrayList(Block) = .empty;
    // The open paragraph or list item: its lines joined, inline markup not yet parsed.
    var gathered: std.ArrayList(u8) = .empty;
    var gathered_kind: Block.Kind = .paragraph;

    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |line_with_ending| {
        const line = std.mem.trimEnd(u8, line_with_ending, "\r");
        const content = std.mem.trim(u8, line, " \t");

        const heading = headingLevel(content);
        const fence = std.mem.startsWith(u8, content, "```");
        const bullet = std.mem.startsWith(u8, content, "- ");
        if (content.len == 0 or heading != null or fence or bullet) {
            // Any of these closes the open block.
            if (gathered.items.len > 0) {
                try blocks.append(arena, try inlineBlock(arena, gathered_kind, gathered.items));
                gathered.clearRetainingCapacity();
            }
        }

        if (content.len == 0) continue;
        if (heading) |level| {
            try blocks.append(arena, try inlineBlock(arena, .{ .heading = level }, content[level + 1 ..]));
        } else if (fence) {
            const start = lines.index orelse source.len;
            var end = start;
            while (lines.next()) |fenced| {
                if (std.mem.startsWith(u8, std.mem.trim(u8, fenced, " \t\r"), "```")) break;
                end = lines.index orelse source.len;
            }
            try blocks.append(arena, .{ .kind = .verbatim, .text = std.mem.trimEnd(u8, source[start..end], "\r\n") });
        } else {
            if (gathered.items.len == 0) {
                gathered_kind = if (bullet) .bullet else .paragraph;
            } else {
                try gathered.append(arena, ' ');
            }
            try gathered.appendSlice(arena, if (bullet) std.mem.trimStart(u8, content[2..], " ") else content);
        }
    }
    if (gathered.items.len > 0) try blocks.append(arena, try inlineBlock(arena, gathered_kind, gathered.items));
    return blocks.toOwnedSlice(arena);
}

/// The level of an ATX heading line, or null if the line is not one.
fn headingLevel(line: []const u8) ?u8 {
    var level: u8 = 0;
    while (level < line.len and line[level] == '#') level += 1;
    if (level < 1 or level > 3) return null;
    if (level >= line.len or line[level] != ' ') return null;
    return level;
}

/// Inline delimiters, `**` before `*` so that the longer one is matched first.
const delimiters = [_]struct { open: []const u8, close: []const u8, style: Style }{
    .{ .open = "**", .close = "**", .style = .strong },
    .{ .open = "*", .close = "*", .style = .emphasis },
    .{ .open = "`", .close = "`", .style = .code },
    .{ .open = "<", .close = ">", .style = .link },
};

/// Parses the inline markup of one block's text.
fn inlineBlock(arena: Allocator, kind: Block.Kind, markup: []const u8) !Block {
    var text: std.ArrayList(u8) = .empty;
    var spans: std.ArrayList(Span) = .empty;
    // Start of the plain text not yet closed off as a span.
    var plain_from: usize = 0;

    var at: usize = 0;
    scan: while (at < markup.len) {
        for (delimiters) |delimiter| {
            const inside = delimitedRun(markup[at..], delimiter.open, delimiter.close, delimiter.style) orelse continue;
            if (text.items.len > plain_from) try spans.append(arena, .{ .start = plain_from, .end = text.items.len, .style = .plain });
            try spans.append(arena, .{ .start = text.items.len, .end = text.items.len + inside.len, .style = delimiter.style });
            try text.appendSlice(arena, inside);
            plain_from = text.items.len;
            at += delimiter.open.len + inside.len + delimiter.close.len;
            continue :scan;
        }
        try text.append(arena, markup[at]);
        at += 1;
    }
    if (text.items.len > plain_from) try spans.append(arena, .{ .start = plain_from, .end = text.items.len, .style = .plain });
    return .{ .kind = kind, .text = try text.toOwnedSlice(arena), .spans = try spans.toOwnedSlice(arena) };
}

/// The text between `open` and `close` if `markup` starts with such a run.
fn delimitedRun(markup: []const u8, open: []const u8, close: []const u8, style: Style) ?[]const u8 {
    if (!std.mem.startsWith(u8, markup, open)) return null;
    const rest = markup[open.len..];
    const length = std.mem.indexOf(u8, rest, close) orelse return null;
    const inside = rest[0..length];
    if (inside.len == 0) return null;
    switch (style) {
        // CommonMark autolinks contain no spaces or `<`.
        .link => if (!std.mem.startsWith(u8, inside, link_prefix) or inside.len == link_prefix.len or std.mem.indexOfAny(u8, inside, " <") != null) return null,
        // A reduced form of CommonMark's flanking rule: the delimiters
        // must touch the text they enclose, so "2 * 3 * 4" stays literal.
        .strong, .emphasis => if (inside[0] == ' ' or inside[inside.len - 1] == ' ') return null,
        .code, .plain => {},
    }
    return inside;
}

// ---------------------------------------------------------------------------
// Tests

const testing = std.testing;

fn expectSpan(block: Block, index: usize, style: Style, text: []const u8) !void {
    const span = block.spans[index];
    try testing.expectEqual(style, span.style);
    try testing.expectEqualStrings(text, block.text[span.start..span.end]);
}

test "headings, paragraphs and bullets" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const blocks = try parse(arena.allocator(), 
        \\# Title
        \\
        \\First line of a paragraph
        \\and its second line.
        \\
        \\## Section
        \\### Subsection
        \\- A bullet
        \\  that goes on.
        \\- Another.
        \\
        \\A last paragraph.
    );

    try testing.expectEqual(7, blocks.len);
    try testing.expectEqual(Block.Kind{ .heading = 1 }, blocks[0].kind);
    try testing.expectEqualStrings("Title", blocks[0].text);
    try testing.expectEqual(Block.Kind.paragraph, blocks[1].kind);
    try testing.expectEqualStrings("First line of a paragraph and its second line.", blocks[1].text);
    try testing.expectEqual(Block.Kind{ .heading = 2 }, blocks[2].kind);
    try testing.expectEqual(Block.Kind{ .heading = 3 }, blocks[3].kind);
    try testing.expectEqualStrings("Subsection", blocks[3].text);
    try testing.expectEqual(Block.Kind.bullet, blocks[4].kind);
    try testing.expectEqualStrings("A bullet that goes on.", blocks[4].text);
    try testing.expectEqual(Block.Kind.bullet, blocks[5].kind);
    try testing.expectEqualStrings("Another.", blocks[5].text);
    try testing.expectEqualStrings("A last paragraph.", blocks[6].text);
}

test "a bullet interrupts a paragraph; CRLF line endings" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const blocks = try parse(arena.allocator(), "Three things:\r\n- one\r\n- two\r\n");
    try testing.expectEqual(3, blocks.len);
    try testing.expectEqualStrings("Three things:", blocks[0].text);
    try testing.expectEqualStrings("two", blocks[2].text);
}

test "inline styles become spans and lose their delimiters" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const blocks = try parse(arena.allocator(), "Uses **CDT**, *gladly*, in `tools/bake.zig`: <https://example.org/a_b>.");
    const block = blocks[0];

    try testing.expectEqualStrings("Uses CDT, gladly, in tools/bake.zig: https://example.org/a_b.", block.text);
    try testing.expectEqual(9, block.spans.len);
    try expectSpan(block, 0, .plain, "Uses ");
    try expectSpan(block, 1, .strong, "CDT");
    try expectSpan(block, 2, .plain, ", ");
    try expectSpan(block, 3, .emphasis, "gladly");
    try expectSpan(block, 5, .code, "tools/bake.zig");
    try expectSpan(block, 7, .link, "https://example.org/a_b");
    try expectSpan(block, 8, .plain, ".");
    // Contiguous cover.
    var covered: usize = 0;
    for (block.spans) |span| {
        try testing.expectEqual(covered, span.start);
        covered = span.end;
    }
    try testing.expectEqual(block.text.len, covered);
}

test "a code span is not parsed further" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const blocks = try parse(arena.allocator(), "The pattern `*_{s}.bin` and `<x>`.");
    try testing.expectEqualStrings("The pattern *_{s}.bin and <x>.", blocks[0].text);
    try expectSpan(blocks[0], 1, .code, "*_{s}.bin");
}

test "unmatched delimiters are literal" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const blocks = try parse(arena.allocator(), "2 * 3 * 4, a < b, *unfinished, <http://plain.example>, <https://two words>");
    const block = blocks[0];
    try testing.expectEqualStrings("2 * 3 * 4, a < b, *unfinished, <http://plain.example>, <https://two words>", block.text);
    try testing.expectEqual(1, block.spans.len);
    try testing.expectEqual(Style.plain, block.spans[0].style);
}

test "only https autolinks become links" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const blocks = try parse(arena.allocator(), "<https://example.org> <file:///C:/x> <javascript:run()> <https://>");
    var links: usize = 0;
    for (blocks[0].spans) |span| {
        if (span.style == .link) links += 1;
    }
    try testing.expectEqual(1, links);
    try expectSpan(blocks[0], 0, .link, "https://example.org");
}

test "a fenced code block is verbatim" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const blocks = try parse(arena.allocator(), 
        \\Before.
        \\```
        \\  1. Indented, with *asterisks*
        \\
        \\# not a heading
        \\```
        \\After.
    );
    try testing.expectEqual(3, blocks.len);
    try testing.expectEqual(Block.Kind.verbatim, blocks[1].kind);
    try testing.expectEqualStrings("  1. Indented, with *asterisks*\n\n# not a heading", blocks[1].text);
    try testing.expectEqual(0, blocks[1].spans.len);
    try testing.expectEqualStrings("After.", blocks[2].text);
}

test "inline styles in a heading" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const blocks = try parse(arena.allocator(), "### The `label` program");
    try testing.expectEqualStrings("The label program", blocks[0].text);
    try expectSpan(blocks[0], 1, .code, "label");
}
