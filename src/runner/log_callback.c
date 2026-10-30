/* Formats libretro core log varargs in C, avoiding Zig variadic support gaps. */
#include <stdarg.h>
#include <stdio.h>

/* Weak fallback; the Zig export overrides it when the log module is analyzed. */
__attribute__((weak)) void argonLogWrite(int level, const char *msg, size_t len) {
    (void)level;
    (void)msg;
    (void)len;
}

void argonLogCallback(int level, const char *fmt, ...) {
    char buf[512];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf, sizeof buf, fmt, ap);
    va_end(ap);
    if (n <= 0) return;
    size_t len = (size_t)n < sizeof buf - 1 ? (size_t)n : sizeof buf - 1;
    argonLogWrite(level, buf, len);
}
