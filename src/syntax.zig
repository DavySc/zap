// zap — the operators of a command line, in one place: the parser, the
// highlighter, completion, suggestions and abbreviations all have to agree on
// where a word ends and where the next command starts.
const std = @import("std");

pub const Op = enum {
    pipe, // |
    andIf, // && : the next command runs if this one succeeded
    orIf, // || : ... if it failed
    then, // ;  : ... either way
    in, // <
    out, // > >> 2> 2>>, and 2>&1, which needs no file
    stray, // a & on its own: not something zap can do
};

pub const Token = struct {
    op: Op,
    len: usize,
    fd: u8 = 1, // .out: which output, 1 or 2
    append: bool = false,
    dup: u8 = 0, // .out: send it where this output goes (1 or 2); 0: to a file

    // the next word starts a command
    pub fn startsCommand(self: Token) bool {
        return switch (self.op) {
            .pipe, .andIf, .orIf, .then => true,
            else => false,
        };
    }

    // the next word names a file
    pub fn takesFile(self: Token) bool {
        return self.op == .in or (self.op == .out and self.dup == 0);
    }
};

pub fn isBlank(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r';
}

// The operator at line[i], which must be outside quotes; null when the byte
// there is part of a word. `wordStart`: no word has begun yet. Some bytes are
// operators only there, such as the 2 of "2>". A ; or & with more of the word
// on both sides is text, so that "-p:Defines=A;B" and a URL with & in
// it need no quotes.
pub fn operatorAt(line: []const u8, i: usize, wordStart: bool) ?Token {
    const next: u8 = if (i + 1 < line.len) line[i + 1] else 0;
    switch (line[i]) {
        '|' => return if (next == '|') .{ .op = .orIf, .len = 2 } else .{ .op = .pipe, .len = 1 },
        '&' => {
            if (next == '&') return .{ .op = .andIf, .len = 2 };
            const ends = next == 0 or isBlank(next) or (wordStart and std.mem.indexOfScalar(u8, "|<>;", next) != null);
            return if (ends) .{ .op = .stray, .len = 1 } else null;
        },
        ';' => return if (wordStart or next == 0 or isBlank(next)) .{ .op = .then, .len = 1 } else null,
        '<' => return .{ .op = .in, .len = 1 },
        '>' => return redirection(line, i, i, 1),
        '1', '2' => return if (wordStart and next == '>') redirection(line, i, i + 1, line[i] - '0') else null,
        else => return null,
    }
}

// `at` is where the > is; the token starts at `start`
fn redirection(line: []const u8, start: usize, at: usize, fd: u8) Token {
    if (at + 1 < line.len and line[at + 1] == '>') return .{ .op = .out, .len = at + 2 - start, .fd = fd, .append = true };
    if (at + 2 < line.len and line[at + 1] == '&' and (line[at + 2] == '1' or line[at + 2] == '2') and endsNumber(line, at + 3))
        return .{ .op = .out, .len = at + 3 - start, .fd = fd, .dup = line[at + 2] - '0' };
    return .{ .op = .out, .len = at + 1 - start, .fd = fd };
}

// after the 1 of "2>&1" a ; or & is an operator even with text behind it
fn endsNumber(line: []const u8, at: usize) bool {
    return endsWord(line, at) or line[at] == ';' or line[at] == '&';
}

// Is a word over at `at` (a byte outside quotes, or the end of the line)?
pub fn endsWord(line: []const u8, at: usize) bool {
    return at >= line.len or isBlank(line[at]) or operatorAt(line, at, false) != null;
}

// --- tests -------------------------------------------------------------------

const testing = std.testing;

fn expectOp(line: []const u8, i: usize, wordStart: bool, want: ?Token) !void {
    try testing.expectEqual(want, operatorAt(line, i, wordStart));
}

test "operatorAt: pipes and lists" {
    try expectOp("a | b", 2, true, .{ .op = .pipe, .len = 1 });
    try expectOp("a || b", 2, true, .{ .op = .orIf, .len = 2 });
    try expectOp("a && b", 2, true, .{ .op = .andIf, .len = 2 });
    try expectOp("a&&b", 1, false, .{ .op = .andIf, .len = 2 });
    try expectOp("a ; b", 2, true, .{ .op = .then, .len = 1 });
    try expectOp("a; b", 1, false, .{ .op = .then, .len = 1 });
    try expectOp("a;", 1, false, .{ .op = .then, .len = 1 });
}

test "operatorAt: ; and & inside a word are text, a & on its own is not" {
    try expectOp("a;b", 1, false, null);
    try expectOp("x?a=1&b=2", 5, false, null);
    try expectOp("dev&", 3, false, .{ .op = .stray, .len = 1 });
    try expectOp("dev& x", 3, false, .{ .op = .stray, .len = 1 });
    try expectOp("a &b", 2, true, null);
    try expectOp("a & b", 2, true, .{ .op = .stray, .len = 1 });
    try expectOp("a &", 2, true, .{ .op = .stray, .len = 1 });
    try expectOp("a &> x", 2, true, .{ .op = .stray, .len = 1 });
}

test "operatorAt: redirections" {
    try expectOp("<", 0, true, .{ .op = .in, .len = 1 });
    try expectOp("> x", 0, true, .{ .op = .out, .len = 1 });
    try expectOp(">>x", 0, true, .{ .op = .out, .len = 2, .append = true });
    try expectOp("2>x", 0, true, .{ .op = .out, .len = 2, .fd = 2 });
    try expectOp("2>>x", 0, true, .{ .op = .out, .len = 3, .fd = 2, .append = true });
    try expectOp("2>&1", 0, true, .{ .op = .out, .len = 4, .fd = 2, .dup = 1 });
    try expectOp(">&2 x", 0, true, .{ .op = .out, .len = 3, .dup = 2 });
    try expectOp("2>&1|x", 0, true, .{ .op = .out, .len = 4, .fd = 2, .dup = 1 });
    try expectOp("2>&1;x", 0, true, .{ .op = .out, .len = 4, .fd = 2, .dup = 1 });
    try expectOp("2>&12", 0, true, .{ .op = .out, .len = 2, .fd = 2 });
    // a digit that belongs to a word is not an output's number
    try expectOp("a2>x", 1, false, null);
    try expectOp("2", 0, true, null);
    try expectOp("3>x", 0, true, null);
}

test "endsWord" {
    try testing.expect(endsWord("ab", 2));
    try testing.expect(endsWord("a b", 1));
    try testing.expect(endsWord("a&&b", 1));
    try testing.expect(endsWord("a;", 1));
    try testing.expect(!endsWord("a;b", 1));
    try testing.expect(!endsWord("a&b", 1));
}
