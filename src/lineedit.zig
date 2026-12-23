// zap-zig — the fish-style keys, on top of replxx: the grey suggestion after
// the cursor, the keys that accept it, and abbreviations that expand as typed.
// The logic lives in suggest.zig and abbr.zig; this only connects it.
const std = @import("std");
const replxx = @import("replxx.zig");
const common = @import("common.zig");
const abbr = @import("abbr.zig");
const suggest = @import("suggest.zig");
const completer = @import("completer.zig");
const pathindex = @import("pathindex.zig");
const highlight = @import("highlight.zig");

const a = common.a;
const Rx = replxx.Replxx;
const Result = replxx.ActionResult;

// Call once, after the history has been loaded.
pub fn setup(rx: *Rx) void {
    // what was entered in earlier sessions, oldest first
    const scan = replxx.replxx_history_scan_start(rx);
    var entry: replxx.HistoryEntry = undefined;
    while (replxx.replxx_history_scan_next(rx, scan, &entry) == 0) suggest.remember(std.mem.span(entry.text));
    replxx.replxx_history_scan_stop(rx, scan);

    suggest.completeFallback = completer.firstCandidate;
    replxx.replxx_set_hint_callback(rx, hintCb, null);

    // accept the whole suggestion, as fish does; without one the key keeps
    // its usual meaning
    bind(rx, replxx.KEY_RIGHT, acceptRight);
    bind(rx, replxx.control('F'), acceptRight);
    bind(rx, replxx.KEY_END, acceptEnd);
    bind(rx, replxx.control('E'), acceptEnd);
    // accept one word of it
    bind(rx, replxx.meta(replxx.KEY_RIGHT), acceptWord);
    bind(rx, replxx.control(replxx.KEY_RIGHT), acceptWord);
    bind(rx, replxx.meta('f'), acceptWord);

    // an abbreviation expands when the word is finished
    bind(rx, ' ', expandThenInsert);
    bind(rx, '|', expandThenInsert);
    bind(rx, ';', expandThenInsert);
    bind(rx, '&', expandThenInsert);
    bind(rx, '<', expandThenInsert);
    bind(rx, '>', expandThenInsert);
    bind(rx, replxx.KEY_ENTER, expandThenCommit);
}

// Call before each prompt: what was remembered while the last line was typed
// is stale once a command has run.
pub fn beforePrompt() void {
    suggest.newPrompt();
    highlight.newPrompt();
    completer.newPrompt();
    pathindex.refresh();
}

// Call with each line that goes into the history.
pub fn entered(line: []const u8) void {
    suggest.remember(line);
}

fn bind(rx: *Rx, code: c_int, handler: replxx.KeyPressFn) void {
    replxx.replxx_bind_key(rx, code, handler, rx);
}

// --- byte offsets and replxx's cursor, which counts code points -----------------

fn isLead(c: u8) bool {
    return c & 0xC0 != 0x80;
}

fn codePoints(s: []const u8) usize {
    var n: usize = 0;
    for (s) |c| {
        if (isLead(c)) n += 1;
    }
    return n;
}

// the byte offset of code point number `cp`; s.len when there are fewer
fn byteOffset(s: []const u8, cp: usize) usize {
    var n: usize = 0;
    for (s, 0..) |c, i| {
        if (!isLead(c)) continue;
        if (n == cp) return i;
        n += 1;
    }
    return s.len;
}

// --- the line being edited -------------------------------------------------------

const Editing = struct {
    line: []const u8, // replxx's own buffer: valid until the next replxx call
    cursor: usize, // byte offset
};

fn editing(rx: *Rx) Editing {
    var st: replxx.State = undefined;
    replxx.replxx_get_state(rx, &st);
    const line = std.mem.span(st.text);
    return .{ .line = line, .cursor = byteOffset(line, @intCast(@max(st.cursorPosition, 0))) };
}

fn setLine(rx: *Rx, text: []const u8, cursor: usize) void {
    const z = common.dupZ(text);
    defer a.free(z);
    var st = replxx.State{ .text = z.ptr, .cursorPosition = @intCast(codePoints(text[0..cursor])) };
    replxx.replxx_set_state(rx, &st);
}

fn rxOf(userData: ?*anyopaque) *Rx {
    return @ptrCast(userData.?);
}

// --- suggestions -----------------------------------------------------------------

// What replxx was last told, and for which line. replxx asks again only when
// the line changes, so this is what is on screen; the accept keys take it
// from here rather than work out a suggestion nobody has seen.
var hintLine: []u8 = &.{};
var hintText: ?[]u8 = null;

// replxx shows the one hint from `contextLen` code points on, in grey, and
// only asks while the cursor is at the end of the line.
fn hintCb(input: [*:0]const u8, hints: *replxx.Hints, contextLen: *c_int, _: *c_int, _: ?*anyopaque) callconv(.c) void {
    const line = std.mem.span(input);
    a.free(hintLine);
    hintLine = a.dupe(u8, line) catch unreachable;
    if (hintText) |t| a.free(t);
    hintText = null;
    const s = suggest.suggest(line) orelse return;
    hintText = a.dupe(u8, s) catch unreachable;
    const z = common.dupZ(s);
    defer a.free(z); // replxx copies it
    replxx.replxx_add_hint(hints, z.ptr);
    contextLen.* = @intCast(codePoints(line));
}

// the suggestion on show, if any: there is none unless the cursor is at the end
fn shownSuggestion(e: Editing) ?[]const u8 {
    if (e.cursor != e.line.len) return null;
    if (!std.mem.eql(u8, e.line, hintLine)) return null;
    return hintText;
}

// Put the accepted text on the line. The move to the end changes nothing by
// then, but lets replxx do what it does after any edit.
fn accept(rx: *Rx, text: []const u8) Result {
    setLine(rx, text, text.len);
    return replxx.replxx_invoke(rx, replxx.ACTION_MOVE_CURSOR_TO_END_OF_LINE, 0);
}

fn acceptOr(rx: *Rx, action: c_int, code: c_int) Result {
    if (shownSuggestion(editing(rx))) |s| return accept(rx, s);
    return replxx.replxx_invoke(rx, action, @bitCast(code));
}

fn acceptRight(code: c_int, userData: ?*anyopaque) callconv(.c) Result {
    return acceptOr(rxOf(userData), replxx.ACTION_MOVE_CURSOR_RIGHT, code);
}

fn acceptEnd(code: c_int, userData: ?*anyopaque) callconv(.c) Result {
    return acceptOr(rxOf(userData), replxx.ACTION_MOVE_CURSOR_TO_END_OF_LINE, code);
}

fn acceptWord(code: c_int, userData: ?*anyopaque) callconv(.c) Result {
    const rx = rxOf(userData);
    const e = editing(rx);
    if (shownSuggestion(e)) |s| {
        // e.line is replxx's buffer: copy before replxx is called again
        const upTo = a.dupe(u8, suggest.nextWord(e.line, s)) catch unreachable;
        defer a.free(upTo);
        return accept(rx, upTo);
    }
    return replxx.replxx_invoke(rx, replxx.ACTION_MOVE_CURSOR_ONE_WORD_RIGHT, @bitCast(code));
}

// --- abbreviations ---------------------------------------------------------------

fn expand(rx: *Rx) void {
    const e = editing(rx);
    const x = abbr.expandAt(e.line, e.cursor) orelse return;
    defer a.free(x.text);
    setLine(rx, x.text, x.cursor);
}

fn expandThenInsert(code: c_int, userData: ?*anyopaque) callconv(.c) Result {
    const rx = rxOf(userData);
    expand(rx);
    return replxx.replxx_invoke(rx, replxx.ACTION_INSERT_CHARACTER, @bitCast(code));
}

fn expandThenCommit(code: c_int, userData: ?*anyopaque) callconv(.c) Result {
    const rx = rxOf(userData);
    expand(rx);
    return replxx.replxx_invoke(rx, replxx.ACTION_COMMIT_LINE, @bitCast(code));
}

// --- tests -------------------------------------------------------------------

const testing = std.testing;

test "codePoints: counts characters, not bytes" {
    try testing.expectEqual(@as(usize, 0), codePoints(""));
    try testing.expectEqual(@as(usize, 3), codePoints("abc"));
    try testing.expectEqual(@as(usize, 4), codePoints("caf\xc3\xa9"));
    try testing.expectEqual(@as(usize, 2), codePoints("\xf0\x9f\x98\x80x"));
}

test "byteOffset: the start of the nth character" {
    const s = "a\xc3\xa9\xf0\x9f\x98\x80z"; // a, e-acute, an emoji, z
    try testing.expectEqual(@as(usize, 0), byteOffset(s, 0));
    try testing.expectEqual(@as(usize, 1), byteOffset(s, 1));
    try testing.expectEqual(@as(usize, 3), byteOffset(s, 2));
    try testing.expectEqual(@as(usize, 7), byteOffset(s, 3));
    try testing.expectEqual(@as(usize, 8), byteOffset(s, 4));
    try testing.expectEqual(@as(usize, 8), byteOffset(s, 99));
    try testing.expectEqual(@as(usize, 0), byteOffset("", 0));
}

test "byteOffset and codePoints undo each other" {
    const s = "gco \xc3\xa9t\xc3\xa9 \xe2\x82\xac";
    var cp: usize = 0;
    while (cp <= codePoints(s)) : (cp += 1) {
        try testing.expectEqual(cp, codePoints(s[0..byteOffset(s, cp)]));
    }
}
