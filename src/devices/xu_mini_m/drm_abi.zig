//! DRM uapi structs and ioctl numbers the XU Mini M screen uses (include/uapi/drm/drm.h, drm_mode.h).

fn ioc(dir: u32, ty: u8, nr: u8, size: usize) u32 {
    return (dir << 30) | (@as(u32, @intCast(size)) << 16) | (@as(u32, ty) << 8) | nr;
}
fn iowr(nr: u8, size: usize) u32 {
    return ioc(3, 'd', nr, size);
}

pub const DrmCreateDumb = extern struct { height: u32 = 0, width: u32 = 0, bpp: u32 = 0, flags: u32 = 0, handle: u32 = 0, pitch: u32 = 0, size: u64 = 0 };
pub const DrmMapDumb = extern struct { handle: u32 = 0, pad: u32 = 0, offset: u64 = 0 };
pub const DrmDestroyDumb = extern struct { handle: u32 = 0 };
pub const DrmFbCmd = extern struct { fb_id: u32 = 0, width: u32 = 0, height: u32 = 0, pitch: u32 = 0, bpp: u32 = 0, depth: u32 = 0, handle: u32 = 0 };
pub const DrmModeInfo = extern struct {
    clock: u32 = 0,
    hdisplay: u16 = 0,
    hsync_start: u16 = 0,
    hsync_end: u16 = 0,
    htotal: u16 = 0,
    hskew: u16 = 0,
    vdisplay: u16 = 0,
    vsync_start: u16 = 0,
    vsync_end: u16 = 0,
    vtotal: u16 = 0,
    vscan: u16 = 0,
    vrefresh: u32 = 0,
    flags: u32 = 0,
    type: u32 = 0,
    name: [32]u8 = @splat(0),
};
pub const DrmCrtc = extern struct {
    set_connectors_ptr: u64 = 0,
    count_connectors: u32 = 0,
    crtc_id: u32 = 0,
    fb_id: u32 = 0,
    x: u32 = 0,
    y: u32 = 0,
    gamma_size: u32 = 0,
    mode_valid: u32 = 0,
    mode: DrmModeInfo = .{},
};
pub const DrmCardRes = extern struct {
    fb_id_ptr: u64 = 0,
    crtc_id_ptr: u64 = 0,
    connector_id_ptr: u64 = 0,
    encoder_id_ptr: u64 = 0,
    count_fbs: u32 = 0,
    count_crtcs: u32 = 0,
    count_connectors: u32 = 0,
    count_encoders: u32 = 0,
    min_width: u32 = 0,
    max_width: u32 = 0,
    min_height: u32 = 0,
    max_height: u32 = 0,
};
pub const DrmPageFlip = extern struct { crtc_id: u32 = 0, fb_id: u32 = 0, flags: u32 = 0, reserved: u32 = 0, user_data: u64 = 0 };
pub const DrmEventVblank = extern struct { type: u32, length: u32, user_data: u64, tv_sec: u32, tv_usec: u32, sequence: u32, reserved: u32 };
pub const DrmModeGetConnector = extern struct {
    encoders_ptr: u64 = 0,
    modes_ptr: u64 = 0,
    props_ptr: u64 = 0,
    prop_values_ptr: u64 = 0,
    count_modes: u32 = 0,
    count_props: u32 = 0,
    count_encoders: u32 = 0,
    encoder_id: u32 = 0,
    connector_id: u32 = 0,
    connector_type: u32 = 0,
    connector_type_id: u32 = 0,
    connection: u32 = 0,
    mm_width: u32 = 0,
    mm_height: u32 = 0,
    subpixel: u32 = 0,
    pad: u32 = 0,
};

pub const DRM_IOCTL_SET_MASTER = ioc(0, 'd', 0x1e, 0);
pub const DRM_IOCTL_DROP_MASTER = ioc(0, 'd', 0x1f, 0);
pub const DRM_IOCTL_MODE_GETRESOURCES = iowr(0xA0, @sizeOf(DrmCardRes));
pub const DRM_IOCTL_MODE_GETCRTC = iowr(0xA1, @sizeOf(DrmCrtc));
pub const DRM_IOCTL_MODE_SETCRTC = iowr(0xA2, @sizeOf(DrmCrtc));
pub const DRM_IOCTL_MODE_GETCONNECTOR = iowr(0xA7, @sizeOf(DrmModeGetConnector));
pub const DRM_IOCTL_MODE_ADDFB = iowr(0xAE, @sizeOf(DrmFbCmd));
pub const DRM_IOCTL_MODE_RMFB = iowr(0xAF, 4);
pub const DRM_IOCTL_MODE_PAGE_FLIP = iowr(0xB0, @sizeOf(DrmPageFlip));
pub const DRM_IOCTL_MODE_CREATE_DUMB = iowr(0xB2, @sizeOf(DrmCreateDumb));
pub const DRM_IOCTL_MODE_MAP_DUMB = iowr(0xB3, @sizeOf(DrmMapDumb));
pub const DRM_IOCTL_MODE_DESTROY_DUMB = iowr(0xB4, @sizeOf(DrmDestroyDumb));
pub const DRM_MODE_PAGE_FLIP_EVENT: u32 = 1;
pub const DRM_EVENT_FLIP_COMPLETE: u32 = 2;
/// `connection` value of a connected connector.
pub const DRM_MODE_CONNECTED: u32 = 1;
