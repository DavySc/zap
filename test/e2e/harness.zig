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

// --- a terminal ---------------------------------------------------------------------
//
// zap attached to a pseudo-console (ConPTY), which is what Windows Terminal
// gives it: the line editor is live, so keys can be typed at it. What comes
// back is a stream of screen-drawing sequences, awkward to compare; tests are
// better off having the typed commands write files and checking those.

const COORD = extern struct { x: i16, y: i16 };
const STARTUPINFOEXW = extern struct { info: STARTUPINFOW, attrs: ?*anyopaque };
extern "kernel32" fn CreatePipe(r: *HANDLE, wr: *HANDLE, sa: ?*anyopaque, size: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn CreatePseudoConsole(size: COORD, in: HANDLE, out: HANDLE, flags: DWORD, pc: *HANDLE) callconv(.winapi) i32;
extern "kernel32" fn ClosePseudoConsole(pc: HANDLE) callconv(.winapi) void;
extern "kernel32" fn InitializeProcThreadAttributeList(list: ?*anyopaque, count: DWORD, flags: DWORD, size: *usize) callconv(.winapi) BOOL;
extern "kernel32" fn UpdateProcThreadAttribute(list: ?*anyopaque, flags: DWORD, attr: usize, value: ?*anyopaque, size: usize, prev: ?*anyopaque, ret: ?*usize) callconv(.winapi) BOOL;

pub const key = struct {
    pub const enter = "\r";
    pub const tab = "\t";
    pub const up = "\x1b[A";
    pub const down = "\x1b[B";
    pub const right = "\x1b[C";
    pub const left = "\x1b[D";
    pub const end = "\x1b[F";
    pub const ctrlC = "\x03";
    pub const ctrlF = "\x06";
    pub const altRight = "\x1b[1;3C";
    pub const ctrlSpace = "\x00";
};

const Drain = struct {
    pipe: HANDLE,
    text: std.ArrayList(u8) = .empty,

    fn run(self: *Drain) void {
        var buf: [4096]u8 = undefined;
        while (true) {
            var got: DWORD = 0;
            if (ReadFile(self.pipe, &buf, buf.len, &got, null) == 0 or got == 0) break;
            self.text.appendSlice(a, buf[0..got]) catch unreachable;
        }
    }
};

pub const Typed = struct {
    screen: []u8, // everything drawn, escape sequences removed
    timedOut: bool,
    code: u32,
};

// Type each piece at an interactive zap, with a pause after each so that it
// is handled before the next arrives; then `exit`. A piece is text or one of
// the `key` constants.
pub fn typeAt(zap: *Zap, pieces: []const []const u8) Typed {
    return typeWith(zap, pieces, false);
}

// The same, but instead of `exit` the terminal goes away with zap in it, as
// when its window or pane is closed.
pub fn typeThenClose(zap: *Zap, pieces: []const []const u8) void {
    _ = typeWith(zap, pieces, true);
}

fn typeWith(zap: *Zap, pieces: []const []const u8, close: bool) Typed {
    var inRead: HANDLE = null;
    var inWrite: HANDLE = null;
    var outRead: HANDLE = null;
    var outWrite: HANDLE = null;
    if (CreatePipe(&inRead, &inWrite, null, 0) == 0 or CreatePipe(&outRead, &outWrite, null, 0) == 0) @panic("cannot create pipes");
    var pc: HANDLE = null;
    if (CreatePseudoConsole(.{ .x = 200, .y = 50 }, inRead, outWrite, 0, &pc) < 0) @panic("cannot create a pseudo-console");
    _ = CloseHandle(inRead);
    _ = CloseHandle(outWrite);

    var size: usize = 0;
    _ = InitializeProcThreadAttributeList(null, 1, 0, &size);
    const list = a.alloc(u8, size) catch unreachable;
    if (InitializeProcThreadAttributeList(list.ptr, 1, 0, &size) == 0) @panic("attribute list");
    // 0x20016: attach the new process to this pseudo-console
    if (UpdateProcThreadAttribute(list.ptr, 0, 0x20016, pc, @sizeOf(HANDLE), null, null) == 0) @panic("attribute");

    var cmd: std.ArrayList(u8) = .empty;
    appendArg(&cmd, zap.exe);
    const job = CreateJobObjectW(null, null);
    var limits = std.mem.zeroes(JOBOBJECT_EXTENDED_LIMIT_INFORMATION);
    limits.BasicLimitInformation.LimitFlags = 0x2000; // kill on job close
    _ = SetInformationJobObject(job, 9, &limits, @sizeOf(JOBOBJECT_EXTENDED_LIMIT_INFORMATION));

    var si = STARTUPINFOEXW{ .info = .{ .cb = @sizeOf(STARTUPINFOEXW) }, .attrs = list.ptr };
    // Use "these" std handles, and give none: the child then takes its three
    // from the pseudo-console. Without this it would be handed copies of our
    // own redirected ones and never touch the terminal.
    si.info.dwFlags = 0x100;
    var pi: PROCESS_INFORMATION = undefined;
    // 0x80000: the startup info carries an attribute list
    if (CreateProcessW(null, w(cmd.items).ptr, null, null, 0, CREATE_SUSPENDED | 0x80000, null, w(zap.cwd).ptr, &si.info, &pi) == 0) {
        print("cannot start zap in a terminal (error {d})\n", .{GetLastError()});
        @panic("cannot start zap");
    }
    _ = AssignProcessToJobObject(job, pi.hProcess);
    _ = ResumeThread(pi.hThread);
    _ = CloseHandle(pi.hThread);

    var drain = Drain{ .pipe = outRead };
    const reader = std.Thread.spawn(.{}, Drain.run, .{&drain}) catch @panic("cannot start a thread");

    sleep(1500); // let it start and draw its first prompt
    for (pieces) |p| {
        var n: DWORD = 0;
        _ = WriteFile(inWrite, p.ptr, @intCast(p.len), &n, null);
        sleep(250);
    }
    var n: DWORD = 0;
    if (close) {
        _ = TerminateJobObject(job, 99);
    } else _ = WriteFile(inWrite, "exit\r", 5, &n, null);

    const timedOut = WaitForSingleObject(pi.hProcess, defaultTimeoutMs) == WAIT_TIMEOUT;
    var code: DWORD = 0;
    _ = GetExitCodeProcess(pi.hProcess, &code);
    _ = TerminateJobObject(job, 99);
    _ = WaitForSingleObject(pi.hProcess, 5000);
    _ = CloseHandle(pi.hProcess);
    _ = CloseHandle(job);
    _ = CloseHandle(inWrite);
    ClosePseudoConsole(pc); // ends the output stream, and so the reader
    reader.join();
    _ = CloseHandle(outRead);
    return .{ .screen = stripEscapes(drain.text.items), .timedOut = timedOut, .code = code };
}

// drop CSI (ESC [ ... letter) and OSC (ESC ] ... BEL or ESC \) sequences and CRs
fn stripEscapes(raw: []const u8) []u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < raw.len) {
        const c = raw[i];
        if (c == 0x1b and i + 1 < raw.len and raw[i + 1] == '[') {
            i += 2;
            while (i < raw.len and !(raw[i] >= 0x40 and raw[i] <= 0x7e)) i += 1;
            i += 1;
        } else if (c == 0x1b and i + 1 < raw.len and raw[i + 1] == ']') {
            i += 2;
            while (i < raw.len and raw[i] != 0x07 and !(raw[i] == 0x1b and i + 1 < raw.len and raw[i + 1] == '\\')) i += 1;
            i += if (i < raw.len and raw[i] == 0x1b) 2 else 1;
        } else if (c == 0x1b) {
            i += 2;
        } else {
            if (c != '\r') out.append(a, c) catch unreachable;
            i += 1;
        }
    }
    return out.toOwnedSlice(a) catch unreachable;
}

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
