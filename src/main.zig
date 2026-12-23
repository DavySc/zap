// zap-zig — a small custom shell: entry point, REPL loop
const std = @import("std");
const win = @import("win.zig");
const common = @import("common.zig");
const replxx = @import("replxx.zig");
const prompt_mod = @import("prompt.zig");
const exec = @import("exec.zig");
const completer = @import("completer.zig");
const highlight = @import("highlight.zig");
const lineedit = @import("lineedit.zig");
const syntax = @import("syntax.zig");
const history = @import("history.zig");

const Sink = common.Sink;

// returns exit code; sets exitRequested when the user asked to leave
fn runCommandLine(line: []const u8, exitRequested: *bool) i32 {
    const list = exec.parseList(line);
    if (!list.ok) {
        Sink.fromHandle(win.stdHandle(win.STD_ERROR_HANDLE)).print("zap: {s}\n", .{list.err});
        return 2;
    }
    var rc: i32 = 0;
    win.forgetInterrupt();
    for (list.items.slice()) |*item| {
        if (!runsAfter(item.join, rc)) continue;
        if (exitRequest(&item.pipeline)) |code| {
            exitRequested.* = true;
            return code;
        }
        rc = exec.runStages(&item.pipeline, Sink.stdOut());
        // Ctrl-C is meant for the whole line, not just the command it hit
        if (win.wasInterrupted() or rc == endedByCtrlC) break;
    }
    return rc;
}

const endedByCtrlC: i32 = @bitCast(@as(u32, 0xC000013A)); // STATUS_CONTROL_C_EXIT

// Does the next command of a list run, when the last one that ran gave `rc`?
fn runsAfter(join: exec.Join, rc: i32) bool {
    return switch (join) {
        .always => true,
        .ifOk => rc == 0,
        .ifFailed => rc != 0,
    };
}

// `exit [code]` alone on its line leaves the shell: the code to leave with
// (0 when it is missing or not a number), or null for any other line
fn exitRequest(pr: *const exec.ParseResult) ?i32 {
    if (pr.stages.len != 1) return null;
    const argv = pr.stages.slice()[0].argv.slice();
    if (!common.ciEql(argv[0], "exit")) return null;
    if (argv.len > 1) return std.fmt.parseInt(i32, argv[1], 10) catch 0;
    return 0;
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

const Startup = union(enum) {
    version,
    help,
    line: []const u8, // run this command line and leave
    interactive,
};

// What the arguments (the first is the exe path) ask for.
// Options count only as the first argument: anything later belongs to
// the command being run (`zap git --version` asks git, not zap).
fn startupAction(args: []const []const u8) Startup {
    if (args.len < 2) return .interactive;
    const first = args[1];
    if (std.mem.eql(u8, first, "-v") or std.mem.eql(u8, first, "--version")) return .version;
    if (std.mem.eql(u8, first, "-h") or std.mem.eql(u8, first, "--help")) return .help;
    if (std.mem.eql(u8, first, "-c")) {
        // a command line, as typed; several arguments are joined
        var cmd = common.List(u8){};
        for (args[2..], 0..) |rest, j| {
            if (j > 0) cmd.append(' ');
            cmd.appendSlice(rest);
        }
        return .{ .line = cmd.slice() };
    }
    if (first.len > 0 and first[0] != '-') {
        // one argument is a whole command line (same as -c)
        if (args.len == 2) return .{ .line = first };
        // several are a command and its arguments, already split by
        // whoever started us: quote them so the parser sees the same words
        var cmd = common.List(u8){};
        for (args[1..], 0..) |rest, j| {
            if (j > 0) cmd.append(' ');
            appendQuoted(&cmd, rest);
        }
        return .{ .line = cmd.slice() };
    }
    return .interactive;
}

pub fn main() u8 {
    win.enableVt();
    // Ctrl-C while a child runs should kill the child, not this shell
    win.ignoreCtrlC();

    const args = collectArgs() catch return 1;

    switch (startupAction(args)) {
        .version => {
            Sink.stdOut().write("zap 1.0 (zig)\n");
            return 0;
        },
        .help => {
            Sink.stdOut().write("usage: zap [-c \"command\"] | [-v] | [-h]\n");
            return 0;
        },
        .line => |cmd| return exitCode(oneShot(cmd)),
        .interactive => {},
    }

    return exitCode(runInteractive());
}

// one word for parseLine: single quotes keep spaces, operators and double
// quotes literal, and a single quote itself goes in double quotes (%NAME% is
// still expanded, as it is everywhere)
fn appendQuoted(out: *common.List(u8), arg: []const u8) void {
    if (arg.len != 0 and std.mem.indexOfAny(u8, arg, " \t\r\n|<>'\"") == null and !hasOperator(arg)) {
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

// a word with && in it, or a ; or & where one would split the line
fn hasOperator(arg: []const u8) bool {
    for (0..arg.len) |i| {
        if (syntax.operatorAt(arg, i, i == 0) != null) return true;
    }
    return false;
}

fn runInteractive() i32 {
    exec.indexPath(); // on a thread: ready by the time a key is pressed
    const rx = replxx.replxx_init();
    defer replxx.replxx_end(rx);

    history.tidy();
    // the size first: loading keeps no more than what is set by then
    replxx.replxx_set_max_history_size(rx, history.maxEntries);
    const historyPath = common.dupZ(common.historyFile());
    _ = replxx.replxx_history_load(rx, historyPath.ptr);
    replxx.replxx_set_completion_callback(rx, completer.completionCb, null);
    replxx.replxx_set_highlighter_callback(rx, highlight.callback, null);
    replxx.replxx_set_word_break_characters(rx, " \t|<>'\"");
    lineedit.setup(rx);

    var arena = std.heap.ArenaAllocator.init(common.a);
    var endsInARow: usize = 0;
    while (true) {
        _ = arena.reset(.retain_capacity);
        lineedit.beforePrompt();
        const prompt = prompt_mod.makePrompt(arena.allocator());
        const raw = replxx.replxx_input(rx, prompt.ptr) orelse {
            Sink.stdOut().write("\n");
            // Ctrl-C only drops the line: it is also how a program is stopped,
            // and one press too many must not take the shell along
            endsInARow = if (replxx.lineAborted()) 0 else endsInARow + 1;
            if (endsInARow >= 2) break; // Ctrl-D twice in a row, or no more input
            continue;
        };
        endsInARow = 0;
        const line = common.trim(std.mem.span(raw));
        if (line.len == 0) continue;
        const lineZ = common.dupZ(line);
        replxx.replxx_history_add(rx, lineZ.ptr);
        lineedit.entered(line);
        history.add(line); // now: a closed window gives no chance to do it later
        common.a.free(lineZ); // replxx copies into its own history

        var exitRequested = false;
        _ = runCommandLine(line, &exitRequested);
        if (exitRequested) break;
    }
    return 0;
}

// --- tests -------------------------------------------------------------------

const testing = std.testing;
const testing_helpers = @import("testing/testing.zig");

// --- exitRequest

fn expectExit(line: []const u8, want: ?i32) !void {
    const pr = exec.parseLine(line);
    try testing.expect(pr.ok);
    try testing.expectEqual(want, exitRequest(&pr));
}

test "exitRequest: exit alone leaves with 0, exit N with N" {
    try expectExit("exit", 0);
    try expectExit("  exit  ", 0);
    try expectExit("exit 0", 0);
    try expectExit("exit 3", 3);
    try expectExit("exit 255", 255);
    try expectExit("exit 256", 256); // cut to a byte later, by exitCode
    try expectExit("exit -1", -1);
    try expectExit("exit +7", 7);
    try expectExit("exit 2147483647", 2147483647);
}

test "exitRequest: the name is matched in any case, quoted or not" {
    try expectExit("EXIT 3", 3);
    try expectExit("Exit", 0);
    try expectExit("'exit' \"4\"", 4);
}

test "exitRequest: a code that is not a number is 0" {
    try expectExit("exit abc", 0);
    try expectExit("exit 3x", 0);
    try expectExit("exit 0x10", 0);
    try expectExit("exit 1.5", 0);
    try expectExit("exit ''", 0);
    try expectExit("exit 2147483648", 0); // does not fit
    try expectExit("exit 99999999999999999999", 0);
}

test "exitRequest: only the first argument is the code" {
    try expectExit("exit 3 4", 3);
    try expectExit("exit abc 4", 0);
    // a redirection does not make it another command
    try expectExit("exit 5 > zap-test-never-opened.txt", 5);
}

test "exitRequest: any other line is not a request to leave" {
    try expectExit("", null);
    try expectExit("   ", null);
    try expectExit("echo exit", null);
    try expectExit("exitx", null);
    try expectExit("exit.exe", null);
    try expectExit("ex it", null);
    // in a pipeline exit is just a command name
    try expectExit("exit | echo hi", null);
    try expectExit("echo hi | exit", null);
    try expectExit("exit 3 | exit 4", null);
}

// --- runCommandLine
//
// Windows only, all of it: the function reaches runStages, and with it every
// process and pipe call. exitRequest above is its host-independent part.

test "runCommandLine: exit sets the flag and returns the code without running anything" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    var asked = false;
    try testing.expectEqual(@as(i32, 0), runCommandLine("exit", &asked));
    try testing.expect(asked);
    asked = false;
    try testing.expectEqual(@as(i32, 3), runCommandLine("exit 3", &asked));
    try testing.expect(asked);
    asked = false;
    try testing.expectEqual(@as(i32, 0), runCommandLine("exit abc", &asked));
    try testing.expect(asked);
    asked = false;
    try testing.expectEqual(@as(i32, -2), runCommandLine("EXIT -2", &asked));
    try testing.expect(asked);
}

test "runCommandLine: an empty line is 0 and does not ask to leave" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    var asked = false;
    try testing.expectEqual(@as(i32, 0), runCommandLine("", &asked));
    try testing.expectEqual(@as(i32, 0), runCommandLine("  \t ", &asked));
    try testing.expect(!asked);
}

test "runCommandLine: a line that does not parse is 2, even when it starts with exit" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    var asked = false;
    try testing.expectEqual(@as(i32, 2), runCommandLine("echo \"oops", &asked));
    try testing.expectEqual(@as(i32, 2), runCommandLine("| echo hi", &asked));
    try testing.expectEqual(@as(i32, 2), runCommandLine("echo hi >", &asked));
    try testing.expectEqual(@as(i32, 2), runCommandLine("exit 'oops", &asked));
    try testing.expectEqual(@as(i32, 2), runCommandLine("exit 3 |", &asked));
    try testing.expect(!asked);
}

test "runCommandLine: other lines run and never ask to leave" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    // nothing here may print: the output would go to the test runner's stdout
    var asked = false;
    try testing.expectEqual(@as(i32, 127), runCommandLine("zap-test-no-such-command", &asked));
    try testing.expectEqual(@as(i32, 4), runCommandLine("\"%ComSpec%\" /c exit 4", &asked));
    try testing.expect(!asked);
    // oneShot is the same without the flag
    try testing.expectEqual(@as(i32, 9), oneShot("exit 9"));
    try testing.expectEqual(@as(i32, 2), oneShot("exit \"9"));
    try testing.expectEqual(@as(i32, 4), oneShot("\"%ComSpec%\" /c exit 4"));
}

test "runCommandLine: && || and ; decide what runs" {
    if (!testing_helpers.onWindows) return error.SkipZigTest;
    const cases = .{
        .{ "exit 3", 3 },                                      .{ "\"%ComSpec%\" /c exit 0 && exit 5", 5 },
        .{ "\"%ComSpec%\" /c exit 4 && exit 5", 4 },           .{ "\"%ComSpec%\" /c exit 4 || exit 5", 5 },
        .{ "\"%ComSpec%\" /c exit 0 || exit 5", 0 },           .{ "\"%ComSpec%\" /c exit 4 ; exit 6", 6 },
        .{ "\"%ComSpec%\" /c exit 4 && exit 5 || exit 7", 7 }, .{ "\"%ComSpec%\" /c exit 4 && exit 5 ; exit 8", 8 },
    };
    inline for (cases) |c| {
        var asked = false;
        try testing.expectEqual(@as(i32, c[1]), runCommandLine(c[0], &asked));
    }
}

test "runsAfter" {
    try testing.expect(runsAfter(.always, 1) and runsAfter(.always, 0));
    try testing.expect(runsAfter(.ifOk, 0) and !runsAfter(.ifOk, 1));
    try testing.expect(!runsAfter(.ifFailed, 0) and runsAfter(.ifFailed, -1));
}

// --- exitCode

test "exitCode: the low byte of the code" {
    try testing.expectEqual(@as(u8, 0), exitCode(0));
    try testing.expectEqual(@as(u8, 1), exitCode(1));
    try testing.expectEqual(@as(u8, 127), exitCode(127));
    try testing.expectEqual(@as(u8, 255), exitCode(255));
    try testing.expectEqual(@as(u8, 0), exitCode(256));
    try testing.expectEqual(@as(u8, 1), exitCode(257));
    try testing.expectEqual(@as(u8, 0x34), exitCode(0x1234));
}

test "exitCode: negative codes wrap like the unsigned value they are on Windows" {
    try testing.expectEqual(@as(u8, 255), exitCode(-1));
    try testing.expectEqual(@as(u8, 254), exitCode(-2));
    try testing.expectEqual(@as(u8, 0), exitCode(-256));
    try testing.expectEqual(@as(u8, 0x3A), exitCode(@bitCast(@as(u32, 0xC000013A)))); // killed by Ctrl-C
    try testing.expectEqual(@as(u8, 255), exitCode(std.math.maxInt(i32)));
    try testing.expectEqual(@as(u8, 0), exitCode(std.math.minInt(i32)));
}

// --- appendQuoted

fn quoteOne(arg: []const u8) []u8 {
    var out = common.List(u8){};
    appendQuoted(&out, arg);
    return out.slice();
}

// the text appendQuoted writes, and that parseLine reads it back as `arg`
fn expectQuoted(arg: []const u8, want: []const u8) !void {
    const q = quoteOne(arg);
    try testing.expectEqualStrings(want, q);
    const pr = exec.parseLine(q);
    try testing.expect(pr.ok);
    try testing.expectEqual(@as(usize, 1), pr.stages.len);
    const stage = pr.stages.slice()[0];
    try testing.expectEqual(@as(usize, 1), stage.argv.len);
    try testing.expectEqualStrings(arg, stage.argv.slice()[0]);
    try testing.expectEqualStrings("", stage.inFile);
    try testing.expectEqualStrings("", stage.outFile());
}

test "appendQuoted: a plain word is written as it is" {
    try expectQuoted("echo", "echo");
    try expectQuoted("--flag=value", "--flag=value");
    try expectQuoted("a&b;c(d)^e", "a&b;c(d)^e");
    try expectQuoted("caf\xc3\xa9", "caf\xc3\xa9");
    try expectQuoted("100%", "100%");
}

test "appendQuoted: backslashes need no quotes, a trailing one included" {
    try expectQuoted("C:\\dir\\file.txt", "C:\\dir\\file.txt");
    try expectQuoted("C:\\dir\\", "C:\\dir\\");
    try expectQuoted("\\", "\\");
    try expectQuoted("C:\\Program Files\\", "'C:\\Program Files\\'");
}

test "appendQuoted: an empty argument stays an argument" {
    try expectQuoted("", "''");
}

test "appendQuoted: blanks are kept inside single quotes" {
    try expectQuoted("a b", "'a b'");
    try expectQuoted(" ", "' '");
    try expectQuoted("  two  spaces  ", "'  two  spaces  '");
    try expectQuoted("a\tb", "'a\tb'");
    try expectQuoted("line1\nline2", "'line1\nline2'");
    try expectQuoted("a\rb", "'a\rb'");
    try expectQuoted("a\r\nb", "'a\r\nb'");
}

test "appendQuoted: operators are text inside single quotes" {
    try expectQuoted("|", "'|'");
    try expectQuoted("<", "'<'");
    try expectQuoted(">", "'>'");
    try expectQuoted(">>", "'>>'");
    try expectQuoted("a|b", "'a|b'");
    try expectQuoted("2>&1", "'2>&1'");
    try expectQuoted("x<y>z", "'x<y>z'");
}

test "appendQuoted: a word that would split the line is quoted" {
    try expectQuoted("&&", "'&&'");
    try expectQuoted("a||b", "'a||b'");
    try expectQuoted("&", "'&'");
    try expectQuoted(";", "';'");
    try expectQuoted("a;", "'a;'");
    try expectQuoted("A;B", "A;B");
}

test "appendQuoted: double quotes are text inside single quotes" {
    try expectQuoted("\"", "'\"'");
    try expectQuoted("say \"hi\"", "'say \"hi\"'");
    try expectQuoted("\"quoted\"", "'\"quoted\"'");
    try expectQuoted("a\\\"b", "'a\\\"b'");
    try expectQuoted("{\"k\":\"v\"}", "'{\"k\":\"v\"}'");
}

test "appendQuoted: a single quote goes in double quotes of its own" {
    try expectQuoted("'", "''\"'\"''");
    try expectQuoted("it's", "'it'\"'\"'s'");
    try expectQuoted("''", "''\"'\"''\"'\"''");
    try expectQuoted("'a b'", "''\"'\"'a b'\"'\"''");
    try expectQuoted("it's \"both\" | here", "'it'\"'\"'s \"both\" | here'");
}

test "appendQuoted: several words appended to one line stay apart" {
    var out = common.List(u8){};
    const args = [_][]const u8{ "echo", "a b", "", "it's", "x|y", "C:\\dir\\" };
    for (args, 0..) |arg, i| {
        if (i > 0) out.append(' ');
        appendQuoted(&out, arg);
    }
    try testing.expectEqualStrings("echo 'a b' '' 'it'\"'\"'s' 'x|y' C:\\dir\\", out.slice());
    const pr = exec.parseLine(out.slice());
    try testing.expect(pr.ok);
    try testing.expectEqual(@as(usize, 1), pr.stages.len);
    const argv = pr.stages.slice()[0].argv.slice();
    try testing.expectEqual(args.len, argv.len);
    for (args, argv) |want, got| try testing.expectEqualStrings(want, got);
}

test "appendQuoted: %NAME% is still expanded, quoted or not" {
    try testing.expect(win.setEnv("ZAP_TEST_MAIN", "value", common.a));
    defer _ = win.setEnv("ZAP_TEST_MAIN", null, common.a);

    try testing.expectEqualStrings("%ZAP_TEST_MAIN%", quoteOne("%ZAP_TEST_MAIN%"));
    try testing.expectEqualStrings("'a %ZAP_TEST_MAIN%'", quoteOne("a %ZAP_TEST_MAIN%"));
    var pr = exec.parseLine(quoteOne("%ZAP_TEST_MAIN%"));
    try testing.expectEqualStrings("value", pr.stages.slice()[0].argv.slice()[0]);
    pr = exec.parseLine(quoteOne("a %ZAP_TEST_MAIN%"));
    try testing.expectEqualStrings("a value", pr.stages.slice()[0].argv.slice()[0]);
    // a name that is not set comes back as written
    try expectQuoted("%ZAP_TEST_MAIN_UNSET%", "%ZAP_TEST_MAIN_UNSET%");
    try expectQuoted("a %ZAP_TEST_MAIN_UNSET%", "'a %ZAP_TEST_MAIN_UNSET%'");
}

// --- startupAction

fn expectLine(args: []const []const u8, want: []const u8) !void {
    switch (startupAction(args)) {
        .line => |got| try testing.expectEqualStrings(want, got),
        else => return error.TestExpectedALine,
    }
}

fn expectAction(args: []const []const u8, want: std.meta.Tag(Startup)) !void {
    try testing.expectEqual(want, std.meta.activeTag(startupAction(args)));
}

test "startupAction: no arguments start the interactive shell" {
    try expectAction(&.{"zap.exe"}, .interactive);
    try expectAction(&.{}, .interactive);
}

test "startupAction: -v and --version as the first argument" {
    try expectAction(&.{ "zap", "-v" }, .version);
    try expectAction(&.{ "zap", "--version" }, .version);
    // whatever follows is ignored
    try expectAction(&.{ "zap", "-v", "-h" }, .version);
    try expectAction(&.{ "zap", "--version", "echo", "hi" }, .version);
}

test "startupAction: -h and --help as the first argument" {
    try expectAction(&.{ "zap", "-h" }, .help);
    try expectAction(&.{ "zap", "--help" }, .help);
    try expectAction(&.{ "zap", "-h", "-v" }, .help);
    try expectAction(&.{ "zap", "--help", "-c", "echo hi" }, .help);
}

test "startupAction: -c runs what follows as a command line" {
    try expectLine(&.{ "zap", "-c", "echo hi" }, "echo hi");
    try expectLine(&.{ "zap", "-c", "echo hi | findstr h > out.txt" }, "echo hi | findstr h > out.txt");
    // nothing after -c is an empty line, which does nothing
    try expectLine(&.{ "zap", "-c" }, "");
    try expectLine(&.{ "zap", "-c", "" }, "");
}

test "startupAction: several arguments after -c are joined with spaces, not quoted" {
    try expectLine(&.{ "zap", "-c", "echo", "hi" }, "echo hi");
    try expectLine(&.{ "zap", "-c", "echo", "a b", "|", "findstr", "a" }, "echo a b | findstr a");
    try expectLine(&.{ "zap", "-c", "echo", "", "x" }, "echo  x");
    // options after -c belong to the command
    try expectLine(&.{ "zap", "-c", "-v" }, "-v");
    try expectLine(&.{ "zap", "-c", "git", "--version" }, "git --version");
}

test "startupAction: one other argument is a whole command line" {
    try expectLine(&.{ "zap", "echo hi" }, "echo hi");
    try expectLine(&.{ "zap", "ls" }, "ls");
    try expectLine(&.{ "zap", "echo \"a b\" | findstr a" }, "echo \"a b\" | findstr a");
    try expectLine(&.{ "zap", "exit 3" }, "exit 3");
}

test "startupAction: several other arguments are a command and its arguments, quoted again" {
    try expectLine(&.{ "zap", "echo", "hi" }, "echo hi");
    try expectLine(&.{ "zap", "echo", "a b", "c" }, "echo 'a b' c");
    try expectLine(&.{ "zap", "echo", "it's", "" }, "echo 'it'\"'\"'s' ''");
    try expectLine(&.{ "zap", "echo", "a|b", ">", "say \"hi\"" }, "echo 'a|b' '>' 'say \"hi\"'");
    try expectLine(&.{ "zap", "C:\\Program Files\\tool.exe", "C:\\dir\\" }, "'C:\\Program Files\\tool.exe' C:\\dir\\");
}

test "startupAction: an option after the command belongs to the command" {
    try expectLine(&.{ "zap", "git", "--version" }, "git --version");
    try expectLine(&.{ "zap", "echo", "-c", "x" }, "echo -c x");
    try expectLine(&.{ "zap", "tool", "-h" }, "tool -h");
    try expectLine(&.{ "zap", "tool", "-v", "--help" }, "tool -v --help");
}

test "startupAction: the words a caller split come back as the same words" {
    const args = [_][]const u8{ "zap", "echo", "a b", "", "it's", "x|y", "\"q\"", "-v" };
    const line = switch (startupAction(&args)) {
        .line => |l| l,
        else => return error.TestExpectedALine,
    };
    const pr = exec.parseLine(line);
    try testing.expect(pr.ok);
    try testing.expectEqual(@as(usize, 1), pr.stages.len);
    const argv = pr.stages.slice()[0].argv.slice();
    try testing.expectEqual(args.len - 1, argv.len);
    for (args[1..], argv) |want, got| try testing.expectEqualStrings(want, got);
}

test "startupAction: an unknown leading option, or an empty first argument, starts the interactive shell" {
    try expectAction(&.{ "zap", "-x" }, .interactive);
    try expectAction(&.{ "zap", "--nope" }, .interactive);
    try expectAction(&.{ "zap", "-" }, .interactive);
    try expectAction(&.{ "zap", "-x", "echo", "hi" }, .interactive);
    try expectAction(&.{ "zap", "-x", "-v" }, .interactive);
    try expectAction(&.{ "zap", "" }, .interactive);
    try expectAction(&.{ "zap", "", "echo" }, .interactive);
    // options are matched exactly
    try expectAction(&.{ "zap", "-V" }, .interactive);
    try expectAction(&.{ "zap", "-C", "echo hi" }, .interactive);
    try expectAction(&.{ "zap", "-vv" }, .interactive);
    try expectAction(&.{ "zap", "--versions" }, .interactive);
    try expectAction(&.{ "zap", "-help" }, .interactive);
}
