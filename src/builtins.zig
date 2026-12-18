// zap-zig — builtin command implementations
const std = @import("std");
const win = @import("win.zig");
const common = @import("common.zig");
const zodb = @import("zodb.zig");

const Sink = common.Sink;

// OSC 7: tell the terminal (Berth) which folder we are in, like nu does
fn reportFolder(sink: Sink) void {
    if (!sink.isConsole) return; // only into a real terminal, never into pipes or files
    var url = List(u8){};
    url.appendSlice("file://");
    url.appendSlice(win.hostName(common.a));
    url.append('/');
    const cwd = win.currentDir(common.a);
    for (cwd) |c| {
        const u: u8 = c;
        if (c == '\\') {
            url.append('/');
        } else if (std.ascii.isAlphanumeric(u) or std.mem.indexOfScalar(u8, "/-._~!$&'()*+,;=:@", c) != null) {
            url.append(c);
        } else {
            const esc = std.fmt.allocPrint(common.a, "%{X:0>2}", .{u}) catch continue;
            url.appendSlice(esc);
            common.a.free(esc);
        }
    }
    sink.write("\x1b]7;");
    sink.write(url.slice());
    sink.write("\x1b\\");
}

var prevDir: []u8 = "";

fn doCd(argv: []const []const u8, sink: Sink) i32 {
    var target: []const u8 = common.homeDir();
    if (argv.len <= 1) {
        // target stays home
    } else if (std.mem.eql(u8, argv[1], "-")) {
        if (prevDir.len == 0) {
            sink.print("cd: no previous directory\n", .{});
            return 1;
        }
        target = prevDir;
    } else {
        target = argv[1];
    }

    const old = win.currentDir(common.a);
    if (!win.setCurrentDir(target, common.a)) {
        sink.print("cd: no such directory: {s}\n", .{target});
        return 1;
    }
    prevDir = old;
    zodb.record(win.currentDir(common.a));
    reportFolder(sink);
    return 0;
}

fn doZ(argv: []const []const u8, sink: Sink) i32 {
    if (argv.len <= 1) {
        const entries = zodb.top(10);
        if (entries.len == 0) sink.print("z: no directory history yet\n", .{});
        for (entries) |e| sink.print("{d}\t{s}\n", .{ e.count, e.path });
        return 0;
    }
    var query = List(u8){};
    for (argv[1..], 0..) |arg, i| {
        if (i > 0) query.append(' ');
        query.appendSlice(arg);
    }
    const dest = zodb.best(query.slice());
    if (dest.len == 0) {
        sink.print("z: no match: {s}\n", .{query.slice()});
        return 1;
    }
    const old = win.currentDir(common.a);
    if (!win.setCurrentDir(dest, common.a)) {
        sink.print("z: cannot enter: {s}\n", .{dest});
        // Deleted for good (its drive is there, the folder is not): drop it,
        // or it would keep winning. A drive that is merely unplugged or
        // offline keeps its entries.
        const driveThere = dest.len >= 3 and dest[1] == ':' and win.isDirectory(dest[0..3], common.a);
        if (driveThere and !win.fileExists(dest, common.a)) zodb.forget(dest);
        return 1;
    }
    prevDir = old;
    zodb.record(dest);
    reportFolder(sink);
    return 0;
}

fn exeLike(ext: []const u8) bool {
    const exts = [_][]const u8{ ".exe", ".com", ".bat", ".cmd", ".msi", ".ps1" };
    for (exts) |e| {
        if (std.mem.eql(u8, ext, e)) return true;
    }
    return false;
}

fn renderName(name: []const u8, isDir: bool, color: bool) []const u8 {
    if (!color) return common.concat(&.{ name, if (isDir) "/" else "" });
    if (isDir) return common.concat(&.{ "\x1b[1;36m", name, "/\x1b[0m" });
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return name;
    const ext = common.toLower(name[dot..]);
    if (exeLike(ext)) return common.concat(&.{ "\x1b[1;32m", name, "\x1b[0m" });
    return name;
}

fn doLs(argv: []const []const u8, sink: Sink) i32 {
    const color = sink.isConsole;
    var all = false;
    var paths = List([]const u8){};
    for (argv[1..]) |arg| {
        if (std.mem.eql(u8, arg, "-a") or std.mem.eql(u8, arg, "--all")) {
            all = true;
        } else if (arg.len > 1 and arg[0] == '-' and !win.fileExists(arg, common.a)) {
            sink.print("ls: unknown option: {s}\n", .{arg});
            return 2;
        } else {
            paths.append(arg);
        }
    }
    if (paths.len == 0) paths.append(".");

    var rc: i32 = 0;
    for (paths.slice()) |p| {
        if (paths.len > 1) sink.print("{s}:\n", .{p});
        // a wildcard lists what it matches; a plain name is a folder or a file
        // (only in the last part of the path: \\?\C:\x is not a wildcard)
        const leafAt = if (std.mem.lastIndexOfAny(u8, p, "\\/")) |sep| sep + 1 else 0;
        const leaf = p[leafAt..];
        const isGlob = std.mem.indexOfAny(u8, leaf, "*?") != null;
        // a pattern that asks for dot names gets them
        const showHidden = all or (isGlob and leaf[0] == '.');
        if (!isGlob and !win.isDirectory(p, common.a)) {
            if (win.fileExists(p, common.a)) {
                sink.print("{s}\n", .{renderName(p, false, color)});
            } else {
                sink.print("ls: no such file or directory: {s}\n", .{p});
                rc = 1;
            }
            continue;
        }
        const Row = struct { sortKey: []u8, isDir: bool, rendered: []const u8 };
        var rows = List(Row){};
        const pattern = if (isGlob) p else common.concat(&.{ p, "\\*" });
        var it = win.FindIter.open(pattern, common.a) orelse {
            if (isGlob) {
                sink.print("ls: no matches: {s}\n", .{p});
            } else {
                sink.print("ls: cannot list {s}\n", .{p});
            }
            rc = 1;
            continue;
        };
        while (it.next()) |_| {
            const name = it.name(common.a);
            if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;
            if (!showHidden and name.len > 0 and name[0] == '.') continue;
            const isDir = it.isDir();
            rows.append(.{ .sortKey = common.toLower(name), .isDir = isDir, .rendered = renderName(name, isDir, color) });
        }
        it.close();
        const S = struct {
            fn less(_: void, x: Row, y: Row) bool {
                if (x.isDir != y.isDir) return x.isDir;
                return std.mem.lessThan(u8, x.sortKey, y.sortKey);
            }
        };
        if (isGlob and rows.len == 0) {
            sink.print("ls: no matches: {s}\n", .{p});
            rc = 1;
            continue;
        }
        std.mem.sort(Row, rows.slice(), {}, S.less);
        for (rows.slice()) |r| sink.print("{s}\n", .{r.rendered});
    }
    return rc;
}

fn doHelp(sink: Sink) i32 {
    sink.write(
        \\zap (zig) — a small fast shell
        \\
        \\builtins: cd [-]  z [query]  ls [-a]  echo  pwd  clear  exit [code]  help
        \\operators: |  <  >  >>
        \\keys: Tab complete  Ctrl-R history search  Ctrl-C cancel line
        \\vars: %NAME% expands from the environment
        \\
    );
    return 0;
}

pub fn isBuiltin(name: []const u8) bool {
    const names = [_][]const u8{ "cd", "z", "ls", "echo", "pwd", "clear", "help" };
    for (names) |n| {
        if (common.ciEql(name, n)) return true;
    }
    return false;
}

// builtins that change the shell (folder, z database) rather than just print
pub fn changesState(name: []const u8) bool {
    return common.ciEql(name, "cd") or common.ciEql(name, "z");
}

pub fn builtinNames() []const []const u8 {
    return &[_][]const u8{ "cd", "z", "ls", "echo", "pwd", "clear", "exit", "help" };
}

pub fn runBuiltin(argv: []const []const u8, sink: Sink) i32 {
    const name = argv[0];
    if (common.ciEql(name, "cd")) return doCd(argv, sink);
    if (common.ciEql(name, "z")) return doZ(argv, sink);
    if (common.ciEql(name, "ls")) return doLs(argv, sink);
    if (common.ciEql(name, "echo")) {
        for (argv[1..], 0..) |arg, i| {
            if (i > 0) sink.write(" ");
            sink.write(arg);
        }
        sink.write("\n");
        return 0;
    }
    if (common.ciEql(name, "pwd")) {
        sink.print("{s}\n", .{win.currentDir(common.a)});
        return 0;
    }
    if (common.ciEql(name, "clear")) {
        sink.write("\x1b[2J\x1b[1;1H");
        return 0;
    }
    if (common.ciEql(name, "help")) return doHelp(sink);
    return 0;
}

const List = common.List;
