// zap — what is in the folders on PATH, held in memory.
//
// "Is this a command?" is asked on every keystroke. Looking it up on disk
// takes five questions per PATH folder, hundreds in all for each letter of a
// name that is not complete yet. This lists the folders instead, on a thread
// of its own, and lists them again when one of them has changed.
//
// It only says what may be coloured, suggested or completed. What actually
// runs is decided by exec.resolveCommand, on disk.
const std = @import("std");
const win = @import("win.zig");
const common = @import("common.zig");

const a = common.a;

pub const exts = [_][]const u8{ ".com", ".exe", ".bat", ".cmd" };

const Index = struct {
    arena: std.heap.ArenaAllocator,
    // lower case: every file's name, and that of a program without its extension
    known: std.StringHashMapUnmanaged(void) = .empty,
    names: common.List([]const u8) = .{}, // programs, without extension, each once, sorted
    stamps: common.List(u64) = .{}, // when each folder last changed

    fn create() *Index {
        const self = a.create(Index) catch unreachable;
        self.* = .{ .arena = std.heap.ArenaAllocator.init(a) };
        return self;
    }

    fn destroy(self: *Index) void {
        self.arena.deinit();
        if (self.names.items.len != 0) a.free(self.names.items);
        if (self.stamps.items.len != 0) a.free(self.stamps.items);
        a.destroy(self);
    }

    fn add(self: *Index, name: []const u8) void {
        const alloc = self.arena.allocator();
        const lower = std.ascii.allocLowerString(alloc, name) catch unreachable;
        self.known.put(alloc, lower, {}) catch unreachable;
        const dot = std.mem.lastIndexOfScalar(u8, lower, '.') orelse return;
        for (exts) |e| {
            if (!std.mem.eql(u8, lower[dot..], e)) continue;
            // the same program further down PATH is the same name
            const slot = self.known.getOrPut(alloc, lower[0..dot]) catch unreachable;
            if (!slot.found_existing or self.isBare(lower[0..dot])) self.names.append(name[0..dot]);
            return;
        }
    }

    // a file without an extension took the slot, not a program
    fn isBare(self: *Index, lower: []const u8) bool {
        for (self.names.slice()) |n| {
            if (std.ascii.eqlIgnoreCase(n, lower)) return false;
        }
        return true;
    }

    fn sortNames(self: *Index) void {
        std.mem.sort([]const u8, self.names.slice(), {}, struct {
            fn less(_: void, x: []const u8, y: []const u8) bool {
                return std.ascii.lessThanIgnoreCase(x, y);
            }
        }.less);
    }
};

fn list(dirs: []const []const u8) *Index {
    const index = Index.create();
    for (dirs) |dir| {
        // the stamp first: a change during the listing is then seen next time
        index.stamps.append(win.changedAt(dir, a));
        const pattern = common.concat(&.{ dir, "*" });
        defer a.free(pattern);
        var it = win.FindIter.open(pattern, a) orelse continue;
        defer it.close();
        while (it.next()) |_| {
            if (!it.isDir()) index.add(it.name(index.arena.allocator()));
        }
    }
    index.sortNames();
    return index;
}

// A set of folders, its newest listing, and the thread that makes one.
const Scan = struct {
    dirs: common.List([]const u8) = .{},
    index: ?*Index = null, // only ever touched by the shell's own thread
    thread: ?std.Thread = null,
    done: std.atomic.Value(bool) = .init(false),
    fresh: ?*Index = null, // the thread's answer: read once `done` is set

    fn work(self: *Scan, old: ?[]const u64) void {
        if (old == null or self.changed(old.?)) self.fresh = list(self.dirs.slice());
        self.done.store(true, .release);
    }

    fn changed(self: *Scan, old: []const u64) bool {
        for (self.dirs.slice(), old) |dir, stamp| {
            if (win.changedAt(dir, a) != stamp) return true;
        }
        return false;
    }

    fn start(self: *Scan) void {
        self.collect();
        if (self.thread != null or self.dirs.len == 0) return;
        self.done.store(false, .monotonic);
        const old = if (self.index) |x| x.stamps.slice() else null;
        self.thread = std.Thread.spawn(.{}, work, .{ self, old }) catch null;
    }

    // take over what the thread found, if it is done
    fn collect(self: *Scan) void {
        const t = self.thread orelse return;
        if (!self.done.load(.acquire)) return;
        t.join();
        self.thread = null;
        const fresh = self.fresh orelse return;
        self.fresh = null;
        if (self.index) |old| old.destroy();
        self.index = fresh;
        merged.len = 0;
    }

    fn has(self: *Scan, lower: []const u8) bool {
        return if (self.index) |x| x.known.contains(lower) else false;
    }
};

var local = Scan{};
// folders on a network drive: a server that is away must hold up nothing, so
// they are listed once and never waited for
var remote = Scan{};
var begun = false;

// Call at the start with PATH's folders (each ending in a backslash).
pub fn begin(dirs: []const []const u8) void {
    begun = true;
    for (dirs) |dir| {
        switch (kindOf(dir)) {
            .local => local.dirs.append(dir),
            .remote => remote.dirs.append(dir),
            .relative => {}, // depends on the current folder: found when run
        }
    }
    local.start();
    remote.start();
}

const DirKind = enum { local, remote, relative };

fn kindOf(dir: []const u8) DirKind {
    const isSep = struct {
        fn f(c: u8) bool {
            return c == '\\' or c == '/';
        }
    }.f;
    if (dir.len >= 2 and isSep(dir[0]) and isSep(dir[1])) return .remote;
    if (dir.len < 3 or dir[1] != ':' or !isSep(dir[2])) return .relative;
    return if (win.isRemoteDrive(dir[0])) .remote else .local;
}

// Call before each prompt: the command that ran may have installed something.
pub fn refresh() void {
    if (begun) local.start();
}

// The first listing takes a few milliseconds and starts with the shell, so
// there is rarely anything to wait for; a disk that is still asleep is not
// worth freezing a key for.
const firstWaitMs = 300;

fn ready() bool {
    var waited: usize = 0;
    while (true) : (waited += 1) {
        local.collect();
        remote.collect();
        if (local.index != null or local.thread == null) return true;
        if (waited == firstWaitMs) return false;
        win.sleepMs(1);
    }
}

// Is there a file on PATH that runs as `name`? null: not known, ask the disk.
pub fn has(name: []const u8) ?bool {
    if (!begun) return null;
    // not listed yet: the benefit of the doubt, rather than a wait
    if (!ready()) return true;
    var buf: [260]u8 = undefined;
    if (name.len > buf.len) return false;
    const lower = std.ascii.lowerString(&buf, name);
    return local.has(lower) or remote.has(lower);
}

var merged: common.List([]const u8) = .{}; // both listings' names; empty: make it again

// Every program's name without its extension, in no order and some twice.
// Valid until the next question to this file.
pub fn names() []const []const u8 {
    if (!begun or !ready()) return &.{};
    if (merged.len == 0) {
        for ([_]*Scan{ &local, &remote }) |s| {
            if (s.index) |x| merged.appendSlice(x.names.slice());
        }
    }
    return merged.slice();
}

// for the tests: list these folders now, or (null) go back to not begun
pub fn useForTest(dirs: ?[]const []const u8) void {
    for ([_]*Scan{ &local, &remote }) |s| {
        if (s.thread) |t| t.join();
        s.thread = null;
        if (s.fresh) |x| x.destroy();
        if (s.index) |x| x.destroy();
        s.* = .{};
    }
    merged.len = 0;
    begun = false;
    if (dirs) |d| begin(d);
}

// --- tests -------------------------------------------------------------------

const testing = std.testing;
const testing_helpers = @import("testing/testing.zig");

test "Index: names in any case, with and without a program's extension" {
    const x = Index.create();
    defer x.destroy();
    for ([_][]const u8{ "code", "code.CMD", "Git.exe", "git.exe", "notes.txt", "npm", "npm.cmd", "npm.ps1", "bare" }) |n| x.add(n);
    x.sortNames();
    try testing.expectEqual(@as(usize, 3), x.names.len);
    for ([_][]const u8{ "code", "Git", "npm" }, x.names.slice()) |want, got| try testing.expectEqualStrings(want, got);
    for ([_][]const u8{ "code", "code.cmd", "git", "git.exe", "notes.txt", "npm.ps1", "bare" }) |n| try testing.expect(x.known.contains(n));
    try testing.expect(!x.known.contains("notes"));
    try testing.expect(!x.known.contains("gi"));
}

test "kindOf: only folders on a local drive are watched" {
    try testing.expectEqual(DirKind.local, kindOf("C:\\bin\\"));
    try testing.expectEqual(DirKind.remote, kindOf("\\\\server\\bin\\"));
    try testing.expectEqual(DirKind.relative, kindOf(".\\"));
    try testing.expectEqual(DirKind.relative, kindOf("node_modules\\.bin\\"));
    try testing.expectEqual(DirKind.relative, kindOf("%NOPE%\\bin\\"));
}

test "has: null until begun, then what the folders hold, and what they get later" {
    try testing.expectEqual(@as(?bool, null), has("anything"));
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("pathindex");
    defer testing_helpers.removeTree(dir);
    testing_helpers.writeFile(testing_helpers.join(dir, "Tool.exe"), "");
    useForTest(&.{ common.concat(&.{ dir, "\\" }), "C:\\zap-test-no-such-folder\\" });
    defer useForTest(null);
    try testing.expectEqual(@as(?bool, true), has("tool"));
    try testing.expectEqual(@as(?bool, false), has("later"));
    try testing.expectEqual(@as(usize, 1), names().len);

    win.sleepMs(50); // so that the folder's time is another
    testing_helpers.writeFile(testing_helpers.join(dir, "later.cmd"), "");
    var tries: usize = 0;
    while (has("later") != true and tries < 200) : (tries += 1) {
        refresh();
        win.sleepMs(10);
    }
    try testing.expectEqual(@as(?bool, true), has("later"));
    try testing.expectEqual(@as(usize, 2), names().len);
}
