// zap-zig — common helpers: paths, output sink, growable list
const std = @import("std");
const win = @import("win.zig");

pub const a = std.heap.c_allocator; // libc is linked (replxx), so this is available

// paths that survive the whole session, computed lazily and cached
fn envCached(comptime name: [:0]const u8) []const u8 {
    const S = struct {
        var value: ?[]u8 = null;
    };
    if (S.value == null) S.value = win.envVar(name, a) orelse (a.dupe(u8, "") catch unreachable);
    return S.value.?;
}

pub fn homeDir() []const u8 {
    return envCached("USERPROFILE");
}

pub fn localAppData() []const u8 {
    return envCached("LOCALAPPDATA");
}

pub fn configDir() []const u8 {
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
    const S = struct {
        var value: ?[]u8 = null;
    };
    if (S.value == null) S.value = std.fmt.allocPrint(a, "{s}\\history.txt", .{configDir()}) catch unreachable;
    return S.value.?;
}

pub fn zdbFile() []const u8 {
    const S = struct {
        var value: ?[]u8 = null;
    };
    if (S.value == null) S.value = std.fmt.allocPrint(a, "{s}\\dirs.db", .{configDir()}) catch unreachable;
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
