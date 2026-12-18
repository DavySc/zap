// zap — helpers shared by the unit tests
const std = @import("std");
const builtin = @import("builtin");

pub const onWindows = builtin.os.tag == .windows;

// First line of a test that needs real files, folders or processes:
//     if (!testing.onWindows) return error.SkipZigTest;
// The check is known at compile time, so the rest of the test is not even
// compiled elsewhere and may call any Win32 function.

// --- Windows-only helpers: temp folders and output capture --------------------
//
// Everything below touches real files, so call it only after the onWindows
// check. Memory comes from common.a and is simply left to the test process.

const win = @import("../win.zig");
const common = @import("../common.zig");

extern "kernel32" fn GetCurrentProcessId() u32;
extern "kernel32" fn RemoveDirectoryW(path: [*:0]const u16) i32;
extern "kernel32" fn DeleteFileW(path: [*:0]const u16) i32;
const FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x400;

var tempCounter: usize = 0;

// a name under %TEMP% that no other test (or test process) is using
fn tempName(tag: []const u8) []u8 {
    const base = win.envVar("TEMP", common.a) orelse @panic("TEMP is not set");
    tempCounter += 1;
    return std.fmt.allocPrint(common.a, "{s}\\zap-test-{d}-{d}-{s}", .{ base, GetCurrentProcessId(), tempCounter, tag }) catch unreachable;
}

// "dir\name"
pub fn join(dir: []const u8, name: []const u8) []u8 {
    return common.concat(&.{ dir, "\\", name });
}

// A new empty folder; `tag` only makes the name recognisable. Pair it with
//     defer testing_helpers.removeTree(dir);
pub fn tempDir(tag: []const u8) []u8 {
    const path = tempName(tag);
    removeTree(path); // left behind by a crashed run with the same process id
    win.makeDir(path, common.a);
    if (!win.isDirectory(path, common.a)) @panic("cannot create a temp folder");
    return path;
}

pub fn writeFile(path: []const u8, bytes: []const u8) void {
    if (!win.writeFileAll(path, bytes, common.a)) @panic("cannot write a test file");
}

pub fn removeFile(path: []const u8) void {
    const w = win.utf8ToUtf16Z(path) catch return;
    _ = DeleteFileW(w.ptr);
}

// A folder and everything in it; a missing path is fine. Only for what
// tempDir made: an empty or mistaken path here would delete real files.
pub fn removeTree(path: []const u8) void {
    if (std.mem.indexOf(u8, path, "\\zap-test-") == null) @panic("removeTree: not a test folder");
    if (win.FindIter.open(join(path, "*"), common.a)) |found| {
        var it = found;
        while (it.next()) |data| {
            const name = it.name(common.a);
            if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;
            const child = join(path, name);
            // a junction or folder link is removed itself, never followed
            const link = data.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT != 0;
            if (it.isDir() and !link) {
                removeTree(child);
            } else if (it.isDir()) {
                const cw = win.utf8ToUtf16Z(child) catch continue;
                _ = RemoveDirectoryW(cw.ptr);
            } else removeFile(child);
        }
    }
    const w = win.utf8ToUtf16Z(path) catch return;
    _ = RemoveDirectoryW(w.ptr);
}

// What a Sink (or a child process given `h`) wrote, by way of a temp file:
//     var cap = testing_helpers.Capture.start();
//     defer cap.discard();
//     builtins.runBuiltin(argv, cap.sink());
//     try std.testing.expectEqualStrings("...", cap.finish());
pub const Capture = struct {
    path: []u8,
    h: win.HANDLE,

    pub fn start() Capture {
        const path = tempName("capture.txt");
        const h = win.openWrite(path, false, common.a) orelse @panic("cannot create a capture file");
        return .{ .path = path, .h = h };
    }

    // never a console, so no colour codes are expected in the output
    pub fn sink(self: *const Capture) common.Sink {
        return common.Sink.fromHandle(self.h);
    }

    // closes and deletes the file; call it at most once
    pub fn finish(self: *Capture) []u8 {
        _ = win.CloseHandle(self.h);
        self.h = null;
        const bytes = win.readFileAlloc(self.path, common.a) orelse @panic("cannot read a capture file");
        removeFile(self.path);
        return bytes;
    }

    // For `defer`: closes and deletes whatever finish() did not get to, so a
    // failed expectation leaves no file in %TEMP%. Harmless after finish().
    pub fn discard(self: *Capture) void {
        if (self.h != null) {
            _ = win.CloseHandle(self.h);
            self.h = null;
        }
        removeFile(self.path);
    }
};
