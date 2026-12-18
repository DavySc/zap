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
var loaded = false;

fn load() void {
    if (loaded) return;
    loaded = true;
    const bytes = win.readFileAlloc(common.zdbFile(), common.a) orelse return;
    defer common.a.free(bytes);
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
        entries.append(.{ .path = common.a.dupe(u8, path) catch unreachable, .count = count, .last = last });
    }
}

fn save() void {
    var out = List(u8){};
    for (entries.slice()) |e| {
        const line = std.fmt.allocPrint(common.a, "{d}\t{d}\t{s}\n", .{ e.count, e.last, e.path }) catch continue;
        out.appendSlice(line);
        common.a.free(line);
    }
    _ = win.writeFileAll(common.zdbFile(), out.slice(), common.a);
}

pub fn record(path: []const u8) void {
    load();
    const now = win.nowUnixSec();
    for (entries.slice()) |*e| {
        if (std.ascii.eqlIgnoreCase(e.path, path)) {
            e.count += 1;
            e.last = now;
            save();
            return;
        }
    }
    entries.append(.{ .path = common.a.dupe(u8, path) catch unreachable, .count = 1, .last = now });
    save();
}

fn score(e: Entry, now: i64) f64 {
    const ageSec: f64 = @floatFromInt(now - e.last);
    const ageDays = ageSec / 86400.0;
    const count: f64 = @floatFromInt(e.count);
    return count * @exp(-ageDays / 14.0); // ~half-weight every ~10 days
}

pub fn best(query: []const u8) []const u8 {
    load();
    const now = win.nowUnixSec();
    const q = common.toLower(query);
    var bestPath: []const u8 = "";
    var bestScore: f64 = 0;
    for (entries.slice()) |e| {
        const p = common.toLower(e.path);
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

pub fn top(n: usize) []Entry {
    load();
    const now = win.nowUnixSec();
    const S = struct {
        fn less(now2: i64, x: Entry, y: Entry) bool {
            return score(x, now2) > score(y, now2);
        }
    };
    const items = entries.slice();
    std.mem.sort(Entry, items, now, S.less);
    const count = @min(n, items.len);
    return items[0..count];
}
