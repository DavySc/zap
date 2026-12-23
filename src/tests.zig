// zap — unit test root: `zig build test`
//
// Tests live next to the code they check, in `test` blocks at the end of each
// file. A file's tests only run if the file is listed here.
const testing = @import("testing/testing.zig");

test {
    if (!testing.onWindows) _ = @import("testing/fake_win32.zig");
    _ = @import("common.zig");
    _ = @import("syntax.zig");
    _ = @import("history.zig");
    _ = @import("pathindex.zig");
    _ = @import("win.zig");
    _ = @import("exec.zig");
    _ = @import("builtins.zig");
    _ = @import("zodb.zig");
    _ = @import("abbr.zig");
    _ = @import("prompt.zig");
    _ = @import("tools.zig");
    _ = @import("completer.zig");
    _ = @import("suggest.zig");
    _ = @import("highlight.zig");
    _ = @import("lineedit.zig");
    _ = @import("main.zig");
}
