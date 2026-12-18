// zap-zig — common helpers: paths, output sink, growable list
const std = @import("std");
const win = @import("win.zig");

pub const a = std.heap.c_allocator; // libc is linked (replxx), so this is available

// paths that survive the whole session, computed lazily and cached
fn envCached(comptime name: [:0]const u8) []const u8 {
    // `key` ties this struct to `name`: without it every name would share
    // one struct, and so one cached value
    const S = struct {
        const key = name;
        var value: ?[]u8 = null;
    };
    if (S.value == null) S.value = win.envVar(S.key, a) orelse (a.dupe(u8, "") catch unreachable);
    return S.value.?;
}

pub fn homeDir() []const u8 {
    return envCached("USERPROFILE");
}

pub fn localAppData() []const u8 {
    return envCached("LOCALAPPDATA");
}

// Only the tests set this: a folder to use instead of %LOCALAPPDATA%\zap, so
// that they never touch the real history and z database.
pub var testConfigDir: ?[]const u8 = null;

pub fn configDir() []const u8 {
    if (testConfigDir) |dir| return dir;
    const S = struct {
        var value: ?[]u8 = null;
    };
    if (S.value == null) {
        const base = localAppData();
        const baseUse = if (base.len == 0) homeDir() else base;
        S.value = std.fmt.allocPrint(a, "{s}\\zap", .{baseUse}) catch unreachable;
        win.makeDir(S.value.?, a);
    }
    return S.value.?;
}

pub fn historyFile() []const u8 {
    if (testConfigDir) |dir| return concat(&.{ dir, "\\history.txt" });
    const S = struct {
        var value: ?[]u8 = null;
    };
    if (S.value == null) S.value = std.fmt.allocPrint(a, "{s}\\history.txt", .{configDir()}) catch unreachable;
    return S.value.?;
}

pub fn zdbFile() []const u8 {
    if (testConfigDir) |dir| return concat(&.{ dir, "\\dirs.db" });
    const S = struct {
        var value: ?[]u8 = null;
    };
    if (S.value == null) S.value = std.fmt.allocPrint(a, "{s}\\dirs.db", .{configDir()}) catch unreachable;
    return S.value.?;
}

// the abbreviations (see abbr.zig)
pub fn abbrFile() []const u8 {
    if (testConfigDir) |dir| return concat(&.{ dir, "\\abbr.txt" });
    const S = struct {
        var value: ?[]u8 = null;
    };
    if (S.value == null) S.value = std.fmt.allocPrint(a, "{s}\\abbr.txt", .{configDir()}) catch unreachable;
    return S.value.?;
}

// --- output sink: a handle plus a "may use color" flag ------------------------

pub const Sink = struct {
    h: win.HANDLE,
    isConsole: bool,

    pub fn stdOut() Sink {
        const h = win.stdHandle(win.STD_OUTPUT_HANDLE);
        return .{ .h = h, .isConsole = win.isConsole(h) };
    }

    pub fn fromHandle(h: win.HANDLE) Sink {
        return .{ .h = h, .isConsole = false };
    }

    pub fn write(self: Sink, bytes: []const u8) void {
        win.writeFileBytes(self.h, bytes);
    }

    pub fn print(self: Sink, comptime fmt: []const u8, args: anytype) void {
        const s = std.fmt.allocPrint(a, fmt, args) catch return;
        defer a.free(s);
        self.write(s);
    }
};

// --- minimal growable list (avoids std.ArrayList API churn across zig versions)

pub fn List(comptime T: type) type {
    return struct {
        const Self = @This();
        items: []T = &[_]T{},
        len: usize = 0,

        pub fn append(self: *Self, v: T) void {
            if (self.len == self.items.len) {
                const newCap = if (self.items.len == 0) 8 else self.items.len * 2;
                const grown = a.realloc(self.items, newCap) catch unreachable;
                self.items = grown;
            }
            self.items[self.len] = v;
            self.len += 1;
        }

        pub fn appendSlice(self: *Self, v: []const T) void {
            for (v) |x| self.append(x);
        }

        pub fn slice(self: *const Self) []T {
            return self.items[0..self.len];
        }
    };
}

pub fn concat(parts: []const []const u8) []u8 {
    var total: usize = 0;
    for (parts) |p| total += p.len;
    const out = a.alloc(u8, total) catch unreachable;
    var i: usize = 0;
    for (parts) |p| {
        @memcpy(out[i .. i + p.len], p);
        i += p.len;
    }
    return out;
}

pub fn dupZ(s: []const u8) [:0]u8 {
    const buf = a.alloc(u8, s.len + 1) catch unreachable;
    @memcpy(buf[0..s.len], s);
    buf[s.len] = 0;
    return buf[0..s.len :0];
}

pub fn toLower(s: []const u8) []u8 {
    const out = a.alloc(u8, s.len) catch unreachable;
    for (s, 0..) |c, i| out[i] = std.ascii.toLower(c);
    return out;
}

pub fn trim(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}

pub fn ciEql(x: []const u8, y: []const u8) bool {
    return std.ascii.eqlIgnoreCase(x, y);
}

pub fn hasAnyChar(s: []const u8, set: []const u8) bool {
    return std.mem.indexOfAny(u8, s, set) != null;
}

// --- tests -------------------------------------------------------------------

const testing = std.testing;
const testing_helpers = @import("testing/testing.zig");

test "List: starts empty and has no storage" {
    const l = List(u8){};
    try testing.expectEqual(@as(usize, 0), l.len);
    try testing.expectEqual(@as(usize, 0), l.slice().len);
    try testing.expectEqual(@as(usize, 0), l.items.len);
}

test "List: append keeps order while the storage grows 8, 16, 32, ..." {
    var l = List(u32){};
    defer a.free(l.items);
    l.append(7);
    try testing.expectEqual(@as(usize, 8), l.items.len);
    var i: u32 = 1;
    while (i < 8) : (i += 1) l.append(i);
    // exactly full: no growth yet
    try testing.expectEqual(@as(usize, 8), l.len);
    try testing.expectEqual(@as(usize, 8), l.items.len);
    l.append(8);
    try testing.expectEqual(@as(usize, 16), l.items.len);
    i = 9;
    while (i < 100) : (i += 1) l.append(i);
    try testing.expectEqual(@as(usize, 100), l.len);
    try testing.expectEqual(@as(usize, 128), l.items.len);
    try testing.expectEqual(@as(usize, 100), l.slice().len);
    try testing.expectEqual(@as(u32, 7), l.slice()[0]);
    for (l.slice()[1..], 1..) |v, k| try testing.expectEqual(@as(u32, @intCast(k)), v);
}

test "List: appendSlice adds every element, across a growth step too" {
    var l = List(u8){};
    defer a.free(l.items);
    l.appendSlice("");
    try testing.expectEqual(@as(usize, 0), l.len);
    try testing.expectEqual(@as(usize, 0), l.items.len);
    l.appendSlice("hello");
    l.appendSlice(", wide world");
    l.append('!');
    try testing.expectEqualStrings("hello, wide world!", l.slice());
}

test "List: slice is a view of the list's own storage" {
    var l = List([]const u8){};
    defer a.free(l.items);
    l.append("one");
    l.append("two");
    l.slice()[0] = "uno";
    try testing.expectEqualStrings("uno", l.items[0]);
    try testing.expectEqualStrings("two", l.slice()[1]);
    try testing.expectEqual(@as(usize, 2), l.slice().len);
}

test "concat: joins the parts in order, empty parts included" {
    const none = concat(&.{});
    defer a.free(none);
    try testing.expectEqualStrings("", none);

    const one = concat(&.{"abc"});
    defer a.free(one);
    try testing.expectEqualStrings("abc", one);

    const many = concat(&.{ "C:\\dir", "", "\\", "file.txt" });
    defer a.free(many);
    try testing.expectEqualStrings("C:\\dir\\file.txt", many);
}

test "concat: the result is a copy" {
    var part = [_]u8{ 'a', 'b' };
    const out = concat(&.{&part});
    defer a.free(out);
    part[0] = 'x';
    try testing.expectEqualStrings("ab", out);
}

test "dupZ: a zero-terminated copy" {
    var src = [_]u8{ 'h', 'i' };
    const z = dupZ(&src);
    defer a.free(z);
    try testing.expectEqual(@as(usize, 2), z.len);
    try testing.expectEqual(@as(u8, 0), z[z.len]);
    src[0] = 'x';
    try testing.expectEqualStrings("hi", z);

    const empty = dupZ("");
    defer a.free(empty);
    try testing.expectEqual(@as(usize, 0), empty.len);
    try testing.expectEqual(@as(u8, 0), empty[0]);
}

test "toLower: ASCII letters only, other bytes untouched" {
    const out = toLower("AbC xyz 123 _-\\.EXE");
    defer a.free(out);
    try testing.expectEqualStrings("abc xyz 123 _-\\.exe", out);

    // É stays É: the bytes of a UTF-8 sequence are never changed
    const accent = toLower("\xC3\x89T\xC3\x89");
    defer a.free(accent);
    try testing.expectEqualStrings("\xC3\x89t\xC3\x89", accent);

    const empty = toLower("");
    defer a.free(empty);
    try testing.expectEqualStrings("", empty);
}

test "trim: removes space, tab, CR and LF from both ends only" {
    try testing.expectEqualStrings("x  y", trim(" \t\r\n x  y \n\r\t "));
    try testing.expectEqualStrings("abc", trim("abc"));
    try testing.expectEqualStrings("", trim(""));
    try testing.expectEqualStrings("", trim(" \t\r\n"));
    try testing.expectEqualStrings("a", trim("a\r\n"));
    // nothing else counts as blank: vertical tab, form feed, NUL, no-break space
    try testing.expectEqualStrings("\x0Ba\x0C", trim(" \x0Ba\x0C "));
    try testing.expectEqualStrings("\x00", trim(" \x00 "));
    try testing.expectEqualStrings("\xC2\xA0a", trim("\xC2\xA0a"));
}

test "trim: returns a part of its argument, not a copy" {
    const s: []const u8 = "  ab ";
    const t = trim(s);
    try testing.expect(t.ptr == s.ptr + 2);
}

test "ciEql: ignores ASCII case, nothing else" {
    try testing.expect(ciEql("", ""));
    try testing.expect(ciEql("PATH", "path"));
    try testing.expect(ciEql("C:\\Users\\Me", "c:\\users\\ME"));
    try testing.expect(!ciEql("abc", "abd"));
    try testing.expect(!ciEql("abc", "abcd"));
    try testing.expect(!ciEql("abc", ""));
    // / and \ are different, and so are é and É
    try testing.expect(!ciEql("a/b", "a\\b"));
    try testing.expect(!ciEql("\xC3\xA9", "\xC3\x89"));
    try testing.expect(ciEql("\xC3\xA9X", "\xC3\xA9x"));
}

test "hasAnyChar: true when any byte of the set occurs" {
    try testing.expect(hasAnyChar("a b", " \t"));
    try testing.expect(hasAnyChar("*.txt", "*?"));
    try testing.expect(hasAnyChar("what?", "*?"));
    try testing.expect(hasAnyChar("x", "x"));
    try testing.expect(!hasAnyChar("abc", "*?"));
    try testing.expect(!hasAnyChar("", "*?"));
    try testing.expect(!hasAnyChar("abc", ""));
    try testing.expect(!hasAnyChar("", ""));
    // bytes, not letters: case matters
    try testing.expect(!hasAnyChar("ABC", "abc"));
}

// SKIPPED: zap is wrong here. `S` inside envCached does not mention `name`,
// so the compiler makes one S for every name and all of them share one cached
// value: whichever of homeDir() and localAppData() runs first decides what
// both return. In the shell historyFile() runs first, so homeDir() answers
// with %LOCALAPPDATA%. Remove the skip once each name has its own cache.
test "envCached: every variable has its own cached value" {
    try testing.expect(win.setEnv("ZAP_TEST_COMMON_ONE", "first", a));
    defer _ = win.setEnv("ZAP_TEST_COMMON_ONE", null, a);
    try testing.expect(win.setEnv("ZAP_TEST_COMMON_TWO", "second", a));
    defer _ = win.setEnv("ZAP_TEST_COMMON_TWO", null, a);
    _ = win.setEnv("ZAP_TEST_COMMON_UNSET", null, a);
    try testing.expectEqualStrings("first", envCached("ZAP_TEST_COMMON_ONE"));
    try testing.expectEqualStrings("second", envCached("ZAP_TEST_COMMON_TWO"));
    // a variable that is not set reads as empty
    try testing.expectEqualStrings("", envCached("ZAP_TEST_COMMON_UNSET"));
    // read once: later changes to the environment are not seen
    try testing.expect(win.setEnv("ZAP_TEST_COMMON_ONE", "changed", a));
    try testing.expect(win.setEnv("ZAP_TEST_COMMON_UNSET", "late", a));
    defer _ = win.setEnv("ZAP_TEST_COMMON_UNSET", null, a);
    try testing.expectEqualStrings("first", envCached("ZAP_TEST_COMMON_ONE"));
    try testing.expectEqualStrings("", envCached("ZAP_TEST_COMMON_UNSET"));
}

test "testConfigDir: when set, the config folder and both files live in it" {
    // put back whatever was there: other tests set it for themselves
    const before = testConfigDir;
    defer testConfigDir = before;
    testConfigDir = "X:\\sandbox dir";
    try testing.expectEqualStrings("X:\\sandbox dir", configDir());
    const history = historyFile();
    defer a.free(history);
    try testing.expectEqualStrings("X:\\sandbox dir\\history.txt", history);
    const db = zdbFile();
    defer a.free(db);
    try testing.expectEqualStrings("X:\\sandbox dir\\dirs.db", db);
    // not cached: a change is seen at once
    testConfigDir = "Y:\\other";
    try testing.expectEqualStrings("Y:\\other", configDir());
    const db2 = zdbFile();
    defer a.free(db2);
    try testing.expectEqualStrings("Y:\\other\\dirs.db", db2);
}

test "abbrFile: abbr.txt in the config folder, and in testConfigDir when that is set" {
    const before = testConfigDir;
    defer testConfigDir = before;
    testConfigDir = "X:\\sandbox dir";
    const one = abbrFile();
    defer a.free(one);
    try testing.expectEqualStrings("X:\\sandbox dir\\abbr.txt", one);
    testConfigDir = "Y:\\other";
    const two = abbrFile();
    defer a.free(two);
    try testing.expectEqualStrings("Y:\\other\\abbr.txt", two);
}

test "Sink.fromHandle: never counts as a console" {
    try testing.expect(!Sink.fromHandle(null).isConsole);
    try testing.expect(Sink.fromHandle(null).h == null);
}

test "Sink: write and print send exactly the given bytes to the handle" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    var cap = testing_helpers.Capture.start();
    defer cap.discard();
    const out = cap.sink();
    try testing.expect(!out.isConsole);
    out.write("plain\r\n");
    out.write(""); // nothing, and no error
    out.print("{s}={d}\n", .{ "n", 42 });
    out.write("\x1b[32mgreen\x1b[0m \xC3\xA9");
    try testing.expectEqualStrings("plain\r\nn=42\n\x1b[32mgreen\x1b[0m \xC3\xA9", cap.finish());
}

// Whether the test runner's own output is a console depends on how it was
// started, so only the pairing of handle and flag can be checked here.
test "Sink.stdOut: the process's output handle, with the console flag that belongs to it" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const out = Sink.stdOut();
    try testing.expect(out.h == win.stdHandle(win.STD_OUTPUT_HANDLE));
    try testing.expectEqual(win.isConsole(out.h), out.isConsole);
}
