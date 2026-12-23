// zap-zig — builtin command implementations
const std = @import("std");
const win = @import("win.zig");
const common = @import("common.zig");
const zodb = @import("zodb.zig");
const abbr = @import("abbr.zig");

const Sink = common.Sink;

// "file://host/C:/Users/me": the folder as a URL, with every byte that is not
// plainly allowed in one written as %XX
fn folderUrl(host: []const u8, cwd: []const u8) []u8 {
    var url = List(u8){};
    url.appendSlice("file://");
    url.appendSlice(host);
    url.append('/');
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
    return url.slice();
}

// OSC 7: tell the terminal (Berth) which folder we are in, like nu does
fn reportFolder(sink: Sink) void {
    if (!sink.isConsole) return; // only into a real terminal, never into pipes or files
    sink.write("\x1b]7;");
    sink.write(folderUrl(win.hostName(common.a), win.currentDir(common.a)));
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
        const root = driveRoot(dest);
        const driveThere = root != null and win.isDirectory(root.?, common.a);
        if (driveThere and !win.fileExists(dest, common.a)) zodb.forget(dest);
        return 1;
    }
    prevDir = old;
    zodb.record(dest);
    reportFolder(sink);
    return 0;
}

// "C:\" for a path on a lettered drive, null for any other (a network share)
fn driveRoot(path: []const u8) ?[]const u8 {
    return if (path.len >= 3 and path[1] == ':') path[0..3] else null;
}

// The last part of a path when it holds a wildcard, else null. Only the last
// part counts: \\?\C:\x is not a wildcard.
fn wildcardLeaf(p: []const u8) ?[]const u8 {
    const leafAt = if (std.mem.lastIndexOfAny(u8, p, "\\/")) |sep| sep + 1 else 0;
    const leaf = p[leafAt..];
    return if (std.mem.indexOfAny(u8, leaf, "*?") != null) leaf else null;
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
        const globLeaf = wildcardLeaf(p);
        const isGlob = globLeaf != null;
        // a pattern that asks for dot names gets them
        const showHidden = all or (isGlob and globLeaf.?[0] == '.');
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

const helpText =
    \\zap (zig) — a small fast shell
    \\
    \\builtins: cd [-]  z [query]  ls [-a]  echo  pwd  clear  abbr [name text]  exit [code]  help
    \\operators: |  <  >  >>  2>  2>&1  &&  ||  ;
    \\keys: Tab complete  Ctrl-R history search  Ctrl-C cancel line
    \\vars: %NAME% expands from the environment
    \\
;

const clearScreen = "\x1b[2J\x1b[1;1H"; // erase everything, cursor to the top left

// what echo prints: its arguments with one space between them, and a newline
fn echoText(args: []const []const u8) []u8 {
    var out = List(u8){};
    for (args, 0..) |arg, i| {
        if (i > 0) out.append(' ');
        out.appendSlice(arg);
    }
    out.append('\n');
    return out.slice();
}

pub fn isBuiltin(name: []const u8) bool {
    const names = [_][]const u8{ "cd", "z", "ls", "echo", "pwd", "clear", "abbr", "help" };
    for (names) |n| {
        if (common.ciEql(name, n)) return true;
    }
    return false;
}

// builtins that change the shell (folder, z database, abbreviations) rather than just print
pub fn changesState(name: []const u8) bool {
    return common.ciEql(name, "cd") or common.ciEql(name, "z") or common.ciEql(name, "abbr");
}

pub fn builtinNames() []const []const u8 {
    return &[_][]const u8{ "cd", "z", "ls", "echo", "pwd", "clear", "abbr", "exit", "help" };
}

pub fn runBuiltin(argv: []const []const u8, sink: Sink) i32 {
    const name = argv[0];
    if (common.ciEql(name, "cd")) return doCd(argv, sink);
    if (common.ciEql(name, "z")) return doZ(argv, sink);
    if (common.ciEql(name, "ls")) return doLs(argv, sink);
    if (common.ciEql(name, "echo")) {
        sink.write(echoText(argv[1..]));
        return 0;
    }
    if (common.ciEql(name, "pwd")) {
        sink.print("{s}\n", .{win.currentDir(common.a)});
        return 0;
    }
    if (common.ciEql(name, "clear")) {
        sink.write(clearScreen);
        return 0;
    }
    if (common.ciEql(name, "abbr")) return abbr.run(argv, sink);
    if (common.ciEql(name, "help")) {
        sink.write(helpText);
        return 0;
    }
    return 0;
}

const List = common.List;

// --- tests -------------------------------------------------------------------

const testing = std.testing;
const testing_helpers = @import("testing/testing.zig");

// --- the list of builtins

test "isBuiltin: the eight commands runBuiltin handles, whatever their case" {
    const yes = [_][]const u8{ "cd", "z", "ls", "echo", "pwd", "clear", "abbr", "help", "ABBR", "CD", "Z", "Ls", "ECHO", "Pwd", "cLeAr", "HELP" };
    for (yes) |name| try testing.expect(isBuiltin(name));
}

test "isBuiltin: nothing else" {
    const no = [_][]const u8{
        "",       "c",     "cdd",   "cd ", " cd",   "cd.exe", "cd.", "zz",   "l",
        "dir",    "echos", "print", "cls", "man",   "-",      "..",  "ls\\", "git",
        "ls.exe", "z.cmd", "pwd\n", "he",  "helpp",
    };
    for (no) |name| try testing.expect(!isBuiltin(name));
}

test "isBuiltin: exit is not one - main handles it before any builtin runs" {
    try testing.expect(!isBuiltin("exit"));
    try testing.expect(!isBuiltin("EXIT"));
}

test "builtinNames: what completion offers - the builtins plus exit, lower case, no doubles" {
    const names = builtinNames();
    const want = [_][]const u8{ "cd", "z", "ls", "echo", "pwd", "clear", "abbr", "exit", "help" };
    try testing.expectEqual(want.len, names.len);
    for (want, names) |w, n| try testing.expectEqualStrings(w, n);
}

test "builtinNames and isBuiltin agree, exit apart" {
    var builtinCount: usize = 0;
    for (builtinNames(), 0..) |name, i| {
        for (builtinNames()[0..i]) |earlier| try testing.expect(!common.ciEql(earlier, name));
        if (std.mem.eql(u8, name, "exit")) continue;
        try testing.expect(isBuiltin(name));
        builtinCount += 1;
    }
    try testing.expectEqual(@as(usize, 8), builtinCount);
    // and help names every one of them, exit included
    const line = "builtins: cd [-]  z [query]  ls [-a]  echo  pwd  clear  abbr [name text]  exit [code]  help\n";
    try testing.expect(std.mem.indexOf(u8, helpText, line) != null);
    for (builtinNames()) |name| {
        try testing.expect(std.mem.indexOf(u8, line, common.concat(&.{ " ", name, " " })) != null or
            std.mem.endsWith(u8, line, common.concat(&.{ " ", name, "\n" })));
    }
}

test "changesState: cd, z and abbr only, whatever their case" {
    try testing.expect(changesState("cd"));
    try testing.expect(changesState("z"));
    try testing.expect(changesState("abbr"));
    try testing.expect(changesState("Abbr"));
    try testing.expect(changesState("CD"));
    try testing.expect(changesState("Cd"));
    try testing.expect(changesState("Z"));
    const no = [_][]const u8{ "ls", "echo", "pwd", "clear", "help", "exit", "", "cdd", "zz", "c", "git", "cd " };
    for (no) |name| try testing.expect(!changesState(name));
}

test "changesState: only ever true for a builtin" {
    var changing: usize = 0;
    for (builtinNames()) |name| {
        if (!changesState(name)) continue;
        try testing.expect(isBuiltin(name));
        changing += 1;
    }
    try testing.expectEqual(@as(usize, 3), changing);
}

// --- ls: names

test "exeLike: the extensions shown as runnable" {
    const yes = [_][]const u8{ ".exe", ".com", ".bat", ".cmd", ".msi", ".ps1" };
    for (yes) |ext| try testing.expect(exeLike(ext));
}

test "exeLike: wants the dot and lower case, and nothing else runs" {
    const no = [_][]const u8{
        "",     ".",    "exe", ".EXE", ".Exe", ".ex", ".exe ", ".exes", "a.exe",
        ".txt", ".dll", ".sh", ".py",  ".lnk", ".ps", ".ps11", ".zig",  ".bat.txt",
    };
    for (no) |ext| try testing.expect(!exeLike(ext));
}

test "renderName: without colour a folder gets a slash and a file is left alone" {
    try testing.expectEqualStrings("src/", renderName("src", true, false));
    try testing.expectEqualStrings(".git/", renderName(".git", true, false));
    try testing.expectEqualStrings("my folder/", renderName("my folder", true, false));
    try testing.expectEqualStrings("notes.txt", renderName("notes.txt", false, false));
    try testing.expectEqualStrings("Makefile", renderName("Makefile", false, false));
    // no escape codes for runnable files either
    try testing.expectEqualStrings("zap.exe", renderName("zap.exe", false, false));
    try testing.expectEqualStrings("tools.exe/", renderName("tools.exe", true, false));
}

test "renderName: with colour a folder is bold cyan, slash included" {
    try testing.expectEqualStrings("\x1b[1;36msrc/\x1b[0m", renderName("src", true, true));
    try testing.expectEqualStrings("\x1b[1;36m.git/\x1b[0m", renderName(".git", true, true));
    // a folder stays a folder whatever its name ends in
    try testing.expectEqualStrings("\x1b[1;36mtools.exe/\x1b[0m", renderName("tools.exe", true, true));
}

test "renderName: with colour a runnable file is bold green, whatever the case of its extension" {
    try testing.expectEqualStrings("\x1b[1;32mzap.exe\x1b[0m", renderName("zap.exe", false, true));
    try testing.expectEqualStrings("\x1b[1;32mSETUP.EXE\x1b[0m", renderName("SETUP.EXE", false, true));
    try testing.expectEqualStrings("\x1b[1;32mbuild.Cmd\x1b[0m", renderName("build.Cmd", false, true));
    try testing.expectEqualStrings("\x1b[1;32mrun.bat\x1b[0m", renderName("run.bat", false, true));
    try testing.expectEqualStrings("\x1b[1;32mcommand.com\x1b[0m", renderName("command.com", false, true));
    try testing.expectEqualStrings("\x1b[1;32minstall.msi\x1b[0m", renderName("install.msi", false, true));
    try testing.expectEqualStrings("\x1b[1;32mdeploy.ps1\x1b[0m", renderName("deploy.ps1", false, true));
    // only the last extension counts
    try testing.expectEqualStrings("\x1b[1;32mmy app.v2.exe\x1b[0m", renderName("my app.v2.exe", false, true));
    try testing.expectEqualStrings("\x1b[1;32m.exe\x1b[0m", renderName(".exe", false, true));
}

test "renderName: with colour any other file is plain" {
    const plain = [_][]const u8{ "notes.txt", "Makefile", "zap.exe.bak", "exe", "archive.tar.gz", ".gitignore", "trailing.", "lib.dll", "a.exes" };
    for (plain) |name| try testing.expectEqualStrings(name, renderName(name, false, true));
}

test "wildcardLeaf: the last part of the path when it has a * or ? in it" {
    try testing.expectEqualStrings("*.txt", wildcardLeaf("*.txt").?);
    try testing.expectEqualStrings("?", wildcardLeaf("?").?);
    try testing.expectEqualStrings("a?c", wildcardLeaf("a?c").?);
    try testing.expectEqualStrings("*.txt", wildcardLeaf("C:\\src\\*.txt").?);
    try testing.expectEqualStrings("n*", wildcardLeaf("src/n*").?);
    try testing.expectEqualStrings("*", wildcardLeaf("C:\\a/b\\*").?);
    // the dot that asks for dot names is the first byte of what comes back
    try testing.expectEqualStrings(".h*", wildcardLeaf("C:\\src\\.h*").?);
    try testing.expectEqualStrings(".g?t", wildcardLeaf(".g?t").?);
}

test "wildcardLeaf: a plain name is no wildcard" {
    const plain = [_][]const u8{ "", ".", "..", "notes.txt", "C:\\src\\notes.txt", "src/", "C:\\", "-", "a b" };
    for (plain) |p| try testing.expect(wildcardLeaf(p) == null);
}

test "wildcardLeaf: a * or ? before the last separator does not count" {
    // the \\?\ prefix of a long path, and a pattern for a folder
    try testing.expect(wildcardLeaf("\\\\?\\C:\\src") == null);
    try testing.expect(wildcardLeaf("\\\\?\\C:\\src\\notes.txt") == null);
    try testing.expect(wildcardLeaf("z*\\inner.txt") == null);
    try testing.expect(wildcardLeaf("z*/inner.txt") == null);
    try testing.expect(wildcardLeaf("src\\*\\") == null);
    // ... but one after it still does
    try testing.expectEqualStrings("*.zig", wildcardLeaf("\\\\?\\C:\\src\\*.zig").?);
    try testing.expectEqualStrings("?", wildcardLeaf("\\\\?").?);
}

// --- z: which drive a folder is on

test "driveRoot: the three bytes that name the drive of a full path" {
    try testing.expectEqualStrings("C:\\", driveRoot("C:\\Users\\me").?);
    try testing.expectEqualStrings("d:\\", driveRoot("d:\\x").?);
    try testing.expectEqualStrings("Z:\\", driveRoot("Z:\\").?);
    // forward slashes name it just as well
    try testing.expectEqualStrings("C:/", driveRoot("C:/Users/me").?);
}

test "driveRoot: none for a network share or anything shorter than a root" {
    // such folders are never forgotten: nothing tells a deleted one from an
    // unreachable server
    const none = [_][]const u8{ "", "C", "C:", "\\\\server\\share\\dir", "\\\\?\\C:\\src", "relative\\dir", "/c/Users", ".." };
    for (none) |p| try testing.expect(driveRoot(p) == null);
}

// --- OSC 7

test "folderUrl: file://host/ and the folder with forward slashes" {
    try testing.expectEqualStrings("file://DESKTOP-1/C:/Users/me", folderUrl("DESKTOP-1", "C:\\Users\\me"));
    try testing.expectEqualStrings("file://pc/C:/", folderUrl("pc", "C:\\"));
    try testing.expectEqualStrings("file://pc/D:/a/b/c", folderUrl("pc", "D:\\a\\b\\c"));
    // slashes that are already forward stay
    try testing.expectEqualStrings("file://pc/C:/a/b", folderUrl("pc", "C:/a\\b"));
}

test "folderUrl: an unknown host leaves the host part empty" {
    try testing.expectEqualStrings("file:///C:/Users/me", folderUrl("", "C:\\Users\\me"));
}

test "folderUrl: a network folder" {
    try testing.expectEqualStrings("file://pc///server/share/dir", folderUrl("pc", "\\\\server\\share\\dir"));
}

test "folderUrl: spaces and other unsafe characters become %XX, upper-case hex, two digits" {
    try testing.expectEqualStrings("file://pc/C:/Program%20Files/My%20App", folderUrl("pc", "C:\\Program Files\\My App"));
    try testing.expectEqualStrings("file://pc/C:/100%25/a%23b/c%3Fd", folderUrl("pc", "C:\\100%\\a#b\\c?d"));
    try testing.expectEqualStrings("file://pc/C:/%5Bx%5D%7By%7D%5E%60", folderUrl("pc", "C:\\[x]{y}^`"));
    try testing.expectEqualStrings("file://pc/C:/a%09b%01", folderUrl("pc", "C:\\a\tb\x01"));
    try testing.expectEqualStrings("file://pc/C:/%22q%22%3C%3E%7C", folderUrl("pc", "C:\\\"q\"<>|"));
}

test "folderUrl: letters, digits and the characters a URL path allows pass through" {
    const safe = "AZaz09/-._~!$&'()*+,;=:@";
    try testing.expectEqualStrings("file://pc/" ++ safe, folderUrl("pc", safe));
}

test "folderUrl: every byte of a non-ASCII name is escaped" {
    // é is C3 A9, 日 is E6 97 A5, an emoji takes four bytes
    try testing.expectEqualStrings("file://pc/C:/caf%C3%A9", folderUrl("pc", "C:\\caf\xC3\xA9"));
    try testing.expectEqualStrings("file://pc/C:/%E6%97%A5", folderUrl("pc", "C:\\\xE6\x97\xA5"));
    try testing.expectEqualStrings("file://pc/C:/%F0%9F%98%80", folderUrl("pc", "C:\\\xF0\x9F\x98\x80"));
    try testing.expectEqualStrings("file://pc/%80%FF", folderUrl("pc", "\x80\xFF"));
}

test "folderUrl: the host is copied as it is" {
    try testing.expectEqualStrings("file://my pc.local/C:/", folderUrl("my pc.local", "C:\\"));
}

test "folderUrl: an empty folder" {
    try testing.expectEqualStrings("file://pc/", folderUrl("pc", ""));
}

// --- echo, help, clear: what they print

test "echoText: the arguments with one space between them, then a newline" {
    try testing.expectEqualStrings("hello\n", echoText(&.{"hello"}));
    try testing.expectEqualStrings("hello wide world\n", echoText(&.{ "hello", "wide", "world" }));
}

test "echoText: no arguments is an empty line" {
    try testing.expectEqualStrings("\n", echoText(&.{}));
}

test "echoText: arguments are printed as they are - blanks, empty ones, options, escapes" {
    try testing.expectEqualStrings("a  b c\n", echoText(&.{ "a  b", "c" }));
    try testing.expectEqualStrings(" x \n", echoText(&.{" x "}));
    try testing.expectEqualStrings("a  b\n", echoText(&.{ "a", "", "b" }));
    try testing.expectEqualStrings("\n", echoText(&.{""}));
    // no options and no escape sequences: -n and \n are text
    try testing.expectEqualStrings("-n hi\n", echoText(&.{ "-n", "hi" }));
    try testing.expectEqualStrings("-e a\\nb\n", echoText(&.{ "-e", "a\\nb" }));
    try testing.expectEqualStrings("100% \"q\" \xC3\xA9\n", echoText(&.{ "100%", "\"q\"", "\xC3\xA9" }));
    try testing.expectEqualStrings("line1\nline2\n", echoText(&.{"line1\nline2"}));
}

test "helpText: the whole text" {
    try testing.expectEqualStrings("zap (zig) \xE2\x80\x94 a small fast shell\n" ++
        "\n" ++
        "builtins: cd [-]  z [query]  ls [-a]  echo  pwd  clear  abbr [name text]  exit [code]  help\n" ++
        "operators: |  <  >  >>  2>  2>&1  &&  ||  ;\n" ++
        "keys: Tab complete  Ctrl-R history search  Ctrl-C cancel line\n" ++
        "vars: %NAME% expands from the environment\n", helpText);
}

test "clearScreen: erase the screen, then cursor to row 1, column 1" {
    try testing.expectEqualStrings("\x1b[2J\x1b[1;1H", clearScreen);
}

// --- running the builtins for real (Windows only) ------------------------------

const Ran = struct { rc: i32, out: []u8 };

// runs a builtin with its output going to a file, as in `cmd > file`
fn run(argv: []const []const u8) Ran {
    var cap = testing_helpers.Capture.start();
    const rc = runBuiltin(argv, cap.sink());
    return .{ .rc = rc, .out = cap.finish() };
}

// the same, but the builtin is told that it writes to a terminal
fn runOnConsole(argv: []const []const u8) Ran {
    var cap = testing_helpers.Capture.start();
    const rc = runBuiltin(argv, .{ .h = cap.h, .isConsole = true });
    return .{ .rc = rc, .out = cap.finish() };
}

fn expectRan(want_rc: i32, want_out: []const u8, got: Ran) !void {
    try testing.expectEqualStrings(want_out, got.out);
    try testing.expectEqual(want_rc, got.rc);
}

// A place of our own for one test: a temp folder to work in, an empty z
// database, no folder for `cd -` to return to. finish() puts the process back
// where it was, which also lets the temp folder be removed.
//     const box = Sandbox.start("cd");
//     defer box.finish();
const Sandbox = struct {
    dir: []u8, // as Windows spells it once we are inside
    cfg: []u8,
    cwdBefore: []u8,

    fn start(tag: []const u8) Sandbox {
        const made = testing_helpers.tempDir(tag);
        const cfg = testing_helpers.tempDir("config");
        common.testConfigDir = cfg;
        prevDir = "";
        return .{ .dir = spelled(made), .cfg = cfg, .cwdBefore = win.currentDir(common.a) };
    }

    fn finish(self: Sandbox) void {
        _ = win.setCurrentDir(self.cwdBefore, common.a);
        prevDir = "";
        common.testConfigDir = null;
        testing_helpers.removeTree(self.dir);
        testing_helpers.removeTree(self.cfg);
    }

    // "dir\name"
    fn path(self: Sandbox, name: []const u8) []u8 {
        return testing_helpers.join(self.dir, name);
    }

    fn mkdir(self: Sandbox, name: []const u8) []u8 {
        const p = self.path(name);
        win.makeDir(p, common.a);
        return p;
    }

    fn touch(self: Sandbox, name: []const u8) void {
        testing_helpers.writeFile(self.path(name), "x");
    }

    fn setDb(_: Sandbox, text: []const u8) void {
        testing_helpers.writeFile(common.zdbFile(), text);
    }

    fn dbText(_: Sandbox) []const u8 {
        return win.readFileAlloc(common.zdbFile(), common.a) orelse "(no database)";
    }
};

// What currentDir() answers inside `dir`: %TEMP% may hold a short 8.3 name or
// another case than Windows reports back.
fn spelled(dir: []const u8) []u8 {
    const before = win.currentDir(common.a);
    if (!win.setCurrentDir(dir, common.a)) @panic("cannot enter a test folder");
    const inside = win.currentDir(common.a);
    _ = win.setCurrentDir(before, common.a);
    return inside;
}

fn expectCwd(want: []const u8) !void {
    try testing.expectEqualStrings(want, win.currentDir(common.a));
}

// the z database must hold exactly these "count path" pairs, best first
fn expectVisits(want: []const struct { i64, []const u8 }) !void {
    const got = zodb.top(100);
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        try testing.expectEqualStrings(w[1], g.path);
        try testing.expectEqual(w[0], g.count);
    }
}

fn fmt(comptime f: []const u8, args: anytype) []u8 {
    return std.fmt.allocPrint(common.a, f, args) catch unreachable;
}

// --- echo, pwd, clear, help, unknown

test "runBuiltin echo: prints its arguments on one line, exit code 0" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    try expectRan(0, "hello wide world\n", run(&.{ "echo", "hello", "wide", "world" }));
    try expectRan(0, "\n", run(&.{"echo"}));
    try expectRan(0, "a  b \n", run(&.{ "ECHO", "a  b", "" }));
    // a terminal gets the same bytes
    try expectRan(0, "hi\n", runOnConsole(&.{ "echo", "hi" }));
}

test "runBuiltin pwd: the current folder and a newline" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("pwd");
    defer box.finish();
    try expectRan(0, fmt("{s}\n", .{box.cwdBefore}), run(&.{"pwd"}));
    try testing.expect(win.setCurrentDir(box.dir, common.a));
    try expectRan(0, fmt("{s}\n", .{box.dir}), run(&.{"pwd"}));
    // arguments are ignored, and so is the case of the name
    try expectRan(0, fmt("{s}\n", .{box.dir}), run(&.{ "PWD", "-L", "x" }));
    try expectRan(0, fmt("{s}\n", .{box.dir}), runOnConsole(&.{"pwd"}));
}

test "runBuiltin clear and help: the fixed texts, exit code 0" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    try expectRan(0, "\x1b[2J\x1b[1;1H", run(&.{"clear"}));
    try expectRan(0, "\x1b[2J\x1b[1;1H", runOnConsole(&.{ "Clear", "x" }));
    try expectRan(0, helpText, run(&.{"help"}));
    try expectRan(0, helpText, run(&.{ "HELP", "cd" }));
}

test "runBuiltin: a name that is no builtin prints nothing and gives 0" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    try expectRan(0, "", run(&.{ "exit", "3" }));
    try expectRan(0, "", run(&.{"nosuch"}));
}

// --- cd

test "cd: enters the folder, prints nothing, exit code 0" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("cd");
    defer box.finish();
    const sub = box.mkdir("my folder");

    try expectRan(0, "", run(&.{ "cd", box.dir }));
    try expectCwd(box.dir);
    // a relative name, with a space in it
    try expectRan(0, "", run(&.{ "cd", "my folder" }));
    try expectCwd(sub);
    try expectRan(0, "", run(&.{ "CD", ".." }));
    try expectCwd(box.dir);
    // forward slashes are fine too
    try expectRan(0, "", run(&.{ "cd", "./my folder" }));
    try expectCwd(sub);
}

test "cd: every folder entered is recorded for z under its full path" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("cdrec");
    defer box.finish();
    const sub = box.mkdir("sub");

    try expectVisits(&.{});
    try expectRan(0, "", run(&.{ "cd", box.dir }));
    try expectVisits(&.{.{ 1, box.dir }});
    try expectRan(0, "", run(&.{ "cd", "sub" }));
    try expectRan(0, "", run(&.{ "cd", ".." }));
    try expectRan(0, "", run(&.{ "cd", "SUB" }));
    // "sub" and "SUB" are one folder: it has two visits, like the folder above
    const got = zodb.top(100);
    try testing.expectEqual(@as(usize, 2), got.len);
    for (got) |e| {
        try testing.expectEqual(@as(i64, 2), e.count);
        try testing.expect(common.ciEql(e.path, box.dir) or common.ciEql(e.path, sub));
    }
    try testing.expect(!common.ciEql(got[0].path, got[1].path));
}

test "cd: a folder that does not exist - message, exit code 1, nothing changes" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("cdmissing");
    defer box.finish();
    box.touch("file.txt");
    try expectRan(0, "", run(&.{ "cd", box.dir }));
    const visitsBefore = box.dbText();

    const missing = box.path("no such");
    try expectRan(1, fmt("cd: no such directory: {s}\n", .{missing}), run(&.{ "cd", missing }));
    try expectCwd(box.dir);
    try expectRan(1, "cd: no such directory: nope\n", run(&.{ "cd", "nope" }));
    // a file is not a folder
    try expectRan(1, "cd: no such directory: file.txt\n", run(&.{ "cd", "file.txt" }));
    try expectCwd(box.dir);
    // nothing was recorded, and the terminal is told nothing
    try testing.expectEqualStrings(visitsBefore, box.dbText());
    try expectRan(1, "cd: no such directory: nope\n", runOnConsole(&.{ "cd", "nope" }));

    // `cd -` still goes to where we were before the one cd that worked
    try expectRan(0, "", run(&.{ "cd", "-" }));
    try expectCwd(box.cwdBefore);
}

test "cd -: nowhere to go back to at first" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("cdminus0");
    defer box.finish();
    try expectRan(1, "cd: no previous directory\n", run(&.{ "cd", "-" }));
    try expectCwd(box.cwdBefore);
    try expectVisits(&.{});
    // a failed cd does not give it one
    try expectRan(1, fmt("cd: no such directory: {s}\n", .{box.path("nope")}), run(&.{ "cd", box.path("nope") }));
    try expectRan(1, "cd: no previous directory\n", run(&.{ "cd", "-" }));
}

test "cd -: goes back to the folder before the last change, and back again" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("cdminus");
    defer box.finish();
    const a = box.mkdir("a");
    const b = box.mkdir("b");

    try expectRan(0, "", run(&.{ "cd", a }));
    try expectRan(0, "", run(&.{ "cd", b }));
    try expectRan(0, "", run(&.{ "cd", "-" }));
    try expectCwd(a);
    try expectRan(0, "", run(&.{ "cd", "-" }));
    try expectCwd(b);
    try expectRan(0, "", run(&.{ "cd", "-" }));
    try expectCwd(a);
    // going back counts as a visit: a was entered three times, b twice
    try expectVisits(&.{ .{ 3, a }, .{ 2, b } });
}

test "cd -: says so when the folder to go back to is gone" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("cdgone");
    defer box.finish();
    const a = box.mkdir("a");
    try expectRan(0, "", run(&.{ "cd", a }));
    try expectRan(0, "", run(&.{ "cd", box.dir }));
    testing_helpers.removeTree(a);
    try expectRan(1, fmt("cd: no such directory: {s}\n", .{a}), run(&.{ "cd", "-" }));
    try expectCwd(box.dir);
}

test "cd: without an argument goes to the home folder" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    // (which folder homeDir() names is common.zig's business)
    if (!win.isDirectory(common.homeDir(), common.a)) return error.SkipZigTest;
    const box = Sandbox.start("cdhome");
    defer box.finish();
    const home = spelled(common.homeDir());

    try expectRan(0, "", run(&.{ "cd", box.dir }));
    try expectRan(0, "", run(&.{"cd"}));
    try expectCwd(home);
    try expectRan(0, "", run(&.{ "cd", "-" }));
    try expectCwd(box.dir);
}

test "cd: tells a terminal the new folder with OSC 7, and only a terminal" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("cdosc");
    defer box.finish();
    _ = box.mkdir("my folder");

    const want = fmt("\x1b]7;{s}\x1b\\", .{folderUrl(win.hostName(common.a), box.dir)});
    try testing.expect(std.mem.startsWith(u8, want, "\x1b]7;file://"));
    try testing.expect(std.mem.indexOfScalar(u8, want, ' ') == null);
    try expectRan(0, want, runOnConsole(&.{ "cd", box.dir }));
    // the folder we end up in, not the argument
    const sub = runOnConsole(&.{ "cd", "my folder" });
    try testing.expectEqual(@as(i32, 0), sub.rc);
    try testing.expect(std.mem.endsWith(u8, sub.out, "/my%20folder\x1b\\"));
    try testing.expect(std.mem.startsWith(u8, sub.out, want[0 .. want.len - 2]));
    try expectRan(0, want, runOnConsole(&.{ "cd", "-" }));
    // a pipe or file gets nothing
    try expectRan(0, "", run(&.{ "cd", "my folder" }));
    prevDir = "";
    try expectRan(1, "cd: no previous directory\n", runOnConsole(&.{ "cd", "-" }));
}

// --- z

test "z: without arguments lists the ten best folders as count TAB path" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("zlist");
    defer box.finish();

    try expectRan(0, "z: no directory history yet\n", run(&.{"z"}));
    try expectRan(0, "z: no directory history yet\n", run(&.{"Z"}));

    const now = win.nowUnixSec();
    box.setDb(fmt("1\t{d}\tC:\\one\n9\t{d}\tC:\\Program Files\\nine\n3\t{d}\tC:\\three\n", .{ now - 86400, now - 86400, now - 86400 }));
    try expectRan(0, "9\tC:\\Program Files\\nine\n3\tC:\\three\n1\tC:\\one\n", run(&.{"z"}));
    try expectCwd(box.cwdBefore);

    // twelve folders with 1 to 12 visits: the two least visited are left out
    var db = List(u8){};
    var want = List(u8){};
    var n: i64 = 1;
    while (n <= 12) : (n += 1) db.appendSlice(fmt("{d}\t{d}\tC:\\dir{d}\n", .{ n, now - 86400, n }));
    n = 12;
    while (n >= 3) : (n -= 1) want.appendSlice(fmt("{d}\tC:\\dir{d}\n", .{ n, n }));
    box.setDb(db.slice());
    try expectRan(0, want.slice(), run(&.{"z"}));
    // listing changes nothing
    try testing.expectEqualStrings(db.slice(), box.dbText());
}

test "z: jumps to the best match, prints nothing, and counts the visit" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("zjump");
    defer box.finish();
    const alpha = box.mkdir("zq-alpha");
    const beta = box.mkdir("zq-beta");
    const now = win.nowUnixSec();
    box.setDb(fmt("4\t{d}\t{s}\n2\t{d}\t{s}\n", .{ now - 86400, alpha, now - 86400, beta }));

    try expectRan(0, "", run(&.{ "z", "zq-beta" }));
    try expectCwd(beta);
    try expectVisits(&.{ .{ 4, alpha }, .{ 3, beta } });
    // letters match whatever their case, and of two matches the better wins
    try expectRan(0, "", run(&.{ "Z", "ZQ-" }));
    try expectCwd(alpha);
    try expectVisits(&.{ .{ 5, alpha }, .{ 3, beta } });
    // the database keeps one entry per folder
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, box.dbText(), "\n"));
}

test "z: several words are one query with spaces between them" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("zwords");
    defer box.finish();
    const spaced = box.mkdir("zq my folder");
    const other = box.mkdir("zq-my-folder");
    const now = win.nowUnixSec();
    box.setDb(fmt("1\t{d}\t{s}\n50\t{d}\t{s}\n", .{ now, spaced, now, other }));

    try expectRan(0, "", run(&.{ "z", "zq", "my", "folder" }));
    try expectCwd(spaced);
    try expectRan(1, "z: no match: zq folder my\n", run(&.{ "z", "zq", "folder", "my" }));
    try expectCwd(spaced);
}

test "z: no match - message, exit code 1, nothing changes" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("znomatch");
    defer box.finish();
    const alpha = box.mkdir("zq-alpha");
    const db = fmt("4\t{d}\t{s}\n", .{ win.nowUnixSec(), alpha });
    box.setDb(db);

    try expectRan(1, "z: no match: zq-nowhere\n", run(&.{ "z", "zq-nowhere" }));
    try expectRan(1, "z: no match: zq-nowhere\n", runOnConsole(&.{ "z", "zq-nowhere" }));
    try expectCwd(box.cwdBefore);
    try testing.expectEqualStrings(db, box.dbText());
    try expectRan(1, "cd: no previous directory\n", run(&.{ "cd", "-" }));
    // and with no database at all
    testing_helpers.removeFile(common.zdbFile());
    try expectRan(1, "z: no match: zq-alpha\n", run(&.{ "z", "zq-alpha" }));
}

test "z: sets the folder that `cd -` returns to" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("zminus");
    defer box.finish();
    const alpha = box.mkdir("zq-alpha");
    const beta = box.mkdir("zq-beta");
    const now = win.nowUnixSec();
    box.setDb(fmt("1\t{d}\t{s}\n1\t{d}\t{s}\n", .{ now, alpha, now, beta }));

    try expectRan(0, "", run(&.{ "z", "zq-alpha" }));
    try expectRan(0, "", run(&.{ "cd", "-" }));
    try expectCwd(box.cwdBefore);
    try expectRan(0, "", run(&.{ "cd", "-" }));
    try expectCwd(alpha);
    try expectRan(0, "", run(&.{ "z", "zq-beta" }));
    try expectCwd(beta);
    try expectRan(0, "", run(&.{ "cd", "-" }));
    try expectCwd(alpha);
}

test "z: tells a terminal the new folder with OSC 7" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("zosc");
    defer box.finish();
    const alpha = box.mkdir("zq-alpha");
    box.setDb(fmt("1\t{d}\t{s}\n", .{ win.nowUnixSec(), alpha }));
    try expectRan(0, fmt("\x1b]7;{s}\x1b\\", .{folderUrl(win.hostName(common.a), alpha)}), runOnConsole(&.{ "z", "zq-alpha" }));
    try expectCwd(alpha);
}

test "z: a folder that was deleted is reported and forgotten" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("zgone");
    defer box.finish();
    const alpha = box.mkdir("zq-alpha");
    const gone = box.path("zq-gone");
    const now = win.nowUnixSec();
    box.setDb(fmt("9\t{d}\t{s}\n1\t{d}\t{s}\n", .{ now, gone, now, alpha }));

    try expectRan(1, fmt("z: cannot enter: {s}\n", .{gone}), run(&.{ "z", "zq-" }));
    try expectCwd(box.cwdBefore);
    try testing.expectEqualStrings(fmt("1\t{d}\t{s}\n", .{ now, alpha }), box.dbText());
    try expectRan(1, "cd: no previous directory\n", run(&.{ "cd", "-" }));
    // so the next try finds the folder that is there
    try expectRan(0, "", run(&.{ "z", "zq-" }));
    try expectCwd(alpha);
}

test "z: a path that cannot be entered but still exists is kept" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("zfile");
    defer box.finish();
    box.touch("zq-file");
    const db = fmt("3\t{d}\t{s}\n", .{ win.nowUnixSec(), box.path("zq-file") });
    box.setDb(db);

    try expectRan(1, fmt("z: cannot enter: {s}\n", .{box.path("zq-file")}), run(&.{ "z", "zq-file" }));
    try expectCwd(box.cwdBefore);
    try testing.expectEqualStrings(db, box.dbText());
}

test "z: a folder on a drive that is not there is kept - the drive may come back" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("zdrive");
    defer box.finish();
    // a drive letter nothing is mounted on
    var root = "Z:\\".*;
    while (root[0] > 'C' and win.fileExists(&root, common.a)) root[0] -= 1;
    if (root[0] == 'C') return error.SkipZigTest;
    const offline = fmt("{s}zq-offline\\work", .{root});
    const db = fmt("3\t{d}\t{s}\n", .{ win.nowUnixSec(), offline });
    box.setDb(db);

    try expectRan(1, fmt("z: cannot enter: {s}\n", .{offline}), run(&.{ "z", "zq-offline" }));
    try expectCwd(box.cwdBefore);
    try testing.expectEqualStrings(db, box.dbText());
    // still offered next time
    try expectRan(1, fmt("z: cannot enter: {s}\n", .{offline}), run(&.{ "z", "zq-offline" }));
}

// --- ls

// folders Adir, zdir and .git; files A.txt, b.txt, notes.txt, Makefile,
// run.EXE and .hidden
fn lsTree(box: Sandbox) void {
    _ = box.mkdir("zdir");
    _ = box.mkdir("Adir");
    _ = box.mkdir(".git");
    for ([_][]const u8{ "notes.txt", "b.txt", "A.txt", "run.EXE", ".hidden", "Makefile" }) |name| box.touch(name);
    testing_helpers.writeFile(testing_helpers.join(box.path("zdir"), "inner.txt"), "x");
}

test "ls: folders first, then files, each group sorted without regard to case" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("ls");
    defer box.finish();
    lsTree(box);
    // folders end in a slash; names starting with a dot are left out; a byte
    // sort would put Makefile before b.txt
    try expectRan(0, "Adir/\nzdir/\nA.txt\nb.txt\nMakefile\nnotes.txt\nrun.EXE\n", run(&.{ "ls", box.dir }));
    try expectRan(0, "Adir/\nzdir/\nA.txt\nb.txt\nMakefile\nnotes.txt\nrun.EXE\n", run(&.{ "LS", box.dir }));
}

test "ls: without a path lists the current folder" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("lscwd");
    defer box.finish();
    lsTree(box);
    try testing.expect(win.setCurrentDir(box.dir, common.a));
    try expectRan(0, "Adir/\nzdir/\nA.txt\nb.txt\nMakefile\nnotes.txt\nrun.EXE\n", run(&.{"ls"}));
    try expectRan(0, "Adir/\nzdir/\nA.txt\nb.txt\nMakefile\nnotes.txt\nrun.EXE\n", run(&.{ "ls", "." }));
    try expectRan(0, "inner.txt\n", run(&.{ "ls", "zdir" }));
    try expectRan(0, "inner.txt\n", run(&.{ "ls", "./zdir" }));
}

test "ls -a: shows the names that start with a dot, but never . and .." {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("lsall");
    defer box.finish();
    lsTree(box);
    const all = ".git/\nAdir/\nzdir/\n.hidden\nA.txt\nb.txt\nMakefile\nnotes.txt\nrun.EXE\n";
    try expectRan(0, all, run(&.{ "ls", "-a", box.dir }));
    try expectRan(0, all, run(&.{ "ls", "--all", box.dir }));
    // the option may come after the path
    try expectRan(0, all, run(&.{ "ls", box.dir, "-a" }));
    try testing.expect(win.setCurrentDir(box.dir, common.a));
    try expectRan(0, all, run(&.{ "ls", "-a" }));
}

test "ls: an empty folder prints nothing" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("lsempty");
    defer box.finish();
    try expectRan(0, "", run(&.{ "ls", box.dir }));
    try expectRan(0, "", run(&.{ "ls", "-a", box.dir }));
    // nor does one with only dot names in it
    box.touch(".only");
    try expectRan(0, "", run(&.{ "ls", box.dir }));
    try expectRan(0, ".only\n", run(&.{ "ls", "-a", box.dir }));
}

test "ls: a file is named as it was given" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("lsfile");
    defer box.finish();
    lsTree(box);
    try expectRan(0, fmt("{s}\n", .{box.path("b.txt")}), run(&.{ "ls", box.path("b.txt") }));
    try testing.expect(win.setCurrentDir(box.dir, common.a));
    try expectRan(0, "b.txt\n", run(&.{ "ls", "b.txt" }));
    try expectRan(0, "B.TXT\n", run(&.{ "ls", "B.TXT" }));
    // a dot file that is asked for by name is shown
    try expectRan(0, ".hidden\n", run(&.{ "ls", ".hidden" }));
}

test "ls: a path that does not exist - message and exit code 1" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("lsmissing");
    defer box.finish();
    const missing = box.path("nope");
    try expectRan(1, fmt("ls: no such file or directory: {s}\n", .{missing}), run(&.{ "ls", missing }));
    try expectRan(1, fmt("ls: no such file or directory: {s}\n", .{missing}), run(&.{ "ls", "-a", missing }));
    try expectRan(1, fmt("ls: no such file or directory: {s}\n", .{missing}), runOnConsole(&.{ "ls", missing }));
    // a lone dash is a name, not an option
    try testing.expect(win.setCurrentDir(box.dir, common.a));
    try expectRan(1, "ls: no such file or directory: -\n", run(&.{ "ls", "-" }));
}

test "ls: several paths - each under its own heading, and one missing path makes it 1" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("lsmany");
    defer box.finish();
    lsTree(box);
    try testing.expect(win.setCurrentDir(box.dir, common.a));
    try expectRan(0, "zdir:\ninner.txt\nAdir:\nb.txt:\nb.txt\n", run(&.{ "ls", "zdir", "Adir", "b.txt" }));
    try expectRan(
        1,
        "zdir:\ninner.txt\nnope:\nls: no such file or directory: nope\n*.md:\nls: no matches: *.md\n.git:\n",
        run(&.{ "ls", "zdir", "nope", "*.md", ".git" }),
    );
    // the missing one last or first: still 1
    try expectRan(1, "nope:\nls: no such file or directory: nope\nzdir:\ninner.txt\n", run(&.{ "ls", "nope", "zdir" }));
    // one path has no heading, even next to an option
    try expectRan(0, "inner.txt\n", run(&.{ "ls", "-a", "zdir" }));
}

test "ls: a wildcard lists the names it matches, folders first" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("lsglob");
    defer box.finish();
    lsTree(box);
    try expectRan(0, "A.txt\nb.txt\nnotes.txt\n", run(&.{ "ls", box.path("*.txt") }));
    try expectRan(0, "A.txt\nb.txt\n", run(&.{ "ls", box.path("?.txt") }));
    // a folder that matches is named, not opened
    try expectRan(0, "Adir/\nzdir/\n", run(&.{ "ls", box.path("*dir") }));
    try expectRan(0, "Adir/\nA.txt\n", run(&.{ "ls", box.path("a*") }));
    // dot names are left out here too
    try expectRan(0, "Adir/\nzdir/\nA.txt\nb.txt\nMakefile\nnotes.txt\nrun.EXE\n", run(&.{ "ls", box.path("*") }));
    try testing.expect(win.setCurrentDir(box.dir, common.a));
    try expectRan(0, "A.txt\nb.txt\nnotes.txt\n", run(&.{ "ls", "*.txt" }));
    try expectRan(0, "inner.txt\n", run(&.{ "ls", "zdir/*.txt" }));
}

test "ls: a wildcard that names dot files gets them, and -a shows them for any wildcard" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("lsdot");
    defer box.finish();
    lsTree(box);
    try expectRan(0, ".hidden\n", run(&.{ "ls", box.path(".h*") }));
    try expectRan(0, ".git/\n", run(&.{ "ls", box.path(".g*") }));
    try expectRan(0, ".hidden\n", run(&.{ "ls", box.path(".hidde?") }));
    try expectRan(1, fmt("ls: no matches: {s}\n", .{box.path("*hidden")}), run(&.{ "ls", box.path("*hidden") }));
    try expectRan(0, ".hidden\n", run(&.{ "ls", "-a", box.path("*hidden") }));
    try testing.expect(win.setCurrentDir(box.dir, common.a));
    try expectRan(0, ".hidden\n", run(&.{ "ls", ".h*" }));
}

test "ls: a wildcard without matches - message and exit code 1" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("lsnomatch");
    defer box.finish();
    lsTree(box);
    const md = box.path("*.md");
    try expectRan(1, fmt("ls: no matches: {s}\n", .{md}), run(&.{ "ls", md }));
    // in a folder that is not there
    const nowhere = testing_helpers.join(box.path("nope"), "*");
    try expectRan(1, fmt("ls: no matches: {s}\n", .{nowhere}), run(&.{ "ls", nowhere }));
    // in an empty folder, where only . and .. match
    const empty = testing_helpers.join(box.mkdir("empty"), "*");
    try expectRan(1, fmt("ls: no matches: {s}\n", .{empty}), run(&.{ "ls", empty }));
    try expectRan(1, fmt("ls: no matches: {s}\n", .{empty}), run(&.{ "ls", "-a", empty }));
}

test "ls: a wildcard only counts in the last part of the path" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("lsmid");
    defer box.finish();
    lsTree(box);
    const p = testing_helpers.join(box.path("z*"), "inner.txt");
    try expectRan(1, fmt("ls: no such file or directory: {s}\n", .{p}), run(&.{ "ls", p }));
}

test "ls: an unknown option - message, exit code 2, nothing listed" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("lsopt");
    defer box.finish();
    lsTree(box);
    try expectRan(2, "ls: unknown option: -x\n", run(&.{ "ls", "-x", box.dir }));
    try expectRan(2, "ls: unknown option: -x\n", run(&.{ "ls", box.dir, "-x" }));
    try expectRan(2, "ls: unknown option: --color\n", run(&.{ "ls", "--color" }));
    try expectRan(2, "ls: unknown option: -al\n", run(&.{ "ls", "-al", box.dir }));
    try expectRan(2, "ls: unknown option: -A\n", run(&.{ "ls", "-A", box.dir }));
    // only the first one is reported
    try expectRan(2, "ls: unknown option: -x\n", run(&.{ "ls", "-a", "-x", "-y" }));
}

test "ls: a name that starts with a dash is a file when there is such a file" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("lsdash");
    defer box.finish();
    box.touch("-x");
    try testing.expect(win.setCurrentDir(box.dir, common.a));
    try expectRan(0, "-x\n", run(&.{ "ls", "-x" }));
    try expectRan(2, "ls: unknown option: -y\n", run(&.{ "ls", "-y" }));
}

test "ls: colours for a terminal - folders cyan, runnable files green" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const box = Sandbox.start("lscolor");
    defer box.finish();
    lsTree(box);
    try expectRan(
        0,
        "\x1b[1;36m.git/\x1b[0m\n\x1b[1;36mAdir/\x1b[0m\n\x1b[1;36mzdir/\x1b[0m\n" ++
            ".hidden\nA.txt\nb.txt\nMakefile\nnotes.txt\n\x1b[1;32mrun.EXE\x1b[0m\n",
        runOnConsole(&.{ "ls", "-a", box.dir }),
    );
    try testing.expect(win.setCurrentDir(box.dir, common.a));
    try expectRan(0, "\x1b[1;32mrun.EXE\x1b[0m\n", runOnConsole(&.{ "ls", "run.EXE" }));
    try expectRan(0, "\x1b[1;32mrun.EXE\x1b[0m\n", runOnConsole(&.{ "ls", "r*" }));
    try expectRan(0, "zdir:\ninner.txt\nAdir:\n", runOnConsole(&.{ "ls", "zdir", "Adir" }));
    // ls does not report the folder: it has not changed
    try expectRan(0, "run.EXE\n", run(&.{ "ls", "r*" }));
}
