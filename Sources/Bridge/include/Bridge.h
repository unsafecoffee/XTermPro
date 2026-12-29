#pragma once
#include <stdint.h>
#include <stddef.h>
#include <sys/types.h>
int xt_listen(const char *path);
int xt_accept(int server, pid_t parent);
int xt_connect(const char *path);
int xt_send(int fd, const void *bytes, size_t count);
int xt_receive(int fd, void *bytes, size_t capacity);
int xt_shell_directory(pid_t pid, char *path, size_t capacity);
typedef int (*XTPChunk)(void *, const void *, size_t);
typedef int (*XTPProgress)(void *, int64_t, int64_t);
typedef struct {
    char *result;
    size_t size;
    char reason[512];
    long code;
} XTPFTPResult;
int xt_ftp(const char *url, const char *username, const char *password, int tls, int implicit, const char *caFile,
           const char *method, const char *file, int64_t resume, const char *commands, void *object,
           XTPProgress callback, XTPChunk sink, int64_t end, XTPFTPResult *result);
const char *xt_reason(XTPFTPResult *result);
