// zap — helpers shared by the unit tests
const std = @import("std");
const builtin = @import("builtin");

pub const onWindows = builtin.os.tag == .windows;

// First line of a test that needs real files, folders or processes:
//     if (!testing.onWindows) return error.SkipZigTest;
// The check is known at compile time, so the rest of the test is not even
// compiled elsewhere and may call any Win32 function.
