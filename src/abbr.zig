// zap — abbreviations, as in fish: a short word that turns into a longer text
// when Space or Enter is pressed after it ("gco" -> "git checkout").
const std = @import("std");
const common = @import("common.zig");

pub const Abbr = struct {
    name: []const u8,
    expansion: []const u8,
    anywhere: bool, // false: only where a command name goes
};

// the abbreviation with this exact name, if there is one
pub fn find(name: []const u8) ?Abbr {
    _ = name;
    return null;
}

// every abbreviation's name, for completion
pub fn names() []const []const u8 {
    return &.{};
}

pub const Expanded = struct { text: []u8, cursor: usize };

// The line with the word that ends at `cursor` (a byte offset) replaced by its
// expansion, and where the cursor then is; null when that word is not an
// abbreviation that applies there. The caller owns `text`.
pub fn expandAt(line: []const u8, cursor: usize) ?Expanded {
    _ = line;
    _ = cursor;
    return null;
}

// the `abbr` builtin
pub fn run(argv: []const []const u8, sink: common.Sink) i32 {
    _ = argv;
    _ = sink;
    return 0;
}
