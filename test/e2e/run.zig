// zap e2e — the end-to-end tests: `zig build e2e` (Windows only)
//
// Each case starts the real zap.exe and checks what a user would see: what it
// printed, its exit code, the files it left. Cases are grouped by feature, and
// a case that pins a bug that was once fixed says so in its name.
//
// To add a case: s.begin("what should be true"), run zap through z.line(...)
// or z.session(...), then check with s.eq / s.has / s.code. A failing check
// prints what was wanted and what came out; the run carries on with the next.
const std = @import("std");
const h = @import("harness.zig");

extern "kernel32" fn GetCommandLineW() callconv(.winapi) [*:0]const u16;
extern "shell32" fn CommandLineToArgvW(line: [*:0]const u16, count: *i32) callconv(.winapi) ?[*][*:0]u16;

fn argument(i: usize) []u8 {
    var count: i32 = 0;
    const argv = CommandLineToArgvW(GetCommandLineW(), &count) orelse @panic("no arguments");
    if (i >= count) {
        h.print("usage: e2e <zap.exe> <probe.exe>\n", .{});
        std.process.exit(2);
    }
    return std.unicode.utf16LeToUtf8Alloc(h.a, std.mem.span(argv[i])) catch unreachable;
}

pub fn main() void {
    const zapExe = argument(1);
    const probeExe = argument(2);

    // a world of our own: nothing here touches the user's history, z
    // database or PATH
    const root = h.fmt("{s}\\zap-e2e-{d}", .{ h.getEnv("TEMP"), h.pid() });
    const bin = h.fmt("{s}\\bin", .{root});
    const work = h.fmt("{s}\\work", .{root});
    const scratch = h.fmt("{s}\\scratch", .{root});
    const appdata = h.fmt("{s}\\appdata", .{root});
    const zdb = h.fmt("{s}\\zap\\dirs.db", .{appdata});
    for ([_][]const u8{ root, bin, work, scratch, appdata }) |d| h.makeDir(d);
    for ([_][]const u8{ "alpha", "beta", "gamma", "doomed", "onlyb", "lsdir", "lsdir\\sub", "here", "there" }) |d| {
        h.makeDir(h.fmt("{s}\\{s}", .{ work, d }));
    }
    h.writeFile(h.fmt("{s}\\lsdir\\b.txt", .{work}), "b");
    h.writeFile(h.fmt("{s}\\lsdir\\A.txt", .{work}), "a");
    h.writeFile(h.fmt("{s}\\lsdir\\.hidden", .{work}), "h");
    h.writeFile(h.fmt("{s}\\there\\tool.cmd", .{work}), "@echo tool-ran\r\n");
    h.writeFile(h.fmt("{s}\\local.cmd", .{work}), "@echo local-ran\r\n");

    h.copyFile(probeExe, h.fmt("{s}\\probe.exe", .{bin}));
    // a batch file in front of probe, the shape of npm.cmd or code.cmd
    h.writeFile(h.fmt("{s}\\argdump.cmd", .{bin}), "@\"%~dp0probe.exe\" args %*\r\n");
    h.writeFile(h.fmt("{s}\\exitwith.cmd", .{bin}), "@exit /b %1\r\n");
    h.writeFile(h.fmt("{s}\\dual.cmd", .{bin}), "@echo dual-cmd\r\n");
    h.writeFile(h.fmt("{s}\\dual", .{bin}), "#!/bin/sh\necho dual-sh\n");

    h.setEnv("LOCALAPPDATA", appdata);
    h.setEnv("PATH", h.fmt("{s};{s}\\System32", .{ bin, h.getEnv("SystemRoot") }));
    h.setEnv("ZAPE2E", "expanded");
    h.setEnv("ZAP_PCT", "%ZAPE2E%");

    var z = h.Zap{ .exe = zapExe, .cwd = work, .scratch = scratch };
    var direct = h.Zap{ .exe = probeExe, .cwd = work, .scratch = scratch };
    var s = h.Suite{};

    // --- starting zap ---------------------------------------------------------

    s.begin("-c runs a command line and prints its output");
    s.prints(&z, "echo hello world", "hello world\n");

    s.begin("-v prints the version");
    {
        const r = z.start(&.{"-v"}, null).wait(h.defaultTimeoutMs);
        s.code(0, r);
        s.eq("stdout", "zap 1.0 (zig)\n", r.out);
    }

    s.begin("a single argument is a whole command line");
    {
        const r = z.start(&.{"echo one two"}, null).wait(h.defaultTimeoutMs);
        s.code(0, r);
        s.eq("stdout", "one two\n", r.out);
    }

    s.begin("several arguments are a command and its arguments, boundaries kept");
    {
        const r = z.start(&.{ "probe", "args", "a b", "c|d", "it's", "" }, null).wait(h.defaultTimeoutMs);
        s.code(0, r);
        s.eq("stdout", "[a b]\n[c|d]\n[it's]\n[]\n", r.out);
    }

    s.begin("options after the command belong to the command (was: zap swallowed -v, -c)");
    {
        const r = z.start(&.{ "probe", "args", "--version", "-c", "-h" }, null).wait(h.defaultTimeoutMs);
        s.code(0, r);
        s.eq("stdout", "[--version]\n[-c]\n[-h]\n", r.out);
    }

    // --- exit codes -----------------------------------------------------------

    s.begin("the exit code is the command's");
    s.code(5, z.line("probe exit 5"));

    s.begin("exit N leaves with N");
    s.code(3, z.line("exit 3"));

    s.begin("an unknown command is 127 and says so");
    {
        const r = z.line("nosuchcmd");
        s.code(127, r);
        s.has("stderr", "command not found: nosuchcmd", r.err);
    }

    s.begin("a line that does not parse is 2");
    {
        const r = z.line("echo \"abc");
        s.code(2, r);
        s.has("stderr", "unmatched quote", r.err);
    }

    // --- words and quotes -------------------------------------------------------

    s.begin("quotes group words and are removed");
    s.prints(&z, "probe args \"a b\" 'c d' e", "[a b]\n[c d]\n[e]\n");

    s.begin("a quoted path may end in a backslash (was: unmatched quote)");
    s.prints(&z, "probe args \"C:\\Program Files\\\" next", "[C:\\Program Files\\]\n[next]\n");

    s.begin("an escaped quote inside double quotes stays in the word");
    s.prints(&z, "probe args \"say \\\"hi\\\" twice\"", "[say \"hi\" twice]\n");

    s.begin("%NAME% expands from the environment, unknown names stay");
    s.prints(&z, "echo %ZAPE2E% %zape2e% %NOPE%", "expanded expanded %NOPE%\n");

    // --- commands that go through cmd.exe ------------------------------------------

    s.begin("a .cmd on PATH runs and gets its arguments");
    s.prints(&z, "argdump one two", "[one]\n[two]\n");

    s.begin("cmd operators in an argument reach a .cmd as text (was: split, or run as a command)");
    s.prints(&z, "argdump 'a&b' 'c d' 'x|y' 'p^q' '(r)' 'lt<gt>'", "[a&b]\n[c d]\n[x|y]\n[p^q]\n[(r)]\n[lt<gt>]\n");

    s.begin("an & in an argument does not run a second command");
    {
        const r = z.line("argdump 'x&probe exit 7'");
        s.code(0, r);
        s.eq("stdout", "[x&probe exit 7]\n", r.out);
    }

    s.begin("a quote in an argument reaches a .cmd");
    s.prints(&z, "argdump 'q\"r'", "[q\"r]\n");

    s.begin("a trailing backslash reaches a .cmd");
    s.prints(&z, "argdump 'C:\\some dir\\' after", "[C:\\some dir\\]\n[after]\n");

    s.begin("cmd does not expand %NAME% a second time");
    s.prints(&z, "argdump %ZAP_PCT%", "[%ZAPE2E%]\n");

    s.begin("the exit code of a .cmd comes back");
    s.code(6, z.line("exitwith 6"));

    // --- finding commands ---------------------------------------------------------

    s.begin("a .cmd wins over an extensionless file of the same name");
    s.prints(&z, "dual", "dual-cmd\n");

    s.begin("a name with a folder in it runs from that folder");
    s.prints(&z, ".\\local", "local-ran\n");

    s.begin("a command installed during a session is found (was: stayed 'not found')");
    {
        const r = z.session(&.{
            "newtool args one",
            h.fmt("cmd /c copy \"{s}\\probe.exe\" \"{s}\\newtool.exe\"", .{ bin, bin }),
            "newtool args two",
        });
        s.code(0, r);
        s.has("stderr", "command not found: newtool", r.err);
        s.has("stdout", "[two]\n", r.out);
        s.lacks("stdout", "[one]", r.out);
    }

    s.begin("a folder-relative command is looked up again after cd (was: cached miss)");
    {
        const r = z.session(&.{ "cd here", ".\\tool", "cd ..\\there", ".\\tool" });
        s.code(0, r);
        s.has("stderr", "command not found: .\\tool", r.err);
        s.has("stdout", "tool-ran\n", r.out);
    }

    // --- pipes ---------------------------------------------------------------------

    s.begin("a pipe carries output to the next command");
    {
        const r = z.line("probe spew 800 | probe cat");
        s.code(0, r);
        s.truth("all 800 bytes arrive", r.out.len == 800);
    }

    s.begin("three stages");
    {
        const r = z.line("probe spew 800 | probe cat | probe cat");
        s.code(0, r);
        s.truth("all 800 bytes arrive", r.out.len == 800);
    }

    s.begin("the exit code of a pipeline is its last command's");
    s.code(4, z.line("probe exit 3 | probe exit 4"));

    s.begin("a builtin can start a pipeline (was: command not found)");
    s.prints(&z, "echo piped | probe cat", "piped\n");

    s.begin("a builtin with a lot of output can start a pipeline");
    {
        const r = z.line("ls lsdir | probe cat");
        s.code(0, r);
        s.eq("stdout", "sub/\nA.txt\nb.txt\n", r.out);
    }

    s.begin("a builtin can end a pipeline");
    s.prints(&z, "probe spew 80 | echo done", "done\n");

    s.begin("a reader that leaves early does not hang the writer (was: hung forever)");
    {
        const r = z.line("probe spew 4000000 | probe first");
        s.code(0, r);
        s.eq("stdout", "got\n", r.out);
    }

    s.begin("a missing last command does not hang the writer");
    {
        const r = z.line("probe spew 4000000 | nosuchcmd");
        s.code(127, r);
    }

    // --- redirection ------------------------------------------------------------------

    s.begin("> writes a file, >> adds to it, < reads it");
    {
        const out = h.fmt("{s}\\out.txt", .{work});
        s.code(0, z.line("echo first > out.txt"));
        s.eq("after >", "first\n", h.readFile(out));
        s.code(0, z.line("echo second >> out.txt"));
        s.eq("after >>", "first\nsecond\n", h.readFile(out));
        s.prints(&z, "probe cat < out.txt", "first\nsecond\n");
        s.code(0, z.line("probe cat < out.txt > copy.txt"));
        s.eq("copy", "first\nsecond\n", h.readFile(h.fmt("{s}\\copy.txt", .{work})));
    }

    s.begin("a builtin's output can go to a file");
    {
        s.code(0, z.line("ls lsdir > listing.txt"));
        s.eq("listing", "sub/\nA.txt\nb.txt\n", h.readFile(h.fmt("{s}\\listing.txt", .{work})));
    }

    s.begin("a failed < leaves the > file alone and unlocked (was: emptied and locked)");
    {
        const keep = h.fmt("{s}\\keep.txt", .{work});
        h.writeFile(keep, "keep\n");
        const r = z.session(&.{ "probe cat < missing.txt > keep.txt", "echo again >> keep.txt" });
        s.has("stderr", "cannot open missing.txt", r.err);
        s.eq("keep.txt", "keep\nagain\n", h.readFile(keep));
    }

    s.begin("2> sends the errors to a file, 2>&1 where the output goes (was: a file named &1)");
    {
        const err = h.fmt("{s}\\err.txt", .{work});
        s.prints(&z, "probe both 2> err.txt", "out\n");
        s.eq("err.txt", "err\n", h.readFile(err));
        s.code(0, z.line("probe both > both.txt 2>&1"));
        s.eq("both.txt", "out\nerr\n", h.readFile(h.fmt("{s}\\both.txt", .{work})));
        s.prints(&z, "probe both 2>&1 | probe cat", "out\nerr\n");
        s.prints(&z, "probe both 2>nul", "out\n");
        s.prints(&z, "probe both 2>/dev/null", "out\n");
        const r = z.line("probe both 2>nul >&2");
        s.eq("both outputs thrown away", "", r.out);
        s.truth("no file named &1", !h.exists(h.fmt("{s}\\&1", .{work})));
    }

    s.begin("a > in the middle of a pipeline writes its file");
    {
        s.code(0, z.line("probe both > mid.txt | probe cat"));
        s.eq("mid.txt", "out\n", h.readFile(h.fmt("{s}\\mid.txt", .{work})));
        s.code(0, z.line("echo hi > midecho.txt | probe cat"));
        s.eq("midecho.txt", "hi\n", h.readFile(h.fmt("{s}\\midecho.txt", .{work})));
    }

    // --- lists -------------------------------------------------------------------------

    s.begin("&& runs the next command after a success (was: passed on as arguments)");
    {
        s.prints(&z, "cd there && .\\tool", "tool-ran\n");
        const r = z.line("probe exit 3 && echo no");
        s.code(3, r);
        s.eq("stdout", "", r.out);
        s.prints(&z, "cd nosuchfolder && echo no || echo yes", "cd: no such directory: nosuchfolder\nyes\n");
    }

    s.begin("; runs the next command either way");
    s.prints(&z, "probe exit 3 ; echo yes", "yes\n");

    s.begin("a list with an error in it runs nothing");
    {
        const r = z.line("echo no &&");
        s.code(2, r);
        s.eq("stdout", "", r.out);
    }

    s.begin("< on a builtin is refused");
    s.code(2, z.line("echo x < out.txt"));

    // --- ls ---------------------------------------------------------------------------

    s.begin("ls: folders first, then names without regard to case, dot files hidden");
    s.prints(&z, "ls lsdir", "sub/\nA.txt\nb.txt\n");

    s.begin("ls -a shows dot files");
    s.prints(&z, "ls -a lsdir", "sub/\n.hidden\nA.txt\nb.txt\n");

    s.begin("ls of something missing fails (was: echoed the name, exit 0)");
    {
        const r = z.line("ls nosuch");
        s.code(1, r);
        s.has("stdout", "no such file or directory: nosuch", r.out);
    }

    s.begin("ls with a wildcard lists the matches");
    s.prints(&z, "ls lsdir\\*.txt", "A.txt\nb.txt\n");

    s.begin("ls with a wildcard that matches nothing fails");
    s.code(1, z.line("ls lsdir\\*.zip"));

    // --- cd and z ------------------------------------------------------------------------

    s.begin("cd, pwd and cd -");
    {
        const r = z.session(&.{ "cd alpha", "pwd", "cd -", "pwd", "cd beta", "cd -", "cd -", "pwd" });
        s.code(0, r);
        s.has("stdout", h.fmt("{s}\\alpha\n{s}\n{s}\\beta\n", .{ work, work, work }), r.out);
    }

    s.begin("cd to a missing folder says so and stays put");
    {
        const r = z.session(&.{ "cd nosuch", "pwd" });
        s.has("stdout", "cd: no such directory: nosuch\n", r.out);
        s.has("stdout", h.fmt("{s}\n", .{work}), r.out);
    }

    s.begin("z jumps to a folder visited before, and cd - comes back");
    {
        const r = z.session(&.{ "cd alpha", "cd ..", "cd here", "z alp", "pwd", "cd -", "pwd" });
        s.code(0, r);
        s.has("stdout", h.fmt("{s}\\alpha\n{s}\\here\n", .{ work, work }), r.out);
    }

    s.begin("z with no match says so");
    {
        const r = z.session(&.{"z zzzzzz"});
        s.has("stdout", "z: no match: zzzzzz\n", r.out);
    }

    s.begin("the z database is a readable text file with what was visited");
    s.has("dirs.db", h.fmt("{s}\\alpha\n", .{work}), h.readFile(zdb));

    s.begin("z forgets a folder that was deleted (was: ranked higher each time)");
    {
        const r = z.session(&.{ "cd doomed", "cd ..", "cmd /c rmdir doomed", "z doomed", "z doomed" });
        s.has("stdout", "z: cannot enter: ", r.out);
        s.has("stdout", "z: no match: doomed\n", r.out);
        s.lacks("dirs.db", "doomed", h.readFile(zdb));
    }

    s.begin("two shells do not overwrite each other's z entries (was: last writer won)");
    {
        // A visits a folder, lingers, visits another; B visits one in between
        const running = z.startSession(&.{ "cd gamma", "probe sleep 3000", "cd beta" });
        h.sleep(1000);
        s.code(0, z.session(&.{"cd onlyb"}));
        s.code(0, running.wait(h.defaultTimeoutMs));
        const db = h.readFile(zdb);
        s.has("dirs.db", h.fmt("{s}\\gamma\n", .{work}), db);
        s.has("dirs.db", h.fmt("{s}\\onlyb\n", .{work}), db);
        s.truth("no temp file left behind", !h.exists(h.fmt("{s}.tmp", .{zdb})));
    }

    // --- sessions ---------------------------------------------------------------------------

    s.begin("a session's commands are saved to the history file");
    s.has("history.txt", "z alp", h.readFile(h.fmt("{s}\\zap\\history.txt", .{appdata})));

    // --- at a terminal (typed keys) ----------------------------------------------------

    s.begin("typed at a terminal: a line runs when Enter is pressed");
    {
        const t = h.typeAt(&z, &.{ "echo typed >> typed.txt", h.key.enter });
        s.truth("zap left when told to", !t.timedOut);
        s.truth(h.fmt("zap exits with 0 (got {d}); screen: {s}", .{ t.code, t.screen }), t.code == 0);
        s.eq("typed.txt", "typed\n", h.readFile(h.fmt("{s}\\typed.txt", .{work})));
    }

    s.begin("typed at a terminal: Tab completes a command name");
    {
        const t = h.typeAt(&z, &.{ "argd", h.key.tab, " completed > tab.txt", h.key.enter });
        s.truth("zap left when told to", !t.timedOut);
        s.eq("tab.txt", "[completed]\n", h.readFile(h.fmt("{s}\\tab.txt", .{work})));
    }

    s.begin("typed at a terminal: Tab completes a file name");
    {
        h.writeFile(h.fmt("{s}\\unique-name.txt", .{work}), "from the file\n");
        const t = h.typeAt(&z, &.{ "probe cat < uniq", h.key.tab, " > tabfile.txt", h.key.enter });
        s.truth("zap left when told to", !t.timedOut);
        s.eq("tabfile.txt", "from the file\n", h.readFile(h.fmt("{s}\\tabfile.txt", .{work})));
    }

    s.begin("typed at a terminal: Up brings back the last line");
    {
        const t = h.typeAt(&z, &.{ "echo again >> up.txt", h.key.enter, h.key.up, h.key.enter });
        s.truth("zap left when told to", !t.timedOut);
        s.eq("up.txt", "again\nagain\n", h.readFile(h.fmt("{s}\\up.txt", .{work})));
    }

    s.begin("typed at a terminal: Ctrl-C drops the line being typed and zap carries on");
    {
        const t = h.typeAt(&z, &.{ "echo dropped >> ctrlc.txt", h.key.ctrlC, "echo kept >> ctrlc.txt", h.key.enter });
        s.truth("zap left when told to", !t.timedOut);
        s.eq("ctrlc.txt", "kept\n", h.readFile(h.fmt("{s}\\ctrlc.txt", .{work})));
    }

    s.begin("typed at a terminal: Ctrl-C again and again does not close zap (was: closed on the second)");
    {
        const c = h.key.ctrlC;
        const t = h.typeAt(&z, &.{ "one", c, "two", c, c, c, "echo alive >> ctrlc2.txt", h.key.enter });
        s.truth("zap left when told to", !t.timedOut);
        s.eq("ctrlc2.txt", "alive\n", h.readFile(h.fmt("{s}\\ctrlc2.txt", .{work})));
    }

    s.begin("typed at a terminal: a line is in the history when the window is closed (was: lost)");
    {
        h.typeThenClose(&z, &.{ "echo closed-on > closed.txt", h.key.enter });
        s.has("history.txt", "\necho closed-on > closed.txt\n", h.readFile(h.fmt("{s}\\zap\\history.txt", .{appdata})));
    }

    s.begin("typed at a terminal: npm run takes a script from package.json (was: a file)");
    {
        h.writeFile(h.fmt("{s}\\bin\\npm.cmd", .{root}), "@echo npm-got %*\r\n");
        h.makeDir(h.fmt("{s}\\here\\dist", .{work}));
        h.writeFile(h.fmt("{s}\\here\\package.json", .{work}), "{\"scripts\":{\"deploy\":\"\",\"dev\":\"vite\"}}");
        // the suggestion first: later on the history has a line that fits
        var t = h.typeAt(&z, &.{ "cd here", h.key.enter, "npm run d", h.key.right, " > dev.txt", h.key.enter });
        s.truth("zap left when told to", !t.timedOut);
        s.eq("the suggestion", "npm-got run dev\n", h.readFile(h.fmt("{s}\\here\\dev.txt", .{work})));
        t = h.typeAt(&z, &.{ "cd here", h.key.enter, "npm run dep", h.key.tab, " > deploy.txt", h.key.enter });
        s.eq("Tab", "npm-got run deploy\n", h.readFile(h.fmt("{s}\\here\\deploy.txt", .{work})));
    }

    s.begin("typed at a terminal: the prompt shows the folder");
    {
        const t = h.typeAt(&z, &.{ "cd alpha", h.key.enter });
        s.has("screen", "alpha", t.screen);
    }

    // --- like fish: suggestions and abbreviations ---------------------------------------

    s.begin("typed at a terminal: a line from the history is suggested, and Right takes it");
    {
        const t = h.typeAt(&z, &.{ "echo suggested-one >> sug.txt", h.key.enter, "echo sugg", h.key.right, h.key.enter });
        s.truth("zap left when told to", !t.timedOut);
        s.eq("sug.txt", "suggested-one\nsuggested-one\n", h.readFile(h.fmt("{s}\\sug.txt", .{work})));
    }

    s.begin("typed at a terminal: the suggestion is drawn after what was typed");
    {
        // a new zap: the line can only come from the saved history
        const t = h.typeAt(&z, &.{ "echo sugg", h.key.ctrlC });
        s.has("screen", "suggested-one >> sug.txt", t.screen);
    }

    s.begin("typed at a terminal: Ctrl-F and End take the suggestion too");
    {
        const t = h.typeAt(&z, &.{ "echo sugg", h.key.ctrlF, h.key.enter, "echo sugg", h.key.end, h.key.enter });
        s.truth("zap left when told to", !t.timedOut);
        s.eq("sug.txt", "suggested-one\n" ++ "suggested-one\n" ++ "suggested-one\n" ++ "suggested-one\n", h.readFile(h.fmt("{s}\\sug.txt", .{work})));
    }

    s.begin("typed at a terminal: Enter runs what was typed, not the suggestion");
    {
        const t = h.typeAt(&z, &.{ "echo whole >> enter.txt", h.key.enter, "echo whole >> enter", h.key.enter });
        s.truth("zap left when told to", !t.timedOut);
        s.eq("enter.txt", "whole\n", h.readFile(h.fmt("{s}\\enter.txt", .{work})));
        s.eq("enter", "whole\n", h.readFile(h.fmt("{s}\\enter", .{work})));
    }

    s.begin("typed at a terminal: Alt-Right takes one word of the suggestion");
    {
        const t = h.typeAt(&z, &.{ "echo wordone wordtwo >> word.txt", h.key.enter, "echo wordo", h.key.altRight, " >> word2.txt", h.key.enter });
        s.truth("zap left when told to", !t.timedOut);
        s.eq("word2.txt", "wordone\n", h.readFile(h.fmt("{s}\\word2.txt", .{work})));
    }

    s.begin("typed at a terminal: with no history to go by, the one file that fits is suggested");
    {
        h.writeFile(h.fmt("{s}\\lonely-file.txt", .{work}), "from the lonely file\n");
        const t = h.typeAt(&z, &.{ "probe cat < lonel", h.key.right, " > fallback.txt", h.key.enter });
        s.truth("zap left when told to", !t.timedOut);
        s.eq("fallback.txt", "from the lonely file\n", h.readFile(h.fmt("{s}\\fallback.txt", .{work})));
    }

    s.begin("typed at a terminal: an abbreviation expands when Space is pressed");
    {
        const t = h.typeAt(&z, &.{ "abbr -a gsay echo abbreviated", h.key.enter, "gsay >> ab.txt", h.key.enter });
        s.truth("zap left when told to", !t.timedOut);
        s.eq("ab.txt", "abbreviated\n", h.readFile(h.fmt("{s}\\ab.txt", .{work})));
        s.has("the history holds the expanded line", "echo abbreviated >> ab.txt", h.readFile(h.fmt("{s}\\zap\\history.txt", .{appdata})));
    }

    s.begin("typed at a terminal: an abbreviation expands when Enter is pressed");
    {
        const t = h.typeAt(&z, &.{ "abbr -a zzmk 'echo entered >> abenter.txt'", h.key.enter, "zzmk", h.key.enter });
        s.truth("zap left when told to", !t.timedOut);
        s.eq("abenter.txt", "entered\n", h.readFile(h.fmt("{s}\\abenter.txt", .{work})));
    }

    s.begin("typed at a terminal: an abbreviation is left alone as an argument or in quotes");
    {
        // gsay was added by an earlier zap: abbreviations are kept in a file
        const t = h.typeAt(&z, &.{ "echo gsay >> abarg.txt", h.key.enter, "'gsay' >> abquote.txt", h.key.enter });
        s.truth("zap left when told to", !t.timedOut);
        s.eq("abarg.txt", "gsay\n", h.readFile(h.fmt("{s}\\abarg.txt", .{work})));
        s.truth("the quoted word was not run as echo", !h.exists(h.fmt("{s}\\abquote.txt", .{work})) or h.readFile(h.fmt("{s}\\abquote.txt", .{work})).len == 0);
    }

    s.begin("typed at a terminal: an abbreviation expands before a pipe");
    {
        const t = h.typeAt(&z, &.{ "gsay| probe cat > abpipe.txt", h.key.enter });
        s.truth("zap left when told to", !t.timedOut);
        s.eq("abpipe.txt", "abbreviated\n", h.readFile(h.fmt("{s}\\abpipe.txt", .{work})));
    }

    // --- Ctrl-C --------------------------------------------------------------------------------

    s.begin("programs started by zap can be interrupted with Ctrl-C (was: Ctrl-C ignored)");
    {
        // From here on this process ignores Ctrl-C, and so would anything it
        // starts: the control run proves the probe can see that. zap must
        // not pass it on.
        h.ignoreCtrlC();
        const control = direct.start(&.{"ctrlc"}, null).wait(h.defaultTimeoutMs);
        if (std.mem.eql(u8, control.out, "ignored\n")) {
            s.prints(&z, "probe ctrlc", "default\n");
        } else {
            h.print("      (not checked: this environment does not pass the Ctrl-C state on to children)\n", .{});
        }
    }

    s.end();
    h.print("\n{d} passed, {d} failed\n", .{ s.passed, s.failed });
    if (s.failed != 0) {
        h.print("files are kept for a look in {s}\n", .{root});
        std.process.exit(1);
    }
    h.removeTree(root);
}
