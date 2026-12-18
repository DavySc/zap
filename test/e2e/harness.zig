// zap e2e — the harness: runs the real zap.exe the way a user or a terminal
// would, and collects what came out. Raw Win32, like zap itself.
//
// Every run is put in a job object and given a time limit, so a zap that
// hangs (the bug several of these tests exist to catch) is killed together
// with whatever it started, and reported as a failure rather than stalling
// the whole suite.
const std = @import("std");

pub const a = std.heap.c_allocator;

const HANDLE = ?*anyopaque;
const BOOL = i32;
const DWORD = u32;
const INVALID: HANDLE = @ptrFromInt(std.math.maxInt(usize));

const SECURITY_ATTRIBUTES = extern struct { nLength: DWORD, lpSecurityDescriptor: ?*anyopaque, bInheritHandle: BOOL };
const STARTUPINFOW = extern struct {
    cb: DWORD,
    lpReserved: ?[*:0]const u16 = null,
    lpDesktop: ?[*:0]const u16 = null,
    lpTitle: ?[*:0]const u16 = null,
    dwX: DWORD = 0,
    dwY: DWORD = 0,
    dwXSize: DWORD = 0,
    dwYSize: DWORD = 0,
    dwXCountChars: DWORD = 0,
    dwYCountChars: DWORD = 0,
    dwFillAttribute: DWORD = 0,
    dwFlags: DWORD = 0,
    wShowWindow: u16 = 0,
    cbReserved2: u16 = 0,
    lpReserved2: ?*anyopaque = null,
    hStdInput: HANDLE = null,
    hStdOutput: HANDLE = null,
    hStdError: HANDLE = null,
};
const PROCESS_INFORMATION = extern struct { hProcess: HANDLE, hThread: HANDLE, dwProcessId: DWORD, dwThreadId: DWORD };
const IO_COUNTERS = extern struct { r: [6]u64 };
const JOBOBJECT_BASIC_LIMIT_INFORMATION = extern struct {
    PerProcessUserTimeLimit: i64,
    PerJobUserTimeLimit: i64,
    LimitFlags: DWORD,
    MinimumWorkingSetSize: usize,
    MaximumWorkingSetSize: usize,
    ActiveProcessLimit: DWORD,
    Affinity: usize,
    PriorityClass: DWORD,
    SchedulingClass: DWORD,
};
const JOBOBJECT_EXTENDED_LIMIT_INFORMATION = extern struct {
    BasicLimitInformation: JOBOBJECT_BASIC_LIMIT_INFORMATION,
    IoInfo: IO_COUNTERS,
    ProcessMemoryLimit: usize,
    JobMemoryLimit: usize,
    PeakProcessMemoryUsed: usize,
    PeakJobMemoryUsed: usize,
};

extern "kernel32" fn CreateFileW(name: [*:0]const u16, access: DWORD, share: DWORD, sa: ?*const SECURITY_ATTRIBUTES, disp: DWORD, flags: DWORD, tmpl: HANDLE) callconv(.winapi) HANDLE;
extern "kernel32" fn ReadFile(h: HANDLE, buf: [*]u8, n: DWORD, got: *DWORD, ov: ?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn WriteFile(h: HANDLE, buf: [*]const u8, n: DWORD, written: ?*DWORD, ov: ?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn CloseHandle(h: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn CreateProcessW(app: ?[*:0]const u16, cmd: [*:0]u16, pa: ?*anyopaque, ta: ?*anyopaque, inherit: BOOL, flags: DWORD, env: ?*anyopaque, dir: ?[*:0]const u16, si: *STARTUPINFOW, pi: *PROCESS_INFORMATION) callconv(.winapi) BOOL;
extern "kernel32" fn WaitForSingleObject(h: HANDLE, ms: DWORD) callconv(.winapi) DWORD;
extern "kernel32" fn GetExitCodeProcess(h: HANDLE, code: *DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn ResumeThread(h: HANDLE) callconv(.winapi) DWORD;
extern "kernel32" fn CreateJobObjectW(sa: ?*anyopaque, name: ?[*:0]const u16) callconv(.winapi) HANDLE;
extern "kernel32" fn SetInformationJobObject(job: HANDLE, class: DWORD, info: *const anyopaque, len: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn AssignProcessToJobObject(job: HANDLE, proc: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn TerminateJobObject(job: HANDLE, code: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn SetEnvironmentVariableW(name: [*:0]const u16, value: ?[*:0]const u16) callconv(.winapi) BOOL;
extern "kernel32" fn GetEnvironmentVariableW(name: [*:0]const u16, buf: [*]u16, size: DWORD) callconv(.winapi) DWORD;
extern "kernel32" fn CreateDirectoryW(path: [*:0]const u16, sa: ?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn CopyFileW(from: [*:0]const u16, to: [*:0]const u16, failIfExists: BOOL) callconv(.winapi) BOOL;
extern "kernel32" fn DeleteFileW(path: [*:0]const u16) callconv(.winapi) BOOL;
extern "kernel32" fn GetFileAttributesW(path: [*:0]const u16) callconv(.winapi) DWORD;
extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) DWORD;
extern "kernel32" fn GetStdHandle(n: DWORD) callconv(.winapi) HANDLE;
extern "kernel32" fn SetConsoleCtrlHandler(handler: ?*anyopaque, add: BOOL) callconv(.winapi) BOOL;
extern "kernel32" fn GetLastError() callconv(.winapi) DWORD;

const GENERIC_READ: DWORD = 0x80000000;
const GENERIC_WRITE: DWORD = 0x40000000;
const SHARE_ALL: DWORD = 7;
const OPEN_EXISTING: DWORD = 3;
const CREATE_ALWAYS: DWORD = 2;
const CREATE_SUSPENDED: DWORD = 4;
const WAIT_TIMEOUT: DWORD = 258;

// --- strings and files ---------------------------------------------------------

pub fn w(s: []const u8) [:0]u16 {
    return std.unicode.utf8ToUtf16LeAllocZ(a, s) catch @panic("bad utf-8 in a test");
}

pub fn fmt(comptime f: []const u8, args: anytype) []u8 {
    return std.fmt.allocPrint(a, f, args) catch @panic("out of memory");
}

pub fn print(comptime f: []const u8, args: anytype) void {
    const s = fmt(f, args);
    defer a.free(s);
    var n: DWORD = 0;
    _ = WriteFile(GetStdHandle(@bitCast(@as(i32, -11))), s.ptr, @intCast(s.len), &n, null);
}

pub fn setEnv(name: []const u8, value: []const u8) void {
    _ = SetEnvironmentVariableW(w(name).ptr, w(value).ptr);
}

pub fn getEnv(name: []const u8) []u8 {
    var buf: [32768]u16 = undefined;
    const n = GetEnvironmentVariableW(w(name).ptr, &buf, buf.len);
    return std.unicode.utf16LeToUtf8Alloc(a, buf[0..n]) catch @panic("bad utf-16");
}

pub fn makeDir(path: []const u8) void {
    _ = CreateDirectoryW(w(path).ptr, null);
}

pub fn exists(path: []const u8) bool {
    return GetFileAttributesW(w(path).ptr) != 0xFFFFFFFF;
}

pub fn copyFile(from: []const u8, to: []const u8) void {
    if (CopyFileW(w(from).ptr, w(to).ptr, 0) == 0) @panic("cannot copy a test file");
}

pub fn deleteFile(path: []const u8) void {
    _ = DeleteFileW(w(path).ptr);
}

pub fn writeFile(path: []const u8, bytes: []const u8) void {
    const h = CreateFileW(w(path).ptr, GENERIC_WRITE, SHARE_ALL, null, CREATE_ALWAYS, 0, null);
    if (h == INVALID) @panic("cannot write a test file");
    var n: DWORD = 0;
    if (bytes.len != 0) _ = WriteFile(h, bytes.ptr, @intCast(bytes.len), &n, null);
    _ = CloseHandle(h);
}

// the file's text with CRLF turned into LF; "" when it is not there
pub fn readFile(path: []const u8) []u8 {
    const h = CreateFileW(w(path).ptr, GENERIC_READ, SHARE_ALL, null, OPEN_EXISTING, 0, null);
    if (h == INVALID) return a.alloc(u8, 0) catch unreachable;
    defer _ = CloseHandle(h);
    var all: std.ArrayList(u8) = .empty;
    var buf: [4096]u8 = undefined;
    while (true) {
        var got: DWORD = 0;
        if (ReadFile(h, &buf, buf.len, &got, null) == 0 or got == 0) break;
        for (buf[0..got]) |c| {
            if (c != '\r') all.append(a, c) catch unreachable;
        }
    }
    return all.toOwnedSlice(a) catch unreachable;
}

// one argument, quoted the way the C runtime (and zap's own startup) reads it back
fn appendArg(out: *std.ArrayList(u8), arg: []const u8) void {
    out.append(a, '"') catch unreachable;
    var bs: usize = 0;
    for (arg) |c| {
        if (c == '\\') {
            bs += 1;
            continue;
        }
        const n = if (c == '"') bs * 2 + 1 else bs;
        out.appendNTimes(a, '\\', n) catch unreachable;
        bs = 0;
        out.append(a, c) catch unreachable;
    }
    out.appendNTimes(a, '\\', bs * 2) catch unreachable;
    out.append(a, '"') catch unreachable;
}

// --- running zap -----------------------------------------------------------------

pub const Result = struct {
    code: u32,
    out: []u8, // stdout, CRLF as LF
    err: []u8, // stderr, CRLF as LF
    timedOut: bool,
};

pub const Running = struct {
    proc: HANDLE,
    job: HANDLE,
    outPath: []u8,
    errPath: []u8,

    pub fn wait(self: Running, timeoutMs: u32) Result {
        const timedOut = WaitForSingleObject(self.proc, timeoutMs) == WAIT_TIMEOUT;
        var code: DWORD = 0;
        if (!timedOut) _ = GetExitCodeProcess(self.proc, &code);
        // also ends anything zap left running
        _ = TerminateJobObject(self.job, 99);
        _ = WaitForSingleObject(self.proc, 5000);
        _ = CloseHandle(self.proc);
        _ = CloseHandle(self.job);
        return .{ .code = code, .out = readFile(self.outPath), .err = readFile(self.errPath), .timedOut = timedOut };
    }
};

pub const Zap = struct {
    exe: []const u8,
    cwd: []const u8,
    scratch: []const u8, // where captured output goes
    runs: usize = 0,

    // zap started with these arguments, as another program would start it
    pub fn start(self: *Zap, args: []const []const u8, stdin: ?[]const u8) Running {
        self.runs += 1;
        const outPath = fmt("{s}\\run{d}.out", .{ self.scratch, self.runs });
        const errPath = fmt("{s}\\run{d}.err", .{ self.scratch, self.runs });
        const inPath = fmt("{s}\\run{d}.in", .{ self.scratch, self.runs });
        writeFile(inPath, stdin orelse "");

        const sa = SECURITY_ATTRIBUTES{ .nLength = @sizeOf(SECURITY_ATTRIBUTES), .lpSecurityDescriptor = null, .bInheritHandle = 1 };
        const hIn = CreateFileW(w(inPath).ptr, GENERIC_READ, SHARE_ALL, &sa, OPEN_EXISTING, 0, null);
        const hOut = CreateFileW(w(outPath).ptr, GENERIC_WRITE, SHARE_ALL, &sa, CREATE_ALWAYS, 0, null);
        const hErr = CreateFileW(w(errPath).ptr, GENERIC_WRITE, SHARE_ALL, &sa, CREATE_ALWAYS, 0, null);
        if (hIn == INVALID or hOut == INVALID or hErr == INVALID) @panic("cannot open capture files");

        var cmd: std.ArrayList(u8) = .empty;
        appendArg(&cmd, self.exe);
        for (args) |arg| {
            cmd.append(a, ' ') catch unreachable;
            appendArg(&cmd, arg);
        }
        const cmdW = w(cmd.items);

        const job = CreateJobObjectW(null, null);
        var limits = std.mem.zeroes(JOBOBJECT_EXTENDED_LIMIT_INFORMATION);
        limits.BasicLimitInformation.LimitFlags = 0x2000; // kill on job close
        _ = SetInformationJobObject(job, 9, &limits, @sizeOf(JOBOBJECT_EXTENDED_LIMIT_INFORMATION));

        var si = STARTUPINFOW{ .cb = @sizeOf(STARTUPINFOW) };
        si.dwFlags = 0x100; // use the std handles below
        si.hStdInput = hIn;
        si.hStdOutput = hOut;
        si.hStdError = hErr;
        var pi: PROCESS_INFORMATION = undefined;
        if (CreateProcessW(null, cmdW.ptr, null, null, 1, CREATE_SUSPENDED, null, w(self.cwd).ptr, &si, &pi) == 0) {
            print("cannot start zap (error {d}): {s}\n", .{ GetLastError(), cmd.items });
            @panic("cannot start zap");
        }
        _ = AssignProcessToJobObject(job, pi.hProcess);
        _ = ResumeThread(pi.hThread);
        _ = CloseHandle(pi.hThread);
        _ = CloseHandle(hIn);
        _ = CloseHandle(hOut);
        _ = CloseHandle(hErr);
        return .{ .proc = pi.hProcess, .job = job, .outPath = outPath, .errPath = errPath };
    }

    // one command line: zap -c "<line>"
    pub fn line(self: *Zap, text: []const u8) Result {
        return self.start(&.{ "-c", text }, null).wait(defaultTimeoutMs);
    }

    // an interactive session fed from a pipe-like stdin: one command per line,
    // ending when the input does. Prompt, colours and completion do not show
    // up this way; the unit tests cover those.
    pub fn session(self: *Zap, lines: []const []const u8) Result {
        return self.startSession(lines).wait(defaultTimeoutMs);
    }

    pub fn startSession(self: *Zap, lines: []const []const u8) Running {
        var text: std.ArrayList(u8) = .empty;
        for (lines) |l| {
            text.appendSlice(a, l) catch unreachable;
            text.appendSlice(a, "\r\n") catch unreachable;
        }
        return self.start(&.{}, text.items);
    }
};

pub const defaultTimeoutMs: u32 = 20_000;

// --- checks ------------------------------------------------------------------------

pub const Suite = struct {
    passed: usize = 0,
    failed: usize = 0,
    current: []const u8 = "",
    currentFailed: bool = false,

    pub fn begin(self: *Suite, name: []const u8) void {
        self.end();
        self.current = name;
        self.currentFailed = false;
    }

    pub fn end(self: *Suite) void {
        if (self.current.len == 0) return;
        if (self.currentFailed) {
            self.failed += 1;
        } else {
            self.passed += 1;
            print("ok    {s}\n", .{self.current});
        }
        self.current = "";
    }

    fn fail(self: *Suite, comptime f: []const u8, args: anytype) void {
        if (!self.currentFailed) print("FAIL  {s}\n", .{self.current});
        self.currentFailed = true;
        print("      " ++ f ++ "\n", args);
    }

    pub fn eq(self: *Suite, what: []const u8, want: []const u8, got: []const u8) void {
        if (!std.mem.eql(u8, want, got)) self.fail("{s}:\n        want: {f}\n        got:  {f}", .{ what, std.zig.fmtString(want), std.zig.fmtString(got) });
    }

    pub fn has(self: *Suite, what: []const u8, needle: []const u8, got: []const u8) void {
        if (std.mem.indexOf(u8, got, needle) == null) self.fail("{s}: {f} is missing from {f}", .{ what, std.zig.fmtString(needle), std.zig.fmtString(got) });
    }

    pub fn lacks(self: *Suite, what: []const u8, needle: []const u8, got: []const u8) void {
        if (std.mem.indexOf(u8, got, needle) != null) self.fail("{s}: {f} should not be in {f}", .{ what, std.zig.fmtString(needle), std.zig.fmtString(got) });
    }

    pub fn code(self: *Suite, want: u32, r: Result) void {
        if (r.timedOut) return self.fail("timed out (still running after the time limit); stdout so far: {f}", .{std.zig.fmtString(r.out)});
        if (r.code != want) self.fail("exit code: want {d}, got {d}; stderr: {f}", .{ want, r.code, std.zig.fmtString(r.err) });
    }

    pub fn truth(self: *Suite, what: []const u8, ok: bool) void {
        if (!ok) self.fail("{s}", .{what});
    }

    // the usual shape: this line prints exactly this and succeeds
    pub fn prints(self: *Suite, zap: *Zap, text: []const u8, want: []const u8) void {
        const r = zap.line(text);
        self.code(0, r);
        self.eq("stdout", want, r.out);
    }
};

const WIN32_FIND_DATAW = extern struct {
    dwFileAttributes: DWORD,
    times: [3]u64 align(4),
    nFileSizeHigh: DWORD,
    nFileSizeLow: DWORD,
    dwReserved0: DWORD,
    dwReserved1: DWORD,
    cFileName: [260]u16,
    cAlternateFileName: [14]u16,
};
extern "kernel32" fn FindFirstFileW(pattern: [*:0]const u16, data: *WIN32_FIND_DATAW) callconv(.winapi) HANDLE;
extern "kernel32" fn FindNextFileW(h: HANDLE, data: *WIN32_FIND_DATAW) callconv(.winapi) BOOL;
extern "kernel32" fn FindClose(h: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn RemoveDirectoryW(path: [*:0]const u16) callconv(.winapi) BOOL;
extern "kernel32" fn SetFileAttributesW(path: [*:0]const u16, attrs: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn Sleep(ms: DWORD) callconv(.winapi) void;

pub fn sleep(ms: u32) void {
    Sleep(ms);
}

// a folder and everything in it
pub fn removeTree(path: []const u8) void {
    var data: WIN32_FIND_DATAW = undefined;
    const h = FindFirstFileW(w(fmt("{s}\\*", .{path})).ptr, &data);
    if (h != INVALID) {
        while (true) {
            const name = std.unicode.utf16LeToUtf8Alloc(a, std.mem.sliceTo(&data.cFileName, 0)) catch unreachable;
            if (!std.mem.eql(u8, name, ".") and !std.mem.eql(u8, name, "..")) {
                const child = fmt("{s}\\{s}", .{ path, name });
                if (data.dwFileAttributes & 0x10 != 0) {
                    removeTree(child);
                } else {
                    _ = SetFileAttributesW(w(child).ptr, 0x80);
                    _ = DeleteFileW(w(child).ptr);
                }
            }
            if (FindNextFileW(h, &data) == 0) break;
        }
        _ = FindClose(h);
    }
    _ = RemoveDirectoryW(w(path).ptr);
}

pub fn pid() u32 {
    return GetCurrentProcessId();
}

// switch Ctrl-C off in this process, the way a careless parent would
pub fn ignoreCtrlC() void {
    _ = SetConsoleCtrlHandler(null, 1);
}
