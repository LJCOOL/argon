//! Compile-time contract for the volume and brightness control operations shared by runner and launcher loops.

const std = @import("std");

const required_ops = [_][]const u8{
    "consumePendingVolume",
    "consumePendingBrightness",
    "checkVolumePersist",
    "checkBrightnessPersist",
};

/// Fails compilation unless `T` declares every control operation as a function returning void.
/// `T` may be a namespace of static functions or a type whose methods take an instance.
pub fn assertControlOps(comptime T: type) void {
    inline for (required_ops) |name| {
        if (!@hasDecl(T, name)) {
            @compileError("control ops " ++ @typeName(T) ++ " is missing " ++ name);
        }
        const info = @typeInfo(@TypeOf(@field(T, name)));
        if (info != .@"fn" or info.@"fn".return_type != void) {
            @compileError("control ops " ++ @typeName(T) ++ " " ++ name ++ " must return void");
        }
    }
}
