//! The "Sources and licences" dialogue: SOURCES.md and the embedded licence
//! texts (documents.zig) in a modal panel over the globe.
//!
//! Layout: a title bar with a close button, a table of contents with one
//! entry per level-2 heading of the document, and the chosen section as a
//! scrolling page. The text before the first level-2 heading is the first
//! page. The licence texts are appended to the last section's page as
//! verbatim blocks.
//!
//! Immediate mode, like the menu, with the menu's font, colours and
//! scrollbar (ui.zig). Line breaking is cached per page and width, and only
//! rows inside the clip rectangle are drawn.
//!
//! How the Markdown subset (markdown.zig) is rendered: the menu font has one
//! face at one size, so headings, strong, emphasis and code spans differ in
//! colour only. An autolink is drawn as its address. A click on one returns
//! the address from `frame`; opening it is left to the caller.

const std = @import("std");
const canvas_zig = @import("canvas.zig");
const ui = @import("ui.zig");
const style = @import("style.zig");
const markdown = @import("markdown.zig");
const documents = @import("documents.zig");
const word_wrap = @import("word_wrap.zig");
const Allocator = std.mem.Allocator;
const Canvas = canvas_zig.Canvas;
const Rect = canvas_zig.Rect;
const Point = canvas_zig.Point;
const Block = markdown.Block;

// Sizes, in logical pixels.
const window_margin = 24;
const max_width = 1100;
const max_height = 920;
const title_height = 54;
const close_size = 34;
/// The table of contents, unless that is more than `contents_share` of the panel.
const contents_width = 290;
const contents_share = 0.34;
const padding = 22;
const row_height = 26;
const entry_row_height = 23;
const entry_padding = 9;
const bullet_indent = 20;
/// Vertical space before a block, by what the block is.
const gap_before_heading = 24;
const gap_before_block = 12;
const gap_between_bullets = 6;
/// Space taken by the rule under a level-1 or level-2 heading.
const rule_space = 12;

/// The contents entry of the text before the first level-2 heading.
const first_page_title = "Introduction";

const Page = struct {
    /// Its entry in the table of contents.
    title: []const u8,
    blocks: []const Block,
};

/// One line of the page as broken for the current width.
const Row = struct {
    /// Top of the row and its left edge, in pixels from the page's origin.
    y: f32,
    x: f32,
    /// A slice of `block.text`, so `block.spans` can be mapped onto it.
    text: []const u8,
    block: *const Block,
    /// First row of a list item: the bullet is drawn in the indent.
    bullet: bool = false,
    /// Last row of a level-1 or level-2 heading: a rule is drawn under it.
    rule: bool = false,
};

/// What the row cache was computed for.
const LaidOut = struct { page: usize, width: f32 };

pub const Key = enum { up, down, page_up, page_down, home, end };

pub const Sources = struct {
    gpa: Allocator,
    pages: []const Page,
    open: bool = false,
    page: usize = 0,

    contents_scroll: ui.Scroll = .{},
    page_scroll: ui.Scroll = .{},
    /// The scrollbar thumb the mouse button is holding, if any.
    held: ui.Held = null,
    /// The pointer is on a link this frame; the app shows a hand cursor.
    over_link: bool = false,

    /// The current page broken into rows, and what it was broken for.
    rows: std.ArrayList(Row) = .empty,
    laid_out: ?LaidOut = null,
    page_height: f32 = 0,
    /// The page pane's height and one row's, in pixels, as of the last
    /// frame: the units `press` scrolls by.
    view_height: f32 = 0,
    row_pixels: f32 = row_height,

    /// Parses the embedded documents into pages, allocated from `arena`.
    /// `gpa` is kept for the row cache. `with_assets` is Markdown that
    /// came with the assets instead (the flags' credits), or null: each
    /// level-2 section of it is a page too.
    pub fn init(gpa: Allocator, arena: Allocator, with_assets: ?[]const u8) !Sources {
        const blocks = try markdown.parse(arena, documents.sources);
        var pages: std.ArrayList(Page) = .empty;
        var start: usize = 0;
        for (blocks, 0..) |block, i| {
            const starts_page = i > 0 and std.meta.eql(block.kind, .{ .heading = 2 });
            if (!starts_page) continue;
            try pages.append(arena, pageOf(blocks[start..i], pages.items.len == 0));
            start = i;
        }

        // Those pages go before the last, which the licence texts follow.
        const last_is_first = pages.items.len == 0;
        if (with_assets) |text| {
            const more = try markdown.parse(arena, text);
            var from: usize = 0;
            for (more, 0..) |block, i| {
                if (i == 0 or !std.meta.eql(block.kind, .{ .heading = 2 })) continue;
                try pages.append(arena, pageOf(more[from..i], false));
                from = i;
            }
            if (more.len > 0) try pages.append(arena, pageOf(more[from..], false));
        }

        // The last section, followed by each licence text under a level-3
        // heading naming what it covers and the file it is a copy of.
        var last: std.ArrayList(Block) = .empty;
        try last.appendSlice(arena, blocks[start..]);
        for (documents.licence_texts) |licence| {
            const heading = try std.fmt.allocPrint(arena, "### {s}\n\n`{s}`\n", .{ licence.of, licence.file });
            try last.appendSlice(arena, try markdown.parse(arena, heading));
            try last.append(arena, .{ .kind = .verbatim, .text = std.mem.trim(u8, licence.text, "\r\n") });
        }
        try pages.append(arena, pageOf(try last.toOwnedSlice(arena), last_is_first));

        return .{ .gpa = gpa, .pages = try pages.toOwnedSlice(arena) };
    }

    fn pageOf(blocks: []const Block, is_first: bool) Page {
        return .{ .title = if (is_first) first_page_title else blocks[0].text, .blocks = blocks };
    }

    /// Keyboard scrolling of the page.
    pub fn press(sources: *Sources, key: Key) void {
        const scroll = &sources.page_scroll;
        switch (key) {
            .up => scroll.target -= sources.row_pixels * 2,
            .down => scroll.target += sources.row_pixels * 2,
            .page_up => scroll.target -= sources.view_height - sources.row_pixels,
            .page_down => scroll.target += sources.view_height - sources.row_pixels,
            .home => scroll.target = 0,
            // `Scroll.frame` clamps it to the page's end.
            .end => scroll.target = sources.page_height,
        }
    }

    /// Draws the dialogue, if open, and handles the mouse. Returns the
    /// address of a link clicked this frame.
    pub fn frame(sources: *Sources, canvas: *Canvas, input: ui.Input, dt: f32, scale: f32, window: Point) ?[]const u8 {
        const s = scale;
        sources.over_link = false;
        defer if (!input.down) {
            sources.held = null;
        };
        if (!sources.open) return null;

        const backdrop: Rect = .{ .w = window[0], .h = window[1] };
        const panel_width = @min(max_width * s, window[0] - window_margin * 2 * s);
        const panel_height = @min(max_height * s, window[1] - window_margin * 2 * s);
        const panel: Rect = .{
            .x = @round((window[0] - panel_width) / 2),
            .y = @round((window[1] - panel_height) / 2),
            .w = @round(panel_width),
            .h = @round(panel_height),
        };
        const mouse_on_panel = input.mouse != null and panel.contains(input.mouse.?);
        if (input.pressed and !mouse_on_panel and sources.held == null) sources.open = false;

        canvas.setClip(null);
        canvas.rect(backdrop, style.dialogue_backdrop);
        canvas.roundedRect(panel, 10 * s, style.dialogue_background);
        canvas.setClip(panel);
        defer canvas.setClip(null);

        // The title bar.
        const bar: Rect = .{ .x = panel.x, .y = panel.y, .w = panel.w, .h = title_height * s };
        canvas.textInRow(.{ .x = bar.x + padding * s, .y = bar.y, .w = bar.w, .h = bar.h }, documents.title, style.menu_text_bright);
        const close: Rect = .{
            .x = bar.right() - (close_size + (title_height - close_size) / 2) * s,
            .y = bar.y + (title_height - close_size) / 2 * s,
            .w = close_size * s,
            .h = close_size * s,
        };
        const over_close = sources.hovers(input, close, panel);
        if (over_close and input.pressed) sources.open = false;
        if (over_close) canvas.roundedRect(close, 6 * s, style.menu_button_hover);
        const cross_color = if (over_close) style.menu_text_bright else style.menu_text;
        const cross_centre: Point = .{ close.x + close.w / 2, close.y + close.h / 2 };
        const arm = 6 * s;
        canvas.line(.{ cross_centre[0] - arm, cross_centre[1] - arm }, .{ cross_centre[0] + arm, cross_centre[1] + arm }, 1.8 * s, cross_color);
        canvas.line(.{ cross_centre[0] - arm, cross_centre[1] + arm }, .{ cross_centre[0] + arm, cross_centre[1] - arm }, 1.8 * s, cross_color);
        const hairline = @max(1, @round(s));
        canvas.rect(.{ .x = panel.x, .y = bar.bottom() - hairline, .w = panel.w, .h = hairline }, style.menu_line);

        const body: Rect = .{ .x = panel.x, .y = bar.bottom(), .w = panel.w, .h = panel.h - bar.h };
        const contents: Rect = .{ .x = body.x, .y = body.y, .w = @round(@min(contents_width * s, body.w * contents_share)), .h = body.h };
        const page: Rect = .{ .x = contents.right(), .y = body.y, .w = body.w - contents.w, .h = body.h };
        // The dialogue is modal, so a wheel turned anywhere but over the
        // table of contents scrolls the page, not only one turned over it.
        const over_pane = input.mouse != null and body.contains(input.mouse.?);
        if (!over_pane) sources.page_scroll.target -= input.wheel * ui.wheel_step * s;
        sources.drawContents(canvas, input, contents, s, dt);
        canvas.setClip(panel);
        canvas.rect(.{ .x = contents.right() - hairline, .y = body.y, .w = hairline, .h = body.h }, style.menu_line);
        return sources.drawPage(canvas, input, page, s, dt);
    }

    /// The table of contents: one entry per page, the chosen one marked.
    fn drawContents(sources: *Sources, canvas: *Canvas, input: ui.Input, area: Rect, s: f32, dt: f32) void {
        canvas.setClip(area);
        canvas.rect(area, style.menu_body);
        const text_x = area.x + padding * s;
        const text_width = area.w - (padding + 12 + ui.scrollbar_width) * s;
        var y = area.y + 8 * s - sources.contents_scroll.offset;
        for (sources.pages, 0..) |page, i| {
            var row_count: f32 = 0;
            var counting = word_wrap.rows(page.title, text_width, canvas.font);
            while (counting.next()) |_| row_count += 1;
            const entry: Rect = .{ .x = area.x, .y = y, .w = area.w, .h = (row_count * entry_row_height + entry_padding * 2) * s };
            y += entry.h;

            const chosen = sources.page == i;
            const hovered = sources.hovers(input, entry, area);
            if (hovered and input.pressed and !chosen) {
                sources.page = i;
                sources.page_scroll = .{};
            }
            if (hovered) canvas.roundedRect(.{ .x = entry.x + 6 * s, .y = entry.y + 2 * s, .w = entry.w - 14 * s, .h = entry.h - 4 * s }, 6 * s, style.menu_header_hover);
            if (chosen) canvas.roundedRect(.{ .x = entry.x + 8 * s, .y = entry.y + 8 * s, .w = 3 * s, .h = entry.h - 16 * s }, 1.5 * s, style.menu_accent);

            const color = if (chosen or hovered) style.menu_text_bright else style.menu_text;
            var row_y = entry.y + entry_padding * s;
            var title_rows = word_wrap.rows(page.title, text_width, canvas.font);
            while (title_rows.next()) |row| {
                canvas.textInRow(.{ .x = text_x, .y = row_y, .w = text_width, .h = entry_row_height * s }, row, color);
                row_y += entry_row_height * s;
            }
        }
        const content_height = y + sources.contents_scroll.offset - area.y + 8 * s;
        sources.contents_scroll.frame(canvas, input, &sources.held, area, area, content_height, s, dt);
    }

    /// The chosen page. Returns the address of a link clicked this frame.
    fn drawPage(sources: *Sources, canvas: *Canvas, input: ui.Input, area: Rect, s: f32, dt: f32) ?[]const u8 {
        canvas.setClip(area);
        const text_width = area.w - (padding * 2 + 8 + ui.scrollbar_width) * s;
        const wanted: LaidOut = .{ .page = sources.page, .width = text_width };
        if (!std.meta.eql(sources.laid_out, wanted)) {
            sources.layOut(canvas, text_width, s) catch {};
            sources.laid_out = wanted;
        }
        sources.view_height = area.h;
        sources.row_pixels = row_height * s;

        var clicked: ?[]const u8 = null;
        const origin: Point = .{ area.x + padding * s, area.y + padding * s - sources.page_scroll.offset };
        for (sources.rows.items) |row| {
            const top = origin[1] + row.y;
            if (top + row_height * s < area.y or top > area.bottom()) continue;
            if (sources.drawRow(canvas, input, row, origin, area, text_width, s)) |address| clicked = address;
        }
        sources.page_scroll.frame(canvas, input, &sources.held, area, area, sources.page_height + padding * 2 * s, s, dt);
        return clicked;
    }

    /// Breaks the current page into `rows` for a text width in pixels.
    fn layOut(sources: *Sources, canvas: *Canvas, width: f32, s: f32) !void {
        const font = canvas.font;
        sources.rows.clearRetainingCapacity();
        var y: f32 = 0;
        const blocks = sources.pages[sources.page].blocks;
        for (blocks, 0..) |*block, i| {
            if (i > 0) {
                const gap: f32 = switch (block.kind) {
                    .heading => gap_before_heading,
                    .bullet => if (blocks[i - 1].kind == .bullet) gap_between_bullets else gap_before_block,
                    .paragraph, .verbatim => gap_before_block,
                };
                y += gap * s;
            }
            switch (block.kind) {
                .heading, .paragraph, .bullet => {
                    const indent: f32 = if (block.kind == .bullet) bullet_indent * s else 0;
                    const first = sources.rows.items.len;
                    var rows = word_wrap.rows(block.text, width - indent, font);
                    while (rows.next()) |text| {
                        try sources.rows.append(sources.gpa, .{ .y = y, .x = indent, .text = text, .block = block });
                        y += row_height * s;
                    }
                    if (sources.rows.items.len == first) continue;
                    if (block.kind == .bullet) sources.rows.items[first].bullet = true;
                    if (block.kind == .heading and block.kind.heading < 3) {
                        sources.rows.items[sources.rows.items.len - 1].rule = true;
                        y += rule_space * s;
                    }
                },
                // Line breaks are kept, and each line's leading spaces
                // become its indent, which continuation rows share. An
                // empty line is half a row.
                .verbatim => {
                    var lines = std.mem.splitScalar(u8, block.text, '\n');
                    while (lines.next()) |line_with_ending| {
                        const line = std.mem.trimEnd(u8, line_with_ending, "\r \t");
                        const text = std.mem.trimStart(u8, line, " ");
                        if (text.len == 0) {
                            y += row_height * s / 2;
                            continue;
                        }
                        const indent = @min(font.measure(line[0 .. line.len - text.len]), width / 2);
                        var rows = word_wrap.rows(text, width - indent, font);
                        while (rows.next()) |row_text| {
                            try sources.rows.append(sources.gpa, .{ .y = y, .x = indent, .text = row_text, .block = block });
                            y += row_height * s;
                        }
                    }
                },
            }
        }
        sources.page_height = y;
    }

    /// Draws one row, span by span. Returns a link's address if it was
    /// clicked in this row.
    fn drawRow(sources: *Sources, canvas: *Canvas, input: ui.Input, row: Row, origin: Point, view: Rect, text_width: f32, s: f32) ?[]const u8 {
        const block = row.block;
        const box: Rect = .{ .x = origin[0] + row.x, .y = origin[1] + row.y, .w = text_width - row.x, .h = row_height * s };
        const is_heading = block.kind == .heading;
        const base = if (is_heading) style.menu_text_bright else style.menu_text;

        if (row.bullet) canvas.disc(.{ origin[0] + 7 * s, box.y + box.h / 2 }, 2.5 * s, style.menu_text_dim);
        if (row.rule) canvas.rect(.{ .x = origin[0], .y = box.bottom() + 4 * s, .w = text_width, .h = @max(1, @round(s)) }, style.menu_line);
        if (is_heading and block.kind.heading == 3) canvas.roundedRect(.{ .x = origin[0] - 11 * s, .y = box.y + 5 * s, .w = 3 * s, .h = box.h - 10 * s }, 1.5 * s, style.menu_accent);

        if (block.spans.len == 0) {
            canvas.textInRow(box, row.text, base);
            return null;
        }

        var clicked: ?[]const u8 = null;
        const row_start = @intFromPtr(row.text.ptr) - @intFromPtr(block.text.ptr);
        const row_end = row_start + row.text.len;
        var x = box.x;
        for (block.spans) |span| {
            const from = @max(span.start, row_start);
            const to = @min(span.end, row_end);
            if (from >= to) continue;
            const piece = block.text[from..to];
            const piece_box: Rect = .{ .x = x, .y = box.y, .w = canvas.font.measure(piece), .h = box.h };
            x += piece_box.w;
            var color = switch (span.style) {
                .plain => base,
                .strong => style.menu_text_bright,
                .emphasis => style.dialogue_emphasis,
                .code => style.dialogue_code,
                .link => style.menu_accent,
            };
            if (span.style == .link and sources.hovers(input, piece_box, view)) {
                sources.over_link = true;
                color = style.menu_text_bright;
                canvas.rect(.{ .x = piece_box.x, .y = piece_box.bottom() - 4 * s, .w = piece_box.w, .h = @max(1, @round(s)) }, color);
                // The whole address, also when this row holds only part of it.
                if (input.pressed) clicked = block.text[span.start..span.end];
            }
            canvas.textInRow(piece_box, piece, color);
        }
        return clicked;
    }

    /// Whether the pointer is on `area`, inside `visible`, with no
    /// scrollbar being dragged.
    fn hovers(sources: *const Sources, input: ui.Input, area: Rect, visible: Rect) bool {
        const mouse = input.mouse orelse return false;
        return sources.held == null and area.contains(mouse) and visible.contains(mouse);
    }
};
