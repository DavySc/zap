// zap — syntax highlighting as you type, after fish's default theme
//
// The line is split the way exec.parseLine splits it, so what is painted as
// a command, an argument or a redirection target is what would run as one.
const std = @import("std");
const win = @import("win.zig");
const common = @import("common.zig");
const replxx = @import("replxx.zig");
const builtins = @import("builtins.zig");
const exec = @import("exec.zig");
const abbr = @import("abbr.zig");
const syntax = @import("syntax.zig");

// fish's default theme on the 16 terminal colours
pub const commandColor: c_int = replxx.COLOR_BRIGHTBLUE;
pub const errorColor: c_int = replxx.COLOR_BRIGHTRED;
pub const paramColor: c_int = replxx.COLOR_CYAN; // options too, as in fish
pub const quoteColor: c_int = replxx.COLOR_YELLOW;
pub const pipeColor: c_int = replxx.COLOR_GREEN;
pub const redirectionColor: c_int = replxx.COLOR_BRIGHTCYAN;
pub const variableColor: c_int = replxx.COLOR_BRIGHTMAGENTA;
// added to the colour of a word that names something on disk
pub const validPath: c_int = replxx.UNDERLINE;

// What paint asks the system. The tests put their own answers here.
pub const Checks = struct {
    // Can `name` (quotes removed, %NAME% replaced) run as a command?
    // `asTyped` says the name is letter for letter what was typed, which is
    // the only way a word can be an abbreviation.
    isCommand: *const fn (name: []const u8, asTyped: bool) bool = runnable,
    // Is `path` (quotes removed, %NAME% replaced) a file or a folder?
    pathExists: *const fn (path: []const u8) bool = onDisk,
    // Is `path` a file or a folder, or the beginning of the name of one?
    // fish underlines an argument as soon as it could still become a path.
    pathStarts: *const fn (path: []const u8) bool = startsOnDisk,
};

// a builtin, an abbreviation or a program
pub fn runnable(name: []const u8, asTyped: bool) bool {
    // `exit` is the shell's own, though not in the builtin table
    if (builtins.isBuiltin(name) or common.ciEql(name, "exit")) return true;
    if (asTyped and abbr.find(name) != null) return true;
    return exec.isCommand(name);
}

fn onDisk(path: []const u8) bool {
    return win.fileExists(path, common.a);
}

// One question to the folder, answered by its first match; the caller has
// made sure `path` holds no wildcard of its own.
fn startsOnDisk(path: []const u8) bool {
    if (win.fileExists(path, common.a)) return true;
    const pattern = common.concat(&.{ path, "*" });
    defer common.a.free(pattern);
    var it = win.FindIter.open(pattern, common.a) orelse return false;
    it.close();
    return true;
}

// --- answers remembered while one line is edited -------------------------------
//
// Every repaint sees the whole line again, so without this each keystroke
// would ask the disk about every word once more.

const Kind = enum { command, typedCommand, path, pathStart };
const Known = struct { kind: Kind, text: []u8, yes: bool };
var known: common.List(Known) = .{};

// Past this the line is not one a person is typing; stop asking the disk
// rather than grow without end.
const maxKnown = 1024;

// Forget the remembered answers. Call it before each new prompt: the command
// that just ran may have made, removed or installed anything, or changed folder.
pub fn newPrompt() void {
    for (known.slice()) |k| common.a.free(k.text);
    known.len = 0;
}

fn ask(kind: Kind, text: []const u8, checks: Checks) bool {
    for (known.slice()) |k| {
        if (k.kind == kind and std.mem.eql(u8, k.text, text)) return k.yes;
    }
    const full = known.len >= maxKnown;
    // a command still gets its answer (there are few, and exec has its own
    // cache); a path just goes without its underline
    if (full and (kind == .path or kind == .pathStart)) return false;
    const yes = switch (kind) {
        .command => checks.isCommand(text, false),
        .typedCommand => checks.isCommand(text, true),
        .path => checks.pathExists(text),
        .pathStart => checks.pathStarts(text),
    };
    if (!full) known.append(.{ .kind = kind, .text = common.a.dupe(u8, text) catch unreachable, .yes = yes });
    return yes;
}

// --- one word --------------------------------------------------------------------

// Longer words are painted but not looked up: fixed buffers keep a repaint
// free of allocation.
const maxWord = 1024;
const maxExpanded = 4096;

const Word = struct {
    // the word without its quotes, and for each byte the colour slot it
    // came from and whether it stood outside quotes
    text: [maxWord]u8 = undefined,
    slot: [maxWord]u32 = undefined,
    bare: [maxWord]bool = undefined,
    len: usize = 0,
    tooLong: bool = false,
    quoted: bool = false, // has a quote somewhere

    fn add(self: *Word, byte: u8, slot: usize, bare: bool) void {
        if (self.len == maxWord) {
            self.tooLong = true;
            return;
        }
        self.text[self.len] = byte;
        self.slot[self.len] = @intCast(slot);
        self.bare[self.len] = bare;
        self.len += 1;
    }
};

fn isCont(b: u8) bool {
    return b & 0xC0 == 0x80;
}

const endsWord = syntax.endsWord;

// The word's text with %NAME% replaced, as exec.expandVars does it; null when
// it is too long to look up. With `colors`, the references that stand outside
// quotes are painted on the way.
fn expand(w: *const Word, out: *[maxExpanded]u8, colors: ?[]c_int) ?[]u8 {
    if (w.tooLong) return null;
    const s = w.text[0..w.len];
    var n: usize = 0;
    var fits = true;
    var pos: usize = 0;
    while (pos < s.len) {
        const pct = std.mem.indexOfScalarPos(u8, s, pos, '%') orelse break;
        const end = std.mem.indexOfScalarPos(u8, s, pct + 1, '%') orelse break;
        const name = s[pct + 1 .. end];
        put(out, &n, &fits, s[pos..pct]);
        const value = if (name.len == 0) null else win.envVar(name, common.a);
        if (value) |v| {
            defer common.a.free(v);
            put(out, &n, &fits, v);
            pos = end + 1;
            if (colors) |cols| {
                for (pct..end + 1) |k| {
                    if (w.bare[k]) cols[w.slot[k]] = variableColor;
                }
            }
        } else {
            // not set: this % is just a %, and the next may open a real name
            put(out, &n, &fits, "%");
            pos = pct + 1;
        }
    }
    put(out, &n, &fits, s[pos..]);
    return if (fits) out[0..n] else null;
}

fn put(out: *[maxExpanded]u8, n: *usize, fits: *bool, bytes: []const u8) void {
    if (!fits.* or bytes.len > maxExpanded - n.*) {
        fits.* = false;
        return;
    }
    @memcpy(out[n.*..][0..bytes.len], bytes);
    n.* += bytes.len;
}

// \\server\share: asking about it can wait on the network for seconds, with
// the keyboard frozen meanwhile, so such a path is never looked up
fn isUnc(p: []const u8) bool {
    return p.len >= 2 and (p[0] == '\\' or p[0] == '/') and (p[1] == '\\' or p[1] == '/');
}

// has a folder or a drive in it: the rule exec.resolveCommand goes by
fn isPathLike(name: []const u8) bool {
    return std.mem.indexOfAny(u8, name, "/\\") != null or (name.len > 2 and name[1] == ':');
}

// worth a look at the disk; no file name holds one of *?"<>|
fn mayBePath(p: []const u8) bool {
    return p.len != 0 and !isUnc(p) and std.mem.indexOfAny(u8, p, "*?\"<>|") == null;
}

fn commandWordColor(w: *const Word, checks: Checks) c_int {
    var buf: [maxExpanded]u8 = undefined;
    // what cannot be looked up gets the benefit of the doubt
    const name = expand(w, &buf, null) orelse return commandColor;
    if (name.len == 0) return errorColor;
    if (isUnc(name)) return commandColor;
    const asTyped = !w.quoted and std.mem.eql(u8, name, w.text[0..w.len]);
    if (!ask(if (asTyped) .typedCommand else .command, name, checks)) return errorColor;
    return if (isPathLike(name)) commandColor | validPath else commandColor;
}

// null: not looked up
fn targetExists(w: *const Word, checks: Checks) ?bool {
    var buf: [maxExpanded]u8 = undefined;
    const name = expand(w, &buf, null) orelse return null;
    if (!mayBePath(name)) return null;
    return ask(.path, name, checks);
}

// an argument is underlined while it can still become a path, as in fish
fn argumentIsPath(w: *const Word, colors: []c_int, checks: Checks) bool {
    var buf: [maxExpanded]u8 = undefined;
    const name = expand(w, &buf, colors) orelse return false;
    // an option is not a file name
    if (!mayBePath(name) or name[0] == '-') return false;
    return ask(.pathStart, name, checks);
}

// --- the line --------------------------------------------------------------------

// Set a colour for each code point of `line`; blanks are left as they were.
// Does nothing unless there is exactly one slot per code point.
pub fn paint(line: []const u8, colors: []c_int, checks: Checks) void {
    if (colors.len != win.codePoints(line)) return;
    // not UTF-8: the first byte would have no slot
    if (line.len != 0 and isCont(line[0])) return;

    var i: usize = 0;
    var cp: usize = 0; // code points before line[i]
    var wantCommand = true; // the next word is a stage's command
    var redirect: enum { none, in, out } = .none; // the next word is its file
    while (i < line.len) {
        const c = line[i];
        if (syntax.isBlank(c)) {
            i += 1;
            cp += 1;
            continue;
        }
        if (syntax.operatorAt(line, i, true)) |op| {
            const col = if (op.op == .stray) errorColor else if (op.startsCommand()) pipeColor else redirectionColor;
            @memset(colors[cp..][0..op.len], col);
            if (op.startsCommand()) wantCommand = true;
            redirect = if (!op.takesFile()) .none else if (op.op == .in) .in else .out;
            i += op.len;
            cp += op.len;
            continue;
        }

        // A word, painted as an argument while it is read: plain parts in
        // the parameter colour, quoted parts and the quotes in the quote
        // colour. The loop follows parseLine's.
        var w = Word{};
        const first = cp;
        var quote: u8 = 0;
        var innerOpen = false;
        while (i < line.len) {
            const ch = line[i];
            var take: usize = 1;
            var col = paramColor;
            var text: ?u8 = ch;
            if (quote == 0) {
                if (endsWord(line, i)) break;
                if (ch == '"' or ch == '\'') {
                    quote = ch;
                    innerOpen = false;
                    w.quoted = true;
                    col = quoteColor;
                    text = null;
                }
            } else {
                col = quoteColor;
                if (ch == quote) {
                    quote = 0;
                    text = null;
                } else if (quote == '"' and ch == '\\' and i + 1 < line.len and line[i + 1] == '"' and
                    (innerOpen or !endsWord(line, i + 2)))
                {
                    // \" is a quote inside the string, unless it ends the word
                    innerOpen = !innerOpen;
                    text = '"';
                    take = 2;
                }
            }
            for (0..take) |_| {
                if (!isCont(line[i])) cp += 1;
                colors[cp - 1] = col;
                i += 1;
            }
            if (text) |t| w.add(t, cp - 1, col == paramColor);
        }
        const span = colors[first..cp];

        if (redirect != .none) {
            // the file of a redirection: one colour throughout, as in fish
            const exists = targetExists(&w, checks);
            var col = redirectionColor;
            if (exists == true) col |= validPath;
            // reading from a file that is not there cannot work
            if (exists == false and redirect == .in) col = errorColor;
            @memset(span, col);
            redirect = .none;
        } else if (wantCommand) {
            // also one colour throughout: a quoted command is still a command
            wantCommand = false;
            @memset(span, commandWordColor(&w, checks));
        } else if (argumentIsPath(&w, colors, checks)) {
            for (span) |*col| col.* |= validPath;
        }
    }
}

// the replxx highlighter callback: one colour per code point of `input`
pub fn callback(input: [*:0]const u8, colors: [*]c_int, size: c_int, userData: ?*anyopaque) callconv(.c) void {
    _ = userData;
    const line = std.mem.span(input);
    // an empty line is a fresh start, whether or not newPrompt was called
    if (line.len == 0) newPrompt();
    if (size <= 0) return;
    paint(line, colors[0..@intCast(size)], .{});
}

// --- tests -------------------------------------------------------------------

const testing = std.testing;
const testing_helpers = @import("testing/testing.zig");

const o: c_int = -1; // a slot the highlighter did not touch
const K = commandColor;
const E = errorColor;
const P = paramColor;
const Q = quoteColor;
const G = pipeColor;
const D = redirectionColor;
const V = variableColor;
const U = validPath;

// a made-up system: these commands and paths exist, nothing else does
const Fake = struct {
    var commandAsks: usize = 0;
    var pathAsks: usize = 0; // redirection targets: exact
    var startAsks: usize = 0; // arguments: a beginning will do

    const commands = [_][]const u8{ "git", "cd", "ls", "echo", "C:\\Program Files\\tool.exe", ".\\run.cmd", "\xc3\xa9t\xc3\xa9" };
    const abbrs = [_][]const u8{"gco"};
    const paths = [_][]const u8{ "src", "src\\main.zig", "my file.txt", "\xc3\xa9t\xc3\xa9.txt", "a", "-dash" };

    fn has(list: []const []const u8, s: []const u8) bool {
        for (list) |x| {
            if (std.mem.eql(u8, x, s)) return true;
        }
        return false;
    }

    fn isCommand(name: []const u8, asTyped: bool) bool {
        commandAsks += 1;
        return has(&commands, name) or (asTyped and has(&abbrs, name));
    }

    fn pathExists(path: []const u8) bool {
        pathAsks += 1;
        return has(&paths, path);
    }

    fn pathStarts(path: []const u8) bool {
        startAsks += 1;
        for (paths) |x| {
            if (std.mem.startsWith(u8, x, path)) return true;
        }
        return false;
    }

    const checks = Checks{ .isCommand = isCommand, .pathExists = pathExists, .pathStarts = pathStarts };

    fn reset() void {
        newPrompt();
        commandAsks = 0;
        pathAsks = 0;
        startAsks = 0;
    }
};

fn expectPaint(line: []const u8, want: []const c_int) !void {
    Fake.reset();
    var buf: [128]c_int = @splat(o);
    try testing.expectEqual(win.codePoints(line), want.len); // one colour per code point
    paint(line, buf[0..want.len], Fake.checks);
    try testing.expectEqualSlices(c_int, want, buf[0..want.len]);
    try testing.expectEqual(o, buf[want.len]); // nothing past the end
}

// the real checks, through the callback
fn expectCallback(line: [:0]const u8, want: []const c_int) !void {
    newPrompt();
    var buf: [128]c_int = @splat(o);
    try testing.expectEqual(win.codePoints(line), want.len);
    callback(line.ptr, &buf, @intCast(want.len), null);
    try testing.expectEqualSlices(c_int, want, buf[0..want.len]);
    try testing.expectEqual(o, buf[want.len]);
}

test "paint: && || and ; start a new command, a & on its own is an error" {
    try expectPaint("cd;cd", &.{ E, E, E, E, E }); // one word
    try expectPaint("cd; cd", &.{ K, K, G, o, K, K });
    try expectPaint("cd && git", &.{ K, K, o, G, G, o, K, K, K });
    try expectPaint("cd||cd", &.{ K, K, G, G, K, K });
    try expectPaint("git &", &.{ K, K, K, o, E });
    try expectPaint("cd 2>&1", &.{ K, K, o, D, D, D, D });
}

test "paint: a command that can run is bright blue" {
    try expectPaint("git", &.{ K, K, K });
    try expectPaint("cd", &.{ K, K });
    try expectPaint("  ls\t", &.{ o, o, K, K, o });
    try testing.expectEqual(replxx.COLOR_BRIGHTBLUE, K);
}

test "paint: a command that cannot run is bright red, also while it is typed" {
    try expectPaint("nope", &.{ E, E, E, E });
    try expectPaint("gi", &.{ E, E }); // not yet git
    try expectPaint("gitx", &.{ E, E, E, E });
    try expectPaint("nope x", &.{ E, E, E, E, o, P });
    try testing.expectEqual(replxx.COLOR_BRIGHTRED, E);
}

test "paint: the first word of every pipeline stage is a command" {
    try expectPaint("ls | git", &.{ K, K, o, G, o, K, K, K });
    try expectPaint("ls|nope|cd", &.{ K, K, G, E, E, E, E, G, K, K });
    try expectPaint("nope | ls x | gi", &.{ E, E, E, E, o, G, o, K, K, o, P, o, G, o, E, E });
    // nothing before the pipe: what follows is still a command
    try expectPaint("| git", &.{ G, o, K, K, K });
    // only the first word of a stage is one
    try expectPaint("echo cd nope", &.{ K, K, K, K, o, P, P, o, P, P, P, P });
}

test "paint: arguments and options are cyan" {
    try expectPaint("git commit -m", &.{ K, K, K, o, P, P, P, P, P, P, o, P, P });
    try expectPaint("ls --all /w x", &.{ K, K, o, P, P, P, P, P, o, P, P, o, P });
    try testing.expectEqual(replxx.COLOR_CYAN, P);
}

test "paint: quoted text is yellow, the quotes included" {
    try expectPaint("ls \"a b\"", &.{ K, K, o, Q, Q, Q, Q, Q });
    try expectPaint("ls 'x y'", &.{ K, K, o, Q, Q, Q, Q, Q });
    try expectPaint("ls \"\" x", &.{ K, K, o, Q, Q, o, P });
    // operators and the other kind of quote are text inside quotes
    try expectPaint("ls \"|<>'\" |", &.{ K, K, o, Q, Q, Q, Q, Q, Q, o, G });
    try expectPaint("ls '\"' x", &.{ K, K, o, Q, Q, Q, o, P });
    // a quoted part in the middle of a word
    try expectPaint("ls x\"y\"z", &.{ K, K, o, P, Q, Q, Q, P });
    try testing.expectEqual(replxx.COLOR_YELLOW, Q);
}

test "paint: an unclosed quote colours to the end of the line" {
    try expectPaint("ls \"x", &.{ K, K, o, Q, Q });
    try expectPaint("ls 'x | y > z", &.{ K, K, o, Q, Q, Q, Q, Q, Q, Q, Q, Q, Q });
    try expectPaint("ls x\"", &.{ K, K, o, P, Q });
}

test "paint: a backslash before a quote follows the parser's rule" {
    // \" inside a string is a quote: the string goes on to the last quote
    try expectPaint("ls \"x\\\"y\" z", &.{ K, K, o, Q, Q, Q, Q, Q, Q, o, P });
    // ...but before the end of the word it is a path's last backslash
    try expectPaint("ls \"x\\\" z", &.{ K, K, o, Q, Q, Q, Q, o, P });
    try expectPaint("ls \"x\\\"", &.{ K, K, o, Q, Q, Q, Q });
}

test "paint: a quoted command is looked up by its unquoted text" {
    try expectPaint("\"git\" x", &.{ K, K, K, K, K, o, P });
    try expectPaint("'cd'", &.{ K, K, K, K });
    try expectPaint("g\"i\"t", &.{ K, K, K, K, K });
    try expectPaint("'nope'", &.{ E, E, E, E, E, E });
    try expectPaint("ls | \"git\"", &.{ K, K, o, G, o, K, K, K, K, K });
    // still being typed: the text so far is what is looked up
    try expectPaint("\"gi", &.{ E, E, E });
    try expectPaint("\"git", &.{ K, K, K, K });
    // a name with a blank in it
    const tool = "\"C:\\Program Files\\tool.exe\" -v";
    var want: [30]c_int = @splat(K | U);
    want[27] = o;
    want[28] = P;
    want[29] = P;
    try expectPaint(tool, &want);
}

test "paint: an empty command name is an error and is not looked up" {
    try expectPaint("\"\"", &.{ E, E });
    try expectPaint("'' x", &.{ E, E, o, P });
    try testing.expectEqual(0, Fake.commandAsks);
}

test "paint: an abbreviation is a command only as typed" {
    try expectPaint("gco main", &.{ K, K, K, o, P, P, P, P });
    try expectPaint("ls | gco", &.{ K, K, o, G, o, K, K, K });
    // quoted, it would not expand
    try expectPaint("\"gco\"", &.{ E, E, E, E, E });
    try expectPaint("g'co'", &.{ E, E, E, E, E });
}

test "paint: an argument that names something on disk is underlined" {
    try expectPaint("ls src", &.{ K, K, o, P | U, P | U, P | U });
    // the beginning of a name will do, so the line shows a path taking shape
    try expectPaint("ls sr", &.{ K, K, o, P | U, P | U });
    try expectPaint("ls src\\ma", &.{ K, K, o, P | U, P | U, P | U, P | U, P | U, P | U });
    try expectPaint("ls sx", &.{ K, K, o, P, P }); // nothing starts like this
    try expectPaint("ls srcx", &.{ K, K, o, P, P, P, P });
    try expectPaint("ls src x a", &.{ K, K, o, P | U, P | U, P | U, o, P, o, P | U });
    // quotes are part of the word and keep their own colour
    try expectPaint("ls \"my file.txt\"", &.{ K, K, o, Q | U, Q | U, Q | U, Q | U, Q | U, Q | U, Q | U, Q | U, Q | U, Q | U, Q | U, Q | U, Q | U });
    try expectPaint("ls src\\\"main.zig\"", &.{ K, K, o, P | U, P | U, P | U, P | U, Q | U, Q | U, Q | U, Q | U, Q | U, Q | U, Q | U, Q | U, Q | U, Q | U });
    // an unclosed quote: the text so far
    try expectPaint("ls 'my file.txt", &.{ K, K, o, Q | U, Q | U, Q | U, Q | U, Q | U, Q | U, Q | U, Q | U, Q | U, Q | U, Q | U, Q | U });
    try testing.expectEqual(replxx.UNDERLINE, U);
}

test "paint: a command given as a path is underlined, a plain name is not" {
    try expectPaint(".\\run.cmd x", &.{ K | U, K | U, K | U, K | U, K | U, K | U, K | U, K | U, K | U, o, P });
    try expectPaint(".\\run.cm", &.{ E, E, E, E, E, E, E, E });
    try expectPaint("git", &.{ K, K, K });
    // the command is not asked about as a path
    try testing.expectEqual(0, Fake.pathAsks);
}

test "paint: words that cannot be a file, or must not be asked about, are not looked up" {
    // an option, even one that names a file
    try expectPaint("ls -dash", &.{ K, K, o, P, P, P, P, P });
    try testing.expectEqual(0, Fake.startAsks + Fake.pathAsks);
    // wildcards and other characters no file name has
    try expectPaint("ls *.zig a?", &.{ K, K, o, P, P, P, P, P, o, P, P });
    try testing.expectEqual(0, Fake.startAsks + Fake.pathAsks);
    try expectPaint("ls 'a|b' \"\"", &.{ K, K, o, Q, Q, Q, Q, Q, o, Q, Q });
    try testing.expectEqual(0, Fake.startAsks + Fake.pathAsks);
    // a network path could block the keyboard
    try expectPaint("ls \\\\pc\\x //pc/x", &.{ K, K, o, P, P, P, P, P, P, o, P, P, P, P, P, P });
    try testing.expectEqual(0, Fake.startAsks + Fake.pathAsks);
    // ...as a command too: painted as one, unseen
    try expectPaint("\\\\pc\\x a", &.{ K, K, K, K, K, K, o, P | U });
    try testing.expectEqual(0, Fake.commandAsks);
    try testing.expectEqual(1, Fake.startAsks);
    try expectPaint("ls > \\\\pc\\x", &.{ K, K, o, D, o, D, D, D, D, D, D });
    try testing.expectEqual(0, Fake.startAsks + Fake.pathAsks);
}

test "paint: pipes are green" {
    try expectPaint("|", &.{G});
    try expectPaint("ls | ls", &.{ K, K, o, G, o, K, K });
    try expectPaint("ls||", &.{ K, K, G, G });
    try testing.expectEqual(replxx.COLOR_GREEN, G);
}

test "paint: redirection operators and their targets are bright cyan" {
    try expectPaint("ls > out", &.{ K, K, o, D, o, D, D, D });
    try expectPaint("ls >> out", &.{ K, K, o, D, D, o, D, D, D });
    try expectPaint("ls>out x", &.{ K, K, D, D, D, D, o, P });
    try expectPaint("ls >", &.{ K, K, o, D });
    // three are an append and a redirection, as the parser reads them
    try expectPaint(">>>", &.{ D, D, D });
    // the target is one colour throughout, quotes and all
    try expectPaint("ls > \"o t\"", &.{ K, K, o, D, o, D, D, D, D, D });
    try expectPaint("ls > -dash", &.{ K, K, o, D, o, D | U, D | U, D | U, D | U, D | U });
    // a target is not the command: that is the next word
    try expectPaint("> out git x", &.{ D, o, D, D, D, o, K, K, K, o, P });
    try expectPaint("< src nope", &.{ D, o, D | U, D | U, D | U, o, E, E, E, E });
    // a pipe ends the wait for a target
    try expectPaint("ls > | git", &.{ K, K, o, D, o, G, o, K, K, K });
    try testing.expectEqual(replxx.COLOR_BRIGHTCYAN, D);
}

test "paint: a redirection target that exists is underlined" {
    try expectPaint("ls > src", &.{ K, K, o, D, o, D | U, D | U, D | U });
    try expectPaint("ls >> a", &.{ K, K, o, D, D, o, D | U });
    try expectPaint("ls < src\\main.zig", &.{ K, K, o, D, o, D | U, D | U, D | U, D | U, D | U, D | U, D | U, D | U, D | U, D | U, D | U, D | U });
    try expectPaint("ls<'a'", &.{ K, K, D, D | U, D | U, D | U });
    // a target is a whole name: the beginning of one is not there yet
    try expectPaint("ls > sr", &.{ K, K, o, D, o, D, D });
    try testing.expectEqual(0, Fake.startAsks);
}

test "paint: reading from a file that does not exist is an error" {
    try expectPaint("ls < gone", &.{ K, K, o, D, o, E, E, E, E });
    try expectPaint("ls < sr", &.{ K, K, o, D, o, E, E });
    try expectPaint("ls < \"go ne\" x", &.{ K, K, o, D, o, E, E, E, E, E, E, E, o, P });
    // writing makes the file: no error
    try expectPaint("ls > gone", &.{ K, K, o, D, o, D, D, D, D });
    // not looked up, so not known to be missing
    try expectPaint("ls < *", &.{ K, K, o, D, o, D });
}

test "paint: a %NAME% reference is bright magenta when the variable is set" {
    try testing.expect(win.setEnv("ZAP_HL_SET", "value", common.a));
    defer _ = win.setEnv("ZAP_HL_SET", null, common.a);
    _ = win.setEnv("ZAP_HL_UNSET", null, common.a);

    try expectPaint("ls %ZAP_HL_SET%", &.{ K, K, o, V, V, V, V, V, V, V, V, V, V, V, V });
    try expectPaint("ls %ZAP_HL_UNSET%", &.{ K, K, o, P, P, P, P, P, P, P, P, P, P, P, P, P, P });
    try expectPaint("ls x%ZAP_HL_SET%y", &.{ K, K, o, P, V, V, V, V, V, V, V, V, V, V, V, V, P });
    // names are matched as cmd.exe does: any case
    try expectPaint("ls %zap_hl_set%", &.{ K, K, o, V, V, V, V, V, V, V, V, V, V, V, V });
    // not closed, or nothing between: plain text
    try expectPaint("ls %ZAP_HL_SET", &.{ K, K, o, P, P, P, P, P, P, P, P, P, P, P });
    try expectPaint("ls %% 5%", &.{ K, K, o, P, P, o, P, P });
    // a % that opens no known name does not hide the reference after it
    try expectPaint("ls 5%x%ZAP_HL_SET%", &.{ K, K, o, P, P, P, V, V, V, V, V, V, V, V, V, V, V, V });
    try testing.expectEqual(replxx.COLOR_BRIGHTMAGENTA, V);
}

test "paint: text inside quotes keeps the quote colour, references too" {
    try testing.expect(win.setEnv("ZAP_HL_SET", "value", common.a));
    defer _ = win.setEnv("ZAP_HL_SET", null, common.a);

    try expectPaint("ls \"%ZAP_HL_SET%\"", &.{ K, K, o, Q, Q, Q, Q, Q, Q, Q, Q, Q, Q, Q, Q, Q, Q });
    try expectPaint("ls '%ZAP_HL_SET%'", &.{ K, K, o, Q, Q, Q, Q, Q, Q, Q, Q, Q, Q, Q, Q, Q, Q });
    // a reference half inside quotes: only the part outside changes colour
    try expectPaint("ls %ZAP_HL_\"SET\"%", &.{ K, K, o, V, V, V, V, V, V, V, V, Q, Q, Q, Q, Q, V });
}

test "paint: words are looked up with their variables replaced" {
    try testing.expect(win.setEnv("ZAP_HL_DIR", "src", common.a));
    defer _ = win.setEnv("ZAP_HL_DIR", null, common.a);
    try testing.expect(win.setEnv("ZAP_HL_CMD", "git", common.a));
    defer _ = win.setEnv("ZAP_HL_CMD", null, common.a);
    try testing.expect(win.setEnv("ZAP_HL_ABBR", "gco", common.a));
    defer _ = win.setEnv("ZAP_HL_ABBR", null, common.a);

    // %ZAP_HL_DIR%\main.zig is src\main.zig, which exists
    try expectPaint("ls %ZAP_HL_DIR%\\main.zig", &.{ K, K, o, V | U, V | U, V | U, V | U, V | U, V | U, V | U, V | U, V | U, V | U, V | U, V | U, P | U, P | U, P | U, P | U, P | U, P | U, P | U, P | U, P | U });
    try expectPaint("ls %ZAP_HL_DIR%x", &.{ K, K, o, V, V, V, V, V, V, V, V, V, V, V, V, P });
    try expectPaint("ls > %ZAP_HL_DIR%", &.{ K, K, o, D, o, D | U, D | U, D | U, D | U, D | U, D | U, D | U, D | U, D | U, D | U, D | U, D | U });
    // a command is one colour, the reference included
    try expectPaint("%ZAP_HL_CMD% x", &.{ K, K, K, K, K, K, K, K, K, K, K, K, o, P });
    // an abbreviation is what was typed, not what a variable holds
    try expectPaint("%ZAP_HL_ABBR%", &.{ E, E, E, E, E, E, E, E, E, E, E, E, E });
}

test "paint: colours are indexed by code point, not by byte" {
    // "été.txt" exists; é is two bytes, one slot
    try expectPaint("ls \xc3\xa9t\xc3\xa9.txt|x", &.{ K, K, o, P | U, P | U, P | U, P | U, P | U, P | U, P | U, G, E });
    try expectPaint("ls \xe6\x97\xa5\xe6\x9c\xac > \xf0\x9f\x9a\x80 x", &.{ K, K, o, P, P, o, D, o, D, o, P });
    try expectPaint("ls '\xc3\xa9t\xc3\xa8' |", &.{ K, K, o, Q, Q, Q, Q, Q, o, G });
    // a non-ASCII command, bare and quoted
    try expectPaint("\xc3\xa9t\xc3\xa9 | \xc3\xa9", &.{ K, K, K, o, G, o, E });
    try expectPaint("\"\xc3\xa9t\xc3\xa9\"|", &.{ K, K, K, K, K, G });
}

test "paint: a %NAME% reference after non-ASCII text lands on its own code points" {
    try testing.expect(win.setEnv("ZAP_HL_SET", "value", common.a));
    defer _ = win.setEnv("ZAP_HL_SET", null, common.a);
    try expectPaint("ls \xc3\xa9%ZAP_HL_SET%\xe6\x97\xa5", &.{ K, K, o, P, V, V, V, V, V, V, V, V, V, V, V, V, P });
}

test "paint: an empty line or a blank one sets nothing" {
    try expectPaint("", &.{});
    try expectPaint("   ", &.{ o, o, o });
    try expectPaint("\t \r", &.{ o, o, o });
}

test "paint: a colour count that is not the line's code point count leaves the colours alone" {
    Fake.reset();
    var buf: [16]c_int = @splat(o);
    const untouched: [16]c_int = @splat(o);
    paint("cd | ls", buf[0..6], Fake.checks);
    try testing.expectEqualSlices(c_int, &untouched, &buf);
    paint("cd | ls", buf[0..8], Fake.checks);
    try testing.expectEqualSlices(c_int, &untouched, &buf);
    paint("cd | ls", buf[0..0], Fake.checks);
    try testing.expectEqualSlices(c_int, &untouched, &buf);
    // the byte length of a non-ASCII line is not its size
    paint("ls \xc3\xa9|", buf[0..6], Fake.checks);
    try testing.expectEqualSlices(c_int, &untouched, &buf);
    paint("", buf[0..1], Fake.checks);
    try testing.expectEqualSlices(c_int, &untouched, &buf);
    // a line that starts in the middle of a character is not painted at all
    paint("\xa9 ls", buf[0..3], Fake.checks);
    try testing.expectEqualSlices(c_int, &untouched, &buf);
    try testing.expectEqual(0, Fake.commandAsks);
}

test "paint: the same word is asked about once, and not again on the next repaint" {
    Fake.reset();
    var buf: [32]c_int = @splat(o);
    const line = "ls a a 'a' x > a | ls a";
    paint(line, buf[0..line.len], Fake.checks);
    try testing.expectEqual(2, Fake.startAsks); // the arguments "a" and "x"
    try testing.expectEqual(1, Fake.pathAsks); // the target "a"
    try testing.expectEqual(1, Fake.commandAsks); // "ls"
    const first = buf;

    paint(line, buf[0..line.len], Fake.checks);
    try testing.expectEqual(2, Fake.startAsks);
    try testing.expectEqual(1, Fake.pathAsks);
    try testing.expectEqual(1, Fake.commandAsks);
    try testing.expectEqualSlices(c_int, &first, &buf); // the remembered answers paint the same

    // one more character: only the new word is asked about
    const longer = "ls a a 'a' x > a | ls ab";
    paint(longer, buf[0..longer.len], Fake.checks);
    try testing.expectEqual(3, Fake.startAsks);
    try testing.expectEqual(1, Fake.pathAsks);
    try testing.expectEqual(1, Fake.commandAsks);

    newPrompt();
    paint(line, buf[0..line.len], Fake.checks);
    try testing.expectEqual(5, Fake.startAsks);
    try testing.expectEqual(2, Fake.pathAsks);
    try testing.expectEqual(2, Fake.commandAsks);
}

test "paint: a name is remembered apart for each thing it can be" {
    Fake.reset();
    var buf: [32]c_int = @splat(o);
    // typed, gco is an abbreviation; quoted it is no command; as an
    // argument it may begin a path, as a target it must be one
    const line = "gco gco|'gco'>gco<src src";
    paint(line, buf[0..line.len], Fake.checks);
    try testing.expectEqualSlices(c_int, &.{ K, K, K, o, P, P, P, G, E, E, E, E, E, D, D, D, D, D, D | U, D | U, D | U, o, P | U, P | U, P | U }, buf[0..line.len]);
    try testing.expectEqual(2, Fake.commandAsks);
    try testing.expectEqual(2, Fake.startAsks);
    try testing.expectEqual(2, Fake.pathAsks);
}

test "paint: once too much is remembered, paths go unasked and commands are still answered" {
    Fake.reset();
    var name: [8]u8 = undefined;
    for (0..maxKnown) |n| {
        const text = std.fmt.bufPrint(&name, "w{d}", .{n}) catch unreachable;
        try testing.expect(!ask(.path, text, Fake.checks));
    }
    try testing.expectEqual(maxKnown, Fake.pathAsks);
    try testing.expectEqual(maxKnown, known.len);

    var buf: [8]c_int = @splat(o);
    paint("git src", buf[0..7], Fake.checks);
    try testing.expectEqualSlices(c_int, &.{ K, K, K, o, P, P, P }, buf[0..7]);
    try testing.expectEqual(maxKnown, Fake.pathAsks);
    try testing.expectEqual(0, Fake.startAsks);
    try testing.expectEqual(1, Fake.commandAsks);
    try testing.expectEqual(maxKnown, known.len);

    newPrompt();
    try testing.expectEqual(0, known.len);
    paint("git src", buf[0..7], Fake.checks);
    try testing.expectEqualSlices(c_int, &.{ K, K, K, o, P | U, P | U, P | U }, buf[0..7]);
}

test "paint: a word too long to look up is painted and not asked about" {
    Fake.reset();
    const n = maxWord + 1;
    var line: [3 + n]u8 = @splat('a');
    line[0] = 'l';
    line[1] = 's';
    line[2] = ' ';
    var buf: [3 + n + 1]c_int = @splat(o);
    paint(&line, buf[0 .. 3 + n], Fake.checks);
    try testing.expectEqualSlices(c_int, &.{ K, K, o, P, P }, buf[0..5]);
    for (buf[3 .. 3 + n]) |col| try testing.expectEqual(P, col);
    try testing.expectEqual(o, buf[3 + n]);
    try testing.expectEqual(0, Fake.startAsks);

    // as a command: blue, since nobody looked
    Fake.reset();
    paint(line[3..], buf[0..n], Fake.checks);
    for (buf[0..n]) |col| try testing.expectEqual(K, col);
    try testing.expectEqual(0, Fake.commandAsks);

    // one byte shorter is looked up
    paint(line[4..], buf[0 .. n - 1], Fake.checks);
    for (buf[0 .. n - 1]) |col| try testing.expectEqual(E, col);
    try testing.expectEqual(1, Fake.commandAsks);
}

test "paint: a variable too long to look up with leaves the word unchecked" {
    const big: [maxExpanded]u8 = @splat('a');
    try testing.expect(win.setEnv("ZAP_HL_BIG", &big, common.a));
    defer _ = win.setEnv("ZAP_HL_BIG", null, common.a);
    // the reference is still painted
    try expectPaint("ls x%ZAP_HL_BIG%", &.{ K, K, o, P, V, V, V, V, V, V, V, V, V, V, V, V });
    try testing.expectEqual(0, Fake.startAsks);
    try expectPaint("ls < x%ZAP_HL_BIG%", &.{ K, K, o, D, o, D, D, D, D, D, D, D, D, D, D, D, D, D });
    try testing.expectEqual(0, Fake.pathAsks);
}

test "callback: builtins and exit are commands, in any case" {
    try expectCallback("cd", &.{ K, K });
    try expectCallback("echo hi", &.{ K, K, K, K, o, P, P });
    try expectCallback("ECHO", &.{ K, K, K, K });
    try expectCallback("  ls\t-la", &.{ o, o, K, K, o, P, P, P });
    try expectCallback("\"cd\" x", &.{ K, K, K, K, o, P });
    try expectCallback("'echo'", &.{ K, K, K, K, K, K });
    try expectCallback("ls | pwd", &.{ K, K, o, G, o, K, K, K });
    try expectCallback("exit", &.{ K, K, K, K });
    try expectCallback("Exit 3", &.{ K, K, K, K, o, P });
    for (builtins.builtinNames()) |name| try testing.expect(runnable(name, true));
}

test "callback: a first word that is no command is bright red" {
    try expectCallback("zap-no-such", &.{ E, E, E, E, E, E, E, E, E, E, E });
    try expectCallback("ec", &.{ E, E }); // not yet a builtin
    try expectCallback("cdx", &.{ E, E, E });
    try expectCallback("ls|zznope", &.{ K, K, G, E, E, E, E, E, E });
    // the bare and the quoted part make one name
    try expectCallback("ec\"\"", &.{ E, E, E, E });
    try expectCallback("c\"d\" x", &.{ K, K, K, K, o, P });
}

test "callback: a size that is not the line's code point count leaves the colours alone" {
    var buf: [16]c_int = @splat(o);
    const untouched: [16]c_int = @splat(o);
    callback("cd | ls", &buf, 6, null);
    try testing.expectEqualSlices(c_int, &untouched, &buf);
    callback("cd | ls", &buf, 8, null);
    try testing.expectEqualSlices(c_int, &untouched, &buf);
    callback("cd | ls", &buf, 0, null);
    try testing.expectEqualSlices(c_int, &untouched, &buf);
    callback("cd | ls", &buf, -1, null);
    try testing.expectEqualSlices(c_int, &untouched, &buf);
    callback("ls \xc3\xa9|", &buf, 6, null);
    try testing.expectEqualSlices(c_int, &untouched, &buf);
    callback("", &buf, 1, null);
    try testing.expectEqualSlices(c_int, &untouched, &buf);
}

test "callback: an empty line forgets what was remembered" {
    Fake.reset();
    try testing.expect(ask(.path, "src", Fake.checks));
    try testing.expectEqual(1, known.len);
    var buf: [4]c_int = @splat(o);
    callback("", &buf, 0, null);
    try testing.expectEqual(0, known.len);
    try testing.expectEqual(o, buf[0]);
}

test "callback: a program on PATH is a command, a real file is underlined" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    // answers other tests left behind were given in other folders
    exec.forgetStale();
    try expectCallback("cmd -c", &.{ K, K, K, o, P, P });
    try expectCallback("cmd.exe", &.{ K, K, K, K, K, K, K });
    try expectCallback("CMD|x", &.{ K, K, K, G, E });
    try expectCallback("\"cmd\"", &.{ K, K, K, K, K });

    const dir = testing_helpers.tempDir("highlight");
    defer testing_helpers.removeTree(dir);
    const old = win.currentDir(common.a);
    try testing.expect(win.setCurrentDir(dir, common.a));
    defer _ = win.setCurrentDir(old, common.a);
    testing_helpers.writeFile(testing_helpers.join(dir, "a b.txt"), "x");
    testing_helpers.writeFile(testing_helpers.join(dir, "run.cmd"), "@echo off\r\n");
    win.makeDir(testing_helpers.join(dir, "sub"), common.a);

    // "su" begins "sub"; nothing begins with "sx"
    try expectCallback("ls sub su sx", &.{ K, K, o, P | U, P | U, P | U, o, P | U, P | U, o, P, P });
    try expectCallback("ls sub\\ sub\\x", &.{ K, K, o, P | U, P | U, P | U, P | U, o, P, P, P, P, P });
    try expectCallback("ls > su", &.{ K, K, o, D, o, D, D });
    try expectCallback("ls 'a b.txt'", &.{ K, K, o, Q | U, Q | U, Q | U, Q | U, Q | U, Q | U, Q | U, Q | U, Q | U });
    try expectCallback("ls < a.txt", &.{ K, K, o, D, o, E, E, E, E, E });
    try expectCallback(".\\run x", &.{ K | U, K | U, K | U, K | U, K | U, o, P });
    try expectCallback(".\\ru", &.{ E, E, E, E });

    // an answer is kept until the next prompt
    var buf: [8]c_int = @splat(o);
    newPrompt();
    callback("ls new", &buf, 6, null);
    try testing.expectEqualSlices(c_int, &.{ K, K, o, P, P, P }, buf[0..6]);
    testing_helpers.writeFile(testing_helpers.join(dir, "new"), "x");
    callback("ls new", &buf, 6, null);
    try testing.expectEqualSlices(c_int, &.{ K, K, o, P, P, P }, buf[0..6]);
    newPrompt();
    callback("ls new", &buf, 6, null);
    try testing.expectEqualSlices(c_int, &.{ K, K, o, P | U, P | U, P | U }, buf[0..6]);
}
