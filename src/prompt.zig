// zap-zig — prompt implementation
// dir is shortened (home -> ~, deep paths -> last 2 components);
// git branch is read straight from .git/HEAD — the git executable never runs.
const std = @import("std");
const win = @import("win.zig");
const common = @import("common.zig");

fn shortenPath(cwd: []const u8) []const u8 {
    const home = common.homeDir();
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
                cut = std.mem.lastIndexOfScalar(u8, rest[0..limit - 1], '\\');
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
            const content = win.readFileAlloc(dotgit, common.a) orelse return "";
            const line = common.trim(content);
            if (std.mem.startsWith(u8, line, "gitdir:")) {
                var gd = common.trim(line["gitdir:".len..]);
                if (gd.len != 0 and gd[0] != '\\' and !(gd.len > 1 and gd[1] == ':'))
                    gd = common.concat(&.{ dir, "\\", gd });
                return common.concat(&.{ gd, "\\HEAD" });
            }
            return "";
        }
        const slash = std.mem.lastIndexOfAny(u8, dir, "\\/") orelse return "";
        if (slash == 0) return "";
        dir = dir[0..slash];
    }
}

fn gitBranch(cwd: []const u8) []const u8 {
    const S = struct {
        var cachedCwd: []const u8 = "";
        var cachedHead: []const u8 = "";
    };
    if (!std.mem.eql(u8, cwd, S.cachedCwd)) {
        S.cachedCwd = common.a.dupe(u8, cwd) catch unreachable;
        S.cachedHead = findRepoHeadFile(cwd);
    }
    if (S.cachedHead.len == 0) return "";
    const content = win.readFileAlloc(S.cachedHead, common.a) orelse return "";
    const line = common.trim(content);
    if (std.mem.startsWith(u8, line, "ref: refs/heads/")) return line["ref: refs/heads/".len..];
    if (std.mem.startsWith(u8, line, "ref: ")) return line["ref: ".len..];
    if (line.len >= 7) return line[0..7]; // detached: short sha
    return "";
}

pub fn makePrompt(alloc: std.mem.Allocator) [:0]const u8 {
    const cwd = win.currentDir(alloc);
    const p = common.concat(&.{ "\x1b[36m", shortenPath(cwd), "\x1b[0m" });
    const branch = gitBranch(cwd);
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
