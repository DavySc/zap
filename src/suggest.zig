// zap — autosuggestions, as in fish: the grey text after the cursor that shows
// how the line would continue, taken from the history (newest first) and, when
// the history has nothing, from completion.
//
// This runs on every keystroke, so it spawns nothing, answers "can this run"
// and "is this a folder" at most once per prompt, and asks only a bounded
// number of new such questions per keystroke.
const std = @import("std");
const common = @import("common.zig");
const win = @import("win.zig");
const exec = @import("exec.zig");
const builtins = @import("builtins.zig");
const abbr = @import("abbr.zig");
const syntax = @import("syntax.zig");

const List = common.List;
const a = common.a;

// --- the pure core -------------------------------------------------------------

// the questions that touch the system; the tests pass fakes
pub const Checks = struct {
    canRun: *const fn (name: []const u8) bool, // a builtin, an abbreviation or a program
    isDir: *const fn (path: []const u8) bool, // relative to the current folder
};

// Answers already given during this prompt. Neither the PATH, the current
// folder nor the abbreviations change while a line is being typed.
pub const Memo = struct {
    const Kind = enum { command, dir };
    const Entry = struct { kind: Kind, key: []u8, ok: bool };

    entries: List(Entry) = .{},

    pub fn clear(self: *Memo) void {
        for (self.entries.slice()) |e| a.free(e.key);
        self.entries.len = 0;
    }

    fn get(self: *const Memo, kind: Kind, key: []const u8) ?bool {
        for (self.entries.slice()) |e| {
            if (e.kind == kind and std.mem.eql(u8, e.key, key)) return e.ok;
        }
        return null;
    }

    fn put(self: *Memo, kind: Kind, key: []const u8, ok: bool) void {
        self.entries.append(.{ .kind = kind, .key = a.dupe(u8, key) catch unreachable, .ok = ok });
    }
};

// What one keystroke may spend on new questions. A history full of commands
// that are gone must not freeze a keystroke: past this the search stops, and
// the next keystroke carries on from the answers remembered so far. A folder
// is one look at the disk; a command that is gone is five when it is named with
// its folder (a plain name is answered from memory), hence the price.
pub const maxFreshChecks: usize = 32;
pub const commandCost: usize = 4;
const dirCost: usize = 1;

const maxWord = 520; // longer than any Windows path; a longer word is not checked

const Word = struct { text: []const u8, end: usize, quoted: bool };

// The word that starts at or after `start`, without its quotes, copied to
// `buf`: quotes and word ends as in exec.parseLine, except that \" is not an
// escape (no command or folder name holds a quote). null: a quote is left
// open or the word is too long. An empty text that is not `quoted`: no word
// before the line ends or an operator comes.
fn wordAt(s: []const u8, start: usize, buf: *[maxWord]u8) ?Word {
    var i = start;
    while (i < s.len and (s[i] == ' ' or s[i] == '\t' or s[i] == '\r')) i += 1;
    var n: usize = 0;
    var quote: u8 = 0;
    var quoted = false;
    while (i < s.len) : (i += 1) {
        const c = s[i];
        if (quote != 0) {
            if (c == quote) {
                quote = 0;
                continue;
            }
        } else if (c == '"' or c == '\'') {
            quote = c;
            quoted = true;
            continue;
        } else if (syntax.endsWord(s, i)) break;
        if (n == buf.len) return null;
        buf[n] = c;
        n += 1;
    }
    if (quote != 0) return null;
    return .{ .text = buf[0..n], .end = i, .quoted = quoted };
}

const Asker = struct {
    checks: Checks,
    memo: *Memo,
    fresh: usize = 0, // spent so far, of maxFreshChecks

    // null: this keystroke has asked enough new questions
    fn ask(self: *Asker, kind: Memo.Kind, key: []const u8) ?bool {
        if (self.memo.get(kind, key)) |known| return known;
        const cost = if (kind == .command) commandCost else dirCost;
        if (self.fresh + cost > maxFreshChecks) return null;
        self.fresh += cost;
        const ok = switch (kind) {
            .command => self.checks.canRun(key),
            .dir => self.checks.isDir(key),
        };
        self.memo.put(kind, key, ok);
        return ok;
    }
};

// Does this history entry still make sense now? Its command must be runnable,
// and a `cd` must lead to a folder that exists. null: out of questions.
fn stillValid(entry: []const u8, asker: *Asker) ?bool {
    var cmdBuf: [maxWord]u8 = undefined;
    const cmd = wordAt(entry, 0, &cmdBuf) orelse return false;
    if (cmd.text.len == 0) return false;
    if (unchecked(cmd.text)) return true;
    if (!(asker.ask(.command, cmd.text) orelse return null)) return false;
    if (!common.ciEql(cmd.text, "cd")) return true;

    var dirBuf: [maxWord]u8 = undefined;
    const dir = wordAt(entry, cmd.end, &dirBuf) orelse return false;
    // `cd` alone goes home, `cd -` goes back: nothing to look up
    if (dir.text.len == 0) return !dir.quoted; // `cd ""` goes nowhere
    if (std.mem.eql(u8, dir.text, "-") or unchecked(dir.text)) return true;
    return asker.ask(.dir, dir.text);
}

// Words taken on trust. %NAME% is only expanded when the line runs: not worth
// doing per key. And a look at \\server\share can hang for seconds when the
// server is away, which a keystroke must never do.
fn unchecked(word: []const u8) bool {
    if (std.mem.indexOfScalar(u8, word, '%') != null) return true;
    return word.len >= 2 and isSep(word[0]) and isSep(word[1]);
}

fn isSep(c: u8) bool {
    return c == '/' or c == '\\';
}

// Would `cd target` stay where we are? fish does not suggest such a cd. Seen
// from the text alone: "." and the current folder spelled out (any case,
// either slash, with or without a trailing one); not "..\\here" and the like.
fn staysHere(target: []const u8, cwd: []const u8) bool {
    const t = std.mem.trimEnd(u8, target, "/\\");
    const c = std.mem.trimEnd(u8, cwd, "/\\");
    if (std.mem.eql(u8, t, ".")) return true;
    if (t.len != c.len) return false;
    for (t, c) |x, y| {
        if (isSep(x) and isSep(y)) continue;
        if (std.ascii.toLower(x) != std.ascii.toLower(y)) return false;
    }
    return true;
}

// The newest entry of `history` (most recent last) that starts with `line`
// exactly, is longer than it and still makes sense; null when there is none
// or `line` is blank. The result is one of the history's own slices.
pub fn suggestFrom(history: []const []const u8, line: []const u8, checks: Checks, memo: *Memo) ?[]const u8 {
    if (common.trim(line).len == 0) return null;
    var asker = Asker{ .checks = checks, .memo = memo };
    var i = history.len;
    while (i > 0) {
        i -= 1;
        const entry = history[i];
        if (entry.len <= line.len or !std.mem.startsWith(u8, entry, line)) continue;
        if (stillValid(entry, &asker) orelse return null) return entry;
    }
    return null;
}

// What Alt-Right accepts: `line` plus the next word of the suggestion - any
// spaces, then everything up to the next space, stopping right after a / or \
// so that a path is taken one folder at a time. It only ever stops next to an
// ASCII character, so never inside a UTF-8 sequence.
pub fn nextWord(line: []const u8, suggestion: []const u8) []const u8 {
    if (line.len >= suggestion.len) return suggestion;
    var i = line.len;
    while (i < suggestion.len and isSpace(suggestion[i])) i += 1;
    while (i < suggestion.len and !isSpace(suggestion[i])) {
        i += 1;
        if (isSep(suggestion[i - 1])) break;
    }
    return suggestion[0..i];
}

fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t';
}

// --- the shell's own history mirror and entry points ------------------------------

pub const maxHistory: usize = 5000; // what main asks of replxx too

var lines = List([]u8){};
var seen = Memo{};
var shown: []u8 = &.{}; // the last suggestion handed out

// Set by the wiring: what completion would turn the line into, or null. Asked
// only when the history has nothing; its answer is used if it continues the
// line as typed.
pub var completeFallback: ?*const fn (line: []const u8) ?[]const u8 = null;

// Add a line that was entered to the history mirror.
pub fn remember(line: []const u8) void {
    if (common.trim(line).len == 0) return;
    if (lines.len > 0 and std.mem.eql(u8, lines.slice()[lines.len - 1], line)) return;
    if (lines.len == maxHistory) {
        const items = lines.slice();
        a.free(items[0]);
        std.mem.copyForwards([]u8, items[0 .. items.len - 1], items[1..]);
        lines.len -= 1;
    }
    lines.append(a.dupe(u8, line) catch unreachable);
}

// Call before each prompt: the answers remembered for the last one are stale
// once a command has run (new folder, new PATH, new abbreviations).
pub fn newPrompt() void {
    seen.clear();
}

fn canRunNow(name: []const u8) bool {
    // exit is neither a builtin nor a program, but main runs it
    return builtins.isBuiltin(name) or common.ciEql(name, "exit") or
        abbr.find(name) != null or exec.isCommand(name);
}

fn isDirNow(path: []const u8) bool {
    if (!win.isDirectory(path, a)) return false;
    // the host tests' stand-in system has no folders, so no current one either
    if (!testing_helpers.onWindows) return true;
    const cwd = win.currentDir(a);
    defer a.free(cwd);
    return !staysHere(path, cwd);
}

// The whole line fish would suggest for what is typed so far: it starts with
// `line` and is longer. Valid until the next call.
pub fn suggest(line: []const u8) ?[]const u8 {
    const checks = Checks{ .canRun = canRunNow, .isDir = isDirNow };
    var found = suggestFrom(lines.slice(), line, checks, &seen);
    if (found == null and common.trim(line).len != 0) {
        if (completeFallback) |complete| {
            if (complete(line)) |text| {
                if (text.len > line.len and std.mem.startsWith(u8, text, line)) found = text;
            }
        }
    }
    // a copy: remember() may free the entry, the callback may reuse its buffer
    const copy = if (found) |text| a.dupe(u8, text) catch unreachable else null;
    a.free(shown);
    shown = copy orelse &.{};
    return copy;
}

// --- tests -------------------------------------------------------------------

const testing = std.testing;

// what the fakes were asked, in order, so that tests can check the caching
var asked = List([]const u8){};

fn fakeCanRun(name: []const u8) bool {
    asked.append(common.concat(&.{ "run:", name }));
    const known = [_][]const u8{ "git", "cd", "echo", "gco", "C:\\Program Files\\app.exe" };
    for (known) |k| {
        if (std.mem.eql(u8, k, name)) return true;
    }
    return false;
}

fn fakeIsDir(path: []const u8) bool {
    asked.append(common.concat(&.{ "dir:", path }));
    const known = [_][]const u8{ "src", "my docs", "..\\zap" };
    for (known) |k| {
        if (std.mem.eql(u8, k, path)) return true;
    }
    return false;
}

const fakes = Checks{ .canRun = fakeCanRun, .isDir = fakeIsDir };

// suggestFrom with the fakes and a memo of its own
fn from(entries: []const []const u8, line: []const u8) ?[]const u8 {
    var m = Memo{};
    defer m.clear();
    return suggestFrom(entries, line, fakes, &m);
}

fn expectSuggestion(want: ?[]const u8, got: ?[]const u8) !void {
    if (want) |w| {
        try testing.expect(got != null);
        try testing.expectEqualStrings(w, got.?);
    } else if (got) |g| {
        std.debug.print("expected no suggestion, got \"{s}\"\n", .{g});
        return error.TestExpectedEqual;
    }
}

fn expectAsked(want: []const []const u8) !void {
    try testing.expectEqual(want.len, asked.len);
    for (want, asked.slice()) |w, g| try testing.expectEqualStrings(w, g);
}

// --- suggestFrom: matching

test "suggestFrom: nothing for an empty or blank line" {
    const h = [_][]const u8{ "git status", " git log", "\tgit log" };
    try expectSuggestion(null, from(&h, ""));
    try expectSuggestion(null, from(&h, " "));
    try expectSuggestion(null, from(&h, "   "));
    try expectSuggestion(null, from(&h, "\t"));
    try expectSuggestion(null, from(&.{}, "git"));
}

test "suggestFrom: an entry that starts with the typed text" {
    const h = [_][]const u8{ "git status", "echo hi" };
    try expectSuggestion("git status", from(&h, "g"));
    try expectSuggestion("git status", from(&h, "git"));
    try expectSuggestion("git status", from(&h, "git "));
    try expectSuggestion("git status", from(&h, "git statu"));
    try expectSuggestion("echo hi", from(&h, "e"));
    // a prefix only: not text found further in, not a near miss
    try expectSuggestion(null, from(&h, "status"));
    try expectSuggestion(null, from(&h, "git  s"));
    try expectSuggestion(null, from(&h, " git"));
    try expectSuggestion(null, from(&h, "gix"));
}

test "suggestFrom: the newest matching entry wins" {
    const h = [_][]const u8{ "git status", "git push", "echo one", "git pull", "echo two" };
    try expectSuggestion("git pull", from(&h, "git"));
    try expectSuggestion("git pull", from(&h, "git p"));
    try expectSuggestion("git push", from(&h, "git pus"));
    try expectSuggestion("git status", from(&h, "git s"));
    try expectSuggestion("echo two", from(&h, "echo"));
    try expectSuggestion("echo one", from(&h, "echo o"));
}

test "suggestFrom: the entry must be longer than what is typed" {
    const h = [_][]const u8{ "git status --short", "git status" };
    // the newest entry is the line itself: the older, longer one is suggested
    try expectSuggestion("git status --short", from(&h, "git status"));
    try expectSuggestion("git status", from(&h, "git statu"));
    try expectSuggestion(null, from(&h, "git status --short"));
    try expectSuggestion(null, from(&h, "git status --short "));
}

test "suggestFrom: matching is case-sensitive" {
    const h = [_][]const u8{ "git commit -m Fix", "echo Hello" };
    try expectSuggestion(null, from(&h, "Git"));
    try expectSuggestion(null, from(&h, "GIT"));
    try expectSuggestion(null, from(&h, "git commit -m f"));
    try expectSuggestion("git commit -m Fix", from(&h, "git commit -m F"));
    try expectSuggestion(null, from(&h, "echo h"));
    try expectSuggestion("echo Hello", from(&h, "echo H"));
}

// --- suggestFrom: does the entry still make sense

test "suggestFrom: an entry whose command cannot run is skipped, and the search goes on" {
    const h = [_][]const u8{ "git status", "gone-tool --all", "gizmo run" };
    try expectSuggestion("git status", from(&h, "g"));
    try expectSuggestion(null, from(&h, "go"));
    try expectSuggestion(null, from(&h, "giz"));
}

test "suggestFrom: the command is the first word, after leading spaces and before any operator" {
    asked.len = 0;
    const h = [_][]const u8{ "  git log", "echo|nope", "echo>out.txt", "git\tlog", "nope | git log" };
    try expectSuggestion("  git log", from(&h, "  g"));
    try expectSuggestion("echo|nope", from(&h, "echo|"));
    try expectSuggestion("echo>out.txt", from(&h, "echo>"));
    try expectSuggestion("git\tlog", from(&h, "git\t"));
    try expectSuggestion(null, from(&h, "nope"));
    try expectAsked(&.{ "run:git", "run:echo", "run:echo", "run:git", "run:nope" });
}

test "suggestFrom: a quoted command is checked without its quotes" {
    asked.len = 0;
    const h = [_][]const u8{ "\"C:\\Program Files\\app.exe\" --go", "'git' log", "\"C:\\gone\\app.exe\" --go" };
    try expectSuggestion("\"C:\\Program Files\\app.exe\" --go", from(&h, "\"C:\\P"));
    try expectSuggestion("'git' log", from(&h, "'g"));
    try expectSuggestion(null, from(&h, "\"C:\\g"));
    try expectAsked(&.{ "run:C:\\Program Files\\app.exe", "run:git", "run:C:\\gone\\app.exe" });
}

test "suggestFrom: an entry with no command, an open quote or an endless word is skipped" {
    asked.len = 0;
    const xs: [maxWord]u8 = @splat('x');
    const long = common.concat(&.{ "git", &xs, " arg" });
    const h = [_][]const u8{ "| git log", "> out.txt", "\"git log", "'git", long };
    try expectSuggestion(null, from(&h, "|"));
    try expectSuggestion(null, from(&h, ">"));
    try expectSuggestion(null, from(&h, "\"g"));
    try expectSuggestion(null, from(&h, "'g"));
    try expectSuggestion(null, from(&h, "gitx"));
    try expectAsked(&.{});
}

test "suggestFrom: a command with a %NAME% in it is taken as it is" {
    asked.len = 0;
    const h = [_][]const u8{"%EDITOR% notes.txt"};
    try expectSuggestion("%EDITOR% notes.txt", from(&h, "%E"));
    try expectAsked(&.{});
}

test "suggestFrom: an abbreviation counts as a command (whatever canRun accepts)" {
    const h = [_][]const u8{"gco main"};
    try expectSuggestion("gco main", from(&h, "gc"));
}

// --- suggestFrom: cd

test "suggestFrom: cd is only suggested into a folder that exists" {
    asked.len = 0;
    const h = [_][]const u8{ "cd src", "cd gone", "cd srcs" };
    try expectSuggestion("cd src", from(&h, "cd"));
    try expectAsked(&.{ "run:cd", "dir:srcs", "dir:gone", "dir:src" });
    try expectSuggestion("cd src", from(&h, "cd s"));
    try expectSuggestion(null, from(&h, "cd g"));
    try expectSuggestion(null, from(&h, "cd srcs"));
}

test "suggestFrom: the cd target is the second word, without its quotes" {
    asked.len = 0;
    const h = [_][]const u8{ "cd \"my docs\"", "cd 'my docs' extra", "cd   ..\\zap", "cd \"my docs", "cd my docs" };
    try expectSuggestion("cd \"my docs\"", from(&h, "cd \""));
    try expectSuggestion("cd 'my docs' extra", from(&h, "cd '"));
    try expectSuggestion("cd   ..\\zap", from(&h, "cd  "));
    // unquoted, the target is just "my"
    try expectSuggestion(null, from(&h, "cd m"));
    // an open quote never ran: skipped without a lookup
    try expectSuggestion(null, from(&.{"cd \"src"}, "cd"));
    try expectAsked(&.{
        "run:cd", "dir:my docs",
        "run:cd", "dir:my docs",
        "run:cd", "dir:..\\zap",
        "run:cd", "dir:my",
        "run:cd",
    });
}

test "suggestFrom: cd is recognised in any case, and other commands' arguments are not looked up" {
    asked.len = 0;
    const h = [_][]const u8{ "CD gone", "echo gone", "git -C gone status" };
    try expectSuggestion("git -C gone status", from(&h, "git"));
    try expectSuggestion("echo gone", from(&h, "echo"));
    try expectAsked(&.{ "run:git", "run:echo" });
    // the fake knows no "CD": asked as typed, the real check ignores case
    try expectSuggestion(null, from(&h, "CD"));
}

test "suggestFrom: cd home, cd - and a cd with a %NAME% need no folder lookup" {
    asked.len = 0;
    const h = [_][]const u8{ "cd | echo", "cd -", "cd %USERPROFILE%\\gone", "cd > out.txt" };
    try expectSuggestion("cd > out.txt", from(&h, "cd "));
    try expectSuggestion("cd %USERPROFILE%\\gone", from(&h, "cd %"));
    try expectSuggestion("cd -", from(&.{"cd -"}, "cd "));
    try expectSuggestion("cd | echo", from(&h, "cd |"));
    try expectSuggestion("cd", from(&.{ "cd", "echo x" }, "c"));
    try expectAsked(&.{ "run:cd", "run:cd", "run:cd", "run:cd", "run:cd" });
}

test "suggestFrom: cd \"\" goes nowhere, so it is not suggested" {
    asked.len = 0;
    const h = [_][]const u8{ "cd \"\"", "cd ''", "cd \"\" src" };
    try expectSuggestion(null, from(&h, "cd"));
    try expectAsked(&.{"run:cd"});
}

test "suggestFrom: a network path is never looked at, as a command or as a cd target" {
    asked.len = 0;
    const h = [_][]const u8{ "\\\\server\\tools\\run.exe now", "cd \\\\server\\share", "cd \"//server/my share\"", "cd \\gone" };
    try expectSuggestion("\\\\server\\tools\\run.exe now", from(&h, "\\"));
    try expectAsked(&.{});
    try expectSuggestion("cd \\\\server\\share", from(&h, "cd \\\\"));
    try expectSuggestion("cd \"//server/my share\"", from(&h, "cd \""));
    // one separator is this drive's root: looked up like any folder
    try expectSuggestion(null, from(&h, "cd \\g"));
    try expectAsked(&.{ "run:cd", "run:cd", "run:cd", "dir:\\gone" });
}

test "staysHere: a cd to the current folder, as far as the text shows" {
    const cwd = "C:\\Users\\me\\zap";
    try testing.expect(staysHere(".", cwd));
    try testing.expect(staysHere(".\\", cwd));
    try testing.expect(staysHere("./", cwd));
    try testing.expect(staysHere("C:\\Users\\me\\zap", cwd));
    try testing.expect(staysHere("c:/users/ME/zap/", cwd));
    try testing.expect(staysHere("C:\\Users\\me\\zap\\", cwd));
    try testing.expect(staysHere("C:\\", "C:\\"));
    try testing.expect(staysHere("c:", "C:\\"));
    try testing.expect(!staysHere("..", cwd));
    try testing.expect(!staysHere("zap", cwd));
    try testing.expect(!staysHere("C:\\Users\\me\\zap2", cwd));
    try testing.expect(!staysHere("C:\\Users\\me\\za", cwd));
    try testing.expect(!staysHere("C:\\Users\\me", cwd));
    try testing.expect(!staysHere("D:\\Users\\me\\zap", cwd));
    try testing.expect(!staysHere("C:\\Users\\me\\zap\\src", cwd));
    try testing.expect(!staysHere("C:\\Users/me\\z\\p", cwd));
    // not seen from the text: suggested like any other folder
    try testing.expect(!staysHere("..\\zap", cwd));
    try testing.expect(!staysHere("", cwd));
}

// --- suggestFrom: cost

test "suggestFrom: each command and folder is asked about once per prompt" {
    asked.len = 0;
    var m = Memo{};
    defer m.clear();
    const h = [_][]const u8{ "cd src", "git status", "gone a", "git log", "gone b", "cd gone", "cd gone" };

    try expectSuggestion("git log", suggestFrom(&h, "g", fakes, &m));
    try expectAsked(&.{ "run:gone", "run:git" });
    try expectSuggestion("git status", suggestFrom(&h, "git s", fakes, &m));
    try expectSuggestion(null, suggestFrom(&h, "go", fakes, &m));
    try expectAsked(&.{ "run:gone", "run:git" });

    try expectSuggestion("cd src", suggestFrom(&h, "c", fakes, &m));
    try expectSuggestion("cd src", suggestFrom(&h, "cd", fakes, &m));
    try expectAsked(&.{ "run:gone", "run:git", "run:cd", "dir:gone", "dir:src" });

    // a command and a folder of the same name are different questions
    try expectSuggestion(null, suggestFrom(&.{"src x"}, "s", fakes, &m));
    try expectAsked(&.{ "run:gone", "run:git", "run:cd", "dir:gone", "dir:src", "run:src" });

    // the next prompt asks again
    m.clear();
    try expectSuggestion("git log", suggestFrom(&h, "g", fakes, &m));
    try testing.expectEqual(@as(usize, 8), asked.len);
}

test "suggestFrom: one keystroke asks a bounded number of new questions" {
    // newest first: more dead commands than one keystroke may check, then a live one
    var h = List([]const u8){};
    h.append("git status");
    var i: usize = 0;
    while (i < maxFreshChecks + 5) : (i += 1) {
        h.append(std.fmt.allocPrint(a, "gone{d} arg", .{i}) catch unreachable);
    }
    asked.len = 0;
    var m = Memo{};
    defer m.clear();

    // the first keys each give up after 8 commands ...
    try testing.expectEqual(@as(usize, 8), maxFreshChecks / commandCost);
    try expectSuggestion(null, suggestFrom(h.slice(), "g", fakes, &m));
    try testing.expectEqual(@as(usize, 8), asked.len);
    try expectSuggestion(null, suggestFrom(h.slice(), "g", fakes, &m));
    try expectSuggestion(null, suggestFrom(h.slice(), "g", fakes, &m));
    try expectSuggestion(null, suggestFrom(h.slice(), "g", fakes, &m));
    try testing.expectEqual(@as(usize, 32), asked.len);
    // ... and the next carries on from there: 5 dead ones left, then git
    try expectSuggestion("git status", suggestFrom(h.slice(), "g", fakes, &m));
    try testing.expectEqual(maxFreshChecks + 6, asked.len);
    try testing.expectEqualStrings("run:git", asked.slice()[asked.len - 1]);
    // and from then on nothing is asked
    try expectSuggestion("git status", suggestFrom(h.slice(), "g", fakes, &m));
    try testing.expectEqual(maxFreshChecks + 6, asked.len);
}

test "suggestFrom: a folder costs a keystroke less than a command" {
    // newest first: cd into 40 folders that are gone, then into one that is there
    var h = List([]const u8){};
    h.append("cd src");
    var i: usize = 0;
    while (i < 40) : (i += 1) {
        h.append(std.fmt.allocPrint(a, "cd gone{d}", .{i}) catch unreachable);
    }
    asked.len = 0;
    var m = Memo{};
    defer m.clear();

    // cd itself is a command (4 of the 32), which leaves 28 folders
    try expectSuggestion(null, suggestFrom(h.slice(), "cd", fakes, &m));
    try testing.expectEqual(@as(usize, 29), asked.len);
    try testing.expectEqualStrings("run:cd", asked.slice()[0]);
    try testing.expectEqualStrings("dir:gone39", asked.slice()[1]);
    try testing.expectEqualStrings("dir:gone12", asked.slice()[28]);
    try expectSuggestion("cd src", suggestFrom(h.slice(), "cd", fakes, &m));
    try testing.expectEqual(@as(usize, 42), asked.len);
    try testing.expectEqualStrings("dir:src", asked.slice()[41]);
}

// --- nextWord

test "nextWord: up to the next space, which is left for the next step" {
    const s = "git commit -m message";
    try testing.expectEqualStrings("git", nextWord("g", s));
    try testing.expectEqualStrings("git commit", nextWord("git", s));
    try testing.expectEqualStrings("git commit", nextWord("git ", s));
    try testing.expectEqualStrings("git commit", nextWord("git com", s));
    try testing.expectEqualStrings("git commit -m", nextWord("git commit", s));
    try testing.expectEqualStrings(s, nextWord("git commit -m", s));
    try testing.expectEqualStrings(s, nextWord("git commit -m messag", s));
}

test "nextWord: several spaces and tabs are skipped together" {
    try testing.expectEqualStrings("echo   one", nextWord("echo", "echo   one two"));
    try testing.expectEqualStrings("echo   one", nextWord("echo ", "echo   one two"));
    try testing.expectEqualStrings("echo \t one", nextWord("echo", "echo \t one\ttwo"));
    try testing.expectEqualStrings("echo \t one\ttwo", nextWord("echo \t one", "echo \t one\ttwo"));
    // only spaces are left: they are taken, there is always progress
    try testing.expectEqualStrings("echo hi  ", nextWord("echo hi", "echo hi  "));
}

test "nextWord: a path is taken one component at a time" {
    const s = "cd src\\testing\\data files";
    try testing.expectEqualStrings("cd src\\", nextWord("cd", s));
    try testing.expectEqualStrings("cd src\\", nextWord("cd s", s));
    try testing.expectEqualStrings("cd src\\", nextWord("cd src", s));
    try testing.expectEqualStrings("cd src\\testing\\", nextWord("cd src\\", s));
    try testing.expectEqualStrings("cd src\\testing\\data", nextWord("cd src\\testing\\", s));
    try testing.expectEqualStrings(s, nextWord("cd src\\testing\\data", s));

    const f = "ls C:/Users/me//x";
    try testing.expectEqualStrings("ls C:/", nextWord("ls", f));
    try testing.expectEqualStrings("ls C:/Users/", nextWord("ls C:/", f));
    try testing.expectEqualStrings("ls C:/Users/me/", nextWord("ls C:/Users/", f));
    // each separator of a run is its own step
    try testing.expectEqualStrings("ls C:/Users/me//", nextWord("ls C:/Users/me/", f));
    try testing.expectEqualStrings(f, nextWord("ls C:/Users/me//", f));
}

test "nextWord: a single remaining character, and nothing remaining" {
    try testing.expectEqualStrings("ls", nextWord("l", "ls"));
    try testing.expectEqualStrings("ls ", nextWord("ls", "ls "));
    try testing.expectEqualStrings("a/", nextWord("a", "a/"));
    try testing.expectEqualStrings("x", nextWord("", "x"));
    // never more than the suggestion, even when the line is not shorter
    try testing.expectEqualStrings("ls", nextWord("ls", "ls"));
    try testing.expectEqualStrings("ls", nextWord("ls -la", "ls"));
    try testing.expectEqualStrings("", nextWord("", ""));
}

test "nextWord: never cuts inside a UTF-8 sequence" {
    const s = "echo héllo wörld\\日本語/x 🎉";
    try testing.expectEqualStrings("echo héllo", nextWord("echo", s));
    try testing.expectEqualStrings("echo héllo", nextWord("echo h", s));
    try testing.expectEqualStrings("echo héllo", nextWord("echo hé", s));
    try testing.expectEqualStrings("echo héllo wörld\\", nextWord("echo héllo", s));
    try testing.expectEqualStrings("echo héllo wörld\\日本語/", nextWord("echo héllo wörld\\", s));
    try testing.expectEqualStrings("echo héllo wörld\\日本語/x", nextWord("echo héllo wörld\\日本語/", s));
    try testing.expectEqualStrings(s, nextWord("echo héllo wörld\\日本語/x", s));
    // a single remaining character of four bytes is taken whole
    try testing.expectEqualStrings("a🎉", nextWord("a", "a🎉"));
    try testing.expect(std.unicode.utf8ValidateSlice(nextWord("echo héllo wörld\\日", s)));
}

// --- remember, suggest and the fallback: the real checks on the stand-in system,
// where the builtins can run, no program exists and no folder exists

fn resetForTest() void {
    for (lines.slice()) |h| a.free(h);
    lines.len = 0;
    seen.clear();
    completeFallback = null;
}

fn expectHistory(want: []const []const u8) !void {
    try testing.expectEqual(want.len, lines.len);
    for (want, lines.slice()) |w, g| try testing.expectEqualStrings(w, g);
}

test "remember: keeps lines in order, most recent last" {
    resetForTest();
    defer resetForTest();
    remember("echo one");
    remember("pwd");
    remember("echo two");
    try expectHistory(&.{ "echo one", "pwd", "echo two" });
}

test "remember: ignores empty lines and a repeat of the previous line" {
    resetForTest();
    defer resetForTest();
    remember("");
    remember("   ");
    remember("\t");
    try expectHistory(&.{});
    remember("echo one");
    remember("echo one");
    remember("");
    remember("echo one");
    try expectHistory(&.{"echo one"});
    // only the previous line: an older repeat is a new entry, and case counts
    remember("pwd");
    remember("echo one");
    remember("Echo one");
    try expectHistory(&.{ "echo one", "pwd", "echo one", "Echo one" });
}

test "remember: keeps its own copy of the line" {
    resetForTest();
    defer resetForTest();
    var buf = "echo one".*;
    remember(&buf);
    buf[5] = 'X';
    try expectHistory(&.{"echo one"});
}

test "remember: past 5000 lines the oldest is dropped" {
    resetForTest();
    defer resetForTest();
    try testing.expectEqual(@as(usize, 5000), maxHistory);
    var buf: [32]u8 = undefined;
    var i: usize = 0;
    while (i < 5000) : (i += 1) remember(std.fmt.bufPrint(&buf, "echo {d}", .{i}) catch unreachable);
    try testing.expectEqual(@as(usize, 5000), lines.len);
    try testing.expectEqualStrings("echo 0", lines.slice()[0]);

    remember("echo 5000");
    remember("echo 5001");
    try testing.expectEqual(@as(usize, 5000), lines.len);
    try testing.expectEqualStrings("echo 2", lines.slice()[0]);
    try testing.expectEqualStrings("echo 3", lines.slice()[1]);
    try testing.expectEqualStrings("echo 4999", lines.slice()[4997]);
    try testing.expectEqualStrings("echo 5000", lines.slice()[4998]);
    try testing.expectEqualStrings("echo 5001", lines.slice()[4999]);
    // a repeat at the cap drops nothing
    remember("echo 5001");
    try testing.expectEqualStrings("echo 2", lines.slice()[0]);

    try expectSuggestion("echo 5001", suggest("echo 5"));
    try expectSuggestion("echo 2999", suggest("echo 2"));
    // "echo 1" went with the oldest: what is left of the 1s starts at "echo 10"
    try expectSuggestion(null, suggest("echo 1 "));
    try testing.expectEqualStrings("echo 10", lines.slice()[8]);
    try expectSuggestion("echo 4999", suggest("echo 49"));
}

test "suggest: from the remembered lines, newest first, builtins and exit being runnable" {
    resetForTest();
    defer resetForTest();
    remember("echo one");
    remember("zap-test-no-such-command --flag");
    remember("echo two");
    remember("exit 3");
    remember("ECHO loud");
    try expectSuggestion("exit 3", suggest("e"));
    try expectSuggestion("echo two", suggest("ec"));
    try expectSuggestion("echo two", suggest("echo "));
    try expectSuggestion("echo one", suggest("echo o"));
    try expectSuggestion("exit 3", suggest("ex"));
    try expectSuggestion("ECHO loud", suggest("E"));
    try expectSuggestion(null, suggest("zap"));
    try expectSuggestion(null, suggest(""));
    try expectSuggestion(null, suggest("  "));
    try expectSuggestion(null, suggest("echo two"));
}

test "suggest: cd is checked against the folders that exist - the stand-in has none" {
    resetForTest();
    defer resetForTest();
    remember("cd");
    remember("cd -");
    remember("cd zap-test-no-such-folder");
    remember("Cd zap-test-no-such-folder");
    try expectSuggestion("cd -", suggest("cd"));
    try expectSuggestion(null, suggest("cd z"));
    try expectSuggestion(null, suggest("Cd"));
    try expectSuggestion(null, suggest("C"));
}

test "suggest: a real folder makes its cd suggestable, until it is gone" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    resetForTest();
    defer resetForTest();
    const dir = testing_helpers.tempDir("suggest");
    defer testing_helpers.removeTree(dir);
    const sub = testing_helpers.join(dir, "sub folder");
    win.makeDir(sub, a);

    remember(common.concat(&.{ "cd \"", sub, "\"" }));
    remember(common.concat(&.{ "cd \"", dir, "\\missing\"" }));
    const typed = common.concat(&.{ "cd \"", dir });
    try expectSuggestion(common.concat(&.{ "cd \"", sub, "\"" }), suggest(typed));

    // the answer holds for the prompt; after the folder goes, the next prompt sees it
    testing_helpers.removeTree(sub);
    try expectSuggestion(common.concat(&.{ "cd \"", sub, "\"" }), suggest(typed));
    newPrompt();
    try expectSuggestion(null, suggest(typed));
}

test "suggest: no cd into the folder we are in" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    resetForTest();
    defer resetForTest();
    const dir = testing_helpers.tempDir("suggest-here");
    defer testing_helpers.removeTree(dir);
    const line = common.concat(&.{ "cd \"", dir, "\"" });
    remember(line);
    try expectSuggestion(line, suggest("cd "));

    const old = win.currentDir(a);
    try testing.expect(win.setCurrentDir(dir, a));
    newPrompt();
    const inside = suggest("cd ");
    // back out first: the folder cannot be removed while we stand in it
    try testing.expect(win.setCurrentDir(old, a));
    try expectSuggestion(null, inside);
}

test "suggest: the result is a copy that outlives the history entry" {
    resetForTest();
    defer resetForTest();
    remember("echo one");
    const got = suggest("echo").?;
    resetForTest(); // frees the entry
    remember("pwd");
    try testing.expectEqualStrings("echo one", got);
}

var fallbackCalls = List([]const u8){};
var fallbackAnswer: ?[]const u8 = null;

fn fakeFallback(line: []const u8) ?[]const u8 {
    fallbackCalls.append(a.dupe(u8, line) catch unreachable);
    return fallbackAnswer;
}

test "suggest: completion is asked only when the history has nothing" {
    resetForTest();
    defer resetForTest();
    remember("echo one");
    completeFallback = fakeFallback;
    fallbackCalls.len = 0;
    fallbackAnswer = "echo other";

    try expectSuggestion("echo one", suggest("echo o"));
    try testing.expectEqual(@as(usize, 0), fallbackCalls.len);

    fallbackAnswer = "echo two";
    try expectSuggestion("echo two", suggest("echo t"));
    try testing.expectEqual(@as(usize, 1), fallbackCalls.len);
    try testing.expectEqualStrings("echo t", fallbackCalls.slice()[0]);

    // an entry that cannot run does not stop the fallback
    remember("zap-test-no-such-command --flag");
    fallbackAnswer = "zap-test.exe";
    try expectSuggestion("zap-test.exe", suggest("zap-"));
    try testing.expectEqual(@as(usize, 2), fallbackCalls.len);
}

test "suggest: a blank line does not reach completion, and no completion is no suggestion" {
    resetForTest();
    defer resetForTest();
    completeFallback = fakeFallback;
    fallbackCalls.len = 0;
    fallbackAnswer = "ls";
    try expectSuggestion(null, suggest(""));
    try expectSuggestion(null, suggest("  "));
    try testing.expectEqual(@as(usize, 0), fallbackCalls.len);

    fallbackAnswer = null;
    try expectSuggestion(null, suggest("l"));
    try testing.expectEqual(@as(usize, 1), fallbackCalls.len);

    completeFallback = null;
    try expectSuggestion(null, suggest("l"));
}

test "suggest: a completion that does not continue the line as typed is dropped" {
    resetForTest();
    defer resetForTest();
    completeFallback = fakeFallback;
    fallbackAnswer = "ls Documents";
    try expectSuggestion("ls Documents", suggest("ls Doc"));
    try expectSuggestion(null, suggest("ls doc")); // another case
    try expectSuggestion(null, suggest("ls Documents")); // nothing to add
    try expectSuggestion(null, suggest("ls Documents\\x")); // longer than the answer
    fallbackAnswer = "";
    try expectSuggestion(null, suggest("ls"));
}

test "newPrompt: forgets what the last prompt learned" {
    resetForTest();
    defer resetForTest();
    remember("zap-test-no-such-command --flag");
    remember("cd zap-test-no-such-folder");
    _ = suggest("zap");
    _ = suggest("cd z");
    try testing.expect(seen.entries.len >= 2);
    try testing.expectEqual(@as(?bool, false), seen.get(.command, "zap-test-no-such-command"));
    newPrompt();
    try testing.expectEqual(@as(usize, 0), seen.entries.len);
    try testing.expectEqual(@as(?bool, null), seen.get(.command, "zap-test-no-such-command"));
}

const testing_helpers = @import("testing/testing.zig");
