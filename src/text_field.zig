//! The model of a single-line text field: a fixed UTF-8 buffer, a caret, a
//! selection anchor and an undo history. No drawing and no input events;
//! the search box (search_box.zig) and the menu's number fields (ui.zig)
//! map the mouse and the keys onto this.
//!
//! Offsets are byte offsets into the buffer and always lie on a cluster
//! boundary. A cluster is the extended grapheme cluster of UAX #29, found
//! by utf8proc (unicode.zig): a base with its combining marks, a Hangul
//! syllable in jamo, an Indic conjunct, a pair of regional indicators, an
//! emoji ZWJ sequence. The menu's font draws the code points of a cluster
//! side by side all the same (text.zig does no shaping).
//!
//! Words, for Ctrl+arrow and double click, are runs of one `Class`, which
//! is a coarsening of General_Category. That is not the word segmentation
//! of UAX #29, which utf8proc does not have.
//!
//! Reference: Hadley, J. (ed.) (2026). Unicode Standard Annex 29: Unicode
//! Text Segmentation, revision 49. https://www.unicode.org/reports/tr29/

const std = @import("std");
const unicode = @import("unicode.zig");

pub const Range = struct {
    start: usize,
    end: usize,

    pub fn len(range: Range) usize {
        return range.end - range.start;
    }
};

pub const Move = enum { left, right, word_left, word_right, start, end };

/// The keys of a single-line edit control that act on the field alone.
pub const Key = enum { left, right, home, end, backspace, delete, select_all, undo, redo };

/// What is held with a key: Shift extends the selection, and `word`
/// (Ctrl) makes the arrows, Backspace and Delete go by words.
pub const Modifiers = struct { shift: bool = false, word: bool = false };

pub const Direction = enum { backward, forward };

pub const Class = enum { space, punctuation, word };

pub fn TextField(comptime capacity: usize) type {
    return struct {
        const Field = @This();

        bytes: [capacity]u8 = undefined,
        length: usize = 0,
        /// Where typing goes, and the selection's moving end.
        caret: usize = 0,
        /// The selection's fixed end; equal to `caret` when nothing is selected.
        anchor: usize = 0,

        /// The undo timeline. `states[0..at]` are the states before each
        /// recorded edit; after an undo, `states[at]` is the current state
        /// and `states[at + 1 .. count]` are the ones redo returns to.
        states: [undo_depth]Snapshot = undefined,
        at: usize = 0,
        count: usize = 0,
        /// The kind of the last edit, for coalescing a run of typed or
        /// erased clusters into one undo step. Moving the caret ends a run.
        last_edit: Edit = .none,

        pub const undo_depth = 32;
        const Snapshot = struct { bytes: [capacity]u8, length: usize, caret: usize, anchor: usize };
        const Edit = enum { none, typing, erasing_backward, erasing_forward };

        pub fn text(field: *const Field) []const u8 {
            return field.bytes[0..field.length];
        }

        pub fn selection(field: *const Field) Range {
            return .{ .start = @min(field.caret, field.anchor), .end = @max(field.caret, field.anchor) };
        }

        pub fn hasSelection(field: *const Field) bool {
            return field.caret != field.anchor;
        }

        pub fn selected(field: *const Field) []const u8 {
            const range = field.selection();
            return field.bytes[range.start..range.end];
        }

        // -------------------------------------------------------------------
        // Boundaries

        fn codepointAt(field: *const Field, offset: usize) u21 {
            const count = std.unicode.utf8ByteSequenceLength(field.bytes[offset]) catch return 0xFFFD;
            if (offset + count > field.length) return 0xFFFD;
            return std.unicode.utf8Decode(field.bytes[offset..][0..count]) catch 0xFFFD;
        }

        /// Whether a cluster starts at `offset`. The cluster rules look
        /// back further than one code point (see `unicode.ClusterBreaks`),
        /// so the text is walked from its start; it is one short line.
        fn isBoundary(field: *const Field, offset: usize) bool {
            if (offset == 0 or offset >= field.length) return true;
            if (field.bytes[offset] & 0xC0 == 0x80) return false;
            var breaks: unicode.ClusterBreaks = .{};
            var at: usize = 0;
            var before = field.codepointAt(0);
            while (true) {
                at += std.unicode.utf8ByteSequenceLength(field.bytes[at]) catch 1;
                at = @min(at, offset);
                const after = field.codepointAt(at);
                const ends_cluster = breaks.between(before, after);
                if (at >= offset) return ends_cluster;
                before = after;
            }
        }

        /// The boundary after `offset`, or the end.
        pub fn next(field: *const Field, offset: usize) usize {
            if (offset >= field.length) return field.length;
            var i = offset + 1;
            while (!field.isBoundary(i)) i += 1;
            return i;
        }

        /// The boundary before `offset`, or the start.
        pub fn prev(field: *const Field, offset: usize) usize {
            if (offset == 0) return 0;
            var i = @min(offset, field.length) - 1;
            while (!field.isBoundary(i)) i -= 1;
            return i;
        }

        /// `offset` if it is a boundary, else the boundary before it.
        pub fn snap(field: *const Field, offset: usize) usize {
            var i = @min(offset, field.length);
            while (!field.isBoundary(i)) i -= 1;
            return i;
        }

        fn classAt(field: *const Field, offset: usize) Class {
            return classOf(field.codepointAt(offset));
        }

        /// Where Ctrl+Left goes from `offset`: the start of the word before it.
        pub fn wordStartBefore(field: *const Field, offset: usize) usize {
            var i = field.snap(offset);
            while (i > 0 and field.classAt(field.prev(i)) == .space) i = field.prev(i);
            if (i == 0) return 0;
            const class = field.classAt(field.prev(i));
            while (i > 0 and field.classAt(field.prev(i)) == class) i = field.prev(i);
            return i;
        }

        /// Where Ctrl+Right goes from `offset`: the start of the word after it.
        pub fn wordStartAfter(field: *const Field, offset: usize) usize {
            var i = field.snap(offset);
            if (i < field.length and field.classAt(i) != .space) {
                const class = field.classAt(i);
                while (i < field.length and field.classAt(i) == class) i = field.next(i);
            }
            while (i < field.length and field.classAt(i) == .space) i = field.next(i);
            return i;
        }

        /// The run of one class that holds the cluster at `offset` (the
        /// last cluster, for an offset at the end).
        pub fn wordAt(field: *const Field, offset: usize) Range {
            if (field.length == 0) return .{ .start = 0, .end = 0 };
            const at = if (offset >= field.length) field.prev(field.length) else field.snap(offset);
            const class = field.classAt(at);
            var start = at;
            while (start > 0 and field.classAt(field.prev(start)) == class) start = field.prev(start);
            var end = field.next(at);
            while (end < field.length and field.classAt(end) == class) end = field.next(end);
            return .{ .start = start, .end = end };
        }

        // -------------------------------------------------------------------
        // Caret and selection

        /// Moves the caret; `extend` keeps the anchor, which selects. Left
        /// and right with a selection and no `extend` collapse it to that end.
        pub fn move(field: *Field, to: Move, extend: bool) void {
            const range = field.selection();
            const collapses = !extend and field.hasSelection();
            field.caret = switch (to) {
                .left => if (collapses) range.start else field.prev(field.caret),
                .right => if (collapses) range.end else field.next(field.caret),
                .word_left => field.wordStartBefore(field.caret),
                .word_right => field.wordStartAfter(field.caret),
                .start => 0,
                .end => field.length,
            };
            if (!extend) field.anchor = field.caret;
            field.last_edit = .none;
        }

        pub fn moveTo(field: *Field, offset: usize, extend: bool) void {
            field.caret = field.snap(offset);
            if (!extend) field.anchor = field.caret;
            field.last_edit = .none;
        }

        /// Selects `range`, the caret at its end.
        pub fn select(field: *Field, range: Range) void {
            field.anchor = field.snap(range.start);
            field.caret = field.snap(range.end);
            field.last_edit = .none;
        }

        pub fn selectAll(field: *Field) void {
            field.select(.{ .start = 0, .end = field.length });
        }

        /// Acts on a key. True if the text changed.
        pub fn press(field: *Field, key: Key, held: Modifiers) bool {
            switch (key) {
                .left => field.move(if (held.word) .word_left else .left, held.shift),
                .right => field.move(if (held.word) .word_right else .right, held.shift),
                .home => field.move(.start, held.shift),
                .end => field.move(.end, held.shift),
                .select_all => field.selectAll(),
                .backspace => return field.erase(.backward, held.word),
                .delete => return field.erase(.forward, held.word),
                .undo => return field.undo(),
                .redo => return field.redo(),
            }
            return false;
        }

        // -------------------------------------------------------------------
        // Editing

        /// Replaces the selection with `string` (valid UTF-8), cut at a
        /// code point boundary to what the buffer holds. One undo step.
        /// False if nothing changed.
        pub fn insert(field: *Field, string: []const u8) bool {
            return field.insertAs(string, .none);
        }

        /// Replaces the selection with one typed code point. A run of
        /// these is one undo step, up to the next space.
        pub fn typeCodepoint(field: *Field, codepoint: u21) bool {
            var encoded: [4]u8 = undefined;
            const count = std.unicode.utf8Encode(codepoint, &encoded) catch return false;
            const starts_word = classOf(codepoint) == .space or field.hasSelection();
            if (starts_word) field.last_edit = .none;
            return field.insertAs(encoded[0..count], .typing);
        }

        fn insertAs(field: *Field, string: []const u8, edit: Edit) bool {
            const range = field.selection();
            const room = capacity - (field.length - range.len());
            var fits = @min(string.len, room);
            while (fits > 0 and fits < string.len and string[fits] & 0xC0 == 0x80) fits -= 1;
            if (fits == 0 and range.len() == 0) return false;
            field.record(edit);
            field.replace(range, string[0..fits]);
            return true;
        }

        /// Erases the selection, or else the cluster (or the word) on
        /// that side of the caret. False if there was nothing to erase.
        pub fn erase(field: *Field, direction: Direction, whole_word: bool) bool {
            var range = field.selection();
            var edit: Edit = .none;
            if (range.len() == 0) {
                range = switch (direction) {
                    .backward => .{ .start = if (whole_word) field.wordStartBefore(field.caret) else field.prev(field.caret), .end = field.caret },
                    .forward => .{ .start = field.caret, .end = if (whole_word) field.wordStartAfter(field.caret) else field.next(field.caret) },
                };
                if (!whole_word) edit = if (direction == .backward) .erasing_backward else .erasing_forward;
            }
            if (range.len() == 0) return false;
            field.record(edit);
            field.replace(range, "");
            return true;
        }

        /// Replaces the whole text, as one undo step. The caret goes to the end.
        pub fn set(field: *Field, string: []const u8) void {
            field.selectAll();
            if (!field.insert(string)) field.moveTo(field.length, false);
        }

        fn replace(field: *Field, range: Range, with: []const u8) void {
            const tail = field.bytes[range.end..field.length];
            const moved_to = range.start + with.len;
            if (moved_to > range.end) {
                std.mem.copyBackwards(u8, field.bytes[moved_to..][0..tail.len], tail);
            } else {
                std.mem.copyForwards(u8, field.bytes[moved_to..][0..tail.len], tail);
            }
            @memcpy(field.bytes[range.start..][0..with.len], with);
            field.length = moved_to + tail.len;
            field.caret = moved_to;
            field.anchor = moved_to;
        }

        // -------------------------------------------------------------------
        // Undo

        /// Puts the current state on the timeline ahead of an edit, unless
        /// the edit continues a run of the same kind.
        fn record(field: *Field, edit: Edit) void {
            defer field.last_edit = edit;
            if (edit != .none and edit == field.last_edit) return;
            if (field.at == undo_depth - 1) {
                std.mem.copyForwards(Snapshot, field.states[0 .. undo_depth - 1], field.states[1..undo_depth]);
                field.at -= 1;
            }
            field.states[field.at] = field.snapshot();
            field.at += 1;
            field.count = field.at;
        }

        pub fn undo(field: *Field) bool {
            if (field.at == 0) return false;
            field.states[field.at] = field.snapshot();
            field.count = @max(field.count, field.at + 1);
            field.at -= 1;
            field.restore(field.states[field.at]);
            return true;
        }

        pub fn redo(field: *Field) bool {
            if (field.at + 1 >= field.count) return false;
            field.at += 1;
            field.restore(field.states[field.at]);
            return true;
        }

        fn snapshot(field: *const Field) Snapshot {
            return .{ .bytes = field.bytes, .length = field.length, .caret = field.caret, .anchor = field.anchor };
        }

        fn restore(field: *Field, state: Snapshot) void {
            field.bytes = state.bytes;
            field.length = state.length;
            field.caret = state.caret;
            field.anchor = state.anchor;
            field.last_edit = .none;
        }
    };
}

pub fn classOf(codepoint: u21) Class {
    const category = unicode.categoryOf(codepoint);
    return switch (category.major()) {
        .separator => .space,
        .punctuation, .symbol => .punctuation,
        .letter, .mark, .number => .word,
        // Tab is a control code; other controls and formats (ZWJ) are
        // not typed on their own.
        .other => if (category == .Cc) .space else .word,
    };
}

// ---------------------------------------------------------------------------

const testing = std.testing;
const Small = TextField(16);

fn fieldWith(string: []const u8) Small {
    var field: Small = .{};
    _ = field.insert(string);
    return field;
}

test "typing goes in at the caret and replaces a selection" {
    var field = fieldWith("Chad");
    field.moveTo(2, false);
    try testing.expect(field.typeCodepoint('x'));
    try testing.expectEqualStrings("Chxad", field.text());
    try testing.expectEqual(@as(usize, 3), field.caret);

    field.select(.{ .start = 1, .end = 4 });
    try testing.expectEqualStrings("hxa", field.selected());
    try testing.expect(field.insert("ö"));
    try testing.expectEqualStrings("Cöd", field.text());
    try testing.expectEqual(@as(usize, 3), field.caret);
    try testing.expect(!field.hasSelection());
}

test "an insert is cut at a code point boundary to what the buffer holds" {
    var field = fieldWith("0123456789abc");
    try testing.expect(field.insert("日本")); // three bytes of room: one ideograph
    try testing.expectEqualStrings("0123456789abc日", field.text());
    try testing.expect(!field.insert("x"));
    // Room made by the selection counts.
    field.select(.{ .start = 0, .end = 10 });
    try testing.expect(field.insert("日本"));
    try testing.expectEqualStrings("日本abc日", field.text());
}

test "the caret steps over a base and its combining marks together" {
    var field = fieldWith("e\u{301}a\u{E01}\u{E34}"); // e + acute, a, ko kai + sara i
    field.moveTo(0, false);
    field.move(.right, false);
    try testing.expectEqual(@as(usize, 3), field.caret);
    field.move(.right, false);
    field.move(.right, false);
    try testing.expectEqual(field.length, field.caret);
    field.move(.left, false);
    try testing.expectEqual(@as(usize, 4), field.caret);
    try testing.expectEqual(@as(usize, 4), field.snap(5)); // inside ko kai
    field.move(.end, false);
    try testing.expect(field.erase(.backward, false));
    try testing.expect(field.erase(.backward, false));
    try testing.expectEqualStrings("e\u{301}", field.text());
}

test "the caret steps over a pair of regional indicators, a conjunct and a syllable in jamo" {
    // The flags of Japan and Korea; क्ष (ka, virama, ssa); 한 as three jamo.
    var field: TextField(40) = .{};
    field.set("\u{1F1EF}\u{1F1F5}\u{1F1F0}\u{1F1F7}\u{915}\u{94D}\u{937}\u{1112}\u{1161}\u{11AB}");
    field.moveTo(0, false);
    for ([_]usize{ 8, 16, 25, 34 }) |boundary| {
        field.move(.right, false);
        try testing.expectEqual(boundary, field.caret);
    }
    for ([_]usize{ 25, 16, 8, 0 }) |boundary| {
        field.move(.left, false);
        try testing.expectEqual(boundary, field.caret);
    }
    try testing.expectEqual(@as(usize, 16), field.snap(22)); // at the virama's lead byte
}

test "shift extends the selection, and an arrow alone collapses it to that end" {
    var field = fieldWith("Mali");
    field.move(.left, true);
    field.move(.left, true);
    try testing.expectEqualStrings("li", field.selected());
    field.move(.left, false);
    try testing.expectEqual(@as(usize, 2), field.caret);
    try testing.expect(!field.hasSelection());

    field.move(.start, true);
    try testing.expectEqualStrings("Ma", field.selected());
    field.move(.right, false);
    try testing.expectEqual(@as(usize, 2), field.caret);
    field.selectAll();
    try testing.expectEqualStrings("Mali", field.selected());
}

test "words are runs of one class" {
    var field = fieldWith("Côte d'Ivoire");
    try testing.expectEqualStrings("Côte", field.text()[field.wordAt(2).start..field.wordAt(2).end]);
    try testing.expectEqual(Range{ .start = 5, .end = 6 }, field.wordAt(5)); // the space
    try testing.expectEqual(Range{ .start = 8, .end = 14 }, field.wordAt(field.length));

    field.move(.word_left, false);
    try testing.expectEqual(@as(usize, 8), field.caret); // I
    field.move(.word_left, false);
    try testing.expectEqual(@as(usize, 7), field.caret); // '
    field.move(.word_left, false);
    field.move(.word_left, false);
    try testing.expectEqual(@as(usize, 0), field.caret);
    field.move(.word_right, false);
    try testing.expectEqual(@as(usize, 6), field.caret); // d, past the space
    field.move(.word_right, true);
    try testing.expectEqualStrings("d", field.selected());
}

test "erasing takes the selection, a cluster or a word" {
    var field = fieldWith("South Sudan");
    try testing.expect(field.erase(.backward, true));
    try testing.expectEqualStrings("South ", field.text());
    try testing.expect(!field.erase(.forward, false));
    field.moveTo(0, false);
    try testing.expect(field.erase(.forward, true));
    try testing.expectEqualStrings("", field.text());

    field = fieldWith("Togo");
    field.select(.{ .start = 1, .end = 3 });
    try testing.expect(field.erase(.forward, true)); // the selection, not the word
    try testing.expectEqualStrings("To", field.text());
    field.moveTo(1, false);
    try testing.expect(field.erase(.forward, false));
    try testing.expectEqualStrings("T", field.text());
}

test "undo takes back a run of typing at once, and redo returns it" {
    var field: Small = .{};
    for ("New") |c| _ = field.typeCodepoint(c);
    for (" Z") |c| _ = field.typeCodepoint(c);
    try testing.expectEqualStrings("New Z", field.text());
    try testing.expect(field.undo());
    try testing.expectEqualStrings("New", field.text());
    try testing.expect(field.undo());
    try testing.expectEqualStrings("", field.text());
    try testing.expect(!field.undo());
    try testing.expect(field.redo());
    try testing.expect(field.redo());
    try testing.expectEqualStrings("New Z", field.text());
    try testing.expect(!field.redo());

    // A caret move ends the run; an edit after an undo drops what redo held.
    field.move(.left, false);
    _ = field.typeCodepoint('x');
    try testing.expect(field.undo());
    try testing.expectEqualStrings("New Z", field.text());
    try testing.expect(field.undo());
    _ = field.insert("!");
    try testing.expectEqualStrings("New!", field.text());
    try testing.expect(!field.redo());
}

test "undo restores the selection an edit replaced" {
    var field = fieldWith("Peru");
    field.select(.{ .start = 1, .end = 3 });
    _ = field.erase(.backward, false);
    try testing.expectEqualStrings("Pu", field.text());
    try testing.expect(field.undo());
    try testing.expectEqualStrings("er", field.selected());
}

test "the undo timeline drops its oldest state when it is full" {
    var field: Small = .{};
    for (0..Small.undo_depth + 5) |i| {
        field.set(if (i % 2 == 0) "a" else "b");
    }
    var undone: usize = 0;
    while (field.undo()) undone += 1;
    try testing.expectEqual(@as(usize, Small.undo_depth - 1), undone);
    try testing.expect(field.length == 1);
}
