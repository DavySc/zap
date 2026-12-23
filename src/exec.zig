// zap-zig — tokenizing, parsing, pipes/redirection, external process spawning
const std = @import("std");
const win = @import("win.zig");
const common = @import("common.zig");
const builtins = @import("builtins.zig");
const syntax = @import("syntax.zig");
const pathindex = @import("pathindex.zig");

const List = common.List;
const Sink = common.Sink;
const a = common.a;

// where an output of a stage goes: where it would go anyway (the terminal or
// the pipe for .out, the terminal for .err), or one of the stage's files
pub const Fd = union(enum) { out, err, file: usize };
const OutFile = struct { path: []const u8, append: bool };

pub const Stage = struct {
    argv: List([]const u8) = .{},
    inFile: []const u8 = "",
    // every file named after a >, in order: each is made or emptied, even
    // when a later one takes over the output
    files: List(OutFile) = .{},
    out: Fd = .out,
    err: Fd = .err,

    // the file the output goes to, "" when there is none
    pub fn outFile(self: *const Stage) []const u8 {
        return if (self.out == .file) self.files.slice()[self.out.file].path else "";
    }

    pub fn appends(self: *const Stage) bool {
        return self.out == .file and self.files.slice()[self.out.file].append;
    }
};

// one pipeline
pub const ParseResult = struct {
    stages: List(Stage) = .{},
    ok: bool = true,
    err: []const u8 = "",
};

// Pipelines joined by && || and ;
pub const Join = enum { always, ifOk, ifFailed };
pub const ListItem = struct {
    join: Join, // when it runs, given how the one before it ended
    pipeline: ParseResult,
};
pub const ParsedList = struct {
    items: List(ListItem) = .{},
    ok: bool = true,
    err: []const u8 = "",

    fn fail(msg: []const u8) ParsedList {
        return .{ .ok = false, .err = msg };
    }
};

const Tok = union(enum) { word: []u8, op: syntax.Token };

// replace %NAME% occurrences with environment values (cmd.exe style);
// unknown names are left as literal text
fn expandVars(s: []const u8) []u8 {
    var out = List(u8){};
    var pos: usize = 0;
    while (pos < s.len) {
        const pct = std.mem.indexOfScalarPos(u8, s, pos, '%') orelse break;
        const end = std.mem.indexOfScalarPos(u8, s, pct + 1, '%') orelse {
            out.appendSlice(s[pos..]);
            return out.slice();
        };
        const name = s[pct + 1 .. end];
        out.appendSlice(s[pos..pct]);
        const known = if (name.len == 0) null else win.envVar(name, a);
        if (known) |val| {
            out.appendSlice(val);
            pos = end + 1;
        } else {
            // unknown: this % is just a %, and the next one may open a real
            // name ("50% off %SALE%"), as in cmd.exe
            out.append('%');
            pos = pct + 1;
        }
    }
    out.appendSlice(s[pos..]);
    return out.slice();
}

// One pipeline; a line that holds more than one is an error here.
pub fn parseLine(line: []const u8) ParseResult {
    const list = parseList(line);
    if (!list.ok) return .{ .ok = false, .err = list.err };
    if (list.items.len == 0) return .{};
    if (list.items.len > 1) return .{ .ok = false, .err = "more than one command" };
    return list.items.slice()[0].pipeline;
}

pub fn parseList(line: []const u8) ParsedList {
    var toks = List(Tok){};
    var i: usize = 0;
    while (i < line.len) {
        const c = line[i];
        if (syntax.isBlank(c)) {
            i += 1;
            continue;
        }
        if (syntax.operatorAt(line, i, true)) |op| {
            toks.append(.{ .op = op });
            i += op.len;
            if (op.takesFile() and i < line.len and line[i] == '&') return .fail("only 1 or 2 can follow '>&'");
            continue;
        }
        // accumulate a word; quotes toggle inside and are not stored
        var w = List(u8){};
        var closed = true;
        while (i < line.len) {
            const ch = line[i];
            if (ch == '"') {
                i += 1;
                var innerOpen = false;
                while (i < line.len and line[i] != '"') {
                    // \" is a quote inside the string ("say \"hi\" twice"),
                    // with one exception: when the word ends right after it
                    // and no inner quote is waiting to be closed, it is a
                    // path's trailing backslash and the closing quote
                    // ("C:\Program Files\")
                    const escaped = line[i] == '\\' and i + 1 < line.len and line[i + 1] == '"';
                    if (escaped and (innerOpen or !syntax.endsWord(line, i + 2))) {
                        innerOpen = !innerOpen;
                        w.append('"');
                        i += 2;
                    } else {
                        w.append(line[i]);
                        i += 1;
                    }
                }
                if (i < line.len) i += 1 else {
                    closed = false;
                    break;
                }
                continue;
            }
            if (ch == '\'') {
                i += 1;
                while (i < line.len and line[i] != '\'') {
                    w.append(line[i]);
                    i += 1;
                }
                if (i < line.len) i += 1 else {
                    closed = false;
                    break;
                }
                continue;
            }
            if (syntax.endsWord(line, i)) break;
            w.append(ch);
            i += 1;
        }
        if (!closed) return .fail("unmatched quote");
        toks.append(.{ .word = expandVars(w.slice()) });
    }

    // build the stages of each pipeline
    var list = ParsedList{};
    var pipeline = ParseResult{};
    var how = Join.always;
    var cur = Stage{};
    const slice = toks.slice();
    var ti: usize = 0;
    while (ti < slice.len) : (ti += 1) {
        const op = switch (slice[ti]) {
            .word => |text| {
                cur.argv.append(text);
                continue;
            },
            .op => |op| op,
        };
        switch (op.op) {
            .stray => return .fail("'&' is not supported: use '&&' or ';', or put it in quotes"),
            .pipe, .andIf, .orIf, .then => {
                if (cur.argv.len == 0) return .fail(switch (op.op) {
                    .andIf => "unexpected '&&'",
                    .orIf => "unexpected '||'",
                    .then => "unexpected ';'",
                    else => "unexpected '|'",
                });
                pipeline.stages.append(cur);
                cur = .{};
                if (op.op == .pipe) continue;
                list.items.append(.{ .join = how, .pipeline = pipeline });
                pipeline = .{};
                how = switch (op.op) {
                    .andIf => .ifOk,
                    .orIf => .ifFailed,
                    else => .always,
                };
            },
            .in, .out => {
                if (op.dup != 0) {
                    // where that output goes now: "2>&1 >f" leaves the errors
                    // on the terminal, ">f 2>&1" sends both to the file
                    const to = if (op.dup == 1) cur.out else cur.err;
                    if (op.fd == 1) cur.out = to else cur.err = to;
                    continue;
                }
                if (ti + 1 >= slice.len or slice[ti + 1] != .word) return .fail("missing file after redirection");
                ti += 1;
                const file = slice[ti].word;
                if (op.op == .in) {
                    cur.inFile = file;
                } else {
                    cur.files.append(.{ .path = file, .append = op.append });
                    const to = Fd{ .file = cur.files.len - 1 };
                    if (op.fd == 1) cur.out = to else cur.err = to;
                }
            },
        }
    }
    if (cur.argv.len != 0) {
        pipeline.stages.append(cur);
    } else if ((cur.files.len != 0 or cur.inFile.len != 0) and (pipeline.stages.len != 0 or list.items.len != 0)) {
        return .fail("missing command before the redirection"); // "echo hi && > f"
    } else if (slice.len != 0 and slice[slice.len - 1] == .op) {
        // "echo hi |": a pipe into nothing. A ; may end a line.
        switch (slice[slice.len - 1].op.op) {
            .pipe => return .fail("unexpected '|'"),
            .andIf => return .fail("missing command after '&&'"),
            .orIf => return .fail("missing command after '||'"),
            else => {},
        }
    }
    if (pipeline.stages.len != 0) list.items.append(.{ .join = how, .pipeline = pipeline });
    return list;
}

// --- PATH handling -------------------------------------------------------------

const kExts = pathindex.exts;

// the folders of a PATH value, each ending in a backslash; empty entries
// and the quotes some installers put around an entry are dropped
fn splitPath(raw: []const u8) List([]const u8) {
    var dirs = List([]const u8){};
    var start: usize = 0;
    while (start <= raw.len) {
        const semi = std.mem.indexOfScalarPos(u8, raw, start, ';');
        var part: []const u8 = raw[start .. semi orelse raw.len];
        part = std.mem.trim(u8, part, "\"");
        if (part.len != 0) {
            const dir = if (part[part.len - 1] == '\\') part else common.concat(&.{ part, "\\" });
            dirs.append(dir);
        }
        if (semi == null) break;
        start = semi.? + 1;
    }
    return dirs;
}

// PATH is read once per session
var pathDirsCache: List([]const u8) = .{};
var pathDirsDone = false;

fn pathDirs() []const []const u8 {
    if (!pathDirsDone) {
        pathDirsDone = true;
        const raw = win.envVar("PATH", a) orelse return &.{};
        pathDirsCache = splitPath(raw);
    }
    return pathDirsCache.slice();
}

fn hasExeExt(p: []const u8) bool {
    const dot = std.mem.lastIndexOfScalar(u8, p, '.') orelse return false;
    const ext = common.toLower(p[dot..]);
    for (kExts) |e| {
        if (std.mem.eql(u8, ext, e)) return true;
    }
    return false;
}

const CachePair = struct { name: []u8, path: []const u8, isPath: bool };
var resolveCache: List(CachePair) = .{};

// Forget every answer that may no longer hold: "not found", and anything
// looked up relative to the current folder. Called before a line runs, so a
// command installed or built since, or a `cd`, is picked up; the highlighter
// keeps using the cached answers between lines, where probing the disk on
// each keystroke would be wasteful.
pub fn forgetStale() void {
    var w: usize = 0;
    for (resolveCache.slice()) |p| {
        if (p.path.len == 0 or p.isPath) {
            a.free(p.name);
            continue;
        }
        resolveCache.items[w] = p;
        w += 1;
    }
    resolveCache.len = w;
}

// a name with a folder or drive in it depends on the current folder
fn isPathName(name: []const u8) bool {
    return std.mem.indexOfAny(u8, name, "/\\") != null or (name.len > 2 and name[1] == ':');
}

// The file that runs as `name`, looked for on disk; "" when there is none.
pub fn resolveCommand(name: []const u8) []const u8 {
    const isPath = isPathName(name);

    for (resolveCache.slice(), 0..) |p, i| {
        if (!std.ascii.eqlIgnoreCase(p.name, name)) continue;
        // a hit must still be on disk, else look again
        // (path-like entries only live until the next line runs)
        if (p.path.len == 0 or p.isPath or win.fileExists(p.path, a)) return p.path;
        a.free(p.name);
        resolveCache.items[i] = resolveCache.items[resolveCache.len - 1];
        resolveCache.len -= 1;
        break;
    }

    var found: []const u8 = "";
    if (isPath) {
        // explicit path: a runnable extension first, then the bare file
        if (hasExeExt(name) and win.fileExists(name, a)) found = name;
        if (found.len == 0 and !hasExeExt(name)) {
            for (kExts) |e| {
                const withExt = common.concat(&.{ name, e });
                if (win.fileExists(withExt, a)) {
                    found = withExt;
                    break;
                }
                a.free(withExt);
            }
        }
        if (found.len == 0 and win.fileExists(name, a)) found = name;
    } else {
        // per directory, runnable extensions come first (cmd.exe PATHEXT
        // semantics): VS Code's folder holds both `code` (an sh script) and
        // `code.cmd`, and the script must not shadow the runnable one
        for (pathDirs()) |dir| {
            for (kExts) |e| {
                const withExt = common.concat(&.{ dir, name, e });
                if (win.fileExists(withExt, a)) {
                    found = withExt;
                    break;
                }
                a.free(withExt);
            }
            if (found.len != 0) break;
        }
        // last resort: extensionless files (sh scripts etc.) — spawn routes
        // these through cmd
        if (found.len == 0) {
            for (pathDirs()) |dir| {
                const base = common.concat(&.{ dir, name });
                if (win.fileExists(base, a)) {
                    found = base;
                    break;
                }
                a.free(base);
            }
        }
    }
    // `found` may be the caller's own buffer; the cache outlives it
    if (found.len != 0 and found.ptr == name.ptr) found = a.dupe(u8, name) catch unreachable;
    resolveCache.append(.{ .name = a.dupe(u8, name) catch unreachable, .path = found, .isPath = isPath });
    return found;
}

// Start listing PATH's folders, for isCommand. For a shell someone types at.
pub fn indexPath() void {
    pathindex.begin(pathDirs());
}

// Would `name` run? For what is only typed so far: asked on every keystroke,
// so a plain name is answered from memory.
pub fn isCommand(name: []const u8) bool {
    if (!isPathName(name)) {
        if (pathindex.has(name)) |yes| {
            if (yes) return true;
            // found when it ran, in a folder that is not in the index
            for (resolveCache.slice()) |p| {
                if (p.path.len != 0 and std.ascii.eqlIgnoreCase(p.name, name)) return true;
            }
            return false;
        }
    }
    return resolveCommand(name).len != 0;
}

// --- process spawning -------------------------------------------------------------

// the name other systems have for NUL, as pasted commands often use it
fn nullDevice(p: []const u8) []const u8 {
    return if (std.mem.eql(u8, p, "/dev/null")) "NUL" else p;
}

fn openReadFile(p: []const u8) win.HANDLE {
    return win.openReadEx(nullDevice(p), a, true) orelse win.INVALID_HANDLE_VALUE;
}

fn openWriteFile(p: []const u8, appendMode: bool) win.HANDLE {
    return win.openWriteEx(nullDevice(p), appendMode, a, true) orelse win.INVALID_HANDLE_VALUE;
}

pub fn runStages(pr: *ParseResult, sink: Sink) i32 {
    if (!pr.ok) {
        const errSink = Sink.fromHandle(win.stdHandle(win.STD_ERROR_HANDLE));
        errSink.print("zap: {s}\n", .{pr.err});
        return 2;
    }
    if (pr.stages.len == 0) return 0;
    forgetStale();

    const errSink = Sink.fromHandle(win.stdHandle(win.STD_ERROR_HANDLE));
    var procs = List(win.HANDLE){};
    var threads = List(std.Thread){};
    var prevRead: win.HANDLE = null;
    var rc: i32 = 0;
    var failed = false; // a stage could not be set up: rc says why
    var lastIsBuiltin = false; // rc is that builtin's own result

    for (pr.stages.slice(), 0..) |*s, i| {
        const argv = s.argv.slice();
        const last = i + 1 == pr.stages.len;
        const isBuiltin = builtins.isBuiltin(argv[0]);
        var exe: []const u8 = "";
        if (isBuiltin) {
            if (i == 0 and s.inFile.len != 0) {
                errSink.print("zap: '<' is not supported for builtins\n", .{});
                rc = 2;
                failed = true;
                break;
            }
        } else {
            exe = resolveCommand(argv[0]);
            if (exe.len == 0) {
                errSink.print("zap: command not found: {s}\n", .{argv[0]});
                if (prevRead != null) _ = win.CloseHandle(prevRead);
                rc = 127;
                failed = true;
                break;
            }
        }

        // input first: nothing else is opened (or truncated) if it fails
        var hIn: win.HANDLE = win.stdHandle(win.STD_INPUT_HANDLE);
        var ownIn = false;
        if (i > 0) {
            hIn = prevRead;
            ownIn = true;
        }
        if (s.inFile.len != 0) {
            // a file takes the place of the pipe
            if (ownIn) _ = win.CloseHandle(hIn);
            ownIn = false;
            hIn = openReadFile(s.inFile);
            if (hIn == win.INVALID_HANDLE_VALUE) {
                errSink.print("zap: cannot open {s}\n", .{s.inFile});
                rc = 1;
                failed = true;
                break;
            }
            ownIn = true;
        }

        // what this stage opens for its output: its files, then the pipe
        var opened = List(win.HANDLE){};
        defer if (opened.items.len != 0) a.free(opened.items);
        for (s.files.slice()) |f| {
            const h = openWriteFile(f.path, f.append);
            if (h == win.INVALID_HANDLE_VALUE) {
                errSink.print("zap: cannot open {s}\n", .{f.path});
                rc = 1;
                failed = true;
                break;
            }
            opened.append(h);
        }
        var nextRead: win.HANDLE = null;
        var pipe: win.HANDLE = win.stdHandle(win.STD_OUTPUT_HANDLE);
        if (!failed and !last) {
            // not inheritable: win.spawn marks just the ends a child is given.
            // A writer that also inherited the read end of its own pipe would
            // never see the pipe break when its reader exits, and would hang.
            if (win.CreatePipe(&nextRead, &pipe, null, 64 * 1024) == 0) {
                errSink.print("zap: pipe creation failed\n", .{});
                rc = 127;
                failed = true;
            } else opened.append(pipe);
        }
        if (failed) {
            if (ownIn) _ = win.CloseHandle(hIn);
            closeAll(&opened);
            break;
        }
        const hOut = outputHandle(s.out, pipe, opened.slice());
        const hErr = outputHandle(s.err, pipe, opened.slice());

        if (isBuiltin) {
            // builtins read nothing; whoever feeds them sees a closed pipe
            if (ownIn) _ = win.CloseHandle(hIn);
            if (last) {
                // one builtin at a time: earlier ones finish first
                for (threads.slice()) |t| t.join();
                threads.len = 0;
                rc = builtins.runBuiltin(argv, if (s.out == .out) sink else Sink.fromHandle(hOut));
                closeAll(&opened);
                lastIsBuiltin = true;
                break;
            }
            // cd and z change the shell itself, so they run here and now,
            // before the next stage starts; what they print fits in the pipe.
            // So does a builtin whose output does not go to the pipe at all.
            if (builtins.changesState(argv[0]) or s.out != .out) {
                _ = builtins.runBuiltin(argv, Sink.fromHandle(hOut));
                closeAll(&opened);
                prevRead = nextRead;
                continue;
            }
            // Anything else may print more than a pipe holds, and the reader
            // is not running yet: it writes from a thread of its own.
            const t = std.Thread.spawn(.{}, builtinIntoPipe, .{ argv, hOut }) catch {
                errSink.print("zap: cannot run {s} in a pipeline\n", .{argv[0]});
                closeAll(&opened);
                _ = win.CloseHandle(nextRead);
                rc = 1;
                failed = true;
                break;
            };
            opened.len -= 1; // the pipe, now the thread's to close
            closeAll(&opened);
            threads.append(t);
            prevRead = nextRead;
            continue;
        }

        const spawned = win.spawn(exe, argv, hIn, hOut, hErr, a);
        const spawnErr = win.GetLastError();
        if (ownIn) _ = win.CloseHandle(hIn);
        closeAll(&opened);

        if (spawned == null) {
            errSink.print("zap: failed to start {s} (error {d})\n", .{ argv[0], spawnErr });
            if (nextRead != null) _ = win.CloseHandle(nextRead);
            rc = 127;
            failed = true;
            break;
        }
        _ = win.CloseHandle(spawned.?.hThread);
        procs.append(spawned.?.hProcess);
        prevRead = nextRead;
    }

    for (procs.slice()) |h| _ = win.WaitForSingleObject(h, win.INFINITE);
    for (threads.slice()) |t| t.join();
    if (!failed and !lastIsBuiltin and procs.len != 0) {
        var code: win.DWORD = 0;
        _ = win.GetExitCodeProcess(procs.slice()[procs.len - 1], &code);
        rc = @bitCast(code);
    }
    for (procs.slice()) |h| _ = win.CloseHandle(h);
    return rc;
}

fn outputHandle(to: Fd, stdOut: win.HANDLE, files: []const win.HANDLE) win.HANDLE {
    return switch (to) {
        .out => stdOut,
        .err => win.stdHandle(win.STD_ERROR_HANDLE),
        .file => |i| files[i],
    };
}

fn closeAll(handles: *List(win.HANDLE)) void {
    for (handles.slice()) |h| _ = win.CloseHandle(h);
    handles.len = 0;
}

fn builtinIntoPipe(argv: []const []const u8, pipe: win.HANDLE) void {
    _ = builtins.runBuiltin(argv, Sink.fromHandle(pipe));
    _ = win.CloseHandle(pipe);
}

// zig's own error plumbing for spawn failures
pub fn lastError() win.DWORD {
    return win.GetLastError();
}

// --- tests -------------------------------------------------------------------

const testing = std.testing;
const testing_helpers = @import("testing/testing.zig");

fn expectStrings(want: []const []const u8, got: []const []const u8) !void {
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| try testing.expectEqualStrings(w, g);
}

// the line is one command without redirection, made of exactly these words
fn expectWords(line: []const u8, want: []const []const u8) !void {
    const pr = parseLine(line);
    try testing.expect(pr.ok);
    try testing.expectEqualStrings("", pr.err);
    try testing.expectEqual(@as(usize, 1), pr.stages.len);
    try expectStage(pr.stages.slice()[0], want, "", "", false);
}

fn expectStage(s: Stage, argv: []const []const u8, inFile: []const u8, outFile: []const u8, append: bool) !void {
    try expectStrings(argv, s.argv.slice());
    try testing.expectEqualStrings(inFile, s.inFile);
    try testing.expectEqualStrings(outFile, s.outFile());
    try testing.expectEqual(append, s.appends());
}

fn expectParseError(line: []const u8, want: []const u8) !void {
    const pr = parseLine(line);
    try testing.expect(!pr.ok);
    try testing.expectEqualStrings(want, pr.err);
}

// --- parseLine: words

test "parseLine: nothing to run in an empty or blank line" {
    for ([_][]const u8{ "", " ", "   ", "\t", " \t \r", "\r" }) |line| {
        const pr = parseLine(line);
        try testing.expect(pr.ok);
        try testing.expectEqualStrings("", pr.err);
        try testing.expectEqual(@as(usize, 0), pr.stages.len);
    }
}

test "parseLine: words are split on spaces, tabs and carriage returns" {
    try expectWords("ls", &.{"ls"});
    try expectWords("git  commit\t-m   msg", &.{ "git", "commit", "-m", "msg" });
    try expectWords("  echo hi  ", &.{ "echo", "hi" });
    try expectWords("\techo\thi\t", &.{ "echo", "hi" });
    // a line pasted or read with its CRLF ending
    try expectWords("echo hi\r", &.{ "echo", "hi" });
    try expectWords("echo\rhi", &.{ "echo", "hi" });
}

test "parseLine: characters with no meaning to zap stay in the word" {
    try expectWords("echo a&b c;d -p:X=A;B c=d (e) ^f !g *.zig ~ #h", &.{ "echo", "a&b", "c;d", "-p:X=A;B", "c=d", "(e)", "^f", "!g", "*.zig", "~", "#h" });
    try expectWords("cd C:\\Users\\me", &.{ "cd", "C:\\Users\\me" });
    try expectWords("echo a\\ b", &.{ "echo", "a\\", "b" }); // no backslash escapes outside quotes
    try expectWords("echo h\xc3\xa9llo \xe2\x9c\x93", &.{ "echo", "h\xc3\xa9llo", "\xe2\x9c\x93" });
}

// --- parseLine: quotes

test "parseLine: double quotes keep spaces and operators, and are not stored" {
    try expectWords("echo \"a b\"", &.{ "echo", "a b" });
    try expectWords("echo \"a  \t b\"", &.{ "echo", "a  \t b" });
    try expectWords("echo \"a | b < c > d >> e\"", &.{ "echo", "a | b < c > d >> e" });
    try expectWords("echo \"it's\"", &.{ "echo", "it's" });
    try expectWords("\"my tool\" x", &.{ "my tool", "x" });
}

test "parseLine: single quotes keep everything, double quotes and backslashes included" {
    try expectWords("echo 'a b'", &.{ "echo", "a b" });
    try expectWords("echo 'say \"hi\"'", &.{ "echo", "say \"hi\"" });
    try expectWords("echo 'a | b > c'", &.{ "echo", "a | b > c" });
    try expectWords("echo 'a\\'", &.{ "echo", "a\\" });
    try expectWords("echo 'a\\\"b'", &.{ "echo", "a\\\"b" });
}

test "parseLine: quoted and bare parts next to each other form one word" {
    try expectWords("echo a\"b c\"d", &.{ "echo", "ab cd" });
    try expectWords("echo \"a\"'b'c", &.{ "echo", "abc" });
    try expectWords("echo --msg=\"two words\"", &.{ "echo", "--msg=two words" });
    try expectWords("echo \"a\"\"b\"", &.{ "echo", "ab" });
}

test "parseLine: empty quotes are an empty word" {
    try expectWords("echo \"\"", &.{ "echo", "" });
    try expectWords("echo ''", &.{ "echo", "" });
    try expectWords("echo \"\" x ''", &.{ "echo", "", "x", "" });
}

test "parseLine: a trailing backslash inside quotes closes the quote" {
    try expectWords("cd \"C:\\Program Files\\\"", &.{ "cd", "C:\\Program Files\\" });
    // ...also when something follows the word
    try expectWords("ls \"C:\\Program Files\\\" -a", &.{ "ls", "C:\\Program Files\\", "-a" });
    try expectWords("ls \"C:\\a b\\\"\t-a", &.{ "ls", "C:\\a b\\", "-a" });
    try expectWords("ls \"C:\\a b\\\"\r", &.{ "ls", "C:\\a b\\" });
    try expectWords("\"C:\\my tools\\\"", &.{"C:\\my tools\\"});
    try expectWords("echo \"\\\"", &.{ "echo", "\\" });

    var pr = parseLine("ls \"C:\\a b\\\"|more");
    try testing.expect(pr.ok);
    try testing.expectEqual(@as(usize, 2), pr.stages.len);
    try expectStage(pr.stages.slice()[0], &.{ "ls", "C:\\a b\\" }, "", "", false);
    try expectStage(pr.stages.slice()[1], &.{"more"}, "", "", false);

    pr = parseLine("ls \"C:\\a b\\\">out.txt");
    try testing.expect(pr.ok);
    try testing.expectEqual(@as(usize, 1), pr.stages.len);
    try expectStage(pr.stages.slice()[0], &.{ "ls", "C:\\a b\\" }, "", "out.txt", false);

    pr = parseLine("ls \"C:\\a b\\\"<in.txt");
    try testing.expect(pr.ok);
    try expectStage(pr.stages.slice()[0], &.{ "ls", "C:\\a b\\" }, "in.txt", "", false);
}

test "parseLine: \\\" inside double quotes is a quote" {
    try expectWords("git commit -m \"fix \\\"foo\\\" bar\"", &.{ "git", "commit", "-m", "fix \"foo\" bar" });
    try expectWords("echo \"a\\\"b\"", &.{ "echo", "a\"b" });
    try expectWords("echo \"\\\"x\\\"\"", &.{ "echo", "\"x\"" });
    // the inner pair is open, so the \" before the end of the word closes it
    // rather than the string
    try expectWords("echo \"say \\\"hi\\\"\"", &.{ "echo", "say \"hi\"" });
    try expectWords("echo \"say \\\"hi\\\"\" next", &.{ "echo", "say \"hi\"", "next" });
    try expectWords("echo \"a \\\"b c\\\" d\" e", &.{ "echo", "a \"b c\" d", "e" });
}

test "parseLine: other backslashes inside double quotes are literal" {
    try expectWords("echo \"a\\b\"", &.{ "echo", "a\\b" });
    try expectWords("echo \"a\\\\b\"", &.{ "echo", "a\\\\b" });
    try expectWords("echo \"C:\\dir\\file.txt\"", &.{ "echo", "C:\\dir\\file.txt" });
    try expectWords("echo \"a\\'b\"", &.{ "echo", "a\\'b" });
}

test "parseLine: a quote that is never closed is an error" {
    try expectParseError("echo \"abc", "unmatched quote");
    try expectParseError("echo 'abc", "unmatched quote");
    try expectParseError("\"", "unmatched quote");
    try expectParseError("'", "unmatched quote");
    try expectParseError("echo \"a\" \"b", "unmatched quote");
    try expectParseError("echo 'it's'", "unmatched quote");
    try expectParseError("echo \"a 'b\" c'", "unmatched quote");
    // the \" opens an inner pair, and nothing closes the string
    try expectParseError("echo \"a \\\"b", "unmatched quote");
    try expectParseError("echo \"a \\\"b\\\"", "unmatched quote");
    // the error wins over whatever else is on the line
    try expectParseError("echo ok | more > out.txt \"oops", "unmatched quote");
}

// --- parseLine: pipes

test "parseLine: a pipe starts the next stage" {
    var pr = parseLine("a 1 | b 2 3 | c");
    try testing.expect(pr.ok);
    try testing.expectEqual(@as(usize, 3), pr.stages.len);
    try expectStage(pr.stages.slice()[0], &.{ "a", "1" }, "", "", false);
    try expectStage(pr.stages.slice()[1], &.{ "b", "2", "3" }, "", "", false);
    try expectStage(pr.stages.slice()[2], &.{"c"}, "", "", false);

    // no spaces needed
    pr = parseLine("a|b|c d");
    try testing.expect(pr.ok);
    try testing.expectEqual(@as(usize, 3), pr.stages.len);
    try expectStage(pr.stages.slice()[0], &.{"a"}, "", "", false);
    try expectStage(pr.stages.slice()[1], &.{"b"}, "", "", false);
    try expectStage(pr.stages.slice()[2], &.{ "c", "d" }, "", "", false);
}

test "parseLine: a pipe with no command before it is an error" {
    try expectParseError("| more", "unexpected '|'");
    try expectParseError("|", "unexpected '|'");
    try expectParseError("  | ", "unexpected '|'");
    try expectParseError("a | | b", "unexpected '|'");
    // a redirection alone is not a command
    try expectParseError("> out.txt | more", "unexpected '|'");
}

test "parseLine: a pipe with no command after it is an error" {
    // BUG: "echo hi |" is accepted and runs as plain "echo hi": the stage
    // after the last pipe is never required to exist, unlike the one before
    // the first ("| more" is an error). Remove the skip once that is fixed.
    try expectParseError("echo hi |", "unexpected '|'");
    try expectParseError("a | b | ", "unexpected '|'");
}

// --- parseList

// a list as "join:command words;..." to compare it with
fn listText(line: []const u8) []const u8 {
    const list = parseList(line);
    if (!list.ok) return list.err;
    var out = List(u8){};
    for (list.items.slice()) |item| {
        out.appendSlice(switch (item.join) {
            .always => "[",
            .ifOk => "&[",
            .ifFailed => "|[",
        });
        for (item.pipeline.stages.slice(), 0..) |st, i| {
            if (i > 0) out.appendSlice(" | ");
            for (st.argv.slice(), 0..) |w, k| {
                if (k > 0) out.append(' ');
                out.appendSlice(w);
            }
        }
        out.append(']');
    }
    return out.slice();
}

test "parseList: commands joined by && || and ;" {
    try testing.expectEqualStrings("", listText(""));
    try testing.expectEqualStrings("[a b]", listText("a b"));
    try testing.expectEqualStrings("[cd app]&[npm run dev]", listText("cd app && npm run dev"));
    try testing.expectEqualStrings("[a]&[b]|[c][d]", listText("a&&b||c; d"));
    try testing.expectEqualStrings("[a | b]&[c | d]", listText("a | b && c | d"));
    try testing.expectEqualStrings("[a]", listText("a ;"));
    try testing.expectEqualStrings("[echo a && b ; c]", listText("echo 'a && b' \"; c\""));
    try testing.expectEqualStrings("[C:\\My Dir\\]&[b]", listText("\"C:\\My Dir\\\"&& b"));
}

test "parseList: a list with a hole in it is an error, and nothing of it runs" {
    try testing.expectEqualStrings("unexpected '&&'", listText("&& a"));
    try testing.expectEqualStrings("unexpected '&&'", listText("a && && b"));
    try testing.expectEqualStrings("unexpected '||'", listText("a | || b"));
    try testing.expectEqualStrings("unexpected ';'", listText("a ; ; b"));
    try testing.expectEqualStrings("missing command after '&&'", listText("a &&"));
    try testing.expectEqualStrings("missing command after '||'", listText("a || "));
    try testing.expectEqualStrings("missing command before the redirection", listText("a && > f"));
    try testing.expectEqualStrings("missing command before the redirection", listText("a | > f"));
    try testing.expectEqualStrings("only 1 or 2 can follow '>&'", listText("a >&f"));
    try testing.expectEqualStrings("[a][b]", listText("a 2>&1;b"));
    try testing.expect(std.mem.startsWith(u8, listText("npm run dev& code"), "'&' is not supported"));
    try testing.expectEqualStrings("unmatched quote", listText("a && echo \"b"));
    try testing.expect(std.mem.startsWith(u8, listText("npm run dev &"), "'&' is not supported"));
}

// --- parseLine: redirection

fn expectOutputs(line: []const u8, out: Fd, err: Fd, words: []const []const u8) !void {
    const pr = parseLine(line);
    try testing.expect(pr.ok);
    const st = pr.stages.slice()[0];
    try testing.expectEqual(out, st.out);
    try testing.expectEqual(err, st.err);
    try expectStrings(words, st.argv.slice());
}

test "parseLine: errors can be sent somewhere too" {
    try expectOutputs("a 2>e", .out, .{ .file = 0 }, &.{"a"});
    try expectOutputs("a 2>&1 b", .out, .out, &.{ "a", "b" });
    try expectOutputs("a >f 2>&1", .{ .file = 0 }, .{ .file = 0 }, &.{"a"});
    // in the order written: the errors go where the output went by then
    try expectOutputs("a 2>&1 >f", .{ .file = 0 }, .out, &.{"a"});
    try expectOutputs("a >f 2>>e", .{ .file = 0 }, .{ .file = 1 }, &.{"a"});
    try expectOutputs("a >&2", .err, .err, &.{"a"});
    // a number that is a word of its own is an argument
    try expectOutputs("a 2 >f", .{ .file = 0 }, .err, &.{ "a", "2" });
    try testing.expectEqualStrings("missing file after redirection", parseLine("a 2>").err);
}

test "parseLine: '<' names the input file" {
    var pr = parseLine("sort < in.txt");
    try testing.expect(pr.ok);
    try testing.expectEqual(@as(usize, 1), pr.stages.len);
    try expectStage(pr.stages.slice()[0], &.{"sort"}, "in.txt", "", false);

    pr = parseLine("sort<in.txt -r");
    try testing.expect(pr.ok);
    try testing.expectEqual(@as(usize, 1), pr.stages.len);
    try expectStage(pr.stages.slice()[0], &.{ "sort", "-r" }, "in.txt", "", false);
}

test "parseLine: '>' names the output file, '>>' appends to it" {
    var pr = parseLine("echo hi > out.txt");
    try testing.expect(pr.ok);
    try testing.expectEqual(@as(usize, 1), pr.stages.len);
    try expectStage(pr.stages.slice()[0], &.{ "echo", "hi" }, "", "out.txt", false);

    pr = parseLine("echo hi >> out.txt");
    try testing.expect(pr.ok);
    try testing.expectEqual(@as(usize, 1), pr.stages.len);
    try expectStage(pr.stages.slice()[0], &.{ "echo", "hi" }, "", "out.txt", true);

    pr = parseLine("echo hi>out.txt");
    try testing.expect(pr.ok);
    try expectStage(pr.stages.slice()[0], &.{ "echo", "hi" }, "", "out.txt", false);

    pr = parseLine("echo hi>>out.txt");
    try testing.expect(pr.ok);
    try expectStage(pr.stages.slice()[0], &.{ "echo", "hi" }, "", "out.txt", true);
}

test "parseLine: a redirection may stand anywhere in its command" {
    var pr = parseLine("> out.txt echo hi");
    try testing.expect(pr.ok);
    try testing.expectEqual(@as(usize, 1), pr.stages.len);
    try expectStage(pr.stages.slice()[0], &.{ "echo", "hi" }, "", "out.txt", false);

    pr = parseLine("sort < in.txt -r >> out.txt -u");
    try testing.expect(pr.ok);
    try testing.expectEqual(@as(usize, 1), pr.stages.len);
    try expectStage(pr.stages.slice()[0], &.{ "sort", "-r", "-u" }, "in.txt", "out.txt", true);

    pr = parseLine("sort >out.txt <in.txt");
    try testing.expect(pr.ok);
    try expectStage(pr.stages.slice()[0], &.{"sort"}, "in.txt", "out.txt", false);
}

test "parseLine: the last redirection of a kind wins" {
    var pr = parseLine("echo hi > a.txt >> b.txt");
    try testing.expect(pr.ok);
    try expectStage(pr.stages.slice()[0], &.{ "echo", "hi" }, "", "b.txt", true);

    pr = parseLine("echo hi >> a.txt > b.txt");
    try testing.expect(pr.ok);
    try expectStage(pr.stages.slice()[0], &.{ "echo", "hi" }, "", "b.txt", false);

    pr = parseLine("sort < a.txt < b.txt");
    try testing.expect(pr.ok);
    try expectStage(pr.stages.slice()[0], &.{"sort"}, "b.txt", "", false);
}

test "parseLine: a redirection target is a word like any other" {
    var pr = parseLine("echo hi > \"my file.txt\"");
    try testing.expect(pr.ok);
    try expectStage(pr.stages.slice()[0], &.{ "echo", "hi" }, "", "my file.txt", false);

    pr = parseLine("sort < 'in file.txt' >> \"C:\\out dir\\\"");
    try testing.expect(pr.ok);
    try expectStage(pr.stages.slice()[0], &.{"sort"}, "in file.txt", "C:\\out dir\\", true);

    try testing.expect(win.setEnv("ZAP_TEST_DIR", "C:\\some dir", a));
    defer _ = win.setEnv("ZAP_TEST_DIR", null, a);
    pr = parseLine("echo hi > %ZAP_TEST_DIR%\\out.txt");
    try testing.expect(pr.ok);
    try testing.expectEqual(@as(usize, 1), pr.stages.len);
    try expectStage(pr.stages.slice()[0], &.{ "echo", "hi" }, "", "C:\\some dir\\out.txt", false);
}

test "parseLine: redirections belong to the stage they are written in" {
    const pr = parseLine("sort < in.txt | uniq | wc -l >> out.txt");
    try testing.expect(pr.ok);
    try testing.expectEqual(@as(usize, 3), pr.stages.len);
    try expectStage(pr.stages.slice()[0], &.{"sort"}, "in.txt", "", false);
    try expectStage(pr.stages.slice()[1], &.{"uniq"}, "", "", false);
    try expectStage(pr.stages.slice()[2], &.{ "wc", "-l" }, "", "out.txt", true);
}

test "parseLine: a redirection without a file is an error" {
    const msg = "missing file after redirection";
    try expectParseError("echo hi >", msg);
    try expectParseError("echo hi >>", msg);
    try expectParseError("sort <", msg);
    try expectParseError(">", msg);
    try expectParseError("echo hi >   ", msg);
    try expectParseError("echo hi > | more", msg);
    try expectParseError("echo hi > > out.txt", msg);
    try expectParseError("echo hi >>> out.txt", msg); // '>>' then '>'
    try expectParseError("sort < > out.txt", msg);
    try expectParseError("sort << in.txt", msg);
    try expectParseError("a | b >", msg);
}

test "parseLine: the first problem on the line is the one reported" {
    try expectParseError("| a >", "unexpected '|'");
    try expectParseError("a > | | b", "missing file after redirection");
}

// --- parseLine: variables

test "parseLine: %NAME% is expanded in bare and in double-quoted words" {
    try testing.expect(win.setEnv("ZAP_TEST_A", "one two", a));
    defer _ = win.setEnv("ZAP_TEST_A", null, a);
    try testing.expect(win.setEnv("ZAP_TEST_OP", "a|b>c", a));
    defer _ = win.setEnv("ZAP_TEST_OP", null, a);

    // the value is not split or parsed again: spaces and operators in it are text
    try expectWords("echo %ZAP_TEST_A%", &.{ "echo", "one two" });
    try expectWords("echo \"%ZAP_TEST_A%\" x%ZAP_TEST_A%y", &.{ "echo", "one two", "xone twoy" });
    try expectWords("echo %ZAP_TEST_OP%", &.{ "echo", "a|b>c" });
    try expectWords("%ZAP_TEST_A% x", &.{ "one two", "x" });
    try expectWords("echo %ZAP_TEST_NOT_SET% 100%", &.{ "echo", "%ZAP_TEST_NOT_SET%", "100%" });
    // a name cannot span words
    try expectWords("echo %ZAP_TEST_A %", &.{ "echo", "%ZAP_TEST_A", "%" });
}

// --- expandVars

test "expandVars: text without a variable is unchanged" {
    try testing.expectEqualStrings("", expandVars(""));
    try testing.expectEqualStrings("plain", expandVars("plain"));
    try testing.expectEqualStrings("C:\\dir\\file.txt", expandVars("C:\\dir\\file.txt"));
}

test "expandVars: a defined name is replaced by its value" {
    try testing.expect(win.setEnv("ZAP_TEST_A", "alpha", a));
    defer _ = win.setEnv("ZAP_TEST_A", null, a);

    try testing.expectEqualStrings("alpha", expandVars("%ZAP_TEST_A%"));
    try testing.expectEqualStrings("x-alpha-y", expandVars("x-%ZAP_TEST_A%-y"));
    try testing.expectEqualStrings("alpha\\bin", expandVars("%ZAP_TEST_A%\\bin"));
    try testing.expectEqualStrings("alpha and alpha", expandVars("%ZAP_TEST_A% and %ZAP_TEST_A%"));
}

test "expandVars: names are not case sensitive" {
    try testing.expect(win.setEnv("ZAP_TEST_Mixed", "v", a));
    defer _ = win.setEnv("ZAP_TEST_MIXED", null, a);

    try testing.expectEqualStrings("v", expandVars("%ZAP_TEST_Mixed%"));
    try testing.expectEqualStrings("v", expandVars("%zap_test_mixed%"));
    try testing.expectEqualStrings("v", expandVars("%ZAP_TEST_MIXED%"));
}

test "expandVars: an undefined name stays as typed" {
    _ = win.setEnv("ZAP_TEST_NOT_SET", null, a);
    try testing.expectEqualStrings("%ZAP_TEST_NOT_SET%", expandVars("%ZAP_TEST_NOT_SET%"));
    try testing.expectEqualStrings("a%ZAP_TEST_NOT_SET%b", expandVars("a%ZAP_TEST_NOT_SET%b"));
    try testing.expectEqualStrings("% %", expandVars("% %"));
}

test "expandVars: variables next to each other" {
    try testing.expect(win.setEnv("ZAP_TEST_A", "alpha", a));
    defer _ = win.setEnv("ZAP_TEST_A", null, a);
    try testing.expect(win.setEnv("ZAP_TEST_B", "beta", a));
    defer _ = win.setEnv("ZAP_TEST_B", null, a);
    _ = win.setEnv("ZAP_TEST_NOT_SET", null, a);

    try testing.expectEqualStrings("alphabeta", expandVars("%ZAP_TEST_A%%ZAP_TEST_B%"));
    try testing.expectEqualStrings("betaalphabeta", expandVars("%ZAP_TEST_B%%ZAP_TEST_A%%ZAP_TEST_B%"));
    try testing.expectEqualStrings("%ZAP_TEST_NOT_SET%alpha", expandVars("%ZAP_TEST_NOT_SET%%ZAP_TEST_A%"));
    try testing.expectEqualStrings("alpha%ZAP_TEST_NOT_SET%beta", expandVars("%ZAP_TEST_A%%ZAP_TEST_NOT_SET%%ZAP_TEST_B%"));
}

test "expandVars: %% stays %%" {
    try testing.expect(win.setEnv("ZAP_TEST_A", "alpha", a));
    defer _ = win.setEnv("ZAP_TEST_A", null, a);

    try testing.expectEqualStrings("%%", expandVars("%%"));
    try testing.expectEqualStrings("100%%", expandVars("100%%"));
    try testing.expectEqualStrings("a%%b", expandVars("a%%b"));
    try testing.expectEqualStrings("%%%%", expandVars("%%%%"));
    // each % of the pair is on its own, so the second can still open a name
    // (cmd.exe at a prompt does the same)
    try testing.expectEqualStrings("%alpha", expandVars("%%ZAP_TEST_A%"));
    try testing.expectEqualStrings("%%alpha", expandVars("%%%ZAP_TEST_A%"));
    try testing.expectEqualStrings("alpha%%", expandVars("%ZAP_TEST_A%%%"));
}

test "expandVars: a lone % is literal" {
    try testing.expect(win.setEnv("ZAP_TEST_A", "alpha", a));
    defer _ = win.setEnv("ZAP_TEST_A", null, a);

    try testing.expectEqualStrings("%", expandVars("%"));
    try testing.expectEqualStrings("50%", expandVars("50%"));
    try testing.expectEqualStrings("%ZAP_TEST_A", expandVars("%ZAP_TEST_A"));
    try testing.expectEqualStrings("alpha%", expandVars("%ZAP_TEST_A%%"));
    try testing.expectEqualStrings("alpha 50%", expandVars("%ZAP_TEST_A% 50%"));
    try testing.expectEqualStrings("alpha%ZAP_TEST_A", expandVars("%ZAP_TEST_A%%ZAP_TEST_A"));
}

test "expandVars: a value is not expanded again" {
    try testing.expect(win.setEnv("ZAP_TEST_A", "alpha", a));
    defer _ = win.setEnv("ZAP_TEST_A", null, a);
    try testing.expect(win.setEnv("ZAP_TEST_B", "%ZAP_TEST_A%", a));
    defer _ = win.setEnv("ZAP_TEST_B", null, a);
    try testing.expect(win.setEnv("ZAP_TEST_C", "50%", a));
    defer _ = win.setEnv("ZAP_TEST_C", null, a);

    try testing.expectEqualStrings("%ZAP_TEST_A%", expandVars("%ZAP_TEST_B%"));
    // nor does a % in a value pair up with one that follows it
    try testing.expectEqualStrings("50%ZAP_TEST_A%", expandVars("%ZAP_TEST_C%ZAP_TEST_A%"));
}

test "expandVars: a stray % before a variable does not hide it" {
    // BUG: in "50% off %ZAP_TEST_A%" the first % pairs with the second, the
    // "name" ` off ` is unknown and stays literal, and the scan resumes after
    // the second % - so the real variable is left unexpanded ("...%ZAP_TEST_A%"
    // comes out as typed). cmd.exe expands it. Remove the skip once fixed.
    try testing.expect(win.setEnv("ZAP_TEST_A", "alpha", a));
    defer _ = win.setEnv("ZAP_TEST_A", null, a);
    try testing.expectEqualStrings("50% off alpha", expandVars("50% off %ZAP_TEST_A%"));
}

// --- hasExeExt

test "hasExeExt: the four runnable extensions, in any case" {
    for ([_][]const u8{ "a.com", "a.exe", "a.bat", "a.cmd", "A.EXE", "a.Cmd", "a.bAt", "A.COM" }) |name| {
        try testing.expect(hasExeExt(name));
    }
    try testing.expect(hasExeExt("C:\\Program Files\\tool\\run.exe"));
    try testing.expect(hasExeExt("archive.tar.exe"));
    try testing.expect(hasExeExt(".cmd"));
}

test "hasExeExt: anything else is not runnable by itself" {
    for ([_][]const u8{ "", "a", "a.", "a.txt", "a.ps1", "a.sh", "a.ex", "a.exe2", "a.exe.txt", "exe", "aexe", "a.exe ", "a.msi" }) |name| {
        try testing.expect(!hasExeExt(name));
    }
    // only the last dot counts, even one in a folder name
    try testing.expect(!hasExeExt("C:\\tools.exe\\run"));
    try testing.expect(!hasExeExt(".\\run"));
}

// --- PATH

test "splitPath: folders are separated by ';' and end in a backslash" {
    try expectStrings(&.{"C:\\a\\"}, splitPath("C:\\a").slice());
    try expectStrings(&.{ "C:\\a\\", "C:\\b c\\", "D:\\" }, splitPath("C:\\a;C:\\b c;D:\\").slice());
    // one that already ends in a backslash is kept as it is
    try expectStrings(&.{ "C:\\a\\", "C:\\b\\" }, splitPath("C:\\a\\;C:\\b\\").slice());
    // relative entries are legal and stay relative
    try expectStrings(&.{ ".\\", "bin\\" }, splitPath(".;bin").slice());
    // order is the search order: nothing is sorted or deduplicated
    try expectStrings(&.{ "C:\\z\\", "C:\\a\\", "C:\\z\\" }, splitPath("C:\\z;C:\\a;C:\\z").slice());
}

test "splitPath: empty entries are dropped" {
    try expectStrings(&.{}, splitPath("").slice());
    try expectStrings(&.{}, splitPath(";").slice());
    try expectStrings(&.{}, splitPath(";;;").slice());
    try expectStrings(&.{ "C:\\a\\", "C:\\b\\" }, splitPath(";C:\\a;;C:\\b;").slice());
    try expectStrings(&.{"C:\\a\\"}, splitPath("C:\\a;").slice());
}

test "splitPath: quotes around an entry are removed" {
    try expectStrings(&.{ "C:\\Program Files\\x\\", "C:\\b\\" }, splitPath("\"C:\\Program Files\\x\";C:\\b").slice());
    try expectStrings(&.{"C:\\Program Files\\x\\"}, splitPath("\"C:\\Program Files\\x\\\"").slice());
    try expectStrings(&.{"C:\\a\\"}, splitPath("\"\";\";C:\\a").slice());
}

// PATH is read once, so a test that needs its own has to drop what was read;
// restorePath does the same again so that later tests see the real one
fn usePath(value: ?[]const u8) ?[]u8 {
    const old = win.envVar("PATH", a);
    _ = win.setEnv("PATH", value, a);
    pathDirsDone = false;
    pathDirsCache.len = 0;
    return old;
}

fn restorePath(old: ?[]u8) void {
    _ = usePath(old);
}

test "pathDirs: PATH is read on first use and remembered" {
    const old = usePath("C:\\zap-test-one;\"C:\\zap test two\\\"");
    defer restorePath(old);

    try expectStrings(&.{ "C:\\zap-test-one\\", "C:\\zap test two\\" }, pathDirs());
    // a later change is not seen: the highlighter asks on every keystroke
    try testing.expect(win.setEnv("PATH", "C:\\zap-test-three", a));
    try expectStrings(&.{ "C:\\zap-test-one\\", "C:\\zap test two\\" }, pathDirs());
}

test "pathDirs: no PATH at all means no folders" {
    const old = usePath(null);
    defer restorePath(old);

    try testing.expectEqual(@as(usize, 0), pathDirs().len);
    try testing.expectEqual(@as(usize, 0), pathDirs().len);
}

// --- resolveCommand and its cache
//
// These run everywhere: they only use names that exist on no machine, so the
// real file system answers like the stand-in does.

fn clearResolveCache() void {
    for (resolveCache.slice()) |p| a.free(p.name);
    resolveCache.len = 0;
}

fn seedResolveCache(name: []const u8, path: []const u8, isPath: bool) void {
    resolveCache.append(.{ .name = a.dupe(u8, name) catch unreachable, .path = path, .isPath = isPath });
}

fn expectCacheEntry(i: usize, name: []const u8, path: []const u8, isPath: bool) !void {
    try testing.expect(i < resolveCache.len);
    const p = resolveCache.slice()[i];
    try testing.expectEqualStrings(name, p.name);
    try testing.expectEqualStrings(path, p.path);
    try testing.expectEqual(isPath, p.isPath);
}

test "resolveCommand: an unknown command is \"\", and the miss is cached" {
    const old = usePath("C:\\zap-test-no-such-folder");
    defer restorePath(old);
    clearResolveCache();
    defer clearResolveCache();

    try testing.expectEqualStrings("", resolveCommand("zap-test-no-such-command"));
    try testing.expectEqual(@as(usize, 1), resolveCache.len);
    try expectCacheEntry(0, "zap-test-no-such-command", "", false);

    // asked again, in any case: answered from the cache, nothing added
    try testing.expectEqualStrings("", resolveCommand("zap-test-no-such-command"));
    try testing.expectEqualStrings("", resolveCommand("ZAP-Test-No-Such-Command"));
    try testing.expectEqual(@as(usize, 1), resolveCache.len);

    // another name is another entry
    try testing.expectEqualStrings("", resolveCommand("zap-test-no-such-command.exe"));
    try testing.expectEqual(@as(usize, 2), resolveCache.len);
    try expectCacheEntry(1, "zap-test-no-such-command.exe", "", false);
}

test "resolveCommand: an unknown command with an empty PATH" {
    const old = usePath(null);
    defer restorePath(old);
    clearResolveCache();
    defer clearResolveCache();

    try testing.expectEqualStrings("", resolveCommand("zap-test-no-such-command"));
    try expectCacheEntry(0, "zap-test-no-such-command", "", false);
}

test "resolveCommand: names with a folder or a drive are marked as path-like" {
    // the plain names below are searched on PATH: not the real one, where a
    // `z.cmd` or the like may well exist
    const old = usePath("C:\\zap-test-no-such-folder");
    defer restorePath(old);
    clearResolveCache();
    defer clearResolveCache();

    const pathLike = [_][]const u8{
        "zap-test-none\\tool",
        "zap-test-none/tool",
        ".\\zap-test-none",
        "..\\zap-test-none.exe",
        "C:\\zap-test-none\\tool.exe",
        "C:zap-test-none",
        "\\zap-test-none",
    };
    for (pathLike, 0..) |name, i| {
        try testing.expectEqualStrings("", resolveCommand(name));
        try expectCacheEntry(i, name, "", true);
    }
    clearResolveCache();

    // too short to be "X:name", and a colon elsewhere means nothing
    const plain = [_][]const u8{ "zap-test-none", "zap-test-none.cmd", "c:", "zz:zap-test-none", "z" };
    for (plain, 0..) |name, i| {
        try testing.expectEqualStrings("", resolveCommand(name));
        try expectCacheEntry(i, name, "", false);
    }
}

test "resolveCommand: a cached hit whose file is gone is looked up again" {
    const old = usePath("C:\\zap-test-no-such-folder");
    defer restorePath(old);
    clearResolveCache();
    defer clearResolveCache();

    seedResolveCache("other", "", false);
    seedResolveCache("zap-test-tool", "C:\\zap-test-no-such-folder\\zap-test-tool.exe", false);
    seedResolveCache("last", "", false);

    try testing.expectEqualStrings("", resolveCommand("ZAP-TEST-TOOL"));
    // the stale entry made way for the fresh answer; the others are still there
    try testing.expectEqual(@as(usize, 3), resolveCache.len);
    var hits: usize = 0;
    for (resolveCache.slice()) |p| {
        try testing.expectEqualStrings("", p.path);
        if (std.ascii.eqlIgnoreCase(p.name, "zap-test-tool")) hits += 1;
    }
    try testing.expectEqual(@as(usize, 1), hits);
    try testing.expectEqualStrings("", resolveCommand("other"));
    try testing.expectEqualStrings("", resolveCommand("last"));
    try testing.expectEqual(@as(usize, 3), resolveCache.len);
}

test "resolveCommand: a path-like hit is trusted until the next line" {
    clearResolveCache();
    defer clearResolveCache();

    // not checked against the disk: forgetStale drops it before a line runs
    seedResolveCache(".\\zap-test-tool", ".\\zap-test-tool.exe", true);
    try testing.expectEqualStrings(".\\zap-test-tool.exe", resolveCommand(".\\zap-test-tool"));
    try testing.expectEqualStrings(".\\zap-test-tool.exe", resolveCommand(".\\ZAP-TEST-TOOL"));
    try testing.expectEqual(@as(usize, 1), resolveCache.len);

    forgetStale();
    try testing.expectEqual(@as(usize, 0), resolveCache.len);
    try testing.expectEqualStrings("", resolveCommand(".\\zap-test-tool"));
    try expectCacheEntry(0, ".\\zap-test-tool", "", true);
}

test "forgetStale: misses and path-like names go, hits found on PATH stay" {
    clearResolveCache();
    defer clearResolveCache();

    forgetStale(); // nothing cached: nothing to do
    try testing.expectEqual(@as(usize, 0), resolveCache.len);

    seedResolveCache("miss1", "", false);
    seedResolveCache("git", "C:\\bin\\git.exe", false);
    seedResolveCache(".\\build", ".\\build.cmd", true);
    seedResolveCache(".\\nope", "", true);
    seedResolveCache("code", "C:\\vs\\code.cmd", false);
    seedResolveCache("miss2", "", false);

    forgetStale();
    try testing.expectEqual(@as(usize, 2), resolveCache.len);
    try expectCacheEntry(0, "git", "C:\\bin\\git.exe", false);
    try expectCacheEntry(1, "code", "C:\\vs\\code.cmd", false);

    forgetStale(); // and again: the hits are not worn away
    try testing.expectEqual(@as(usize, 2), resolveCache.len);

    clearResolveCache();
    seedResolveCache("miss", "", false);
    forgetStale();
    try testing.expectEqual(@as(usize, 0), resolveCache.len);
}

test "forgetStale: a miss is looked up again afterwards" {
    const old = usePath("C:\\zap-test-no-such-folder");
    defer restorePath(old);
    clearResolveCache();
    defer clearResolveCache();

    try testing.expectEqualStrings("", resolveCommand("zap-test-no-such-command"));
    try testing.expectEqual(@as(usize, 1), resolveCache.len);
    forgetStale();
    try testing.expectEqual(@as(usize, 0), resolveCache.len);
    try testing.expectEqualStrings("", resolveCommand("zap-test-no-such-command"));
    try testing.expectEqual(@as(usize, 1), resolveCache.len);
}

// --- resolveCommand against real files (Windows only)

const join = testing_helpers.join;

test "resolveCommand: per folder, .com .exe .bat .cmd in that order, then no extension" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("exec-ext");
    defer testing_helpers.removeTree(dir);
    for ([_][]const u8{ "all.cmd", "all.bat", "all.exe", "all.com", "all", "three.cmd", "three.bat", "three.exe", "two.cmd", "two.bat", "one.cmd", "one", "bare", "solo.exe", "doc.txt" }) |name| {
        testing_helpers.writeFile(join(dir, name), "");
    }
    const old = usePath(dir);
    defer restorePath(old);
    clearResolveCache();
    defer clearResolveCache();

    try testing.expectEqualStrings(join(dir, "all.com"), resolveCommand("all"));
    try testing.expectEqualStrings(join(dir, "three.exe"), resolveCommand("three"));
    try testing.expectEqualStrings(join(dir, "two.bat"), resolveCommand("two"));
    // `code` next to `code.cmd`: the runnable one, not the sh script
    try testing.expectEqualStrings(join(dir, "one.cmd"), resolveCommand("one"));
    // an extensionless file is the last resort
    try testing.expectEqualStrings(join(dir, "bare"), resolveCommand("bare"));
    // a name typed with its extension is found as the file itself
    try testing.expectEqualStrings(join(dir, "all.cmd"), resolveCommand("all.cmd"));
    try testing.expectEqualStrings(join(dir, "doc.txt"), resolveCommand("doc.txt"));
    // the answer is spelled as typed...
    try testing.expectEqualStrings(join(dir, "SOLO.exe"), resolveCommand("SOLO"));
    // ...the first time: after that the cache answers, whatever the case
    try testing.expectEqualStrings(join(dir, "SOLO.exe"), resolveCommand("solo"));
    try testing.expectEqualStrings(join(dir, "three.exe"), resolveCommand("THREE"));
    try testing.expectEqualStrings("", resolveCommand("doc"));
    try testing.expectEqualStrings("", resolveCommand("zap-test-none"));
}

test "resolveCommand: PATH order, but a runnable file anywhere beats an extensionless one" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const first = testing_helpers.tempDir("exec-path1");
    defer testing_helpers.removeTree(first);
    const second = testing_helpers.tempDir("exec-path2");
    defer testing_helpers.removeTree(second);
    testing_helpers.writeFile(join(first, "both.cmd"), "");
    testing_helpers.writeFile(join(second, "both.exe"), "");
    testing_helpers.writeFile(join(second, "late.exe"), "");
    testing_helpers.writeFile(join(first, "script"), "");
    testing_helpers.writeFile(join(second, "script.cmd"), "");
    testing_helpers.writeFile(join(first, "plain"), "");
    testing_helpers.writeFile(join(second, "plain"), "");

    // one entry quoted and one with a trailing backslash, as installers write them
    const path = std.fmt.allocPrint(a, "\"{s}\";{s}\\", .{ first, second }) catch unreachable;
    const old = usePath(path);
    defer restorePath(old);
    clearResolveCache();
    defer clearResolveCache();

    try testing.expectEqualStrings(join(first, "both.cmd"), resolveCommand("both"));
    try testing.expectEqualStrings(join(second, "late.exe"), resolveCommand("late"));
    try testing.expectEqualStrings(join(second, "script.cmd"), resolveCommand("script"));
    try testing.expectEqualStrings(join(first, "plain"), resolveCommand("plain"));
}

test "resolveCommand: a name with a folder is looked up there, not on PATH" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("exec-pathlike");
    defer testing_helpers.removeTree(dir);
    const onPath = testing_helpers.tempDir("exec-pathlike-path");
    defer testing_helpers.removeTree(onPath);
    for ([_][]const u8{ "tool.cmd", "tool.exe", "tool", "bare", "only.bat", "doc.txt" }) |name| {
        testing_helpers.writeFile(join(dir, name), "");
    }
    testing_helpers.writeFile(join(onPath, "elsewhere.exe"), "");
    const old = usePath(onPath);
    defer restorePath(old);
    clearResolveCache();
    defer clearResolveCache();

    // a runnable extension is tried before the bare file
    try testing.expectEqualStrings(join(dir, "tool.exe"), resolveCommand(join(dir, "tool")));
    try testing.expectEqualStrings(join(dir, "only.bat"), resolveCommand(join(dir, "only")));
    try testing.expectEqualStrings(join(dir, "bare"), resolveCommand(join(dir, "bare")));
    // typed in full: exactly that file
    try testing.expectEqualStrings(join(dir, "tool.cmd"), resolveCommand(join(dir, "tool.cmd")));
    try testing.expectEqualStrings(join(dir, "doc.txt"), resolveCommand(join(dir, "doc.txt")));
    try testing.expectEqualStrings("", resolveCommand(join(dir, "tool.com")));
    try testing.expectEqualStrings("", resolveCommand(join(dir, "missing")));
    // PATH plays no part
    try testing.expectEqualStrings("", resolveCommand(join(dir, "elsewhere")));
    try testing.expectEqualStrings("", resolveCommand(".\\elsewhere"));
    for (resolveCache.slice()) |p| try testing.expect(p.isPath);

    // forward slashes work too
    const fwd = common.concat(&.{ dir, "/tool" });
    try testing.expectEqualStrings(common.concat(&.{ fwd, ".exe" }), resolveCommand(fwd));

    // the cache keeps its own copy of a name that was its own answer: the
    // caller's buffer (the line being edited) changes under it
    clearResolveCache();
    const typed = join(dir, "tool.cmd");
    const buf = a.dupe(u8, typed) catch unreachable;
    try testing.expectEqualStrings(typed, resolveCommand(buf));
    @memset(buf, 'x');
    try testing.expectEqualStrings(typed, resolveCommand(typed));
    try expectCacheEntry(0, typed, typed, true);
}

test "resolveCommand: a relative name follows the current folder from one line to the next" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const here = testing_helpers.tempDir("exec-rel-here");
    defer testing_helpers.removeTree(here);
    const there = testing_helpers.tempDir("exec-rel-there");
    defer testing_helpers.removeTree(there);
    testing_helpers.writeFile(join(here, "tool.exe"), "");
    testing_helpers.writeFile(join(there, "other.cmd"), "");
    clearResolveCache();
    defer clearResolveCache();
    const cwd = win.currentDir(a);
    defer _ = win.setCurrentDir(cwd, a); // also lets the temp folders be removed

    try testing.expect(win.setCurrentDir(here, a));
    try testing.expectEqualStrings(".\\tool.exe", resolveCommand(".\\tool"));
    try testing.expectEqualStrings("", resolveCommand(".\\other"));

    try testing.expect(win.setCurrentDir(there, a));
    // within a line (the highlighter) the old answers are still served...
    try testing.expectEqualStrings(".\\tool.exe", resolveCommand(".\\tool"));
    try testing.expectEqualStrings("", resolveCommand(".\\other"));
    // ...and running a line starts by forgetting them
    forgetStale();
    try testing.expectEqualStrings("", resolveCommand(".\\tool"));
    try testing.expectEqualStrings(".\\other.cmd", resolveCommand(".\\other"));
}

test "resolveCommand: a hit whose file was deleted is looked up again at once" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const first = testing_helpers.tempDir("exec-gone1");
    defer testing_helpers.removeTree(first);
    const second = testing_helpers.tempDir("exec-gone2");
    defer testing_helpers.removeTree(second);
    testing_helpers.writeFile(join(first, "gone.exe"), "");
    testing_helpers.writeFile(join(first, "moved.cmd"), "");
    testing_helpers.writeFile(join(second, "moved.exe"), "");
    const old = usePath(common.concat(&.{ first, ";", second }));
    defer restorePath(old);
    clearResolveCache();
    defer clearResolveCache();

    try testing.expectEqualStrings(join(first, "gone.exe"), resolveCommand("gone"));
    try testing.expectEqualStrings(join(first, "moved.cmd"), resolveCommand("moved"));
    try testing.expectEqual(@as(usize, 2), resolveCache.len);

    // a hit survives forgetStale while its file is there
    forgetStale();
    try testing.expectEqual(@as(usize, 2), resolveCache.len);
    try testing.expectEqualStrings(join(first, "gone.exe"), resolveCommand("gone"));

    testing_helpers.removeFile(join(first, "gone.exe"));
    testing_helpers.removeFile(join(first, "moved.cmd"));
    // no forgetStale needed: the highlighter must not show a dead command as known
    try testing.expectEqualStrings("", resolveCommand("gone"));
    try testing.expectEqualStrings(join(second, "moved.exe"), resolveCommand("moved"));
    try testing.expectEqual(@as(usize, 2), resolveCache.len);
}

test "resolveCommand: a miss is tried again only after forgetStale" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("exec-miss");
    defer testing_helpers.removeTree(dir);
    const old = usePath(dir);
    defer restorePath(old);
    clearResolveCache();
    defer clearResolveCache();

    try testing.expectEqualStrings("", resolveCommand("fresh"));
    testing_helpers.writeFile(join(dir, "fresh.exe"), "");
    // the miss is still cached: no disk probe per keystroke
    try testing.expectEqualStrings("", resolveCommand("fresh"));
    forgetStale();
    try testing.expectEqualStrings(join(dir, "fresh.exe"), resolveCommand("fresh"));
    try testing.expectEqual(@as(usize, 1), resolveCache.len);
}

// --- runStages (Windows only: real processes, pipes and files)
//
// The external program is always cmd.exe, written "%ComSpec%" so that it is
// found by its full path whatever PATH holds. Its output always goes to a
// file or a pipe, never to the test runner's own stdout. What zap reports on
// stderr ("zap: command not found: ...") shows up in the test log; that is
// expected.

fn runLine(line: []const u8, sink: Sink) i32 {
    var pr = parseLine(line);
    return runStages(&pr, sink);
}

fn fmtLine(comptime fmt: []const u8, args: anytype) []u8 {
    return std.fmt.allocPrint(a, fmt, args) catch unreachable;
}

fn expectFile(want: []const u8, path: []const u8) !void {
    const got = win.readFileAlloc(path, a) orelse return error.TestFileMissing;
    try testing.expectEqualStrings(want, got);
}

// The same, not telling CRLF from LF: what a program writes for a line that
// came in with a bare LF is its own business.
fn expectFileLines(want: []const u8, path: []const u8) !void {
    const got = win.readFileAlloc(path, a) orelse return error.TestFileMissing;
    var text = List(u8){};
    for (got) |c| {
        if (c != '\r') text.append(c);
    }
    try testing.expectEqualStrings(want, text.slice());
}

test "runStages: a line that did not parse is reported, exit code 2" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    var cap = testing_helpers.Capture.start();
    defer cap.discard();
    try testing.expectEqual(@as(i32, 2), runLine("echo \"oops", cap.sink()));
    try testing.expectEqual(@as(i32, 2), runLine("| echo hi", cap.sink()));
    try testing.expectEqual(@as(i32, 2), runLine("echo hi >", cap.sink()));
    try testing.expectEqualStrings("", cap.finish()); // nothing ran
}

test "runStages: an empty line does nothing, exit code 0" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    var cap = testing_helpers.Capture.start();
    defer cap.discard();
    try testing.expectEqual(@as(i32, 0), runLine("", cap.sink()));
    try testing.expectEqual(@as(i32, 0), runLine("   ", cap.sink()));
    try testing.expectEqualStrings("", cap.finish());
}

test "runStages: a builtin writes to the sink it is given" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    var cap = testing_helpers.Capture.start();
    defer cap.discard();
    try testing.expectEqual(@as(i32, 0), runLine("echo one  \"two  three\"", cap.sink()));
    try testing.expectEqual(@as(i32, 0), runLine("ECHO four", cap.sink()));
    try testing.expectEqual(@as(i32, 2), runLine("ls --zap-test-no-such-option", cap.sink()));
    try testing.expectEqualStrings("one two  three\nfour\nls: unknown option: --zap-test-no-such-option\n", cap.finish());
}

test "runStages: the exit code of an external command is passed on" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    var cap = testing_helpers.Capture.start();
    defer cap.discard();
    try testing.expectEqual(@as(i32, 0), runLine("\"%ComSpec%\" /c exit 0", cap.sink()));
    try testing.expectEqual(@as(i32, 3), runLine("\"%ComSpec%\" /c exit 3", cap.sink()));
    try testing.expectEqual(@as(i32, 255), runLine("\"%ComSpec%\" /c exit 255", cap.sink()));
    try testing.expectEqual(@as(i32, -1), runLine("\"%ComSpec%\" /c exit -1", cap.sink()));
    try testing.expectEqualStrings("", cap.finish());
}

test "runStages: a batch file runs through cmd.exe and its exit code is passed on" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("exec-batch dir"); // a space: the path must be quoted for cmd
    defer testing_helpers.removeTree(dir);
    testing_helpers.writeFile(join(dir, "seven.cmd"), "@exit /b 7\r\n");
    testing_helpers.writeFile(join(dir, "say.cmd"), "@echo said %1\r\n");
    const out = join(dir, "out.txt");
    var cap = testing_helpers.Capture.start();
    defer cap.discard();

    try testing.expectEqual(@as(i32, 7), runLine(fmtLine("\"{s}\\seven.cmd\"", .{dir}), cap.sink()));
    try testing.expectEqual(@as(i32, 7), runLine(fmtLine("\"{s}\\seven\"", .{dir}), cap.sink()));
    try testing.expectEqual(@as(i32, 0), runLine(fmtLine("\"{s}\\say\" hello > \"{s}\"", .{ dir, out }), cap.sink()));
    try expectFile("said hello\r\n", out);
    try testing.expectEqualStrings("", cap.finish());
}

test "runStages: a command found on PATH runs" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("exec-onpath");
    defer testing_helpers.removeTree(dir);
    testing_helpers.writeFile(join(dir, "zap-test-five.cmd"), "@exit /b 5\r\n");
    // the real PATH stays behind it: the child cmd.exe inherits this
    const real = win.envVar("PATH", a) orelse "";
    const old = usePath(common.concat(&.{ dir, ";", real }));
    defer restorePath(old);
    clearResolveCache();
    defer clearResolveCache();
    var cap = testing_helpers.Capture.start();
    defer cap.discard();

    try testing.expectEqual(@as(i32, 5), runLine("zap-test-five", cap.sink()));
    try testing.expectEqual(@as(i32, 5), runLine("ZAP-TEST-FIVE.CMD", cap.sink()));
    try testing.expectEqualStrings("", cap.finish());
}

test "runStages: an unknown command is exit code 127" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("exec-127");
    defer testing_helpers.removeTree(dir);
    const out = join(dir, "out.txt");
    var cap = testing_helpers.Capture.start();
    defer cap.discard();

    try testing.expectEqual(@as(i32, 127), runLine("zap-test-no-such-command", cap.sink()));
    try testing.expectEqual(@as(i32, 127), runLine("zap-test-no-such-command a b", cap.sink()));
    try testing.expectEqual(@as(i32, 127), runLine(fmtLine("\"{s}\\missing.exe\"", .{dir}), cap.sink()));
    // nothing is opened for a command that cannot start
    try testing.expectEqual(@as(i32, 127), runLine(fmtLine("zap-test-no-such-command > \"{s}\"", .{out}), cap.sink()));
    try testing.expect(!win.fileExists(out, a));
    try testing.expectEqualStrings("", cap.finish());
}

test "runStages: a command that appeared since the last line is found" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("exec-appeared");
    defer testing_helpers.removeTree(dir);
    const real = win.envVar("PATH", a) orelse "";
    const old = usePath(common.concat(&.{ dir, ";", real }));
    defer restorePath(old);
    clearResolveCache();
    defer clearResolveCache();
    var cap = testing_helpers.Capture.start();
    defer cap.discard();

    try testing.expectEqual(@as(i32, 127), runLine("zap-test-new", cap.sink()));
    testing_helpers.writeFile(join(dir, "zap-test-new.cmd"), "@exit /b 9\r\n");
    try testing.expectEqual(@as(i32, 9), runLine("zap-test-new", cap.sink()));
    testing_helpers.removeFile(join(dir, "zap-test-new.cmd"));
    try testing.expectEqual(@as(i32, 127), runLine("zap-test-new", cap.sink()));
    try testing.expectEqualStrings("", cap.finish());
}

test "runStages: '>' writes a builtin's output to a new or emptied file" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("exec-gt-builtin");
    defer testing_helpers.removeTree(dir);
    const out = join(dir, "out file.txt");
    var cap = testing_helpers.Capture.start();
    defer cap.discard();

    try testing.expectEqual(@as(i32, 0), runLine(fmtLine("echo first line > \"{s}\"", .{out}), cap.sink()));
    try expectFile("first line\n", out);
    try testing.expectEqual(@as(i32, 0), runLine(fmtLine("echo 2 > \"{s}\"", .{out}), cap.sink()));
    try expectFile("2\n", out);
    // the builtin's own exit code, and its message, go where its output goes
    try testing.expectEqual(@as(i32, 2), runLine(fmtLine("ls --zap-test-bad > \"{s}\"", .{out}), cap.sink()));
    try expectFile("ls: unknown option: --zap-test-bad\n", out);
    try testing.expectEqualStrings("", cap.finish()); // nothing leaked to the sink
}

test "runStages: '>>' adds a builtin's output to the end of a file" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("exec-gtgt-builtin");
    defer testing_helpers.removeTree(dir);
    const out = join(dir, "out.txt");
    var cap = testing_helpers.Capture.start();
    defer cap.discard();

    // the file need not exist
    try testing.expectEqual(@as(i32, 0), runLine(fmtLine("echo one >> \"{s}\"", .{out}), cap.sink()));
    try expectFile("one\n", out);
    try testing.expectEqual(@as(i32, 0), runLine(fmtLine("echo two >> \"{s}\"", .{out}), cap.sink()));
    try testing.expectEqual(@as(i32, 0), runLine(fmtLine("echo three>>\"{s}\"", .{out}), cap.sink()));
    try expectFile("one\ntwo\nthree\n", out);
    try testing.expectEqualStrings("", cap.finish());
}

test "runStages: '>' and '>>' with an external command" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("exec-gt-external");
    defer testing_helpers.removeTree(dir);
    const out = join(dir, "out.txt");
    var cap = testing_helpers.Capture.start();
    defer cap.discard();

    try testing.expectEqual(@as(i32, 0), runLine(fmtLine("\"%ComSpec%\" /c echo hello > \"{s}\"", .{out}), cap.sink()));
    try expectFile("hello\r\n", out);
    try testing.expectEqual(@as(i32, 0), runLine(fmtLine("\"%ComSpec%\" /c echo again > \"{s}\"", .{out}), cap.sink()));
    try expectFile("again\r\n", out);
    try testing.expectEqual(@as(i32, 0), runLine(fmtLine("\"%ComSpec%\" /c echo more >> \"{s}\"", .{out}), cap.sink()));
    try expectFile("again\r\nmore\r\n", out);
    // builtins and programs can share a file
    try testing.expectEqual(@as(i32, 0), runLine(fmtLine("echo end >> \"{s}\"", .{out}), cap.sink()));
    try expectFile("again\r\nmore\r\nend\n", out);
    // the exit code is still the program's
    try testing.expectEqual(@as(i32, 4), runLine(fmtLine("\"%ComSpec%\" /c exit 4 > \"{s}\"", .{out}), cap.sink()));
    try expectFile("", out);
    try testing.expectEqualStrings("", cap.finish());
}

test "runStages: '<' feeds a file to an external command" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("exec-lt");
    defer testing_helpers.removeTree(dir);
    const in = join(dir, "in file.txt");
    const out = join(dir, "out.txt");
    testing_helpers.writeFile(in, "xa\r\nb\r\nxc\r\n");
    var cap = testing_helpers.Capture.start();
    defer cap.discard();

    try testing.expectEqual(@as(i32, 0), runLine(fmtLine("\"%ComSpec%\" /c findstr x < \"{s}\" > \"{s}\"", .{ in, out }), cap.sink()));
    try expectFile("xa\r\nxc\r\n", out);
    // written the other way round, and appending
    try testing.expectEqual(@as(i32, 0), runLine(fmtLine(">> \"{s}\" < \"{s}\" \"%ComSpec%\" /c findstr b", .{ out, in }), cap.sink()));
    try expectFile("xa\r\nxc\r\nb\r\n", out);
    // findstr's "nothing matched"
    try testing.expectEqual(@as(i32, 1), runLine(fmtLine("\"%ComSpec%\" /c findstr q < \"{s}\" > \"{s}\"", .{ in, out }), cap.sink()));
    try expectFile("", out);
    // the input file is only read
    try expectFile("xa\r\nb\r\nxc\r\n", in);
    try testing.expectEqualStrings("", cap.finish());
}

test "runStages: a '<' that cannot be opened is exit code 1 and leaves the '>' file alone" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("exec-lt-missing");
    defer testing_helpers.removeTree(dir);
    const missing = join(dir, "missing.txt");
    const out = join(dir, "out.txt");
    var cap = testing_helpers.Capture.start();
    defer cap.discard();

    // not created...
    try testing.expectEqual(@as(i32, 1), runLine(fmtLine("\"%ComSpec%\" /c findstr x < \"{s}\" > \"{s}\"", .{ missing, out }), cap.sink()));
    try testing.expect(!win.fileExists(out, a));
    try testing.expectEqual(@as(i32, 1), runLine(fmtLine("\"%ComSpec%\" /c findstr x > \"{s}\" < \"{s}\"", .{ out, missing }), cap.sink()));
    try testing.expect(!win.fileExists(out, a));
    // ...and not emptied
    testing_helpers.writeFile(out, "keep me\n");
    try testing.expectEqual(@as(i32, 1), runLine(fmtLine("\"%ComSpec%\" /c findstr x < \"{s}\" > \"{s}\"", .{ missing, out }), cap.sink()));
    try expectFile("keep me\n", out);
    try testing.expectEqual(@as(i32, 1), runLine(fmtLine("\"%ComSpec%\" /c findstr x < \"{s}\" >> \"{s}\"", .{ missing, out }), cap.sink()));
    try expectFile("keep me\n", out);
    try testing.expectEqualStrings("", cap.finish());
}

test "runStages: '<' on a builtin is refused, exit code 2, and the '>' file is left alone" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("exec-lt-builtin");
    defer testing_helpers.removeTree(dir);
    const in = join(dir, "in.txt");
    const out = join(dir, "out.txt");
    testing_helpers.writeFile(in, "data\n");
    var cap = testing_helpers.Capture.start();
    defer cap.discard();

    try testing.expectEqual(@as(i32, 2), runLine(fmtLine("echo hi < \"{s}\"", .{in}), cap.sink()));
    try testing.expectEqual(@as(i32, 2), runLine(fmtLine("echo hi < \"{s}\" > \"{s}\"", .{ in, out }), cap.sink()));
    try testing.expect(!win.fileExists(out, a));
    testing_helpers.writeFile(out, "keep me\n");
    try testing.expectEqual(@as(i32, 2), runLine(fmtLine("echo hi < \"{s}\" > \"{s}\"", .{ in, out }), cap.sink()));
    try expectFile("keep me\n", out);
    try testing.expectEqualStrings("", cap.finish()); // the builtin did not run
}

test "runStages: a '>' file that cannot be opened is exit code 1 and nothing runs" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("exec-gt-bad");
    defer testing_helpers.removeTree(dir);
    const marker = join(dir, "marker.txt");
    var cap = testing_helpers.Capture.start();
    defer cap.discard();

    // a folder cannot be written as a file
    try testing.expectEqual(@as(i32, 1), runLine(fmtLine("echo hi > \"{s}\"", .{dir}), cap.sink()));
    try testing.expectEqual(@as(i32, 1), runLine(fmtLine("echo hi >> \"{s}\\no such folder\\out.txt\"", .{dir}), cap.sink()));
    testing_helpers.writeFile(join(dir, "mark.cmd"), fmtLine("@echo ran> \"{s}\"\r\n", .{marker}));
    try testing.expectEqual(@as(i32, 1), runLine(fmtLine("\"{s}\\mark.cmd\" > \"{s}\"", .{ dir, dir }), cap.sink()));
    try testing.expect(!win.fileExists(marker, a));
    try testing.expectEqualStrings("", cap.finish());
}

test "runStages: programs in a pipeline" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("exec-pipe");
    defer testing_helpers.removeTree(dir);
    const in = join(dir, "in.txt");
    const out = join(dir, "out.txt");
    testing_helpers.writeFile(in, "ab\r\nbc\r\nca\r\nabc\r\n");
    var cap = testing_helpers.Capture.start();
    defer cap.discard();

    try testing.expectEqual(@as(i32, 0), runLine(fmtLine("\"%ComSpec%\" /c echo xyz | \"%ComSpec%\" /c findstr y > \"{s}\"", .{out}), cap.sink()));
    try expectFileLines("xyz\n", out);
    // three stages, '<' on the first and '>' on the last
    try testing.expectEqual(@as(i32, 0), runLine(fmtLine("\"%ComSpec%\" /c findstr a < \"{s}\" | \"%ComSpec%\" /c findstr b | \"%ComSpec%\" /c findstr c > \"{s}\"", .{ in, out }), cap.sink()));
    try expectFileLines("abc\n", out);
    try testing.expectEqualStrings("", cap.finish());
}

test "runStages: a builtin as the first stage of a pipeline" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("exec-pipe-first");
    defer testing_helpers.removeTree(dir);
    const out = join(dir, "out.txt");
    var cap = testing_helpers.Capture.start();
    defer cap.discard();

    try testing.expectEqual(@as(i32, 0), runLine(fmtLine("echo xa | \"%ComSpec%\" /c findstr x > \"{s}\"", .{out}), cap.sink()));
    try expectFileLines("xa\n", out);
    // help is the longest builtin output; it is written from a thread of its own
    try testing.expectEqual(@as(i32, 0), runLine(fmtLine("help | \"%ComSpec%\" /c findstr vars: > \"{s}\"", .{out}), cap.sink()));
    try expectFileLines("vars: %NAME% expands from the environment\n", out);
    try testing.expectEqualStrings("", cap.finish()); // the pipe got it, not the sink
}

test "runStages: a builtin as a middle or last stage of a pipeline" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("exec-pipe-later");
    defer testing_helpers.removeTree(dir);
    const out = join(dir, "out.txt");
    var cap = testing_helpers.Capture.start();
    defer cap.discard();

    // builtins read nothing: what is piped into them is dropped
    try testing.expectEqual(@as(i32, 0), runLine(fmtLine("echo xa | echo xb | \"%ComSpec%\" /c findstr x > \"{s}\"", .{out}), cap.sink()));
    try expectFileLines("xb\n", out);
    try testing.expectEqualStrings("", cap.finish());

    cap = testing_helpers.Capture.start();
    try testing.expectEqual(@as(i32, 0), runLine("\"%ComSpec%\" /c echo dropped | echo last", cap.sink()));
    try testing.expectEqual(@as(i32, 0), runLine("echo dropped | echo too", cap.sink()));
    try testing.expectEqualStrings("last\ntoo\n", cap.finish());

    cap = testing_helpers.Capture.start();
    try testing.expectEqual(@as(i32, 0), runLine(fmtLine("\"%ComSpec%\" /c echo dropped | echo filed > \"{s}\"", .{out}), cap.sink()));
    try expectFile("filed\n", out);
    try testing.expectEqualStrings("", cap.finish());
}

test "runStages: cd in a pipeline has changed folder before the next stage starts" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("exec-pipe-cd");
    defer testing_helpers.removeTree(dir);
    const cfg = testing_helpers.tempDir("exec-pipe-cd-config");
    defer testing_helpers.removeTree(cfg);
    const out = join(dir, "out.txt");
    testing_helpers.writeFile(join(dir, "marker.txt"), "found\r\n");
    // cd records the folder in the z database: not the real one
    const cfgBefore = common.testConfigDir;
    common.testConfigDir = cfg;
    defer common.testConfigDir = cfgBefore;
    const cwd = win.currentDir(a);
    defer _ = win.setCurrentDir(cwd, a); // also lets the temp folder be removed
    var cap = testing_helpers.Capture.start();
    defer cap.discard();

    // the program finds the file by its bare name only if it starts in `dir`
    try testing.expectEqual(@as(i32, 0), runLine(fmtLine("cd \"{s}\" | \"%ComSpec%\" /c type marker.txt > \"{s}\"", .{ dir, out }), cap.sink()));
    try expectFile("found\r\n", out);
    // what cd has to say goes down the pipe like any other output
    try testing.expectEqual(@as(i32, 0), runLine(fmtLine("cd \"{s}\\no such folder\" | \"%ComSpec%\" /c findstr cd: > \"{s}\"", .{ dir, out }), cap.sink()));
    try expectFileLines(fmtLine("cd: no such directory: {s}\\no such folder\n", .{dir}), out);
    try testing.expectEqualStrings("", cap.finish());
}

test "runStages: a pipeline's exit code is its last stage's" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    var cap = testing_helpers.Capture.start();
    defer cap.discard();

    try testing.expectEqual(@as(i32, 5), runLine("\"%ComSpec%\" /c exit 0 | \"%ComSpec%\" /c exit 5", cap.sink()));
    try testing.expectEqual(@as(i32, 0), runLine("\"%ComSpec%\" /c exit 5 | \"%ComSpec%\" /c exit 0", cap.sink()));
    try testing.expectEqual(@as(i32, 6), runLine("echo hi | \"%ComSpec%\" /c exit 6", cap.sink()));
    try testing.expectEqual(@as(i32, 6), runLine("\"%ComSpec%\" /c exit 1 | \"%ComSpec%\" /c exit 2 | \"%ComSpec%\" /c exit 6", cap.sink()));
    try testing.expectEqualStrings("", cap.finish());

    // a builtin at the end: its own code, whatever came before
    cap = testing_helpers.Capture.start();
    try testing.expectEqual(@as(i32, 2), runLine("\"%ComSpec%\" /c exit 0 | ls --zap-test-bad", cap.sink()));
    try testing.expectEqual(@as(i32, 0), runLine("\"%ComSpec%\" /c exit 5 | echo fine", cap.sink()));
    try testing.expectEqualStrings("ls: unknown option: --zap-test-bad\nfine\n", cap.finish());
}

test "runStages: a stage that cannot start ends the pipeline with 127" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("exec-pipe-127");
    defer testing_helpers.removeTree(dir);
    const out = join(dir, "out.txt");
    var cap = testing_helpers.Capture.start();
    defer cap.discard();

    // later stage missing: the earlier ones have run and are waited for
    try testing.expectEqual(@as(i32, 127), runLine("echo hi | zap-test-no-such-command", cap.sink()));
    try testing.expectEqual(@as(i32, 127), runLine("\"%ComSpec%\" /c exit 0 | zap-test-no-such-command", cap.sink()));
    try testing.expectEqual(@as(i32, 127), runLine("\"%ComSpec%\" /c exit 3 | echo mid | zap-test-no-such-command", cap.sink()));
    // first stage missing: the later ones never start
    try testing.expectEqual(@as(i32, 127), runLine("zap-test-no-such-command | echo never", cap.sink()));
    try testing.expectEqual(@as(i32, 127), runLine(fmtLine("zap-test-no-such-command | \"%ComSpec%\" /c echo never > \"{s}\"", .{out}), cap.sink()));
    try testing.expect(!win.fileExists(out, a));
    try testing.expectEqualStrings("", cap.finish());
}
