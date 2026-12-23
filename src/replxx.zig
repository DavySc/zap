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

// key codes (REPLXX_KEY_* in replxx.h)
const KEY_BASE: c_int = 0x110000;
pub const KEY_RIGHT: c_int = KEY_BASE + 6;
pub const KEY_END: c_int = KEY_BASE + 8;
pub const KEY_ENTER: c_int = control('M');

pub fn control(k: c_int) c_int {
    return k | 0x02000000;
}

pub fn meta(k: c_int) c_int {
    return k | 0x04000000;
}

// ReplxxAction values the shell invokes itself
pub const ACTION_INSERT_CHARACTER: c_int = 0;
pub const ACTION_MOVE_CURSOR_TO_END_OF_LINE: c_int = 15;
pub const ACTION_MOVE_CURSOR_ONE_WORD_RIGHT: c_int = 17;
pub const ACTION_MOVE_CURSOR_RIGHT: c_int = 21;
// replxx.h leaves two actions out of the list on Windows, so from here on the
// numbers are two lower than on other systems
pub const ACTION_COMMIT_LINE: c_int = 50;

pub const ActionResult = c_int;
pub const ACTION_RESULT_CONTINUE: ActionResult = 0;

pub const Hints = opaque {};
pub const HistoryScan = opaque {};
pub const State = extern struct {
    text: [*:0]const u8,
    cursorPosition: c_int, // in code points
};
pub const HistoryEntry = extern struct {
    timestamp: [*:0]const u8,
    text: [*:0]const u8,
};

pub const HintFn = *const fn (input: [*:0]const u8, hints: *Hints, contextLen: *c_int, color: *c_int, userData: ?*anyopaque) callconv(.c) void;
pub const KeyPressFn = *const fn (code: c_int, userData: ?*anyopaque) callconv(.c) ActionResult;
pub const HighlighterFn = *const fn (input: [*:0]const u8, colors: [*]c_int, size: c_int, userData: ?*anyopaque) callconv(.c) void;
pub const CompletionFn = *const fn (input: [*:0]const u8, completions: *Completions, contextLen: *c_int, userData: ?*anyopaque) callconv(.c) void;

// Why replxx_input just returned null: Ctrl-C (true), or Ctrl-D or the end of
// the input. Ask before anything else calls into the C library.
pub fn lineAborted() bool {
    return _errno().* == EAGAIN;
}
extern "c" fn _errno() *c_int;
const EAGAIN: c_int = 11;

pub extern fn replxx_init() *Replxx;
pub extern fn replxx_end(rx: *Replxx) void;
pub extern fn replxx_input(rx: *Replxx, prompt: [*:0]const u8) ?[*:0]const u8;
pub extern fn replxx_set_completion_callback(rx: *Replxx, fn_: CompletionFn, userData: ?*anyopaque) void;
pub extern fn replxx_set_highlighter_callback(rx: *Replxx, fn_: HighlighterFn, userData: ?*anyopaque) void;
pub extern fn replxx_set_word_break_characters(rx: *Replxx, wordBreakers: [*:0]const u8) void;
pub extern fn replxx_set_max_history_size(rx: *Replxx, len: c_int) void;
pub extern fn replxx_history_add(rx: *Replxx, line: [*:0]const u8) void;
pub extern fn replxx_history_load(rx: *Replxx, filename: [*:0]const u8) c_int;
pub extern fn replxx_add_completion(completions: *Completions, str: [*:0]const u8) void;
pub extern fn replxx_add_color_completion(completions: *Completions, str: [*:0]const u8, color: c_int) void;
pub extern fn replxx_set_hint_callback(rx: *Replxx, fn_: HintFn, userData: ?*anyopaque) void;
pub extern fn replxx_add_hint(hints: *Hints, str: [*:0]const u8) void;
pub extern fn replxx_bind_key(rx: *Replxx, code: c_int, handler: KeyPressFn, userData: ?*anyopaque) void;
pub extern fn replxx_invoke(rx: *Replxx, action: c_int, code: c_uint) ActionResult;
pub extern fn replxx_get_state(rx: *Replxx, state: *State) void;
pub extern fn replxx_set_state(rx: *Replxx, state: *State) void;
pub extern fn replxx_history_scan_start(rx: *Replxx) *HistoryScan;
pub extern fn replxx_history_scan_stop(rx: *Replxx, scan: *HistoryScan) void;
pub extern fn replxx_history_scan_next(rx: *Replxx, scan: *HistoryScan, entry: *HistoryEntry) c_int;
