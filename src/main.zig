// zap-zig — a small custom shell: entry point, REPL loop, syntax highlighting
const std = @import("std");
const win = @import("win.zig");
const common = @import("common.zig");
const replxx = @import("replxx.zig");
const prompt_mod = @import("prompt.zig");
const builtins = @import("builtins.zig");
const exec = @import("exec.zig");
const completer = @import("completer.zig");
const zodb = @import("zodb.zig");

const Sink = common.Sink;

// colorize as you type: builtins green, known commands cyan, unknown bright red,
// operators magenta, quoted strings brown.
fn highlight(input: [*:0]const u8, colors: [*]c_int, size: c_int, userData: ?*anyopaque) callconv(.c) void {
    _ = userData;
    const line = std.mem.span(input);
    const n: usize = @intCast(size);
    if (n != win.codePoints(line)) return;

    const State = struct {
        colors: [*]c_int,
        n: usize,
        inDq: bool = false,
        inSq: bool = false,
        inWord: bool = false,
        firstWord: bool = true,
        wordBegin: usize = 0,
        word: common.List(u8) = .{},

        fn closeWord(self: *@This(), cp: usize) void {
            if (!self.inWord) return;
            self.inWord = false;
            if (self.firstWord) {
                self.firstWord = false;
                var col: c_int = replxx.COLOR_CYAN;
                const w = self.word.slice();
                if (builtins.isBuiltin(w)) {
                    col = replxx.COLOR_GREEN;
                } else if (exec.resolveCommand(w).len == 0) {
                    col = replxx.COLOR_BRIGHTRED;
                }
                var i = self.wordBegin;
                while (i < cp and i < self.n) : (i += 1) self.colors[i] = col;
            }
            self.word = .{};
        }
    };
    var st = State{ .colors = colors, .n = n };

    var cp: usize = 0;
    var i: usize = 0;
    while (i < line.len) {
        const b = line[i];
        i += 1;
        if ((b & 0xC0) == 0x80) continue; // UTF-8 continuation shares its lead's color slot
        const c = b;
        const quoted = st.inDq or st.inSq;
        if (!quoted and (c == '"' or c == '\'')) {
            st.closeWord(cp);
            if (c == '"') {
                st.inDq = true;
            } else {
                st.inSq = true;
            }
            st.colors[cp] = replxx.COLOR_BROWN;
        } else if (quoted) {
            if ((st.inDq and c == '"') or (st.inSq and c == '\'')) {
                st.inDq = false;
                st.inSq = false;
                st.colors[cp] = replxx.COLOR_BROWN;
            } else {
                st.colors[cp] = replxx.COLOR_BROWN;
                if (!st.inWord) {
                    st.inWord = true;
                    st.wordBegin = cp; // keep coloring the quote run
                }
            }
        } else if (c == '|' or c == '<' or c == '>') {
            st.closeWord(cp);
            st.colors[cp] = replxx.COLOR_MAGENTA;
        } else if (c == ' ' or c == '\t') {
            st.closeWord(cp);
        } else {
            if (!st.inWord) {
                st.inWord = true;
                st.wordBegin = cp;
                st.word = .{};
            }
            st.word.append(c);
        }
        cp += 1;
    }
    st.closeWord(cp);
}

// returns exit code; sets exitRequested when the user asked to leave
fn runCommandLine(line: []const u8, exitRequested: *bool) i32 {
    var pr = exec.parseLine(line);
    if (!pr.ok) {
        Sink.fromHandle(win.stdHandle(win.STD_ERROR_HANDLE)).print("zap: {s}\n", .{pr.err});
        return 2;
    }
    if (pr.stages.len == 0) return 0;
    const firstArgv = pr.stages.slice()[0].argv.slice();
    if (pr.stages.len == 1 and common.ciEql(firstArgv[0], "exit")) {
        exitRequested.* = true;
        if (firstArgv.len > 1) return std.fmt.parseInt(i32, firstArgv[1], 10) catch 0;
        return 0;
    }
    return exec.runStages(&pr, Sink.stdOut());
}

fn oneShot(line: []const u8) i32 {
    var exitRequested = false;
    return runCommandLine(line, &exitRequested);
}

fn exitCode(rc: i32) u8 {
    return @truncate(@as(u32, @bitCast(rc)));
}

// argv-style args (first entry is the exe path) from the 0.17 Args.Iterator;
// its returned slices live in its own buffer, so each arg is duped before deinit
fn collectArgs() ![]const []const u8 {
    var it = try std.process.Args.Iterator.initAllocator(.{ .vector = win.commandLine() }, common.a);
    defer it.deinit();
    var out = common.List([]const u8){};
    while (it.next()) |arg| out.append(try common.a.dupe(u8, arg));
    return out.slice();
}

pub fn main() u8 {
    win.enableVt();
    // Ctrl-C while a child runs should kill the child, not this shell
    win.ignoreCtrlC();

    const args = collectArgs() catch return 1;

    // Options count only as the first argument: anything later belongs to
    // the command being run (`zap git --version` asks git, not zap).
    if (args.len > 1) {
        const first = args[1];
        if (std.mem.eql(u8, first, "-v") or std.mem.eql(u8, first, "--version")) {
            Sink.stdOut().write("zap 1.0 (zig)\n");
            return 0;
        }
        if (std.mem.eql(u8, first, "-h") or std.mem.eql(u8, first, "--help")) {
            Sink.stdOut().write("usage: zap [-c \"command\"] | [-v] | [-h]\n");
            return 0;
        }
        if (std.mem.eql(u8, first, "-c")) {
            // a command line, as typed; several arguments are joined
            var cmd = common.List(u8){};
            for (args[2..], 0..) |rest, j| {
                if (j > 0) cmd.append(' ');
                cmd.appendSlice(rest);
            }
            return exitCode(oneShot(cmd.slice()));
        }
        if (first.len > 0 and first[0] != '-') {
            // one argument is a whole command line (same as -c)
            if (args.len == 2) return exitCode(oneShot(first));
            // several are a command and its arguments, already split by
            // whoever started us: quote them so the parser sees the same words
            var cmd = common.List(u8){};
            for (args[1..], 0..) |rest, j| {
                if (j > 0) cmd.append(' ');
                appendQuoted(&cmd, rest);
            }
            return exitCode(oneShot(cmd.slice()));
        }
    }

    return exitCode(runInteractive());
}

// one word for parseLine: single quotes keep spaces, operators and double
// quotes literal, and a single quote itself goes in double quotes (%NAME% is
// still expanded, as it is everywhere)
fn appendQuoted(out: *common.List(u8), arg: []const u8) void {
    if (arg.len != 0 and std.mem.indexOfAny(u8, arg, " \t\r\n|<>'\"") == null) {
        out.appendSlice(arg);
        return;
    }
    out.append('\'');
    for (arg) |c| {
        if (c == '\'') {
            out.appendSlice("'\"'\"'");
        } else {
            out.append(c);
        }
    }
    out.append('\'');
}

fn runInteractive() i32 {
    const rx = replxx.replxx_init();
    defer replxx.replxx_end(rx);

    const historyPath = common.dupZ(common.historyFile());
    _ = replxx.replxx_history_load(rx, historyPath.ptr);
    replxx.replxx_set_max_history_size(rx, 5000);
    replxx.replxx_set_completion_callback(rx, completer.completionCb, null);
    replxx.replxx_set_highlighter_callback(rx, highlight, null);
    replxx.replxx_set_word_break_characters(rx, " \t|<>'\"");

    var arena = std.heap.ArenaAllocator.init(common.a);
    var consecutiveNulls: usize = 0;
    while (true) {
        _ = arena.reset(.retain_capacity);
        const prompt = prompt_mod.makePrompt(arena.allocator());
        const raw = replxx.replxx_input(rx, prompt.ptr) orelse {
            Sink.stdOut().write("\n");
            consecutiveNulls += 1;
            if (consecutiveNulls >= 2) break; // Ctrl-C / Ctrl-D twice in a row -> leave
            continue;
        };
        consecutiveNulls = 0;
        const line = common.trim(std.mem.span(raw));
        if (line.len == 0) continue;
        const lineZ = common.dupZ(line);
        replxx.replxx_history_add(rx, lineZ.ptr);
        common.a.free(lineZ); // replxx copies into its own history

        var exitRequested = false;
        _ = runCommandLine(line, &exitRequested);
        if (exitRequested) break;
    }
    _ = replxx.replxx_history_save(rx, common.dupZ(common.historyFile()).ptr);
    return 0;
}
