// zap e2e — probe.exe: a tiny program for the end-to-end tests to run through
// zap. Each mode reports one thing the tests need to see from the inside of a
// child process. Talks to Win32 directly so that nothing sits between zap and
// what is being measured.
//
//   probe args <a> <b> ...   print each argument as received, one per line: [a]
//   probe ctrlc              print "ignored" or "default": is Ctrl-C switched off here?
//   probe spew <bytes>       write that many bytes to stdout; exit 9 if the pipe breaks
//   probe first              read one chunk of stdin, print "got", exit (reader that leaves early)
//   probe cat                copy stdin to stdout
//   probe both               write "out" to stdout and "err" to stderr
//   probe exit <code>        exit with that code
//   probe sleep <ms>         wait
const std = @import("std");

const HANDLE = ?*anyopaque;
extern "kernel32" fn GetStdHandle(n: u32) callconv(.winapi) HANDLE;
extern "kernel32" fn WriteFile(h: HANDLE, buf: [*]const u8, n: u32, written: ?*u32, ov: ?*anyopaque) callconv(.winapi) i32;
extern "kernel32" fn ReadFile(h: HANDLE, buf: [*]u8, n: u32, got: *u32, ov: ?*anyopaque) callconv(.winapi) i32;
extern "kernel32" fn GetCommandLineW() callconv(.winapi) [*:0]const u16;
extern "kernel32" fn ExitProcess(code: u32) callconv(.winapi) noreturn;
extern "kernel32" fn Sleep(ms: u32) callconv(.winapi) void;
extern "kernel32" fn WideCharToMultiByte(cp: u32, flags: u32, w: [*]const u16, wn: i32, out: ?[*]u8, outn: i32, def: ?*anyopaque, used: ?*anyopaque) callconv(.winapi) i32;
extern "shell32" fn CommandLineToArgvW(line: [*:0]const u16, count: *i32) callconv(.winapi) ?[*][*:0]u16;

const stdin_id: u32 = @bitCast(@as(i32, -10));
const stdout_id: u32 = @bitCast(@as(i32, -11));
const stderr_id: u32 = @bitCast(@as(i32, -12));

fn out(bytes: []const u8) bool {
    var off: usize = 0;
    while (off < bytes.len) {
        var n: u32 = 0;
        if (WriteFile(GetStdHandle(stdout_id), bytes.ptr + off, @intCast(bytes.len - off), &n, null) == 0) return false;
        off += n;
    }
    return true;
}

fn utf8(w: [*:0]const u16, buf: []u8) []u8 {
    const n = WideCharToMultiByte(65001, 0, w, @intCast(std.mem.len(w)), buf.ptr, @intCast(buf.len), null, null);
    return buf[0..@intCast(@max(n, 0))];
}

fn number(s: []const u8) u32 {
    return std.fmt.parseInt(u32, s, 10) catch 0;
}

pub fn main() void {
    var argc: i32 = 0;
    const argv = CommandLineToArgvW(GetCommandLineW(), &argc) orelse ExitProcess(100);
    const count: usize = @intCast(argc);
    if (count < 2) ExitProcess(100);

    var modeBuf: [64]u8 = undefined;
    const mode = utf8(argv[1], &modeBuf);
    var argBuf: [8192]u8 = undefined;
    const arg: []const u8 = if (count > 2) utf8(argv[2], &argBuf) else "";

    if (std.mem.eql(u8, mode, "both")) {
        _ = out("out\n");
        var n: u32 = 0;
        _ = WriteFile(GetStdHandle(stderr_id), "err\n", 4, &n, null);
        ExitProcess(0);
    }
    if (std.mem.eql(u8, mode, "args")) {
        for (2..count) |i| {
            var buf: [8192]u8 = undefined;
            _ = out("[");
            _ = out(utf8(argv[i], &buf));
            _ = out("]\n");
        }
        ExitProcess(0);
    }
    if (std.mem.eql(u8, mode, "ctrlc")) {
        // what SetConsoleCtrlHandler(null, TRUE) sets, and what a child inherits
        const ignored = std.os.windows.peb().ProcessParameters.ConsoleFlags & 1 != 0;
        _ = out(if (ignored) "ignored\n" else "default\n");
        ExitProcess(0);
    }
    if (std.mem.eql(u8, mode, "spew")) {
        const line = "0123456789012345678901234567890123456789012345678901234567890123456789012345678\n";
        var left: usize = number(arg);
        while (left > 0) {
            const n = @min(left, line.len);
            if (!out(line[line.len - n ..])) ExitProcess(9);
            left -= n;
        }
        ExitProcess(0);
    }
    if (std.mem.eql(u8, mode, "first")) {
        var buf: [256]u8 = undefined;
        var got: u32 = 0;
        _ = ReadFile(GetStdHandle(stdin_id), &buf, buf.len, &got, null);
        _ = out("got\n");
        ExitProcess(0);
    }
    if (std.mem.eql(u8, mode, "cat")) {
        var buf: [4096]u8 = undefined;
        while (true) {
            var got: u32 = 0;
            if (ReadFile(GetStdHandle(stdin_id), &buf, buf.len, &got, null) == 0 or got == 0) break;
            if (!out(buf[0..got])) ExitProcess(9);
        }
        ExitProcess(0);
    }
    if (std.mem.eql(u8, mode, "exit")) ExitProcess(number(arg));
    if (std.mem.eql(u8, mode, "sleep")) {
        Sleep(number(arg));
        ExitProcess(0);
    }
    ExitProcess(100);
}
