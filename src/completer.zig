// zap-zig — completion implementation: commands (first token) and paths (others)
const std = @import("std");
const replxx = @import("replxx.zig");
const win = @import("win.zig");
const common = @import("common.zig");
const builtins = @import("builtins.zig");
const exec = @import("exec.zig");

const List = common.List;
const a = common.a;

fn ciPrefix(prefix: []const u8, s: []const u8) bool {
    if (prefix.len > s.len) return false;
    return std.ascii.eqlIgnoreCase(s[0..prefix.len], prefix);
}

// arena for strings handed to replxx: replxx copies them immediately, so this
// resets safely at the start of every callback
var cbArena = std.heap.ArenaAllocator.init(a);

fn arenaDupZ(s: []const u8) [:0]u8 {
    const buf = cbArena.allocator().alloc(u8, s.len + 1) catch unreachable;
    @memcpy(buf[0..s.len], s);
    buf[s.len] = 0;
    return buf[0..s.len :0];
}

// Candidates are collected first and quoted as one set: replxx extends the
// word by what they have in common, so either all of them start with a quote
// or none does. A set is quoted when the user opened a quote or when any
// member would be split by the tokenizer. A folder is left open, so the next
// Tab carries on inside it.
const Candidate = struct { text: []const u8, isDir: bool };
var found: List(Candidate) = .{};

fn addCandidate(text: []const u8, isDir: bool) void {
    found.append(.{ .text = cbArena.allocator().dupe(u8, text) catch unreachable, .isDir = isDir });
}

fn flushCandidates(completions: *replxx.Completions, openQuote: u8) void {
    var q = openQuote;
    for (found.slice()) |c| {
        if (q == 0 and std.mem.indexOfAny(u8, c.text, " \t|<>'") != null) q = '"';
        if (q == '\'' and std.mem.indexOfScalar(u8, c.text, '\'') != null) q = '"';
    }
    const quote: []const u8 = if (q == 0) "" else if (q == '"') "\"" else "'";
    for (found.slice()) |c| {
        const out = common.concat(&.{ quote, c.text, if (c.isDir) "" else quote });
        defer a.free(out);
        replxx.replxx_add_completion(completions, arenaDupZ(out).ptr);
    }
    found.len = 0;
}

fn addMatches(prefix: []const u8, candidates: []const []const u8) void {
    for (candidates) |c| {
        if (ciPrefix(prefix, c)) addCandidate(c, false);
    }
}

fn addPathMatches(dirPart: []const u8, prefix: []const u8) void {
    const Row = struct { name: []u8, isDir: bool };
    var rows = List(Row){};
    const listDir = if (dirPart.len == 0) "." else dirPart;
    const pattern = common.concat(&.{ listDir, "\\*" });
    var it = win.FindIter.open(pattern, a) orelse return;
    while (it.next()) |_| {
        const name = it.name(a);
        if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;
        if (prefix.len != 0 and prefix[0] != '.' and name.len > 0 and name[0] == '.') continue;
        if (!ciPrefix(prefix, name)) continue;
        rows.append(.{ .name = name, .isDir = it.isDir() });
    }
    it.close();
    const S = struct {
        fn less(_: void, x: Row, y: Row) bool {
            return std.ascii.lessThanIgnoreCase(x.name, y.name);
        }
    };
    std.mem.sort(Row, rows.slice(), {}, S.less);
    for (rows.slice()) |r| {
        const suffix: []const u8 = if (r.isDir) "\\" else "";
        const text = common.concat(&.{ dirPart, r.name, suffix });
        defer a.free(text);
        addCandidate(text, r.isDir);
    }
}

pub fn completionCb(input: [*:0]const u8, completions: *replxx.Completions, contextLen: *c_int, userData: ?*anyopaque) callconv(.c) void {
    _ = userData;
    _ = cbArena.reset(.retain_capacity);
    found.len = 0;
    const line = std.mem.span(input);
    contextLen.* = 0;
    if (line.len == 0) return;

    // Find the word being typed the way the tokenizer splits the line: quotes
    // group (and are not part of the word), `|` starts a new command.
    var word = List(u8){};
    defer if (word.items.len != 0) a.free(word.items);
    var wordStart: ?usize = null;
    var inQuote: u8 = 0;
    var atCommand = true; // the next word names a command
    var wordIsCommand = false;
    for (line, 0..) |c, i| {
        if (inQuote != 0) {
            if (c == inQuote) inQuote = 0 else word.append(c);
            continue;
        }
        if (c == ' ' or c == '\t' or c == '|' or c == '<' or c == '>') {
            wordStart = null;
            if (c == '|') atCommand = true;
            continue;
        }
        if (wordStart == null) {
            wordStart = i;
            word.len = 0;
            wordIsCommand = atCommand;
            atCommand = false;
        }
        if (c == '"' or c == '\'') inQuote = c else word.append(c);
    }
    const start = wordStart orelse return;
    // the whole word is replaced, its opening quote included
    contextLen.* = @intCast(win.codePoints(line[start..]));
    const text = word.slice();
    if (text.len == 0) return;
    const first = line[start];
    const openQuote: u8 = if (first == '"' or first == '\'') first else 0;

    if (wordIsCommand and std.mem.indexOfAny(u8, text, "/\\") == null) {
        addMatches(text, builtins.builtinNames());
        addMatches(text, exec.pathCommandNames());
        flushCandidates(completions, openQuote);
        return;
    }

    // path completion: split into directory part + prefix
    if (std.mem.lastIndexOfAny(u8, text, "/\\")) |sep| {
        addPathMatches(text[0 .. sep + 1], text[sep + 1 ..]);
    } else {
        addPathMatches("", text);
    }
    flushCandidates(completions, openQuote);
}
