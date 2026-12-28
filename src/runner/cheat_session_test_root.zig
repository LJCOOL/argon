//! Test root widening the module path so the session can reach cht, cheat_set and savestate.
test {
    _ = @import("cheats/session_test.zig");
}
