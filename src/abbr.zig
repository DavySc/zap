// zap — abbreviations, as in fish: a short word that turns into a longer text
// when Space or Enter is pressed after it ("gco" -> "git checkout").
// file format: one abbreviation per line:  name <TAB> command|anywhere <TAB> expansion
const std = @import("std");
const builtin = @import("builtin");
const win = @import("win.zig");
const common = @import("common.zig");
const completer = @import("completer.zig");

const List = common.List;

pub const Abbr = struct {
    name: []const u8,
    expansion: []const u8,
    anywhere: bool, // false: only where a command name goes
};

// What the file held when it was last read, sorted by name. The strings are
// freed on the next read, so nothing handed out survives a later call.
var items: List(Abbr) = .{};
var nameList: List([]const u8) = .{};

// `items` is what the file `cachedFor` held when it looked like `stamp`
// (null: no such file). Not fresh: read it again whatever it looks like.
var fresh = false;
var stamp: ?win.FileStamp = null;
var cachedFor: []u8 = "";

// The unit tests off Windows have no file system behind them: there the
// lookups answer from memory alone and never ask for the file.
const noFiles = builtin.is_test and builtin.os.tag != .windows;

// --- the list ------------------------------------------------------------------

fn isBlank(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r' or c == '\n' or c == 0x0B or c == 0x0C;
}

fn hasBlank(s: []const u8) bool {
    for (s) |c| {
        if (isBlank(c)) return true;
    }
    return false;
}

fn validName(name: []const u8) bool {
    return name.len != 0 and !hasBlank(name);
}

// Where `name` is in the sorted list, or where it would go. A binary search:
// a lookup happens for every word on every keystroke, and reading a long
// hand-made file must not take a comparison per pair of lines.
fn search(list: []const Abbr, name: []const u8) struct { at: usize, found: bool } {
    var lo: usize = 0;
    var hi: usize = list.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        switch (std.mem.order(u8, list[mid].name, name)) {
            .lt => lo = mid + 1,
            .gt => hi = mid,
            .eq => return .{ .at = mid, .found = true },
        }
    }
    return .{ .at = lo, .found = false };
}

fn indexIn(list: []const Abbr, name: []const u8) ?usize {
    const spot = search(list, name);
    return if (spot.found) spot.at else null;
}

// names match exactly, as in fish: "GCO" is not "gco"
fn findIn(list: []const Abbr, name: []const u8) ?Abbr {
    return list[indexIn(list, name) orelse return null];
}

fn freeAbbr(ab: Abbr) void {
    common.a.free(ab.name);
    common.a.free(ab.expansion);
}

// adds a copy, in name order (by bytes); an abbreviation of that name is replaced
fn put(list: *List(Abbr), name: []const u8, expansion: []const u8, anywhere: bool) void {
    const ab = Abbr{
        .name = common.a.dupe(u8, name) catch unreachable,
        .expansion = common.a.dupe(u8, expansion) catch unreachable,
        .anywhere = anywhere,
    };
    const spot = search(list.slice(), name);
    if (spot.found) {
        freeAbbr(list.items[spot.at]);
        list.items[spot.at] = ab;
        return;
    }
    list.append(ab);
    var i = list.len - 1;
    while (i > spot.at) : (i -= 1) list.items[i] = list.items[i - 1];
    list.items[i] = ab;
}

// false when there is no abbreviation of that name
fn drop(list: *List(Abbr), name: []const u8) bool {
    const at = indexIn(list.slice(), name) orelse return false;
    freeAbbr(list.items[at]);
    for (at + 1..list.len) |i| list.items[i - 1] = list.items[i];
    list.len -= 1;
    return true;
}

fn clear(list: *List(Abbr)) void {
    for (list.slice()) |ab| freeAbbr(ab);
    list.len = 0;
}

// --- the file ------------------------------------------------------------------

// Adds the abbreviations in the file's text to `list`. A line that is not
// "name <TAB> command|anywhere <TAB> expansion" is skipped, so one bad line
// costs one abbreviation; of two lines with one name the later one counts.
fn parse(bytes: []const u8, list: *List(Abbr)) void {
    // Notepad may have put a byte order mark in front
    const text = if (std.mem.startsWith(u8, bytes, "\xEF\xBB\xBF")) bytes[3..] else bytes;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |lineRaw| {
        // only the line end goes: an expansion may end in a space
        const line = if (std.mem.endsWith(u8, lineRaw, "\r")) lineRaw[0 .. lineRaw.len - 1] else lineRaw;
        const t1 = std.mem.indexOfScalar(u8, line, '\t') orelse continue;
        const t2 = std.mem.indexOfScalarPos(u8, line, t1 + 1, '\t') orelse continue;
        const name = line[0..t1];
        const position = line[t1 + 1 .. t2];
        if (!validName(name)) continue;
        const anywhere = std.mem.eql(u8, position, "anywhere");
        if (!anywhere and !std.mem.eql(u8, position, "command")) continue;
        put(list, name, line[t2 + 1 ..], anywhere);
    }
}

// the file's text for these abbreviations, added to `out`
fn serialise(list: []const Abbr, out: *List(u8)) void {
    for (list) |ab| {
        out.appendSlice(ab.name);
        out.appendSlice(if (ab.anywhere) "\tanywhere\t" else "\tcommand\t");
        out.appendSlice(ab.expansion);
        out.append('\n');
    }
}

fn rebuildNames() void {
    nameList.len = 0;
    for (items.slice()) |ab| nameList.append(ab.name);
}

// Reads the file into `items`. False when the file is there but could not be
// read: then `items` stays as it was and nothing may be saved, or one bad read
// would wipe every abbreviation.
fn load() bool {
    const file = common.abbrFile();
    // looked at before the read: a write that lands in between then shows
    // as a change on the next lookup, and is read again
    const seen = win.fileStamp(file, common.a);
    const bytes = win.readFileAlloc(file, common.a);
    if (bytes == null and win.fileExists(file, common.a)) return false;
    clear(&items);
    if (bytes) |b| {
        parse(b, &items);
        common.a.free(b);
    }
    rebuildNames();
    if (cachedFor.len != 0) common.a.free(cachedFor);
    cachedFor = common.a.dupe(u8, file) catch unreachable;
    stamp = if (bytes == null) null else seen;
    fresh = true;
    return true;
}

fn save() bool {
    var out = List(u8){};
    defer if (out.items.len != 0) common.a.free(out.items);
    serialise(items.slice(), &out);
    return win.writeFileAtomic(common.abbrFile(), out.slice(), common.a);
}

fn sameStamp(x: ?win.FileStamp, y: ?win.FileStamp) bool {
    const p = x orelse return y == null;
    const q = y orelse return false;
    return p.time == q.time and p.size == q.size;
}

// For the lookups, which run on every keystroke: one question to the file
// system (when was it written, how long is it), and the file is only read
// again when the answer changed - which is how an abbreviation added in
// another shell turns up here.
fn refresh() void {
    if (noFiles) return;
    const file = common.abbrFile();
    if (fresh and std.mem.eql(u8, file, cachedFor) and sameStamp(win.fileStamp(file, common.a), stamp)) return;
    _ = load();
}

// --- lookups -------------------------------------------------------------------

// The abbreviation with this exact name, if there is one. Its strings are
// valid until the next call into this file.
pub fn find(name: []const u8) ?Abbr {
    refresh();
    return findIn(items.slice(), name);
}

// Every abbreviation's name, for completion, sorted. Valid until the next
// call into this file.
pub fn names() []const []const u8 {
    refresh();
    return nameList.slice();
}

pub const Expanded = struct { text: []u8, cursor: usize };

// what a word may be followed by: the same bytes that end one in parseLine
fn endsWord(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r' or c == '|' or c == '<' or c == '>';
}

fn expandIn(list: []const Abbr, line: []const u8, cursor: usize) ?Expanded {
    if (cursor > line.len) return null;
    // in the middle of a word: the user is still editing it
    if (cursor < line.len and !endsWord(line[cursor])) return null;
    const w = completer.currentWord(line[0..cursor]) orelse return null;
    const typed = line[w.start..cursor];
    // a quote anywhere in the word means "take this literally"
    if (common.hasAnyChar(typed, "\"'")) return null;
    const ab = findIn(list, typed) orelse return null;
    if (!ab.anywhere and !w.isCommand) return null;
    return .{
        .text = common.concat(&.{ line[0..w.start], ab.expansion, line[cursor..] }),
        .cursor = w.start + ab.expansion.len,
    };
}

// The line with the word that ends at `cursor` (a byte offset) replaced by its
// expansion, and where the cursor then is; null when that word is not an
// abbreviation that applies there. The caller owns `text`.
pub fn expandAt(line: []const u8, cursor: usize) ?Expanded {
    refresh();
    return expandIn(items.slice(), line, cursor);
}

// --- the builtin ---------------------------------------------------------------

const usage =
    \\abbr [--add] [--position command|anywhere] [--] NAME EXPANSION...
    \\abbr --erase NAME...
    \\abbr --rename OLD NEW
    \\abbr [--show]          every abbreviation, as the command that makes it
    \\abbr --list            the names
    \\abbr --query NAME...   exit code 0 when one of them is an abbreviation
    \\
;

const Mode = enum { none, add, erase, rename, show, list, query };

fn modeFlag(m: Mode) []const u8 {
    return switch (m) {
        .none => "",
        .add => "--add",
        .erase => "--erase",
        .rename => "--rename",
        .show => "--show",
        .list => "--list",
        .query => "--query",
    };
}

const Outcome = struct {
    code: i32,
    changed: bool = false, // the list is different now and has to be saved
};

fn fail(out: *List(u8), parts: []const []const u8) Outcome {
    out.appendSlice("abbr: ");
    for (parts) |p| out.appendSlice(p);
    out.append('\n');
    return .{ .code = 2 };
}

// As a word that zap reads back as `s`: bare when it is plainly safe, else in
// single quotes, with a single quote inside written as '"'"' (zap has no
// other way to put one in a single-quoted word).
fn appendQuoted(out: *List(u8), s: []const u8) void {
    var plain = s.len != 0;
    for (s) |c| {
        if (!std.ascii.isAlphanumeric(c) and c < 0x80 and std.mem.indexOfScalar(u8, "_-./\\:=+,@~", c) == null) plain = false;
    }
    if (plain) return out.appendSlice(s);
    out.append('\'');
    for (s) |c| {
        if (c == '\'') out.appendSlice("'\"'\"'") else out.append(c);
    }
    out.append('\'');
}

fn showAll(list: []const Abbr, out: *List(u8)) void {
    for (list) |ab| {
        out.appendSlice("abbr -a ");
        if (ab.anywhere) out.appendSlice("--position anywhere ");
        out.appendSlice("-- ");
        appendQuoted(out, ab.name);
        out.append(' ');
        appendQuoted(out, ab.expansion);
        out.append('\n');
    }
}

// "-nw": one of the letters is not an option of abbr (what follows a p is
// its value, not letters)
fn unknownShort(arg: []const u8) bool {
    for (arg[1..]) |c| {
        if (c == 'p') return false;
        if (std.mem.indexOfScalar(u8, "aerslqgUhf", c) == null) return true;
    }
    return false;
}

// The whole of `abbr` but the file: `args` are the arguments after the
// command's name, what it prints (errors too) is added to `out`.
fn command(list: *List(Abbr), args: []const []const u8, out: *List(u8)) Outcome {
    var mode = Mode.none;
    var position: ?[]const u8 = null;
    var words = List([]const u8){};
    defer if (words.items.len != 0) common.a.free(words.items);

    // Options may stand anywhere before "--", as in fish. Also as in fish:
    // once an abbreviation being added has its name and one word, an option
    // abbr does not know is part of the expansion (`abbr e emacs -nw`); one it
    // does know still counts (`abbr ll ls -la` asks for --list: quote it).
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        const inExpansion = words.len >= 2 and (mode == .none or mode == .add);
        if (std.mem.eql(u8, arg, "--")) {
            for (args[i + 1 ..]) |rest| words.append(rest);
            break;
        }
        if (arg.len < 2 or arg[0] != '-') {
            words.append(arg);
            continue;
        }
        var wanted = Mode.none;
        if (arg[1] == '-') {
            const eq = std.mem.indexOfScalar(u8, arg, '=');
            const flag = arg[0 .. eq orelse arg.len];
            const long = [_]Mode{ .add, .erase, .rename, .show, .list, .query };
            for (long) |m| {
                if (std.mem.eql(u8, flag, modeFlag(m))) wanted = m;
            }
            if (wanted != .none) {
                if (eq != null) return fail(out, &.{ flag, " takes no value" });
            } else if (std.mem.eql(u8, flag, "--position")) {
                if (position != null) return fail(out, &.{"--position given twice"});
                if (eq) |e| {
                    position = arg[e + 1 ..];
                } else {
                    i += 1;
                    if (i == args.len) return fail(out, &.{"--position needs a value: command or anywhere"});
                    position = args[i];
                }
            } else if (std.mem.eql(u8, flag, "--regex") or std.mem.eql(u8, flag, "--function") or std.mem.eql(u8, flag, "--set-cursor")) {
                return fail(out, &.{ flag, " is not supported" });
            } else if (std.mem.eql(u8, arg, "--help")) {
                out.appendSlice(usage);
                return .{ .code = 0 };
            } else if (std.mem.eql(u8, arg, "--global") or std.mem.eql(u8, arg, "--universal")) {
                // accepted and ignored, as in fish 3.6: there is one scope
            } else if (inExpansion) {
                words.append(arg);
            } else return fail(out, &.{ arg, ": unknown option" });
        } else {
            // short options, which may share one dash: -ap anywhere
            if (inExpansion and unknownShort(arg)) {
                words.append(arg);
                continue;
            }
            var k: usize = 1;
            while (k < arg.len) : (k += 1) {
                switch (arg[k]) {
                    'a' => wanted = .add,
                    'e' => wanted = .erase,
                    'r' => wanted = .rename,
                    's' => wanted = .show,
                    'l' => wanted = .list,
                    'q' => wanted = .query,
                    'g', 'U' => continue,
                    'h' => {
                        out.appendSlice(usage);
                        return .{ .code = 0 };
                    },
                    'f' => return fail(out, &.{"--function is not supported"}),
                    'p' => {
                        if (position != null) return fail(out, &.{"--position given twice"});
                        // the value is the rest of this argument, or the next one
                        if (k + 1 < arg.len) {
                            position = arg[k + 1 ..];
                        } else {
                            i += 1;
                            if (i == args.len) return fail(out, &.{"--position needs a value: command or anywhere"});
                            position = args[i];
                        }
                        break;
                    },
                    else => return fail(out, &.{ "-", arg[k .. k + 1], ": unknown option" }),
                }
                if (mode != .none and mode != wanted) return fail(out, &.{ "cannot combine ", modeFlag(mode), " and ", modeFlag(wanted) });
                mode = wanted;
            }
            continue;
        }
        if (wanted == .none) continue;
        if (mode != .none and mode != wanted) return fail(out, &.{ "cannot combine ", modeFlag(mode), " and ", modeFlag(wanted) });
        mode = wanted;
    }

    const w = words.slice();
    if (mode == .none) mode = if (w.len == 0) .show else .add;

    var anywhere = false;
    if (position) |p| {
        if (mode != .add) return fail(out, &.{"--position needs --add"});
        anywhere = std.mem.eql(u8, p, "anywhere");
        if (!anywhere and !std.mem.eql(u8, p, "command")) return fail(out, &.{ "invalid position '", p, "': it is command or anywhere" });
    }

    switch (mode) {
        .none => unreachable,
        .add => {
            if (w.len < 2) return fail(out, &.{"--add needs a name and an expansion"});
            if (w[0].len == 0) return fail(out, &.{"the name cannot be empty"});
            if (hasBlank(w[0])) return fail(out, &.{ "the name cannot contain whitespace: '", w[0], "'" });
            var expansion = List(u8){};
            defer if (expansion.items.len != 0) common.a.free(expansion.items);
            for (w[1..], 0..) |word, n| {
                if (n > 0) expansion.append(' ');
                expansion.appendSlice(word);
            }
            // one abbreviation is one line of the file
            if (common.hasAnyChar(expansion.slice(), "\r\n")) return fail(out, &.{"the expansion cannot contain a line break"});
            put(list, w[0], expansion.slice(), anywhere);
            return .{ .code = 0, .changed = true };
        },
        .erase => {
            if (w.len == 0) return fail(out, &.{"--erase needs a name"});
            // as in fish: the others still go, and the exit code says one was missing
            var r = Outcome{ .code = 0 };
            for (w) |name| {
                if (drop(list, name)) r.changed = true else r.code = 4;
            }
            return r;
        },
        .rename => {
            if (w.len != 2) return fail(out, &.{"--rename needs the old name and the new name"});
            if (w[1].len == 0) return fail(out, &.{"the name cannot be empty"});
            if (hasBlank(w[1])) return fail(out, &.{ "the name cannot contain whitespace: '", w[1], "'" });
            const old = findIn(list.slice(), w[0]) orelse return fail(out, &.{ "no abbreviation named '", w[0], "'" });
            if (indexIn(list.slice(), w[1]) != null) return fail(out, &.{ "'", w[1], "' already exists, cannot rename '", w[0], "'" });
            put(list, w[1], old.expansion, old.anywhere);
            _ = drop(list, w[0]);
            return .{ .code = 0, .changed = true };
        },
        .show, .list => {
            if (w.len != 0) return fail(out, &.{ modeFlag(mode), " takes no arguments" });
            if (mode == .show) showAll(list.slice(), out) else for (list.slice()) |ab| {
                out.appendSlice(ab.name);
                out.append('\n');
            }
            return .{ .code = 0 };
        },
        .query => {
            for (w) |name| {
                if (indexIn(list.slice(), name) != null) return .{ .code = 0 };
            }
            return .{ .code = 1 };
        },
    }
}

// The `abbr` builtin. Like the z database: read the file, change the list,
// replace the file - the whole of it takes a moment, so two shells only lose
// an abbreviation if they change the list in that same moment.
pub fn run(argv: []const []const u8, sink: common.Sink) i32 {
    if (!load()) {
        sink.print("abbr: cannot read {s}\n", .{common.abbrFile()});
        return 1;
    }
    var out = List(u8){};
    defer if (out.items.len != 0) common.a.free(out.items);
    const r = command(&items, argv[1..], &out);
    if (r.changed) {
        rebuildNames();
        // Read again at the next lookup: after a failed write the file is the
        // truth, and after a good one another shell may have written since.
        fresh = false;
        if (!save()) {
            sink.print("abbr: cannot write {s}\n", .{common.abbrFile()});
            return 1;
        }
    }
    sink.write(out.slice());
    return r.code;
}

// --- tests -------------------------------------------------------------------

const testing = std.testing;
const testing_helpers = @import("testing/testing.zig");

fn abb(name: []const u8, expansion: []const u8, anywhere: bool) Abbr {
    return .{ .name = name, .expansion = expansion, .anywhere = anywhere };
}

// a list of its own with copies of these, added in the given order
fn listOf(specs: []const Abbr) List(Abbr) {
    var list = List(Abbr){};
    for (specs) |s| put(&list, s.name, s.expansion, s.anywhere);
    return list;
}

fn expectList(want: []const Abbr, got: []const Abbr) !void {
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        try testing.expectEqualStrings(w.name, g.name);
        try testing.expectEqualStrings(w.expansion, g.expansion);
        try testing.expectEqual(w.anywhere, g.anywhere);
    }
}

// runs `abbr` with these arguments on the list: exit code, output, and
// whether it asked for the list to be saved
fn expectCommand(list: *List(Abbr), args: []const []const u8, code: i32, changed: bool, printed: []const u8) !void {
    var out = List(u8){};
    const r = command(list, args, &out);
    try testing.expectEqualStrings(printed, out.slice());
    try testing.expectEqual(code, r.code);
    try testing.expectEqual(changed, r.changed);
}

// an error: the message, exit code 2, and the list is as it was
fn expectError(args: []const []const u8, message: []const u8) !void {
    const before = [_]Abbr{ abb("gco", "git checkout", false), abb("L", "| less", true) };
    var list = listOf(&before);
    try expectCommand(&list, args, 2, false, message);
    try expectList(&.{ abb("L", "| less", true), abb("gco", "git checkout", false) }, list.slice());
}

fn expectExpanded(list: []const Abbr, line: []const u8, cursor: usize, text: []const u8, newCursor: usize) !void {
    const got = expandIn(list, line, cursor) orelse return error.TestExpectedAnExpansion;
    try testing.expectEqualStrings(text, got.text);
    try testing.expectEqual(newCursor, got.cursor);
}

// the cursor is at the end of the line
fn expectExpandedAtEnd(list: []const Abbr, line: []const u8, text: []const u8) !void {
    try expectExpanded(list, line, line.len, text, text.len);
}

fn expectUntouched(list: []const Abbr, line: []const u8, cursor: usize) !void {
    try testing.expect(expandIn(list, line, cursor) == null);
}

const sample = [_]Abbr{
    abb("L", "| less", true),
    abb("gco", "git checkout", false),
    abb("gs", "git status", false),
    abb("main", "origin/main", true),
};

// --- the list

test "put: keeps the list in name order, by bytes" {
    const list = listOf(&.{ abb("gs", "git status", false), abb("L", "| less", true), abb("gco", "git checkout", false), abb("a", "b", false), abb("z", "y", true) });
    try expectList(&.{ abb("L", "| less", true), abb("a", "b", false), abb("gco", "git checkout", false), abb("gs", "git status", false), abb("z", "y", true) }, list.slice());
}

test "put: an existing name is replaced, expansion and position both" {
    var list = listOf(&.{ abb("gco", "git checkout", false), abb("gs", "git status", false) });
    put(&list, "gco", "git commit", true);
    try expectList(&.{ abb("gco", "git commit", true), abb("gs", "git status", false) }, list.slice());
    // another case is another name
    put(&list, "GCO", "x", false);
    try expectList(&.{ abb("GCO", "x", false), abb("gco", "git commit", true), abb("gs", "git status", false) }, list.slice());
}

test "put: the list holds copies" {
    var name = [_]u8{ 'g', 's' };
    var text = [_]u8{ 'x', 'y' };
    var list = List(Abbr){};
    put(&list, &name, &text, false);
    name[0] = '?';
    text[0] = '?';
    try expectList(&.{abb("gs", "xy", false)}, list.slice());
}

test "drop: removes that name and keeps the order of the rest" {
    var list = listOf(&sample);
    try testing.expect(drop(&list, "gco"));
    try expectList(&.{ sample[0], sample[2], sample[3] }, list.slice());
    try testing.expect(drop(&list, "main"));
    try testing.expect(drop(&list, "L"));
    try expectList(&.{sample[2]}, list.slice());
    try testing.expect(!drop(&list, "gco"));
    try testing.expect(!drop(&list, "GS"));
    try testing.expect(!drop(&list, ""));
    try expectList(&.{sample[2]}, list.slice());
    try testing.expect(drop(&list, "gs"));
    try testing.expectEqual(@as(usize, 0), list.len);
}

test "findIn: the exact name only" {
    const list = listOf(&sample);
    const got = findIn(list.slice(), "gco") orelse return error.TestExpectedAnAbbr;
    try expectList(&.{sample[1]}, &.{got});
    try expectList(&.{sample[0]}, &.{findIn(list.slice(), "L") orelse return error.TestExpectedAnAbbr});
    try testing.expect(findIn(list.slice(), "GCO") == null);
    try testing.expect(findIn(list.slice(), "l") == null);
    try testing.expect(findIn(list.slice(), "gc") == null);
    try testing.expect(findIn(list.slice(), "gcoo") == null);
    try testing.expect(findIn(list.slice(), "") == null);
    try testing.expect(findIn(&.{}, "gco") == null);
}

test "search: finds every name of a long list, and the place of one that is missing" {
    var list = List(Abbr){};
    // added from the back and from the front, so put has to sort them
    var n: usize = 200;
    while (n > 0) : (n -= 2) {
        var buf: [8]u8 = undefined;
        put(&list, std.fmt.bufPrint(&buf, "n{d:0>3}", .{n}) catch unreachable, "x", false);
        put(&list, std.fmt.bufPrint(&buf, "n{d:0>3}", .{201 - n}) catch unreachable, "y", true);
    }
    try testing.expectEqual(@as(usize, 200), list.len);
    for (list.slice(), 1..) |ab, i| {
        var buf: [8]u8 = undefined;
        const name = std.fmt.bufPrint(&buf, "n{d:0>3}", .{i}) catch unreachable;
        try testing.expectEqualStrings(name, ab.name);
        try testing.expectEqual(i - 1, indexIn(list.slice(), name).?);
        try testing.expectEqual(i % 2 == 1, ab.anywhere);
    }
    try testing.expect(indexIn(list.slice(), "n000") == null);
    try testing.expect(indexIn(list.slice(), "n201") == null);
    try testing.expect(indexIn(list.slice(), "n1000") == null);
    try testing.expectEqual(@as(usize, 0), search(list.slice(), "a").at);
    try testing.expectEqual(@as(usize, 100), search(list.slice(), "n1000").at);
    try testing.expectEqual(@as(usize, 200), search(list.slice(), "z").at);
    try testing.expectEqual(@as(usize, 0), search(&.{}, "a").at);
}

test "validName: not empty, no whitespace of any kind" {
    try testing.expect(validName("gco"));
    try testing.expect(validName("g-c.o_1"));
    try testing.expect(validName("\xC3\xA9t\xC3\xA9"));
    try testing.expect(validName("-x"));
    try testing.expect(!validName(""));
    try testing.expect(!validName("g co"));
    try testing.expect(!validName(" gco"));
    try testing.expect(!validName("gco\t"));
    try testing.expect(!validName("g\nco"));
    try testing.expect(!validName("g\rco"));
    try testing.expect(!validName("g\x0Bco"));
    try testing.expect(!validName("g\x0Cco"));
}

// --- the file format

test "parse: name, tab, position, tab, expansion - one abbreviation per line" {
    var list = List(Abbr){};
    parse("gco\tcommand\tgit checkout\nL\tanywhere\t| less\n", &list);
    try expectList(&.{ abb("L", "| less", true), abb("gco", "git checkout", false) }, list.slice());
}

test "parse: Windows line ends, a byte order mark, no final newline, empty lines" {
    var list = List(Abbr){};
    parse("\xEF\xBB\xBFgco\tcommand\tgit checkout\r\n\r\n\nL\tanywhere\t| less", &list);
    try expectList(&.{ abb("L", "| less", true), abb("gco", "git checkout", false) }, list.slice());
    var none = List(Abbr){};
    parse("", &none);
    try testing.expectEqual(@as(usize, 0), none.len);
    parse("\xEF\xBB\xBF", &none);
    try testing.expectEqual(@as(usize, 0), none.len);
}

test "parse: the expansion is everything after the second tab, blanks and tabs included" {
    var list = List(Abbr){};
    parse("a\tcommand\techo  two\tthree \nb\tcommand\t x\nc\tanywhere\t\n", &list);
    try expectList(&.{ abb("a", "echo  two\tthree ", false), abb("b", " x", false), abb("c", "", true) }, list.slice());
}

test "parse: a line that is not an abbreviation is skipped, the others still count" {
    var list = List(Abbr){};
    parse("just words\n" ++
        "one\ttab only\n" ++
        "\tcommand\tno name\n" ++
        "two words\tcommand\tx\n" ++
        "up\tAnywhere\tx\n" ++
        "up2\t\tx\n" ++
        "up3\tsomewhere\tx\n" ++
        "ok\tcommand\tfine\n", &list);
    try expectList(&.{abb("ok", "fine", false)}, list.slice());
}

test "parse: of two lines with one name the later one counts" {
    var list = List(Abbr){};
    parse("g\tcommand\tgit\nh\tcommand\thelp\ng\tanywhere\tgrep\n", &list);
    try expectList(&.{ abb("g", "grep", true), abb("h", "help", false) }, list.slice());
}

test "serialise: one line per abbreviation, in list order" {
    var out = List(u8){};
    serialise(&.{}, &out);
    try testing.expectEqualStrings("", out.slice());
    serialise(&sample, &out);
    try testing.expectEqualStrings("L\tanywhere\t| less\n" ++
        "gco\tcommand\tgit checkout\n" ++
        "gs\tcommand\tgit status\n" ++
        "main\tanywhere\torigin/main\n", out.slice());
}

test "serialise then parse: the same list comes back" {
    const want = [_]Abbr{
        abb("'q", "it's \"quoted\"", false),
        abb("L", "| less", true),
        abb("e", "", false),
        abb("pad", "  two\ttabs\t and a blank at the end ", true),
        abb("path", "cd C:\\Program Files\\", false),
        abb("\xC3\xA9t\xC3\xA9", "echo \xE6\x97\xA5\xE6\x9C\xAC %PATH%", true),
    };
    var out = List(u8){};
    serialise(&want, &out);
    var back = List(Abbr){};
    parse(out.slice(), &back);
    try expectList(&want, back.slice());
    // and the text of that is the same text
    var again = List(u8){};
    serialise(back.slice(), &again);
    try testing.expectEqualStrings(out.slice(), again.slice());
}

// --- abbr --add

test "abbr --add: a name and its expansion, at the command position" {
    var list = List(Abbr){};
    try expectCommand(&list, &.{ "--add", "gco", "git checkout" }, 0, true, "");
    try expectCommand(&list, &.{ "-a", "gs", "git status" }, 0, true, "");
    try expectList(&.{ abb("gco", "git checkout", false), abb("gs", "git status", false) }, list.slice());
}

test "abbr --add: several expansion words are joined with one space" {
    var list = List(Abbr){};
    try expectCommand(&list, &.{ "-a", "gco", "git", "checkout" }, 0, true, "");
    try expectCommand(&list, &.{ "-a", "say", "echo", "a  b", "", "c" }, 0, true, "");
    try expectList(&.{ abb("gco", "git checkout", false), abb("say", "echo a  b  c", false) }, list.slice());
}

test "abbr NAME EXPANSION: adds without --add" {
    var list = List(Abbr){};
    try expectCommand(&list, &.{ "gco", "git", "checkout" }, 0, true, "");
    try expectCommand(&list, &.{ "--position", "anywhere", "L", "| less" }, 0, true, "");
    try expectList(&.{ abb("L", "| less", true), abb("gco", "git checkout", false) }, list.slice());
}

test "abbr --add: an existing name is replaced" {
    var list = listOf(&sample);
    try expectCommand(&list, &.{ "-a", "gco", "git commit" }, 0, true, "");
    try expectCommand(&list, &.{ "-a", "L", "less" }, 0, true, "");
    try expectList(&.{ abb("L", "less", false), abb("gco", "git commit", false), sample[2], sample[3] }, list.slice());
}

test "abbr --add --position: command or anywhere, in every spelling" {
    var list = List(Abbr){};
    try expectCommand(&list, &.{ "-a", "--position", "anywhere", "a", "1" }, 0, true, "");
    try expectCommand(&list, &.{ "-a", "--position=anywhere", "b", "2" }, 0, true, "");
    try expectCommand(&list, &.{ "-a", "-p", "anywhere", "c", "3" }, 0, true, "");
    try expectCommand(&list, &.{ "-a", "-panywhere", "d", "4" }, 0, true, "");
    try expectCommand(&list, &.{ "-ap", "anywhere", "e", "5" }, 0, true, "");
    try expectCommand(&list, &.{ "-a", "--position", "command", "f", "6" }, 0, true, "");
    try expectCommand(&list, &.{ "-a", "-p", "command", "g", "7" }, 0, true, "");
    // after the name too: options may stand anywhere before "--"
    try expectCommand(&list, &.{ "-a", "h", "--position", "anywhere", "8" }, 0, true, "");
    try expectCommand(&list, &.{ "i", "9", "-a", "-p", "anywhere" }, 0, true, "");
    try expectList(&.{
        abb("a", "1", true),  abb("b", "2", true), abb("c", "3", true),
        abb("d", "4", true),  abb("e", "5", true), abb("f", "6", false),
        abb("g", "7", false), abb("h", "8", true), abb("i", "9", true),
    }, list.slice());
}

test "abbr --add: after -- everything is a name or part of the expansion" {
    var list = List(Abbr){};
    try expectCommand(&list, &.{ "-a", "--", "ll", "ls", "-a" }, 0, true, "");
    try expectCommand(&list, &.{ "-a", "--", "-x", "--erase", "--", "-p" }, 0, true, "");
    try expectCommand(&list, &.{ "--", "gp", "git", "push", "--force" }, 0, true, "");
    // a lone dash is a word, not an option
    try expectCommand(&list, &.{ "-a", "back", "cd", "-" }, 0, true, "");
    try expectList(&.{ abb("-x", "--erase -- -p", false), abb("back", "cd -", false), abb("gp", "git push --force", false), abb("ll", "ls -a", false) }, list.slice());
}

test "abbr --add: names and expansions that are not ASCII" {
    var list = List(Abbr){};
    try expectCommand(&list, &.{ "-a", "\xC3\xA9t\xC3\xA9", "echo \xE6\x97\xA5\xE6\x9C\xAC" }, 0, true, "");
    try expectCommand(&list, &.{ "-a", "\xF0\x9F\x9A\x80", "git push" }, 0, true, "");
    try expectList(&.{ abb("\xC3\xA9t\xC3\xA9", "echo \xE6\x97\xA5\xE6\x9C\xAC", false), abb("\xF0\x9F\x9A\x80", "git push", false) }, list.slice());
}

test "abbr --add: -g and -U of older fish are accepted and mean nothing" {
    var list = List(Abbr){};
    try expectCommand(&list, &.{ "-a", "-g", "a", "1" }, 0, true, "");
    try expectCommand(&list, &.{ "-aU", "b", "2" }, 0, true, "");
    try expectCommand(&list, &.{ "--add", "--global", "c", "3" }, 0, true, "");
    try expectCommand(&list, &.{ "--add", "--universal", "d", "4" }, 0, true, "");
    try expectList(&.{ abb("a", "1", false), abb("b", "2", false), abb("c", "3", false), abb("d", "4", false) }, list.slice());
}

test "abbr --add: errors" {
    try expectError(&.{"--add"}, "abbr: --add needs a name and an expansion\n");
    try expectError(&.{ "-a", "gco" }, "abbr: --add needs a name and an expansion\n");
    try expectError(&.{"gco"}, "abbr: --add needs a name and an expansion\n");
    try expectError(&.{ "-a", "", "x" }, "abbr: the name cannot be empty\n");
    try expectError(&.{ "-a", "g co", "x" }, "abbr: the name cannot contain whitespace: 'g co'\n");
    try expectError(&.{ "-a", "g\tco", "x" }, "abbr: the name cannot contain whitespace: 'g\tco'\n");
    try expectError(&.{ "-a", "two", "line1\nline2" }, "abbr: the expansion cannot contain a line break\n");
    try expectError(&.{ "-a", "two", "line1\r" }, "abbr: the expansion cannot contain a line break\n");
    // an option abbr does not know is only a word after the name and one more
    try expectError(&.{ "-a", "ll", "-x", "ls" }, "abbr: -x: unknown option\n");
    try expectError(&.{ "ll", "--color", "ls" }, "abbr: --color: unknown option\n");
    // one it does know has to be quoted or come after "--"
    try expectError(&.{ "-a", "ll", "ls", "-la" }, "abbr: cannot combine --add and --list\n");
    try expectError(&.{ "ll", "ls", "-l" }, "abbr: --list takes no arguments\n");
}

test "abbr --position: errors" {
    try expectError(&.{ "-a", "--position", "start", "x", "y" }, "abbr: invalid position 'start': it is command or anywhere\n");
    try expectError(&.{ "-a", "--position=", "x", "y" }, "abbr: invalid position '': it is command or anywhere\n");
    try expectError(&.{ "-a", "-p", "Anywhere", "x", "y" }, "abbr: invalid position 'Anywhere': it is command or anywhere\n");
    try expectError(&.{ "-a", "x", "y", "--position" }, "abbr: --position needs a value: command or anywhere\n");
    try expectError(&.{ "-a", "x", "y", "-p" }, "abbr: --position needs a value: command or anywhere\n");
    try expectError(&.{ "--erase", "--position", "anywhere", "gco" }, "abbr: --position needs --add\n");
    try expectError(&.{ "--position", "anywhere" }, "abbr: --position needs --add\n");
    try expectError(&.{ "--list", "-p", "command" }, "abbr: --position needs --add\n");
    try expectError(&.{ "-a", "-p", "anywhere", "--position", "command", "x", "y" }, "abbr: --position given twice\n");
    try expectError(&.{ "-a", "--position=anywhere", "-panywhere", "x", "y" }, "abbr: --position given twice\n");
    try expectError(&.{ "-a", "-p", "command", "x", "y", "-p", "command" }, "abbr: --position given twice\n");
}

test "abbr --add: after the name and one word, an option abbr does not know is part of the expansion" {
    var list = List(Abbr){};
    try expectCommand(&list, &.{ "e", "emacs", "-nw" }, 0, true, "");
    try expectCommand(&list, &.{ "-a", "gl", "git", "log", "--oneline", "-n", "5", "--graph=x" }, 0, true, "");
    try expectCommand(&list, &.{ "-a", "t", "tar", "-xzf" }, 0, true, "");
    // a letter abbr knows next to one it does not: still the whole word
    try expectCommand(&list, &.{ "d", "dir", "-ax" }, 0, true, "");
    // an option abbr knows still counts there
    try expectCommand(&list, &.{ "m", "more", "-x", "-p", "anywhere", "-g" }, 0, true, "");
    try expectList(&.{
        abb("d", "dir -ax", false),
        abb("e", "emacs -nw", false),
        abb("gl", "git log --oneline -n 5 --graph=x", false),
        abb("m", "more -x", true),
        abb("t", "tar -xzf", false),
    }, list.slice());
    // only when adding: for --erase and the others it stays an error
    try expectError(&.{ "-e", "gco", "L", "-x" }, "abbr: -x: unknown option\n");
    try expectError(&.{ "-q", "gco", "L", "--nope" }, "abbr: --nope: unknown option\n");
    try expectError(&.{ "-r", "gco", "co", "-x" }, "abbr: -x: unknown option\n");
}

// --- abbr --erase

test "abbr --erase: one name or several" {
    var list = listOf(&sample);
    try expectCommand(&list, &.{ "--erase", "gco" }, 0, true, "");
    try expectList(&.{ sample[0], sample[2], sample[3] }, list.slice());
    try expectCommand(&list, &.{ "-e", "L", "main" }, 0, true, "");
    try expectList(&.{sample[2]}, list.slice());
    try expectCommand(&list, &.{ "-e", "--", "gs" }, 0, true, "");
    try testing.expectEqual(@as(usize, 0), list.len);
}

test "abbr --erase: a name that is not there gives exit code 4 and no message, as in fish" {
    var list = listOf(&sample);
    try expectCommand(&list, &.{ "-e", "nope" }, 4, false, "");
    try expectCommand(&list, &.{ "-e", "GCO" }, 4, false, "");
    try expectList(&sample, list.slice());
    // the names that are there still go
    try expectCommand(&list, &.{ "-e", "gco", "nope", "gs" }, 4, true, "");
    try expectList(&.{ sample[0], sample[3] }, list.slice());
}

test "abbr --erase: errors" {
    try expectError(&.{"--erase"}, "abbr: --erase needs a name\n");
    try expectError(&.{"-e"}, "abbr: --erase needs a name\n");
}

// --- abbr --rename

test "abbr --rename: the new name gets the expansion and the position" {
    var list = listOf(&sample);
    try expectCommand(&list, &.{ "--rename", "gco", "co" }, 0, true, "");
    try expectCommand(&list, &.{ "-r", "L", "zz" }, 0, true, "");
    try expectCommand(&list, &.{ "-r", "--", "gs", "-s" }, 0, true, "");
    try expectList(&.{ abb("-s", "git status", false), abb("co", "git checkout", false), sample[3], abb("zz", "| less", true) }, list.slice());
}

test "abbr --rename: errors" {
    try expectError(&.{"--rename"}, "abbr: --rename needs the old name and the new name\n");
    try expectError(&.{ "-r", "gco" }, "abbr: --rename needs the old name and the new name\n");
    try expectError(&.{ "-r", "gco", "a", "b" }, "abbr: --rename needs the old name and the new name\n");
    try expectError(&.{ "-r", "nope", "x" }, "abbr: no abbreviation named 'nope'\n");
    try expectError(&.{ "-r", "GCO", "x" }, "abbr: no abbreviation named 'GCO'\n");
    try expectError(&.{ "-r", "gco", "L" }, "abbr: 'L' already exists, cannot rename 'gco'\n");
    try expectError(&.{ "-r", "gco", "gco" }, "abbr: 'gco' already exists, cannot rename 'gco'\n");
    try expectError(&.{ "-r", "gco", "" }, "abbr: the name cannot be empty\n");
    try expectError(&.{ "-r", "gco", "g c" }, "abbr: the name cannot contain whitespace: 'g c'\n");
}

// --- abbr --show, --list, --query

test "abbr / --show: one line per abbreviation that makes it again, sorted by name" {
    var list = listOf(&.{ sample[3], sample[1], sample[0], sample[2] });
    const want = "abbr -a --position anywhere -- L '| less'\n" ++
        "abbr -a -- gco 'git checkout'\n" ++
        "abbr -a -- gs 'git status'\n" ++
        "abbr -a --position anywhere -- main origin/main\n";
    try expectCommand(&list, &.{}, 0, false, want);
    try expectCommand(&list, &.{"--show"}, 0, false, want);
    try expectCommand(&list, &.{"-s"}, 0, false, want);
    try expectCommand(&list, &.{"--"}, 0, false, want);
    var none = List(Abbr){};
    try expectCommand(&none, &.{}, 0, false, "");
    try expectCommand(&none, &.{"--show"}, 0, false, "");
}

test "abbr --show: what zap would not read back bare is quoted" {
    var list = listOf(&.{
        abb("e", "", false),
        abb("it's", "echo it's", false),
        abb("p", "cd C:\\Users\\me", false),
        abb("q", "say \"hi\"", false),
        abb("v", "%PATH%", false),
        abb("w", "C:\\tools\\x.exe", false),
        abb("\xC3\xA9t\xC3\xA9", "\xE6\x97\xA5\xE6\x9C\xAC", true),
    });
    try expectCommand(&list, &.{"--show"}, 0, false, "abbr -a -- e ''\n" ++
        "abbr -a -- 'it'\"'\"'s' 'echo it'\"'\"'s'\n" ++
        "abbr -a -- p 'cd C:\\Users\\me'\n" ++
        "abbr -a -- q 'say \"hi\"'\n" ++
        "abbr -a -- v '%PATH%'\n" ++
        "abbr -a -- w C:\\tools\\x.exe\n" ++
        "abbr -a --position anywhere -- \xC3\xA9t\xC3\xA9 \xE6\x97\xA5\xE6\x9C\xAC\n");
}

test "abbr --show: zap's own parser turns every line back into the abbreviation" {
    const exec = @import("exec.zig");
    const want = [_]Abbr{
        abb("-x", "--erase -- -p", false),
        abb("L", "| less", true),
        abb("e", "", false),
        abb("it's", "echo it's > 'a b' < \"c\"", true),
        abb("p", "cd C:\\Program Files\\", false),
        abb("pad", " two\ttabs ", false),
        abb("\xC3\xA9t\xC3\xA9", "\xE6\x97\xA5\xE6\x9C\xAC", true),
    };
    var list = listOf(&want);
    var shown = List(u8){};
    _ = command(&list, &.{}, &shown);
    var back = List(Abbr){};
    var lines = std.mem.tokenizeScalar(u8, shown.slice(), '\n');
    while (lines.next()) |line| {
        const parsed = exec.parseLine(line);
        try testing.expect(parsed.ok);
        try testing.expectEqual(@as(usize, 1), parsed.stages.len);
        const argv = parsed.stages.slice()[0].argv.slice();
        try testing.expectEqualStrings("abbr", argv[0]);
        try expectCommand(&back, argv[1..], 0, true, "");
    }
    try expectList(&want, back.slice());
}

test "abbr --list: the names, sorted, one per line" {
    var list = listOf(&.{ sample[3], sample[1], sample[0], sample[2] });
    try expectCommand(&list, &.{"--list"}, 0, false, "L\ngco\ngs\nmain\n");
    try expectCommand(&list, &.{"-l"}, 0, false, "L\ngco\ngs\nmain\n");
    var none = List(Abbr){};
    try expectCommand(&none, &.{"-l"}, 0, false, "");
}

test "abbr --show / --list: errors" {
    try expectError(&.{ "--show", "gco" }, "abbr: --show takes no arguments\n");
    try expectError(&.{ "-s", "x", "y" }, "abbr: --show takes no arguments\n");
    try expectError(&.{ "--list", "gco" }, "abbr: --list takes no arguments\n");
    try expectError(&.{ "-l", "--", "-l" }, "abbr: --list takes no arguments\n");
}

test "abbr --query: exit code 0 when one of the names is an abbreviation, else 1, and no output" {
    var list = listOf(&sample);
    try expectCommand(&list, &.{ "--query", "gco" }, 0, false, "");
    try expectCommand(&list, &.{ "-q", "L" }, 0, false, "");
    try expectCommand(&list, &.{ "-q", "nope", "gs" }, 0, false, "");
    try expectCommand(&list, &.{ "-q", "--", "main" }, 0, false, "");
    try expectCommand(&list, &.{ "-q", "nope" }, 1, false, "");
    try expectCommand(&list, &.{ "-q", "GCO" }, 1, false, "");
    try expectCommand(&list, &.{ "-q", "gc" }, 1, false, "");
    try expectCommand(&list, &.{ "-q", "nope", "nada" }, 1, false, "");
    try expectCommand(&list, &.{"-q"}, 1, false, "");
    try expectList(&sample, list.slice());
}

// --- options in general

test "abbr: two different actions cannot be combined, the same one twice can" {
    try expectError(&.{ "--add", "--erase", "x", "y" }, "abbr: cannot combine --add and --erase\n");
    try expectError(&.{ "-e", "x", "-a" }, "abbr: cannot combine --erase and --add\n");
    try expectError(&.{ "-s", "--list" }, "abbr: cannot combine --show and --list\n");
    try expectError(&.{"-ql"}, "abbr: cannot combine --query and --list\n");
    try expectError(&.{ "--rename", "-q", "a", "b" }, "abbr: cannot combine --rename and --query\n");
    var list = List(Abbr){};
    try expectCommand(&list, &.{ "-a", "--add", "-aa", "x", "y" }, 0, true, "");
    try expectList(&.{abb("x", "y", false)}, list.slice());
}

test "abbr: unknown options, and the ones of fish that zap does not have" {
    try expectError(&.{"--nope"}, "abbr: --nope: unknown option\n");
    try expectError(&.{ "-a", "-x", "a", "b" }, "abbr: -x: unknown option\n");
    try expectError(&.{ "-az", "a", "b" }, "abbr: -z: unknown option\n");
    try expectError(&.{"--Add"}, "abbr: --Add: unknown option\n");
    try expectError(&.{"--position-x=1"}, "abbr: --position-x=1: unknown option\n");
    try expectError(&.{"--show=all"}, "abbr: --show takes no value\n");
    try expectError(&.{ "-a", "--regex", "x.*", "a", "b" }, "abbr: --regex is not supported\n");
    try expectError(&.{ "-a", "--regex=x.*", "a", "b" }, "abbr: --regex is not supported\n");
    try expectError(&.{ "-a", "--function", "f", "a" }, "abbr: --function is not supported\n");
    try expectError(&.{ "-a", "-f", "f", "a" }, "abbr: --function is not supported\n");
    try expectError(&.{ "-a", "--set-cursor", "a", "b % c" }, "abbr: --set-cursor is not supported\n");
    try expectError(&.{ "-a", "--set-cursor=!", "a", "b ! c" }, "abbr: --set-cursor is not supported\n");
}

test "abbr --help: the usage, and nothing changes" {
    var list = listOf(&sample);
    try expectCommand(&list, &.{"--help"}, 0, false, usage);
    try expectCommand(&list, &.{ "-h", "-a", "x", "y" }, 0, false, usage);
    try expectList(&sample, list.slice());
    try testing.expectEqualStrings("abbr [--add] [--position command|anywhere] [--] NAME EXPANSION...\n" ++
        "abbr --erase NAME...\n" ++
        "abbr --rename OLD NEW\n" ++
        "abbr [--show]          every abbreviation, as the command that makes it\n" ++
        "abbr --list            the names\n" ++
        "abbr --query NAME...   exit code 0 when one of them is an abbreviation\n", usage);
}

// --- expandAt

test "expandAt: the first word of the line expands, whatever its position setting" {
    try expectExpandedAtEnd(&sample, "gco", "git checkout");
    try expectExpandedAtEnd(&sample, "  gs", "  git status");
    try expectExpandedAtEnd(&sample, "\tmain", "\torigin/main");
    try expectExpandedAtEnd(&sample, "L", "| less");
}

test "expandAt: the first word after a pipe is a command too" {
    try expectExpandedAtEnd(&sample, "dir | gco", "dir | git checkout");
    try expectExpandedAtEnd(&sample, "dir |gs", "dir |git status");
    try expectExpandedAtEnd(&sample, "dir|gs", "dir|git status");
    try expectExpandedAtEnd(&sample, "a | b c | main", "a | b c | origin/main");
}

test "expandAt: as an argument only an 'anywhere' abbreviation expands" {
    try expectExpandedAtEnd(&sample, "git push main", "git push origin/main");
    try expectExpandedAtEnd(&sample, "dir L", "dir | less");
    try expectExpandedAtEnd(&sample, "a | b main", "a | b origin/main");
    try expectExpandedAtEnd(&sample, "echo hi > main", "echo hi > origin/main");
    try expectExpandedAtEnd(&sample, "sort <main", "sort <origin/main");
    try expectUntouched(&sample, "echo gco", 8);
    try expectUntouched(&sample, "git gs", 6);
    try expectUntouched(&sample, "a | b gco", 9);
    try expectUntouched(&sample, "echo hi > gco", 13);
}

test "expandAt: names match exactly" {
    try expectUntouched(&sample, "GCO", 3);
    try expectUntouched(&sample, "Gco", 3);
    try expectUntouched(&sample, "l", 1);
    try expectUntouched(&sample, "gc", 2);
    try expectUntouched(&sample, "gcoo", 4);
    try expectUntouched(&sample, "xgco", 4);
    try expectUntouched(&sample, "echo Main", 9);
    try expectUntouched(&.{}, "gco", 3);
}

test "expandAt: text after the cursor is kept, and the cursor ends up after the expansion" {
    try expectExpanded(&sample, "gco main", 3, "git checkout main", 12);
    try expectExpanded(&sample, "gco  ", 3, "git checkout  ", 12);
    try expectExpanded(&sample, "gco\tx", 3, "git checkout\tx", 12);
    try expectExpanded(&sample, "gco| more", 3, "git checkout| more", 12);
    try expectExpanded(&sample, "gco> out.txt", 3, "git checkout> out.txt", 12);
    try expectExpanded(&sample, "gco<in", 3, "git checkout<in", 12);
    try expectExpanded(&sample, "dir | gs | more", 8, "dir | git status | more", 16);
    try expectExpanded(&sample, "git push main --force", 13, "git push origin/main --force", 20);
    // the word after the cursor is nothing to it, abbreviation or not
    try expectExpanded(&sample, "gs gco", 2, "git status gco", 10);
}

test "expandAt: a cursor in the middle of a word expands nothing" {
    try expectUntouched(&sample, "gco", 2);
    try expectUntouched(&sample, "gco", 1);
    try expectUntouched(&sample, "gcox", 3);
    try expectUntouched(&sample, "gs-all", 2);
    try expectUntouched(&sample, "gco\"x\"", 3);
    try expectUntouched(&sample, "gco'x'", 3);
    try expectUntouched(&sample, "git push main2", 13);
}

test "expandAt: a cursor on whitespace, after an operator or at the start expands nothing" {
    try expectUntouched(&sample, "gco ", 4);
    try expectUntouched(&sample, "gco  x", 4);
    try expectUntouched(&sample, "gco\t", 4);
    try expectUntouched(&sample, "gco |", 5);
    try expectUntouched(&sample, "gco | ", 6);
    try expectUntouched(&sample, "gco >", 5);
    try expectUntouched(&sample, "gco <", 5);
    try expectUntouched(&sample, "gco", 0);
    try expectUntouched(&sample, " gco", 0);
    try expectUntouched(&sample, "", 0);
    // past the end of the line: nothing, and no crash
    try expectUntouched(&sample, "gco", 4);
}

test "expandAt: a quoted or partly quoted word never expands" {
    try expectUntouched(&sample, "\"gco\"", 5);
    try expectUntouched(&sample, "'gco'", 5);
    try expectUntouched(&sample, "\"gco", 4);
    try expectUntouched(&sample, "'gco", 4);
    try expectUntouched(&sample, "g\"co\"", 5);
    try expectUntouched(&sample, "g'c'o", 5);
    try expectUntouched(&sample, "gc\"\"o", 5);
    try expectUntouched(&sample, "\"\"gco", 5);
    try expectUntouched(&sample, "git push 'main'", 15);
    try expectUntouched(&sample, "git push \"main", 14);
    try expectUntouched(&sample, "git push ma\"in\"", 15);
    // inside an open quote a blank does not start a word
    try expectUntouched(&sample, "echo \"a main", 12);
    try expectUntouched(&sample, "echo 'gs | gco", 14);
    // not even when an abbreviation has that very name, quotes and all
    const odd = [_]Abbr{ abb("\"gco\"", "x", true), abb("'gs'", "x", true), abb("it's", "x", true), abb("m\"a\"in", "x", true) };
    try expectUntouched(&odd, "\"gco\"", 5);
    try expectUntouched(&odd, "'gs'", 4);
    try expectUntouched(&odd, "it's", 4);
    try expectUntouched(&odd, "echo m\"a\"in", 11);
    // a quoted word earlier in the line changes nothing for this one
    try expectExpandedAtEnd(&sample, "echo \"a b\" main", "echo \"a b\" origin/main");
    try expectExpandedAtEnd(&sample, "'my tool' | gco", "'my tool' | git checkout");
}

test "expandAt: names that are not ASCII, with the cursor counted in bytes" {
    const list = [_]Abbr{
        abb("\xC3\xA9t\xC3\xA9", "echo \xE6\x97\xA5\xE6\x9C\xAC", false),
        abb("\xF0\x9F\x9A\x80", "--force-with-lease", true),
    };
    try expectExpanded(&list, "\xC3\xA9t\xC3\xA9", 5, "echo \xE6\x97\xA5\xE6\x9C\xAC", 11);
    try expectExpanded(&list, "\xC3\xA9t\xC3\xA9 x", 5, "echo \xE6\x97\xA5\xE6\x9C\xAC x", 11);
    try expectExpanded(&list, "caf\xC3\xA9 | \xC3\xA9t\xC3\xA9", 13, "caf\xC3\xA9 | echo \xE6\x97\xA5\xE6\x9C\xAC", 19);
    try expectExpanded(&list, "git push \xF0\x9F\x9A\x80 now", 13, "git push --force-with-lease now", 27);
    // a cursor inside the name, even between the bytes of one letter
    try expectUntouched(&list, "\xC3\xA9t\xC3\xA9", 4);
    try expectUntouched(&list, "\xC3\xA9t\xC3\xA9", 3);
    // e without its accent is another name
    try expectUntouched(&list, "ete", 3);
}

test "expandAt: an expansion may be empty, hold operators, or be longer than the line" {
    const list = [_]Abbr{ abb("both", "2>&1 | more", true), abb("e", "", false), abb("x", "x x", false) };
    try expectExpanded(&list, "e rest", 1, " rest", 0);
    try expectExpandedAtEnd(&list, "build both", "build 2>&1 | more");
    // the result is not expanded again
    try expectExpandedAtEnd(&list, "x", "x x");
}

test "expandAt: the result is the caller's own copy" {
    var list = listOf(&sample);
    const got = expandIn(list.slice(), "gco x", 3) orelse return error.TestExpectedAnExpansion;
    defer common.a.free(got.text);
    try testing.expect(drop(&list, "gco"));
    try testing.expectEqualStrings("git checkout x", got.text);
}

// --- the lookups, on the cached list

// Puts these into the cache as if they had just been read, and takes them out
// again: off Windows the lookups never look further than the cache.
const Cached = struct {
    fn set(specs: []const Abbr) void {
        clear(&items);
        for (specs) |s| put(&items, s.name, s.expansion, s.anywhere);
        rebuildNames();
    }
    fn reset() void {
        clear(&items);
        rebuildNames();
        fresh = false;
    }
};

test "find / names / expandAt: answer from the list in memory" {
    if (testing_helpers.onWindows) return error.SkipZigTest; // there the file decides: see below
    Cached.set(&.{ sample[1], sample[0], sample[3] });
    defer Cached.reset();
    try expectList(&.{sample[1]}, &.{find("gco") orelse return error.TestExpectedAnAbbr});
    try expectList(&.{sample[0]}, &.{find("L") orelse return error.TestExpectedAnAbbr});
    try testing.expect(find("gs") == null);
    try testing.expect(find("GCO") == null);
    const got = names();
    try testing.expectEqual(@as(usize, 3), got.len);
    try testing.expectEqualStrings("L", got[0]);
    try testing.expectEqualStrings("gco", got[1]);
    try testing.expectEqualStrings("main", got[2]);
    const ex = expandAt("gco main", 3) orelse return error.TestExpectedAnExpansion;
    try testing.expectEqualStrings("git checkout main", ex.text);
    try testing.expectEqual(@as(usize, 12), ex.cursor);
    try testing.expect(expandAt("echo gco", 8) == null);
}

test "find / names / expandAt: nothing when there are no abbreviations" {
    if (testing_helpers.onWindows) return error.SkipZigTest;
    Cached.reset();
    try testing.expect(find("gco") == null);
    try testing.expectEqual(@as(usize, 0), names().len);
    try testing.expect(expandAt("gco", 3) == null);
}

test "sameStamp: time and size both, and 'no file' only equals 'no file'" {
    const s = win.FileStamp{ .time = 5, .size = 10 };
    try testing.expect(sameStamp(null, null));
    try testing.expect(sameStamp(s, s));
    try testing.expect(sameStamp(s, .{ .time = 5, .size = 10 }));
    try testing.expect(!sameStamp(s, .{ .time = 6, .size = 10 }));
    try testing.expect(!sameStamp(s, .{ .time = 5, .size = 11 }));
    try testing.expect(!sameStamp(s, null));
    try testing.expect(!sameStamp(null, s));
}

// --- with the real file (Windows only) ------------------------------------------

// A config folder of our own for one test, and a cache that knows nothing.
//     const box = Box.start();
//     defer box.finish();
const Box = struct {
    cfg: []u8,
    before: ?[]const u8,

    fn start() Box {
        const cfg = testing_helpers.tempDir("abbr");
        const before = common.testConfigDir;
        common.testConfigDir = cfg;
        forget();
        return .{ .cfg = cfg, .before = before };
    }

    fn finish(self: Box) void {
        common.testConfigDir = self.before;
        forget();
        testing_helpers.removeTree(self.cfg);
    }

    // what a shell does at startup: it has read nothing yet
    fn forget() void {
        clear(&items);
        rebuildNames();
        fresh = false;
    }

    fn fileText(self: Box) []const u8 {
        _ = self;
        return win.readFileAlloc(common.abbrFile(), common.a) orelse "(no file)";
    }
};

const Ran = struct { rc: i32, out: []u8 };

fn runAbbr(args: []const []const u8) Ran {
    var argv = List([]const u8){};
    argv.append("abbr");
    argv.appendSlice(args);
    var cap = testing_helpers.Capture.start();
    const rc = run(argv.slice(), cap.sink());
    return .{ .rc = rc, .out = cap.finish() };
}

fn expectRan(want_rc: i32, want_out: []const u8, got: Ran) !void {
    try testing.expectEqualStrings(want_out, got.out);
    try testing.expectEqual(want_rc, got.rc);
}

test "run: with no file there are no abbreviations, and looking makes no file" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Box.start();
    defer box.finish();
    try expectRan(0, "", runAbbr(&.{}));
    try expectRan(0, "", runAbbr(&.{"--list"}));
    try expectRan(1, "", runAbbr(&.{ "-q", "gco" }));
    try expectRan(4, "", runAbbr(&.{ "-e", "gco" }));
    try testing.expect(find("gco") == null);
    try testing.expectEqual(@as(usize, 0), names().len);
    try testing.expect(expandAt("gco", 3) == null);
    try testing.expect(!win.fileExists(common.abbrFile(), common.a));
}

test "run: add, show, list, query, rename, erase - each one lands in the file" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Box.start();
    defer box.finish();
    try expectRan(0, "", runAbbr(&.{ "-a", "gco", "git", "checkout" }));
    try testing.expectEqualStrings("gco\tcommand\tgit checkout\n", box.fileText());
    try expectRan(0, "", runAbbr(&.{ "-a", "--position", "anywhere", "L", "| less" }));
    try expectRan(0, "", runAbbr(&.{ "\xC3\xA9t\xC3\xA9", "echo \xE6\x97\xA5\xE6\x9C\xAC" }));
    try testing.expectEqualStrings("L\tanywhere\t| less\n" ++
        "gco\tcommand\tgit checkout\n" ++
        "\xC3\xA9t\xC3\xA9\tcommand\techo \xE6\x97\xA5\xE6\x9C\xAC\n", box.fileText());

    try expectRan(0, "abbr -a --position anywhere -- L '| less'\n" ++
        "abbr -a -- gco 'git checkout'\n" ++
        "abbr -a -- \xC3\xA9t\xC3\xA9 'echo \xE6\x97\xA5\xE6\x9C\xAC'\n", runAbbr(&.{}));
    try expectRan(0, "L\ngco\n\xC3\xA9t\xC3\xA9\n", runAbbr(&.{"-l"}));
    try expectRan(0, "", runAbbr(&.{ "-q", "gco" }));
    try expectRan(1, "", runAbbr(&.{ "-q", "nope" }));

    // the lookups see what the builtin just did
    try testing.expectEqualStrings("git checkout", (find("gco") orelse return error.TestExpectedAnAbbr).expansion);
    try testing.expectEqual(@as(usize, 3), names().len);
    try testing.expectEqualStrings("\xC3\xA9t\xC3\xA9", names()[2]);
    const ex = expandAt("dir L", 5) orelse return error.TestExpectedAnExpansion;
    try testing.expectEqualStrings("dir | less", ex.text);
    try testing.expectEqual(@as(usize, 10), ex.cursor);

    try expectRan(0, "", runAbbr(&.{ "-a", "gco", "git commit" }));
    try expectRan(0, "", runAbbr(&.{ "-r", "L", "LL" }));
    try expectRan(0, "", runAbbr(&.{ "-e", "\xC3\xA9t\xC3\xA9" }));
    try testing.expectEqualStrings("LL\tanywhere\t| less\ngco\tcommand\tgit commit\n", box.fileText());
    try testing.expectEqualStrings("git commit", (find("gco") orelse return error.TestExpectedAnAbbr).expansion);
    try testing.expect(find("L") == null);
    try testing.expect(find("\xC3\xA9t\xC3\xA9") == null);
    try testing.expect((find("LL") orelse return error.TestExpectedAnAbbr).anywhere);

    try expectRan(0, "", runAbbr(&.{ "-e", "LL", "gco" }));
    try testing.expectEqualStrings("", box.fileText());
    try testing.expectEqual(@as(usize, 0), names().len);
}

test "run: an error prints one line, returns 2 and leaves the file alone" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Box.start();
    defer box.finish();
    try expectRan(0, "", runAbbr(&.{ "-a", "gco", "git checkout" }));
    try expectRan(2, "abbr: the name cannot contain whitespace: 'g co'\n", runAbbr(&.{ "-a", "g co", "x" }));
    try expectRan(2, "abbr: --regex is not supported\n", runAbbr(&.{ "-a", "--regex", "x", "a", "b" }));
    try expectRan(2, "abbr: no abbreviation named 'nope'\n", runAbbr(&.{ "-r", "nope", "x" }));
    try expectRan(2, "abbr: --nope: unknown option\n", runAbbr(&.{"--nope"}));
    try testing.expectEqualStrings("gco\tcommand\tgit checkout\n", box.fileText());
}

test "run: abbreviations are still there after a restart" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Box.start();
    defer box.finish();
    try expectRan(0, "", runAbbr(&.{ "-a", "gco", "git checkout" }));
    try expectRan(0, "", runAbbr(&.{ "-a", "-p", "anywhere", "main", "origin/main" }));
    Box.forget(); // a new shell: nothing in memory
    try testing.expectEqualStrings("git checkout", (find("gco") orelse return error.TestExpectedAnAbbr).expansion);
    Box.forget();
    const ex = expandAt("git push main", 13) orelse return error.TestExpectedAnExpansion;
    try testing.expectEqualStrings("git push origin/main", ex.text);
    Box.forget();
    try testing.expectEqual(@as(usize, 2), names().len);
    Box.forget();
    try expectRan(0, "abbr -a -- gco 'git checkout'\nabbr -a --position anywhere -- main origin/main\n", runAbbr(&.{"--show"}));
}

test "run: a file written by hand is read, bad lines and all, and tidied on the next change" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Box.start();
    defer box.finish();
    testing_helpers.writeFile(common.abbrFile(), "\xEF\xBB\xBFgs\tcommand\tgit status\r\nnot a line\r\nL\tanywhere\t| less\r\n");
    try expectRan(0, "L\ngs\n", runAbbr(&.{"-l"}));
    try expectRan(0, "", runAbbr(&.{ "-a", "a", "b" }));
    try testing.expectEqualStrings("L\tanywhere\t| less\na\tcommand\tb\ngs\tcommand\tgit status\n", box.fileText());
}

test "two shells: what another shell writes is seen by the lookups without a restart" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Box.start();
    defer box.finish();
    try expectRan(0, "", runAbbr(&.{ "-a", "gco", "git checkout" }));
    try testing.expect(find("gs") == null);
    // the other shell adds one: the file is longer now
    testing_helpers.writeFile(common.abbrFile(), "gco\tcommand\tgit checkout\ngs\tcommand\tgit status\n");
    try testing.expectEqualStrings("git status", (find("gs") orelse return error.TestExpectedAnAbbr).expansion);
    try testing.expectEqual(@as(usize, 2), names().len);
    const ex = expandAt("gs", 2) orelse return error.TestExpectedAnExpansion;
    try testing.expectEqualStrings("git status", ex.text);
    // ... erases one
    testing_helpers.writeFile(common.abbrFile(), "gs\tcommand\tgit status\n");
    try testing.expect(find("gco") == null);
    try testing.expect(expandAt("gco", 3) == null);
    try testing.expectEqual(@as(usize, 1), names().len);
    // ... and removes the file
    testing_helpers.removeFile(common.abbrFile());
    try testing.expect(find("gs") == null);
    try testing.expectEqual(@as(usize, 0), names().len);
}

test "two shells: a change here keeps what the other shell wrote in the meantime" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Box.start();
    defer box.finish();
    try expectRan(0, "", runAbbr(&.{ "-a", "gco", "git checkout" }));
    try testing.expect(find("gco") != null); // this shell has the list in memory
    testing_helpers.writeFile(common.abbrFile(), "gco\tcommand\tgit checkout\ngs\tcommand\tgit status\n");
    // no lookup in between: the builtin reads the file itself
    try expectRan(0, "", runAbbr(&.{ "-a", "L", "less" }));
    try testing.expectEqualStrings("L\tcommand\tless\ngco\tcommand\tgit checkout\ngs\tcommand\tgit status\n", box.fileText());
    testing_helpers.writeFile(common.abbrFile(), "gs\tcommand\tgit status\nzz\tanywhere\tsleep\n");
    try expectRan(0, "", runAbbr(&.{ "-r", "gs", "st" }));
    try testing.expectEqualStrings("st\tcommand\tgit status\nzz\tanywhere\tsleep\n", box.fileText());
    testing_helpers.writeFile(common.abbrFile(), "st\tcommand\tgit status\n");
    try expectRan(4, "", runAbbr(&.{ "-e", "zz" }));
    try testing.expectEqualStrings("st\tcommand\tgit status\n", box.fileText());
}

test "run: a file that cannot be read is an error, and is not replaced" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Box.start();
    defer box.finish();
    // a folder where the file should be: it exists and cannot be read
    win.makeDir(common.abbrFile(), common.a);
    const message = common.concat(&.{ "abbr: cannot read ", common.abbrFile(), "\n" });
    try expectRan(1, message, runAbbr(&.{ "-a", "gco", "git checkout" }));
    try expectRan(1, message, runAbbr(&.{}));
    try testing.expect(win.isDirectory(common.abbrFile(), common.a));
    try testing.expect(find("gco") == null);
}

test "fileStamp: nothing for a missing file or a folder; size and time for a file" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("stamp");
    defer testing_helpers.removeTree(dir);
    const file = testing_helpers.join(dir, "f.txt");
    try testing.expect(win.fileStamp(file, common.a) == null);
    try testing.expect(win.fileStamp(dir, common.a) == null);
    testing_helpers.writeFile(file, "12345");
    const one = win.fileStamp(file, common.a) orelse return error.TestExpectedAStamp;
    try testing.expectEqual(@as(u64, 5), one.size);
    try testing.expect(one.time != 0);
    // asking again changes nothing
    try testing.expect(sameStamp(one, win.fileStamp(file, common.a)));
    testing_helpers.writeFile(file, "1234567");
    const two = win.fileStamp(file, common.a) orelse return error.TestExpectedAStamp;
    try testing.expectEqual(@as(u64, 7), two.size);
    try testing.expect(two.time >= one.time);
    try testing.expect(!sameStamp(one, two));
}
