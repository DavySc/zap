// zap — a stand-in for the few kernel32 calls the unit tests reach, so that
// `zig build test` also runs on a machine that is not Windows. Only tests.zig
// imports this, and only there. There is no file system behind it: tests that
// need real files skip themselves off Windows (see testing.windowsOnly).
const std = @import("std");

const a = std.heap.c_allocator;
const Var = struct { name: []u16, value: []u16 };
var vars: [64]?Var = @splat(null);

fn nameEql(x: []const u16, y: []const u16) bool {
    if (x.len != y.len) return false;
    for (x, y) |p, q| {
        const lp = if (p < 128) std.ascii.toLower(@intCast(p)) else p;
        const lq = if (q < 128) std.ascii.toLower(@intCast(q)) else q;
        if (lp != lq) return false;
    }
    return true;
}

export fn GetEnvironmentVariableW(name: [*:0]const u16, buf: [*]u16, size: u32) callconv(.c) u32 {
    const want = std.mem.span(name);
    for (vars) |slot| {
        const v = slot orelse continue;
        if (!nameEql(v.name, want)) continue;
        if (v.value.len + 1 > size) return @intCast(v.value.len + 1);
        @memcpy(buf[0..v.value.len], v.value);
        buf[v.value.len] = 0;
        return @intCast(v.value.len);
    }
    return 0;
}

export fn SetEnvironmentVariableW(name: [*:0]const u16, value: ?[*:0]const u16) callconv(.c) i32 {
    const want = std.mem.span(name);
    var free: ?usize = null;
    for (&vars, 0..) |*slot, i| {
        if (slot.*) |v| {
            if (!nameEql(v.name, want)) continue;
            a.free(v.name);
            a.free(v.value);
            slot.* = null;
        }
        if (free == null and slot.* == null) free = i;
    }
    const val = value orelse return 1;
    const i = free orelse return 0;
    vars[i] = .{
        .name = a.dupe(u16, want) catch return 0,
        .value = a.dupe(u16, std.mem.span(val)) catch return 0,
    };
    return 1;
}

export fn GetSystemDirectoryW(buf: [*]u16, size: u32) callconv(.c) u32 {
    const dir = std.unicode.utf8ToUtf16LeStringLiteral("C:\\Windows\\System32");
    if (dir.len + 1 > size) return @intCast(dir.len + 1);
    @memcpy(buf[0..dir.len], dir);
    buf[dir.len] = 0;
    return @intCast(dir.len);
}

// no file exists
export fn GetFileAttributesW(path: [*:0]const u16) callconv(.c) u32 {
    _ = path;
    return 0xFFFFFFFF;
}

export fn GetFileAttributesExW(path: [*:0]const u16, level: u32, data: *anyopaque) callconv(.c) i32 {
    _ = path;
    _ = level;
    _ = data;
    return 0;
}

// every drive is a fixed disk
export fn GetDriveTypeW(root: [*:0]const u16) callconv(.c) u32 {
    _ = root;
    return 3;
}

export fn Sleep(ms: u32) callconv(.c) void {
    _ = ms;
}

// ... and none can be made: only here so that code which may create a folder
// links; the tests never rely on it
export fn CreateDirectoryW(path: [*:0]const u16, attrs: ?*anyopaque) callconv(.c) i32 {
    _ = path;
    _ = attrs;
    return 0;
}

// ... so no search finds anything either
export fn FindFirstFileW(pattern: [*:0]const u16, data: *anyopaque) callconv(.c) ?*anyopaque {
    _ = pattern;
    _ = data;
    return @ptrFromInt(std.math.maxInt(usize)); // INVALID_HANDLE_VALUE
}

export fn FindNextFileW(h: ?*anyopaque, data: *anyopaque) callconv(.c) i32 {
    _ = h;
    _ = data;
    return 0;
}

export fn FindClose(h: ?*anyopaque) callconv(.c) i32 {
    _ = h;
    return 1;
}

// --- completer: the variables above as one block, "NAME=value\0...\0"

var envBlock: []u16 = &.{};

export fn GetEnvironmentStringsW() callconv(.c) ?[*]u16 {
    var len: usize = 1;
    for (vars) |slot| {
        const v = slot orelse continue;
        len += v.name.len + 1 + v.value.len + 1;
    }
    a.free(envBlock);
    envBlock = a.alloc(u16, len) catch return null;
    var i: usize = 0;
    for (vars) |slot| {
        const v = slot orelse continue;
        @memcpy(envBlock[i .. i + v.name.len], v.name);
        i += v.name.len;
        envBlock[i] = '=';
        @memcpy(envBlock[i + 1 .. i + 1 + v.value.len], v.value);
        i += 1 + v.value.len;
        envBlock[i] = 0;
        i += 1;
    }
    envBlock[i] = 0;
    return envBlock.ptr;
}

// the block is reused by the next call instead
export fn FreeEnvironmentStringsW(block: [*]u16) callconv(.c) i32 {
    _ = block;
    return 1;
}
