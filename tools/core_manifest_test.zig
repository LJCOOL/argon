const std = @import("std");
const manifest = @import("core_manifest.zig");

const flip =
    \\fceumm 1111111111111111111111111111111111111111 0
    \\gambatte 2222222222222222222222222222222222222222 0
    \\
;

test "package: matching core manifests pass" {
    var problem: manifest.Problem = undefined;
    try manifest.check(flip, flip, false, &problem);
}

test "package: mismatched core manifests fail" {
    const brick =
        \\fceumm 1111111111111111111111111111111111111111 0
        \\gambatte 3333333333333333333333333333333333333333 0
        \\
    ;
    var problem: manifest.Problem = undefined;
    try std.testing.expectError(error.CoreManifestMismatch, manifest.check(flip, brick, false, &problem));
    try std.testing.expectEqualStrings("gambatte", problem.core);
}

test "package: a core missing from one profile fails" {
    var problem: manifest.Problem = undefined;
    try std.testing.expectError(error.CoreManifestMismatch, manifest.check(flip, "fceumm 1111111111111111111111111111111111111111 0\n", false, &problem));
    try std.testing.expectEqualStrings("gambatte", problem.core);
}

test "package: a core built from uncommitted source fails unless allowed" {
    const dirty =
        \\fceumm 1111111111111111111111111111111111111111 1
        \\gambatte 2222222222222222222222222222222222222222 0
        \\
    ;
    var problem: manifest.Problem = undefined;
    try std.testing.expectError(error.CoreSourceDirty, manifest.check(dirty, dirty, false, &problem));
    try std.testing.expectEqualStrings("fceumm", problem.core);
    try manifest.check(dirty, dirty, true, &problem);
}

test "package: an empty manifest fails" {
    var problem: manifest.Problem = undefined;
    try std.testing.expectError(error.CoreManifestEmpty, manifest.check("", "", false, &problem));
}

test "package: a core the profile declares skipped passes" {
    const brick =
        \\fceumm 1111111111111111111111111111111111111111 0
        \\gambatte skipped 0
        \\
    ;
    var problem: manifest.Problem = undefined;
    try manifest.check(flip, brick, false, &problem);
    try manifest.check(brick, flip, false, &problem);
}

test "package: a skipped core still has to be listed" {
    var problem: manifest.Problem = undefined;
    try std.testing.expectError(error.CoreManifestMismatch, manifest.check(flip, "fceumm skipped 0\n", false, &problem));
    try std.testing.expectEqualStrings("gambatte", problem.core);
}
