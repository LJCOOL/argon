//! Test root widening the module path so cheat_set can reach the savestate writer.
test {
    _ = @import("cheats/cheat_set_test.zig");
}
