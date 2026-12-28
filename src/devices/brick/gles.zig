//! Loads the Brick's EGL and GLES 3 entry points at runtime, so the binary starts where the vendor
//! libraries are missing. Every call the GPU launcher presenter makes goes through `Api`.

const std = @import("std");

/// Names an opaque EGL object.
pub const Handle = ?*anyopaque;
/// Is EGL's 32-bit integer.
pub const EGLint = i32;
/// Is EGL's boolean (0 or 1).
pub const EGLBoolean = u32;

/// Holds every EGL and GLES function the presenter calls; each field is resolved by its own name.
pub const Api = struct {
    eglGetDisplay: *const fn (?*anyopaque) callconv(.c) Handle,
    eglInitialize: *const fn (Handle, ?*EGLint, ?*EGLint) callconv(.c) EGLBoolean,
    eglQueryString: *const fn (Handle, EGLint) callconv(.c) ?[*:0]const u8,
    eglChooseConfig: *const fn (Handle, [*]const EGLint, *Handle, EGLint, *EGLint) callconv(.c) EGLBoolean,
    eglCreatePbufferSurface: *const fn (Handle, Handle, [*]const EGLint) callconv(.c) Handle,
    eglBindAPI: *const fn (u32) callconv(.c) EGLBoolean,
    eglCreateContext: *const fn (Handle, Handle, Handle, [*]const EGLint) callconv(.c) Handle,
    eglMakeCurrent: *const fn (Handle, Handle, Handle, Handle) callconv(.c) EGLBoolean,
    eglDestroyContext: *const fn (Handle, Handle) callconv(.c) EGLBoolean,
    eglDestroySurface: *const fn (Handle, Handle) callconv(.c) EGLBoolean,
    eglTerminate: *const fn (Handle) callconv(.c) EGLBoolean,
    eglGetError: *const fn () callconv(.c) EGLint,
    eglGetProcAddress: *const fn ([*:0]const u8) callconv(.c) ?*anyopaque,
    eglCreateImageKHR: *const fn (Handle, Handle, u32, ?*anyopaque, [*]const EGLint) callconv(.c) Handle,
    eglDestroyImageKHR: *const fn (Handle, Handle) callconv(.c) EGLBoolean,
    eglCreateSyncKHR: *const fn (Handle, u32, ?[*]const EGLint) callconv(.c) Handle,
    eglClientWaitSyncKHR: *const fn (Handle, Handle, EGLint, u64) callconv(.c) EGLint,
    eglDestroySyncKHR: *const fn (Handle, Handle) callconv(.c) EGLBoolean,

    glGetString: *const fn (u32) callconv(.c) ?[*:0]const u8,
    glCreateShader: *const fn (u32) callconv(.c) u32,
    glShaderSource: *const fn (u32, i32, *const [*:0]const u8, ?*const i32) callconv(.c) void,
    glCompileShader: *const fn (u32) callconv(.c) void,
    glGetShaderiv: *const fn (u32, u32, *i32) callconv(.c) void,
    glGetShaderInfoLog: *const fn (u32, i32, ?*i32, [*]u8) callconv(.c) void,
    glCreateProgram: *const fn () callconv(.c) u32,
    glAttachShader: *const fn (u32, u32) callconv(.c) void,
    glBindAttribLocation: *const fn (u32, u32, [*:0]const u8) callconv(.c) void,
    glLinkProgram: *const fn (u32) callconv(.c) void,
    glGetProgramiv: *const fn (u32, u32, *i32) callconv(.c) void,
    glUseProgram: *const fn (u32) callconv(.c) void,
    glGetUniformLocation: *const fn (u32, [*:0]const u8) callconv(.c) i32,
    glUniform1f: *const fn (i32, f32) callconv(.c) void,
    glUniform2f: *const fn (i32, f32, f32) callconv(.c) void,
    glUniform4f: *const fn (i32, f32, f32, f32, f32) callconv(.c) void,
    glGenTextures: *const fn (i32, *u32) callconv(.c) void,
    glDeleteTextures: *const fn (i32, *const u32) callconv(.c) void,
    glBindTexture: *const fn (u32, u32) callconv(.c) void,
    glTexParameteri: *const fn (u32, u32, i32) callconv(.c) void,
    glVertexAttribPointer: *const fn (u32, i32, u32, u8, i32, ?*const anyopaque) callconv(.c) void,
    glEnableVertexAttribArray: *const fn (u32) callconv(.c) void,
    glDrawArrays: *const fn (u32, i32, i32) callconv(.c) void,
    glViewport: *const fn (i32, i32, i32, i32) callconv(.c) void,
    glClearColor: *const fn (f32, f32, f32, f32) callconv(.c) void,
    glClear: *const fn (u32) callconv(.c) void,
    glEnable: *const fn (u32) callconv(.c) void,
    glDisable: *const fn (u32) callconv(.c) void,
    glBlendFunc: *const fn (u32, u32) callconv(.c) void,
    glFinish: *const fn () callconv(.c) void,
    glFlush: *const fn () callconv(.c) void,
    glGetError: *const fn () callconv(.c) u32,
    glGenFramebuffers: *const fn (i32, *u32) callconv(.c) void,
    glDeleteFramebuffers: *const fn (i32, *const u32) callconv(.c) void,
    glBindFramebuffer: *const fn (u32, u32) callconv(.c) void,
    glFramebufferTexture2D: *const fn (u32, u32, u32, u32, i32) callconv(.c) void,
    glCheckFramebufferStatus: *const fn (u32) callconv(.c) u32,
    glEGLImageTargetTexture2DOES: *const fn (u32, Handle) callconv(.c) void,
};

/// Names the library a symbol is looked up in.
pub const Lib = enum { egl, gles };

/// Resolves one symbol; null means it is missing.
pub const Opener = struct {
    ctx: *anyopaque,
    sym: *const fn (*anyopaque, lib: Lib, name: [:0]const u8) ?*anyopaque,
};

/// Fills an `Api` from `open`, or returns null when any symbol is missing.
pub fn load(open: Opener) ?Api {
    var api: Api = undefined;
    inline for (@typeInfo(Api).@"struct".fields) |f| {
        const lib: Lib = if (comptime std.mem.startsWith(u8, f.name, "egl")) .egl else .gles;
        const ptr = open.sym(open.ctx, lib, f.name) orelse return null;
        @field(api, f.name) = @ptrCast(@alignCast(ptr));
    }
    return api;
}

const egl_names = [_][:0]const u8{ "libEGL.so", "libEGL.so.1", "/usr/lib/libEGL.so", "/usr/trimui/lib/libEGL.so" };
const gles_names = [_][:0]const u8{ "libGLESv2.so", "libGLESv2.so.2", "/usr/lib/libGLESv2.so", "/usr/trimui/lib/libGLESv2.so" };

const System = struct {
    egl: *anyopaque,
    gles: *anyopaque,
    get_proc: ?*const fn ([*:0]const u8) callconv(.c) ?*anyopaque,

    fn sym(ctx: *anyopaque, lib: Lib, name: [:0]const u8) ?*anyopaque {
        const self: *System = @ptrCast(@alignCast(ctx));
        const handle = if (lib == .egl) self.egl else self.gles;
        if (std.c.dlsym(handle, name)) |p| return p;
        // Extension entry points are often exported only through eglGetProcAddress.
        const get_proc = self.get_proc orelse return null;
        return get_proc(name.ptr);
    }
};

fn openFirst(names: []const [:0]const u8) ?*anyopaque {
    for (names) |n| if (std.c.dlopen(n, .{ .NOW = true, .GLOBAL = true })) |h| return h;
    return null;
}

/// Opens the vendor EGL and GLES libraries and loads `Api` from them; null when either is missing.
pub fn loadSystem() ?Api {
    var sys: System = .{ .egl = openFirst(&egl_names) orelse return null, .gles = openFirst(&gles_names) orelse return null, .get_proc = null };
    sys.get_proc = @ptrCast(@alignCast(std.c.dlsym(sys.egl, "eglGetProcAddress") orelse return null));
    return load(.{ .ctx = &sys, .sym = System.sym });
}

/// Is `EGL_DEFAULT_DISPLAY`.
pub const EGL_DEFAULT_DISPLAY: ?*anyopaque = null;
/// Is `EGL_NO_CONTEXT`, `EGL_NO_SURFACE` and `EGL_NO_IMAGE`.
pub const EGL_NO_HANDLE: Handle = null;
/// Matches the Khronos header value.
pub const EGL_ALPHA_SIZE: EGLint = 0x3021;
/// Matches the Khronos header value.
pub const EGL_BLUE_SIZE: EGLint = 0x3022;
/// Matches the Khronos header value.
pub const EGL_GREEN_SIZE: EGLint = 0x3023;
/// Matches the Khronos header value.
pub const EGL_RED_SIZE: EGLint = 0x3024;
/// Matches the Khronos header value.
pub const EGL_SURFACE_TYPE: EGLint = 0x3033;
/// Matches the Khronos header value.
pub const EGL_NONE: EGLint = 0x3038;
/// Matches the Khronos header value.
pub const EGL_RENDERABLE_TYPE: EGLint = 0x3040;
/// Matches the Khronos header value.
pub const EGL_EXTENSIONS: EGLint = 0x3055;
/// Matches the Khronos header value.
pub const EGL_HEIGHT: EGLint = 0x3056;
/// Matches the Khronos header value.
pub const EGL_WIDTH: EGLint = 0x3057;
/// Matches the Khronos header value.
pub const EGL_PBUFFER_BIT: EGLint = 0x0001;
/// Matches the Khronos header value.
pub const EGL_OPENGL_ES2_BIT: EGLint = 0x0004;
/// Matches the Khronos header value.
pub const EGL_CONTEXT_CLIENT_VERSION: EGLint = 0x3098;
/// Matches the Khronos header value.
pub const EGL_OPENGL_ES_API: u32 = 0x30A0;
/// Matches the Khronos header value.
pub const EGL_LINUX_DMA_BUF_EXT: u32 = 0x3270;
/// Matches the Khronos header value.
pub const EGL_LINUX_DRM_FOURCC_EXT: EGLint = 0x3271;
/// Matches the Khronos header value.
pub const EGL_DMA_BUF_PLANE0_FD_EXT: EGLint = 0x3272;
/// Matches the Khronos header value.
pub const EGL_DMA_BUF_PLANE0_OFFSET_EXT: EGLint = 0x3273;
/// Matches the Khronos header value.
pub const EGL_DMA_BUF_PLANE0_PITCH_EXT: EGLint = 0x3274;
/// Matches the Khronos header value.
pub const EGL_SYNC_FENCE_KHR: u32 = 0x30F9;
/// Matches the Khronos header value.
pub const EGL_SYNC_FLUSH_COMMANDS_BIT_KHR: EGLint = 0x0001;
/// Matches the Khronos header value.
pub const EGL_CONDITION_SATISFIED_KHR: EGLint = 0x30F6;
/// Matches the Khronos header value.
pub const DRM_FORMAT_ARGB8888: EGLint = 0x34325241;

/// Matches the Khronos header value.
pub const GL_COLOR_BUFFER_BIT: u32 = 0x4000;
/// Matches the Khronos header value.
pub const GL_TRIANGLE_STRIP: u32 = 0x0005;
/// Matches the Khronos header value.
pub const GL_BLEND: u32 = 0x0BE2;
/// Matches the Khronos header value.
pub const GL_SRC_ALPHA: u32 = 0x0302;
/// Matches the Khronos header value.
pub const GL_ONE_MINUS_SRC_ALPHA: u32 = 0x0303;
/// Matches the Khronos header value.
pub const GL_TEXTURE_2D: u32 = 0x0DE1;
/// Matches the Khronos header value.
pub const GL_FLOAT: u32 = 0x1406;
/// Matches the Khronos header value.
pub const GL_LINEAR: i32 = 0x2601;
/// Matches the Khronos header value.
pub const GL_TEXTURE_MAG_FILTER: u32 = 0x2800;
/// Matches the Khronos header value.
pub const GL_TEXTURE_MIN_FILTER: u32 = 0x2801;
/// Matches the Khronos header value.
pub const GL_TEXTURE_WRAP_S: u32 = 0x2802;
/// Matches the Khronos header value.
pub const GL_TEXTURE_WRAP_T: u32 = 0x2803;
/// Matches the Khronos header value.
pub const GL_CLAMP_TO_EDGE: i32 = 0x812F;
/// Matches the Khronos header value.
pub const GL_FRAGMENT_SHADER: u32 = 0x8B30;
/// Matches the Khronos header value.
pub const GL_VERTEX_SHADER: u32 = 0x8B31;
/// Matches the Khronos header value.
pub const GL_COMPILE_STATUS: u32 = 0x8B81;
/// Matches the Khronos header value.
pub const GL_LINK_STATUS: u32 = 0x8B82;
/// Matches the Khronos header value.
pub const GL_FRAMEBUFFER: u32 = 0x8D40;
/// Matches the Khronos header value.
pub const GL_COLOR_ATTACHMENT0: u32 = 0x8CE0;
/// Matches the Khronos header value.
pub const GL_FRAMEBUFFER_COMPLETE: u32 = 0x8CD5;
/// Matches the Khronos header value.
pub const GL_NO_ERROR: u32 = 0;
