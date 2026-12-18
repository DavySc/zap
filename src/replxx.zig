// zap-zig — replxx C API bindings (hand-written; the header has extern "C" guards)
pub const Replxx = opaque {};
pub const Completions = opaque {};

// ReplxxColor values from replxx.h
pub const COLOR_BLACK: c_int = 0;
pub const COLOR_RED: c_int = 1;
pub const COLOR_GREEN: c_int = 2;
pub const COLOR_BROWN: c_int = 3;
pub const COLOR_BLUE: c_int = 4;
pub const COLOR_MAGENTA: c_int = 5;
pub const COLOR_CYAN: c_int = 6;
pub const COLOR_LIGHTGRAY: c_int = 7;
pub const COLOR_GRAY: c_int = 8;
pub const COLOR_BRIGHTRED: c_int = 9;
pub const COLOR_BRIGHTGREEN: c_int = 10;
pub const COLOR_YELLOW: c_int = 11;
pub const COLOR_BRIGHTBLUE: c_int = 12;
pub const COLOR_BRIGHTMAGENTA: c_int = 13;
pub const COLOR_BRIGHTCYAN: c_int = 14;
pub const COLOR_WHITE: c_int = 15;
pub const COLOR_DEFAULT: c_int = 1 << 16;
// attribute bits a colour may carry (color::BOLD and color::UNDERLINE in
// replxx's util.hxx; replxx_color_bold/_underline only OR them in)
pub const BOLD: c_int = 1 << 17;
pub const UNDERLINE: c_int = 1 << 18;

pub const HighlighterFn = *const fn (input: [*:0]const u8, colors: [*]c_int, size: c_int, userData: ?*anyopaque) callconv(.c) void;
pub const CompletionFn = *const fn (input: [*:0]const u8, completions: *Completions, contextLen: *c_int, userData: ?*anyopaque) callconv(.c) void;

pub extern fn replxx_init() *Replxx;
pub extern fn replxx_end(rx: *Replxx) void;
pub extern fn replxx_input(rx: *Replxx, prompt: [*:0]const u8) ?[*:0]const u8;
pub extern fn replxx_set_completion_callback(rx: *Replxx, fn_: CompletionFn, userData: ?*anyopaque) void;
pub extern fn replxx_set_highlighter_callback(rx: *Replxx, fn_: HighlighterFn, userData: ?*anyopaque) void;
pub extern fn replxx_set_word_break_characters(rx: *Replxx, wordBreakers: [*:0]const u8) void;
pub extern fn replxx_set_max_history_size(rx: *Replxx, len: c_int) void;
pub extern fn replxx_history_add(rx: *Replxx, line: [*:0]const u8) void;
pub extern fn replxx_history_load(rx: *Replxx, filename: [*:0]const u8) c_int;
pub extern fn replxx_history_save(rx: *Replxx, filename: [*:0]const u8) c_int;
pub extern fn replxx_add_completion(completions: *Completions, str: [*:0]const u8) void;
pub extern fn replxx_add_color_completion(completions: *Completions, str: [*:0]const u8, color: c_int) void;
