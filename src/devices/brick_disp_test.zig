//! Checks the A133 display-engine and ION bindings against the BSP layout on aarch64.

const std = @import("std");
const disp = @import("brick/disp.zig");

test "layer config layout matches the A133 BSP on aarch64" {
    try std.testing.expectEqual(224, @sizeOf(disp.LayerConfig2));
    try std.testing.expectEqual(208, @sizeOf(disp.LayerInfo2));
    try std.testing.expectEqual(120, @sizeOf(disp.FbInfo2));
    try std.testing.expectEqual(208, @offsetOf(disp.LayerConfig2, "enable"));
    try std.testing.expectEqual(212, @offsetOf(disp.LayerConfig2, "channel"));
    try std.testing.expectEqual(216, @offsetOf(disp.LayerConfig2, "layer_id"));
    try std.testing.expectEqual(8, @offsetOf(disp.LayerInfo2, "screen_win"));
    try std.testing.expectEqual(32, @offsetOf(disp.LayerInfo2, "fb"));
    try std.testing.expectEqual(152, @offsetOf(disp.LayerInfo2, "id"));
    try std.testing.expectEqual(176, @offsetOf(disp.LayerInfo2, "transform"));
    try std.testing.expectEqual(40, @offsetOf(disp.FbInfo2, "format"));
    try std.testing.expectEqual(52, @offsetOf(disp.FbInfo2, "pre_multiply"));
    try std.testing.expectEqual(56, @offsetOf(disp.FbInfo2, "crop"));
    try std.testing.expectEqual(104, @offsetOf(disp.FbInfo2, "fbd_en"));
}

test "buffer layer fills crop in 32.32 fixed point and enables the layer" {
    const cfg = try disp.bufferLayer(.{
        .channel = 0,
        .layer_id = 0,
        .zorder = 0,
        .alpha_mode = 1,
        .alpha_value = 255,
        .fd = 7,
        .format = .xrgb8888,
        .width = 320,
        .height = 240,
        .screen = .{ .x = 32, .y = 24, .width = 960, .height = 720 },
    });
    try std.testing.expect(cfg.enable);
    try std.testing.expectEqual(@as(u32, 0), cfg.info.mode);
    try std.testing.expectEqual(@as(i32, 7), cfg.info.fb.fd);
    try std.testing.expectEqual(@as(u32, 320), cfg.info.fb.size[0].width);
    try std.testing.expectEqual(@as(i64, 240) << 32, cfg.info.fb.crop.height);
    try std.testing.expectEqual(@as(u32, 960), cfg.info.screen_win.width);
}

test "buffer layer refuses a missing buffer" {
    try std.testing.expectError(error.InvalidBuffer, disp.bufferLayer(.{
        .channel = 0,
        .layer_id = 0,
        .zorder = 0,
        .alpha_mode = 1,
        .alpha_value = 255,
        .fd = -1,
        .format = .argb8888,
        .width = 1,
        .height = 1,
        .screen = .{ .x = 0, .y = 0, .width = 1, .height = 1 },
    }));
}

test "buffer layer crops a padded buffer to the visible size" {
    const cfg = try disp.bufferLayer(.{
        .channel = 0,
        .layer_id = 0,
        .zorder = 4,
        .alpha_mode = 1,
        .alpha_value = 255,
        .fd = 3,
        .format = .xrgb8888,
        .width = 256,
        .height = 224,
        .crop = .{ .x = 0, .y = 0, .width = 239, .height = 224 },
        .screen = .{ .x = 32, .y = 0, .width = 960, .height = 768 },
    });
    try std.testing.expectEqual(@as(u32, 256), cfg.info.fb.size[0].width);
    try std.testing.expectEqual(disp.fixed32(239), cfg.info.fb.crop.width);
    try std.testing.expectEqual(disp.fixed32(224), cfg.info.fb.crop.height);
    try std.testing.expect(!cfg.info.fb.pre_multiply);
}

test "buffer layer crop starts at its offset" {
    const cfg = try disp.bufferLayer(.{
        .channel = 2,
        .layer_id = 0,
        .zorder = 8,
        .alpha_mode = 0,
        .alpha_value = 255,
        .fd = 3,
        .format = .argb8888,
        .width = 256,
        .height = 384,
        .crop = .{ .x = 0, .y = 192, .width = 256, .height = 192 },
        .screen = .{ .x = 512, .y = 384, .width = 512, .height = 384 },
    });
    try std.testing.expectEqual(disp.fixed32(192), cfg.info.fb.crop.y);
    try std.testing.expectEqual(@as(u32, 384), cfg.info.fb.size[0].height);
}

test "layer reply keeps the requested channel and layer when the kernel zeroes them" {
    const zeroed = std.mem.zeroes(disp.LayerConfig2);
    const reply = disp.layerReply(zeroed, 3, 0);
    try std.testing.expectEqual(@as(u32, 3), reply.channel);
    try std.testing.expectEqual(@as(u32, 0), reply.layer_id);
    try std.testing.expect(!reply.enable);
}

/// Lines copied from the Brick's /sys/class/disp/disp/attr/sys during gate run 3.
const sys_sample =
    "screen 0:\n" ++
    "mgr0: 1024x768 fmt[rgb] cs[0x204] range[full] eotf[0x4] bits[8bits] err[0] force_sync[0] unblank direct_show[false] iommu[1]\n" ++
    "\tlcd output\tbacklight(  4)\tfps:60.8\t1024x 768\n" ++
    "\terr:61\tskip:30\tirq:1545\tvsync:0\tvsync_skip:0\t\n" ++
    "   BUF    enable ch[0] lyr[0] z[6] prem[N] a[globl 255] fmt[  4] fb[ 320, 240;   0,   0;   0,   0] crop[   0,   0, 320, 240] frame[  32,  24, 960, 720] addr[fbf80000,fbf92c00,fbfa5800] flags[0x       0] trd[0,0]\n" ++
    "depth[ 0]    BUF    enable ch[1] lyr[0] z[16] prem[N] a[pixel 255] fmt[  0] fb[1024, 768;1024, 768;1024, 768] crop[   0,   0,1024, 768] frame[   0,   0,1024, 768] addr[fc000000,       0,       0] flags[0x       0] trd[0,0]\n" ++
    "depth[ 0]    BUF    enable ch[2] lyr[0] z[8] prem[N] a[pixel 255] fmt[  0] fb[1024, 768;   0,   0;   0,   0] crop[   0,   0,1024, 768] frame[   0,   0,1024, 768] addr[       0,       0,       0] flags[0x       0] trd[0,0]\n" ++
    "depth[ 0] \n";

test "sys table shows which enabled layers got a buffer address" {
    try std.testing.expectEqual(@as(?u64, 0xfbf80000), disp.sysLayerAddr(sys_sample, 0, 0));
    try std.testing.expectEqual(@as(?u64, 0xfc000000), disp.sysLayerAddr(sys_sample, 1, 0));
    try std.testing.expectEqual(@as(?u64, 0), disp.sysLayerAddr(sys_sample, 2, 0));
    try std.testing.expectEqual(@as(?u64, null), disp.sysLayerAddr(sys_sample, 3, 0));
}

