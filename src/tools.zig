// zap — what npm, git, dotnet, claude and the like expect as their next word,
// for completion. Nothing here runs a program: the words are either listed
// below or read from package.json and the .git folder.
//
// The word lists are in the order people use them. When a few letters fit
// several, the first one is what is suggested in grey.
const std = @import("std");
const common = @import("common.zig");

const List = common.List;
const eql = common.ciEql;

// Files a word may name besides the listed words.
pub const Files = enum {
    any,
    none,
    projects, // .csproj, .sln and the like, and folders on the way to one
    sources, // .cs, and folders
};

pub const Want = struct {
    words: []const []const u8 = &.{},
    scripts: bool = false, // package.json's
    bins: bool = false, // programs in node_modules\.bin
    branches: enum { none, checkout, all } = .none,
    files: Files = .none,
    // the folder an option such as --prefix names: only its package.json counts
    dir: []const u8 = "",
};

// What `command` takes after `args`; `typed` is the word so far. null: not a
// command listed here, or nothing is known about this place: any file.
pub fn want(command: []const u8, args: []const []const u8, typed: []const u8) ?Want {
    const name = bareName(command);
    for (tools) |t| {
        if (eql(name, t.name)) return t.want(args, typed);
    }
    return null;
}

const Tool = struct { name: []const u8, want: *const fn (args: []const []const u8, typed: []const u8) ?Want };
const tools = [_]Tool{
    .{ .name = "git", .want = git },
    .{ .name = "npm", .want = npm },
    .{ .name = "pnpm", .want = pnpm },
    .{ .name = "yarn", .want = pnpm },
    .{ .name = "bun", .want = bun },
    .{ .name = "npx", .want = npx },
    .{ .name = "dotnet", .want = dotnet },
    .{ .name = "claude", .want = claude },
    .{ .name = "vite", .want = vite },
};

// "npm.cmd" is npm
fn bareName(command: []const u8) []const u8 {
    if (command.len > 4) {
        const ext = command[command.len - 4 ..];
        if (eql(ext, ".cmd") or eql(ext, ".exe")) return command[0 .. command.len - 4];
    }
    return command;
}

fn isOption(word: []const u8) bool {
    return word.len != 0 and word[0] == '-';
}

fn isOneOf(word: []const u8, words: []const []const u8) bool {
    for (words) |w| {
        if (std.mem.eql(u8, word, w)) return true;
    }
    return false;
}

// how many words there are that are not options, nor the value of one
fn positionals(args: []const []const u8, valued: []const []const u8) usize {
    var n: usize = 0;
    var rest = args;
    while (verbAt(rest, valued)) |at| {
        n += 1;
        rest = rest[at + 1 ..];
    }
    return n;
}

// the value of the last of `options` in `args`, as "--x value" or "--x=value"
fn valueOf(args: []const []const u8, options: []const []const u8) []const u8 {
    var value: []const u8 = "";
    for (args, 0..) |arg, i| {
        for (options) |o| {
            if (!std.mem.startsWith(u8, arg, o)) continue;
            if (arg.len == o.len) {
                if (i + 1 < args.len) value = args[i + 1];
            } else if (arg[o.len] == '=') value = arg[o.len + 1 ..];
        }
    }
    return value;
}

fn last(args: []const []const u8) []const u8 {
    return if (args.len == 0) "" else args[args.len - 1];
}

// Where the first word that is not an option is: the subcommand. `valued`
// are the options whose value is the next word.
fn verbAt(args: []const []const u8, valued: []const []const u8) ?usize {
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (isOneOf(args[i], valued)) i += 1 else if (!isOption(args[i])) return i;
    }
    return null;
}

// --- git -----------------------------------------------------------------------

const gitVerbs = [_][]const u8{
    "status",   "add",       "commit", "push",     "pull",  "checkout", "switch",      "diff",     "log",
    "branch",   "fetch",     "merge",  "rebase",   "stash", "restore",  "reset",       "show",     "clone",
    "init",     "remote",    "tag",    "worktree", "blame", "revert",   "cherry-pick", "rm",       "mv",
    "clean",    "config",    "bisect", "reflog",   "grep",  "describe", "submodule",   "shortlog", "apply",
    "ls-files", "rev-parse", "help",
};
const gitFlags = [_]struct { verb: []const u8, flags: []const []const u8 }{
    .{ .verb = "status", .flags = &.{ "--short", "--branch", "--ignored" } },
    .{ .verb = "add", .flags = &.{ "--all", "--patch", "--update", "--force", "--dry-run" } },
    .{ .verb = "commit", .flags = &.{ "--message", "--amend", "--all", "--no-edit", "--no-verify", "--fixup", "--allow-empty", "--verbose" } },
    .{ .verb = "push", .flags = &.{ "--set-upstream", "--force-with-lease", "--force", "--tags", "--delete", "--dry-run" } },
    .{ .verb = "pull", .flags = &.{ "--rebase", "--ff-only", "--no-rebase", "--autostash" } },
    .{ .verb = "diff", .flags = &.{ "--staged", "--stat", "--name-only", "--cached", "--word-diff", "--ignore-all-space" } },
    .{ .verb = "log", .flags = &.{ "--oneline", "--graph", "--all", "--stat", "--patch", "--decorate", "--follow", "--author", "--since" } },
    .{ .verb = "branch", .flags = &.{ "--all", "--delete", "--move", "--remotes", "--show-current", "--merged", "--no-merged" } },
    .{ .verb = "checkout", .flags = &.{ "--ours", "--theirs", "--track", "--detach" } },
    .{ .verb = "switch", .flags = &.{ "--create", "--detach", "--discard-changes", "--track" } },
    .{ .verb = "fetch", .flags = &.{ "--all", "--prune", "--tags" } },
    .{ .verb = "merge", .flags = &.{ "--abort", "--continue", "--no-ff", "--squash", "--ff-only" } },
    .{ .verb = "rebase", .flags = &.{ "--continue", "--abort", "--interactive", "--skip", "--onto", "--autostash" } },
    .{ .verb = "reset", .flags = &.{ "--hard", "--soft", "--mixed" } },
    .{ .verb = "restore", .flags = &.{ "--staged", "--source", "--worktree" } },
    .{ .verb = "stash", .flags = &.{ "--include-untracked", "--keep-index", "--message" } },
    .{ .verb = "clean", .flags = &.{ "--force", "--dry-run" } },
    .{ .verb = "clone", .flags = &.{ "--depth", "--branch", "--recurse-submodules" } },
    .{ .verb = "cherry-pick", .flags = &.{ "--continue", "--abort", "--skip", "--no-commit" } },
};

fn git(args: []const []const u8, typed: []const u8) ?Want {
    const valued = [_][]const u8{ "-C", "-c", "--git-dir", "--work-tree" };
    if (isOneOf(last(args), &valued)) return null;
    const at = verbAt(args, &valued) orelse {
        if (isOption(typed)) return .{ .words = &.{ "--version", "--help", "--no-pager" } };
        return .{ .words = &gitVerbs };
    };
    const verb = args[at];
    const rest = args[at + 1 ..];
    // after -- there are only files
    if (isOneOf("--", rest)) return null;
    if (isOption(typed)) {
        for (gitFlags) |f| {
            if (std.mem.eql(u8, f.verb, verb)) return .{ .words = f.flags };
        }
        return .{};
    }
    // the name of a branch that is not there yet
    if (isOneOf(verb, &.{ "switch", "checkout" }) and isOneOf(last(rest), &.{ "-b", "-B", "-c", "-C", "--create", "--orphan" })) return .{};
    if (std.mem.eql(u8, verb, "branch") and rest.len == 0) return .{};
    if (isOneOf(verb, &.{ "switch", "checkout" })) return .{ .branches = .checkout, .files = if (verb[0] == 'c') .any else .none };
    if (isOneOf(verb, &.{ "merge", "rebase", "cherry-pick", "branch" })) return .{ .branches = .all };
    if (isOneOf(verb, &.{ "diff", "log", "show", "reset" })) return .{ .branches = .all, .files = .any };
    if (isOneOf(verb, &.{ "push", "pull", "fetch" })) {
        return if (positionals(rest, &.{}) == 0) .{ .words = &.{ "origin", "upstream" } } else .{ .branches = .checkout };
    }
    if (rest.len == 0) {
        if (std.mem.eql(u8, verb, "stash")) return .{ .words = &.{ "pop", "push", "list", "apply", "drop", "show", "clear" } };
        if (std.mem.eql(u8, verb, "remote")) return .{ .words = &.{ "add", "remove", "set-url", "get-url", "rename", "show", "prune" } };
        if (std.mem.eql(u8, verb, "worktree")) return .{ .words = &.{ "add", "list", "remove", "prune", "move" } };
        if (std.mem.eql(u8, verb, "help")) return .{ .words = &gitVerbs };
    }
    return .{ .files = .any };
}

// --- npm and its relatives -------------------------------------------------------

const npmVerbs = [_][]const u8{
    "run",   "install", "start",  "test",   "ci",      "init",    "update", "uninstall", "outdated", "audit",
    "exec",  "list",    "view",   "create", "publish", "version", "link",   "pack",      "login",    "cache",
    "prune", "dedupe",  "config", "help",   "why",     "explain", "root",
};
// pnpm, yarn and bun
const pnpmVerbs = [_][]const u8{
    "run",      "add", "install", "remove",  "dlx",   "x",    "test", "start", "exec", "create", "init", "update",
    "outdated", "why", "link",    "publish", "audit", "list", "help",
};
const npmFlags = [_][]const u8{ "--save-dev", "--global", "--force", "--legacy-peer-deps", "--workspace", "--workspaces", "--silent", "--production", "--version", "--help" };

fn npm(args: []const []const u8, typed: []const u8) ?Want {
    return node(args, typed, false, .none);
}

// these run a script without `run` too
fn pnpm(args: []const []const u8, typed: []const u8) ?Want {
    return node(args, typed, true, .none);
}

// ... and bun a file
fn bun(args: []const []const u8, typed: []const u8) ?Want {
    return node(args, typed, true, .any);
}

fn node(args: []const []const u8, typed: []const u8, scriptsAsVerbs: bool, runs: Files) ?Want {
    // what follows -- is the script's own business
    if (isOneOf("--", args)) return null;
    const valued = [_][]const u8{ "--prefix", "-C", "--dir", "--cwd", "--workspace", "-w", "--filter", "-F" };
    // a workspace is often named after its folder; when it is not, there is no
    // package.json there and so nothing wrong is offered
    const dir = valueOf(args, &valued);
    if (isOneOf(last(args), &valued)) return null;
    if (isOption(typed)) return .{ .words = &npmFlags };
    const at = verbAt(args, &valued) orelse return .{
        .words = if (scriptsAsVerbs) &pnpmVerbs else &npmVerbs,
        .scripts = scriptsAsVerbs,
        .files = runs,
        .dir = dir,
    };
    const isRun = isOneOf(args[at], &.{ "run", "run-script" });
    if (isRun and positionals(args[at + 1 ..], &valued) == 0) return .{ .scripts = true, .files = runs, .dir = dir };
    if (isOneOf(args[at], &.{ "exec", "x", "dlx" }) and positionals(args[at + 1 ..], &valued) == 0) return .{ .bins = true };
    return .{ .files = .any };
}

fn npx(args: []const []const u8, typed: []const u8) ?Want {
    const at = verbAt(args, &.{ "-p", "--package" }) orelse {
        if (isOption(typed)) return .{ .words = &.{ "--yes", "--package", "--no-install" } };
        return .{ .bins = true };
    };
    // the program it runs may be one of the tools here
    return want(args[at], args[at + 1 ..], typed);
}

fn vite(args: []const []const u8, typed: []const u8) ?Want {
    if (isOneOf(last(args), &.{ "--config", "-c", "--outDir" })) return null;
    if (isOption(typed)) return .{ .words = &.{ "--host", "--port", "--open", "--mode", "--strictPort", "--force", "--config", "--base", "--debug", "--outDir", "--sourcemap", "--watch" } };
    if (args.len == 0) return .{ .words = &.{ "dev", "build", "preview", "optimize" }, .files = .any };
    return null;
}

// --- dotnet ------------------------------------------------------------------------

const dotnetVerbs = [_][]const u8{
    "run",  "build", "watch",  "test", "restore", "publish", "new",       "add",     "clean",        "tool",     "ef",
    "sln",  "list",  "remove", "pack", "format",  "nuget",   "reference", "package", "user-secrets", "workload", "dev-certs",
    "help",
};
const dotnetFlags = [_][]const u8{ "--project", "--configuration", "--no-build", "--no-restore", "--launch-profile", "--framework", "--runtime", "--output", "--verbosity", "--no-launch-profile", "--self-contained", "--filter", "--help" };
const configurations = [_][]const u8{ "Debug", "Release" };
const templates = [_][]const u8{ "console", "webapi", "web", "classlib", "react", "blazor", "mvc", "webapp", "worker", "xunit", "nunit", "mstest", "sln", "gitignore", "editorconfig", "globaljson", "tool-manifest", "list" };

fn dotnet(args: []const []const u8, typed: []const u8) ?Want {
    // what follows -- goes to the program that is run
    if (isOneOf("--", args)) return null;
    const before = last(args);
    if (isOneOf(before, &.{ "--project", "--startup-project" })) return .{ .files = .projects };
    if (isOneOf(before, &.{ "--configuration", "-c" })) return .{ .words = &configurations };
    if (isOneOf(before, &.{ "--verbosity", "-v" })) return .{ .words = &.{ "quiet", "minimal", "normal", "detailed", "diagnostic" } };
    if (isOneOf(before, &.{ "--output", "-o" })) return null;
    if (isOneOf(before, &.{ "--framework", "-f", "--runtime", "-r", "--launch-profile", "-lp", "--filter" })) return .{};

    const valued = [_][]const u8{ "--project", "--configuration", "-c", "--framework", "-f", "--launch-profile", "-lp" };
    const at = verbAt(args, &valued) orelse {
        if (isOption(typed)) return .{ .words = &.{ "--version", "--info", "--list-sdks", "--list-runtimes", "--help" } };
        // `dotnet app.dll` runs it, but is not what a letter or two are for
        return .{ .words = &dotnetVerbs };
    };
    const verb = args[at];
    const rest = args[at + 1 ..];
    if (std.mem.eql(u8, verb, "watch") and positionals(rest, &valued) == 0) {
        if (isOption(typed)) return .{ .words = &(.{ "--no-hot-reload", "--non-interactive" } ++ dotnetFlags) };
        return .{ .words = &.{ "run", "test", "build" } };
    }
    if (isOption(typed)) return .{ .words = &dotnetFlags };
    if (std.mem.eql(u8, verb, "run")) return .{ .files = .sources };
    if (isOneOf(verb, &.{ "build", "test", "restore", "publish", "clean", "pack", "format" })) return .{ .files = .projects };
    if (std.mem.eql(u8, verb, "new")) return if (rest.len == 0) .{ .words = &templates } else .{ .files = .any };
    if (isOneOf(verb, &.{ "add", "list", "remove" })) return .{ .words = &.{ "package", "reference" }, .files = .projects };
    if (std.mem.eql(u8, verb, "sln")) {
        const sub = isOneOf("add", rest) or isOneOf("remove", rest);
        return .{ .words = if (sub) &.{} else &.{ "add", "list", "remove", "migrate" }, .files = .projects };
    }
    if (rest.len == 0) {
        if (std.mem.eql(u8, verb, "ef")) return .{ .words = &.{ "database", "migrations", "dbcontext" } };
        if (std.mem.eql(u8, verb, "tool")) return .{ .words = &.{ "install", "restore", "list", "update", "uninstall", "run" } };
        if (std.mem.eql(u8, verb, "user-secrets")) return .{ .words = &.{ "set", "list", "init", "remove", "clear" } };
    }
    if (std.mem.eql(u8, verb, "ef") and rest.len == 1) {
        if (std.mem.eql(u8, rest[0], "database")) return .{ .words = &.{ "update", "drop" } };
        if (std.mem.eql(u8, rest[0], "migrations")) return .{ .words = &.{ "add", "list", "remove", "script" } };
    }
    return .{ .files = .any };
}

pub fn fits(files: Files, name: []const u8) bool {
    const wanted: []const []const u8 = switch (files) {
        .any => return true,
        .none => return false,
        .projects => &.{ ".csproj", ".sln", ".slnx", ".slnf", ".fsproj", ".vbproj" },
        .sources => &.{".cs"},
    };
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return false;
    for (wanted) |ext| {
        if (eql(name[dot..], ext)) return true;
    }
    return false;
}

// --- claude ------------------------------------------------------------------------

const claudeVerbs = [_][]const u8{ "mcp", "agents", "update", "doctor", "plugin", "auth", "install", "attach", "logs", "import", "respawn", "purge", "auto-mode" };
const claudeFlags = [_][]const u8{
    "--continue",     "--resume",   "--print",        "--model", "--permission-mode",      "--dangerously-skip-permissions",
    "--add-dir",      "--worktree", "--effort",       "--name",  "--background",           "--verbose",
    "--mcp-config",   "--settings", "--allowedTools", "--agent", "--append-system-prompt", "--output-format",
    "--fork-session", "--from-pr",  "--ide",          "--debug", "--chrome",               "--version",
    "--help",
};

fn claude(args: []const []const u8, typed: []const u8) ?Want {
    const before = last(args);
    if (std.mem.eql(u8, before, "--model")) return .{ .words = &.{ "opus", "sonnet", "haiku" } };
    if (std.mem.eql(u8, before, "--effort")) return .{ .words = &.{ "low", "medium", "high", "xhigh", "max" } };
    if (std.mem.eql(u8, before, "--permission-mode")) return .{ .words = &.{ "plan", "acceptEdits", "auto", "default", "bypassPermissions" } };
    if (std.mem.eql(u8, before, "--output-format")) return .{ .words = &.{ "text", "json", "stream-json" } };
    if (isOneOf(before, &.{ "--add-dir", "--mcp-config", "--settings" })) return null;
    if (isOption(typed)) return .{ .words = &claudeFlags };
    if (args.len == 0) return .{ .words = &claudeVerbs };
    if (args.len == 1 and std.mem.eql(u8, before, "mcp")) return .{ .words = &.{ "list", "add", "remove", "get", "add-json", "serve" } };
    // a prompt, as likely as not: it may name a file
    return .{ .files = .any };
}

// --- package.json ----------------------------------------------------------------------

// The names under "scripts", those started most often first, then in the
// file's own order. Allocated with `alloc`, an arena.
pub fn scriptNames(alloc: std.mem.Allocator, json: []const u8) []const []const u8 {
    const bom = "\xef\xbb\xbf";
    const text = if (std.mem.startsWith(u8, json, bom)) json[bom.len..] else json;
    const root = std.json.parseFromSliceLeaky(std.json.Value, alloc, text, .{}) catch return &.{};
    if (root != .object) return &.{};
    const scripts = root.object.get("scripts") orelse return &.{};
    if (scripts != .object) return &.{};
    const keys = scripts.object.keys();
    const out = alloc.alloc([]const u8, keys.len) catch return &.{};
    var n: usize = 0;
    const usual = [_][]const u8{ "dev", "start", "build", "test", "lint", "preview" };
    for (usual) |u| {
        for (keys) |k| {
            if (!std.mem.eql(u8, k, u)) continue;
            out[n] = k;
            n += 1;
        }
    }
    for (keys) |k| {
        if (isOneOf(k, &usual)) continue;
        out[n] = k;
        n += 1;
    }
    return out;
}

// --- .git ---------------------------------------------------------------------------------

// One line of packed-refs: "<sha> refs/heads/main"
pub fn packedRef(line: []const u8) ?[]const u8 {
    if (line.len == 0 or line[0] == '#' or line[0] == '^') return null;
    const space = std.mem.indexOfScalar(u8, line, ' ') orelse return null;
    return common.trim(line[space + 1 ..]);
}

// --- tests -------------------------------------------------------------------

const testing = std.testing;

fn firstWord(w: ?Want) []const u8 {
    const x = w orelse return "(files)";
    return if (x.words.len == 0) "(none)" else x.words[0];
}

test "want: a command that is not listed takes files" {
    try testing.expect(want("code", &.{}, "s") == null);
    try testing.expect(want("gitx", &.{}, "s") == null);
}

test "want: the first word of a tool is a subcommand, never a file" {
    for ([_][]const u8{ "git", "npm", "pnpm", "dotnet", "claude", "NPM.CMD", "git.exe" }) |tool| {
        const w = want(tool, &.{}, "s").?;
        try testing.expect(w.words.len != 0);
        try testing.expectEqual(Files.none, w.files);
    }
}

test "want: npm run takes a script, and what follows it anything" {
    try testing.expect(want("npm", &.{"run"}, "").?.scripts);
    try testing.expect(want("npm", &.{ "--silent", "run" }, "d").?.scripts);
    try testing.expect(!want("npm", &.{ "run", "dev" }, "").?.scripts);
    try testing.expect(want("npm", &.{ "run", "-w", "web" }, "d").?.scripts);
    try testing.expectEqualStrings("web", want("npm", &.{ "--prefix", "web", "run" }, "d").?.dir);
    try testing.expectEqualStrings("web", want("npm", &.{ "--prefix=web", "run" }, "d").?.dir);
    try testing.expectEqualStrings("", want("npm", &.{"run"}, "d").?.dir);
    try testing.expect(want("npm", &.{ "run", "dev", "--" }, "--h") == null);
    try testing.expect(!want("npm", &.{}, "d").?.scripts);
    try testing.expect(want("pnpm", &.{}, "d").?.scripts);
    try testing.expectEqual(Files.any, want("npm", &.{"install"}, "").?.files);
}

test "want: pnpm, yarn and bun have words of their own, and bun runs files" {
    for ([_][]const u8{ "pnpm", "yarn", "bun" }) |tool| {
        try testing.expect(isOneOf("add", want(tool, &.{}, "a").?.words));
    }
    try testing.expectEqual(Files.any, want("bun", &.{"run"}, "i").?.files);
    try testing.expectEqual(Files.none, want("pnpm", &.{"run"}, "i").?.files);
}

test "want: npx takes a program, then what that program takes" {
    try testing.expect(want("npx", &.{}, "v").?.bins);
    try testing.expectEqualStrings("dev", firstWord(want("npx", &.{"vite"}, "d")));
}

test "want: git" {
    try testing.expectEqualStrings("status", firstWord(want("git", &.{}, "s")));
    try testing.expectEqualStrings("status", firstWord(want("git", &.{ "-C", "..\\x" }, "s")));
    try testing.expect(want("git", &.{"-C"}, "s") == null);
    try testing.expect(want("git", &.{"switch"}, "m").?.branches == .checkout);
    try testing.expect(want("git", &.{"merge"}, "m").?.branches == .all);
    try testing.expectEqual(Files.any, want("git", &.{"add"}, "s").?.files);
    try testing.expectEqualStrings("--message", firstWord(want("git", &.{"commit"}, "--")));
    try testing.expectEqualStrings("origin", firstWord(want("git", &.{"push"}, "")));
    try testing.expect(want("git", &.{ "push", "-u", "origin" }, "").?.branches == .checkout);
    try testing.expect(want("git", &.{ "checkout", "--" }, "s") == null);
    // a new branch has no name yet
    try testing.expect(want("git", &.{ "checkout", "-b" }, "f").?.branches == .none);
    try testing.expect(want("git", &.{"branch"}, "f").?.branches == .none);
    try testing.expect(want("git", &.{ "branch", "-d" }, "f").?.branches == .all);
}

test "want: dotnet" {
    try testing.expectEqualStrings("run", firstWord(want("dotnet", &.{}, "r")));
    try testing.expectEqualStrings("run", firstWord(want("dotnet", &.{"watch"}, "")));
    try testing.expectEqual(Files.projects, want("dotnet", &.{ "run", "--project" }, "").?.files);
    try testing.expectEqual(Files.projects, want("dotnet", &.{"build"}, "").?.files);
    try testing.expectEqualStrings("Debug", firstWord(want("dotnet", &.{ "build", "-c" }, "")));
    try testing.expectEqualStrings("--project", firstWord(want("dotnet", &.{"run"}, "--p")));
    try testing.expect(want("dotnet", &.{ "run", "--" }, "x") == null);
    try testing.expectEqualStrings("run", firstWord(want("dotnet", &.{ "watch", "--project", "Api" }, "r")));
}

test "want: claude" {
    try testing.expectEqualStrings("--continue", firstWord(want("claude", &.{}, "--c")));
    try testing.expectEqualStrings("opus", firstWord(want("claude", &.{"--model"}, "")));
    try testing.expectEqual(Files.none, want("claude", &.{}, "s").?.files);
}

test "fits" {
    try testing.expect(fits(.projects, "Shop.Api.csproj") and fits(.projects, "Shop.SLN"));
    try testing.expect(!fits(.projects, "Program.cs") and !fits(.projects, "README"));
    try testing.expect(fits(.any, "README") and !fits(.none, "README"));
}

test "scriptNames: the usual ones first, then the file's order" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const json = "\xef\xbb\xbf{\"name\":\"x\",\"scripts\":{\"deploy\":\"d\",\"build\":\"b\",\"dev\":\"vite\",\"api:run\":\"r\"}}";
    const got = scriptNames(arena.allocator(), json);
    try testing.expectEqual(@as(usize, 4), got.len);
    for ([_][]const u8{ "dev", "build", "deploy", "api:run" }, got) |w, g| try testing.expectEqualStrings(w, g);
}

test "scriptNames: anything else has none" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "", "{", "[]", "{}", "{\"scripts\":3}", "{\"scripts\":{}}" }) |json| {
        try testing.expectEqual(@as(usize, 0), scriptNames(arena.allocator(), json).len);
    }
}

test "packedRef" {
    try testing.expectEqualStrings("refs/heads/main", packedRef("0123abcd refs/heads/main\r").?);
    try testing.expect(packedRef("# pack-refs with: peeled") == null);
    try testing.expect(packedRef("^0123abcd") == null);
    try testing.expect(packedRef("") == null);
}
