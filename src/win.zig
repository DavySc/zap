// zap-zig — kernel32/user32 layer: raw Win32 externs and small helpers
const std = @import("std");

pub const HANDLE = ?*anyopaque;
pub const DWORD = u32;
pub const BOOL = i32;
pub const WORD = u16;
pub const TRUE: BOOL = 1;
pub const FALSE: BOOL = 0;
pub const INFINITE: DWORD = 0xFFFFFFFF;
pub const INVALID_HANDLE_VALUE: HANDLE = @ptrFromInt(std.math.maxInt(usize));
pub const INVALID_FILE_ATTRIBUTES: DWORD = 0xFFFFFFFF;

pub const GENERIC_READ: DWORD = 0x80000000;
pub const GENERIC_WRITE: DWORD = 0x40000000;
pub const FILE_SHARE_READ: DWORD = 1;
pub const FILE_SHARE_WRITE: DWORD = 2;
pub const OPEN_EXISTING: DWORD = 3;
pub const CREATE_ALWAYS: DWORD = 2;
pub const OPEN_ALWAYS: DWORD = 4;
pub const FILE_ATTRIBUTE_NORMAL: DWORD = 0x80;
pub const FILE_ATTRIBUTE_DIRECTORY: DWORD = 0x10;
pub const FILE_BEGIN: DWORD = 0;
pub const FILE_END: DWORD = 2;
pub const ENABLE_VIRTUAL_TERMINAL_PROCESSING: DWORD = 4;
pub const CP_UTF8: DWORD = 65001;
pub const COMPUTER_NAME_DNS_HOSTNAME: DWORD = 1;
pub const CTRL_C_EVENT: DWORD = 0;
pub const HANDLE_FLAG_INHERIT: DWORD = 1;
pub const ERROR_BAD_ARGUMENTS: DWORD = 160;

pub const STD_INPUT_HANDLE: DWORD = @bitCast(@as(i32, -10));
pub const STD_OUTPUT_HANDLE: DWORD = @bitCast(@as(i32, -11));
pub const STD_ERROR_HANDLE: DWORD = @bitCast(@as(i32, -12));

pub const FILETIME = extern struct { low: DWORD, high: DWORD };

pub const SECURITY_ATTRIBUTES = extern struct {
    nLength: DWORD,
    lpSecurityDescriptor: ?*anyopaque,
    bInheritHandle: BOOL,
};

pub const STARTUPINFOW = extern struct {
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
    wShowWindow: WORD = 0,
    cbReserved2: WORD = 0,
    lpReserved2: ?*anyopaque = null,
    hStdInput: HANDLE = null,
    hStdOutput: HANDLE = null,
    hStdError: HANDLE = null,
};

pub const PROCESS_INFORMATION = extern struct {
    hProcess: HANDLE,
    hThread: HANDLE,
    dwProcessId: DWORD,
    dwThreadId: DWORD,
};

pub const WIN32_FIND_DATAW = extern struct {
    dwFileAttributes: DWORD,
    ftCreationTime: FILETIME,
    ftLastAccessTime: FILETIME,
    ftLastWriteTime: FILETIME,
    nFileSizeHigh: DWORD,
    nFileSizeLow: DWORD,
    dwReserved0: DWORD,
    dwReserved1: DWORD,
    cFileName: [260]u16,
    cAlternateFileName: [14]u16,
};

pub extern "kernel32" fn CreatePipe(outRead: *HANDLE, outWrite: *HANDLE, attrs: ?*SECURITY_ATTRIBUTES, size: DWORD) BOOL;
extern "kernel32" fn GetHandleInformation(h: HANDLE, flags: *DWORD) BOOL;
extern "kernel32" fn SetHandleInformation(h: HANDLE, mask: DWORD, flags: DWORD) BOOL;
extern "kernel32" fn SetLastError(code: DWORD) void;
extern "kernel32" fn GetSystemDirectoryW(buf: [*]u16, size: DWORD) DWORD;
pub extern "kernel32" fn GetLastError() DWORD;
extern "kernel32" fn GetStdHandle(nStdHandle: DWORD) HANDLE;
extern "kernel32" fn GetCommandLineW() [*:0]u16;
extern "kernel32" fn CreateDirectoryW(path: [*:0]const u16, attrs: ?*SECURITY_ATTRIBUTES) BOOL;

pub fn commandLine() []const u16 {
    return std.mem.span(GetCommandLineW());
}

pub fn makeDir(path: []const u8, alloc: std.mem.Allocator) void {
    const w = utf8ToUtf16Z(path) catch return;
    defer alloc.free(w);
    _ = CreateDirectoryW(w.ptr, null);
}
extern "kernel32" fn GetConsoleMode(hConsole: HANDLE, mode: *DWORD) BOOL;
extern "kernel32" fn SetConsoleMode(hConsole: HANDLE, mode: DWORD) BOOL;
extern "kernel32" fn SetConsoleOutputCP(codePage: DWORD) BOOL;
extern "kernel32" fn WriteFile(h: HANDLE, buf: [*]const u8, n: DWORD, written: ?*DWORD, overlapped: ?*anyopaque) BOOL;
extern "kernel32" fn ReadFile(h: HANDLE, buf: [*]u8, n: DWORD, read: *DWORD, overlapped: ?*anyopaque) BOOL;
extern "kernel32" fn CreateFileW(name: [*:0]const u16, access: DWORD, share: DWORD, attrs: ?*const SECURITY_ATTRIBUTES, disposition: DWORD, flags: DWORD, template: ?*anyopaque) HANDLE;
pub extern "kernel32" fn CloseHandle(h: HANDLE) BOOL;
extern "kernel32" fn GetFileSizeEx(h: HANDLE, size: *i64) BOOL;
extern "kernel32" fn GetEnvironmentVariableW(name: [*:0]const u16, buf: [*]u16, size: DWORD) DWORD;
extern "kernel32" fn GetCurrentDirectoryW(len: DWORD, buf: [*]u16) DWORD;
extern "kernel32" fn SetCurrentDirectoryW(path: [*:0]const u16) BOOL;
extern "kernel32" fn GetFileAttributesW(path: [*:0]const u16) DWORD;
extern "kernel32" fn FindFirstFileW(pattern: [*:0]const u16, data: *WIN32_FIND_DATAW) HANDLE;
extern "kernel32" fn FindNextFileW(h: HANDLE, data: *WIN32_FIND_DATAW) BOOL;
extern "kernel32" fn FindClose(h: HANDLE) BOOL;
extern "kernel32" fn CreateProcessW(appName: ?[*:0]const u16, cmdLine: [*:0]u16, procAttrs: ?*SECURITY_ATTRIBUTES, threadAttrs: ?*SECURITY_ATTRIBUTES, inherit: BOOL, flags: DWORD, env: ?*anyopaque, dir: ?[*:0]const u16, si: *STARTUPINFOW, pi: *PROCESS_INFORMATION) BOOL;
pub extern "kernel32" fn WaitForSingleObject(h: HANDLE, ms: DWORD) DWORD;
pub extern "kernel32" fn GetExitCodeProcess(h: HANDLE, code: *DWORD) BOOL;
extern "kernel32" fn SetConsoleCtrlHandler(handler: ?*const fn (ctrl: DWORD) callconv(.c) BOOL, add: BOOL) BOOL;
extern "kernel32" fn GetComputerNameExA(kind: DWORD, buf: [*]u8, size: *DWORD) BOOL;
extern "kernel32" fn GetSystemTimeAsFileTime(time: *FILETIME) void;
extern "kernel32" fn GetModuleFileNameW(module: ?*anyopaque, buf: [*]u16, size: DWORD) DWORD;

// --- helpers -----------------------------------------------------------------

pub fn stdHandle(which: DWORD) HANDLE {
    return GetStdHandle(which);
}

pub fn isConsole(h: HANDLE) bool {
    var mode: DWORD = 0;
    return GetConsoleMode(h, &mode) != 0;
}

pub fn enableVt() void {
    const h = GetStdHandle(STD_OUTPUT_HANDLE);
    var mode: DWORD = 0;
    if (GetConsoleMode(h, &mode) != 0) _ = SetConsoleMode(h, mode | ENABLE_VIRTUAL_TERMINAL_PROCESSING);
    _ = SetConsoleOutputCP(CP_UTF8);
}

pub fn writeFileBytes(h: HANDLE, bytes: []const u8) void {
    if (bytes.len == 0) return;
    var written: DWORD = 0;
    _ = WriteFile(h, bytes.ptr, @intCast(bytes.len), &written, null);
}

pub fn envVar(name: []const u8, alloc: std.mem.Allocator) ?[]u8 {
    const nameZ = std.fmt.allocPrintSentinel(alloc, "{s}", .{name}, 0) catch return null;
    defer alloc.free(nameZ);
    const nameW = utf8ToUtf16Z(nameZ) catch return null;
    defer alloc.free(nameW);
    var buf: [32768]u16 = undefined;
    const n = GetEnvironmentVariableW(nameW.ptr, &buf, buf.len);
    if (n == 0 or n >= buf.len) return null;
    return utf16ToUtf8(buf[0..n], alloc) catch null;
}

extern "kernel32" fn SetEnvironmentVariableW(name: [*:0]const u16, value: ?[*:0]const u16) BOOL;

// set a variable of this process, or remove it with null (the tests use this)
pub fn setEnv(name: []const u8, value: ?[]const u8, alloc: std.mem.Allocator) bool {
    const nameW = utf8ToUtf16Z(name) catch return false;
    defer alloc.free(nameW);
    const val = value orelse return SetEnvironmentVariableW(nameW.ptr, null) != 0;
    const valW = utf8ToUtf16Z(val) catch return false;
    defer alloc.free(valW);
    return SetEnvironmentVariableW(nameW.ptr, valW.ptr) != 0;
}

pub fn currentDir(alloc: std.mem.Allocator) []u8 {
    var buf: [32768]u16 = undefined;
    const n = GetCurrentDirectoryW(buf.len, &buf);
    if (n == 0 or n >= buf.len) return alloc.dupe(u8, "C:\\") catch unreachable;
    return utf16ToUtf8(buf[0..n], alloc) catch unreachable;
}

pub fn setCurrentDir(path: []const u8, alloc: std.mem.Allocator) bool {
    const w = utf8ToUtf16Z(path) catch return false;
    defer alloc.free(w);
    return SetCurrentDirectoryW(w.ptr) != 0;
}

pub fn fileExists(path: []const u8, alloc: std.mem.Allocator) bool {
    const w = utf8ToUtf16Z(path) catch return false;
    defer alloc.free(w);
    return GetFileAttributesW(w.ptr) != INVALID_FILE_ATTRIBUTES;
}

extern "kernel32" fn GetDriveTypeW(root: [*:0]const u16) DWORD;
const DRIVE_REMOTE: DWORD = 4;

// When a file was last written to, or a folder last got or lost an entry; 0
// when it is not there. Only good for comparing.
pub fn changedAt(path: []const u8, alloc: std.mem.Allocator) u64 {
    const w = utf8ToUtf16Z(path) catch return 0;
    defer alloc.free(w);
    var data: WIN32_FILE_ATTRIBUTE_DATA = undefined;
    if (GetFileAttributesExW(w.ptr, 0, &data) == 0) return 0;
    return (@as(u64, data.written.high) << 32) | data.written.low;
}

pub fn isRemoteDrive(letter: u8) bool {
    const root = [_:0]u16{ letter, ':', '\\' };
    return GetDriveTypeW(&root) == DRIVE_REMOTE;
}

pub fn sleepMs(ms: DWORD) void {
    Sleep(ms);
}

pub fn isDirectory(path: []const u8, alloc: std.mem.Allocator) bool {
    const w = utf8ToUtf16Z(path) catch return false;
    defer alloc.free(w);
    const attrs = GetFileAttributesW(w.ptr);
    return attrs != INVALID_FILE_ATTRIBUTES and (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0;
}

pub const ReadResult = struct { bytes: []u8, handle: HANDLE };

pub fn readFileAlloc(path: []const u8, alloc: std.mem.Allocator) ?[]u8 {
    const h = openRead(path, alloc) orelse return null;
    defer _ = CloseHandle(h);
    var size: i64 = 0;
    if (GetFileSizeEx(h, &size) == 0 or size < 0 or size > 64 * 1024 * 1024) return null;
    const bytes = alloc.alloc(u8, @intCast(size)) catch return null;
    var total: usize = 0;
    while (total < bytes.len) {
        var got: DWORD = 0;
        if (ReadFile(h, bytes.ptr + total, @intCast(bytes.len - total), &got, null) == 0 or got == 0) break;
        total += got;
    }
    // all of it or nothing: callers rewrite files from what they read
    if (total != bytes.len) {
        alloc.free(bytes);
        return null;
    }
    return bytes;
}

pub fn openRead(path: []const u8, alloc: std.mem.Allocator) ?HANDLE {
    return openReadEx(path, alloc, false);
}

// inheritable: child processes get this handle via STARTF_USESTDHANDLES only
// when it is marked inheritable
pub fn openReadEx(path: []const u8, alloc: std.mem.Allocator, inheritable: bool) ?HANDLE {
    const w = utf8ToUtf16Z(path) catch return null;
    defer alloc.free(w);
    const sa = SECURITY_ATTRIBUTES{ .nLength = @sizeOf(SECURITY_ATTRIBUTES), .lpSecurityDescriptor = null, .bInheritHandle = if (inheritable) TRUE else FALSE };
    const h = CreateFileW(w.ptr, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, if (inheritable) &sa else null, OPEN_EXISTING, 0, null);
    return if (h == INVALID_HANDLE_VALUE) null else h;
}

pub fn openWrite(path: []const u8, append: bool, alloc: std.mem.Allocator) ?HANDLE {
    return openWriteEx(path, append, alloc, false);
}

pub fn openWriteEx(path: []const u8, append: bool, alloc: std.mem.Allocator, inheritable: bool) ?HANDLE {
    const w = utf8ToUtf16Z(path) catch return null;
    defer alloc.free(w);
    const sa = SECURITY_ATTRIBUTES{ .nLength = @sizeOf(SECURITY_ATTRIBUTES), .lpSecurityDescriptor = null, .bInheritHandle = if (inheritable) TRUE else FALSE };
    const h = CreateFileW(w.ptr, GENERIC_WRITE, FILE_SHARE_READ, if (inheritable) &sa else null, if (append) OPEN_ALWAYS else CREATE_ALWAYS, 0, null);
    if (h == INVALID_HANDLE_VALUE) return null;
    if (append) {
        var pos: i64 = 0;
        _ = SetFilePointerEx(h, 0, &pos, FILE_END);
    }
    return h;
}

extern "kernel32" fn SetFilePointerEx(h: HANDLE, dist: i64, newPos: ?*i64, method: DWORD) BOOL;

extern "kernel32" fn MoveFileExW(from: [*:0]const u16, to: [*:0]const u16, flags: DWORD) BOOL;
extern "kernel32" fn DeleteFileW(path: [*:0]const u16) BOOL;
extern "kernel32" fn GetCurrentProcessId() DWORD;
extern "kernel32" fn FlushFileBuffers(h: HANDLE) BOOL;
extern "kernel32" fn Sleep(ms: DWORD) void;
const MOVEFILE_REPLACE_EXISTING: DWORD = 1;

// Replace a file in one step: write a temp file next to it, then rename it
// over the original. A reader sees the old contents or the new, never half,
// and a failed write leaves the original alone.
pub fn writeFileAtomic(path: []const u8, bytes: []const u8, alloc: std.mem.Allocator) bool {
    const tmp = std.fmt.allocPrint(alloc, "{s}.{d}.tmp", .{ path, GetCurrentProcessId() }) catch return false;
    defer alloc.free(tmp);
    const tmpW = utf8ToUtf16Z(tmp) catch return false;
    defer alloc.free(tmpW);
    const pathW = utf8ToUtf16Z(path) catch return false;
    defer alloc.free(pathW);

    const h = openWrite(tmp, false, alloc) orelse return false;
    var ok = true;
    var off: usize = 0;
    while (off < bytes.len) {
        var n: DWORD = 0;
        const chunk: DWORD = @intCast(@min(bytes.len - off, 1 << 20));
        if (WriteFile(h, bytes.ptr + off, chunk, &n, null) == 0 or n == 0) {
            ok = false;
            break;
        }
        off += n;
    }
    if (ok) ok = FlushFileBuffers(h) != 0;
    _ = CloseHandle(h);
    if (ok) {
        // the rename fails while someone else has the file open (another
        // shell reading it, a virus scanner): give them a moment
        var tries: usize = 0;
        while (true) : (tries += 1) {
            ok = MoveFileExW(tmpW.ptr, pathW.ptr, MOVEFILE_REPLACE_EXISTING) != 0;
            if (ok or tries == 5) break;
            Sleep(10);
        }
    }
    if (!ok) _ = DeleteFileW(tmpW.ptr);
    return ok;
}

const FILE_APPEND_DATA: DWORD = 4;

// Add to the end of a file, made if need be, in one write: several shells may
// do it at the same time.
pub fn appendToFile(path: []const u8, bytes: []const u8, alloc: std.mem.Allocator) bool {
    const w = utf8ToUtf16Z(path) catch return false;
    defer alloc.free(w);
    const h = CreateFileW(w.ptr, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE, null, OPEN_ALWAYS, 0, null);
    if (h == INVALID_HANDLE_VALUE) return false;
    defer _ = CloseHandle(h);
    var n: DWORD = 0;
    return WriteFile(h, bytes.ptr, @intCast(bytes.len), &n, null) != 0 and n == bytes.len;
}

// a file's size in bytes, 0 when it cannot be read
pub fn fileSize(path: []const u8, alloc: std.mem.Allocator) u64 {
    const h = openRead(path, alloc) orelse return 0;
    defer _ = CloseHandle(h);
    var size: i64 = 0;
    return if (GetFileSizeEx(h, &size) != 0 and size > 0) @intCast(size) else 0;
}

extern "kernel32" fn CreateMutexW(attrs: ?*SECURITY_ATTRIBUTES, owned: BOOL, name: [*:0]const u16) HANDLE;
extern "kernel32" fn ReleaseMutex(h: HANDLE) BOOL;
const WAIT_ABANDONED: DWORD = 0x80;

// A lock shared by every zap of this user, for a file they all write. null
// when it cannot be had within `ms`.
pub const SharedLock = struct {
    h: HANDLE,

    pub fn take(name: [:0]const u16, ms: DWORD) ?SharedLock {
        const h = CreateMutexW(null, FALSE, name.ptr);
        if (h == null) return null;
        const got = WaitForSingleObject(h, ms);
        // abandoned: a zap ended while it held the lock. It is ours now.
        if (got == 0 or got == WAIT_ABANDONED) return .{ .h = h };
        _ = CloseHandle(h);
        return null;
    }

    pub fn release(self: SharedLock) void {
        _ = ReleaseMutex(self.h);
        _ = CloseHandle(self.h);
    }
};

const SYSTEMTIME = extern struct { year: WORD, month: WORD, weekday: WORD, day: WORD, hour: WORD, minute: WORD, second: WORD, ms: WORD };
extern "kernel32" fn GetLocalTime(time: *SYSTEMTIME) void;

// "2026-12-22 23:58:24.279"
pub fn localTimeStamp(alloc: std.mem.Allocator) []u8 {
    var t: SYSTEMTIME = undefined;
    GetLocalTime(&t);
    return std.fmt.allocPrint(alloc, "{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}", .{ t.year, t.month, t.day, t.hour, t.minute, t.second, t.ms }) catch unreachable;
}

// the first bytes of a file, into the caller's buffer
pub fn readFilePrefix(path: []const u8, buf: []u8, alloc: std.mem.Allocator) ?[]u8 {
    const h = openRead(path, alloc) orelse return null;
    defer _ = CloseHandle(h);
    var total: usize = 0;
    while (total < buf.len) {
        var got: DWORD = 0;
        if (ReadFile(h, buf.ptr + total, @intCast(buf.len - total), &got, null) == 0 or got == 0) break;
        total += got;
    }
    return buf[0..total];
}

pub fn writeFileAll(path: []const u8, bytes: []const u8, alloc: std.mem.Allocator) bool {
    const h = openWrite(path, false, alloc) orelse return false;
    defer _ = CloseHandle(h);
    writeFileBytes(h, bytes);
    return true;
}

pub const FindIter = struct {
    h: HANDLE,
    data: WIN32_FIND_DATAW,
    first: bool = true,

    pub fn open(pattern: []const u8, alloc: std.mem.Allocator) ?FindIter {
        const w = utf8ToUtf16Z(pattern) catch return null;
        defer alloc.free(w);
        var it = FindIter{ .h = undefined, .data = std.mem.zeroes(WIN32_FIND_DATAW) };
        it.h = FindFirstFileW(w.ptr, &it.data);
        if (it.h == INVALID_HANDLE_VALUE) return null;
        return it;
    }

    pub fn next(self: *FindIter) ?*WIN32_FIND_DATAW {
        if (self.h == null) return null;
        if (self.first) {
            self.first = false;
            return &self.data;
        }
        if (FindNextFileW(self.h, &self.data) == 0) {
            _ = FindClose(self.h);
            self.h = null;
            return null;
        }
        return &self.data;
    }

    pub fn close(self: *FindIter) void {
        if (self.h != null) {
            _ = FindClose(self.h);
            self.h = null;
        }
    }

    pub fn name(self: *const FindIter, alloc: std.mem.Allocator) []u8 {
        var n: usize = 0;
        while (n < self.data.cFileName.len and self.data.cFileName[n] != 0) n += 1;
        return utf16ToUtf8(self.data.cFileName[0..n], alloc) catch unreachable;
    }

    pub fn isDir(self: *const FindIter) bool {
        return (self.data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
    }
};

pub fn spawn(exe: []const u8, argv: []const []const u8, hIn: HANDLE, hOut: HANDLE, hErr: HANDLE, alloc: std.mem.Allocator) ?PROCESS_INFORMATION {
    const cl = buildCmdline(exe, argv, alloc) catch {
        SetLastError(ERROR_BAD_ARGUMENTS);
        return null;
    };
    defer alloc.free(cl);
    const clW = utf8ToUtf16Z(cl) catch return null;
    defer alloc.free(clW);
    var si = std.mem.zeroes(STARTUPINFOW);
    si.cb = @sizeOf(STARTUPINFOW);
    si.dwFlags = 0x00000100; // STARTF_USESTDHANDLES
    si.hStdInput = hIn;
    si.hStdOutput = hOut;
    si.hStdError = hErr;
    var pi = std.mem.zeroes(PROCESS_INFORMATION);
    // the child may inherit its three std handles and nothing else of ours
    // that we can help: mark them for this one call, then put them back
    const std3 = [_]HANDLE{ hIn, hOut, hErr };
    var marked = [_]bool{ false, false, false };
    for (std3, 0..) |h, i| marked[i] = makeInheritable(h);
    const ok = CreateProcessW(null, clW.ptr, null, null, TRUE, 0, null, null, &si, &pi);
    const err = GetLastError();
    for (std3, 0..) |h, i| {
        if (marked[i]) _ = SetHandleInformation(h, HANDLE_FLAG_INHERIT, 0);
    }
    if (ok == 0) {
        SetLastError(err); // the caller reports it
        return null;
    }
    return pi;
}

// true when the handle was not inheritable before and now is
fn makeInheritable(h: HANDLE) bool {
    if (h == null or h == INVALID_HANDLE_VALUE) return false;
    var flags: DWORD = 0;
    if (GetHandleInformation(h, &flags) == 0) return false;
    if (flags & HANDLE_FLAG_INHERIT != 0) return false;
    return SetHandleInformation(h, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT) != 0;
}

fn systemDir(alloc: std.mem.Allocator) ?[]u8 {
    var buf: [300]u16 = undefined;
    const n = GetSystemDirectoryW(&buf, buf.len);
    if (n == 0 or n >= buf.len) return null;
    return utf16ToUtf8(buf[0..n], alloc) catch null;
}

fn buildCmdline(exe: []const u8, argv: []const []const u8, alloc: std.mem.Allocator) ![]u8 {
    var out = List(u8){};
    const lower = std.ascii.lowerString(try alloc.alloc(u8, exe.len), exe);
    defer alloc.free(lower);
    // batches and any extensionless script (sh etc.) need cmd.exe to run
    const isBatch = std.mem.endsWith(u8, lower, ".bat") or std.mem.endsWith(u8, lower, ".cmd");
    const noRunnableExt = !isBatch and !std.mem.endsWith(u8, lower, ".exe") and
        !std.mem.endsWith(u8, lower, ".com");
    const viaCmd = isBatch or noRunnableExt;
    if (viaCmd) {
        // cmd.exe parses the line itself, with rules of its own, before the
        // script sees any argument. Full path so that a cmd.exe sitting in the
        // current folder is never picked up; /v:off keeps `!` literal; cmd
        // strips the outer pair of quotes around the whole command.
        if (systemDir(alloc)) |dir| {
            defer alloc.free(dir);
            out.append('"');
            out.appendSlice(dir);
            out.appendSlice("\\cmd.exe\"");
        } else out.appendSlice("cmd.exe");
        out.appendSlice(" /e:on /v:off /d /c \"");
        try appendCmdArg(&out, exe, true);
        for (argv[1..]) |arg| {
            out.append(' ');
            try appendCmdArg(&out, arg, false);
        }
        out.append('"');
        return try alloc.dupe(u8, out.slice());
    }
    out.appendSlice(quoteArg(exe, alloc));
    for (argv[1..]) |arg| {
        out.append(' ');
        out.appendSlice(quoteArg(arg, alloc));
    }
    return try alloc.dupe(u8, out.slice());
}

// One argument for a command line that cmd.exe will parse. Anything that is
// not plainly harmless goes inside double quotes, where cmd leaves & | < > ^
// ( ) alone. Two things still act inside quotes: a quote, written doubled so
// cmd stays in its quoted state (the C runtime reads "" as one quote), and
// %, which would expand a variable. `%cd:~,%` expands to nothing, so putting
// `%%cd:~,` in front of each % breaks every %NAME% pair and leaves the % itself.
// A line break cannot be written at all: cmd would end the command there.
fn appendCmdArg(out: *List(u8), arg: []const u8, forceQuote: bool) !void {
    if (std.mem.indexOfAny(u8, arg, "\r\n") != null) return error.UnrepresentableArgument;
    // a trailing backslash is quoted too: a script that wraps the argument in
    // quotes itself ("%~1") would otherwise have its closing quote escaped
    var quote = forceQuote or arg.len == 0 or arg[arg.len - 1] == '\\';
    for (arg) |c| {
        const plain = std.ascii.isAlphanumeric(c) or c >= 0x80 or
            std.mem.indexOfScalar(u8, "#$*+-./:?@\\_", c) != null;
        if (!plain) quote = true;
    }
    if (quote) out.append('"');
    var bs: usize = 0;
    for (arg) |c| {
        if (c == '\\') {
            bs += 1;
        } else {
            if (c == '"') {
                // backslashes before a quote are doubled so they stay literal
                appendNTimes(out, '\\', bs);
                out.append('"');
            } else if (c == '%') {
                out.appendSlice("%%cd:~,");
            }
            bs = 0;
        }
        out.append(c);
    }
    if (quote) {
        appendNTimes(out, '\\', bs);
        out.append('"');
    }
}

fn quoteArg(arg: []const u8, alloc: std.mem.Allocator) []u8 {
    const need = arg.len == 0 or std.mem.indexOfAny(u8, arg, " \t\"") != null;
    if (!need) return alloc.dupe(u8, arg) catch unreachable;
    var out = List(u8){};
    out.append('"');
    var bs: usize = 0;
    for (arg) |c| {
        if (c == '\\') {
            bs += 1;
        } else if (c == '"') {
            appendNTimes(&out, '\\', bs * 2 + 1);
            out.append('"');
            bs = 0;
        } else {
            appendNTimes(&out, '\\', bs);
            bs = 0;
            out.append(c);
        }
    }
    appendNTimes(&out, '\\', bs * 2);
    out.append('"');
    return alloc.dupe(u8, out.slice()) catch unreachable;
}

fn appendNTimes(out: *List(u8), c: u8, n: usize) void {
    var i: usize = 0;
    while (i < n) : (i += 1) out.append(c);
}

pub fn hostName(alloc: std.mem.Allocator) []u8 {
    var buf: [256]u8 = undefined;
    var n: DWORD = buf.len;
    if (GetComputerNameExA(COMPUTER_NAME_DNS_HOSTNAME, &buf, &n) == 0) n = 0;
    return alloc.dupe(u8, buf[0..n]) catch unreachable;
}

pub fn nowUnixSec() i64 {
    var ft: FILETIME = undefined;
    GetSystemTimeAsFileTime(&ft);
    const t: u64 = (@as(u64, ft.high) << 32) | ft.low;
    return @intCast(t / 10_000_000 - 11644473600);
}

// A handler routine, not SetConsoleCtrlHandler(null, TRUE): that form sets an
// "ignore Ctrl-C" attribute which child processes inherit, leaving them
// impossible to interrupt. Handler routines are per-process, so children keep
// the default behaviour and die on Ctrl-C while the shell survives.
fn swallowCtrlC(ctrl: DWORD) callconv(.c) BOOL {
    if (ctrl != CTRL_C_EVENT) return FALSE;
    interrupted.store(true, .monotonic);
    return TRUE;
}

// Ctrl-C was pressed while a program ran (typing at the prompt, replxx reads
// it as a key). Set from the handler's own thread.
var interrupted = std.atomic.Value(bool).init(false);

pub fn forgetInterrupt() void {
    interrupted.store(false, .monotonic);
}

pub fn wasInterrupted() bool {
    return interrupted.load(.monotonic);
}

pub fn ignoreCtrlC() void {
    // clear an ignore attribute inherited from whatever launched us, so our
    // own children start out interruptible
    _ = SetConsoleCtrlHandler(null, FALSE);
    _ = SetConsoleCtrlHandler(&swallowCtrlC, TRUE);
}

// --- UTF-8 <-> UTF-16 (hand-rolled: no std.unicode API churn) ------------------

const common = @import("common.zig");
const List = common.List;

pub fn utf8ToUtf16Z(s: []const u8) ![:0]u16 {
    var out = List(u16){};
    var i: usize = 0;
    while (i < s.len) {
        const cp = decodeUtf8(s, &i);
        try encodeUtf16(&out, cp);
    }
    out.append(0);
    const sl = out.slice();
    return sl[0 .. sl.len - 1 :0];
}

pub fn utf16ToUtf8(s: []const u16, alloc: std.mem.Allocator) ![]u8 {
    var out = List(u8){};
    defer if (out.items.len != 0) common.a.free(out.items);
    var i: usize = 0;
    while (i < s.len) {
        var cp: u21 = s[i];
        i += 1;
        if (cp >= 0xD800 and cp <= 0xDBFF and i < s.len and s[i] >= 0xDC00 and s[i] <= 0xDFFF) {
            cp = 0x10000 + ((cp - 0xD800) << 10) + (s[i] - 0xDC00);
            i += 1;
        } else if (cp >= 0xD800 and cp <= 0xDFFF) {
            cp = 0xFFFD;
        }
        try encodeUtf8(&out, cp);
    }
    return try alloc.dupe(u8, out.slice());
}

fn decodeUtf8(s: []const u8, i: *usize) u21 {
    const b0 = s[i.*];
    i.* += 1;
    if (b0 < 0x80) return b0;
    var n: usize = 0;
    var cp: u32 = 0;
    if (b0 & 0xE0 == 0xC0) {
        n = 1;
        cp = b0 & 0x1F;
    } else if (b0 & 0xF0 == 0xE0) {
        n = 2;
        cp = b0 & 0x0F;
    } else if (b0 & 0xF8 == 0xF0) {
        n = 3;
        cp = b0 & 0x07;
    } else return 0xFFFD;
    if (i.* + n > s.len) return 0xFFFD;
    var k: usize = 0;
    while (k < n) : (k += 1) {
        const b = s[i.* + k];
        if (b & 0xC0 != 0x80) return 0xFFFD;
        cp = (cp << 6) | (b & 0x3F);
    }
    i.* += n;
    return @intCast(cp);
}

fn encodeUtf16(out: *List(u16), cp: u21) !void {
    if (cp < 0x10000) {
        out.append(@intCast(cp));
    } else {
        const v = cp - 0x10000;
        out.append(@intCast(0xD800 + (v >> 10)));
        out.append(@intCast(0xDC00 + (v & 0x3FF)));
    }
}

fn encodeUtf8(out: *List(u8), cp: u21) !void {
    if (cp < 0x80) {
        out.append(@intCast(cp));
    } else if (cp < 0x800) {
        out.append(@intCast(0xC0 | (cp >> 6)));
        out.append(@intCast(0x80 | (cp & 0x3F)));
    } else if (cp < 0x10000) {
        out.append(@intCast(0xE0 | (cp >> 12)));
        out.append(@intCast(0x80 | ((cp >> 6) & 0x3F)));
        out.append(@intCast(0x80 | (cp & 0x3F)));
    } else {
        out.append(@intCast(0xF0 | (cp >> 18)));
        out.append(@intCast(0x80 | ((cp >> 12) & 0x3F)));
        out.append(@intCast(0x80 | ((cp >> 6) & 0x3F)));
        out.append(@intCast(0x80 | (cp & 0x3F)));
    }
}

pub fn codePoints(s: []const u8) usize {
    var n: usize = 0;
    for (s) |b| {
        if (b & 0xC0 != 0x80) n += 1;
    }
    return n;
}

// --- abbr

// What a file looks like from outside: when it was last written and how long
// it is. A cheap way to see that someone replaced it, without opening it.
pub const FileStamp = struct { time: u64, size: u64 };

const WIN32_FILE_ATTRIBUTE_DATA = extern struct {
    attrs: DWORD,
    created: FILETIME,
    accessed: FILETIME,
    written: FILETIME,
    sizeHigh: DWORD,
    sizeLow: DWORD,
};
extern "kernel32" fn GetFileAttributesExW(path: [*:0]const u16, level: DWORD, data: *WIN32_FILE_ATTRIBUTE_DATA) BOOL;

// null when there is no such file (or it cannot be asked about)
pub fn fileStamp(path: []const u8, alloc: std.mem.Allocator) ?FileStamp {
    const w = utf8ToUtf16Z(path) catch return null;
    defer alloc.free(w);
    var data: WIN32_FILE_ATTRIBUTE_DATA = undefined;
    if (GetFileAttributesExW(w.ptr, 0, &data) == 0) return null; // 0: GetFileExInfoStandard
    if (data.attrs & FILE_ATTRIBUTE_DIRECTORY != 0) return null;
    return .{
        .time = (@as(u64, data.written.high) << 32) | data.written.low,
        .size = (@as(u64, data.sizeHigh) << 32) | data.sizeLow,
    };
}

// --- completer

extern "kernel32" fn GetEnvironmentStringsW() ?[*]u16;
extern "kernel32" fn FreeEnvironmentStringsW(block: [*]u16) BOOL;

// The name of every environment variable, in the order Windows keeps them.
// The list and the names are allocated with `alloc`.
pub fn envNames(alloc: std.mem.Allocator) [][]u8 {
    const block = GetEnvironmentStringsW() orelse return &.{};
    defer _ = FreeEnvironmentStringsW(block);
    // "NAME=value\0" one after the other, ended by an empty one
    var names = alloc.alloc([]u8, 0) catch unreachable;
    var i: usize = 0;
    while (block[i] != 0) {
        var end = i;
        while (block[end] != 0) end += 1;
        // cmd.exe keeps each drive's folder in a variable like "=C:": the
        // name starts with the equals sign, and it is not for the user
        if (std.mem.indexOfScalarPos(u16, block[i..end], 1, '=')) |eq| {
            if (block[i] != '=') {
                names = alloc.realloc(names, names.len + 1) catch unreachable;
                names[names.len - 1] = utf16ToUtf8(block[i .. i + eq], alloc) catch unreachable;
            }
        }
        i = end + 1;
    }
    return names;
}

// --- tests -------------------------------------------------------------------

const testing = std.testing;
const testing_helpers = @import("testing/testing.zig");

// the allocator the shell itself passes everywhere. utf8ToUtf16Z hands out
// memory from it whatever allocator the caller frees with, so these tests
// cannot use std.testing.allocator.
const ta = @import("common.zig").a;

fn expectUtf16(utf8: []const u8, want: []const u16) !void {
    const got = try utf8ToUtf16Z(utf8);
    defer ta.free(got);
    try testing.expectEqualSlices(u16, want, got);
    try testing.expectEqual(@as(u16, 0), got[got.len]);
}

fn expectUtf8(utf16: []const u16, want: []const u8) !void {
    const got = try utf16ToUtf8(utf16, ta);
    defer ta.free(got);
    try testing.expectEqualStrings(want, got);
}

// there and back again, with the UTF-16 in between spelled out
fn expectRoundTrip(utf8: []const u8, utf16: []const u16) !void {
    try expectUtf16(utf8, utf16);
    try expectUtf8(utf16, utf8);
}

test "utf8ToUtf16Z / utf16ToUtf8: empty" {
    try expectRoundTrip("", &.{});
}

test "utf8ToUtf16Z / utf16ToUtf8: ASCII" {
    try expectRoundTrip("C:\\Users\\me a.txt", &.{ 'C', ':', '\\', 'U', 's', 'e', 'r', 's', '\\', 'm', 'e', ' ', 'a', '.', 't', 'x', 't' });
    try expectRoundTrip("\x01\t\x7F", &.{ 0x01, 0x09, 0x7F });
}

test "utf8ToUtf16Z / utf16ToUtf8: 2-byte sequences, at both ends of the range" {
    try expectRoundTrip("\xC3\xA9", &.{0x00E9}); // é
    try expectRoundTrip("\xC2\x80", &.{0x0080});
    try expectRoundTrip("\xDF\xBF", &.{0x07FF});
}

test "utf8ToUtf16Z / utf16ToUtf8: 3-byte sequences, at both ends of the range" {
    try expectRoundTrip("\xE2\x82\xAC", &.{0x20AC}); // €
    try expectRoundTrip("\xE0\xA0\x80", &.{0x0800});
    try expectRoundTrip("\xEF\xBF\xBF", &.{0xFFFF});
    try expectRoundTrip("\xEF\xBF\xBD", &.{0xFFFD}); // the replacement character itself
}

test "utf8ToUtf16Z / utf16ToUtf8: 4-byte sequences become surrogate pairs" {
    try expectRoundTrip("\xF0\x9F\x98\x80", &.{ 0xD83D, 0xDE00 }); // U+1F600
    try expectRoundTrip("\xF0\x90\x80\x80", &.{ 0xD800, 0xDC00 }); // U+10000
    try expectRoundTrip("\xF4\x8F\xBF\xBF", &.{ 0xDBFF, 0xDFFF }); // U+10FFFF
}

test "utf8ToUtf16Z / utf16ToUtf8: a mix of all lengths" {
    try expectRoundTrip("a\xC3\xA9\xE2\x82\xAC\xF0\x9F\x98\x80z", &.{ 'a', 0x00E9, 0x20AC, 0xD83D, 0xDE00, 'z' });
}

test "utf8ToUtf16Z: longer than the list's first block" {
    const s = "0123456789abcdefghijklmnopqrstuvwxyz";
    const w = try utf8ToUtf16Z(s);
    defer ta.free(w);
    try testing.expectEqual(s.len, w.len);
    for (s, w) |c, u| try testing.expectEqual(@as(u16, c), u);
    try testing.expectEqual(@as(u16, 0), w[w.len]);
}

test "utf16ToUtf8: a surrogate without its partner becomes U+FFFD" {
    try expectUtf8(&.{0xD83D}, "\xEF\xBF\xBD"); // high, at the end
    try expectUtf8(&.{0xDE00}, "\xEF\xBF\xBD"); // low alone
    try expectUtf8(&.{ 0xD83D, 'a' }, "\xEF\xBF\xBDa"); // high, then something else
    try expectUtf8(&.{ 0xDE00, 0xD83D }, "\xEF\xBF\xBD\xEF\xBF\xBD"); // wrong order
    try expectUtf8(&.{ 0xD83D, 0xD83D, 0xDE00 }, "\xEF\xBF\xBD\xF0\x9F\x98\x80"); // high, then a good pair
}

test "utf16ToUtf8: a zero unit is kept, not treated as the end" {
    try expectUtf8(&.{ 'a', 0, 'b' }, "a\x00b");
}

// The next three pin what the decoder does today with input that is not
// UTF-8. Nothing depends on the exact result; the point is that it neither
// crashes nor loses the bytes around the damage.
test "utf8ToUtf16Z: invalid input today - a bad or cut-off sequence gives U+FFFD per byte" {
    try expectUtf16("\xFF", &.{0xFFFD});
    try expectUtf16("\x80", &.{0xFFFD}); // continuation byte with nothing to continue
    try expectUtf16("a\x80b", &.{ 'a', 0xFFFD, 'b' });
    try expectUtf16("\xC3", &.{0xFFFD}); // cut off after the lead byte
    try expectUtf16("\xC3(", &.{ 0xFFFD, '(' }); // lead byte, then not a continuation
    try expectUtf16("\xE2\x82", &.{ 0xFFFD, 0xFFFD }); // cut off: one per byte
    try expectUtf16("\xE2\x82z", &.{ 0xFFFD, 0xFFFD, 'z' });
    try expectUtf16("\xF0\x9F\x98", &.{ 0xFFFD, 0xFFFD, 0xFFFD });
    try expectUtf16("\xF8\x88\x80\x80\x80", &.{ 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD }); // 5-byte form
}

test "utf8ToUtf16Z: invalid input today - overlong forms are decoded like the short form" {
    try expectUtf16("\xC1\x81", &.{'A'});
    try expectUtf16("\xE0\x81\x81", &.{'A'});
    try expectUtf16("\xC0\xAF", &.{'/'});
}

test "utf8ToUtf16Z: invalid input today - encoded surrogates and values past U+10FFFF pass through" {
    try expectUtf16("\xED\xA0\x80", &.{0xD800});
    try expectUtf16("\xED\xBF\xBF", &.{0xDFFF});
    // U+110000 does not exist; it comes out as two low surrogates
    try expectUtf16("\xF4\x90\x80\x80", &.{ 0xDC00, 0xDC00 });
}

test "codePoints: counts characters, not bytes" {
    try testing.expectEqual(@as(usize, 0), codePoints(""));
    try testing.expectEqual(@as(usize, 3), codePoints("abc"));
    try testing.expectEqual(@as(usize, 1), codePoints("\xC3\xA9"));
    try testing.expectEqual(@as(usize, 1), codePoints("\xE2\x82\xAC"));
    try testing.expectEqual(@as(usize, 1), codePoints("\xF0\x9F\x98\x80"));
    try testing.expectEqual(@as(usize, 5), codePoints("a\xC3\xA9\xE2\x82\xAC\xF0\x9F\x98\x80z"));
    // e + combining acute accent: two code points, though one glyph
    try testing.expectEqual(@as(usize, 2), codePoints("e\xCC\x81"));
}

test "codePoints: invalid input today - every byte that is not a continuation counts" {
    try testing.expectEqual(@as(usize, 0), codePoints("\x80\xBF"));
    try testing.expectEqual(@as(usize, 1), codePoints("\xFF"));
    try testing.expectEqual(@as(usize, 2), codePoints("\xC3\xC3"));
}

// --- quoteArg: the rules CommandLineToArgvW and the C runtime undo ------------

fn expectQuoted(arg: []const u8, want: []const u8) !void {
    const got = quoteArg(arg, ta);
    defer ta.free(got);
    try testing.expectEqualStrings(want, got);
}

test "quoteArg: plain words are left alone" {
    try expectQuoted("abc", "abc");
    try expectQuoted("--flag=1", "--flag=1");
    try expectQuoted("C:\\dir\\file.txt", "C:\\dir\\file.txt");
    // only a program started through cmd.exe cares about these
    try expectQuoted("a&b|c<d>e^f%g!h", "a&b|c<d>e^f%g!h");
    try expectQuoted("\xC3\xA9", "\xC3\xA9");
}

test "quoteArg: backslashes need no care when nothing is quoted" {
    try expectQuoted("C:\\dir\\", "C:\\dir\\");
    try expectQuoted("\\\\server\\share\\\\", "\\\\server\\share\\\\");
    try expectQuoted("\\", "\\");
}

test "quoteArg: empty becomes a pair of quotes" {
    try expectQuoted("", "\"\"");
}

test "quoteArg: space or tab puts the word in quotes" {
    try expectQuoted("a b", "\"a b\"");
    try expectQuoted("a\tb", "\"a\tb\"");
    try expectQuoted(" ", "\" \"");
    try expectQuoted("C:\\Program Files\\x.txt", "\"C:\\Program Files\\x.txt\"");
}

test "quoteArg: an embedded quote gets a backslash" {
    try expectQuoted("\"", "\"\\\"\"");
    try expectQuoted("a\"b", "\"a\\\"b\"");
    try expectQuoted("say \"hi\"", "\"say \\\"hi\\\"\"");
}

test "quoteArg: backslashes before a quote are doubled, plus one for the quote" {
    try expectQuoted("a\\\"b", "\"a\\\\\\\"b\""); // a\"b   -> "a\\\"b"
    try expectQuoted("a\\\\\"b", "\"a\\\\\\\\\\\"b\""); // a\\"b  -> "a\\\\\"b"
    try expectQuoted("\\\"", "\"\\\\\\\"\""); // \"     -> "\\\""
}

test "quoteArg: backslashes in the middle of a quoted word stay single" {
    try expectQuoted("a\\b c", "\"a\\b c\"");
    try expectQuoted("a\\\\b c", "\"a\\\\b c\"");
}

test "quoteArg: backslashes at the end of a quoted word are doubled" {
    // otherwise the last one would escape the closing quote
    try expectQuoted("C:\\Program Files\\", "\"C:\\Program Files\\\\\"");
    try expectQuoted("a b\\\\", "\"a b\\\\\\\\\"");
    try expectQuoted("a \"b\"\\", "\"a \\\"b\\\"\\\\\"");
}

// --- appendCmdArg: one argument as cmd.exe wants it ----------------------------

fn expectCmdArg(arg: []const u8, forceQuote: bool, want: []const u8) !void {
    var out = List(u8){};
    defer ta.free(out.items);
    try appendCmdArg(&out, arg, forceQuote);
    try testing.expectEqualStrings(want, out.slice());
}

test "appendCmdArg: harmless words are not quoted" {
    try expectCmdArg("abc123", false, "abc123");
    try expectCmdArg("C:\\dir\\file.txt", false, "C:\\dir\\file.txt");
    try expectCmdArg("#$*+-./:?@\\_x", false, "#$*+-./:?@\\_x");
    try expectCmdArg("\xC3\xA9t\xC3\xA9", false, "\xC3\xA9t\xC3\xA9");
}

test "appendCmdArg: forceQuote quotes even a harmless word" {
    try expectCmdArg("abc", true, "\"abc\"");
    try expectCmdArg("C:\\s\\run.cmd", true, "\"C:\\s\\run.cmd\"");
}

test "appendCmdArg: empty becomes a pair of quotes" {
    try expectCmdArg("", false, "\"\"");
    try expectCmdArg("", true, "\"\"");
}

test "appendCmdArg: anything cmd.exe could act on is quoted" {
    try expectCmdArg("a b", false, "\"a b\"");
    try expectCmdArg("a\tb", false, "\"a\tb\"");
    try expectCmdArg("a&b", false, "\"a&b\"");
    try expectCmdArg("a|b", false, "\"a|b\"");
    try expectCmdArg("a<b", false, "\"a<b\"");
    try expectCmdArg("a>b", false, "\"a>b\"");
    try expectCmdArg("a^b", false, "\"a^b\"");
    try expectCmdArg("a!b", false, "\"a!b\"");
    try expectCmdArg("(a)", false, "\"(a)\"");
    // cmd splits arguments at these as well
    try expectCmdArg("a=b", false, "\"a=b\"");
    try expectCmdArg("a;b", false, "\"a;b\"");
    try expectCmdArg("a,b", false, "\"a,b\"");
    try expectCmdArg("~a", false, "\"~a\"");
    try expectCmdArg("a'b", false, "\"a'b\"");
    try expectCmdArg("&", false, "\"&\"");
    // nothing outside the short list of harmless characters goes bare
    try expectCmdArg("a`b", false, "\"a`b\"");
    try expectCmdArg("[a]", false, "\"[a]\"");
    try expectCmdArg("{a}", false, "\"{a}\"");
    try expectCmdArg("\x01", false, "\"\x01\"");
    try expectCmdArg("a\x7Fb", false, "\"a\x7Fb\"");
}

test "appendCmdArg: a harmless word is copied byte for byte, UTF-8 included" {
    // every byte from 0x80 up counts as harmless, so no sequence is split
    try expectCmdArg("\x80\xBF\xC2\xFF", false, "\x80\xBF\xC2\xFF");
    try expectCmdArg("\xF0\x9F\x98\x80", false, "\xF0\x9F\x98\x80");
    try expectCmdArg("AZaz09", false, "AZaz09");
}

test "appendCmdArg: a quote is doubled" {
    try expectCmdArg("\"", false, "\"\"\"\"");
    try expectCmdArg("a\"b", false, "\"a\"\"b\"");
    try expectCmdArg("say \"hi\"", false, "\"say \"\"hi\"\"\"");
}

test "appendCmdArg: backslashes before a quote are doubled" {
    try expectCmdArg("a\\\"b", false, "\"a\\\\\"\"b\""); // a\"b  -> "a\\""b"
    try expectCmdArg("a\\\\\"b", false, "\"a\\\\\\\\\"\"b\""); // a\\"b -> "a\\\\""b"
}

test "appendCmdArg: each percent sign gets %%cd:~, in front" {
    try expectCmdArg("%", false, "\"%%cd:~,%\"");
    try expectCmdArg("100%", false, "\"100%%cd:~,%\"");
    try expectCmdArg("%PATH%", false, "\"%%cd:~,%PATH%%cd:~,%\"");
    try expectCmdArg("%%", true, "\"%%cd:~,%%%cd:~,%\"");
}

test "appendCmdArg: a trailing backslash forces quotes and is doubled" {
    try expectCmdArg("C:\\dir\\", false, "\"C:\\dir\\\\\"");
    try expectCmdArg("\\", false, "\"\\\\\"");
    try expectCmdArg("a b\\\\", false, "\"a b\\\\\\\\\"");
    // in the middle a backslash changes nothing
    try expectCmdArg("a\\b", false, "a\\b");
    try expectCmdArg("a\\b c", false, "\"a\\b c\"");
}

test "appendCmdArg: CR or LF is refused and nothing is written" {
    for ([_][]const u8{ "a\nb", "a\rb", "\n", "\r", "ab\r\n", "\na b" }) |arg| {
        var out = List(u8){};
        defer ta.free(out.items);
        try testing.expectError(error.UnrepresentableArgument, appendCmdArg(&out, arg, false));
        try testing.expectError(error.UnrepresentableArgument, appendCmdArg(&out, arg, true));
        try testing.expectEqual(@as(usize, 0), out.len);
    }
}

test "appendCmdArg: appends to what is already there" {
    var out = List(u8){};
    defer ta.free(out.items);
    out.appendSlice("x ");
    try appendCmdArg(&out, "a b", false);
    out.append(' ');
    try appendCmdArg(&out, "c", false);
    try testing.expectEqualStrings("x \"a b\" c", out.slice());
}

// --- buildCmdline: the whole command line for CreateProcessW -------------------

fn expectCmdline(exe: []const u8, argv: []const []const u8, want: []const u8) !void {
    const got = try buildCmdline(exe, argv, ta);
    defer ta.free(got);
    try testing.expectEqualStrings(want, got);
}

// The same for a command that must go through cmd.exe: `inner` is what
// follows /c. The folder cmd.exe lives in differs between machines.
fn expectViaCmd(exe: []const u8, argv: []const []const u8, inner: []const u8) !void {
    const dir = systemDir(ta) orelse return error.NoSystemDir;
    defer ta.free(dir);
    const want = try std.fmt.allocPrint(ta, "\"{s}\\cmd.exe\" /e:on /v:off /d /c {s}", .{ dir, inner });
    defer ta.free(want);
    try expectCmdline(exe, argv, want);
}

test "buildCmdline: .exe - the program path, then the arguments; argv[0] is not used" {
    try expectCmdline("C:\\bin\\tool.exe", &.{"tool"}, "C:\\bin\\tool.exe");
    try expectCmdline("C:\\bin\\tool.exe", &.{ "tool", "one", "two" }, "C:\\bin\\tool.exe one two");
    try expectCmdline("C:\\bin\\tool.exe", &.{ "something else", "one" }, "C:\\bin\\tool.exe one");
}

test "buildCmdline: .exe - path and arguments are quoted by quoteArg's rules" {
    try expectCmdline(
        "C:\\Program Files\\Git\\git.exe",
        &.{ "git", "commit", "-m", "fix \"foo\" bar", "", "C:\\My Docs\\" },
        "\"C:\\Program Files\\Git\\git.exe\" commit -m \"fix \\\"foo\\\" bar\" \"\" \"C:\\My Docs\\\\\"",
    );
}

test "buildCmdline: .exe - characters special to cmd.exe are passed as they are" {
    try expectCmdline(
        "C:\\t.exe",
        &.{ "t", "a&b", "|", "<", ">", "^", "100%", "%PATH%", "!x!", "C:\\dir\\" },
        "C:\\t.exe a&b | < > ^ 100% %PATH% !x! C:\\dir\\",
    );
}

test "buildCmdline: .exe - a line break in an argument is allowed" {
    try expectCmdline("C:\\t.exe", &.{ "t", "a\nb", "c\r\nd e" }, "C:\\t.exe a\nb \"c\r\nd e\"");
}

test "buildCmdline: .com runs directly, like .exe" {
    try expectCmdline("C:\\Windows\\System32\\more.com", &.{ "more", "a b" }, "C:\\Windows\\System32\\more.com \"a b\"");
}

test "buildCmdline: the extension is matched whatever its case" {
    try expectCmdline("C:\\BIN\\TOOL.EXE", &.{ "tool", "x" }, "C:\\BIN\\TOOL.EXE x");
    try expectCmdline("C:\\bin\\Tool.Exe", &.{"tool"}, "C:\\bin\\Tool.Exe");
    try expectCmdline("C:\\bin\\more.CoM", &.{"more"}, "C:\\bin\\more.CoM");
    try expectViaCmd("C:\\s\\RUN.CMD", &.{"run"}, "\"\"C:\\s\\RUN.CMD\"\"");
    try expectViaCmd("C:\\s\\Run.BaT", &.{"run"}, "\"\"C:\\s\\Run.BaT\"\"");
}

test "buildCmdline: .cmd and .bat go through cmd.exe, wrapped in one more pair of quotes" {
    try expectViaCmd("C:\\s\\run.cmd", &.{"run"}, "\"\"C:\\s\\run.cmd\"\"");
    try expectViaCmd("C:\\s\\run.bat", &.{ "run", "one", "two words" }, "\"\"C:\\s\\run.bat\" one \"two words\"\"");
    try expectViaCmd("C:\\My Scripts\\run.cmd", &.{ "run", "x" }, "\"\"C:\\My Scripts\\run.cmd\" x\"");
}

test "buildCmdline: a name without .exe/.com/.bat/.cmd goes through cmd.exe too" {
    try expectViaCmd("C:\\tools\\script", &.{ "script", "x" }, "\"\"C:\\tools\\script\" x\"");
    try expectViaCmd("C:\\tools\\script.py", &.{"script.py"}, "\"\"C:\\tools\\script.py\"\"");
    try expectViaCmd("C:\\tools\\setup.ps1", &.{"setup"}, "\"\"C:\\tools\\setup.ps1\"\"");
    // the extension has to be at the very end
    try expectViaCmd("C:\\tools\\x.exe.old", &.{"x"}, "\"\"C:\\tools\\x.exe.old\"\"");
    try expectViaCmd("C:\\tools\\exe", &.{"exe"}, "\"\"C:\\tools\\exe\"\"");
}

test "buildCmdline: through cmd.exe - & | < > ^ ! and spaces end up inside quotes" {
    try expectViaCmd(
        "C:\\s\\run.cmd",
        &.{ "run", "a&b", "x|y", "<in", ">out", "2^3", "!now!", "plain" },
        "\"\"C:\\s\\run.cmd\" \"a&b\" \"x|y\" \"<in\" \">out\" \"2^3\" \"!now!\" plain\"",
    );
}

test "buildCmdline: through cmd.exe - percent signs, quotes and trailing backslashes" {
    try expectViaCmd(
        "C:\\s\\run.cmd",
        &.{ "run", "100%", "%PATH%", "fix \"foo\" bar", "C:\\dir\\", "" },
        "\"\"C:\\s\\run.cmd\" \"100%%cd:~,%\" \"%%cd:~,%PATH%%cd:~,%\" \"fix \"\"foo\"\" bar\" \"C:\\dir\\\\\" \"\"\"",
    );
}

test "buildCmdline: through cmd.exe - CR or LF anywhere is refused" {
    try testing.expectError(error.UnrepresentableArgument, buildCmdline("C:\\s\\run.cmd", &.{ "run", "a\nb" }, ta));
    try testing.expectError(error.UnrepresentableArgument, buildCmdline("C:\\s\\run.bat", &.{ "run", "ok", "a\rb" }, ta));
    try testing.expectError(error.UnrepresentableArgument, buildCmdline("C:\\tools\\script", &.{ "script", "\r\n" }, ta));
    try testing.expectError(error.UnrepresentableArgument, buildCmdline("C:\\s\\ru\nn.cmd", &.{"run"}, ta));
}

test "buildCmdline: cmd.exe is named by its full System32 path with /e:on /v:off /d /c" {
    // the stand-in kernel32 has a fixed system folder, so the whole line can
    // be spelled out here
    if (testing_helpers.onWindows) return error.SkipZigTest;
    try expectCmdline(
        "C:\\s\\run.cmd",
        &.{ "run", "a&b" },
        "\"C:\\Windows\\System32\\cmd.exe\" /e:on /v:off /d /c \"\"C:\\s\\run.cmd\" \"a&b\"\"",
    );
}

test "systemDir: an absolute folder that holds cmd.exe" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = systemDir(ta) orelse return error.NoSystemDir;
    try testing.expect(dir.len > 3 and dir[1] == ':' and dir[2] == '\\');
    try testing.expect(dir[dir.len - 1] != '\\');
    try testing.expect(isDirectory(dir, ta));
    try testing.expect(fileExists(testing_helpers.join(dir, "cmd.exe"), ta));
}

// --- environment ---------------------------------------------------------------

fn expectEnv(name: []const u8, want: ?[]const u8) !void {
    const got = envVar(name, ta);
    defer if (got) |g| ta.free(g);
    if (want) |w| {
        try testing.expect(got != null);
        try testing.expectEqualStrings(w, got.?);
    } else try testing.expect(got == null);
}

test "envVar / setEnv: set, change, remove" {
    _ = setEnv("ZAP_TEST_WIN_A", null, ta);
    try expectEnv("ZAP_TEST_WIN_A", null);
    try testing.expect(setEnv("ZAP_TEST_WIN_A", "one", ta));
    try expectEnv("ZAP_TEST_WIN_A", "one");
    try testing.expect(setEnv("ZAP_TEST_WIN_A", "two words", ta));
    try expectEnv("ZAP_TEST_WIN_A", "two words");
    try testing.expect(setEnv("ZAP_TEST_WIN_A", null, ta));
    try expectEnv("ZAP_TEST_WIN_A", null);
}

test "envVar: names are found whatever their case" {
    try testing.expect(setEnv("ZAP_TEST_WIN_Case", "v", ta));
    defer _ = setEnv("ZAP_TEST_WIN_Case", null, ta);
    try expectEnv("zap_test_win_case", "v");
    try expectEnv("ZAP_TEST_WIN_CASE", "v");
    try expectEnv("ZAP_TEST_WIN_CASE_", null);
}

test "envVar: an empty value reads as not set" {
    try testing.expect(setEnv("ZAP_TEST_WIN_EMPTY", "", ta));
    defer _ = setEnv("ZAP_TEST_WIN_EMPTY", null, ta);
    try expectEnv("ZAP_TEST_WIN_EMPTY", null);
}

test "envVar / setEnv: non-ASCII values survive, emoji included" {
    const v = "C:\\Users\\Ren\xC3\xA9e\\\xE2\x82\xAC \xF0\x9F\x98\x80";
    try testing.expect(setEnv("ZAP_TEST_WIN_UTF", v, ta));
    defer _ = setEnv("ZAP_TEST_WIN_UTF", null, ta);
    try expectEnv("ZAP_TEST_WIN_UTF", v);
}

test "envVar: a long value comes back whole" {
    var long: [5000]u8 = undefined;
    for (&long, 0..) |*c, i| c.* = 'a' + @as(u8, @intCast(i % 26));
    try testing.expect(setEnv("ZAP_TEST_WIN_LONG", &long, ta));
    defer _ = setEnv("ZAP_TEST_WIN_LONG", null, ta);
    try expectEnv("ZAP_TEST_WIN_LONG", &long);
}

test "envNames: every variable that is set, by name only" {
    _ = setEnv("ZAP_TEST_WIN_NAMES_A", "one", ta);
    _ = setEnv("ZAP_TEST_WIN_NAMES_B", "two=2", ta);
    _ = setEnv("ZAP_TEST_WIN_NAMES_GONE", "x", ta);
    _ = setEnv("ZAP_TEST_WIN_NAMES_GONE", null, ta);
    defer _ = setEnv("ZAP_TEST_WIN_NAMES_A", null, ta);
    defer _ = setEnv("ZAP_TEST_WIN_NAMES_B", null, ta);
    const names = envNames(ta);
    defer {
        for (names) |n| ta.free(n);
        ta.free(names);
    }
    var seenA: usize = 0;
    var seenB: usize = 0;
    for (names) |n| {
        try testing.expect(n.len != 0);
        try testing.expect(n[0] != '=');
        try testing.expect(!std.mem.eql(u8, n, "ZAP_TEST_WIN_NAMES_GONE"));
        if (std.mem.eql(u8, n, "ZAP_TEST_WIN_NAMES_A")) seenA += 1;
        if (std.mem.eql(u8, n, "ZAP_TEST_WIN_NAMES_B")) seenB += 1;
    }
    try testing.expectEqual(@as(usize, 1), seenA);
    try testing.expectEqual(@as(usize, 1), seenB);
}

test "envVar: what Windows always provides" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const root = envVar("SystemRoot", ta) orelse return error.NoSystemRoot;
    try testing.expect(isDirectory(root, ta));
    const temp = envVar("TEMP", ta) orelse return error.NoTemp;
    try testing.expect(isDirectory(temp, ta));
}

// --- Windows only: files, folders, processes -----------------------------------

test "nowUnixSec: seconds since 1970, and it does not jump" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const t1 = nowUnixSec();
    const t2 = nowUnixSec();
    try testing.expect(t1 > 1_750_000_000); // June 2025: before these tests existed
    try testing.expect(t1 < 4_102_444_800); // 2100
    try testing.expect(t2 - t1 >= -1 and t2 - t1 <= 5);
}

test "fileExists / isDirectory: file, folder, nothing" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("exists");
    defer testing_helpers.removeTree(dir);
    const file = testing_helpers.join(dir, "a file.txt");
    testing_helpers.writeFile(file, "x");

    try testing.expect(fileExists(dir, ta));
    try testing.expect(isDirectory(dir, ta));
    try testing.expect(isDirectory(testing_helpers.join(dir, ""), ta)); // trailing backslash
    try testing.expect(fileExists(file, ta));
    try testing.expect(!isDirectory(file, ta));
    const missing = testing_helpers.join(dir, "missing");
    try testing.expect(!fileExists(missing, ta));
    try testing.expect(!isDirectory(missing, ta));
    try testing.expect(!fileExists("", ta));
    try testing.expect(!isDirectory("", ta));
    // a wildcard is not a file name
    try testing.expect(!fileExists(testing_helpers.join(dir, "*.txt"), ta));
}

test "makeDir: creates one level, and an existing folder is fine" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("mkdir");
    defer testing_helpers.removeTree(dir);
    const sub = testing_helpers.join(dir, "sub");
    makeDir(sub, ta);
    try testing.expect(isDirectory(sub, ta));
    testing_helpers.writeFile(testing_helpers.join(sub, "keep.txt"), "kept");
    makeDir(sub, ta);
    try testing.expect(fileExists(testing_helpers.join(sub, "keep.txt"), ta));
    // parents are not created
    makeDir(testing_helpers.join(dir, "x\\y"), ta);
    try testing.expect(!fileExists(testing_helpers.join(dir, "x"), ta));
}

test "currentDir / setCurrentDir: move into a folder and back" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("cwd");
    defer testing_helpers.removeTree(dir);
    testing_helpers.writeFile(testing_helpers.join(dir, "marker.txt"), "x");
    const before = currentDir(ta);
    // go back even when an expectation fails: the folder cannot be removed
    // while it is the current one, and later tests would run inside it
    defer _ = setCurrentDir(before, ta);

    try testing.expect(before.len >= 3);
    try testing.expect(!fileExists("marker.txt", ta));
    try testing.expect(setCurrentDir(dir, ta));
    const inside = currentDir(ta);
    // %TEMP% may be spelled in its short 8.3 form, so compare the last part
    // (which is ours) and check that relative names now resolve here
    const leaf = dir[std.mem.lastIndexOfScalar(u8, dir, '\\').?..];
    try testing.expect(std.mem.endsWith(u8, inside, leaf));
    try testing.expect(fileExists("marker.txt", ta));

    // a failed change leaves us where we were
    try testing.expect(!setCurrentDir(testing_helpers.join(dir, "missing"), ta));
    try testing.expect(!setCurrentDir(testing_helpers.join(dir, "marker.txt"), ta));
    try testing.expect(!setCurrentDir("", ta));
    try testing.expectEqualStrings(inside, currentDir(ta));

    try testing.expect(setCurrentDir(before, ta));
    try testing.expectEqualStrings(before, currentDir(ta));
}

test "readFileAlloc: missing, empty, and every byte of a large file" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("read");
    defer testing_helpers.removeTree(dir);

    try testing.expect(readFileAlloc(testing_helpers.join(dir, "missing.txt"), ta) == null);
    try testing.expect(readFileAlloc(dir, ta) == null); // a folder

    const empty = testing_helpers.join(dir, "empty.txt");
    testing_helpers.writeFile(empty, "");
    const none = readFileAlloc(empty, ta) orelse return error.EmptyFileNotRead;
    try testing.expectEqual(@as(usize, 0), none.len);

    // nothing is translated: CR LF, NUL and Ctrl-Z come back as written
    const raw = testing_helpers.join(dir, "raw.bin");
    testing_helpers.writeFile(raw, "a\r\nb\n\x00c\x1Ad\r\n");
    try testing.expectEqualStrings("a\r\nb\n\x00c\x1Ad\r\n", readFileAlloc(raw, ta).?);

    const big = try ta.alloc(u8, 300_000);
    defer ta.free(big);
    for (big, 0..) |*c, i| c.* = @intCast((i * 31 + 7) % 251);
    const bigPath = testing_helpers.join(dir, "big.bin");
    testing_helpers.writeFile(bigPath, big);
    const got = readFileAlloc(bigPath, ta) orelse return error.BigFileNotRead;
    defer ta.free(got);
    try testing.expectEqual(big.len, got.len);
    try testing.expect(std.mem.eql(u8, big, got));
}

test "readFilePrefix: file shorter than, equal to and longer than the buffer" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("prefix");
    defer testing_helpers.removeTree(dir);
    const path = testing_helpers.join(dir, "HEAD");
    testing_helpers.writeFile(path, "ref: refs/heads/main\n");

    var large: [64]u8 = undefined;
    const whole = readFilePrefix(path, &large, ta) orelse return error.NotRead;
    try testing.expectEqualStrings("ref: refs/heads/main\n", whole);
    try testing.expect(whole.ptr == &large); // it is the caller's buffer

    var exact: [21]u8 = undefined;
    try testing.expectEqualStrings("ref: refs/heads/main\n", readFilePrefix(path, &exact, ta).?);

    var small: [5]u8 = undefined;
    try testing.expectEqualStrings("ref: ", readFilePrefix(path, &small, ta).?);

    var zero: [0]u8 = undefined;
    try testing.expectEqual(@as(usize, 0), readFilePrefix(path, &zero, ta).?.len);

    const empty = testing_helpers.join(dir, "empty");
    testing_helpers.writeFile(empty, "");
    try testing.expectEqual(@as(usize, 0), readFilePrefix(empty, &large, ta).?.len);

    try testing.expect(readFilePrefix(testing_helpers.join(dir, "missing"), &large, ta) == null);
    try testing.expect(readFilePrefix(dir, &large, ta) == null); // a folder
}

// the names in a folder, "." and ".." left out, in the order Windows gives them
fn listNames(dir: []const u8) List([]const u8) {
    var names = List([]const u8){};
    var it = FindIter.open(testing_helpers.join(dir, "*"), ta) orelse return names;
    while (it.next()) |_| {
        const n = it.name(ta);
        if (std.mem.eql(u8, n, ".") or std.mem.eql(u8, n, "..")) continue;
        names.append(n);
    }
    return names;
}

fn hasName(names: []const []const u8, want: []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, n, want)) return true;
    return false;
}

test "writeFileAtomic: creates the file, replaces it, and leaves no .tmp behind" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("atomic");
    defer testing_helpers.removeTree(dir);
    const path = testing_helpers.join(dir, "dirs.db");

    try testing.expect(writeFileAtomic(path, "3 100 C:\\one\n4 200 C:\\two\n", ta));
    try testing.expectEqualStrings("3 100 C:\\one\n4 200 C:\\two\n", readFileAlloc(path, ta).?);

    // shorter than before: nothing of the old contents may remain
    try testing.expect(writeFileAtomic(path, "short", ta));
    try testing.expectEqualStrings("short", readFileAlloc(path, ta).?);

    try testing.expect(writeFileAtomic(path, "", ta));
    try testing.expectEqual(@as(usize, 0), readFileAlloc(path, ta).?.len);

    const names = listNames(dir);
    try testing.expectEqual(@as(usize, 1), names.len);
    try testing.expectEqualStrings("dirs.db", names.slice()[0]);
}

test "writeFileAtomic: more than one megabyte is written in full" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("atomic-big");
    defer testing_helpers.removeTree(dir);
    const path = testing_helpers.join(dir, "big.bin");
    // the writer works in 1 MiB pieces: two full ones and a rest
    const big = try ta.alloc(u8, (2 << 20) + 123);
    defer ta.free(big);
    for (big, 0..) |*c, i| c.* = @intCast((i * 7 + 3) % 253);
    try testing.expect(writeFileAtomic(path, big, ta));
    const got = readFileAlloc(path, ta) orelse return error.NotRead;
    defer ta.free(got);
    try testing.expect(std.mem.eql(u8, big, got));
}

test "writeFileAtomic: failure reports false, keeps the target and cleans up" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("atomic-fail");
    defer testing_helpers.removeTree(dir);

    // the folder does not exist: the temp file cannot even be created
    try testing.expect(!writeFileAtomic(testing_helpers.join(dir, "missing\\dirs.db"), "x", ta));
    try testing.expectEqual(@as(usize, 0), listNames(dir).len);

    // the target is a folder: the final rename fails
    const target = testing_helpers.join(dir, "taken");
    makeDir(target, ta);
    try testing.expect(!writeFileAtomic(target, "x", ta));
    try testing.expect(isDirectory(target, ta));
    const names = listNames(dir);
    try testing.expectEqual(@as(usize, 1), names.len);
    try testing.expectEqualStrings("taken", names.slice()[0]);
}

fn writeThrough(path: []const u8, append: bool, bytes: []const u8) !void {
    const h = openWriteEx(path, append, ta, false) orelse return error.CannotOpen;
    defer _ = CloseHandle(h);
    writeFileBytes(h, bytes);
}

test "openWriteEx: append adds to the end, otherwise the file starts empty" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("openwrite");
    defer testing_helpers.removeTree(dir);
    const path = testing_helpers.join(dir, "out.txt");

    // '>>' creates the file when it is not there
    try writeThrough(path, true, "one\r\n");
    try testing.expectEqualStrings("one\r\n", readFileAlloc(path, ta).?);
    try writeThrough(path, true, "two\r\n");
    try testing.expectEqualStrings("one\r\ntwo\r\n", readFileAlloc(path, ta).?);
    // opening for append and writing nothing changes nothing
    try writeThrough(path, true, "");
    try testing.expectEqualStrings("one\r\ntwo\r\n", readFileAlloc(path, ta).?);
    // '>' throws the old contents away, even when nothing is written
    try writeThrough(path, false, "x");
    try testing.expectEqualStrings("x", readFileAlloc(path, ta).?);
    try writeThrough(path, false, "");
    try testing.expectEqual(@as(usize, 0), readFileAlloc(path, ta).?.len);

    try testing.expect(openWriteEx(testing_helpers.join(dir, "missing\\out.txt"), false, ta, false) == null);
    try testing.expect(openWriteEx(testing_helpers.join(dir, "missing\\out.txt"), true, ta, false) == null);
    try testing.expect(openWriteEx(dir, false, ta, false) == null); // a folder
}

fn isInheritable(h: HANDLE) !bool {
    var flags: DWORD = 0;
    if (GetHandleInformation(h, &flags) == 0) return error.BadHandle;
    return flags & HANDLE_FLAG_INHERIT != 0;
}

// closes the handle before reporting, so a failed expectation leaks nothing
fn closeAndTell(opened: ?HANDLE) !bool {
    const h = opened orelse return error.CannotOpen;
    defer _ = CloseHandle(h);
    return isInheritable(h);
}

test "openReadEx / openWriteEx: a handle is inheritable only when asked for" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("inherit");
    defer testing_helpers.removeTree(dir);
    const path = testing_helpers.join(dir, "f.txt");
    testing_helpers.writeFile(path, "x");

    try testing.expect(!try closeAndTell(openRead(path, ta)));
    try testing.expect(!try closeAndTell(openReadEx(path, ta, false)));
    try testing.expect(try closeAndTell(openReadEx(path, ta, true)));
    try testing.expect(!try closeAndTell(openWrite(path, true, ta)));
    try testing.expect(!try closeAndTell(openWriteEx(path, true, ta, false)));
    try testing.expect(try closeAndTell(openWriteEx(path, true, ta, true)));
    try testing.expect(try closeAndTell(openWriteEx(path, false, ta, true)));

    try testing.expect(openRead(testing_helpers.join(dir, "missing.txt"), ta) == null);
}

test "makeInheritable: reports whether it changed the handle" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    try testing.expect(!makeInheritable(null));
    try testing.expect(!makeInheritable(INVALID_HANDLE_VALUE));

    var cap = testing_helpers.Capture.start();
    defer cap.discard();
    try testing.expect(!try isInheritable(cap.h));
    try testing.expect(makeInheritable(cap.h));
    try testing.expect(try isInheritable(cap.h));
    // already inheritable: nothing to undo later, so false
    try testing.expect(!makeInheritable(cap.h));
    try testing.expect(try isInheritable(cap.h));
}

test "FindIter: lists a folder, with wildcards, files and folders told apart" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("find");
    defer testing_helpers.removeTree(dir);
    testing_helpers.writeFile(testing_helpers.join(dir, "a.txt"), "");
    testing_helpers.writeFile(testing_helpers.join(dir, "b.log"), "");
    testing_helpers.writeFile(testing_helpers.join(dir, "two words.txt"), "");
    testing_helpers.writeFile(testing_helpers.join(dir, "\xC3\xA9\xE2\x82\xAC.txt"), ""); // é€.txt
    makeDir(testing_helpers.join(dir, "sub"), ta);

    // everything: "." and ".." are in there as folders, the order is up to Windows
    var it = FindIter.open(testing_helpers.join(dir, "*"), ta) orelse return error.CannotList;
    var files: usize = 0;
    var dirs: usize = 0;
    var dots: usize = 0;
    while (it.next()) |data| {
        try testing.expect(data == &it.data);
        const n = it.name(ta);
        if (std.mem.eql(u8, n, ".") or std.mem.eql(u8, n, "..")) {
            try testing.expect(it.isDir());
            dots += 1;
        } else if (it.isDir()) {
            try testing.expectEqualStrings("sub", n);
            dirs += 1;
        } else {
            try testing.expect(hasName(&.{ "a.txt", "b.log", "two words.txt", "\xC3\xA9\xE2\x82\xAC.txt" }, n));
            files += 1;
        }
    }
    try testing.expectEqual(@as(usize, 4), files);
    try testing.expectEqual(@as(usize, 1), dirs);
    try testing.expectEqual(@as(usize, 2), dots);
    // used up: it stays finished, and closing it again is harmless
    try testing.expect(it.h == null);
    try testing.expect(it.next() == null);
    it.close();

    var txt = FindIter.open(testing_helpers.join(dir, "*.txt"), ta) orelse return error.CannotList;
    var count: usize = 0;
    while (txt.next()) |_| {
        try testing.expect(std.mem.endsWith(u8, txt.name(ta), ".txt"));
        try testing.expect(!txt.isDir());
        count += 1;
    }
    try testing.expectEqual(@as(usize, 3), count);

    // one exact name, given up early
    var one = FindIter.open(testing_helpers.join(dir, "sub"), ta) orelse return error.CannotList;
    try testing.expect(one.next() != null);
    try testing.expectEqualStrings("sub", one.name(ta));
    try testing.expect(one.isDir());
    one.close();
    try testing.expect(one.next() == null);

    try testing.expect(FindIter.open(testing_helpers.join(dir, "*.nope"), ta) == null);
    try testing.expect(FindIter.open(testing_helpers.join(dir, "missing\\*"), ta) == null);
}

fn cmdExe() ![]u8 {
    const dir = systemDir(ta) orelse return error.NoSystemDir;
    return testing_helpers.join(dir, "cmd.exe");
}

extern "kernel32" fn TerminateProcess(h: HANDLE, code: DWORD) BOOL;

// run to the end and hand back the exit code
fn waitFor(pi: PROCESS_INFORMATION) !DWORD {
    defer _ = CloseHandle(pi.hProcess);
    defer _ = CloseHandle(pi.hThread);
    if (WaitForSingleObject(pi.hProcess, 60_000) != 0) {
        // a stuck child would keep its output file open and outlive the tests
        _ = TerminateProcess(pi.hProcess, 1);
        _ = WaitForSingleObject(pi.hProcess, 5_000);
        return error.ChildDidNotFinish;
    }
    var code: DWORD = 0;
    if (GetExitCodeProcess(pi.hProcess, &code) == 0) return error.NoExitCode;
    return code;
}

test "spawn: the child's exit code can be read" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const pi = spawn(try cmdExe(), &.{ "cmd", "/d", "/c", "exit", "3" }, null, null, null, ta) orelse return error.SpawnFailed;
    // wait first: waitFor is what closes the child's handles
    try testing.expectEqual(@as(DWORD, 3), try waitFor(pi));
    try testing.expect(pi.hProcess != null and pi.hThread != null);
    try testing.expect(pi.dwProcessId != 0 and pi.dwThreadId != 0);
}

test "spawn: the child writes to the handles it is given, which stay ours alone afterwards" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    var out = testing_helpers.Capture.start();
    defer out.discard();
    var err = testing_helpers.Capture.start();
    defer err.discard();
    const pi = spawn(try cmdExe(), &.{ "cmd", "/d", "/c", "echo to-out& echo to-err>&2" }, null, out.h, err.h, ta) orelse return error.SpawnFailed;
    try testing.expectEqual(@as(DWORD, 0), try waitFor(pi));
    // inheritable for the one CreateProcessW call only
    try testing.expect(!try isInheritable(out.h));
    try testing.expect(!try isInheritable(err.h));
    try testing.expectEqualStrings("to-out\r\n", out.finish());
    try testing.expectEqualStrings("to-err\r\n", err.finish());
}

test "spawn: a handle that was inheritable before stays inheritable" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("spawn-inherit");
    defer testing_helpers.removeTree(dir);
    const path = testing_helpers.join(dir, "out.txt");
    const h = openWriteEx(path, false, ta, true) orelse return error.CannotOpen;
    // closed on every path, or the folder could not be removed
    var open = true;
    defer if (open) {
        _ = CloseHandle(h);
    };
    const pi = spawn(try cmdExe(), &.{ "cmd", "/d", "/c", "echo", "hi" }, null, h, h, ta) orelse return error.SpawnFailed;
    try testing.expectEqual(@as(DWORD, 0), try waitFor(pi));
    try testing.expect(try isInheritable(h));
    _ = CloseHandle(h);
    open = false;
    try testing.expectEqualStrings("hi\r\n", readFileAlloc(path, ta).?);
}

test "spawn: the child reads the input handle" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("spawn-in");
    defer testing_helpers.removeTree(dir);
    const path = testing_helpers.join(dir, "in.txt");
    testing_helpers.writeFile(path, "alpha\r\nbeta\r\n");
    const in = openRead(path, ta) orelse return error.CannotOpen;
    defer _ = CloseHandle(in);
    var out = testing_helpers.Capture.start();
    defer out.discard();
    const findstr = testing_helpers.join(systemDir(ta) orelse return error.NoSystemDir, "findstr.exe");
    const pi = spawn(findstr, &.{ "findstr", "bet" }, in, out.h, out.h, ta) orelse return error.SpawnFailed;
    try testing.expectEqual(@as(DWORD, 0), try waitFor(pi));
    try testing.expect(!try isInheritable(in));
    try testing.expectEqualStrings("beta\r\n", out.finish());
}

test "spawn: a program that does not exist gives null and leaves the error code" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("spawn-missing");
    defer testing_helpers.removeTree(dir);
    var out = testing_helpers.Capture.start();
    defer out.discard();
    const pi = spawn(testing_helpers.join(dir, "nothing.exe"), &.{"nothing"}, null, out.h, out.h, ta);
    const code = GetLastError(); // before anything else can change it
    try testing.expect(pi == null);
    try testing.expectEqual(@as(DWORD, 2), code); // ERROR_FILE_NOT_FOUND
    // the handles are put back on this path too
    try testing.expect(!try isInheritable(out.h));
}

// A script that shows its arguments. `echo %1` keeps the quotes zap put
// around the argument, which also keeps cmd from acting on what is inside.
const showArgs = "@echo off\r\necho 1=%1\r\necho 2=%2\r\necho 3=%3\r\nexit /b 7\r\n";

fn runScript(name: []const u8, args: []const []const u8, code: *DWORD) ![]u8 {
    const dir = testing_helpers.tempDir("script dir"); // a space in the path, on purpose
    defer testing_helpers.removeTree(dir);
    const script = testing_helpers.join(dir, name);
    testing_helpers.writeFile(script, showArgs);
    var argv = List([]const u8){};
    argv.append(name);
    argv.appendSlice(args);
    var out = testing_helpers.Capture.start();
    defer out.discard();
    const pi = spawn(script, argv.slice(), null, out.h, out.h, ta) orelse return error.SpawnFailed;
    code.* = try waitFor(pi);
    return out.finish();
}

test "spawn: a .cmd file gets an argument with & intact, and its exit code comes back" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    var code: DWORD = 0;
    const out = try runScript("show.cmd", &.{ "a&b", "plain", "two words" }, &code);
    try testing.expectEqualStrings("1=\"a&b\"\r\n2=plain\r\n3=\"two words\"\r\n", out);
    try testing.expectEqual(@as(DWORD, 7), code);
}

test "spawn: a .bat file gets | < > ^ ! and ( ) intact" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    var code: DWORD = 0;
    const out = try runScript("show.bat", &.{ "x|y<in>out", "2^3", "!now! (a)" }, &code);
    try testing.expectEqualStrings("1=\"x|y<in>out\"\r\n2=\"2^3\"\r\n3=\"!now! (a)\"\r\n", out);
    try testing.expectEqual(@as(DWORD, 7), code);
}

test "spawn: a .cmd file gets percent signs unexpanded" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    var code: DWORD = 0;
    const out = try runScript("show.cmd", &.{ "100%", "%PATH%", "%SystemRoot%\\x" }, &code);
    try testing.expectEqualStrings("1=\"100%\"\r\n2=\"%PATH%\"\r\n3=\"%SystemRoot%\\x\"\r\n", out);
    try testing.expectEqual(@as(DWORD, 7), code);
}

test "spawn: a line break in an argument for a .cmd file is refused before anything runs" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const dir = testing_helpers.tempDir("spawn-newline");
    defer testing_helpers.removeTree(dir);
    const script = testing_helpers.join(dir, "show.cmd");
    testing_helpers.writeFile(script, showArgs);
    var out = testing_helpers.Capture.start();
    defer out.discard();
    const pi = spawn(script, &.{ "show", "a\nb" }, null, out.h, out.h, ta);
    const code = GetLastError(); // before anything else can change it
    try testing.expect(pi == null);
    try testing.expectEqual(ERROR_BAD_ARGUMENTS, code);
    try testing.expectEqual(@as(usize, 0), out.finish().len);
}

test "isConsole: a file is not a console" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    var cap = testing_helpers.Capture.start();
    defer cap.discard();
    try testing.expect(!isConsole(cap.h));
    try testing.expect(!isConsole(null));
}
