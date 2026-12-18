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
    return if (ctrl == CTRL_C_EVENT) TRUE else FALSE;
}

pub fn ignoreCtrlC() void {
    // clear an ignore attribute inherited from whatever launched us, so our
    // own children start out interruptible
    _ = SetConsoleCtrlHandler(null, FALSE);
    _ = SetConsoleCtrlHandler(&swallowCtrlC, TRUE);
}

// --- UTF-8 <-> UTF-16 (hand-rolled: no std.unicode API churn) ------------------

const List = @import("common.zig").List;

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
