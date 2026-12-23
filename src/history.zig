// zap — the history file, shared by every zap and kept in the format replxx
// loads: "### 2026-12-22 23:58:24.279", then the line.
//
// A line is added the moment it is entered. Waiting for `exit` would lose the
// session whenever its window or pane is closed, which is how most end.
const std = @import("std");
const win = @import("win.zig");
const common = @import("common.zig");

const a = common.a;

pub const maxEntries: c_int = 5000;

// Only ever growing, the file is cut back to the newest maxEntries when a
// shell starts and finds it this large.
const tidyAbove: u64 = 1024 * 1024;

// replxx's stand-in for a line break inside an entry
const lineBreak: u8 = 0x17;

const lockName = std.unicode.utf8ToUtf16LeStringLiteral("Local\\zap-history");

pub fn add(line: []const u8) void {
    const stamp = win.localTimeStamp(a);
    defer a.free(stamp);
    const text = entryText(stamp, line);
    defer a.free(text);
    // without the lock too: better a line that may be lost than one that is
    const lock = win.SharedLock.take(lockName, 100);
    defer if (lock) |l| l.release();
    _ = win.appendToFile(common.historyFile(), text, a);
}

pub fn tidy() void {
    const path = common.historyFile();
    if (win.fileSize(path, a) <= tidyAbove) return;
    const lock = win.SharedLock.take(lockName, 100) orelse return;
    defer lock.release();
    const text = win.readFileAlloc(path, a) orelse return;
    defer a.free(text);
    const kept = newest(text, @intCast(maxEntries));
    defer a.free(kept);
    // a file of few but long lines stays as large as it is: leave it alone
    if (kept.len < text.len / 2) _ = win.writeFileAtomic(path, kept, a);
}

fn entryText(stamp: []const u8, line: []const u8) []u8 {
    const text = common.concat(&.{ "### ", stamp, "\n", line, "\n" });
    for (text[text.len - line.len - 1 .. text.len - 1]) |*c| {
        if (c.* == '\n' or c.* == '\r') c.* = lineBreak;
    }
    return text;
}

fn isStamp(line: []const u8) bool {
    const shape = "### dddd-dd-dd dd:dd:dd.ddd";
    if (line.len != shape.len) return false;
    for (line, shape) |c, s| {
        if (if (s == 'd') !std.ascii.isDigit(c) else c != s) return false;
    }
    return true;
}

// The history file's text with each line once, where it was entered last, and
// no more than `max` of them.
fn newest(text: []const u8, max: usize) []u8 {
    const Entry = struct { stamp: []const u8, line: []const u8 };
    var entries = common.List(Entry){};
    defer if (entries.items.len != 0) a.free(entries.items);
    var stamp: []const u8 = "";
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (line.len == 0) continue;
        if (isStamp(line)) stamp = line else entries.append(.{ .stamp = stamp, .line = line });
    }

    var seen = std.StringHashMap(void).init(a);
    defer seen.deinit();
    var kept = common.List(Entry){}; // newest first
    defer if (kept.items.len != 0) a.free(kept.items);
    var i = entries.len;
    while (i > 0 and kept.len < max) {
        i -= 1;
        const e = entries.slice()[i];
        if ((seen.getOrPut(e.line) catch unreachable).found_existing) continue;
        kept.append(e);
    }

    var out = common.List(u8){};
    defer if (out.items.len != 0) a.free(out.items);
    i = kept.len;
    while (i > 0) {
        i -= 1;
        const e = kept.slice()[i];
        if (e.stamp.len != 0) {
            out.appendSlice(e.stamp);
            out.append('\n');
        }
        out.appendSlice(e.line);
        out.append('\n');
    }
    return a.dupe(u8, out.slice()) catch unreachable;
}

// --- tests -------------------------------------------------------------------

const testing = std.testing;
const testing_helpers = @import("testing/testing.zig");

const s1 = "### 2026-12-22 23:58:24.001\n";
const s2 = "### 2026-12-22 23:58:24.002\n";
const s3 = "### 2026-12-22 23:58:24.003\n";

test "entryText: a stamp, the line, and line breaks inside it kept from splitting it" {
    try testing.expectEqualStrings(s1 ++ "npm run dev\n", entryText("2026-12-22 23:58:24.001", "npm run dev"));
    try testing.expectEqualStrings(s1 ++ "a\x17b\n", entryText("2026-12-22 23:58:24.001", "a\nb"));
}

test "newest: the last of each line is kept, in order" {
    try testing.expectEqualStrings(s2 ++ "b\n" ++ s3 ++ "a\n", newest(s1 ++ "a\n" ++ s2 ++ "b\n" ++ s3 ++ "a\n", 10));
    try testing.expectEqualStrings(s3 ++ "c\n", newest(s1 ++ "a\n" ++ s2 ++ "b\n" ++ s3 ++ "c\n", 1));
    try testing.expectEqualStrings("", newest("", 10));
}

test "newest: lines without a stamp, and Windows line ends" {
    try testing.expectEqualStrings("a\nb\n", newest("a\r\nb\r\n", 10));
    try testing.expectEqualStrings("a\n" ++ s1 ++ "b\n", newest("a\n" ++ s1 ++ "b", 10));
}

test "add and tidy: the file on disk" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("history");
    defer testing_helpers.removeTree(dir);
    common.testConfigDir = dir;
    defer common.testConfigDir = null;

    add("first");
    add("second");
    const text = win.readFileAlloc(common.historyFile(), a).?;
    try testing.expect(isStamp(text[0..27]));
    try testing.expectEqualStrings("first", text[28..33]);
    try testing.expect(std.mem.endsWith(u8, text, "\nsecond\n"));

    // small: left alone
    tidy();
    try testing.expectEqualStrings(text, win.readFileAlloc(common.historyFile(), a).?);

    // large, and all the same line: down to one
    var big = common.List(u8){};
    while (big.len <= tidyAbove) big.appendSlice(s1 ++ "npm run dev\n");
    testing_helpers.writeFile(common.historyFile(), big.slice());
    tidy();
    try testing.expectEqualStrings(s1 ++ "npm run dev\n", win.readFileAlloc(common.historyFile(), a).?);
}
