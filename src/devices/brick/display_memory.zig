//! Backs the launcher's artwork with ION dma-heap buffers so the GPU presenter samples them
//! without a copy. `padd` is not a physical address on the Brick: it is a nonzero id, never
//! reused in the process, that keys the presenter's textures. (Kernel 4.9 gives every dma-buf
//! the same anonymous inode, so the inode cannot serve.)

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const disp = @import("brick_disp");
const log = @import("log");

/// One ION allocation, as `disp.ionAlloc` returns it.
pub const IonBuffer = disp.IonBuffer;

/// The ION and dma-buf operations display memory needs; tests inject a fake through `withBackend`.
pub const Backend = struct {
    open: *const fn () bool,
    alloc: *const fn (len: usize) ?IonBuffer,
    free: *const fn (buffer: IonBuffer) void,
    sync: *const fn (fd: i32) void,
    ino: *const fn (fd: i32) u64,
};

/// Called with a buffer's `padd` just before it is released, so cached GPU textures are dropped.
pub var on_free: ?*const fn (padd: u64) void = null;

var next_id: std.atomic.Value(u64) = .init(1);

var backend: Backend = if (builtin.os.tag == .linux) system else none;

/// Replaces the ION backend; for tests.
pub fn withBackend(b: Backend) void {
    backend = b;
}

/// Allocates, frees and flushes launcher artwork in ION dma-bufs.
pub const DisplayMemory = struct {
    /// Identifies one display-memory allocation.
    pub const Buffer = struct {
        /// Gives the buffer's id, unique for the life of the process.
        padd: u64,
        /// Points to the mapped bytes.
        vadd: [*]u8,
        /// Gives the allocation size in bytes.
        alloc_bytes: u32,
        /// Gives the dma-buf fd the GPU imports.
        fd: i32,
        /// Gives the ION handle released by `free`.
        handle: i32,
    };

    /// Reports whether ION can be opened.
    pub fn isOpen() bool {
        return backend.open();
    }

    /// Allocates `size` bytes, or returns null when ION is closed, full or gives no id.
    pub fn alloc(size: u32) ?Buffer {
        if (!backend.open()) return null;
        const ion = backend.alloc(size) orelse return null;
        if (backend.ino(ion.fd) == 0) {
            backend.free(ion);
            return null;
        }
        const id = next_id.fetchAdd(1, .monotonic);
        return .{ .padd = id, .vadd = ion.bytes.ptr, .alloc_bytes = size, .fd = ion.fd, .handle = ion.handle };
    }

    /// Drops the buffer's cached textures through `on_free`, then releases it.
    pub fn free(buffer: *Buffer) void {
        if (on_free) |f| f(buffer.padd);
        backend.free(.{ .handle = buffer.handle, .fd = buffer.fd, .bytes = @alignCast(buffer.vadd[0..buffer.alloc_bytes]) });
        buffer.* = undefined;
    }

    /// Cleans the CPU cache over the buffer so the GPU sees the bytes.
    pub fn flush(buffer: *const Buffer, used_bytes: u32) void {
        _ = used_bytes;
        backend.sync(buffer.fd);
    }
};

const none: Backend = .{
    .open = struct {
        fn f() bool {
            return false;
        }
    }.f,
    .alloc = struct {
        fn f(len: usize) ?IonBuffer {
            _ = len;
            return null;
        }
    }.f,
    .free = struct {
        fn f(b: IonBuffer) void {
            _ = b;
        }
    }.f,
    .sync = struct {
        fn f(fd: i32) void {
            _ = fd;
        }
    }.f,
    .ino = struct {
        fn f(fd: i32) u64 {
            _ = fd;
            return 0;
        }
    }.f,
};

/// `_IOW('b', 0, struct dma_buf_sync)`.
const DMA_BUF_IOCTL_SYNC: u32 = 0x40086200;
const DMA_BUF_SYNC_WRITE: u64 = 2;
const DMA_BUF_SYNC_END: u64 = 4;

var ion_fd: i32 = -1;
var ion_tried = false;
var ion_mutex: std.atomic.Mutex = .unlocked;

const system: Backend = .{ .open = sysOpen, .alloc = sysAlloc, .free = sysFree, .sync = sysSync, .ino = sysIno };

fn sysOpen() bool {
    while (!ion_mutex.tryLock()) std.atomic.spinLoopHint();
    defer ion_mutex.unlock();
    if (!ion_tried) {
        ion_tried = true;
        const rc = linux.open("/dev/ion", .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
        if (@as(isize, @bitCast(rc)) >= 0) ion_fd = @intCast(rc);
    }
    return ion_fd >= 0;
}

fn sysAlloc(len: usize) ?IonBuffer {
    // Cached, because z2d blends text by reading back what it drew; `flush` cleans the cache
    // before the GPU samples the buffer.
    return disp.ionAllocFlags(ion_fd, std.mem.alignForward(usize, len, 4096), disp.heap_dma, disp.ion_flag_cached) catch null;
}

fn sysFree(buffer: IonBuffer) void {
    disp.ionFree(ion_fd, .{ .handle = buffer.handle, .fd = buffer.fd, .bytes = buffer.bytes.ptr[0..std.mem.alignForward(usize, buffer.bytes.len, 4096)] });
}

var sync_failed_logged = false;

fn sysSync(fd: i32) void {
    disp.ionSync(ion_fd, fd) catch {
        if (!sync_failed_logged) {
            sync_failed_logged = true;
            log.err("display memory: ION_IOC_SYNC failed; launcher art may show stale pixels");
        }
        // Fall back to the dma-buf call, which some kernels honour.
        var flags: u64 = DMA_BUF_SYNC_END | DMA_BUF_SYNC_WRITE;
        _ = linux.ioctl(fd, DMA_BUF_IOCTL_SYNC, @intFromPtr(&flags));
    };
}

fn sysIno(fd: i32) u64 {
    // The 4.9 kernel has no statx; asm-generic `struct stat` holds st_ino at offset 8.
    var st: [128]u8 align(8) = undefined;
    const rc = linux.syscall2(.fstat, @as(usize, @bitCast(@as(isize, fd))), @intFromPtr(&st));
    if (@as(isize, @bitCast(rc)) < 0) return 0;
    return std.mem.readInt(u64, st[8..16], .little);
}
