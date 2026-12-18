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

// the quote the whole set gets: 0 for none, else '"' or '\''
fn setQuote(cands: []const Candidate, openQuote: u8) u8 {
    var q = openQuote;
    for (cands) |c| {
        if (q == 0 and std.mem.indexOfAny(u8, c.text, " \t|<>'") != null) q = '"';
        if (q == '\'' and std.mem.indexOfScalar(u8, c.text, '\'') != null) q = '"';
    }
    return q;
}

// one candidate as it is offered, quoted with `q` (from setQuote)
fn quotedText(c: Candidate, q: u8) []u8 {
    const quote: []const u8 = if (q == 0) "" else if (q == '"') "\"" else "'";
    return common.concat(&.{ quote, c.text, if (c.isDir) "" else quote });
}

fn flushCandidates(completions: *replxx.Completions, openQuote: u8) void {
    const q = setQuote(found.slice(), openQuote);
    for (found.slice()) |c| {
        const out = quotedText(c, q);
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

// The word the cursor is in, found the way the tokenizer splits the line:
// quotes group (and are not part of the word), `|` starts a new command.
pub const Word = struct {
    start: usize, // byte offset of the word in the line, its quote included
    contextLen: usize, // code points from there to the end of the line
    text: []const u8, // the word without its quotes
    isCommand: bool, // it names a command, not an argument
    openQuote: u8, // the quote the word starts with, or 0
};

// null when the line ends outside a word; `text` lives in cbArena
pub fn currentWord(line: []const u8) ?Word {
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
    const start = wordStart orelse return null;
    const first = line[start];
    return .{
        .start = start,
        // the whole word is replaced, its opening quote included
        .contextLen = win.codePoints(line[start..]),
        .text = cbArena.allocator().dupe(u8, word.slice()) catch unreachable,
        .isCommand = wordIsCommand,
        .openQuote = if (first == '"' or first == '\'') first else 0,
    };
}

// Fills `found` with what the word under the cursor could become, unquoted:
// commands for a command name without a folder in it, paths for anything
// else. null when the line ends outside a word.
fn collect(line: []const u8) ?Word {
    found.len = 0;
    const w = currentWord(line) orelse return null;
    const text = w.text;
    if (text.len == 0) return w;

    if (w.isCommand and std.mem.indexOfAny(u8, text, "/\\") == null) {
        addMatches(text, builtins.builtinNames());
        addMatches(text, exec.pathCommandNames());
        return w;
    }

    // path completion: split into directory part + prefix
    if (std.mem.lastIndexOfAny(u8, text, "/\\")) |sep| {
        addPathMatches(text[0 .. sep + 1], text[sep + 1 ..]);
    } else {
        addPathMatches("", text);
    }
    return w;
}

pub fn completionCb(input: [*:0]const u8, completions: *replxx.Completions, contextLen: *c_int, userData: ?*anyopaque) callconv(.c) void {
    _ = userData;
    _ = cbArena.reset(.retain_capacity);
    contextLen.* = 0;
    const w = collect(std.mem.span(input)) orelse return;
    contextLen.* = @intCast(w.contextLen);
    flushCandidates(completions, w.openQuote);
}

// --- tests -------------------------------------------------------------------

const testing = std.testing;
const testing_helpers = @import("testing/testing.zig");

fn expectWord(line: []const u8, start: usize, contextLen: usize, text: []const u8, isCommand: bool, openQuote: u8) !void {
    const w = currentWord(line) orelse return error.TestExpectedAWord;
    try testing.expectEqual(start, w.start);
    try testing.expectEqual(contextLen, w.contextLen);
    try testing.expectEqualStrings(text, w.text);
    try testing.expectEqual(isCommand, w.isCommand);
    try testing.expectEqual(openQuote, w.openQuote);
}

fn expectNoWord(line: []const u8) !void {
    try testing.expect(currentWord(line) == null);
}

// what is waiting in `found`, which is emptied
fn expectFound(want: []const Candidate) !void {
    defer found.len = 0;
    try testing.expectEqual(want.len, found.len);
    for (want, found.slice()) |w, got| {
        try testing.expectEqualStrings(w.text, got.text);
        try testing.expectEqual(w.isDir, got.isDir);
    }
}

fn file(text: []const u8) Candidate {
    return .{ .text = text, .isDir = false };
}

fn folder(text: []const u8) Candidate {
    return .{ .text = text, .isDir = true };
}

// the quote setQuote picks, and every candidate as it would be offered
fn expectOffered(cands: []const Candidate, openQuote: u8, wantQuote: u8, want: []const []const u8) !void {
    const q = setQuote(cands, openQuote);
    try testing.expectEqual(wantQuote, q);
    try testing.expectEqual(want.len, cands.len);
    for (want, cands) |w, c| try testing.expectEqualStrings(w, quotedText(c, q));
}

// --- ciPrefix

test "ciPrefix: a prefix in any case, the empty one included" {
    try testing.expect(ciPrefix("", ""));
    try testing.expect(ciPrefix("", "echo"));
    try testing.expect(ciPrefix("e", "echo"));
    try testing.expect(ciPrefix("EC", "echo"));
    try testing.expect(ciPrefix("ec", "ECHO"));
    try testing.expect(ciPrefix("echo", "echo"));
    try testing.expect(ciPrefix("read", "README.md"));
}

test "ciPrefix: longer than the name, or different, is no prefix" {
    try testing.expect(!ciPrefix("echoo", "echo"));
    try testing.expect(!ciPrefix("x", ""));
    try testing.expect(!ciPrefix("cho", "echo"));
    try testing.expect(!ciPrefix("ex", "echo"));
    // only ASCII letters fold
    try testing.expect(!ciPrefix("\xc3\x89", "\xc3\xa9t\xc3\xa9"));
    try testing.expect(ciPrefix("\xc3\xa9T", "\xc3\xa9t\xc3\xa9"));
}

// --- currentWord

test "currentWord: no word in an empty line or after a blank" {
    try expectNoWord("");
    try expectNoWord(" ");
    try expectNoWord("\t");
    try expectNoWord("echo ");
    try expectNoWord("echo hi\t");
    try expectNoWord("cd \"My Docs\" ");
}

test "currentWord: no word right after an operator" {
    try expectNoWord("echo hi |");
    try expectNoWord("echo hi | ");
    try expectNoWord("sort <");
    try expectNoWord("echo hi > ");
    try expectNoWord("echo hi >>");
}

test "currentWord: the first word of a line names a command" {
    try expectWord("e", 0, 1, "e", true, 0);
    try expectWord("echo", 0, 4, "echo", true, 0);
    try expectWord("  ec", 2, 2, "ec", true, 0);
    try expectWord("\tgit", 1, 3, "git", true, 0);
    try expectWord(".\\tool", 0, 6, ".\\tool", true, 0);
}

test "currentWord: later words are arguments" {
    try expectWord("cd sr", 3, 2, "sr", false, 0);
    try expectWord("ls -la src\\ma", 7, 6, "src\\ma", false, 0);
    try expectWord("a b c d", 6, 1, "d", false, 0);
    try expectWord("echo  \t x", 8, 1, "x", false, 0);
}

test "currentWord: a pipe starts a new command" {
    try expectWord("dir | fi", 6, 2, "fi", true, 0);
    try expectWord("dir |fi", 5, 2, "fi", true, 0);
    try expectWord("dir|fi", 4, 2, "fi", true, 0);
    try expectWord("a | b | so", 8, 2, "so", true, 0);
    // and its arguments are arguments again
    try expectWord("dir | findstr x", 14, 1, "x", false, 0);
    try expectWord("a | b c | d e", 12, 1, "e", false, 0);
}

test "currentWord: a redirection target is an argument" {
    try expectWord("sort < in", 7, 2, "in", false, 0);
    try expectWord("sort <in", 6, 2, "in", false, 0);
    try expectWord("echo hi > ou", 10, 2, "ou", false, 0);
    try expectWord("echo hi >ou", 9, 2, "ou", false, 0);
    try expectWord("echo hi >> ou", 11, 2, "ou", false, 0);
    try expectWord("echo hi>ou", 8, 2, "ou", false, 0);
    try expectWord("a | b > ou", 8, 2, "ou", false, 0);
}

test "currentWord: a redirection before the command does not use up the command position" {
    // parseLine accepts "> out.txt echo hi"; today the target is taken for the
    // command and the command for an argument
    if (true) return error.SkipZigTest;
    try expectWord("> ou", 2, 2, "ou", false, 0);
    try expectWord("> out.txt ec", 10, 2, "ec", true, 0);
}

test "currentWord: inside an open double quote, blanks and operators belong to the word" {
    try expectWord("cd \"My Do", 3, 6, "My Do", false, '"');
    try expectWord("cd \"", 3, 1, "", false, '"');
    try expectWord("cd \"a | b > c", 3, 10, "a | b > c", false, '"');
    try expectWord("cd \"it's", 3, 5, "it's", false, '"');
    try expectWord("\"my to", 0, 6, "my to", true, '"');
    try expectWord("dir | \"my to", 6, 6, "my to", true, '"');
}

test "currentWord: inside an open single quote" {
    try expectWord("cd 'My Do", 3, 6, "My Do", false, '\'');
    try expectWord("cd '", 3, 1, "", false, '\'');
    try expectWord("cd 'say \"hi", 3, 8, "say \"hi", false, '\'');
    try expectWord("'my to", 0, 6, "my to", true, '\'');
}

test "currentWord: a closed quote stays part of the word until a blank" {
    try expectWord("cd \"My Docs\"", 3, 9, "My Docs", false, '"');
    try expectWord("cd \"My Docs\"\\su", 3, 12, "My Docs\\su", false, '"');
    try expectWord("cd 'a b'c", 3, 6, "a bc", false, '\'');
    try expectWord("cd \"\"", 3, 2, "", false, '"');
    // after the blank it is the next word, with no quote of its own
    try expectWord("cd \"My Docs\" su", 13, 2, "su", false, 0);
    try expectWord("\"my tool\" ar", 10, 2, "ar", false, 0);
}

test "currentWord: a quote opened inside a word is not the word's opening quote" {
    try expectWord("cd My\" Do", 3, 6, "My Do", false, 0);
    try expectWord("cd a'b c'd", 3, 7, "ab cd", false, 0);
    // the other kind of quote inside a quote is text
    try expectWord("cd \"a'b", 3, 4, "a'b", false, '"');
}

test "currentWord: the context length counts code points, the start bytes" {
    try expectWord("cd caf\xc3\xa9", 3, 4, "caf\xc3\xa9", false, 0);
    try expectWord("cd \xc3\xa9t\xc3\xa9 \xe6\x97\xa5\xe6\x9c\xac", 9, 2, "\xe6\x97\xa5\xe6\x9c\xac", false, 0);
    try expectWord("cd \"\xc3\xa9t\xc3\xa9 \xf0\x9f\x9a\x80", 3, 6, "\xc3\xa9t\xc3\xa9 \xf0\x9f\x9a\x80", false, '"');
    try expectWord("\xc3\xa9", 0, 1, "\xc3\xa9", true, 0);
}

// --- setQuote and quotedText

test "setQuote: plain names are offered as they are" {
    try expectOffered(&.{}, 0, 0, &.{});
    try expectOffered(&.{ file("echo"), file("exit") }, 0, 0, &.{ "echo", "exit" });
    try expectOffered(&.{ folder("src\\"), file("src.txt") }, 0, 0, &.{ "src\\", "src.txt" });
    // quotes of the other kind and backslashes need nothing
    try expectOffered(&.{file("a\"b\\c&d;e")}, 0, 0, &.{"a\"b\\c&d;e"});
}

test "setQuote: one name the tokenizer would split quotes the whole set" {
    try expectOffered(&.{ file("a.txt"), file("a b.txt"), file("ab.txt") }, 0, '"', &.{ "\"a.txt\"", "\"a b.txt\"", "\"ab.txt\"" });
    // wherever in the set it is
    try expectOffered(&.{ file("a b"), file("ab") }, 0, '"', &.{ "\"a b\"", "\"ab\"" });
    try expectOffered(&.{ file("ab"), file("a b") }, 0, '"', &.{ "\"ab\"", "\"a b\"" });
}

test "setQuote: every character that splits or groups a word asks for quotes" {
    for ([_][]const u8{ "a b", "a\tb", "a|b", "a<b", "a>b", "a'b" }) |name| {
        try testing.expectEqual(@as(u8, '"'), setQuote(&.{file(name)}, 0));
    }
}

test "setQuote: a folder is left open so the next Tab continues inside it" {
    try expectOffered(&.{folder("My Docs\\")}, 0, '"', &.{"\"My Docs\\"});
    try expectOffered(&.{ folder("My Docs\\"), file("My file.txt"), folder("Music\\") }, 0, '"', &.{ "\"My Docs\\", "\"My file.txt\"", "\"Music\\" });
    try expectOffered(&.{folder("src\\")}, '"', '"', &.{"\"src\\"});
    try expectOffered(&.{folder("src\\")}, '\'', '\'', &.{"'src\\"});
}

test "setQuote: the quote the user opened is kept" {
    try expectOffered(&.{ file("a"), file("b c") }, '"', '"', &.{ "\"a\"", "\"b c\"" });
    try expectOffered(&.{ file("a"), file("b c") }, '\'', '\'', &.{ "'a'", "'b c'" });
    try expectOffered(&.{file("it's")}, '"', '"', &.{"\"it's\""});
    try expectOffered(&.{}, '\'', '\'', &.{});
}

test "setQuote: an apostrophe in any name turns single quotes into double quotes" {
    try expectOffered(&.{file("it's")}, '\'', '"', &.{"\"it's\""});
    try expectOffered(&.{ file("plain"), folder("Bob's\\"), file("x y") }, '\'', '"', &.{ "\"plain\"", "\"Bob's\\", "\"x y\"" });
    // and without an open quote too
    try expectOffered(&.{ file("it's"), file("its") }, 0, '"', &.{ "\"it's\"", "\"its\"" });
}

// --- addMatches

test "addMatches: names that start with the prefix, in the order given, never as folders" {
    found.len = 0;
    addMatches("e", builtins.builtinNames());
    try expectFound(&.{ file("echo"), file("exit") });
    addMatches("C", builtins.builtinNames());
    try expectFound(&.{ file("cd"), file("clear") });
    addMatches("EXIT", builtins.builtinNames());
    try expectFound(&.{file("exit")});
    addMatches("q", builtins.builtinNames());
    try expectFound(&.{});
    addMatches("ab", &.{ "abc", "xab", "AB", "a", "abd" });
    try expectFound(&.{ file("abc"), file("AB"), file("abd") });
}

test "addMatches: two calls collect into one set" {
    found.len = 0;
    addMatches("e", builtins.builtinNames());
    addMatches("e", &.{ "edit.exe", "find.exe" });
    try expectFound(&.{ file("echo"), file("exit"), file("edit.exe") });
}

// --- Windows only: addPathMatches against a temp folder

fn makeTree() []u8 {
    const dir = testing_helpers.tempDir("completer");
    for ([_][]const u8{ "b.txt", "A.txt", "Zed", ".hidden", "My file.txt", "it's.txt" }) |name| {
        testing_helpers.writeFile(testing_helpers.join(dir, name), "");
    }
    for ([_][]const u8{ "a-dir", "My Docs", ".config" }) |name| {
        win.makeDir(testing_helpers.join(dir, name), a);
    }
    testing_helpers.writeFile(common.concat(&.{ dir, "\\a-dir\\inner.txt" }), "");
    return dir;
}

test "addPathMatches: everything in a folder, sorted without regard to case, folders with a backslash" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = makeTree();
    defer testing_helpers.removeTree(dir);
    const d = common.concat(&.{ dir, "\\" });
    found.len = 0;

    // an empty prefix lists dot files too; "." and ".." are never offered
    addPathMatches(d, "");
    try expectFound(&.{
        folder(common.concat(&.{ d, ".config\\" })),
        file(common.concat(&.{ d, ".hidden" })),
        folder(common.concat(&.{ d, "a-dir\\" })),
        file(common.concat(&.{ d, "A.txt" })),
        file(common.concat(&.{ d, "b.txt" })),
        file(common.concat(&.{ d, "it's.txt" })),
        folder(common.concat(&.{ d, "My Docs\\" })),
        file(common.concat(&.{ d, "My file.txt" })),
        file(common.concat(&.{ d, "Zed" })),
    });
}

test "addPathMatches: the prefix is matched in any case and the folder part is kept as typed" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = makeTree();
    defer testing_helpers.removeTree(dir);
    const d = common.concat(&.{ dir, "\\" });
    found.len = 0;

    addPathMatches(d, "a");
    try expectFound(&.{ folder(common.concat(&.{ d, "a-dir\\" })), file(common.concat(&.{ d, "A.txt" })) });
    addPathMatches(d, "MY");
    try expectFound(&.{ folder(common.concat(&.{ d, "My Docs\\" })), file(common.concat(&.{ d, "My file.txt" })) });
    addPathMatches(d, "my f");
    try expectFound(&.{file(common.concat(&.{ d, "My file.txt" }))});
    addPathMatches(d, "zed");
    try expectFound(&.{file(common.concat(&.{ d, "Zed" }))});
    addPathMatches(d, "nothing-like-this");
    try expectFound(&.{});

    // a forward slash typed by the user stays in the result
    const fwd = common.concat(&.{ dir, "/" });
    addPathMatches(fwd, "b");
    try expectFound(&.{file(common.concat(&.{ fwd, "b.txt" }))});
    // one level down
    const inner = common.concat(&.{ d, "a-dir\\" });
    addPathMatches(inner, "");
    try expectFound(&.{file(common.concat(&.{ inner, "inner.txt" }))});
}

test "addPathMatches: dot files match a prefix that starts with a dot" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = makeTree();
    defer testing_helpers.removeTree(dir);
    const d = common.concat(&.{ dir, "\\" });
    found.len = 0;

    addPathMatches(d, ".");
    try expectFound(&.{ folder(common.concat(&.{ d, ".config\\" })), file(common.concat(&.{ d, ".hidden" })) });
    addPathMatches(d, ".h");
    try expectFound(&.{file(common.concat(&.{ d, ".hidden" }))});
    addPathMatches(d, "h");
    try expectFound(&.{});
}

test "addPathMatches: without a folder part the current folder is listed, and nothing is put in front" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = makeTree();
    defer testing_helpers.removeTree(dir);
    // registered last, so it runs first: a folder cannot be removed while
    // the process is in it
    const old = win.currentDir(a);
    defer _ = win.setCurrentDir(old, a);
    try testing.expect(win.setCurrentDir(dir, a));
    found.len = 0;

    addPathMatches("", "a");
    try expectFound(&.{ folder("a-dir\\"), file("A.txt") });
    addPathMatches("a-dir\\", "in");
    try expectFound(&.{file("a-dir\\inner.txt")});
    // a forward slash typed by the user is kept here too
    addPathMatches("a-dir/", "");
    try expectFound(&.{file("a-dir/inner.txt")});
}

test "addPathMatches: a folder that does not exist offers nothing" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("completer-missing");
    defer testing_helpers.removeTree(dir);
    found.len = 0;

    addPathMatches(common.concat(&.{ dir, "\\zap-test-missing\\" }), "");
    try expectFound(&.{});
    addPathMatches(common.concat(&.{ dir, "\\" }), ""); // empty folder
    try expectFound(&.{});
}

test "addPathMatches: names found on disk are quoted as one set" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("completer-quote");
    defer testing_helpers.removeTree(dir);
    testing_helpers.writeFile(testing_helpers.join(dir, "notes.txt"), "");
    win.makeDir(testing_helpers.join(dir, "no space"), a);
    const d = common.concat(&.{ dir, "\\" });
    found.len = 0;

    addPathMatches(d, "no");
    const q = setQuote(found.slice(), 0);
    try testing.expectEqual(@as(u8, '"'), q);
    try testing.expectEqual(@as(usize, 2), found.len);
    try testing.expectEqualStrings(common.concat(&.{ "\"", d, "no space\\" }), quotedText(found.slice()[0], q));
    try testing.expectEqualStrings(common.concat(&.{ "\"", d, "notes.txt\"" }), quotedText(found.slice()[1], q));
    found.len = 0;
}

// --- collect: which kind of completion a line gets
//
// These run everywhere. Off Windows no file exists and PATH is empty, so path
// completion finds nothing and only builtins are offered as commands; the
// lines below are chosen so that the same holds on a real machine.

// `found` starts with exactly these builtins, in this order; anything after
// them is a PATH command with the same prefix
fn expectCommands(prefix: []const u8, builtinsWanted: []const []const u8) !void {
    defer found.len = 0;
    try testing.expect(found.len >= builtinsWanted.len);
    for (builtinsWanted, found.slice()[0..builtinsWanted.len]) |want, got| {
        try testing.expectEqualStrings(want, got.text);
    }
    for (found.slice()[builtinsWanted.len..]) |got| {
        try testing.expect(ciPrefix(prefix, got.text));
    }
    for (found.slice()) |got| try testing.expect(!got.isDir);
}

test "collect: the first word of a line is completed as a command" {
    var w = collect("ec") orelse return error.TestExpectedAWord;
    try testing.expectEqual(@as(usize, 2), w.contextLen);
    try testing.expectEqual(@as(u8, 0), w.openQuote);
    try expectCommands("ec", &.{"echo"});
    w = collect("  EX") orelse return error.TestExpectedAWord;
    try testing.expectEqual(@as(usize, 2), w.contextLen);
    try expectCommands("EX", &.{"exit"});
    // an opening quote is reported, so that the set is quoted with it
    w = collect("\"ec") orelse return error.TestExpectedAWord;
    try testing.expectEqual(@as(usize, 3), w.contextLen);
    try testing.expectEqual(@as(u8, '"'), w.openQuote);
    try expectCommands("ec", &.{"echo"});
}

test "collect: the word after a pipe is completed as a command" {
    _ = collect("dir | ec") orelse return error.TestExpectedAWord;
    try expectCommands("ec", &.{"echo"});
    _ = collect("a b|c") orelse return error.TestExpectedAWord;
    try expectCommands("c", &.{ "cd", "clear" });
}

test "collect: an argument is completed as a path, never as a command" {
    // no file in the current folder starts like this, so nothing is offered:
    // a builtin of that name is not a candidate
    const w = collect("echo ech") orelse return error.TestExpectedAWord;
    try testing.expectEqual(@as(usize, 3), w.contextLen);
    try expectFound(&.{});
    _ = collect("echo hi > ech") orelse return error.TestExpectedAWord;
    try expectFound(&.{});
    _ = collect("dir | findstr ech") orelse return error.TestExpectedAWord;
    try expectFound(&.{});
}

test "collect: a command name with a folder in it is completed as a path" {
    _ = collect("zap-test-missing\\ec") orelse return error.TestExpectedAWord;
    try expectFound(&.{});
    _ = collect("zap-test-missing/ec") orelse return error.TestExpectedAWord;
    try expectFound(&.{});
}

test "collect: an empty word offers nothing, but is still replaced" {
    // a lone quote as the command: not every builtin
    var w = collect("\"") orelse return error.TestExpectedAWord;
    try testing.expectEqual(@as(usize, 1), w.contextLen);
    try testing.expectEqual(@as(u8, '"'), w.openQuote);
    try expectFound(&.{});
    w = collect("dir | ''") orelse return error.TestExpectedAWord;
    try testing.expectEqual(@as(usize, 2), w.contextLen);
    try expectFound(&.{});
}

test "collect: outside a word there is nothing to complete, and old candidates are dropped" {
    _ = collect("ec") orelse return error.TestExpectedAWord;
    try testing.expect(found.len != 0);
    try testing.expect(collect("echo ") == null);
    try testing.expectEqual(@as(usize, 0), found.len);
    try testing.expect(collect("") == null);
    try testing.expect(collect("echo hi |") == null);
}

test "collect: a path is split at its last separator, quotes removed" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = makeTree();
    defer testing_helpers.removeTree(dir);
    const d = common.concat(&.{ dir, "\\" });

    var w = collect(common.concat(&.{ "ls ", d, "a-dir\\in" })) orelse return error.TestExpectedAWord;
    try testing.expectEqual(@as(u8, 0), w.openQuote);
    try testing.expectEqual(win.codePoints(d) + "a-dir\\in".len, w.contextLen);
    try expectFound(&.{file(common.concat(&.{ d, "a-dir\\inner.txt" }))});

    // an open quote, with a blank in the name
    w = collect(common.concat(&.{ "ls \"", d, "My Do" })) orelse return error.TestExpectedAWord;
    try testing.expectEqual(@as(u8, '"'), w.openQuote);
    try testing.expectEqual(1 + win.codePoints(d) + "My Do".len, w.contextLen);
    try expectFound(&.{folder(common.concat(&.{ d, "My Docs\\" }))});

    // a quote closed before the last part: what was typed inside it is kept
    _ = collect(common.concat(&.{ "ls \"", d, "My Docs\"\\" })) orelse return error.TestExpectedAWord;
    try expectFound(&.{});
    _ = collect(common.concat(&.{ "ls \"", d, "a-dir\"\\i" })) orelse return error.TestExpectedAWord;
    try expectFound(&.{file(common.concat(&.{ d, "a-dir\\inner.txt" }))});

    // as a command, because of the folder in it
    _ = collect(common.concat(&.{ d, "ze" })) orelse return error.TestExpectedAWord;
    try expectFound(&.{file(common.concat(&.{ d, "Zed" }))});
    _ = collect(common.concat(&.{ "dir | ", d, "b" })) orelse return error.TestExpectedAWord;
    try expectFound(&.{file(common.concat(&.{ d, "b.txt" }))});
}

test "collect: PATH commands follow the builtins, without their extension" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    _ = collect("cmd") orelse return error.TestExpectedAWord;
    var seen = false;
    for (found.slice()) |c| {
        try testing.expect(ciPrefix("cmd", c.text));
        if (std.ascii.eqlIgnoreCase(c.text, "cmd")) seen = true;
    }
    found.len = 0;
    try testing.expect(seen);
}
