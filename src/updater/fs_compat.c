#define _POSIX_C_SOURCE 200809L

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <sys/stat.h>
#include <unistd.h>

#if defined(__linux__)
_Static_assert(AT_SYMLINK_NOFOLLOW == 0x0100, "Linux AT_SYMLINK_NOFOLLOW must match fcntl.h");
#endif

typedef struct {
    int64_t size;
    uint32_t mode;
} argon_fs_stat;

int argon_fstatat(int dir_fd, const char *path, int follow_symlinks, argon_fs_stat *result) {
    struct stat value;
    int flags = follow_symlinks ? 0 : AT_SYMLINK_NOFOLLOW;
    if (fstatat(dir_fd, path, &value, flags) != 0) return errno;
    result->size = (int64_t)value.st_size;
    result->mode = (uint32_t)value.st_mode;
    return 0;
}

int argon_fstat(int file_fd, argon_fs_stat *result) {
    struct stat value;
    if (fstat(file_fd, &value) != 0) return errno;
    result->size = (int64_t)value.st_size;
    result->mode = (uint32_t)value.st_mode;
    return 0;
}

int argon_fsync(int file_fd) {
    while (fsync(file_fd) != 0) {
        if (errno == EINTR) continue;
        return errno;
    }
    return 0;
}

int argon_fsync_directory(int dir_fd) {
    int readable_fd;
    do {
        readable_fd = openat(dir_fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    } while (readable_fd < 0 && errno == EINTR);
    if (readable_fd < 0) return errno;
    int result = argon_fsync(readable_fd);
    close(readable_fd);
    return result;
}
