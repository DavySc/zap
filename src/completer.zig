// zap-zig — completion implementation: commands (first token) and paths (others)
const std = @import("std");
const replxx = @import("replxx.zig");
const win = @import("win.zig");
const common = @import("common.zig");
const builtins = @import("builtins.zig");
const exec = @import("exec.zig");

const List = common.List;
const a = common.a;
const breakChars = " \t|<>'\"";

fn ciPrefix(prefix: []const u8, s: []const u8) bool {
    if (prefix.len > s.len) return false;
    return std.ascii.eqlIgnoreCase(s[0..prefix.len], prefix);
}

// arena for strings handed to replxx: replxx copies them immediately, so this
// resets safely at the start of every callback
var cbArena = std.heap.ArenaAllocator.init(a);

fn arenaDupZ(s: []const u8) [:0]u8 {
    const buf = cbArena.allocator().alloc(u8, s.len + 1) catch unreachable;
    @memcpy(buf[0..s.len], s);
    buf[s.len] = 0;
    return buf[0..s.len :0];
}

fn addMatches(completions: *replxx.Completions, prefix: []const u8, candidates: []const []const u8) void {
    for (candidates) |c| {
        if (!ciPrefix(prefix, c)) continue;
        const z = arenaDupZ(c);
        replxx.replxx_add_completion(completions, z.ptr);
    }
}

fn addPathMatches(completions: *replxx.Completions, dirPart: []const u8, prefix: []const u8) void {
    const Row = struct { name: []u8, isDir: bool };
    var rows = List(Row){};
    const listDir = if (dirPart.len == 0) "." else dirPart;
    const pattern = common.concat(&.{ listDir, "\\*" });
    var it = win.FindIter.open(pattern, a) orelse return;
    while (it.next()) |_| {
        const name = it.name(a);
        if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;
        if (prefix.len != 0 and prefix[0] != '.' and name.len > 0 and name[0] == '.') continue;
        if (!ciPrefix(prefix, name)) continue;
        rows.append(.{ .name = name, .isDir = it.isDir() });
    }
    it.close();
    const S = struct {
        fn less(_: void, x: Row, y: Row) bool {
            return std.mem.lessThan(u8, common.toLower(x.name), common.toLower(y.name));
        }
    };
    std.mem.sort(Row, rows.slice(), {}, S.less);
    for (rows.slice()) |r| {
        const suffix: []const u8 = if (r.isDir) "\\" else "";
        const text = common.concat(&.{ dirPart, r.name, suffix });
        const z = arenaDupZ(text);
        replxx.replxx_add_completion(completions, z.ptr);
    }
}

pub fn completionCb(input: [*:0]const u8, completions: *replxx.Completions, contextLen: *c_int, userData: ?*anyopaque) callconv(.c) void {
    _ = userData;
    _ = cbArena.reset(.retain_capacity);
    const line = std.mem.span(input);
    if (line.len == 0) return;

    // start of current word
    var start = line.len;
    while (start > 0 and std.mem.indexOfScalar(u8, breakChars, line[start - 1]) == null) start -= 1;
    const word = line[start..];
    contextLen.* = @intCast(win.codePoints(word));
    if (word.len == 0) return;

    // is this the first token of the line?
    var first = true;
    for (line[0..start]) |c| {
        if (std.mem.indexOfScalar(u8, breakChars, c) == null) {
            first = false;
            break;
        }
    }

    if (first and std.mem.indexOfAny(u8, word, "/\\") == null) {
        addMatches(completions, word, builtins.builtinNames());
        addMatches(completions, word, exec.pathCommandNames());
        return;
    }

    // path completion: split into directory part + prefix
    if (std.mem.lastIndexOfAny(u8, word, "/\\")) |sep| {
        const dirPart = word[0 .. sep + 1];
        const prefix = word[sep + 1 ..];
        addPathMatches(completions, dirPart, prefix);
    } else {
        addPathMatches(completions, "", word);
    }
}
