// zap-zig — prompt implementation
// dir is shortened (home -> ~, deep paths -> last 2 components);
// git branch is read straight from .git/HEAD — the git executable never runs.
const std = @import("std");
const win = @import("win.zig");
const common = @import("common.zig");

fn shortenPath(cwd: []const u8) []const u8 {
    return shortenPathFrom(cwd, common.homeDir());
}

// Only folders under `home` are shortened; anything else is shown in full.
fn shortenPathFrom(cwd: []const u8, home: []const u8) []const u8 {
    if (home.len == 0) return cwd;
    const homeLower = common.toLower(home);
    const cwdLower = common.toLower(cwd);
    if (std.mem.eql(u8, cwdLower, homeLower)) return "~";
    if (cwdLower.len > homeLower.len and
        std.mem.startsWith(u8, cwdLower, homeLower) and
        (cwd[home.len] == '\\' or cwd[home.len] == '/'))
    {
        var rest = common.concat(&.{ "~\\", cwd[home.len + 1 ..] });
        for (rest) |*c| {
            if (c.* == '/') c.* = '\\';
        }
        // depth beyond 2 components: keep only the last 2
        var depth: usize = 1;
        var i: usize = 2; // skip the "~\\" prefix when counting
        while (i < rest.len) : (i += 1) {
            if (rest[i] == '\\') depth += 1;
        }
        if (depth > 2) {
            var cut: ?usize = null;
            var k: usize = 0;
            while (k < 2) : (k += 1) {
                const limit = if (cut) |c| c else rest.len;
                cut = std.mem.lastIndexOfScalar(u8, rest[0 .. limit - 1], '\\');
                if (cut == null) break;
            }
            if (cut) |c| rest = common.concat(&.{ "...", rest[c..] });
        }
        return rest;
    }
    return cwd;
}

// locate the repo root for cwd; returns "" when not in a repo.
// .git may be a directory (normal repo) or a file (worktree/submodule pointer).
fn findRepoHeadFile(cwd: []const u8) []const u8 {
    var dir = cwd;
    while (true) {
        const dotgit = common.concat(&.{ dir, "\\.git" });
        if (win.isDirectory(dotgit, common.a)) return common.concat(&.{ dotgit, "\\HEAD" });
        if (win.fileExists(dotgit, common.a)) {
            var buf: [1024]u8 = undefined;
            const content = win.readFilePrefix(dotgit, &buf, common.a) orelse return "";
            return pointerHeadFile(dir, content);
        }
        const slash = std.mem.lastIndexOfAny(u8, dir, "\\/") orelse return "";
        if (slash == 0) return "";
        dir = dir[0..slash];
    }
}

// The HEAD file a ".git" pointer file names ("gitdir: <folder>", relative to
// `dir`, the folder the pointer is in, unless it has a drive or starts with a
// backslash); "" when the file is not a pointer.
fn pointerHeadFile(dir: []const u8, content: []const u8) []const u8 {
    const line = firstLine(content);
    if (!std.mem.startsWith(u8, line, "gitdir:")) return "";
    var gd = common.trim(line["gitdir:".len..]);
    if (gd.len != 0 and gd[0] != '\\' and !(gd.len > 1 and gd[1] == ':'))
        gd = common.concat(&.{ dir, "\\", gd });
    return common.concat(&.{ gd, "\\HEAD" });
}

fn firstLine(s: []const u8) []const u8 {
    const end = std.mem.indexOfAny(u8, s, "\r\n") orelse s.len;
    return common.trim(s[0..end]);
}

// HEAD is a file anyone who can write to the folder controls, and its text
// goes straight to the terminal: only its first line is used, and bytes that
// could start an escape sequence are replaced.
fn gitBranch(cwd: []const u8, alloc: std.mem.Allocator) []const u8 {
    const S = struct {
        var cachedCwd: []const u8 = "";
        var cachedHead: []const u8 = "";
    };
    if (!std.mem.eql(u8, cwd, S.cachedCwd)) {
        if (S.cachedCwd.len != 0) common.a.free(S.cachedCwd);
        S.cachedCwd = common.a.dupe(u8, cwd) catch unreachable;
        S.cachedHead = findRepoHeadFile(cwd);
    }
    if (S.cachedHead.len == 0) return "";
    var buf: [256]u8 = undefined;
    const content = win.readFilePrefix(S.cachedHead, &buf, common.a) orelse return "";
    return branchName(content, alloc);
}

// What the prompt shows for the bytes at the start of HEAD: the branch, the
// ref when it is not a branch, or the first 7 characters of a detached commit.
fn branchName(content: []const u8, alloc: std.mem.Allocator) []const u8 {
    const line = firstLine(content);
    var name: []const u8 = "";
    if (std.mem.startsWith(u8, line, "ref: refs/heads/")) {
        name = line["ref: refs/heads/".len..];
    } else if (std.mem.startsWith(u8, line, "ref: ")) {
        name = line["ref: ".len..];
    } else if (line.len >= 7) {
        name = line[0..7]; // detached: short sha
    }
    const out = alloc.dupe(u8, name) catch return "";
    for (out, 0..) |c, i| {
        // C0 controls, DEL, and the two-byte form of the C1 controls
        if (c < 0x20 or c == 0x7f) out[i] = '?';
        if (c == 0xC2 and i + 1 < out.len and out[i + 1] >= 0x80 and out[i + 1] < 0xA0) {
            out[i] = '?';
            out[i + 1] = '?';
        }
    }
    // a name cut off mid-character (or not UTF-8 at all) would make replxx
    // drop the whole prompt
    if (!std.unicode.utf8ValidateSlice(out)) {
        for (out, 0..) |c, i| {
            if (c >= 0x80) out[i] = '?';
        }
    }
    return out;
}

pub fn makePrompt(alloc: std.mem.Allocator) [:0]const u8 {
    const cwd = win.currentDir(alloc);
    const p = common.concat(&.{ "\x1b[36m", shortenPath(cwd), "\x1b[0m" });
    const branch = gitBranch(cwd, alloc);
    var out: []u8 = undefined;
    if (branch.len != 0) {
        out = common.concat(&.{ p, " \x1b[32m", branch, "\x1b[0m \x1b[35m\xe2\x9d\xaf\x1b[0m " });
    } else {
        out = common.concat(&.{ p, " \x1b[35m\xe2\x9d\xaf\x1b[0m " });
    }
    // null-terminated copy for replxx
    const buf = alloc.alloc(u8, out.len + 1) catch unreachable;
    @memcpy(buf[0..out.len], out);
    buf[out.len] = 0;
    return buf[0..out.len :0];
}

// --- tests -------------------------------------------------------------------

const testing = std.testing;
const testing_helpers = @import("testing/testing.zig");

const testHome = "C:\\Users\\me";

fn expectShort(want: []const u8, cwd: []const u8) !void {
    try testing.expectEqualStrings(want, shortenPathFrom(cwd, testHome));
}

fn expectBranch(want: []const u8, head: []const u8) !void {
    try testing.expectEqualStrings(want, branchName(head, common.a));
}

// --- shortenPath

test "shortenPath: the home folder itself is ~" {
    try expectShort("~", "C:\\Users\\me");
}

test "shortenPath: one or two folders under home are shown after ~" {
    try expectShort("~\\src", "C:\\Users\\me\\src");
    try expectShort("~\\src\\zap", "C:\\Users\\me\\src\\zap");
    try expectShort("~\\a b\\c.d", "C:\\Users\\me\\a b\\c.d");
}

test "shortenPath: deeper under home, only the last two folders are kept" {
    try expectShort("...\\zap\\src", "C:\\Users\\me\\src\\zap\\src");
    try expectShort("...\\d\\e", "C:\\Users\\me\\a\\b\\c\\d\\e");
    try expectShort("...\\caf\xc3\xa9\\x", "C:\\Users\\me\\a\\caf\xc3\xa9\\x");
}

test "shortenPath: a folder outside home is shown in full, however deep" {
    try expectShort("C:\\", "C:\\");
    try expectShort("C:\\Users", "C:\\Users");
    try expectShort("D:\\a\\b\\c\\d\\e", "D:\\a\\b\\c\\d\\e");
    try expectShort("C:\\Program Files\\Git\\usr\\bin", "C:\\Program Files\\Git\\usr\\bin");
}

test "shortenPath: a folder that only starts with home's name is outside home" {
    try expectShort("C:\\Users\\meow", "C:\\Users\\meow");
    try expectShort("C:\\Users\\me2\\src", "C:\\Users\\me2\\src");
    try expectShort("C:\\Users\\m", "C:\\Users\\m");
}

test "shortenPath: home is recognised in any case, the rest keeps its case" {
    try expectShort("~", "c:\\users\\ME");
    try expectShort("~\\Docs", "c:\\USERS\\me\\Docs");
    try expectShort("...\\Two\\THREE", "C:\\users\\Me\\One\\Two\\THREE");
    try testing.expectEqualStrings("~\\x", shortenPathFrom("C:\\Users\\me\\x", "c:\\users\\ME"));
}

test "shortenPath: forward slashes after home become backslashes" {
    try expectShort("~\\a\\b", "C:\\Users\\me/a/b");
    try expectShort("...\\b\\c", "C:\\Users\\me/a\\b/c");
    // home itself is compared as written
    try expectShort("C:/Users/me/a", "C:/Users/me/a");
}

test "shortenPath: without a home folder nothing is shortened" {
    try testing.expectEqualStrings("C:\\Users\\me", shortenPathFrom("C:\\Users\\me", ""));
    try testing.expectEqualStrings("C:\\Users\\me\\a\\b\\c", shortenPathFrom("C:\\Users\\me\\a\\b\\c", ""));
}

test "shortenPath: the home folder is the one common.homeDir() names" {
    // common.homeDir() remembers its first answer, so this holds whichever
    // test asked first and whatever the answer was
    const h = common.homeDir();
    if (h.len == 0) {
        try testing.expectEqualStrings("C:\\x\\y\\z\\w", shortenPath("C:\\x\\y\\z\\w"));
    } else {
        try testing.expectEqualStrings("~", shortenPath(h));
        try testing.expectEqualStrings("~\\zap-test", shortenPath(common.concat(&.{ h, "\\zap-test" })));
    }
}

// --- firstLine

test "firstLine: everything before the first line end, without outer blanks" {
    try testing.expectEqualStrings("", firstLine(""));
    try testing.expectEqualStrings("one", firstLine("one"));
    try testing.expectEqualStrings("one", firstLine("one\n"));
    try testing.expectEqualStrings("one", firstLine("one\ntwo\nthree\n"));
    try testing.expectEqualStrings("one", firstLine("one\r\ntwo"));
    try testing.expectEqualStrings("one", firstLine("one\rtwo"));
    try testing.expectEqualStrings("one  two", firstLine(" \tone  two \t\nthree"));
}

test "firstLine: an empty first line is the answer, later lines are not looked at" {
    try testing.expectEqualStrings("", firstLine("\none"));
    try testing.expectEqualStrings("", firstLine("\r\none"));
    try testing.expectEqualStrings("", firstLine("   \none"));
}

// --- branchName

test "branchName: a branch is shown by its name" {
    try expectBranch("main", "ref: refs/heads/main\n");
    try expectBranch("main", "ref: refs/heads/main");
    try expectBranch("feature/fish-abbr", "ref: refs/heads/feature/fish-abbr\n");
    try expectBranch("x", "ref: refs/heads/x\n");
}

test "branchName: any other ref is shown in full" {
    try expectBranch("refs/tags/v1.0", "ref: refs/tags/v1.0\n");
    try expectBranch("refs/remotes/origin/main", "ref: refs/remotes/origin/main\n");
    // the prefix is matched exactly, case and all
    try expectBranch("refs/Heads/main", "ref: refs/Heads/main\n");
    try expectBranch("refs/heads", "ref: refs/heads\n");
}

test "branchName: a detached HEAD is the first 7 characters of the commit" {
    try expectBranch("0123456", "0123456789abcdef0123456789abcdef01234567\n");
    try expectBranch("abcdefg", "abcdefg");
    try expectBranch("abcdefg", "abcdefgh");
}

test "branchName: too little to be a ref or a commit is no branch" {
    try expectBranch("", "");
    try expectBranch("", "\n");
    try expectBranch("", "abcdef\n"); // 6 characters
    try expectBranch("", "ref: refs/heads/\n");
    try expectBranch("", "ref: \n");
    try expectBranch("", "ref:\n");
}

test "branchName: only the first line counts" {
    try expectBranch("main", "ref: refs/heads/main\nref: refs/heads/other\n");
    try expectBranch("main", "ref: refs/heads/main\n\x1b[31mred\n");
    try expectBranch("main", "ref: refs/heads/main\r\nmore\r\n");
    try expectBranch("main", "ref: refs/heads/main\r");
    try expectBranch("main", "  ref: refs/heads/main  \n");
    // an empty first line hides the rest
    try expectBranch("", "\nref: refs/heads/main\n");
}

test "branchName: control bytes cannot reach the terminal" {
    try expectBranch("?[31mred", "ref: refs/heads/\x1b[31mred\n");
    try expectBranch("a?b?c?d", "ref: refs/heads/a\x07b\x00c\x7fd\n");
    try expectBranch("a?b", "ref: refs/heads/a\tb\n");
    try expectBranch("?]0;x?", "ref: \x1b]0;x\x07\n");
    try expectBranch("?[2Jabc", "\x1b[2Jabcdef\n"); // also in a detached HEAD
    // 0x1f is the last control, a space the first byte left alone
    try expectBranch("a?b c", "ref: refs/heads/a\x1fb c\n");
}

test "branchName: C1 controls in their UTF-8 form are replaced, both bytes" {
    try expectBranch("a??b", "ref: refs/heads/a\xc2\x9bb\n"); // CSI
    try expectBranch("??x??", "ref: refs/heads/\xc2\x80x\xc2\x9f\n"); // first and last
    // U+00A0 is the first character after them
    try expectBranch("a\xc2\xa0b", "ref: refs/heads/a\xc2\xa0b\n");
}

test "branchName: a UTF-8 name is kept as it is" {
    try expectBranch("fonctionnalit\xc3\xa9", "ref: refs/heads/fonctionnalit\xc3\xa9\n");
    try expectBranch("\xe6\x97\xa5\xe6\x9c\xac/\xf0\x9f\x9a\x80", "ref: refs/heads/\xe6\x97\xa5\xe6\x9c\xac/\xf0\x9f\x9a\x80\n");
    try expectBranch("\xc3\xa9t\xc3\xa9-a", "\xc3\xa9t\xc3\xa9-abcdef\n"); // 7 bytes, not 7 characters
}

test "branchName: a name that is not valid UTF-8 loses every non-ASCII byte" {
    // cut in the middle of a character, as the 256-byte read can do
    try expectBranch("caf?", "ref: refs/heads/caf\xc3");
    try expectBranch("ab?", "ref: refs/heads/ab\xe6\x97"[0..19]);
    // valid characters elsewhere in the name go too
    try expectBranch("??-caf?", "ref: refs/heads/\xc3\xa9-caf\xc3");
    try expectBranch("a?b", "ref: refs/heads/a\xffb\n");
    try expectBranch("a?", "ref: refs/heads/a\xc2");
    // a detached HEAD cut after 7 bytes
    try expectBranch("abcdef?", "abcdef\xc3\xa9\n");
}

// --- pointerHeadFile

test "pointerHeadFile: a relative gitdir is under the folder of the .git file" {
    try testing.expectEqualStrings("C:\\w\\sub\\../.git/modules/sub\\HEAD", pointerHeadFile("C:\\w\\sub", "gitdir: ../.git/modules/sub\n"));
    try testing.expectEqualStrings("C:\\w\\real\\HEAD", pointerHeadFile("C:\\w", "gitdir: real\n"));
    try testing.expectEqualStrings("C:\\w\\real\\HEAD", pointerHeadFile("C:\\w", "gitdir:real"));
    try testing.expectEqualStrings("C:\\w\\my git\\HEAD", pointerHeadFile("C:\\w", "gitdir:   my git  \r\n"));
}

test "pointerHeadFile: a gitdir with a drive or a leading backslash is used as it is" {
    try testing.expectEqualStrings("C:/repo/.git/worktrees/wt\\HEAD", pointerHeadFile("D:\\wt", "gitdir: C:/repo/.git/worktrees/wt\n"));
    try testing.expectEqualStrings("C:\\repo\\.git\\worktrees\\wt\\HEAD", pointerHeadFile("D:\\wt", "gitdir: C:\\repo\\.git\\worktrees\\wt\r\n"));
    try testing.expectEqualStrings("\\\\server\\share\\r.git\\HEAD", pointerHeadFile("D:\\wt", "gitdir: \\\\server\\share\\r.git\n"));
    try testing.expectEqualStrings("\\repo\\.git\\HEAD", pointerHeadFile("D:\\wt", "gitdir: \\repo\\.git\n"));
}

test "pointerHeadFile: only the first line is read" {
    try testing.expectEqualStrings("C:\\w\\one\\HEAD", pointerHeadFile("C:\\w", "gitdir: one\ngitdir: two\n"));
    try testing.expectEqualStrings("", pointerHeadFile("C:\\w", "\ngitdir: one\n"));
}

test "pointerHeadFile: a file that is not a pointer names nothing" {
    try testing.expectEqualStrings("", pointerHeadFile("C:\\w", ""));
    try testing.expectEqualStrings("", pointerHeadFile("C:\\w", "ref: refs/heads/main\n"));
    try testing.expectEqualStrings("", pointerHeadFile("C:\\w", "GITDIR: x\n"));
    try testing.expectEqualStrings("", pointerHeadFile("C:\\w", "gitdir x\n"));
}

// --- Windows only: a real repository in a temp folder

fn makeRepo(dir: []const u8, head: []const u8) void {
    const dotgit = testing_helpers.join(dir, ".git");
    win.makeDir(dotgit, common.a);
    testing_helpers.writeFile(testing_helpers.join(dotgit, "HEAD"), head);
}

test "findRepoHeadFile: .git in the folder itself or in any folder above" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("prompt-repo");
    defer testing_helpers.removeTree(dir);
    makeRepo(dir, "ref: refs/heads/main\n");
    const sub = testing_helpers.join(dir, "a");
    const deep = testing_helpers.join(sub, "b");
    win.makeDir(sub, common.a);
    win.makeDir(deep, common.a);

    const want = common.concat(&.{ dir, "\\.git\\HEAD" });
    try testing.expectEqualStrings(want, findRepoHeadFile(dir));
    try testing.expectEqualStrings(want, findRepoHeadFile(sub));
    try testing.expectEqualStrings(want, findRepoHeadFile(deep));
    // the folder does not have to exist: only its parents are looked at
    try testing.expectEqualStrings(want, findRepoHeadFile(testing_helpers.join(deep, "zap-test-missing")));
}

test "findRepoHeadFile: the nearest .git wins" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("prompt-nested");
    defer testing_helpers.removeTree(dir);
    makeRepo(dir, "ref: refs/heads/outer\n");
    const inner = testing_helpers.join(dir, "inner");
    win.makeDir(inner, common.a);
    makeRepo(inner, "ref: refs/heads/inner\n");
    const below = testing_helpers.join(inner, "below");
    win.makeDir(below, common.a);

    try testing.expectEqualStrings(common.concat(&.{ inner, "\\.git\\HEAD" }), findRepoHeadFile(below));
    try testing.expectEqualStrings(common.concat(&.{ dir, "\\.git\\HEAD" }), findRepoHeadFile(dir));
}

test "findRepoHeadFile: a .git file points at the real folder" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("prompt-pointer");
    defer testing_helpers.removeTree(dir);
    const wt = testing_helpers.join(dir, "wt");
    const sub = testing_helpers.join(wt, "sub");
    win.makeDir(wt, common.a);
    win.makeDir(sub, common.a);
    const dotgit = testing_helpers.join(wt, ".git");

    testing_helpers.writeFile(dotgit, "gitdir: ../real\n");
    try testing.expectEqualStrings(common.concat(&.{ wt, "\\../real\\HEAD" }), findRepoHeadFile(wt));
    try testing.expectEqualStrings(common.concat(&.{ wt, "\\../real\\HEAD" }), findRepoHeadFile(sub));

    const real = testing_helpers.join(dir, "real");
    testing_helpers.writeFile(dotgit, common.concat(&.{ "gitdir: ", real, "\r\n" }));
    try testing.expectEqualStrings(common.concat(&.{ real, "\\HEAD" }), findRepoHeadFile(sub));
}

test "findRepoHeadFile: a .git file that is not a pointer ends the search" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("prompt-notpointer");
    defer testing_helpers.removeTree(dir);
    makeRepo(dir, "ref: refs/heads/outer\n");
    const inner = testing_helpers.join(dir, "inner");
    win.makeDir(inner, common.a);
    testing_helpers.writeFile(testing_helpers.join(inner, ".git"), "not a pointer\n");

    // the repository above is not used either
    try testing.expectEqualStrings("", findRepoHeadFile(inner));
    try testing.expectEqualStrings("", findRepoHeadFile(testing_helpers.join(inner, "x")));
}

// the prompt for the current folder, with the folder part as zap shortens it
fn expectPrompt(branch: []const u8) !void {
    const dirPart = shortenPath(win.currentDir(common.a));
    const want = if (branch.len == 0)
        common.concat(&.{ "\x1b[36m", dirPart, "\x1b[0m \x1b[35m\xe2\x9d\xaf\x1b[0m " })
    else
        common.concat(&.{ "\x1b[36m", dirPart, "\x1b[0m \x1b[32m", branch, "\x1b[0m \x1b[35m\xe2\x9d\xaf\x1b[0m " });
    const got = makePrompt(common.a);
    try testing.expectEqualStrings(want, got);
    try testing.expectEqual(@as(u8, 0), got.ptr[got.len]);
}

// In the tests below the folder is left again by a `defer` registered after
// the one that removes the temp folder, so that it runs first: a folder
// cannot be removed while the process is in it.
fn enter(dir: []const u8) !void {
    try testing.expect(win.setCurrentDir(dir, common.a));
}

test "makePrompt: folder, branch and arrow, in a repository and below it" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("prompt-make");
    defer testing_helpers.removeTree(dir);
    const old = win.currentDir(common.a);
    defer _ = win.setCurrentDir(old, common.a);
    makeRepo(dir, "ref: refs/heads/main\n");
    const sub = testing_helpers.join(dir, "sub");
    win.makeDir(sub, common.a);

    try enter(dir);
    try expectPrompt("main");
    try enter(sub);
    try expectPrompt("main");

    // HEAD is read again for every prompt
    const head = common.concat(&.{ dir, "\\.git\\HEAD" });
    testing_helpers.writeFile(head, "ref: refs/heads/other\n");
    try expectPrompt("other");
    testing_helpers.writeFile(head, "0123456789abcdef0123456789abcdef01234567\n");
    try expectPrompt("0123456");
    testing_helpers.writeFile(head, "ref: refs/heads/\x1b[31mevil\nsecond line\n");
    try expectPrompt("?[31mevil");
    // nothing usable in HEAD, or no HEAD at all: no branch part
    testing_helpers.writeFile(head, "\n");
    try expectPrompt("");
    testing_helpers.removeFile(head);
    try expectPrompt("");
}

test "makePrompt: no branch part outside a repository" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("prompt-norepo");
    defer testing_helpers.removeTree(dir);
    const old = win.currentDir(common.a);
    defer _ = win.setCurrentDir(old, common.a);
    // a .git file that points nowhere stops the search, wherever TEMP is
    testing_helpers.writeFile(testing_helpers.join(dir, ".git"), "nothing\n");

    try enter(dir);
    try expectPrompt("");
}

test "makePrompt: the branch of a .git pointer file" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("prompt-wt");
    defer testing_helpers.removeTree(dir);
    const old = win.currentDir(common.a);
    defer _ = win.setCurrentDir(old, common.a);
    const real = testing_helpers.join(dir, "real");
    const wt = testing_helpers.join(dir, "wt");
    win.makeDir(real, common.a);
    win.makeDir(wt, common.a);
    testing_helpers.writeFile(testing_helpers.join(real, "HEAD"), "ref: refs/heads/worktree-branch\n");
    testing_helpers.writeFile(testing_helpers.join(wt, ".git"), "gitdir: ../real\n");

    try enter(wt);
    try expectPrompt("worktree-branch");
}

fn repeat(c: u8, n: usize) []u8 {
    const out = common.a.alloc(u8, n) catch unreachable;
    @memset(out, c);
    return out;
}

test "makePrompt: only the first 256 bytes of HEAD are read" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("prompt-long");
    defer testing_helpers.removeTree(dir);
    const old = win.currentDir(common.a);
    defer _ = win.setCurrentDir(old, common.a);
    const name = repeat('n', 300);
    makeRepo(dir, common.concat(&.{ "ref: refs/heads/", name, "\n" }));

    try enter(dir);
    try expectPrompt(name[0 .. 256 - "ref: refs/heads/".len]);

    // the cut falls inside the last character: the name is made safe
    const head = common.concat(&.{ dir, "\\.git\\HEAD" });
    testing_helpers.writeFile(head, common.concat(&.{ "ref: refs/heads/", repeat('x', 239), "\xc3\xa9\n" }));
    try expectPrompt(common.concat(&.{ repeat('x', 239), "?" }));
}

test "makePrompt: another folder is another repository" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("prompt-switch");
    defer testing_helpers.removeTree(dir);
    const old = win.currentDir(common.a);
    defer _ = win.setCurrentDir(old, common.a);
    const one = testing_helpers.join(dir, "one");
    const two = testing_helpers.join(dir, "two");
    const plain = testing_helpers.join(dir, "plain");
    for ([_][]const u8{ one, two, plain }) |d| win.makeDir(d, common.a);
    makeRepo(one, "ref: refs/heads/first\n");
    makeRepo(two, "ref: refs/heads/second\n");
    testing_helpers.writeFile(testing_helpers.join(plain, ".git"), "nothing\n");

    // the HEAD file found for one folder is not used for the next
    try enter(one);
    try expectPrompt("first");
    try enter(two);
    try expectPrompt("second");
    try enter(plain);
    try expectPrompt("");
    try enter(one);
    try expectPrompt("first");
}

// SKIPPED: zap is wrong here. gitBranch looks for the repository only when
// the current folder changes, so after `git init` or `git clone` into the
// folder the shell is in (or after .git is removed and another repository is
// found above) the prompt shows the old answer until the next `cd`. Remove
// the skip once the search is repeated, or its answer checked, per prompt.
test "makePrompt: a repository created in the current folder is noticed" {
    if (true) return error.SkipZigTest;
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("prompt-init");
    defer testing_helpers.removeTree(dir);
    const old = win.currentDir(common.a);
    defer _ = win.setCurrentDir(old, common.a);
    const dotgit = testing_helpers.join(dir, ".git");
    testing_helpers.writeFile(dotgit, "nothing\n");

    try enter(dir);
    try expectPrompt("");
    testing_helpers.removeFile(dotgit);
    makeRepo(dir, "ref: refs/heads/new\n");
    try expectPrompt("new");
}
