// zap-zig — tab completion, after fish: commands where a command is expected,
// %VARIABLES%, and paths everywhere else; the best kind of match wins
const std = @import("std");
const replxx = @import("replxx.zig");
const win = @import("win.zig");
const common = @import("common.zig");
const builtins = @import("builtins.zig");
const exec = @import("exec.zig");
const abbr = @import("abbr.zig");
const syntax = @import("syntax.zig");
const pathindex = @import("pathindex.zig");
const tools = @import("tools.zig");

const List = common.List;
const a = common.a;

fn ciPrefix(prefix: []const u8, s: []const u8) bool {
    if (prefix.len > s.len) return false;
    return std.ascii.eqlIgnoreCase(s[0..prefix.len], prefix);
}

// How well a name answers what was typed, 0 the best: it starts with it, it
// starts with it in another case, it contains it in any case. Only the best
// tier that has any match is offered, so "doc" finds "My Documents" as long as
// nothing starts with "doc".
const worstTier: u8 = 2;

fn matchTier(typed: []const u8, name: []const u8) ?u8 {
    if (std.mem.startsWith(u8, name, typed)) return 0;
    if (ciPrefix(typed, name)) return 1;
    if (std.ascii.findIgnoreCase(name, typed) != null) return 2;
    return null;
}

// arena for everything a callback hands out: replxx copies its strings
// immediately, so this resets safely at the start of every callback
var cbArena = std.heap.ArenaAllocator.init(a);

// currentWord's own: it is asked on keystrokes that never reach a callback,
// so in cbArena its answers would pile up, and resetting cbArena for it would
// take a firstCandidate result away from under its caller
var wordArena = std.heap.ArenaAllocator.init(a);

fn arenaDupe(s: []const u8) []u8 {
    return cbArena.allocator().dupe(u8, s) catch unreachable;
}

fn arenaConcat(parts: []const []const u8) []u8 {
    return std.mem.concat(cbArena.allocator(), u8, parts) catch unreachable;
}

fn arenaDupZ(s: []const u8) [:0]u8 {
    const buf = cbArena.allocator().alloc(u8, s.len + 1) catch unreachable;
    @memcpy(buf[0..s.len], s);
    buf[s.len] = 0;
    return buf[0..s.len :0];
}

// --- what touches the system, so that the tests can stand in for it

pub const Entry = struct { name: []u8, isDir: bool };

pub const Sys = struct {
    builtinNames: *const fn () []const []const u8,
    abbrNames: *const fn () []const []const u8,
    pathNames: *const fn () []const []const u8,
    // every variable's name, allocated with `alloc`
    envNames: *const fn (alloc: std.mem.Allocator) []const []const u8,
    // appends what is in `dir` (never "." and ".."), names allocated with
    // common.a; false, and nothing, when there is no such folder
    listFolder: *const fn (dir: []const u8, out: *List(Entry)) bool,
    // where a relative `dir` starts from, allocated with `alloc`
    currentDir: *const fn (alloc: std.mem.Allocator) []const u8,
    // a whole file, allocated with `alloc`; null when it cannot be read
    readFile: *const fn (path: []const u8, alloc: std.mem.Allocator) ?[]const u8,
};

// A folder with more entries than this is cut off: listing runs on keystrokes.
const maxListed: usize = 4096;

fn pathNamesReal() []const []const u8 {
    return pathindex.names();
}

fn envNamesReal(alloc: std.mem.Allocator) []const []const u8 {
    return win.envNames(alloc);
}

fn listFolderReal(dir: []const u8, out: *List(Entry)) bool {
    if (dir.len == 0) return false;
    const last = dir[dir.len - 1];
    const pattern = common.concat(&.{ dir, if (last == '\\' or last == '/') "" else "\\", "*" });
    defer a.free(pattern);
    var it = win.FindIter.open(pattern, a) orelse return false;
    defer it.close();
    while (it.next()) |_| {
        if (out.len == maxListed) break;
        const name = it.name(a);
        if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) {
            a.free(name);
            continue;
        }
        out.append(.{ .name = name, .isDir = it.isDir() });
    }
    return true;
}

fn currentDirReal(alloc: std.mem.Allocator) []const u8 {
    // the tests' kernel32 stand-in has no folders, so no current one either
    if (@import("builtin").os.tag != .windows) return "";
    return win.currentDir(alloc);
}

fn readFileReal(path: []const u8, alloc: std.mem.Allocator) ?[]const u8 {
    if (@import("builtin").os.tag != .windows) return null;
    return win.readFileAlloc(path, alloc);
}

pub const realSys = Sys{
    .builtinNames = builtins.builtinNames,
    .abbrNames = abbr.names,
    .pathNames = pathNamesReal,
    .envNames = envNamesReal,
    .listFolder = listFolderReal,
    .currentDir = currentDirReal,
    .readFile = readFileReal,
};

// The last folder listed. Typing a name asks for the same folder on every
// keystroke; this reads it from disk once.
var listed: List(Entry) = .{};
var listedFolder: ?[]u8 = null; // "current folder|folder as asked for"
var listedExists = false; // there is such a folder
var lastLine: []u8 = &.{}; // what firstCandidate was last asked about

// Forget what was read from disk. Call before each prompt: a command may have
// created or removed files, or changed the current folder.
pub fn newPrompt() void {
    forgetFolder();
    project = .{};
    _ = projectArena.reset(.retain_capacity);
}

fn forgetFolder() void {
    for (listed.slice()) |e| a.free(e.name);
    listed.len = 0;
    if (listedFolder) |f| a.free(f);
    listedFolder = null;
    listedExists = false;
}

// also sets listedExists
fn folderEntries(sys: *const Sys, dir: []const u8) []const Entry {
    // | cannot be part of a path
    const key = arenaConcat(&.{ sys.currentDir(cbArena.allocator()), "|", dir });
    if (listedFolder) |f| {
        if (std.mem.eql(u8, f, key)) return listed.slice();
    }
    forgetFolder();
    listedExists = sys.listFolder(dir, &listed);
    listedFolder = a.dupe(u8, key) catch unreachable;
    return listed.slice();
}

// --- candidates
//
// Candidates are collected first and quoted as one set: replxx extends the
// word by what they have in common, so either all of them start with a quote
// or none does. A set is quoted when the user opened a quote or when any
// member would be split by the tokenizer. A folder is left open, so the next
// Tab carries on inside it.
const Candidate = struct {
    text: []const u8,
    isDir: bool,
    pathCmd: bool = false, // a program on PATH: its name is the same in any case
    rank: usize = unranked, // among a tool's own words, 0 the most used
};
const unranked = std.math.maxInt(usize);
var found: List(Candidate) = .{};
var bestTier: u8 = worstTier; // of what is in `found`

// `text` must stay valid until the callback is over; a worse tier than one
// already seen is dropped, a better one drops what was seen
fn offer(c: Candidate, tier: u8) void {
    if (tier > bestTier) return;
    if (tier < bestTier) {
        found.len = 0;
        bestTier = tier;
    }
    found.append(c);
}

fn candidateLess(_: void, x: Candidate, y: Candidate) bool {
    const order = std.ascii.orderIgnoreCase(x.text, y.text);
    if (order != .eq) return order == .lt;
    if (x.pathCmd != y.pathCmd) return y.pathCmd;
    if (std.mem.eql(u8, x.text, y.text)) return x.rank < y.rank;
    return std.mem.lessThan(u8, x.text, y.text);
}

// Sorted without regard to case, each name once. A program on PATH is the
// same command as a builtin or abbreviation of that name in any case; two
// abbreviations that differ only in case are two abbreviations.
fn sortAndDedupe() void {
    const all = found.slice();
    std.mem.sort(Candidate, all, {}, candidateLess);
    var kept: usize = 0;
    for (all) |c| {
        if (kept != 0) {
            const prev = all[kept - 1].text;
            if (std.mem.eql(u8, prev, c.text)) continue;
            if (c.pathCmd and std.ascii.eqlIgnoreCase(prev, c.text)) continue;
        }
        all[kept] = c;
        kept += 1;
    }
    found.len = kept;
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
    return arenaConcat(&.{ quote, c.text, if (c.isDir) "" else quote });
}

fn addNames(typed: []const u8, names: []const []const u8, pathCmd: bool) void {
    for (names) |name| {
        if (matchTier(typed, name)) |tier| offer(.{ .text = name, .isDir = false, .pathCmd = pathCmd }, tier);
    }
}

fn addCommands(sys: *const Sys, typed: []const u8) void {
    addNames(typed, sys.builtinNames(), false);
    addNames(typed, sys.abbrNames(), false);
    addNames(typed, sys.pathNames(), true);
}

// `typed` is what follows the opening %
fn addEnvNames(sys: *const Sys, typed: []const u8) void {
    for (sys.envNames(cbArena.allocator())) |name| {
        const tier = matchTier(typed, name) orelse continue;
        offer(.{ .text = arenaConcat(&.{ "%", name, "%" }), .isDir = false }, tier);
    }
}

// %NAME% replaced by its value, as exec does before it runs a line; an
// unknown name stays as it is
fn expandVars(s: []const u8) []const u8 {
    if (std.mem.indexOfScalar(u8, s, '%') == null) return s;
    var out = List(u8){};
    defer if (out.items.len != 0) a.free(out.items);
    var pos: usize = 0;
    while (std.mem.indexOfScalarPos(u8, s, pos, '%')) |pct| {
        const end = std.mem.indexOfScalarPos(u8, s, pct + 1, '%') orelse break;
        out.appendSlice(s[pos..pct]);
        const value = if (end == pct + 1) null else win.envVar(s[pct + 1 .. end], cbArena.allocator());
        if (value) |v| {
            out.appendSlice(v);
            pos = end + 1;
        } else {
            out.append('%');
            pos = pct + 1;
        }
    }
    out.appendSlice(s[pos..]);
    return arenaDupe(out.slice());
}

// Set while firstCandidate works: it runs on every keystroke, so it must not
// do what may take seconds.
var asYouType = false;

// "\\server\share": asking for a server that does not answer blocks until
// Windows gives up on it. Tab may wait for that, typing may not.
fn isNetworkPath(dir: []const u8) bool {
    return dir.len >= 2 and (dir[0] == '\\' or dir[0] == '/') and (dir[1] == '\\' or dir[1] == '/');
}

// What is in the folder `dirPart` names (the current one when empty). The
// folder part is kept as typed. As in fish, a name that starts with a dot is
// offered only when the typed name starts with one.
//
// `lead` is what comes before the path in the same word ("--project="), and
// `from` the folder the line will be in by then, "" for the current one.
const Paths = struct { lead: []const u8 = "", foldersOnly: bool = false, files: tools.Files = .any, from: []const u8 = "" };

fn addPaths(sys: *const Sys, dirPart: []const u8, typed: []const u8, opt: Paths) void {
    const named = if (dirPart.len == 0) "." else expandVars(dirPart);
    const dir = if (opt.from.len == 0) named else under(cbArena.allocator(), opt.from, named);
    if (asYouType and isNetworkPath(dir)) return;
    const wantDot = typed.len != 0 and typed[0] == '.';
    const entries = folderEntries(sys, dir);
    // as in fish, "." and ".." are offered only for exactly that: "cd .."
    // and Tab goes on with "..\"
    if (listedExists and (std.mem.eql(u8, typed, ".") or std.mem.eql(u8, typed, ".."))) {
        offer(.{ .text = arenaConcat(&.{ opt.lead, dirPart, typed, "\\" }), .isDir = true }, 0);
    }
    for (entries) |e| {
        if (!e.isDir and (opt.foldersOnly or !tools.fits(opt.files, e.name))) continue;
        if (!wantDot and e.name.len != 0 and e.name[0] == '.') continue;
        const tier = matchTier(typed, e.name) orelse continue;
        if (tier > bestTier) continue;
        const text = arenaConcat(&.{ opt.lead, dirPart, e.name, if (e.isDir) "\\" else "" });
        offer(.{ .text = text, .isDir = e.isDir }, tier);
    }
}

// --- a tool's own words (see tools.zig)

// Read from the project around `from`, once per prompt.
const Project = struct {
    from: []const u8 = "",
    scripts: ?[]const []const u8 = null,
    bins: ?[]const []const u8 = null,
    branches: ?[]const Branch = null,
};
const Branch = struct { name: []const u8, remote: []const u8 = "" }; // remote: "origin/", or "" for a local one
var project = Project{};
var projectArena = std.heap.ArenaAllocator.init(a);

// `name` in the current folder or the nearest one above it that has it, and
// that folder
const Nearest = struct { dir: []const u8, text: []const u8 };

fn nearest(sys: *const Sys, name: []const u8) ?Nearest {
    const alloc = projectArena.allocator();
    var dir = std.mem.trimEnd(u8, if (project.from.len != 0) project.from else sys.currentDir(alloc), "\\/");
    if (isNetworkPath(dir)) return null; // see addPaths
    while (dir.len != 0) {
        const path = std.mem.concat(alloc, u8, &.{ dir, "\\", name }) catch unreachable;
        if (sys.readFile(path, alloc)) |text| return .{ .dir = dir, .text = text };
        dir = dir[0 .. std.mem.lastIndexOfAny(u8, dir, "\\/") orelse return null];
    }
    return null;
}

fn projectScripts(sys: *const Sys) []const []const u8 {
    if (project.scripts == null) {
        const manifest = nearest(sys, "package.json");
        project.scripts = if (manifest) |f| tools.scriptNames(projectArena.allocator(), f.text) else &.{};
    }
    return project.scripts.?;
}

// The scripts of the package in `dir`, which an option names.
fn scriptsIn(sys: *const Sys, from: []const u8, dir: []const u8) []const []const u8 {
    const alloc = cbArena.allocator();
    const base = if (from.len != 0) from else sys.currentDir(alloc);
    const path = under(alloc, base, expandVars(dir));
    if (isNetworkPath(path)) return &.{};
    const text = sys.readFile(std.mem.concat(alloc, u8, &.{ path, "\\package.json" }) catch unreachable, alloc) orelse return &.{};
    return tools.scriptNames(alloc, text);
}

// The folder `cd target` leads to from `from`, spelled out.
fn afterCd(sys: *const Sys, from: []const u8, target: []const u8) []const u8 {
    const alloc = cbArena.allocator();
    if (target.len == 0 or std.mem.eql(u8, target, "-")) return from; // not worth working out
    const base = if (from.len != 0) from else sys.currentDir(alloc);
    const path = under(alloc, base, expandVars(target));
    // without "." and "..", so that the folders above it can be walked
    var parts: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeAny(u8, path, "\\/");
    while (it.next()) |part| {
        if (std.mem.eql(u8, part, ".")) continue;
        if (!std.mem.eql(u8, part, "..")) parts.append(alloc, part) catch unreachable else if (parts.items.len > 1) _ = parts.pop();
    }
    if (isNetworkPath(path) or parts.items.len == 0 or parts.items[0].len != 2 or parts.items[0][1] != ':') return from;
    return std.mem.join(alloc, "\\", parts.items) catch unreachable;
}

fn projectBins(sys: *const Sys) []const []const u8 {
    if (project.bins) |b| return b;
    const alloc = projectArena.allocator();
    var out: std.ArrayList([]const u8) = .empty;
    if (nearest(sys, "package.json")) |f| {
        var entries = List(Entry){};
        _ = sys.listFolder(std.mem.concat(alloc, u8, &.{ f.dir, "\\node_modules\\.bin" }) catch unreachable, &entries);
        for (entries.slice()) |e| {
            if (std.ascii.endsWithIgnoreCase(e.name, ".cmd"))
                out.append(alloc, alloc.dupe(u8, e.name[0 .. e.name.len - 4]) catch unreachable) catch unreachable;
            a.free(e.name);
        }
        if (entries.items.len != 0) a.free(entries.items);
    }
    project.bins = out.items;
    return out.items;
}

const maxBranches = 4096;

fn projectBranches(sys: *const Sys) []const Branch {
    if (project.branches) |b| return b;
    const alloc = projectArena.allocator();
    var out: std.ArrayList(Branch) = .empty;
    if (gitFolder(sys)) |dir| {
        // the loose ones first: those are the branches worked on lately
        addLooseRefs(sys, &out, dir, "refs/heads", 0);
        if (sys.readFile(std.mem.concat(alloc, u8, &.{ dir, "\\packed-refs" }) catch unreachable, alloc)) |text| {
            var lines = std.mem.splitScalar(u8, text, '\n');
            while (lines.next()) |line| {
                if (tools.packedRef(line)) |ref| addBranch(&out, ref);
            }
        }
        addLooseRefs(sys, &out, dir, "refs/remotes", 0);
    }
    project.branches = out.items;
    return out.items;
}

// "refs/heads/x" is a branch, "refs/remotes/origin/x" one of origin's
fn addBranch(out: *std.ArrayList(Branch), ref: []const u8) void {
    const heads = "refs/heads/";
    const remotes = "refs/remotes/";
    if (out.items.len >= maxBranches) return;
    const branch: Branch = if (std.mem.startsWith(u8, ref, heads))
        .{ .name = ref[heads.len..] }
    else if (std.mem.startsWith(u8, ref, remotes)) blk: {
        const rest = ref[remotes.len..];
        const slash = std.mem.indexOfScalar(u8, rest, '/') orelse return;
        if (std.mem.eql(u8, rest[slash + 1 ..], "HEAD")) return;
        break :blk .{ .name = rest[slash + 1 ..], .remote = rest[0 .. slash + 1] };
    } else return;
    out.append(projectArena.allocator(), branch) catch unreachable;
}

// a branch that changed since git last packed them is a file, a/b one in a folder a
fn addLooseRefs(sys: *const Sys, out: *std.ArrayList(Branch), gitDir: []const u8, ref: []const u8, depth: usize) void {
    if (depth > 8 or out.items.len >= maxBranches) return;
    const alloc = projectArena.allocator();
    const path = std.mem.concat(alloc, u8, &.{ gitDir, "\\", ref }) catch unreachable;
    std.mem.replaceScalar(u8, path, '/', '\\');
    var entries = List(Entry){};
    _ = sys.listFolder(path, &entries);
    for (entries.slice()) |e| {
        const name = std.mem.concat(alloc, u8, &.{ ref, "/", e.name }) catch unreachable;
        if (e.isDir) addLooseRefs(sys, out, gitDir, name, depth + 1) else if (!std.mem.endsWith(u8, name, ".lock")) addBranch(out, name);
        a.free(e.name);
    }
    if (entries.items.len != 0) a.free(entries.items);
}

// The folder that holds the branches. In a worktree .git is a file that names
// the worktree's own folder, and that one names the shared folder.
fn gitFolder(sys: *const Sys) ?[]const u8 {
    const alloc = projectArena.allocator();
    if (nearest(sys, ".git\\HEAD")) |f| return std.mem.concat(alloc, u8, &.{ f.dir, "\\.git" }) catch unreachable;
    const pointer = nearest(sys, ".git") orelse return null;
    const prefix = "gitdir:";
    if (!std.mem.startsWith(u8, pointer.text, prefix)) return null;
    const own = under(alloc, pointer.dir, common.trim(pointer.text[prefix.len..]));
    if (isNetworkPath(own)) return null;
    const shared = sys.readFile(std.mem.concat(alloc, u8, &.{ own, "\\commondir" }) catch unreachable, alloc) orelse return own;
    return under(alloc, own, common.trim(shared));
}

// `path` as seen from `dir`
fn under(alloc: std.mem.Allocator, dir: []const u8, path: []const u8) []const u8 {
    const absolute = path.len != 0 and (path[0] == '\\' or path[0] == '/' or (path.len > 1 and path[1] == ':'));
    // "C:\\" ends in one already
    return if (absolute) path else std.mem.concat(alloc, u8, &.{ std.mem.trimEnd(u8, dir, "\\/"), "\\", path }) catch unreachable;
}

// Listed words must start with what is typed: "st" is on its way to "status",
// not to "dist".
fn offerWord(lead: []const u8, typed: []const u8, parts: []const []const u8, rank: usize) void {
    const text = arenaConcat(parts);
    const tier = matchTier(typed, text) orelse return;
    if (tier < worstTier) offer(.{ .text = if (lead.len == 0) text else arenaConcat(&.{ lead, text }), .isDir = false, .rank = rank }, tier);
}

fn addWanted(sys: *const Sys, w: tools.Want, from: []const u8, lead: []const u8, typed: []const u8) void {
    if (!std.mem.eql(u8, project.from, from)) {
        _ = projectArena.reset(.retain_capacity);
        project = .{ .from = projectArena.allocator().dupe(u8, from) catch unreachable };
    }
    var rank: usize = 0;
    const scripts = if (!w.scripts) &.{} else if (w.dir.len == 0) projectScripts(sys) else scriptsIn(sys, from, w.dir);
    for (scripts) |name| {
        offerWord(lead, typed, &.{name}, rank);
        rank += 1;
    }
    for (w.words) |name| {
        offerWord(lead, typed, &.{name}, rank);
        rank += 1;
    }
    if (w.bins) for (projectBins(sys)) |name| offerWord(lead, typed, &.{name}, unranked);
    if (w.branches != .none) for (projectBranches(sys)) |b| {
        // `git switch x` makes x from origin/x
        const remote = if (w.branches == .checkout) "" else b.remote;
        offerWord(lead, typed, &.{ remote, b.name }, unranked);
    };
}

// --- where in the line the cursor is

// The word the cursor is in, found the way the tokenizer splits the line:
// quotes group (and are not part of the word), `|` starts a new command.
pub const Word = struct {
    start: usize, // byte offset of the word in the line, its quote included
    contextLen: usize, // code points from there to the end of the line
    text: []const u8, // the word without its quotes
    isCommand: bool, // it names a command, not an argument
    openQuote: u8, // the quote the word starts with, or 0
};

const Kind = enum { command, target, argument };

const Spot = struct {
    word: ?Word, // null when the line ends outside a word
    kind: Kind, // of the word, or of the one that would start here
    command: []const u8, // the command an argument belongs to, "" if there is none yet
    args: []const []const u8 = &.{}, // the words between that command and this one
    cds: []const []const u8 = &.{}, // where the `cd`s earlier in the line go
};

// `text`, `command` and `args` are allocated with `alloc`
fn scan(alloc: std.mem.Allocator, line: []const u8) Spot {
    var word = List(u8){};
    defer if (word.items.len != 0) a.free(word.items);
    var wordStart: ?usize = null;
    var inQuote: u8 = 0;
    var atCommand = true; // the next plain word names a command
    var afterRedirect = false; // the next word is the file of a < or >
    var kind: Kind = .command;
    var command: []const u8 = "";
    var args: std.ArrayList([]const u8) = .empty;
    var cds: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < line.len) : (i += 1) {
        const c = line[i];
        if (inQuote != 0) {
            if (c == inQuote) inQuote = 0 else word.append(c);
            continue;
        }
        const op = syntax.operatorAt(line, i, wordStart == null);
        if (op != null or syntax.isBlank(c)) {
            if (wordStart != null and kind != .target) {
                const text = alloc.dupe(u8, word.slice()) catch unreachable;
                if (kind == .command) command = text else args.append(alloc, text) catch unreachable;
            }
            wordStart = null;
            if (op) |o| {
                if (o.startsCommand()) {
                    atCommand = true;
                    if (o.op != .pipe and args.items.len != 0 and common.ciEql(command, "cd")) cds.append(alloc, args.items[0]) catch unreachable;
                    command = "";
                    args = .empty;
                }
                afterRedirect = o.takesFile();
                i += o.len - 1;
            }
            continue;
        }
        if (wordStart == null) {
            wordStart = i;
            word.len = 0;
            // a redirection's file does not use up the command position:
            // "> out.txt echo hi" runs echo
            kind = if (afterRedirect) .target else if (atCommand) .command else .argument;
            afterRedirect = false;
            if (kind == .command) atCommand = false;
        }
        if (c == '"' or c == '\'') inQuote = c else word.append(c);
    }
    const start = wordStart orelse return .{
        .word = null,
        .kind = if (afterRedirect) .target else if (atCommand) .command else .argument,
        .command = command,
        .args = args.items,
        .cds = cds.items,
    };
    const first = line[start];
    return .{
        .word = .{
            .start = start,
            // the whole word is replaced, its opening quote included
            .contextLen = win.codePoints(line[start..]),
            .text = alloc.dupe(u8, word.slice()) catch unreachable,
            .isCommand = kind == .command,
            .openQuote = if (first == '"' or first == '\'') first else 0,
        },
        .kind = kind,
        .command = command,
        .args = args.items,
        .cds = cds.items,
    };
}

// null when the line ends outside a word; `text` is valid until the next
// call of currentWord, so `line` must not be the `text` of the one before
pub fn currentWord(line: []const u8) ?Word {
    _ = wordArena.reset(.retain_capacity);
    return scan(wordArena.allocator(), line).word;
}

// Fills `found` with what the word under the cursor could become, unquoted
// and in the order offered. Outside a word the result is an empty word at the
// end of the line: there an argument lists its folder.
fn collect(sys: *const Sys, line: []const u8) Word {
    found.len = 0;
    bestTier = worstTier;
    const spot = scan(cbArena.allocator(), line);
    const w = spot.word orelse Word{
        .start = line.len,
        .contextLen = 0,
        .text = "",
        .isCommand = spot.kind == .command,
        .openQuote = 0,
    };
    const text = w.text;

    if (text.len != 0 and text[0] == '%' and std.mem.indexOfAny(u8, text[1..], "%/\\") == null) {
        addEnvNames(sys, text[1..]);
    } else if (spot.kind == .command and std.mem.indexOfAny(u8, text, "/\\") == null) {
        // an empty command word would offer every command there is
        if (text.len != 0) addCommands(sys, text);
    } else {
        // the value of "--project=x" is completed like the word in "--project x"
        const eq = if (text.len > 1 and text[0] == '-') std.mem.indexOfScalar(u8, text, '=') else null;
        const lead = if (eq) |at| text[0 .. at + 1] else "";
        const value = text[lead.len..];
        // "cd web && npm run": in web
        var from: []const u8 = "";
        for (spot.cds) |target| from = afterCd(sys, from, target);
        var opt = Paths{ .lead = lead, .from = from };
        if (spot.kind == .argument) {
            opt.foldersOnly = common.ciEql(spot.command, "cd") or common.ciEql(spot.command, "z");
            var args = spot.args;
            if (eq) |at| args = std.mem.concat(cbArena.allocator(), []const u8, &.{ args, &.{text[0..at]} }) catch unreachable;
            if (tools.want(spot.command, args, value)) |answer| {
                var wanted = answer;
                if (w.openQuote != 0) wanted.words = &.{}; // a prompt for claude, say
                // with a folder in it, it is a path after all: dotnet bin\app.dll
                if (wanted.files == .none and wanted.branches == .none and
                    (std.mem.indexOfAny(u8, value, "/\\") != null or std.mem.startsWith(u8, value, "."))) wanted.files = .any;
                addWanted(sys, wanted, from, lead, value);
                opt.files = wanted.files;
            }
        }
        const split = if (std.mem.lastIndexOfAny(u8, value, "/\\")) |sep| sep + 1 else 0;
        if (opt.files != .none) addPaths(sys, value[0..split], value[split..], opt);
    }
    sortAndDedupe();
    return w;
}

fn commonPrefixLen(cands: []const Candidate) usize {
    var n = cands[0].text.len;
    for (cands[1..]) |c| n = @min(n, std.mem.findDiff(u8, cands[0].text, c.text) orelse c.text.len);
    return n;
}

fn firstCandidateWith(sys: *const Sys, line: []const u8) ?[]const u8 {
    // the same word, typed further, sees the same folder; anything else (a
    // new line, a deleted character) looks again
    if (!std.mem.startsWith(u8, line, lastLine) or lastLine.len == 0) forgetFolder();
    const copy = a.dupe(u8, line) catch unreachable;
    a.free(lastLine);
    lastLine = copy;

    // from here on the copy: `line` may be an earlier result of this very
    // function, which the reset takes away
    _ = cbArena.reset(.retain_capacity);
    asYouType = true;
    defer asYouType = false;
    const w = collect(sys, copy);
    const cands = found.slice();
    if (cands.len == 0) return null;
    if (w.text.len != 0) {
        // a tool's own word: the most used of those that fit
        var best = cands[0];
        for (cands[1..]) |c| {
            if (c.rank < best.rank) best = c;
        }
        if (best.rank != unranked)
            return arenaConcat(&.{ copy[0..w.start], quotedText(best, setQuote(&.{best}, w.openQuote)) });
    }
    if (cands.len > 1 and commonPrefixLen(cands) <= w.text.len) return null;
    return arenaConcat(&.{ copy[0..w.start], quotedText(cands[0], setQuote(cands, w.openQuote)) });
}

// The whole line as it would be after accepting the first candidate, when that
// is a word a tool is known to take, or when Tab would not have to ask: there is one candidate, or all of them go on
// the same way from what is typed. For the autosuggestion; the result need
// not start with `line` (another case, a quote added). Valid until the next
// call into this file.
pub fn firstCandidate(line: []const u8) ?[]const u8 {
    return firstCandidateWith(&realSys, line);
}

// what Tab offers, in `found`
fn tabCandidates(sys: *const Sys, line: []const u8) Word {
    _ = cbArena.reset(.retain_capacity);
    newPrompt(); // Tab is asked for: always look at the disk
    return collect(sys, line);
}

pub fn completionCb(input: [*:0]const u8, completions: *replxx.Completions, contextLen: *c_int, userData: ?*anyopaque) callconv(.c) void {
    _ = userData;
    const w = tabCandidates(&realSys, std.mem.span(input));
    contextLen.* = @intCast(w.contextLen);
    const q = setQuote(found.slice(), w.openQuote);
    for (found.slice()) |c| replxx.replxx_add_completion(completions, arenaDupZ(quotedText(c, q)).ptr);
    found.len = 0;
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
    // parseLine accepts "> out.txt echo hi"
    try expectWord("> ou", 2, 2, "ou", false, 0);
    try expectWord("> out.txt ec", 10, 2, "ec", true, 0);
    try expectWord(">out.txt ec", 9, 2, "ec", true, 0);
    try expectWord("< in.txt sort > out.txt so", 24, 2, "so", false, 0);
    try expectWord("a | > out.txt ec", 14, 2, "ec", true, 0);
    try expectWord("> out.txt echo hi", 15, 2, "hi", false, 0);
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

// --- a stand-in system: the real builtins, and a small made-up machine

const FakeEntry = struct { name: []const u8, isDir: bool = false };
const FakeFolder = struct { path: []const u8, entries: []const FakeEntry };

const fakeTop = [_]FakeEntry{
    .{ .name = "src", .isDir = true },
    .{ .name = "notes.txt" },
    .{ .name = ".gitignore" },
    .{ .name = "README.md" },
    .{ .name = "My Documents", .isDir = true },
    .{ .name = "build.zig" },
    .{ .name = ".git", .isDir = true },
    .{ .name = "readme.txt" },
    .{ .name = "Scripts", .isDir = true },
    .{ .name = "old-docs.txt" },
};
const fakeSrc = [_]FakeEntry{ .{ .name = "win.zig" }, .{ .name = "testing", .isDir = true }, .{ .name = "main.zig" } };
const fakeDocs = [_]FakeEntry{ .{ .name = "plain.txt" }, .{ .name = "a b.txt" } };
const fakeFolders = [_]FakeFolder{
    .{ .path = ".", .entries = &fakeTop },
    .{ .path = "src\\", .entries = &fakeSrc },
    .{ .path = "src/", .entries = &fakeSrc },
    .{ .path = ".\\src\\", .entries = &fakeSrc },
    .{ .path = "My Documents\\", .entries = &fakeDocs },
    .{ .path = "empty\\", .entries = &.{} },
    .{ .path = "C:\\vite\\node_modules\\.bin", .entries = &.{ .{ .name = "vite" }, .{ .name = "vite.cmd" }, .{ .name = "vite.ps1" }, .{ .name = "tsc.cmd" } } },
    .{ .path = "C:\\vite\\node_modules\\.bin\\", .entries = &.{.{ .name = "tsc.cmd" }} },
    .{ .path = "C:\\vite\\.git\\refs\\heads", .entries = &.{ .{ .name = "main" }, .{ .name = "feature", .isDir = true } } },
    .{ .path = "C:\\vite\\.git\\refs\\heads\\feature", .entries = &.{.{ .name = "cart" }} },
    .{ .path = "api\\", .entries = &.{ .{ .name = "Api.csproj" }, .{ .name = "Program.cs" }, .{ .name = "src", .isDir = true } } },
};

var fakeListings: usize = 0; // how often the stand-in was asked for a folder

fn fakeListFolder(dir: []const u8, out: *List(Entry)) bool {
    fakeListings += 1;
    for (fakeFolders) |f| {
        if (!std.mem.eql(u8, f.path, dir)) continue;
        for (f.entries) |e| out.append(.{ .name = a.dupe(u8, e.name) catch unreachable, .isDir = e.isDir });
        return true;
    }
    return false;
}

fn fakeAbbrNames() []const []const u8 {
    return &.{ "GS", "gco", "gs", "ls" };
}

fn fakePathNames() []const []const u8 {
    return &.{ "code", "echo", "explorer", "git", "gs", "gsutil", "node", "notepad", "where" };
}

fn fakeEnvNames(alloc: std.mem.Allocator) []const []const u8 {
    _ = alloc;
    return &.{ "windir", "PATH", "USERPROFILE", "TEMP", "PATHEXT" };
}

var fakeDir: []const u8 = "C:\\work";

fn fakeCurrentDir(alloc: std.mem.Allocator) []const u8 {
    _ = alloc;
    return fakeDir;
}

const FakeFile = struct { path: []const u8, text: []const u8 };
const fakeFiles = [_]FakeFile{
    .{ .path = "C:\\vite\\package.json", .text = "{\"scripts\":{\"deploy\":\"\",\"dev\":\"vite\",\"lint\":\"\",\"dist:clean\":\"\"}}" },
    .{ .path = "C:\\vite\\.git\\HEAD", .text = "ref: refs/heads/main\n" },
    .{ .path = "C:\\vite\\.git\\packed-refs", .text = "# pack-refs\n01ab refs/heads/main\n02ab refs/remotes/origin/HEAD\n03ab refs/remotes/origin/fix/login\n04ab refs/tags/v1\n" },
    // a worktree of it
    .{ .path = "C:\\tree\\.git", .text = "gitdir: C:\\vite\\.git\\worktrees\\tree\n" },
    .{ .path = "C:\\vite\\.git\\worktrees\\tree\\commondir", .text = "../..\n" },
    .{ .path = "C:\\vite\\.git\\worktrees\\tree\\../..\\packed-refs", .text = "01ab refs/heads/main\n" },
};

fn fakeReadFile(path: []const u8, alloc: std.mem.Allocator) ?[]const u8 {
    _ = alloc;
    for (fakeFiles) |f| {
        if (std.mem.eql(u8, f.path, path)) return f.text;
    }
    return null;
}

const fakeSys = Sys{
    .builtinNames = builtins.builtinNames,
    .abbrNames = fakeAbbrNames,
    .pathNames = fakePathNames,
    .envNames = fakeEnvNames,
    .listFolder = fakeListFolder,
    .currentDir = fakeCurrentDir,
    .readFile = fakeReadFile,
};

// What Tab offers for `line` on the stand-in machine, quoted as replxx gets
// it, and how many characters before the cursor it replaces.
fn expectTab(line: []const u8, contextLen: usize, want: []const []const u8) !void {
    const w = tabCandidates(&fakeSys, line);
    defer found.len = 0;
    try testing.expectEqual(contextLen, w.contextLen);
    const q = setQuote(found.slice(), w.openQuote);
    var got = List([]const u8){};
    for (found.slice()) |c| got.append(quotedText(c, q));
    try testing.expectEqual(want.len, got.len);
    for (want, got.slice()) |x, y| try testing.expectEqualStrings(x, y);
}

fn expectFirst(line: []const u8, want: ?[]const u8) !void {
    newPrompt();
    const got = firstCandidateWith(&fakeSys, line);
    if (want) |text| {
        try testing.expect(got != null);
        try testing.expectEqualStrings(text, got.?);
    } else try testing.expect(got == null);
}

// --- matchTier

test "matchTier: starts with it, starts with it in another case, contains it" {
    try testing.expectEqual(@as(?u8, 0), matchTier("Doc", "Documents"));
    try testing.expectEqual(@as(?u8, 0), matchTier("Documents", "Documents"));
    try testing.expectEqual(@as(?u8, 0), matchTier("", "Documents"));
    try testing.expectEqual(@as(?u8, 0), matchTier("", ""));
    try testing.expectEqual(@as(?u8, 1), matchTier("doc", "Documents"));
    try testing.expectEqual(@as(?u8, 1), matchTier("DOCUMENTS", "Documents"));
    try testing.expectEqual(@as(?u8, 2), matchTier("doc", "My Documents"));
    try testing.expectEqual(@as(?u8, 2), matchTier("Doc", "My Documents"));
    try testing.expectEqual(@as(?u8, 2), matchTier("ENTS", "Documents"));
    try testing.expectEqual(@as(?u8, null), matchTier("dcm", "Documents"));
    try testing.expectEqual(@as(?u8, null), matchTier("Documentss", "Documents"));
    try testing.expectEqual(@as(?u8, null), matchTier("x", ""));
}

// --- commands

test "command: builtins, abbreviations and PATH programs that start with the word, sorted" {
    try expectTab("e", 1, &.{ "echo", "exit", "explorer" });
    try expectTab("ec", 2, &.{"echo"});
    try expectTab("c", 1, &.{ "cd", "clear", "code" });
    try expectTab("  no", 2, &.{ "node", "notepad" });
    try expectTab("wh", 2, &.{"where"});
    try expectTab("gc", 2, &.{"gco"});
    try expectTab("qq", 2, &.{});
}

test "command: each name is offered once" {
    // echo is a builtin and a program, ls a builtin and an abbreviation, gs
    // an abbreviation and a program
    try expectTab("ec", 2, &.{"echo"});
    try expectTab("l", 1, &.{"ls"});
    try expectTab("g", 1, &.{ "gco", "git", "gs", "gsutil" });
    // abbreviations that differ in case are two; the program is either
    try expectTab("gS", 2, &.{ "GS", "gs", "gsutil" });
}

test "command: the same word in another case is the second choice" {
    try expectTab("EX", 2, &.{ "exit", "explorer" });
    try expectTab("Ec", 2, &.{"echo"});
    // an exact start wins: the abbreviation GS, not gs, gsutil or git
    try expectTab("G", 1, &.{"GS"});
    try expectTab("GS", 2, &.{"GS"});
}

test "command: a name that only contains the word is the last choice" {
    try expectTab("ote", 3, &.{"notepad"});
    try expectTab("OD", 2, &.{ "code", "node" });
    try expectTab("it", 2, &.{ "exit", "git" });
    // not when anything starts with it
    try expectTab("cl", 2, &.{"clear"});
}

test "command: the word after a pipe is a command again" {
    try expectTab("dir | wh", 2, &.{"where"});
    try expectTab("dir|ec", 2, &.{"echo"});
    try expectTab("a b | c d | pw", 2, &.{"pwd"});
}

test "command: an opening quote is kept" {
    try expectTab("\"ec", 3, &.{"\"echo\""});
    try expectTab("'ex", 3, &.{ "'exit'", "'explorer'" });
}

test "command: an empty word offers nothing" {
    try expectTab("", 0, &.{});
    try expectTab("   ", 0, &.{});
    try expectTab("dir | ", 0, &.{});
    try expectTab("\"", 1, &.{});
    try expectTab("dir | ''", 2, &.{});
}

test "command: with a folder in it, it is completed as a path" {
    try expectTab("src\\m", 5, &.{"src\\main.zig"});
    try expectTab("dir | src/w", 5, &.{"src/win.zig"});
    try expectTab(".\\src\\te", 8, &.{".\\src\\testing\\"});
    try expectTab("missing\\ec", 10, &.{});
}

// --- paths

test "path: an argument is a file or folder, never a command" {
    try expectTab("echo bu", 2, &.{"build.zig"});
    try expectTab("echo no", 2, &.{"notes.txt"});
    try expectTab("echo ech", 3, &.{});
    try expectTab("dir | findstr ex", 2, &.{});
    try expectTab("ls src\\", 4, &.{ "src\\main.zig", "src\\testing\\", "src\\win.zig" });
    try expectTab("ls src\\w", 5, &.{"src\\win.zig"});
    // the folder part stays as typed
    try expectTab("ls src/te", 6, &.{"src/testing\\"});
    try expectTab("ls missing\\", 8, &.{});
    try expectTab("ls empty\\", 6, &.{});
}

test "path: an empty argument lists the folder, sorted without regard to case" {
    const all = [_][]const u8{ "\"build.zig\"", "\"My Documents\\", "\"notes.txt\"", "\"old-docs.txt\"", "\"README.md\"", "\"readme.txt\"", "\"Scripts\\", "\"src\\" };
    try expectTab("ls ", 0, &all);
    try expectTab("ls src ", 0, &all);
    try expectTab("ls \"", 1, &all);
    try expectTab("ls \"\"", 2, &all);
    try expectTab("a | b ", 0, &all);
}

test "path: names that start with the word exactly are the first choice" {
    try expectTab("ls s", 1, &.{"src\\"});
    try expectTab("ls S", 1, &.{"Scripts\\"});
    try expectTab("ls READ", 4, &.{"README.md"});
    try expectTab("ls r", 1, &.{"readme.txt"});
}

test "path: then names that start with it in another case" {
    try expectTab("ls Read", 4, &.{ "README.md", "readme.txt" });
    try expectTab("ls SRC", 3, &.{"src\\"});
    try expectTab("ls MY", 2, &.{"\"My Documents\\"});
    try expectTab("ls src\\MAIN", 8, &.{"src\\main.zig"});
}

test "path: then names that contain it" {
    try expectTab("ls doc", 3, &.{ "\"My Documents\\", "\"old-docs.txt\"" });
    try expectTab("ls ZIG", 3, &.{"build.zig"});
    try expectTab("ls src\\in", 6, &.{ "src\\main.zig", "src\\testing\\", "src\\win.zig" });
    // not when a name starts with it
    try expectTab("ls o", 1, &.{"old-docs.txt"});
    try expectTab("ls zzz", 3, &.{});
}

test "path: a name with a blank quotes the whole set, and a folder stays open" {
    try expectTab("ls M", 1, &.{"\"My Documents\\"});
    try expectTab("ls \"My Documents\\", 14, &.{ "\"My Documents\\a b.txt\"", "\"My Documents\\plain.txt\"" });
    try expectTab("ls \"My Documents\"\\p", 16, &.{"\"My Documents\\plain.txt\""});
    try expectTab("ls 'My Documents\\a", 15, &.{"'My Documents\\a b.txt'"});
    try expectTab("ls \"sr", 3, &.{"\"src\\"});
}

test "path: names that start with a dot are offered only for a word that starts with one" {
    try expectTab("ls .", 1, &.{ ".\\", ".git\\", ".gitignore" });
    try expectTab("ls .g", 2, &.{ ".git\\", ".gitignore" });
    try expectTab("ls .giti", 5, &.{".gitignore"});
    try expectTab("ls .GIT", 4, &.{ ".git\\", ".gitignore" });
    // not for a word they merely contain, and not in a listing
    try expectTab("ls git", 3, &.{});
    try expectTab("ls giti", 4, &.{});
    try expectTab("cd ", 0, &.{ "\"My Documents\\", "\"Scripts\\", "\"src\\" });
}

test "path: %NAME% in the folder part is looked up, and kept as typed" {
    try testing.expect(win.setEnv("ZAP_TEST_COMPLETER_DIR", "src", a));
    defer _ = win.setEnv("ZAP_TEST_COMPLETER_DIR", null, a);
    try expectTab("ls %ZAP_TEST_COMPLETER_DIR%\\m", 26, &.{"%ZAP_TEST_COMPLETER_DIR%\\main.zig"});
    try expectTab("ls %ZAP_TEST_COMPLETER_NONE%\\m", 27, &.{});
}

test "expandVars: known names are replaced, anything else is text" {
    try testing.expect(win.setEnv("ZAP_TEST_COMPLETER_X", "C:\\x y", a));
    defer _ = win.setEnv("ZAP_TEST_COMPLETER_X", null, a);
    try testing.expectEqualStrings("plain\\", expandVars("plain\\"));
    try testing.expectEqualStrings("C:\\x y\\", expandVars("%ZAP_TEST_COMPLETER_X%\\"));
    try testing.expectEqualStrings("a\\C:\\x y\\C:\\x y\\", expandVars("a\\%zap_test_completer_x%\\%ZAP_TEST_COMPLETER_X%\\"));
    try testing.expectEqualStrings("%ZAP_TEST_COMPLETER_NONE%\\", expandVars("%ZAP_TEST_COMPLETER_NONE%\\"));
    try testing.expectEqualStrings("50% of C:\\x y\\", expandVars("50% of %ZAP_TEST_COMPLETER_X%\\"));
    try testing.expectEqualStrings("%%\\100%\\", expandVars("%%\\100%\\"));
}

test "path: . and .. are offered for exactly that, in a folder that exists" {
    try expectTab("cd ..", 2, &.{"..\\"});
    try expectTab("ls src\\..", 6, &.{"src\\..\\"});
    try expectTab("ls src/.", 5, &.{"src/.\\"});
    try expectTab("ls \"My Documents\\..", 16, &.{"\"My Documents\\..\\"});
    try expectTab("> ..", 2, &.{"..\\"});
    try expectFirst("cd ..", "cd ..\\");
    try expectFirst("cd src\\..", "cd src\\..\\");
    // an empty folder has them as well
    try expectTab("cd empty\\..", 8, &.{"empty\\..\\"});
    // no such folder, three dots, a name that goes on, a command
    try expectTab("cd missing\\..", 10, &.{});
    try expectTab("cd ...", 3, &.{});
    try expectTab("cd ..g", 3, &.{});
    try expectTab("cd missing\\.", 9, &.{});
    try expectTab("..", 2, &.{});
    try expectFirst("cd missing\\..", null);
}

test "path: typing never asks a server, Tab does" {
    newPrompt();
    fakeListings = 0;
    try testing.expect(firstCandidateWith(&fakeSys, "ls \\\\server\\sh") == null);
    try testing.expect(firstCandidateWith(&fakeSys, "ls //server/share/") == null);
    try testing.expect(firstCandidateWith(&fakeSys, "\\\\server\\share\\to") == null);
    try testing.expect(firstCandidateWith(&fakeSys, "cd \"\\\\server\\my share\\") == null);
    try testing.expectEqual(@as(usize, 0), fakeListings);
    // a single separator is this drive
    try testing.expect(firstCandidateWith(&fakeSys, "ls \\sh") == null);
    try testing.expectEqual(@as(usize, 1), fakeListings);
    try expectTab("ls \\\\server\\sh", 11, &.{});
    try testing.expectEqual(@as(usize, 2), fakeListings);
    // and the next keystroke is not held back by what Tab was allowed
    try testing.expectEqualStrings("ls build.zig", firstCandidateWith(&fakeSys, "ls bu").?);
}

test "path: a server named through a variable is not asked while typing either" {
    try testing.expect(win.setEnv("ZAP_TEST_COMPLETER_SHARE", "\\\\server\\share", a));
    defer _ = win.setEnv("ZAP_TEST_COMPLETER_SHARE", null, a);
    newPrompt();
    fakeListings = 0;
    try testing.expect(firstCandidateWith(&fakeSys, "ls %ZAP_TEST_COMPLETER_SHARE%\\x") == null);
    try testing.expectEqual(@as(usize, 0), fakeListings);
}

// --- the words of a tool

fn inFolder(dir: []const u8) void {
    fakeDir = dir;
    newPrompt();
}

test "tools: npm run offers package.json's scripts, from a folder below it too (was: files)" {
    inFolder("C:\\vite\\src\\pages");
    defer inFolder("C:\\work");
    try expectTab("npm run ", 0, &.{ "deploy", "dev", "dist:clean", "lint" });
    try expectTab("npm run de", 2, &.{ "deploy", "dev" });
    try expectTab("cd x && npm.cmd run li", 2, &.{"lint"});
    // several fit: dev is the one people mean
    try expectFirst("npm run d", "npm run dev");
    try expectFirst("npm run dep", "npm run deploy");
    // not even when a file does fit
    try expectTab("npm run sr", 2, &.{});
}

test "tools: without a package.json there are no scripts, and still no files" {
    try expectTab("npm run ", 0, &.{});
    try expectTab("npm run s", 1, &.{});
}

test "tools: a subcommand is not a file with those letters in it (was: git st -> git dist)" {
    try expectTab("git st", 2, &.{ "stash", "status" });
    try expectFirst("git s", "git status");
    try expectFirst("git sta", "git status");
    try expectFirst("git stas", "git stash");
    try expectFirst("git ", null);
    try expectTab("git doc", 3, &.{});
    try expectFirst("dotnet r", "dotnet run");
    try expectFirst("claude --c", "claude --continue");
}

test "tools: files where a tool takes files" {
    try expectTab("git add s", 1, &.{"src\\"});
    try expectTab("git add doc", 3, &.{ "\"My Documents\\", "\"old-docs.txt\"" });
    try expectTab("code doc", 3, &.{ "\"My Documents\\", "\"old-docs.txt\"" });
}

test "tools: branches, loose and packed, and origin's" {
    inFolder("C:\\vite");
    defer inFolder("C:\\work");
    try expectTab("git switch ", 0, &.{ "feature/cart", "fix/login", "main" });
    try expectTab("git switch fe", 2, &.{"feature/cart"});
    try expectTab("git merge o", 1, &.{"origin/fix/login"});
    try expectFirst("git switch m", "git switch main");
    inFolder("C:\\tree");
    try expectTab("git switch ", 0, &.{"main"});
}

test "tools: dotnet takes project files, after = as well" {
    try expectTab("dotnet run --project api\\", 4, &.{ "api\\Api.csproj", "api\\src\\" });
    try expectTab("dotnet build api\\a", 5, &.{"api\\Api.csproj"});
    try expectTab("dotnet run --project=api\\A", 15, &.{"--project=api\\Api.csproj"});
    try expectTab("dotnet build --configuration=R", 17, &.{"--configuration=Release"});
}

test "tools: npx offers what is in node_modules\\.bin" {
    inFolder("C:\\vite");
    defer inFolder("C:\\work");
    try expectTab("npx ", 0, &.{ "tsc", "vite" });
    try expectFirst("npx v", "npx vite");
}

test "tools: a word with a folder in it is a path, a quoted one no subcommand" {
    try expectTab("dotnet src\\m", 5, &.{"src\\main.zig"});
    try expectTab("claude \"s", 2, &.{});
}

test "tools: the folder a cd earlier in the line leads to, or an option names" {
    inFolder("C:\\");
    defer inFolder("C:\\work");
    try expectFirst("cd vite && npm run d", "cd vite && npm run dev");
    try expectFirst("cd C:\\work; cd ..\\vite\\src && npm run d", "cd C:\\work; cd ..\\vite\\src && npm run dev");
    try expectFirst("npm --prefix vite run d", "npm --prefix vite run dev");
    try expectFirst("npm --prefix nope run d", null);
    try expectFirst("npm run d", null);
    try expectTab("cd vite && ls node_modules\\.bin\\t", 19, &.{"node_modules\\.bin\\tsc.cmd"});
}

test "a value after = is completed for any command" {
    try expectTab("tool --dir=sr", 8, &.{"--dir=src\\"});
    try expectTab("tool a=sr", 4, &.{});
}

test "currentWord: a list starts a new command" {
    try expectWord("cd app && np", 10, 2, "np", true, 0);
    try expectWord("a; np", 3, 2, "np", true, 0);
    try expectWord("a || np", 5, 2, "np", true, 0);
    try expectWord("a 2>&1 b", 7, 1, "b", false, 0);
    try expectWord("a -p:X=A;B", 2, 8, "-p:X=A;B", false, 0);
}

test "currentWord: its text outlives firstCandidate, and firstCandidate's result outlives it" {
    // so that the word would be among the first things in the arena they
    // once shared, where the next call writes
    _ = firstCandidateWith(&fakeSys, "qq");
    const w = currentWord("cd sr").?;
    const first = firstCandidateWith(&fakeSys, "ls bu").?;
    try testing.expectEqualStrings("sr", w.text);
    const w2 = currentWord("echo other").?;
    try testing.expectEqualStrings("ls build.zig", first);
    try testing.expectEqualStrings("other", w2.text);
}

test "firstCandidate: its own result may be asked about" {
    newPrompt();
    const first = firstCandidateWith(&fakeSys, "ls sr").?;
    try testing.expectEqualStrings("ls src\\", first);
    // src holds main.zig, testing and win.zig: nothing in common
    try testing.expect(firstCandidateWith(&fakeSys, first) == null);
    const one = firstCandidateWith(&fakeSys, "ls src\\m").?;
    try testing.expectEqualStrings("ls src\\main.zig", firstCandidateWith(&fakeSys, one).?);
}

// --- cd and z

test "cd and z: only folders are offered" {
    try expectTab("cd ", 0, &.{ "\"My Documents\\", "\"Scripts\\", "\"src\\" });
    try expectTab("z ", 0, &.{ "\"My Documents\\", "\"Scripts\\", "\"src\\" });
    try expectTab("cd s", 1, &.{"src\\"});
    try expectTab("z S", 1, &.{"Scripts\\"});
    try expectTab("CD sc", 2, &.{"Scripts\\"});
    try expectTab("cd doc", 3, &.{"\"My Documents\\"});
    try expectTab("cd src\\", 4, &.{"src\\testing\\"});
    try expectTab("cd .", 1, &.{ ".\\", ".git\\" });
    try expectTab("dir | cd s", 1, &.{"src\\"});
    try expectTab("\"cd\" s", 1, &.{"src\\"});
    // files are no match at all, in any tier
    try expectTab("cd READ", 4, &.{});
    try expectTab("cd bu", 2, &.{});
    try expectTab("z src\\m", 5, &.{});
}

test "cd and z: other commands, and words that merely say cd, get files too" {
    try expectTab("ls bu", 2, &.{"build.zig"});
    try expectTab("echo cd bu", 2, &.{"build.zig"});
    try expectTab("cdx bu", 2, &.{"build.zig"});
    try expectTab("cd x | ls bu", 2, &.{"build.zig"});
}

// --- redirection

test "redirection: the word after < or > is a file, whatever the command" {
    try expectTab("sort < no", 2, &.{"notes.txt"});
    try expectTab("sort <no", 2, &.{"notes.txt"});
    try expectTab("echo hi > bu", 2, &.{"build.zig"});
    try expectTab("echo hi >> src\\m", 5, &.{"src\\main.zig"});
    try expectTab("cd > no", 2, &.{"notes.txt"});
    try expectTab("cd src > bu", 2, &.{"build.zig"});
    // but cd's own argument after it is a folder again
    try expectTab("cd > out.txt s", 1, &.{"src\\"});
    // an empty one lists the folder
    try expectTab("sort < src\\", 4, &.{ "src\\main.zig", "src\\testing\\", "src\\win.zig" });
    try expectTab("echo hi > ", 0, &.{ "\"build.zig\"", "\"My Documents\\", "\"notes.txt\"", "\"old-docs.txt\"", "\"README.md\"", "\"readme.txt\"", "\"Scripts\\", "\"src\\" });
}

test "redirection: a target in front does not use up the command position" {
    // "ec" would find nothing as a file
    try expectTab("> out.txt ec", 2, &.{"echo"});
    try expectTab("< in.txt wh", 2, &.{"where"});
    try expectTab("a | > out.txt pw", 2, &.{"pwd"});
    // and the target itself is a file: "ec" as a command would offer echo
    try expectTab("> bu", 2, &.{"build.zig"});
    try expectTab("> ec", 2, &.{});
    try expectTab("a | > no", 2, &.{"notes.txt"});
    // after the command, arguments as usual
    try expectTab("> out.txt cd s", 1, &.{"src\\"});
    try expectTab("> out.txt echo bu", 2, &.{"build.zig"});
}

// --- %VARIABLES%

test "variables: a word that starts with % offers names as %NAME%" {
    try expectTab("echo %PA", 3, &.{ "%PATH%", "%PATHEXT%" });
    try expectTab("echo %TE", 3, &.{"%TEMP%"});
    try expectTab("echo %", 1, &.{ "%PATH%", "%PATHEXT%", "%TEMP%", "%USERPROFILE%", "%windir%" });
    try expectTab("echo %zz", 3, &.{});
    // in any position
    try expectTab("%win", 4, &.{"%windir%"});
    try expectTab("cd %US", 3, &.{"%USERPROFILE%"});
    try expectTab("echo hi > %TE", 3, &.{"%TEMP%"});
    try expectTab("echo \"%TE", 4, &.{"\"%TEMP%\""});
}

test "variables: the three tiers apply to the name" {
    try expectTab("echo %pa", 3, &.{ "%PATH%", "%PATHEXT%" });
    try expectTab("echo %WIN", 4, &.{"%windir%"});
    try expectTab("echo %ROF", 4, &.{"%USERPROFILE%"});
    try expectTab("echo %ext", 4, &.{"%PATHEXT%"});
    // "T" starts TEMP, so the names that contain a t are not offered
    try expectTab("echo %T", 2, &.{"%TEMP%"});
}

test "variables: once the name is closed, or a folder follows, the word is a path" {
    try expectTab("echo %PATH%", 6, &.{});
    try expectTab("echo %PA\\", 4, &.{});
    try expectTab("echo 50%", 3, &.{});
}

test "variables: the real names come from the environment" {
    try testing.expect(win.setEnv("ZAP_TEST_COMPLETER_ONE", "1", a));
    try testing.expect(win.setEnv("ZAP_TEST_COMPLETER_TWO", "2", a));
    defer _ = win.setEnv("ZAP_TEST_COMPLETER_ONE", null, a);
    defer _ = win.setEnv("ZAP_TEST_COMPLETER_TWO", null, a);
    _ = collect(&realSys, "echo %ZAP_TEST_COMPLETER_");
    try expectFound(&.{ file("%ZAP_TEST_COMPLETER_ONE%"), file("%ZAP_TEST_COMPLETER_TWO%") });
    _ = collect(&realSys, "echo %zap_test_completer_t");
    try expectFound(&.{file("%ZAP_TEST_COMPLETER_TWO%")});
    try testing.expectEqualStrings("echo %ZAP_TEST_COMPLETER_ONE%", firstCandidate("echo %ZAP_TEST_COMPLETER_O").?);
}

// --- sortAndDedupe

test "sortAndDedupe: without regard to case, equal names once" {
    found.len = 0;
    for ([_][]const u8{ "b", "A", "c", "B", "a", "b", "A" }) |name| found.append(file(name));
    sortAndDedupe();
    try expectFound(&.{ file("A"), file("a"), file("B"), file("b"), file("c") });
}

test "sortAndDedupe: a PATH program gives way to the same name in any case" {
    found.len = 0;
    found.append(.{ .text = "Echo", .isDir = false, .pathCmd = true });
    found.append(file("echo"));
    found.append(.{ .text = "git", .isDir = false, .pathCmd = true });
    found.append(.{ .text = "ECHO", .isDir = false, .pathCmd = true });
    sortAndDedupe();
    try expectFound(&.{ file("echo"), file("git") });
}

// --- firstCandidate

test "firstCandidate: the line with its only candidate" {
    try expectFirst("ec", "echo");
    try expectFirst("gi", "git");
    try expectFirst("dir | wh", "dir | where");
    try expectFirst("ls bu", "ls build.zig");
    try expectFirst("ls src\\w", "ls src\\win.zig");
    try expectFirst("cd s", "cd src\\");
    try expectFirst("echo hi > no", "echo hi > notes.txt");
    try expectFirst("> out.txt ec", "> out.txt echo");
    try expectFirst("echo %TE", "echo %TEMP%");
    // nothing left to add: the line itself
    try expectFirst("echo", "echo");
}

test "firstCandidate: the word is replaced, so the line may not start as typed" {
    try expectFirst("ls READ", "ls README.md");
    try expectFirst("EXI", "exit");
    try expectFirst("cd doc", "cd \"My Documents\\");
    try expectFirst("ls M", "ls \"My Documents\\");
    try expectFirst("ls \"My Documents\"\\p", "ls \"My Documents\\plain.txt\"");
    try expectFirst("ote", "notepad");
}

test "firstCandidate: several candidates count when they all go on the same way" {
    // %PATH% and %PATHEXT% share "%PATH"; .git\ and .gitignore share ".git"
    try expectFirst("echo %PA", "echo %PATH%");
    try expectFirst("ls .g", "ls .git\\");
    // ".\\" is offered too, and shares no more than the dot
    try expectFirst("ls .", null);
    // nothing in common beyond what is typed
    try expectFirst("gs", null); // gs and gsutil
    try expectFirst("e", null);
    try expectFirst("ex", null);
    try expectFirst("g", null);
    try expectFirst("ls src\\", null);
    try expectFirst("ls Read", null);
    try expectFirst("ls doc", null);
    try expectFirst("cd ", null);
    try expectFirst("echo %", null);
}

test "firstCandidate: nothing to offer" {
    try expectFirst("", null);
    try expectFirst("  ", null);
    try expectFirst("qq", null);
    try expectFirst("dir | ", null);
    try expectFirst("ls zzz", null);
    try expectFirst("cd bu", null);
    try expectFirst("ls empty\\", null);
}

test "firstCandidate: an empty argument with one thing to offer" {
    try expectFirst("cd src\\", "cd src\\testing\\");
    try expectFirst("cd src\\ src\\", "cd src\\ src\\testing\\");
}

// --- the listed folder is remembered

test "listing: a word typed further reads its folder once" {
    newPrompt();
    fakeListings = 0;
    try testing.expectEqualStrings("ls build.zig", firstCandidateWith(&fakeSys, "ls b").?);
    try testing.expectEqualStrings("ls build.zig", firstCandidateWith(&fakeSys, "ls bu").?);
    try testing.expectEqualStrings("ls build.zig", firstCandidateWith(&fakeSys, "ls bui").?);
    try testing.expectEqual(@as(usize, 1), fakeListings);
    // another folder is read, and replaces the one remembered
    try testing.expectEqualStrings("ls build.zig src\\main.zig", firstCandidateWith(&fakeSys, "ls build.zig src\\m").?);
    try testing.expectEqual(@as(usize, 2), fakeListings);
    try testing.expectEqualStrings("ls build.zig src\\main.zig", firstCandidateWith(&fakeSys, "ls build.zig src\\ma").?);
    try testing.expectEqual(@as(usize, 2), fakeListings);
    // commands and variables read no folder at all
    try testing.expectEqualStrings("echo", firstCandidateWith(&fakeSys, "ec").?);
    try testing.expectEqualStrings("echo %TEMP%", firstCandidateWith(&fakeSys, "echo %TE").?);
    try testing.expectEqual(@as(usize, 2), fakeListings);
}

test "listing: a line that does not continue the last one, or a new prompt, reads again" {
    newPrompt();
    fakeListings = 0;
    _ = firstCandidateWith(&fakeSys, "ls bu");
    try testing.expectEqual(@as(usize, 1), fakeListings);
    // a character deleted
    _ = firstCandidateWith(&fakeSys, "ls b");
    try testing.expectEqual(@as(usize, 2), fakeListings);
    // another line
    _ = firstCandidateWith(&fakeSys, "cd s");
    try testing.expectEqual(@as(usize, 3), fakeListings);
    _ = firstCandidateWith(&fakeSys, "cd sr");
    try testing.expectEqual(@as(usize, 3), fakeListings);
    newPrompt();
    _ = firstCandidateWith(&fakeSys, "cd src");
    try testing.expectEqual(@as(usize, 4), fakeListings);
    // the same line after the current folder changed
    fakeDir = "C:\\work\\src";
    defer fakeDir = "C:\\work";
    _ = firstCandidateWith(&fakeSys, "cd src");
    try testing.expectEqual(@as(usize, 5), fakeListings);
    _ = firstCandidateWith(&fakeSys, "cd src");
    try testing.expectEqual(@as(usize, 5), fakeListings);
    // a folder that does not exist is remembered as empty, not asked for again
    _ = firstCandidateWith(&fakeSys, "cd src missing\\");
    _ = firstCandidateWith(&fakeSys, "cd src missing\\x");
    try testing.expectEqual(@as(usize, 6), fakeListings);
}

test "listing: Tab always reads the folder, and leaves it for the typing that follows" {
    newPrompt();
    fakeListings = 0;
    _ = firstCandidateWith(&fakeSys, "ls b");
    try testing.expectEqual(@as(usize, 1), fakeListings);
    _ = tabCandidates(&fakeSys, "ls b");
    try expectFound(&.{file("build.zig")});
    try testing.expectEqual(@as(usize, 2), fakeListings);
    _ = tabCandidates(&fakeSys, "ls b");
    found.len = 0;
    try testing.expectEqual(@as(usize, 3), fakeListings);
    _ = firstCandidateWith(&fakeSys, "ls build.zig");
    try testing.expectEqual(@as(usize, 3), fakeListings);
}

// --- the real system
//
// Off Windows no file exists and PATH is empty, so only builtins (and
// whatever abbreviations there are) can be commands; the lines below are
// chosen so that the same holds on a real machine.

test "real: builtins are commands, and an argument finds no file of that name" {
    newPrompt();
    var w = collect(&realSys, "pw");
    try testing.expectEqual(@as(usize, 2), w.contextLen);
    // a real PATH may hold other programs that start with "pw"
    var pwds: usize = 0;
    for (found.slice()) |c| {
        try testing.expect(std.mem.startsWith(u8, c.text, "pw") and !c.isDir);
        if (std.mem.eql(u8, c.text, "pwd")) pwds += 1;
    }
    try testing.expectEqual(@as(usize, 1), pwds);
    w = collect(&realSys, "echo zap-test-missing\\ec");
    try testing.expectEqual(@as(usize, 19), w.contextLen);
    try expectFound(&.{});
    try testing.expect(firstCandidate("echo zap-test-missing\\ec") == null);
}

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

// one folder of the real disk, as collect leaves it
fn realPaths(dirPart: []const u8, typed: []const u8, foldersOnly: bool) void {
    newPrompt();
    found.len = 0;
    bestTier = worstTier;
    addPaths(&realSys, dirPart, typed, .{ .foldersOnly = foldersOnly });
    sortAndDedupe();
}

test "real: a folder's contents, sorted, folders with a backslash, no dot names" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = makeTree();
    defer testing_helpers.removeTree(dir);
    const d = common.concat(&.{ dir, "\\" });

    realPaths(d, "", false);
    try expectFound(&.{
        folder(common.concat(&.{ d, "a-dir\\" })),
        file(common.concat(&.{ d, "A.txt" })),
        file(common.concat(&.{ d, "b.txt" })),
        file(common.concat(&.{ d, "it's.txt" })),
        folder(common.concat(&.{ d, "My Docs\\" })),
        file(common.concat(&.{ d, "My file.txt" })),
        file(common.concat(&.{ d, "Zed" })),
    });
    realPaths(d, "", true);
    try expectFound(&.{ folder(common.concat(&.{ d, "a-dir\\" })), folder(common.concat(&.{ d, "My Docs\\" })) });
    // "." and ".." are never offered
    realPaths(d, ".", false);
    try expectFound(&.{ folder(common.concat(&.{ d, ".\\" })), folder(common.concat(&.{ d, ".config\\" })), file(common.concat(&.{ d, ".hidden" })) });
    realPaths(d, "..", false);
    try expectFound(&.{folder(common.concat(&.{ d, "..\\" }))});
    realPaths(common.concat(&.{ d, "zap-test-missing\\" }), "..", false);
    try expectFound(&.{});
    realPaths(d, ".c", true);
    try expectFound(&.{folder(common.concat(&.{ d, ".config\\" }))});
    realPaths(d, ".h", false);
    try expectFound(&.{file(common.concat(&.{ d, ".hidden" }))});
    realPaths(d, "h", false);
    try expectFound(&.{});
}

test "real: the three tiers, and the folder part kept as typed" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = makeTree();
    defer testing_helpers.removeTree(dir);
    const d = common.concat(&.{ dir, "\\" });

    realPaths(d, "a", false);
    try expectFound(&.{folder(common.concat(&.{ d, "a-dir\\" }))});
    realPaths(d, "A", false);
    try expectFound(&.{file(common.concat(&.{ d, "A.txt" }))});
    realPaths(d, "MY", false);
    try expectFound(&.{ folder(common.concat(&.{ d, "My Docs\\" })), file(common.concat(&.{ d, "My file.txt" })) });
    realPaths(d, "my f", false);
    try expectFound(&.{file(common.concat(&.{ d, "My file.txt" }))});
    realPaths(d, "zed", false);
    try expectFound(&.{file(common.concat(&.{ d, "Zed" }))});
    realPaths(d, "docs", false);
    try expectFound(&.{folder(common.concat(&.{ d, "My Docs\\" }))});
    realPaths(d, "TXT", false);
    try expectFound(&.{
        file(common.concat(&.{ d, "A.txt" })),
        file(common.concat(&.{ d, "b.txt" })),
        file(common.concat(&.{ d, "it's.txt" })),
        file(common.concat(&.{ d, "My file.txt" })),
    });
    realPaths(d, "nothing-like-this", false);
    try expectFound(&.{});

    // a forward slash typed by the user stays in the result
    const fwd = common.concat(&.{ dir, "/" });
    realPaths(fwd, "b", false);
    try expectFound(&.{file(common.concat(&.{ fwd, "b.txt" }))});
    // one level down
    const inner = common.concat(&.{ d, "a-dir\\" });
    realPaths(inner, "", false);
    try expectFound(&.{file(common.concat(&.{ inner, "inner.txt" }))});
}

test "real: without a folder part the current folder is listed, and nothing is put in front" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = makeTree();
    defer testing_helpers.removeTree(dir);
    // registered last, so it runs first: a folder cannot be removed while
    // the process is in it
    const old = win.currentDir(a);
    defer _ = win.setCurrentDir(old, a);
    try testing.expect(win.setCurrentDir(dir, a));

    realPaths("", "a", false);
    try expectFound(&.{folder("a-dir\\")});
    realPaths("a-dir\\", "in", false);
    try expectFound(&.{file("a-dir\\inner.txt")});
    // a forward slash typed by the user is kept here too
    realPaths("a-dir/", "", false);
    try expectFound(&.{file("a-dir/inner.txt")});

    newPrompt();
    _ = collect(&realSys, "cd ");
    try expectFound(&.{ folder("a-dir\\"), folder("My Docs\\") });
    _ = collect(&realSys, "z my");
    try expectFound(&.{folder("My Docs\\")});
    _ = collect(&realSys, "ls > ze");
    try expectFound(&.{file("Zed")});
    try testing.expectEqualStrings("cd \"My Docs\\", firstCandidate("cd M").?);
    try testing.expectEqualStrings("ls b.txt", firstCandidate("ls b").?);
}

test "real: a folder that does not exist offers nothing" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("completer-missing");
    defer testing_helpers.removeTree(dir);

    realPaths(common.concat(&.{ dir, "\\zap-test-missing\\" }), "", false);
    try expectFound(&.{});
    realPaths(common.concat(&.{ dir, "\\" }), "", false); // empty folder
    try expectFound(&.{});
}

test "real: a folder named through a variable" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = makeTree();
    defer testing_helpers.removeTree(dir);
    try testing.expect(win.setEnv("ZAP_TEST_COMPLETER_TREE", dir, a));
    defer _ = win.setEnv("ZAP_TEST_COMPLETER_TREE", null, a);

    newPrompt();
    _ = collect(&realSys, "ls %ZAP_TEST_COMPLETER_TREE%\\a-dir\\in");
    try expectFound(&.{file("%ZAP_TEST_COMPLETER_TREE%\\a-dir\\inner.txt")});
}

test "real: a path is split at its last separator, quotes removed" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = makeTree();
    defer testing_helpers.removeTree(dir);
    const d = common.concat(&.{ dir, "\\" });
    // the lines below name the folder without quotes
    if (std.mem.indexOfAny(u8, dir, " \t'") != null) return error.SkipZigTest;
    newPrompt();

    var w = collect(&realSys, common.concat(&.{ "ls ", d, "a-dir\\in" }));
    try testing.expectEqual(@as(u8, 0), w.openQuote);
    try testing.expectEqual(win.codePoints(d) + "a-dir\\in".len, w.contextLen);
    try expectFound(&.{file(common.concat(&.{ d, "a-dir\\inner.txt" }))});

    // an open quote, with a blank in the name
    w = collect(&realSys, common.concat(&.{ "ls \"", d, "My Do" }));
    try testing.expectEqual(@as(u8, '"'), w.openQuote);
    try testing.expectEqual(1 + win.codePoints(d) + "My Do".len, w.contextLen);
    try expectFound(&.{folder(common.concat(&.{ d, "My Docs\\" }))});

    // a quote closed before the last part: what was typed inside it is kept
    _ = collect(&realSys, common.concat(&.{ "ls \"", d, "My Docs\"\\" }));
    try expectFound(&.{});
    _ = collect(&realSys, common.concat(&.{ "ls \"", d, "a-dir\"\\i" }));
    try expectFound(&.{file(common.concat(&.{ d, "a-dir\\inner.txt" }))});

    // as a command, because of the folder in it
    _ = collect(&realSys, common.concat(&.{ d, "ze" }));
    try expectFound(&.{file(common.concat(&.{ d, "Zed" }))});
    _ = collect(&realSys, common.concat(&.{ "dir | ", d, "b" }));
    try expectFound(&.{file(common.concat(&.{ d, "b.txt" }))});
}

test "real: names found on disk are quoted as one set" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("completer-quote");
    defer testing_helpers.removeTree(dir);
    testing_helpers.writeFile(testing_helpers.join(dir, "notes.txt"), "");
    win.makeDir(testing_helpers.join(dir, "no space"), a);
    const d = common.concat(&.{ dir, "\\" });

    realPaths(d, "no", false);
    const q = setQuote(found.slice(), 0);
    try testing.expectEqual(@as(u8, '"'), q);
    try testing.expectEqual(@as(usize, 2), found.len);
    try testing.expectEqualStrings(common.concat(&.{ "\"", d, "no space\\" }), quotedText(found.slice()[0], q));
    try testing.expectEqualStrings(common.concat(&.{ "\"", d, "notes.txt\"" }), quotedText(found.slice()[1], q));
    found.len = 0;
}

test "real: PATH programs are offered without their extension, once" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const system = win.envVar("SystemRoot", a) orelse return error.SkipZigTest;
    const dir = common.concat(&.{ system, "\\System32\\" });
    pathindex.useForTest(&.{ dir, dir });
    defer pathindex.useForTest(null);
    _ = collect(&realSys, "cmd");
    var seen: usize = 0;
    for (found.slice()) |c| {
        try testing.expect(std.mem.startsWith(u8, c.text, "cmd"));
        if (std.mem.eql(u8, c.text, "cmd")) seen += 1;
    }
    found.len = 0;
    try testing.expectEqual(@as(usize, 1), seen);
}
