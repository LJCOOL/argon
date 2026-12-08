//! Names the device profiles and card bootstrap files of a multi-device release.

/// Describes one device binary profile and the ELF header its binaries must carry.
pub const Profile = struct {
    /// Names the profile directory under `profiles/` and `boot/bootstrap/`.
    id: []const u8,
    /// Gives the ELF class: 1 for 32-bit, 2 for 64-bit.
    elf_class: u8,
    /// Gives the ELF `e_machine` value.
    machine: u16,
    /// Requires the ARM EABI5 hard-float header flags.
    armhf: bool,
};

/// Lists the release profiles in manifest order: Flip, Brick, then XU Mini M.
pub const profiles = [_]Profile{
    .{ .id = "armv7-neon-gnueabihf-glibc217", .elf_class = 1, .machine = 40, .armhf = true },
    .{ .id = "aarch64-gnu-glibc217", .elf_class = 2, .machine = 183, .armhf = false },
    .{ .id = "aarch64-a35-gnu-glibc217", .elf_class = 2, .machine = 183, .armhf = false },
};

/// Describes one card-root file the device helpers publish, with its required mode.
pub const BootstrapFile = struct {
    /// Gives the card-relative path.
    path: []const u8,
    /// Gives the required permission bits.
    mode: u32,
};

/// Lists bootstrap files in publication order: helpers first, the asynchronous Flip hook last.
pub const bootstrap = [_]BootstrapFile{
    .{ .path = "boot/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update", .mode = 0o755 },
    .{ .path = "boot/bootstrap/aarch64-gnu-glibc217/argon-update", .mode = 0o755 },
    .{ .path = "boot/bootstrap/aarch64-a35-gnu-glibc217/argon-update", .mode = 0o755 },
    .{ .path = "boot/argon-supervisor", .mode = 0o755 },
    .{ .path = "boot/argon-early-start", .mode = 0o755 },
    .{ .path = "boot/argon-xu-init", .mode = 0o755 },
    .{ .path = "boot/argon-xu-start", .mode = 0o755 },
    .{ .path = "boot/xu/post-sysroot.sh", .mode = 0o644 },
    .{ .path = "boot/xu/argon-xu-probe.sh", .mode = 0o755 },
    .{ .path = "ports/Install Argon.sh", .mode = 0o755 },
    .{ .path = "boot/00-argon-miyoo-loop.ko", .mode = 0o644 },
    .{ .path = ".tmp_update/runtime.sh", .mode = 0o755 },
    .{ .path = "System/starts/00-argon.sh", .mode = 0o755 },
    .{ .path = "boot/10-argon-early.ko", .mode = 0o644 },
};

/// Names the oldest device helper that installs this release layout.
pub const minimum_updater = "1.1.0";

/// Lists the card roots the browser installer may write when it unpacks the seed.
pub const seed_write_roots = [_][]const u8{ ".tmp_update", "boot", "System", "Roms", "Bios", "ports" };
