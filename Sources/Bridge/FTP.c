#include "Bridge.h"
#include <curl/curl.h>
#include <unistd.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <errno.h>
#include <inttypes.h>
#include <pthread.h>
typedef struct {
    void *object;
    XTPProgress callback;
    XTPChunk sink;
    int64_t remaining;
} XTPContext;
static size_t forward_chunk(void *ptr, size_t width, size_t count, void *opaque) {
    XTPContext *ctx = opaque;
    size_t bytes = width * count;
    if (ctx->remaining < 0 || bytes > (uint64_t)ctx->remaining || ctx->sink(ctx->object, ptr, bytes))
        return 0;
    ctx->remaining -= (int64_t)bytes;
    return bytes;
}
static int report(void *opaque, curl_off_t dltotal, curl_off_t dlnow, curl_off_t ultotal, curl_off_t ulnow) {
    XTPContext *ctx = opaque;
    if (ctx->callback)
        return ctx->callback(ctx->object, dlnow, ulnow);
    return 0;
}
static size_t collect(void *ptr, size_t size, size_t n, void *opaque) {
    XTPFTPResult *r = opaque;
    size_t bytes = size * n;
    if (bytes > 33554432 - r->size)
        return 0;
    char *m = realloc(r->result, r->size + bytes + 1);
    if (!m)
        return 0;
    r->result = m;
    memcpy(r->result + r->size, ptr, bytes);
    r->size += bytes;
    r->result[r->size] = '\0';
    return bytes;
}
static pthread_once_t once = PTHREAD_ONCE_INIT;
static void curlinit(void) { curl_global_init(CURL_GLOBAL_DEFAULT); }
const char *xt_reason(XTPFTPResult *result) { return result->reason; }
int xt_ftp(const char *url, const char *username, const char *password, int tls, int implicit, const char *caFile,
           const char *method, const char *file, int64_t resume, const char *commands, void *object,
           XTPProgress callback, XTPChunk sink, int64_t endOffset, XTPFTPResult *r) {
    pthread_once(&once, curlinit);
    memset(r, 0, sizeof(*r));
    XTPContext ctx = {object, callback, sink, endOffset - resume};
    char range[64];
    CURL *c = curl_easy_init();
    if (!c)
        return -1;
    CURLcode code = CURLE_OK;
    FILE *io = NULL;
    char *copy = NULL;
    struct curl_slist *list = NULL;
#define SET(key, val)                                                                                             \
    if ((code = curl_easy_setopt(c, key, val)) != CURLE_OK)                                                       \
    goto end
    SET(CURLOPT_ERRORBUFFER, r->reason);
    SET(CURLOPT_URL, url);
    SET(CURLOPT_USERNAME, username);
    SET(CURLOPT_PASSWORD, password);
    SET(CURLOPT_NOSIGNAL, 1L);
    SET(CURLOPT_NOPROXY, "*");
    SET(CURLOPT_FTP_SKIP_PASV_IP, 1L);
    SET(CURLOPT_CONNECTTIMEOUT, 15L);
    SET(CURLOPT_FTP_RESPONSE_TIMEOUT, 45L);
    SET(CURLOPT_LOW_SPEED_LIMIT, 1L);
    SET(CURLOPT_LOW_SPEED_TIME, 90L);
    SET(CURLOPT_FOLLOWLOCATION, 0L);
    if (tls) {
        SET(CURLOPT_USE_SSL, (long)CURLUSESSL_ALL);
        SET(CURLOPT_SSL_VERIFYPEER, 1L);
        SET(CURLOPT_SSL_VERIFYHOST, 2L);
        if (caFile && *caFile) {
            SET(CURLOPT_CAINFO, caFile);
        }
        if (!implicit) {
            SET(CURLOPT_FTPSSLAUTH, (long)CURLFTPAUTH_TLS);
        }
    }
    if (callback) {
        SET(CURLOPT_XFERINFOFUNCTION, report);
        SET(CURLOPT_XFERINFODATA, &ctx);
        SET(CURLOPT_NOPROGRESS, 0L);
    }
    if (sink) {
        snprintf(range, sizeof(range), "%" PRId64 "-%" PRId64, resume, endOffset - 1);
        SET(CURLOPT_RANGE, range);
        SET(CURLOPT_WRITEFUNCTION, forward_chunk);
        SET(CURLOPT_WRITEDATA, &ctx);
    } else if (!strcmp(method, "STOR") || !strcmp(method, "RETR")) {
        const int upload = !strcmp(method, "STOR");
        int fd = open(file,
                      O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK |
                          (upload ? O_RDONLY : O_WRONLY | (resume ? O_APPEND : O_CREAT | O_EXCL)),
                      0600);
        struct stat st;
        if (fd >= 0 && (fstat(fd, &st) || !S_ISREG(st.st_mode) ||
                        (!upload && (st.st_nlink != 1 || st.st_size != resume || st.st_uid != geteuid())))) {
            close(fd);
            fd = -1;
            errno = EINVAL;
        }
        if (fd < 0 || !(io = fdopen(fd, upload ? "rb" : (resume ? "ab" : "wb")))) {
            strlcpy(r->reason, strerror(errno), sizeof(r->reason));
            code = CURLE_FILE_COULDNT_READ_FILE;
            if (fd >= 0)
                close(fd);
            goto end;
        }
        if (resume > 0) {
            SET(CURLOPT_RESUME_FROM_LARGE, (curl_off_t)resume);
        }
        if (upload) {
            SET(CURLOPT_UPLOAD, 1L);
            SET(CURLOPT_READDATA, io);
            SET(CURLOPT_INFILESIZE_LARGE, (curl_off_t)st.st_size);
        } else {
            SET(CURLOPT_WRITEDATA, io);
        }
    } else {
        SET(CURLOPT_WRITEFUNCTION, collect);
        SET(CURLOPT_WRITEDATA, r);
        if (*commands) {
            SET(CURLOPT_NOBODY, 1L);
            copy = strdup(commands);
            if (!copy) {
                code = CURLE_OUT_OF_MEMORY;
                goto end;
            }
            char *ptr = copy, *op;
            while ((op = strsep(&ptr, "\n")))
                if (*op)
                    list = curl_slist_append(list, op);
            SET(CURLOPT_QUOTE, list);
        } else if (*method) {
            SET(CURLOPT_CUSTOMREQUEST, method);
        }
    }
    code = curl_easy_perform(c);
    if (code == CURLE_OK && sink && ctx.remaining != 0)
        code = CURLE_PARTIAL_FILE;
    curl_easy_getinfo(c, CURLINFO_RESPONSE_CODE, &r->code);
end:
    if (io && fclose(io) != 0 && !code)
        code = CURLE_WRITE_ERROR;
    if (list)
        curl_slist_free_all(list);
    if (copy)
        free(copy);
    if (code && !r->reason[0])
        strlcpy(r->reason, curl_easy_strerror(code), sizeof(r->reason));
    curl_easy_cleanup(c);
    return (int)code;
}
