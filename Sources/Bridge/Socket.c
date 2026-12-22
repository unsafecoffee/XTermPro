// One private, short-lived local channel for each OpenSSH master process.
// Neither a secret nor its decryption key is passed on a command line or in the environment.
#include "Bridge.h"
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/sysctl.h>
#include <sys/ucred.h>
#include <unistd.h>
#include <string.h>
#include <fcntl.h>
#include <arpa/inet.h>
#include <errno.h>
#include <stdlib.h>
#include <libproc.h>
#include <sys/proc_info.h>
// Only resolve a shell directly launched by this application.
int xt_shell_directory(pid_t pid, char *path, size_t capacity) {
    struct proc_bsdinfo child;
    struct proc_vnodepathinfo info;
    if (pid <= 1 || !path || !capacity ||
        proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &child, sizeof(child)) != sizeof(child) ||
        child.pbi_ppid != (uint32_t)getpid() ||
        proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, sizeof(info)) != sizeof(info))
        return -1;
    const char *cwd = info.pvi_cdir.vip_path;
    if (*cwd != '/' || strnlen(cwd, sizeof(info.pvi_cdir.vip_path)) == sizeof(info.pvi_cdir.vip_path))
        return -1;
    return strlcpy(path, cwd, capacity) < capacity ? 0 : -1;
}

static void prepare(int fd) {
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
}
static int endpoint(const char *path, int server) {
    struct sockaddr_un addr = {0};
    addr.sun_family = AF_UNIX;
    addr.sun_len = sizeof(addr);
    if (!path || strlen(path) >= sizeof(addr.sun_path))
        return -1;
    strlcpy(addr.sun_path, path, sizeof(addr.sun_path));
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0)
        return -1;
    prepare(fd);
    int err = server ? bind(fd, (struct sockaddr *)&addr, sizeof(addr))
                     : connect(fd, (struct sockaddr *)&addr, sizeof(addr));
    if (err || (server && listen(fd, 4))) {
        close(fd);
        return -1;
    }
    return fd;
}
int xt_listen(const char *path) { return endpoint(path, 1); }
int xt_connect(const char *path) { return endpoint(path, 0); }
int xt_accept(int server, pid_t parent) {
    int fd = accept(server, NULL, NULL);
    if (fd < 0)
        return -1;
    prepare(fd);
    uid_t user = 0;
    gid_t group = 0;
    pid_t peer = 0;
    socklen_t len = sizeof(peer);
    struct proc_bsdinfo info;
    if (parent <= 1 || getpeereid(fd, &user, &group) || user != getuid() ||
        getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &peer, &len) || peer <= 1 ||
        proc_pidinfo(peer, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != sizeof(info) ||
        info.pbi_ppid != (uint32_t)parent) {
        close(fd);
        return -1;
    }
    return fd;
}
static int allio(int fd, void *buffer, size_t count, int sending) {
    char *p = (char *)buffer;
    while (count) {
        ssize_t n = sending ? write(fd, p, count) : read(fd, p, count);
        if (n == -1 && errno == EINTR)
            continue;
        if (n <= 0)
            return -1;
        count -= n;
        p += n;
    }
    return 0;
}
int xt_send(int fd, const void *bytes, size_t count) {
    if (count > 65535)
        return -1;
    uint32_t size = htonl(count);
    if (allio(fd, &size, sizeof(size), 1))
        return -1;
    return allio(fd, (void *)bytes, count, 1);
}
int xt_receive(int fd, void *bytes, size_t capacity) {
    uint32_t n = 0;
    if (allio(fd, &n, sizeof(n), 0))
        return -1;
    n = ntohl(n);
    if (n > capacity || allio(fd, bytes, n, 0))
        return -1;
    return (int)n;
}
