// zap-zig — tokenizing, parsing, pipes/redirection, external process spawning
const std = @import("std");
const win = @import("win.zig");
const common = @import("common.zig");
const builtins = @import("builtins.zig");

const List = common.List;
const Sink = common.Sink;
const a = common.a;

const breakChars = " \t|<>'\"";

pub const Stage = struct {
    argv: List([]const u8) = .{},
    inFile: []const u8 = "",
    outFile: []const u8 = "",
    append: bool = false,
};

pub const ParseResult = struct {
    stages: List(Stage) = .{},
    ok: bool = true,
    err: []const u8 = "",
};

const TokType = enum { word, pipe, lt, gt, gtgt };
const Tok = struct { t: TokType, text: []u8 = "" };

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
        if (end == pct + 1) {
            // "%%"
            out.appendSlice(s[pos .. end + 1]);
            pos = end + 1;
            continue;
        }
        const name = s[pct + 1 .. end];
        out.appendSlice(s[pos..pct]);
        if (win.envVar(name, a)) |val| {
            out.appendSlice(val);
        } else {
            out.appendSlice(s[pct .. end + 1]); // unknown: literal
        }
        pos = end + 1;
    }
    out.appendSlice(s[pos..]);
    return out.slice();
}

pub fn parseLine(line: []const u8) ParseResult {
    var r = ParseResult{};
    var toks = List(Tok){};
    var i: usize = 0;
    while (i < line.len) {
        const c = line[i];
        if (c == ' ' or c == '\t' or c == '\r') {
            i += 1;
            continue;
        }
        if (c == '|') {
            toks.append(.{ .t = .pipe });
            i += 1;
            continue;
        }
        if (c == '<') {
            toks.append(.{ .t = .lt });
            i += 1;
            continue;
        }
        if (c == '>') {
            if (i + 1 < line.len and line[i + 1] == '>') {
                toks.append(.{ .t = .gtgt });
                i += 2;
            } else {
                toks.append(.{ .t = .gt });
                i += 1;
            }
            continue;
        }
        // accumulate a word; quotes toggle inside and are not stored
        var w = List(u8){};
        var closed = true;
        while (i < line.len) {
            const ch = line[i];
            if (ch == '"') {
                i += 1;
                while (i < line.len and line[i] != '"') {
                    if (line[i] == '\\' and i + 1 < line.len and line[i + 1] == '"') {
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
            if (ch == ' ' or ch == '\t' or ch == '\r' or ch == '|' or ch == '<' or ch == '>') break;
            w.append(ch);
            i += 1;
        }
        if (!closed) {
            r.ok = false;
            r.err = "unmatched quote";
            return r;
        }
        toks.append(.{ .t = .word, .text = expandVars(w.slice()) });
    }

    // build stages
    var cur = Stage{};
    const slice = toks.slice();
    var ti: usize = 0;
    while (ti < slice.len) : (ti += 1) {
        const tk = slice[ti];
        switch (tk.t) {
            .word => cur.argv.append(tk.text),
            .pipe => {
                if (cur.argv.len == 0) {
                    r.ok = false;
                    r.err = "unexpected '|'";
                    return r;
                }
                r.stages.append(cur);
                cur = Stage{};
            },
            .lt, .gt, .gtgt => {
                if (ti + 1 >= slice.len or slice[ti + 1].t != .word) {
                    r.ok = false;
                    r.err = "missing file after redirection";
                    return r;
                }
                if (tk.t == .lt) {
                    cur.inFile = slice[ti + 1].text;
                } else {
                    cur.outFile = slice[ti + 1].text;
                    cur.append = (tk.t == .gtgt);
                }
                ti += 1;
            },
        }
    }
    if (cur.argv.len != 0) r.stages.append(cur);
    return r;
}

// --- PATH handling -------------------------------------------------------------

const kExts = [_][]const u8{ ".com", ".exe", ".bat", ".cmd" };

fn pathDirs() []const []const u8 {
    const S = struct {
        var dirs: List([]const u8) = .{};
        var done = false;
    };
    if (!S.done) {
        S.done = true;
        const raw = win.envVar("PATH", a) orelse return &.{};
        var start: usize = 0;
        while (start <= raw.len) {
            const semi = std.mem.indexOfScalarPos(u8, raw, start, ';');
            var part: []const u8 = raw[start .. semi orelse raw.len];
            part = std.mem.trim(u8, part, "\"");
            if (part.len != 0) {
                const dir = if (part[part.len - 1] == '\\') part else common.concat(&.{ part, "\\" });
                S.dirs.append(dir);
            }
            if (semi == null) break;
            start = semi.? + 1;
        }
    }
    return S.dirs.slice();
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

pub fn resolveCommand(name: []const u8) []const u8 {
    // a name with a folder or drive in it depends on the current folder
    const isPath = std.mem.indexOfAny(u8, name, "/\\") != null or
        (name.len > 2 and name[1] == ':');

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
            }
        }
        if (found.len == 0 and win.fileExists(name, a)) found = name;
    } else {
        // per directory, runnable extensions come first (cmd.exe PATHEXT
        // semantics): VS Code's folder holds both `code` (an sh script) and
        // `code.cmd`, and the script must not shadow the runnable one
        for (pathDirs()) |dir| {
            const base = common.concat(&.{ dir, name });
            for (kExts) |e| {
                const withExt = common.concat(&.{ base, e });
                if (win.fileExists(withExt, a)) {
                    found = withExt;
                    break;
                }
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
            }
        }
    }
    // `found` may be the caller's own buffer; the cache outlives it
    if (found.len != 0 and found.ptr == name.ptr) found = a.dupe(u8, name) catch unreachable;
    resolveCache.append(.{ .name = a.dupe(u8, name) catch unreachable, .path = found, .isPath = isPath });
    return found;
}

pub fn pathCommandNames() []const []u8 {
    const S = struct {
        var names: List([]u8) = .{};
        var done = false;
    };
    if (!S.done) {
        S.done = true;
        for (pathDirs()) |dir| {
            const pattern = common.concat(&.{ dir, "*" });
            var it = win.FindIter.open(pattern, a) orelse continue;
            while (it.next()) |_| {
                const name = it.name(a);
                const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse continue;
                const ext = common.toLower(name[dot..]);
                var isExe = false;
                for (kExts) |e| {
                    if (std.mem.eql(u8, ext, e)) isExe = true;
                }
                if (!isExe) continue;
                S.names.append(a.dupe(u8, name[0..dot]) catch unreachable);
            }
            it.close();
        }
        std.mem.sort([]u8, S.names.slice(), {}, struct {
            fn less(_: void, x: []u8, y: []u8) bool {
                return std.ascii.lessThanIgnoreCase(x, y);
            }
        }.less);
        // dedupe
        var w: usize = 0;
        for (S.names.slice(), 0..) |n, i| {
            if (i == 0 or !std.ascii.eqlIgnoreCase(n, S.names.slice()[i - 1])) {
                S.names.slice()[w] = n;
                w += 1;
            }
        }
        S.names.len = w;
    }
    return S.names.slice();
}

// --- process spawning -------------------------------------------------------------

fn openReadFile(p: []const u8) win.HANDLE {
    return win.openReadEx(p, a, true) orelse win.INVALID_HANDLE_VALUE;
}

fn openWriteFile(p: []const u8, appendMode: bool) win.HANDLE {
    return win.openWriteEx(p, appendMode, a, true) orelse win.INVALID_HANDLE_VALUE;
}

pub fn runStages(pr: *ParseResult, sink: Sink) i32 {
    if (!pr.ok) {
        const errSink = Sink.fromHandle(win.stdHandle(win.STD_ERROR_HANDLE));
        errSink.print("zap: {s}\n", .{pr.err});
        return 2;
    }
    if (pr.stages.len == 0) return 0;
    forgetStale();

    const first = pr.stages.slice()[0];
    if (pr.stages.len == 1 and builtins.isBuiltin(first.argv.slice()[0])) {
        if (first.inFile.len != 0) {
            const errSink = Sink.fromHandle(win.stdHandle(win.STD_ERROR_HANDLE));
            errSink.print("zap: '<' is not supported for builtins\n", .{});
            return 2;
        }
        var out = sink;
        if (first.outFile.len != 0) {
            const h = openWriteFile(first.outFile, first.append);
            if (h == win.INVALID_HANDLE_VALUE) {
                const errSink = Sink.fromHandle(win.stdHandle(win.STD_ERROR_HANDLE));
                errSink.print("zap: cannot open {s}\n", .{first.outFile});
                return 1;
            }
            out = Sink.fromHandle(h);
        }
        const rc = builtins.runBuiltin(first.argv.slice(), out);
        if (out.h != sink.h and out.h != win.INVALID_HANDLE_VALUE) _ = win.CloseHandle(out.h);
        return rc;
    }

    var procs = List(win.HANDLE){};
    var prevRead: win.HANDLE = null;
    var rc: i32 = 0;
    var spawnedAny = false;

    for (pr.stages.slice(), 0..) |*s, i| {
        const argv = s.argv.slice();
        const exe = resolveCommand(argv[0]);
        if (exe.len == 0) {
            const errSink = Sink.fromHandle(win.stdHandle(win.STD_ERROR_HANDLE));
            errSink.print("zap: command not found: {s}\n", .{argv[0]});
            if (prevRead != null) _ = win.CloseHandle(prevRead);
            rc = 127;
            break;
        }

        var hIn: win.HANDLE = undefined;
        if (i == 0) {
            hIn = if (s.inFile.len != 0) openReadFile(s.inFile) else win.stdHandle(win.STD_INPUT_HANDLE);
        } else {
            hIn = prevRead;
        }
        var nextRead: win.HANDLE = null;
        var nextWrite: win.HANDLE = null;
        var hOut: win.HANDLE = undefined;
        if (i + 1 < pr.stages.len) {
            // not inheritable: win.spawn marks just the ends a child is given.
            // A writer that also inherited the read end of its own pipe would
            // never see the pipe break when its reader exits, and would hang.
            if (win.CreatePipe(&nextRead, &nextWrite, null, 0) == 0) {
                const errSink = Sink.fromHandle(win.stdHandle(win.STD_ERROR_HANDLE));
                errSink.print("zap: pipe creation failed\n", .{});
                if (i > 0 and prevRead != null) _ = win.CloseHandle(prevRead);
                rc = 127;
                break;
            }
            hOut = nextWrite;
        } else {
            hOut = if (s.outFile.len != 0) openWriteFile(s.outFile, s.append) else win.stdHandle(win.STD_OUTPUT_HANDLE);
        }

        if (hIn == win.INVALID_HANDLE_VALUE) {
            const errSink = Sink.fromHandle(win.stdHandle(win.STD_ERROR_HANDLE));
            errSink.print("zap: cannot open {s}\n", .{s.inFile});
            if (nextWrite != null) _ = win.CloseHandle(nextWrite);
            if (nextRead != null) _ = win.CloseHandle(nextRead);
            rc = 1;
            break;
        }
        if (hOut == win.INVALID_HANDLE_VALUE) {
            const errSink = Sink.fromHandle(win.stdHandle(win.STD_ERROR_HANDLE));
            errSink.print("zap: cannot open {s}\n", .{s.outFile});
            if (i > 0 or s.inFile.len != 0) {
                if (hIn != null) _ = win.CloseHandle(hIn);
            }
            if (nextRead != null) _ = win.CloseHandle(nextRead);
            rc = 1;
            break;
        }

        const spawned = win.spawn(exe, argv, hIn, hOut, win.stdHandle(win.STD_ERROR_HANDLE), a);

        const closeIn = (i > 0) or (s.inFile.len != 0 and i == 0);
        const closeOut = (i + 1 < pr.stages.len) or (s.outFile.len != 0);
        if (closeIn and hIn != null) _ = win.CloseHandle(hIn);
        // (covers nextWrite, which is hOut whenever there is a next stage)
        if (closeOut and hOut != null) _ = win.CloseHandle(hOut);

        if (spawned == null) {
            const errSink = Sink.fromHandle(win.stdHandle(win.STD_ERROR_HANDLE));
            errSink.print("zap: failed to start {s} (error {d})\n", .{ argv[0], win.GetLastError() });
            if (nextRead != null) _ = win.CloseHandle(nextRead);
            rc = 127;
            break;
        }
        _ = win.CloseHandle(spawned.?.hThread);
        procs.append(spawned.?.hProcess);
        spawnedAny = true;
        prevRead = nextRead;
    }

    if (spawnedAny) {
        for (procs.slice()) |h| _ = win.WaitForSingleObject(h, win.INFINITE);
        var code: win.DWORD = 0;
        _ = win.GetExitCodeProcess(procs.slice()[procs.len - 1], &code);
        rc = @bitCast(code);
        for (procs.slice()) |h| _ = win.CloseHandle(h);
    }
    return rc;
}

// zig's own error plumbing for spawn failures
pub fn lastError() win.DWORD {
    return win.GetLastError();
}
