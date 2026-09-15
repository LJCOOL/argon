#define _POSIX_C_SOURCE 200809L

#include <errno.h>
#include <stdint.h>
#include <sys/stat.h>
#include <unistd.h>

#ifndef AT_SYMLINK_NOFOLLOW
#define AT_SYMLINK_NOFOLLOW 0x0020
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
