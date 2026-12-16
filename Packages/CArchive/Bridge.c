#include "CArchive.h"
#include <stdio.h>
#include <zlib.h>
#include <errno.h>
#include <locale.h>
#include <pthread.h>

static pthread_once_t lz_locale_once = PTHREAD_ONCE_INIT;
static locale_t lz_utf8_locale;

static void lz_create_utf8_locale(void) {
    lz_utf8_locale = newlocale(LC_CTYPE_MASK, "en_US.UTF-8", (locale_t)0);
}

uint32_t lz_crc_update(uint32_t crc, const void *bytes, uint32_t count) {
    return (uint32_t)crc32(crc, bytes, count);
}
uint32_t lz_crc(const void *bytes,uint32_t count) { return (uint32_t)crc32(0,bytes,count); }
int lz_commit(const char *source, const char *target) {return renamex_np(source,target,RENAME_EXCL)==0?0:errno;}

void *lz_utf8_locale_enter(void) {
    if (pthread_once(&lz_locale_once, lz_create_utf8_locale) != 0 || !lz_utf8_locale) {
        return NULL;
    }
    // Return the caller's token so verification can nest inside a writer.
    return uselocale(lz_utf8_locale);
}

void lz_utf8_locale_leave(void *previous) {
    (void)uselocale((locale_t)previous);
}

#include <stdlib.h>
#include <fcntl.h>
#include <unistd.h>

struct lz_preview {
    uint64_t deadline;
    int fd;
    unsigned char bytes[65536];
};

struct lz_preview *lz_preview_new(double seconds) {
    struct lz_preview *ctx = calloc(1, sizeof(*ctx));
    if (ctx) {
        ctx->deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC) +
            (uint64_t)((seconds > 0 && seconds < 86400 ? seconds : 0) * 1e9);
        ctx->fd = -1;
    }
    return ctx;
}

void lz_preview_free(struct lz_preview *ctx) {
    if (!ctx) return;
    if (ctx->fd >= 0) close(ctx->fd);
    free(ctx);
}

int lz_preview_expired(struct lz_preview *ctx) {
    return clock_gettime_nsec_np(CLOCK_MONOTONIC) >= ctx->deadline;
}

static ssize_t preview_read(struct archive *a, void *opaque, const void **data) {
    struct lz_preview *ctx = opaque;
    *data = ctx->bytes;
    for (;;) {
        if (lz_preview_expired(ctx)) return -1;
        ssize_t n = read(ctx->fd, ctx->bytes, sizeof(ctx->bytes));
        if (n >= 0 || errno != EINTR) return n;
    }
}

static int64_t preview_seek(struct archive *a, void *opaque, int64_t offset, int whence) {
    struct lz_preview *ctx = opaque;
    if (lz_preview_expired(ctx)) return -30;
    off_t pos = lseek(ctx->fd, offset, whence);
    return pos < 0 ? -30 : pos;
}

extern int archive_read_set_seek_callback(struct archive *,
    int64_t (*)(struct archive *, void *, int64_t, int));
extern int archive_read_open(struct archive *, void *, int (*)(struct archive *, void *),
    ssize_t (*)(struct archive *, void *, const void **), int (*)(struct archive *, void *));

int lz_preview_open(struct archive *a, struct lz_preview *ctx, const char *path) {
    if (ctx->fd >= 0) close(ctx->fd);
    ctx->fd = open(path, O_RDONLY | O_CLOEXEC);
    if (ctx->fd < 0 || archive_read_set_seek_callback(a, preview_seek) != 0) return -30;
    return archive_read_open(a, ctx, NULL, preview_read, NULL);
}
