// zap-zig — frecency directory database ("z" jumping)
// db format: one entry per line:  count <TAB> lastEpochSeconds <TAB> path
const std = @import("std");
const win = @import("win.zig");
const common = @import("common.zig");

const List = common.List;

pub const Entry = struct {
    path: []u8,
    count: i64,
    last: i64, // unix seconds of last visit
};

var entries: List(Entry) = .{};

// Adds the entries in the database text to `list`. Lines that are not
// "count <TAB> seconds <TAB> path" are skipped, so one bad line costs one entry.
fn parse(bytes: []const u8, list: *List(Entry)) void {
    var it = std.mem.splitScalar(u8, bytes, '\n');
    while (it.next()) |lineRaw| {
        const line = common.trim(lineRaw);
        if (line.len == 0) continue;
        const t1 = std.mem.indexOfScalar(u8, line, '\t') orelse continue;
        const t2 = std.mem.indexOfScalarPos(u8, line, t1 + 1, '\t') orelse continue;
        const count = std.fmt.parseInt(i64, line[0..t1], 10) catch continue;
        const last = std.fmt.parseInt(i64, line[t1 + 1 .. t2], 10) catch continue;
        const path = common.trim(line[t2 + 1 ..]);
        if (path.len == 0) continue;
        list.append(.{ .path = common.a.dupe(u8, path) catch unreachable, .count = count, .last = last });
    }
}

// the database text for these entries, added to `out`
fn serialise(items: []const Entry, out: *List(u8)) void {
    for (items) |e| {
        const line = std.fmt.allocPrint(common.a, "{d}\t{d}\t{s}\n", .{ e.count, e.last, e.path }) catch continue;
        out.appendSlice(line);
        common.a.free(line);
    }
}

// Reads the file afresh every time, because other shells write it too. False
// when the file is there but could not be read: then nothing may be saved, or
// one bad read would wipe the database.
fn load() bool {
    for (entries.slice()) |e| common.a.free(e.path);
    entries.len = 0;
    const file = common.zdbFile();
    const bytes = win.readFileAlloc(file, common.a) orelse return !win.fileExists(file, common.a);
    defer common.a.free(bytes);
    parse(bytes, &entries);
    return true;
}

fn save() void {
    var out = List(u8){};
    defer if (out.items.len != 0) common.a.free(out.items);
    serialise(entries.slice(), &out);
    _ = win.writeFileAtomic(common.zdbFile(), out.slice(), common.a);
}

// one more visit to `path` (whatever its case), which is added when it is new
fn visit(list: *List(Entry), path: []const u8, now: i64) void {
    for (list.slice()) |*e| {
        if (std.ascii.eqlIgnoreCase(e.path, path)) {
            e.count +|= 1;
            e.last = now;
            return;
        }
    }
    list.append(.{ .path = common.a.dupe(u8, path) catch unreachable, .count = 1, .last = now });
}

// false when `path` is not in the list
fn drop(list: *List(Entry), path: []const u8) bool {
    for (list.slice(), 0..) |e, i| {
        if (!std.ascii.eqlIgnoreCase(e.path, path)) continue;
        common.a.free(e.path);
        list.items[i] = list.items[list.len - 1];
        list.len -= 1;
        return true;
    }
    return false;
}

// Load, change one entry, save: the whole of it takes a moment, so two shells
// only lose a visit if they record in that same moment.
pub fn record(path: []const u8) void {
    if (!load()) return;
    visit(&entries, path, win.nowUnixSec());
    save();
}

pub fn forget(path: []const u8) void {
    if (!load()) return;
    if (drop(&entries, path)) save();
}

fn score(e: Entry, now: i64) f64 {
    // as floats: a damaged line may hold any time, and must not overflow
    const ageSec = @as(f64, @floatFromInt(now)) - @as(f64, @floatFromInt(e.last));
    const ageDays = ageSec / 86400.0;
    const count: f64 = @floatFromInt(e.count);
    return count * @exp(-ageDays / 14.0); // ~half-weight every ~10 days
}

// The path of the highest-scoring entry that contains `query` (whatever its
// case; an empty query matches all), or "" when there is none.
fn pickBest(items: []const Entry, query: []const u8, now: i64) []const u8 {
    const q = common.toLower(query);
    var bestPath: []const u8 = "";
    var bestScore: f64 = 0;
    defer common.a.free(q);
    for (items) |e| {
        const p = common.toLower(e.path);
        defer common.a.free(p);
        if (q.len == 0 or std.mem.indexOf(u8, p, q) != null) {
            const s = score(e, now);
            if (s > bestScore) {
                bestScore = s;
                bestPath = e.path;
            }
        }
    }
    return bestPath;
}

// highest score first
fn sortByScore(items: []Entry, now: i64) void {
    const S = struct {
        fn less(now2: i64, x: Entry, y: Entry) bool {
            return score(x, now2) > score(y, now2);
        }
    };
    std.mem.sort(Entry, items, now, S.less);
}

// the caller owns the returned path (the list is reloaded on the next call)
pub fn best(query: []const u8) []const u8 {
    _ = load();
    return common.a.dupe(u8, pickBest(entries.slice(), query, win.nowUnixSec())) catch unreachable;
}

// valid until the next call into this file
pub fn top(n: usize) []Entry {
    _ = load();
    const items = entries.slice();
    sortByScore(items, win.nowUnixSec());
    const count = @min(n, items.len);
    return items[0..count];
}

// --- tests -------------------------------------------------------------------

const testing = std.testing;
const testing_helpers = @import("testing/testing.zig");

const day: i64 = 86400;
const t0: i64 = 1_800_000_000; // "now" in the tests that need one

// a list with copies of these entries (drop() frees the paths it removes)
fn listOf(specs: []const Entry) List(Entry) {
    var list = List(Entry){};
    for (specs) |e| list.append(.{ .path = common.a.dupe(u8, e.path) catch unreachable, .count = e.count, .last = e.last });
    return list;
}

fn entry(count: i64, last: i64, path: []const u8) Entry {
    return .{ .path = @constCast(path), .count = count, .last = last };
}

fn expectEntries(want: []const Entry, got: []const Entry) !void {
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        try testing.expectEqualStrings(w.path, g.path);
        try testing.expectEqual(w.count, g.count);
        try testing.expectEqual(w.last, g.last);
    }
}

fn expectParsed(text: []const u8, want: []const Entry) !void {
    var list = List(Entry){};
    parse(text, &list);
    try expectEntries(want, list.slice());
}

fn textOf(items: []const Entry) []const u8 {
    var out = List(u8){};
    serialise(items, &out);
    return out.slice();
}

// --- parse

test "parse: count, tab, seconds, tab, path - one entry per line, in file order" {
    try expectParsed("3\t1700000000\tC:\\Users\\me\n1\t5\tD:\\x\n", &.{
        entry(3, 1700000000, "C:\\Users\\me"),
        entry(1, 5, "D:\\x"),
    });
}

test "parse: the last line needs no newline" {
    try expectParsed("3\t1700000000\tC:\\a\n1\t5\tD:\\x", &.{
        entry(3, 1700000000, "C:\\a"),
        entry(1, 5, "D:\\x"),
    });
}

test "parse: nothing in an empty or blank text" {
    try expectParsed("", &.{});
    try expectParsed("\n", &.{});
    try expectParsed("\r\n\r\n  \n\t\n", &.{});
}

test "parse: blank lines between entries are skipped" {
    try expectParsed("\n\n2\t10\tC:\\a\n\n   \n\t\n4\t20\tC:\\b\n\n", &.{
        entry(2, 10, "C:\\a"),
        entry(4, 20, "C:\\b"),
    });
}

test "parse: CRLF line ends leave no carriage return in the path" {
    try expectParsed("2\t10\tC:\\a\r\n4\t20\tC:\\b\r\n", &.{
        entry(2, 10, "C:\\a"),
        entry(4, 20, "C:\\b"),
    });
}

test "parse: paths keep their spaces, and blanks around a line are dropped" {
    try expectParsed("7\t99\tC:\\Program Files\\My App\n", &.{entry(7, 99, "C:\\Program Files\\My App")});
    try expectParsed("  7\t99\tC:\\a b  \r\n", &.{entry(7, 99, "C:\\a b")});
    // blanks between the second tab and the path are not part of the path
    try expectParsed("7\t99\t  C:\\a b\n", &.{entry(7, 99, "C:\\a b")});
}

test "parse: the path is everything after the second tab, and any bytes will do" {
    try expectParsed("1\t2\tC:\\a\tb\n", &.{entry(1, 2, "C:\\a\tb")});
    try expectParsed("1\t2\tC:\\caf\xC3\xA9\\\xE6\x97\xA5\xE6\x9C\xAC\n", &.{entry(1, 2, "C:\\caf\xC3\xA9\\\xE6\x97\xA5\xE6\x9C\xAC")});
    try expectParsed("1\t2\t\\\\server\\share\\dir\n", &.{entry(1, 2, "\\\\server\\share\\dir")});
}

test "parse: the same path twice gives two entries" {
    try expectParsed("1\t2\tC:\\a\n5\t6\tC:\\a\n", &.{ entry(1, 2, "C:\\a"), entry(5, 6, "C:\\a") });
}

test "parse: large numbers up to the 64-bit limit" {
    try expectParsed("9223372036854775807\t9223372036854775807\tC:\\a\n", &.{
        entry(std.math.maxInt(i64), std.math.maxInt(i64), "C:\\a"),
    });
}

test "parse: a malformed line is skipped and its neighbours are kept" {
    const bad = [_][]const u8{
        "abc\t10\tC:\\bad", // count is not a number
        "1.5\t10\tC:\\bad",
        "0x10\t10\tC:\\bad",
        "\t10\tC:\\bad", // no count
        "3\tnever\tC:\\bad", // time is not a number
        "3\t\tC:\\bad", // no time
        "99999999999999999999\t10\tC:\\bad", // too large for 64 bits
        "3\t99999999999999999999\tC:\\bad",
        "3 10 C:\\bad", // spaces instead of tabs
        "3\t10 C:\\bad", // only one tab
        "3\t10", // no path
        "3\t10\t",
        "3\t10\t   ",
        "C:\\bad", // only a path
    };
    for (bad) |line| {
        const text = common.concat(&.{ "2\t10\tC:\\before\n", line, "\n4\t20\tC:\\after\n" });
        var list = List(Entry){};
        parse(text, &list);
        expectEntries(&.{ entry(2, 10, "C:\\before"), entry(4, 20, "C:\\after") }, list.slice()) catch |err| {
            std.debug.print("line: \"{s}\"\n", .{line});
            return err;
        };
        // the same with CRLF line ends
        const crlf = common.concat(&.{ "2\t10\tC:\\before\r\n", line, "\r\n4\t20\tC:\\after\r\n" });
        var list2 = List(Entry){};
        parse(crlf, &list2);
        try expectEntries(&.{ entry(2, 10, "C:\\before"), entry(4, 20, "C:\\after") }, list2.slice());
    }
}

test "parse: adds to the list it is given, and copies the paths" {
    var list = listOf(&.{entry(9, 9, "C:\\old")});
    var text = "1\t2\tC:\\new\n".*;
    parse(&text, &list);
    @memset(&text, 'x');
    try expectEntries(&.{ entry(9, 9, "C:\\old"), entry(1, 2, "C:\\new") }, list.slice());
}

// --- serialise

test "serialise: one 'count TAB seconds TAB path LF' line per entry" {
    try testing.expectEqualStrings(
        "3\t1700000000\tC:\\Users\\me\n1\t5\tD:\\Program Files\\x\n",
        textOf(&.{ entry(3, 1700000000, "C:\\Users\\me"), entry(1, 5, "D:\\Program Files\\x") }),
    );
}

test "serialise: no entries, no text" {
    try testing.expectEqualStrings("", textOf(&.{}));
}

test "serialise: adds to what is already in the buffer" {
    var out = List(u8){};
    out.appendSlice("1\t2\tC:\\a\n");
    serialise(&.{entry(3, 4, "C:\\b")}, &out);
    try testing.expectEqualStrings("1\t2\tC:\\a\n3\t4\tC:\\b\n", out.slice());
}

test "serialise then parse: every entry comes back as it was" {
    const items = [_]Entry{
        entry(1, 0, "C:\\"),
        entry(42, 1765432100, "C:\\Program Files (x86)\\Some App\\bin"),
        entry(std.math.maxInt(i64), std.math.maxInt(i64), "D:\\caf\xC3\xA9"),
        entry(7, 1700000000, "\\\\server\\share\\a b"),
    };
    try expectParsed(textOf(&items), &items);
}

test "parse then serialise: a tidy database comes back byte for byte" {
    const text = "3\t1700000000\tC:\\Users\\me\n1\t5\tD:\\Program Files\\x\n12\t1765432100\tC:\\src\\zap\n";
    var list = List(Entry){};
    parse(text, &list);
    try testing.expectEqualStrings(text, textOf(list.slice()));
}

test "parse then serialise: CRLF, blank and broken lines are cleaned away" {
    var list = List(Entry){};
    parse("\r\n3\t10\tC:\\a  \r\n\r\nbroken\r\n 4\t20\tC:\\b", &list);
    try testing.expectEqualStrings("3\t10\tC:\\a\n4\t20\tC:\\b\n", textOf(list.slice()));
}

// --- score

test "score: a visit made just now weighs its full count" {
    try testing.expectEqual(@as(f64, 1), score(entry(1, t0, "x"), t0));
    try testing.expectEqual(@as(f64, 37), score(entry(37, t0, "x"), t0));
    try testing.expectEqual(@as(f64, 0), score(entry(0, t0, "x"), t0));
}

test "score: after 14 days an entry weighs 1/e of a fresh one" {
    const e1 = 0.36787944117144233; // e^-1
    try testing.expectApproxEqAbs(e1, score(entry(1, t0 - 14 * day, "x"), t0), 1e-12);
    try testing.expectApproxEqAbs(10 * e1, score(entry(10, t0 - 14 * day, "x"), t0), 1e-11);
    // and after 28 days, 1/e of that
    try testing.expectApproxEqAbs(e1 * e1, score(entry(1, t0 - 28 * day, "x"), t0), 1e-12);
}

test "score: decay is counted in days, not seconds" {
    // an hour barely matters: the weight is still 0.997 (it was 0 when the
    // age was taken in seconds)
    try testing.expectApproxEqAbs(@as(f64, 0.9970282), score(entry(1, t0 - 3600, "x"), t0), 1e-7);
    try testing.expectApproxEqAbs(@as(f64, 0.9310628), score(entry(1, t0 - day, "x"), t0), 1e-7);
    // about half after ten days
    try testing.expectApproxEqAbs(@as(f64, 0.4895417), score(entry(1, t0 - 10 * day, "x"), t0), 1e-7);
}

test "score: an entry that is weeks or a year old still counts for something" {
    try testing.expectApproxEqAbs(@as(f64, 0.0183156), score(entry(1, t0 - 56 * day, "x"), t0), 1e-7); // e^-4
    const year = score(entry(1, t0 - 365 * day, "x"), t0);
    try testing.expect(year > 0);
    try testing.expect(year < 1e-11);
}

test "score: older is always lower, more visits always higher" {
    var age: i64 = 0;
    while (age < 60) : (age += 1) {
        const newer = score(entry(5, t0 - age * day, "x"), t0);
        const older = score(entry(5, t0 - (age + 1) * day, "x"), t0);
        try testing.expect(older < newer);
        try testing.expect(score(entry(6, t0 - age * day, "x"), t0) > newer);
    }
}

// SKIPPED: zap is wrong here. `now - e.last` is a plain i64 subtraction, so a
// line in dirs.db with a huge negative time (say "1<TAB>-9223372036854775808
// <TAB>C:\x", from a damaged file) overflows: a panic in safe builds and
// undefined behaviour in ReleaseFast, on every `z`. Remove the skip once the
// age is computed without overflow (as a float, or with a saturating minus).
test "score: a time far outside any real date does not overflow" {
    try testing.expectEqual(@as(f64, 0), score(entry(1, std.math.minInt(i64), "x"), t0));
    var list = List(Entry){};
    parse("1\t-9223372036854775808\tC:\\broken\n2\t1799999999\tC:\\fine\n", &list);
    try testing.expectEqualStrings("C:\\fine", pickBest(list.slice(), "", t0));
}

// --- pickBest

const sample = [_]Entry{
    entry(1, t0 - 100, "C:\\Users\\me\\Projects\\zap"),
    entry(5, t0 - 3 * day, "C:\\Users\\me\\Documents"),
    entry(2, t0 - 40 * day, "D:\\Work\\Zap-Legacy"),
    entry(1, t0 - 2 * day, "C:\\Program Files\\Some App"),
};

test "pickBest: the highest score among the paths that contain the query" {
    // 1 visit just now (1.0) beats 2 visits 40 days ago (0.11)
    try testing.expectEqualStrings("C:\\Users\\me\\Projects\\zap", pickBest(&sample, "zap", t0));
    try testing.expectEqualStrings("D:\\Work\\Zap-Legacy", pickBest(&sample, "legacy", t0));
    try testing.expectEqualStrings("C:\\Users\\me\\Documents", pickBest(&sample, "me", t0));
}

test "pickBest: letters match whatever their case, in the query and in the path" {
    try testing.expectEqualStrings("C:\\Users\\me\\Documents", pickBest(&sample, "DOCU", t0));
    try testing.expectEqualStrings("C:\\Users\\me\\Documents", pickBest(&sample, "documents", t0));
    try testing.expectEqualStrings("D:\\Work\\Zap-Legacy", pickBest(&sample, "zap-l", t0));
    try testing.expectEqualStrings("D:\\Work\\Zap-Legacy", pickBest(&sample, "d:\\work", t0));
}

test "pickBest: the query may sit anywhere in the path and span its parts" {
    try testing.expectEqualStrings("C:\\Program Files\\Some App", pickBest(&sample, "m F", t0));
    try testing.expectEqualStrings("C:\\Program Files\\Some App", pickBest(&sample, "files\\some", t0));
    try testing.expectEqualStrings("D:\\Work\\Zap-Legacy", pickBest(&sample, "d:", t0));
    // the whole path is a match for itself
    try testing.expectEqualStrings("D:\\Work\\Zap-Legacy", pickBest(&sample, "D:\\Work\\Zap-Legacy", t0));
}

test "pickBest: an empty query picks the best of all" {
    // 5 visits 3 days ago (4.04) beat 1 visit just now
    try testing.expectEqualStrings("C:\\Users\\me\\Documents", pickBest(&sample, "", t0));
}

test "pickBest: nothing when no path contains the query" {
    try testing.expectEqualStrings("", pickBest(&sample, "nowhere", t0));
    try testing.expectEqualStrings("", pickBest(&sample, "zap\\", t0));
    // the parts of a query are not matched one by one, and / is not \
    try testing.expectEqualStrings("", pickBest(&sample, "me zap", t0));
    try testing.expectEqualStrings("", pickBest(&sample, "Users/me", t0));
    try testing.expectEqualStrings("", pickBest(&.{}, "zap", t0));
    try testing.expectEqualStrings("", pickBest(&.{}, "", t0));
}

test "pickBest: the answer is the entry's own path, not a copy" {
    const got = pickBest(&sample, "legacy", t0);
    try testing.expect(got.ptr == sample[2].path.ptr);
}

test "pickBest: with equal counts the most recent visit wins" {
    const items = [_]Entry{
        entry(3, t0 - 5 * day, "C:\\src\\old"),
        entry(3, t0 - 60, "C:\\src\\new"),
        entry(3, t0 - 2 * day, "C:\\src\\middle"),
    };
    try testing.expectEqualStrings("C:\\src\\new", pickBest(&items, "src", t0));
    // one second is enough
    const close = [_]Entry{ entry(3, t0 - 11, "C:\\src\\a"), entry(3, t0 - 10, "C:\\src\\b") };
    try testing.expectEqualStrings("C:\\src\\b", pickBest(&close, "src", t0));
}

test "pickBest: with equal times the most visited wins" {
    const items = [_]Entry{
        entry(2, t0 - day, "C:\\src\\two"),
        entry(9, t0 - day, "C:\\src\\nine"),
        entry(4, t0 - day, "C:\\src\\four"),
    };
    try testing.expectEqualStrings("C:\\src\\nine", pickBest(&items, "src", t0));
}

test "pickBest: frequency against recency - the 14-day balance" {
    // after 14 days 3 visits still weigh 1.10, 2 visits only 0.74
    const three = [_]Entry{ entry(3, t0 - 14 * day, "C:\\often"), entry(1, t0, "C:\\fresh") };
    try testing.expectEqualStrings("C:\\often", pickBest(&three, "", t0));
    const two = [_]Entry{ entry(2, t0 - 14 * day, "C:\\often"), entry(1, t0, "C:\\fresh") };
    try testing.expectEqualStrings("C:\\fresh", pickBest(&two, "", t0));
    // a folder used a hundred times is not forgotten in a day, or a month
    const hundred = [_]Entry{ entry(100, t0 - 30 * day, "C:\\often"), entry(1, t0, "C:\\fresh") };
    try testing.expectEqualStrings("C:\\often", pickBest(&hundred, "", t0));
}

test "pickBest: of two equal entries the first in the file wins" {
    const items = [_]Entry{ entry(2, t0 - day, "C:\\src\\first"), entry(2, t0 - day, "C:\\src\\second") };
    try testing.expectEqualStrings("C:\\src\\first", pickBest(&items, "src", t0));
}

test "pickBest: an entry with a count of zero or less is never chosen" {
    const items = [_]Entry{ entry(0, t0, "C:\\src\\zero"), entry(-3, t0, "C:\\src\\minus") };
    try testing.expectEqualStrings("", pickBest(&items, "zero", t0));
    try testing.expectEqualStrings("", pickBest(&items, "minus", t0));
    try testing.expectEqualStrings("", pickBest(&items, "", t0));
}

test "pickBest: a very old entry is still found when it is the only match" {
    const items = [_]Entry{ entry(1, t0 - 400 * day, "C:\\archive\\2019"), entry(50, t0, "C:\\src") };
    try testing.expectEqualStrings("C:\\archive\\2019", pickBest(&items, "archive", t0));
}

// --- sortByScore

test "sortByScore: highest score first" {
    var items = sample;
    sortByScore(&items, t0);
    // scores: Documents 4.04, zap 1.00, Some App 0.87, Zap-Legacy 0.11
    try expectEntries(&.{ sample[1], sample[0], sample[3], sample[2] }, &items);
}

test "sortByScore: every entry ages alike, so the order is the same a month on" {
    var items = [_]Entry{ entry(1, t0, "C:\\fresh"), entry(2, t0 - 14 * day, "C:\\often"), entry(3, t0 - 14 * day, "C:\\oftener") };
    sortByScore(&items, t0);
    // 3/e = 1.10, 1, 2/e = 0.74
    try expectEntries(&.{ entry(3, t0 - 14 * day, "C:\\oftener"), entry(1, t0, "C:\\fresh"), entry(2, t0 - 14 * day, "C:\\often") }, &items);
    var later = [_]Entry{ items[2], items[1], items[0] };
    sortByScore(&later, t0 + 30 * day);
    try expectEntries(&items, &later);
}

test "sortByScore: equal scores keep their order" {
    var items = [_]Entry{
        entry(2, t0 - day, "C:\\b"),
        entry(7, t0, "C:\\top"),
        entry(2, t0 - day, "C:\\a"),
        entry(2, t0 - day, "C:\\c"),
    };
    sortByScore(&items, t0);
    try expectEntries(&.{
        entry(7, t0, "C:\\top"),
        entry(2, t0 - day, "C:\\b"),
        entry(2, t0 - day, "C:\\a"),
        entry(2, t0 - day, "C:\\c"),
    }, &items);
}

test "sortByScore: nothing and one entry" {
    var none = [_]Entry{};
    sortByScore(&none, t0);
    var one = [_]Entry{entry(1, t0, "C:\\a")};
    sortByScore(&one, t0);
    try expectEntries(&.{entry(1, t0, "C:\\a")}, &one);
}

// --- visit / drop

test "visit: a new path is added at the end with a count of one" {
    var list = List(Entry){};
    visit(&list, "C:\\a", t0);
    try expectEntries(&.{entry(1, t0, "C:\\a")}, list.slice());
    visit(&list, "C:\\b", t0 + 5);
    try expectEntries(&.{ entry(1, t0, "C:\\a"), entry(1, t0 + 5, "C:\\b") }, list.slice());
}

test "visit: a known path gets one more visit and the new time" {
    var list = listOf(&.{ entry(4, 100, "C:\\a"), entry(2, 200, "C:\\b") });
    visit(&list, "C:\\b", t0);
    try expectEntries(&.{ entry(4, 100, "C:\\a"), entry(3, t0, "C:\\b") }, list.slice());
    visit(&list, "C:\\b", t0 + 1);
    visit(&list, "C:\\a", t0 + 2);
    try expectEntries(&.{ entry(5, t0 + 2, "C:\\a"), entry(4, t0 + 1, "C:\\b") }, list.slice());
}

test "visit: the same folder in another case is the same entry, first spelling kept" {
    var list = listOf(&.{entry(1, 100, "C:\\Users\\Me")});
    visit(&list, "c:\\users\\ME", t0);
    try expectEntries(&.{entry(2, t0, "C:\\Users\\Me")}, list.slice());
}

test "visit: a longer, shorter or differently slashed path is another folder" {
    var list = listOf(&.{entry(1, 100, "C:\\Users\\Me")});
    visit(&list, "C:\\Users", t0);
    visit(&list, "C:\\Users\\Me\\x", t0);
    visit(&list, "C:/Users/Me", t0);
    visit(&list, "C:\\Users\\Me\\", t0);
    try expectEntries(&.{
        entry(1, 100, "C:\\Users\\Me"),
        entry(1, t0, "C:\\Users"),
        entry(1, t0, "C:\\Users\\Me\\x"),
        entry(1, t0, "C:/Users/Me"),
        entry(1, t0, "C:\\Users\\Me\\"),
    }, list.slice());
}

test "visit: the list keeps its own copy of the path" {
    var list = List(Entry){};
    var path = "C:\\a".*;
    visit(&list, &path, t0);
    path[3] = 'z';
    try testing.expectEqualStrings("C:\\a", list.slice()[0].path);
}

test "drop: removes the entry and reports it" {
    var list = listOf(&.{ entry(1, 1, "C:\\a"), entry(2, 2, "C:\\b") });
    try testing.expect(drop(&list, "C:\\b"));
    try expectEntries(&.{entry(1, 1, "C:\\a")}, list.slice());
    try testing.expect(drop(&list, "C:\\a"));
    try expectEntries(&.{}, list.slice());
}

test "drop: the last entry takes the place of the removed one" {
    var list = listOf(&.{ entry(1, 1, "C:\\a"), entry(2, 2, "C:\\b"), entry(3, 3, "C:\\c"), entry(4, 4, "C:\\d") });
    try testing.expect(drop(&list, "C:\\a"));
    try expectEntries(&.{ entry(4, 4, "C:\\d"), entry(2, 2, "C:\\b"), entry(3, 3, "C:\\c") }, list.slice());
}

test "drop: the path is matched whatever its case" {
    var list = listOf(&.{ entry(1, 1, "C:\\Users\\Me"), entry(2, 2, "C:\\b") });
    try testing.expect(drop(&list, "c:\\USERS\\me"));
    try expectEntries(&.{entry(2, 2, "C:\\b")}, list.slice());
}

test "drop: a path that is not there changes nothing" {
    var list = listOf(&.{ entry(1, 1, "C:\\a"), entry(2, 2, "C:\\b") });
    try testing.expect(!drop(&list, "C:\\c"));
    try testing.expect(!drop(&list, "C:\\"));
    try testing.expect(!drop(&list, "C:\\a\\"));
    try testing.expect(!drop(&list, ""));
    try expectEntries(&.{ entry(1, 1, "C:\\a"), entry(2, 2, "C:\\b") }, list.slice());
    var empty = List(Entry){};
    try testing.expect(!drop(&empty, "C:\\a"));
}

test "drop: only the first of two entries for one path goes" {
    var list = listOf(&.{ entry(1, 1, "C:\\a"), entry(2, 2, "C:\\b"), entry(3, 3, "C:\\A") });
    try testing.expect(drop(&list, "C:\\a"));
    try expectEntries(&.{ entry(3, 3, "C:\\A"), entry(2, 2, "C:\\b") }, list.slice());
}

// --- the database file (Windows only)

// A config folder of our own for one test, so that dirs.db is a temp file:
//     const cfg = TempConfig.start();
//     defer cfg.finish();
const TempConfig = struct {
    dir: []u8,

    fn start() TempConfig {
        const dir = testing_helpers.tempDir("zodb");
        common.testConfigDir = dir;
        return .{ .dir = dir };
    }

    fn finish(self: TempConfig) void {
        common.testConfigDir = null;
        testing_helpers.removeTree(self.dir);
    }

    fn dbText(_: TempConfig) ?[]u8 {
        return win.readFileAlloc(common.zdbFile(), common.a);
    }

    fn setDbText(_: TempConfig, text: []const u8) void {
        testing_helpers.writeFile(common.zdbFile(), text);
    }

    // how many files and folders the config folder holds
    fn fileCount(self: TempConfig) usize {
        var it = win.FindIter.open(testing_helpers.join(self.dir, "*"), common.a) orelse return 0;
        var n: usize = 0;
        while (it.next()) |_| {
            const name = it.name(common.a);
            if (!std.mem.eql(u8, name, ".") and !std.mem.eql(u8, name, "..")) n += 1;
        }
        it.close();
        return n;
    }
};

fn dbEntries(cfg: TempConfig) []Entry {
    var list = List(Entry){};
    parse(cfg.dbText() orelse "", &list);
    return list.slice();
}

test "record: the first visit creates the database" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const cfg = TempConfig.start();
    defer cfg.finish();
    try testing.expect(cfg.dbText() == null);

    const before = win.nowUnixSec();
    record("C:\\Program Files\\Some App");
    const after = win.nowUnixSec();

    const got = dbEntries(cfg);
    try testing.expectEqual(@as(usize, 1), got.len);
    try testing.expectEqualStrings("C:\\Program Files\\Some App", got[0].path);
    try testing.expectEqual(@as(i64, 1), got[0].count);
    try testing.expect(got[0].last >= before and got[0].last <= after);
    // exactly one line in the documented format, and no temp file left over
    const want = std.fmt.allocPrint(common.a, "1\t{d}\tC:\\Program Files\\Some App\n", .{got[0].last}) catch unreachable;
    try testing.expectEqualStrings(want, cfg.dbText().?);
    try testing.expectEqual(@as(usize, 1), cfg.fileCount());
}

test "record: counts visits per folder, whatever the case, and keeps the others" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const cfg = TempConfig.start();
    defer cfg.finish();
    cfg.setDbText("4\t1000\tC:\\Users\\Me\r\n\r\nrubbish\r\n2\t2000\tD:\\Work\r\n");

    const before = win.nowUnixSec();
    record("c:\\users\\me");
    record("E:\\new");
    record("C:\\Users\\Me");
    const after = win.nowUnixSec();

    const got = dbEntries(cfg);
    try testing.expectEqual(@as(usize, 3), got.len);
    try testing.expectEqualStrings("C:\\Users\\Me", got[0].path);
    try testing.expectEqual(@as(i64, 6), got[0].count);
    try testing.expect(got[0].last >= before and got[0].last <= after);
    try expectEntries(&.{entry(2, 2000, "D:\\Work")}, got[1..2]);
    try testing.expectEqualStrings("E:\\new", got[2].path);
    try testing.expectEqual(@as(i64, 1), got[2].count);
    try testing.expect(got[2].last >= before and got[2].last <= after);
    // the file was rewritten tidily: LF only, the broken line gone
    try testing.expect(std.mem.indexOfScalar(u8, cfg.dbText().?, '\r') == null);
    try testing.expect(std.mem.indexOf(u8, cfg.dbText().?, "rubbish") == null);
    try testing.expectEqual(@as(usize, 1), cfg.fileCount());
}

test "record: what another shell wrote in between is kept" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const cfg = TempConfig.start();
    defer cfg.finish();

    record("C:\\mine");
    // another zap, meanwhile: five more visits to our folder, and one of its own
    cfg.setDbText("6\t1000\tC:\\mine\n3\t2000\tD:\\theirs\n");
    const before = win.nowUnixSec();
    record("C:\\mine");

    const got = dbEntries(cfg);
    try testing.expectEqual(@as(usize, 2), got.len);
    try testing.expectEqualStrings("C:\\mine", got[0].path);
    try testing.expectEqual(@as(i64, 7), got[0].count);
    try testing.expect(got[0].last >= before);
    try expectEntries(&.{entry(3, 2000, "D:\\theirs")}, got[1..]);

    // and the other way round: an entry the other shell removed stays removed
    cfg.setDbText("3\t2000\tD:\\theirs\n");
    record("D:\\theirs");
    const again = dbEntries(cfg);
    try testing.expectEqual(@as(usize, 1), again.len);
    try testing.expectEqualStrings("D:\\theirs", again[0].path);
    try testing.expectEqual(@as(i64, 4), again[0].count);
}

test "forget: removes one folder from the database, whatever the case" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const cfg = TempConfig.start();
    defer cfg.finish();
    cfg.setDbText("4\t1000\tC:\\Users\\Me\n2\t2000\tD:\\Work\n1\t3000\tE:\\x\n");

    forget("d:\\WORK");
    try testing.expectEqualStrings("4\t1000\tC:\\Users\\Me\n1\t3000\tE:\\x\n", cfg.dbText().?);
    forget("C:\\Users\\Me");
    try testing.expectEqualStrings("1\t3000\tE:\\x\n", cfg.dbText().?);
    forget("E:\\x");
    // the last one gone: an empty file, not a missing one
    try testing.expectEqualStrings("", cfg.dbText().?);
    try testing.expectEqual(@as(usize, 1), cfg.fileCount());
}

test "forget: a folder that is not in the database leaves the file untouched" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const cfg = TempConfig.start();
    defer cfg.finish();

    // no database: none is created
    forget("C:\\a");
    try testing.expect(cfg.dbText() == null);
    try testing.expectEqual(@as(usize, 0), cfg.fileCount());

    // an untidy one is not rewritten
    const text = "4\t1000\tC:\\Users\\Me\r\n\r\nrubbish\r\n";
    cfg.setDbText(text);
    forget("C:\\Users");
    try testing.expectEqualStrings(text, cfg.dbText().?);
}

test "best: reads the database and returns the best match, or nothing" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const cfg = TempConfig.start();
    defer cfg.finish();

    // no database yet
    try testing.expectEqualStrings("", best("zap"));
    try testing.expectEqualStrings("", best(""));

    const now = win.nowUnixSec();
    cfg.setDbText(std.fmt.allocPrint(common.a, "1\t{d}\tC:\\src\\zap\n9\t{d}\tC:\\Users\\Me\\Documents\n3\t{d}\tD:\\old\\Zap\n", .{ now - 60, now - day, now - 100 * day }) catch unreachable);
    try testing.expectEqualStrings("C:\\src\\zap", best("ZAP"));
    try testing.expectEqualStrings("D:\\old\\Zap", best("old"));
    try testing.expectEqualStrings("C:\\Users\\Me\\Documents", best(""));
    try testing.expectEqualStrings("", best("nowhere"));
    // looking does not write
    try testing.expectEqual(@as(usize, 1), cfg.fileCount());

    // the file is read again every time: another shell's change is seen
    cfg.setDbText(std.fmt.allocPrint(common.a, "1\t{d}\tE:\\elsewhere\\zap\n", .{now}) catch unreachable);
    try testing.expectEqualStrings("E:\\elsewhere\\zap", best("zap"));
    try testing.expectEqualStrings("", best("old"));
}

test "best: the answer outlives the next call into the database" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const cfg = TempConfig.start();
    defer cfg.finish();
    cfg.setDbText(std.fmt.allocPrint(common.a, "1\t{d}\tC:\\src\\zap\n", .{win.nowUnixSec()}) catch unreachable);
    const got = best("zap");
    forget(got); // frees the entry the answer was copied from
    _ = best("");
    try testing.expectEqualStrings("C:\\src\\zap", got);
}

test "top: the n best entries, best first" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const cfg = TempConfig.start();
    defer cfg.finish();

    try testing.expectEqual(@as(usize, 0), top(10).len);

    const now = win.nowUnixSec();
    const text = std.fmt.allocPrint(common.a, "1\t{d}\tC:\\one\n9\t{d}\tC:\\nine\n3\t{d}\tC:\\three\n5\t{d}\tC:\\five-but-old\n", .{ now - day, now - day, now - day, now - 100 * day }) catch unreachable;
    cfg.setDbText(text);
    try expectEntries(&.{
        entry(9, now - day, "C:\\nine"),
        entry(3, now - day, "C:\\three"),
        entry(1, now - day, "C:\\one"),
        entry(5, now - 100 * day, "C:\\five-but-old"),
    }, top(10));
    try expectEntries(&.{ entry(9, now - day, "C:\\nine"), entry(3, now - day, "C:\\three") }, top(2));
    try testing.expectEqual(@as(usize, 4), top(4).len);
    try testing.expectEqual(@as(usize, 0), top(0).len);
    // looking does not write: the file keeps its own order
    try testing.expectEqualStrings(text, cfg.dbText().?);
    try testing.expectEqual(@as(usize, 1), cfg.fileCount());
}

extern "kernel32" fn CreateFileW(name: [*:0]const u16, access: win.DWORD, share: win.DWORD, attrs: ?*const win.SECURITY_ATTRIBUTES, disposition: win.DWORD, flags: win.DWORD, template: ?*anyopaque) win.HANDLE;
const FILE_SHARE_DELETE: win.DWORD = 4;

test "load: a database that is there but cannot be read is never replaced" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const cfg = TempConfig.start();
    defer cfg.finish();

    // a missing file is an empty database, and may be written
    try testing.expect(load());
    try testing.expectEqual(@as(usize, 0), entries.len);

    const text = std.fmt.allocPrint(common.a, "4\t{d}\tC:\\Users\\Me\n2\t{d}\tD:\\Work\n", .{ win.nowUnixSec() - day, win.nowUnixSec() }) catch unreachable;
    cfg.setDbText(text);
    try testing.expect(load());
    try testing.expectEqual(@as(usize, 2), entries.len);

    // Someone holds the file and lets nobody read it. Renaming over it is
    // allowed (FILE_SHARE_DELETE), so only load()'s answer protects it.
    const nameW = try win.utf8ToUtf16Z(common.zdbFile());
    const lock = CreateFileW(nameW.ptr, win.GENERIC_READ, FILE_SHARE_DELETE, null, win.OPEN_EXISTING, 0, null);
    try testing.expect(lock != win.INVALID_HANDLE_VALUE);
    {
        defer _ = win.CloseHandle(lock);
        try testing.expect(win.readFileAlloc(common.zdbFile(), common.a) == null);
        try testing.expect(!load());
        try testing.expectEqual(@as(usize, 0), entries.len);
        record("E:\\new");
        record("C:\\Users\\Me");
        forget("D:\\Work");
        // reading still works on what there is: nothing
        try testing.expectEqualStrings("", best("work"));
        try testing.expectEqual(@as(usize, 0), top(10).len);
    }

    // released: everything is as it was, and no temp file was left behind
    try testing.expectEqualStrings(text, cfg.dbText().?);
    try testing.expectEqual(@as(usize, 1), cfg.fileCount());
    try testing.expectEqualStrings("D:\\Work", best("work"));
}
